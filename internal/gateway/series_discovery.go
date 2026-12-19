package gateway

import (
	"cmp"
	"context"
	"database/sql"
	"net/http"
	"regexp"
	"slices"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
	"github.com/NicoPFr/Fauteuil/internal/series"
)

var detectedSeriesID = regexp.MustCompile(`^youtube:[a-f0-9]{20}$`)

type seriesSource interface {
	Channels(context.Context, []string) ([]media.YouTubeChannel, error)
	ChannelHandle(context.Context, string) (media.YouTubeChannel, error)
	PlaylistVideos(context.Context, string, string) (media.YouTubeVideoPage, error)
	Videos(context.Context, []string) ([]media.YouTubeVideo, error)
	SearchChannel(context.Context, string, string) ([]media.YouTubeVideo, error)
}

type seriesUploadResult struct {
	items []media.YouTubeVideo
	err   error
}

type seriesLookup struct {
	source   seriesSource
	channels map[string]media.YouTubeChannel
	cache    map[string]seriesUploadResult
}

func (s *seriesLookup) channel(ctx context.Context, key string) (media.YouTubeChannel, error) {
	if value, found := s.channels[key]; found {
		return value, nil
	}
	var channel media.YouTubeChannel
	if channelHandle.MatchString(key) {
		value, err := s.source.ChannelHandle(ctx, key)
		if err != nil {
			return channel, err
		}
		channel = value
	} else {
		id := key
		if match := channelPath.FindStringSubmatch(key); match != nil {
			id = match[1]
		}
		if value, found := s.channels[id]; found {
			return value, nil
		}
		values, err := s.source.Channels(ctx, []string{id})
		if err != nil {
			return channel, err
		}
		if len(values) != 1 || values[0].ID != id {
			return channel, media.ErrYouTubeUnavailable
		}
		channel = values[0]
	}
	s.channels[key], s.channels[channel.ID] = channel, channel
	return channel, nil
}

func (s *seriesLookup) uploads(ctx context.Context, channel media.YouTubeChannel) ([]media.YouTubeVideo, error) {
	if channel.UploadsPlaylist == "" {
		return nil, media.ErrYouTubeUnavailable
	}
	if cached, found := s.cache[channel.ID]; found {
		return cached.items, cached.err
	}
	page, err := s.source.PlaylistVideos(ctx, channel.UploadsPlaylist, "")
	s.cache[channel.ID] = seriesUploadResult{page.Items, err}
	return page.Items, err
}

func (g *Gateway) checkSeries(r *http.Request) (any, error) {
	input, err := body[struct {
		Force    bool   `json:"force"`
		Detected bool   `json:"detected"`
		Series   string `json:"series"`
	}](r)
	if err != nil {
		return nil, err
	}
	if input.Series != "" && !detectedSeriesID.MatchString(input.Series) {
		return nil, clientError("Série YouTube invalide.")
	}
	if !g.seriesRefresh.TryLock() {
		return g.listFollowedSeries(r)
	}
	defer g.seriesRefresh.Unlock()
	ctx, cancel := context.WithTimeout(r.Context(), 180*time.Second)
	defer cancel()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	items, err := g.catalogue(ctx, profile)
	if err != nil {
		return nil, err
	}
	if err := g.detectEpisodeAlerts(ctx, profile, items); err != nil {
		return nil, err
	}
	client, err := g.youtubeCatalogueClient(ctx)
	if err == nil {
		lookup := &seriesLookup{source: client, channels: make(map[string]media.YouTubeChannel), cache: make(map[string]seriesUploadResult)}
		if input.Series == "" {
			rows, err := g.followedSeries(ctx, profile)
			if err != nil {
				return nil, err
			}
			if err := g.refreshFollowedSeries(ctx, profile, rows, lookup, input.Force); err != nil {
				return nil, err
			}
		}
		if input.Detected || input.Series != "" {
			if err := g.discoverSeries(ctx, profile, items, lookup, input.Series, input.Force); err != nil {
				return nil, err
			}
		}
		items, err = g.catalogue(ctx, profile)
		if err != nil {
			return nil, err
		}
		if err := g.detectEpisodeAlerts(ctx, profile, items); err != nil {
			return nil, err
		}
	}
	followed, err := g.followedSeries(ctx, profile)
	if err != nil {
		return nil, err
	}
	attachFollowedVideos(followed, items)
	return reply{"profile": profile, "items": followed}, nil
}

type discoveredSeries struct {
	id, title string
	items     []video
	checkedAt float64
}

func (g *Gateway) discoverSeries(ctx context.Context, profile string, items []video, lookup *seriesLookup, target string, force bool) error {
	known := make(map[string]bool)
	groups := make(map[string]discoveredSeries)
	for _, v := range items {
		if youtubeID.MatchString(v.ID) {
			known[v.ID] = true
			if detectedSeriesID.MatchString(v.SeriesID) && (target == "" || target == v.SeriesID) {
				group := groups[v.SeriesID]
				group.id, group.title = v.SeriesID, v.Collection
				group.items = append(group.items, v)
				groups[v.SeriesID] = group
			}
		}
	}
	err := queryRows(ctx, g.db, "select series_id,checked_at from series_refresh where profile=?", []any{profile}, func(rows *sql.Rows) error {
		var id string
		var checked float64
		if err := rows.Scan(&id, &checked); err != nil {
			return err
		}
		if group, found := groups[id]; found {
			group.checkedAt = checked
			groups[id] = group
		}
		return nil
	})
	if err != nil {
		return err
	}
	var candidates []discoveredSeries
	now := epoch(time.Now())
	for _, group := range groups {
		if len(group.items) >= 2 && (force || now-group.checkedAt >= 1800) {
			candidates = append(candidates, group)
		}
	}
	slices.SortFunc(candidates, func(a, b discoveredSeries) int {
		if order := cmp.Compare(a.checkedAt, b.checkedAt); order != 0 {
			return order
		}
		return cmp.Compare(a.id, b.id)
	})
	for _, group := range candidates[:min(8, len(candidates))] {
		copies, sources, err := lookup.discoverGroup(ctx, group, known, force && target != "")
		if ctx.Err() != nil {
			return ctx.Err()
		}
		checked := now
		if err != nil {
			// A failed request becomes due again after five minutes.
			checked -= 1500
		}
		if err := withWrite(ctx, g.db, func(tx *sql.Tx) error {
			if err := requireProfile(ctx, tx, profile); err != nil {
				return err
			}
			for _, entry := range sources {
				if _, err := tx.ExecContext(ctx, `update videos set channel_id=coalesce(nullif(channel_id,''),?),
					published_at=coalesce(nullif(published_at,''),?) where id=?`, entry.ChannelID, entry.PublishedAt, entry.ID); err != nil {
					return err
				}
			}
			for _, entry := range copies {
				if err := storeYouTubeVideo(ctx, tx, entry, now); err != nil {
					return err
				}
			}
			_, err := tx.ExecContext(ctx, "insert or replace into series_refresh values(?,?,?)", profile, group.id, checked)
			return err
		}); err != nil {
			return err
		}
		for _, v := range copies {
			known[v.ID] = true
		}
	}
	return nil
}

func (s *seriesLookup) discoverGroup(ctx context.Context, group discoveredSeries, known map[string]bool, historical bool) ([]media.YouTubeVideo, []media.YouTubeVideo, error) {
	anchors := make(map[string]series.Video)
	var incomplete []string
	for _, v := range group.items {
		anchors[v.ID] = detectionVideo(v)
		if v.ChannelID == "" || v.PublishedAt == "" {
			incomplete = append(incomplete, v.ID)
		}
	}
	var metadata []media.YouTubeVideo
	if len(incomplete) > 0 {
		var err error
		metadata, err = s.source.Videos(ctx, incomplete)
		if err != nil {
			return nil, nil, err
		}
		for _, v := range metadata {
			anchor, exists := anchors[v.ID]
			if !exists {
				continue
			}
			if anchor.ChannelID == "" {
				anchor.ChannelID = v.ChannelID
			}
			if anchor.PublishedAt == "" {
				anchor.PublishedAt = v.PublishedAt
			}
			anchors[v.ID] = anchor
		}
	}
	var channels []string
	for _, v := range anchors {
		if channelID.MatchString(v.ChannelID) && !slices.Contains(channels, v.ChannelID) {
			channels = append(channels, v.ChannelID)
		}
	}
	slices.Sort(channels)
	var found []media.YouTubeVideo
	var lookupErr error
	for _, id := range channels {
		channel, err := s.channel(ctx, id)
		if err != nil {
			lookupErr = err
			continue
		}
		uploads, err := s.uploads(ctx, channel)
		if err != nil {
			lookupErr = err
			continue
		}
		for _, v := range uploads {
			if v.ChannelID == id && eligibleYouTubeVideo(v) && !known[v.ID] {
				found = append(found, v)
			}
		}
	}
	accepted := attachDiscoveredEpisodes(anchors, found)
	if historical || missingEpisodes(group.items, accepted) {
		for _, id := range channels {
			results, err := s.source.SearchChannel(ctx, id, group.title)
			if err != nil {
				lookupErr = err
				continue
			}
			for _, v := range results {
				if v.ChannelID == id && eligibleYouTubeVideo(v) && !known[v.ID] {
					found = append(found, v)
				}
			}
		}
		accepted = attachDiscoveredEpisodes(anchors, found)
	}
	return accepted, metadata, lookupErr
}

func attachDiscoveredEpisodes(anchors map[string]series.Video, candidates []media.YouTubeVideo) []media.YouTubeVideo {
	catalogue := make(map[string]series.Video, len(anchors)+len(candidates))
	var earliest, latest time.Time
	for id, v := range anchors {
		catalogue[id] = v
		if day, err := time.Parse(time.DateOnly, dateTag(v.PublishedAt)); err == nil {
			if earliest.IsZero() || day.Before(earliest) {
				earliest = day
			}
			if day.After(latest) {
				latest = day
			}
		}
	}
	unique := make(map[string]bool)
	admissible := make([]media.YouTubeVideo, 0, len(candidates))
	for _, v := range candidates {
		if _, exists := catalogue[v.ID]; exists || unique[v.ID] {
			continue
		}
		_, episode := series.Numbering(v.Title)
		if episode != 0 && !earliest.IsZero() {
			const year = 365 * 24 * time.Hour
			day, err := time.Parse(time.DateOnly, dateTag(v.PublishedAt))
			if err != nil || earliest.Sub(day) > year || day.Sub(latest) > year {
				continue
			}
		}
		unique[v.ID] = true
		catalogue[v.ID] = detectionVideo(fromYouTube(v))
		admissible = append(admissible, v)
	}
	matches := series.Detect(catalogue, nil)
	anchorCount := make(map[string]int)
	type station struct {
		series string
		episodeSlot
	}
	occupied := make(map[station]bool)
	for id := range anchors {
		if ep, found := matches[id]; found {
			anchorCount[ep.SeriesID]++
			if ep.Number > 0 {
				occupied[station{ep.SeriesID, episodeSlot{ep.Season, ep.Number}}] = true
			}
		}
	}
	count := make(map[station]int)
	for _, v := range admissible {
		ep := matches[v.ID]
		if ep.SeriesID != "" && ep.Number > 0 {
			count[station{ep.SeriesID, episodeSlot{ep.Season, ep.Number}}]++
		}
	}
	var accepted []media.YouTubeVideo
	for _, v := range admissible {
		ep := matches[v.ID]
		key := station{ep.SeriesID, episodeSlot{ep.Season, ep.Number}}
		if anchorCount[ep.SeriesID] >= 2 && (ep.Number == 0 || !occupied[key] && count[key] == 1) {
			accepted = append(accepted, v)
		}
	}
	return accepted
}

func missingEpisodes(items []video, accepted []media.YouTubeVideo) bool {
	seasons := make(map[int][]int)
	for _, v := range items {
		if v.EpisodeNumber != nil && !slices.Contains(seasons[v.SeasonNumber], *v.EpisodeNumber) {
			seasons[v.SeasonNumber] = append(seasons[v.SeasonNumber], *v.EpisodeNumber)
		}
	}
	for _, candidate := range accepted {
		season, episode := series.Numbering(candidate.Title)
		if episode != 0 && !slices.Contains(seasons[season], episode) {
			seasons[season] = append(seasons[season], episode)
		}
	}
	for _, numbers := range seasons {
		if len(numbers) > 1 && slices.Max(numbers)-slices.Min(numbers)+1 > len(numbers) {
			return true
		}
	}
	return false
}
