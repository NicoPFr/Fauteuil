package gateway

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

var (
	youtubeID = regexp.MustCompile(`^[A-Za-z0-9_-]{11}$`)
	twitchID  = regexp.MustCompile(`^twitch:[0-9]+$`)
	shorts    = regexp.MustCompile(`(?i)\bshorts\b`)
)

type video struct {
	ID               string            `json:"id"`
	Title            string            `json:"title"`
	Thumbnail        string            `json:"thumbnail,omitempty"`
	Description      string            `json:"description,omitempty"`
	Duration         float64           `json:"duration,omitempty"`
	ViewCount        *int64            `json:"view_count,omitempty"`
	Channel          string            `json:"channel,omitempty"`
	ChannelID        string            `json:"channel_id,omitempty"`
	Genre            string            `json:"genre,omitempty"`
	Tags             []string          `json:"tags,omitempty"`
	PublishedAt      string            `json:"published_at,omitempty"`
	Local            bool              `json:"local,omitempty"`
	Downloaded       bool              `json:"downloaded,omitempty"`
	Kept             bool              `json:"kept,omitempty"`
	Path             string            `json:"path,omitempty"`
	SourceID         string            `json:"source_id,omitempty"`
	Collection       string            `json:"collection,omitempty"`
	SeriesID         string            `json:"series_id,omitempty"`
	SeasonNumber     int               `json:"season_number,omitempty"`
	EpisodeNumber    *int              `json:"episode_number,omitempty"`
	SeriesPosition   int               `json:"series_position,omitempty"`
	AddedAt          float64           `json:"added_at,omitempty"`
	Watchlisted      bool              `json:"watchlisted,omitempty"`
	ResumeHidden     bool              `json:"resume_hidden,omitempty"`
	Progress         *playbackProgress `json:"progress,omitempty"`
	FinishedAt       float64           `json:"finished_at,omitempty"`
	YouTubeWatchedAt float64           `json:"youtube_watched_at,omitempty"`
}

func (v video) identity() string {
	if v.SourceID != "" {
		return v.SourceID
	}
	return v.ID
}

func (v video) offline() bool { return v.Local || v.Downloaded }

type playbackProgress struct {
	Position float64 `json:"current"`
	Duration float64 `json:"duration"`
	Updated  float64 `json:"updated"`
}

type profileVideoState struct {
	saved     map[string]bool
	progress  map[string]*playbackProgress
	finished  map[string]float64
	hidden    map[string]float64
	watchedYT map[string]float64
}

func queryRows(ctx context.Context, db *sql.DB, code string, args []any, scan func(*sql.Rows) error) error {
	rows, err := db.QueryContext(ctx, code, args...)
	if err != nil {
		return err
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		if err := scan(rows); err != nil {
			return err
		}
	}
	return rows.Err()
}

func (g *Gateway) profileState(ctx context.Context, profile string) (profileVideoState, error) {
	state := profileVideoState{
		saved: make(map[string]bool), progress: make(map[string]*playbackProgress), finished: make(map[string]float64),
		hidden: make(map[string]float64),
	}
	args := []any{profile}
	if err := queryRows(ctx, g.db, "select id from watchlist_profile where profile=?", args, func(rows *sql.Rows) error {
		var id string
		err := rows.Scan(&id)
		state.saved[id] = true
		return err
	}); err != nil {
		return state, err
	}
	if err := queryRows(ctx, g.db, "select id,current,duration,updated from playback_profile where profile=?", args, func(rows *sql.Rows) error {
		var id string
		var previous playbackProgress
		err := rows.Scan(&id, &previous.Position, &previous.Duration, &previous.Updated)
		state.progress[id] = &previous
		return err
	}); err != nil {
		return state, err
	}
	for _, list := range []struct {
		query string
		data  map[string]float64
	}{
		{"select id,finished_at from completed_playback where profile=?", state.finished},
		{"select id,hidden_at from hidden_resume where profile=?", state.hidden},
	} {
		if err := queryRows(ctx, g.db, list.query, args, func(rows *sql.Rows) error {
			var id string
			var timestamp float64
			err := rows.Scan(&id, &timestamp)
			list.data[id] = timestamp
			return err
		}); err != nil {
			return state, err
		}
	}
	var err error
	state.watchedYT, err = g.youtubeWatches(ctx, profile)
	return state, err
}

func (state profileVideoState) attach(v *video) {
	key := v.identity()
	v.Watchlisted = state.saved[v.ID] || state.saved[key]
	v.Progress = state.progress[v.ID]
	if p := state.progress[key]; p != nil && (v.Progress == nil || p.Updated > v.Progress.Updated) {
		v.Progress = p
	}
	v.FinishedAt = max(state.finished[v.ID], state.finished[key])
	v.YouTubeWatchedAt = state.watchedYT[key]
	if hidden, found := state.hidden[key]; found {
		v.ResumeHidden = v.Progress == nil || v.Progress.Updated <= hidden
	}
}

func (g *Gateway) cachedSources(ctx context.Context) ([]video, error) {
	items := []video{}
	err := queryRows(ctx, g.db, `select v.id,coalesce(v.title,''),coalesce(v.thumb,''),coalesce(v.duration,0),
		coalesce(v.channel,''),v.channel_id,v.genre,v.tags,v.published_at,coalesce(s.description,'')
		from videos v left join video_synopses s on v.id=s.id order by v.title`, nil, func(rows *sql.Rows) error {
		var v video
		var tags string
		if err := rows.Scan(&v.ID, &v.Title, &v.Thumbnail, &v.Duration, &v.Channel, &v.ChannelID, &v.Genre, &tags,
			&v.PublishedAt, &v.Description); err != nil {
			return err
		}
		if v.Duration > 180 && !shorts.MatchString(v.Title) && youtubeID.MatchString(v.ID) {
			if json.Unmarshal([]byte(tags), &v.Tags) != nil {
				v.Tags = nil
			}
			items = append(items, v)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	err = queryRows(ctx, g.db, "select id,metadata from twitch_replays order by id", nil, func(rows *sql.Rows) error {
		var key, metadata string
		if err := rows.Scan(&key, &metadata); err != nil {
			return err
		}
		var v video
		if json.Unmarshal([]byte(metadata), &v) == nil && v.ID == key && twitchID.MatchString(key) {
			items = append(items, v)
		}
		return nil
	})
	return items, err
}

func (g *Gateway) addRegisteredDownloads(ctx context.Context, items []video, byID map[string]int) ([]video, error) {
	err := queryRows(ctx, g.db, "select id,path,created,kept from temporary_downloads", nil, func(rows *sql.Rows) error {
		var id, name string
		var created float64
		var kept bool
		if err := rows.Scan(&id, &name, &created, &kept); err != nil {
			return err
		}
		candidate, exists := canonicalFile(name)
		_, managed := relativeFile(g.downloadsDir(), name)
		if !exists || candidate != name || !managed || videoTypes[strings.ToLower(filepath.Ext(name))] == "" {
			return nil
		}
		index, found := byID[id]
		if !found {
			item := video{ID: id, Title: displayTitle(name)}
			index = len(items)
			byID[id] = index
			items = append(items, item)
		}
		v := &items[index]
		v.Path, v.Downloaded, v.Kept = name, true, kept
		if kept {
			v.AddedAt = created
		}
		v.Thumbnail = g.fileURL("/api/thumb", "video", name)
		return nil
	})
	return items, err
}

func sourceID(value string) string {
	if id, err := media.ParseTwitchLink(value); err == nil && id != "" {
		return id
	}
	link := youtubeSourceURL(value)
	if link == nil {
		return ""
	}
	var id string
	switch strings.ToLower(link.Hostname()) {
	case "www.youtube.com", "youtube.com", "m.youtube.com":
		if link.Path == "/watch" {
			id = link.Query().Get("v")
		}
	case "youtu.be":
		id = strings.TrimPrefix(link.Path, "/")
	}
	if youtubeID.MatchString(id) {
		return id
	}
	return ""
}

func youtubeSourceURL(value string) *url.URL {
	link, err := url.Parse(strings.TrimSpace(value))
	if err != nil || link.User != nil || (link.Scheme != "https" && link.Scheme != "http") {
		return nil
	}
	switch strings.ToLower(link.Hostname()) {
	case "www.youtube.com", "youtube.com", "m.youtube.com", "youtu.be":
		return link
	default:
		return nil
	}
}

func associatedID(file string, metadata videoMetadata, known []video) string {
	if id := sourceID(metadata.Tags["comment"]); id != "" {
		return id
	}
	artist := strings.TrimSpace(metadata.Tags["artist"])
	if artist == "" || metadata.Duration <= 0 {
		return ""
	}
	title := strings.TrimSpace(metadata.Tags["title"])
	var match string
	for _, v := range known {
		if !youtubeID.MatchString(v.ID) || !strings.EqualFold(v.Channel, artist) ||
			v.Duration > metadata.Duration+4 || v.Duration < metadata.Duration-4 {
			continue
		}
		if strings.EqualFold(v.Title, title) || strings.EqualFold(v.Title, titleStem(file)) {
			if match != "" && match != v.ID {
				return ""
			}
			match = v.ID
		}
	}
	return match
}

func dateTag(value string) string {
	for _, format := range []string{"20060102", time.DateOnly} {
		if date, err := time.Parse(format, value); err == nil {
			return date.Format(time.DateOnly)
		}
	}
	return ""
}

func (g *Gateway) localVideo(entry collectionEntry, metadata videoMetadata, known []video, byID map[string]int) video {
	v := video{
		ID: "local:" + entry.Path, Title: displayTitle(entry.Path), Local: true, Path: entry.Path,
		Duration: metadata.Duration, SourceID: associatedID(entry.Path, metadata, known),
		Thumbnail: g.fileURL("/api/thumb", "video", entry.Path), AddedAt: entry.Added,
		Collection: "Films", SeasonNumber: entry.Season, SeriesPosition: entry.Position,
		Genre: metadata.Tags["genre"], PublishedAt: dateTag(metadata.Tags["date"]),
		Channel: metadata.Tags["artist"], Description: metadata.Tags["description"],
	}
	if v.Description == "" {
		v.Description = metadata.Tags["synopsis"]
	}
	if entry.Root != "" {
		v.Collection = strings.ReplaceAll(filepath.Base(entry.Root), "_", " ")
		v.SeriesID = g.collectionID(entry.Root)
		if number, found := episodeNumber(entry.Path, true); found {
			v.EpisodeNumber = &number
		}
	}
	if identified, found := byID[v.SourceID]; found {
		original := known[identified]
		v.ChannelID, v.Tags = original.ChannelID, original.Tags
		if v.Channel == "" {
			v.Channel = original.Channel
		}
		if v.Genre == "" {
			v.Genre = original.Genre
		}
		if v.Description == "" {
			v.Description = original.Description
		}
		if original.PublishedAt != "" {
			v.PublishedAt = original.PublishedAt
		}
	}
	if v.Channel == "" {
		v.Channel = "Sur cet appareil"
	}
	if v.Description == "" {
		v.Description = "Vidéo locale de votre bibliothèque."
	}
	if v.AddedAt == 0 {
		if info, err := os.Stat(entry.Path); err == nil {
			v.AddedAt = epoch(info.ModTime())
		}
	}
	return v
}

func (g *Gateway) catalogue(ctx context.Context, profile string) ([]video, error) {
	state, err := g.profileState(ctx, profile)
	if err != nil {
		return nil, err
	}
	return g.catalogueWithState(ctx, profile, state)
}

func (g *Gateway) catalogueWithState(ctx context.Context, profile string, state profileVideoState) ([]video, error) {
	remote, err := g.cachedSources(ctx)
	if err != nil {
		return nil, err
	}
	byID := make(map[string]int, len(remote))
	for i, v := range remote {
		byID[v.ID] = i
	}
	remote, err = g.addRegisteredDownloads(ctx, remote, byID)
	if err != nil {
		return nil, err
	}
	for i := range remote {
		if remote[i].Downloaded && remote[i].Duration <= 0 {
			meta, err := g.metadata(ctx, remote[i].Path)
			if err != nil {
				return nil, err
			}
			remote[i].Duration = meta.Duration
			if meta.Tags["title"] != "" {
				remote[i].Title = meta.Tags["title"]
			}
			remote[i].Channel = meta.Tags["artist"]
		}
		state.attach(&remote[i])
	}
	items := slices.Clone(remote)
	entries, err := g.collectFiles(ctx)
	if err != nil {
		return nil, err
	}
	localReplays := make(map[string]bool)
	for _, file := range entries {
		metadata, err := g.metadata(ctx, file.Path)
		if err != nil {
			return nil, err
		}
		v := g.localVideo(file, metadata, remote, byID)
		if twitchID.MatchString(v.SourceID) {
			localReplays[v.SourceID] = true
		}
		state.attach(&v)
		items = append(items, v)
	}
	if err := g.groupYouTubeSeries(ctx, profile, items); err != nil {
		return nil, err
	}
	return slices.DeleteFunc(items, func(v video) bool { return localReplays[v.ID] }), nil
}

func (g *Gateway) library(r *http.Request) (any, error) {
	profile, err := activeProfile(r.Context(), g.db)
	if err != nil {
		return nil, err
	}
	return g.catalogue(r.Context(), profile)
}

func (g *Gateway) details(r *http.Request) (any, error) {
	return g.detailsWithYouTube(r, g.lookupYouTubeDetail)
}

func (g *Gateway) detailsWithYouTube(r *http.Request, lookup func(context.Context, string) ([]media.YouTubeVideo, error)) (any, error) {
	id := r.URL.Query().Get("id")
	if id == "" {
		return nil, clientError("Vidéo introuvable.")
	}
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	items, err := g.catalogue(ctx, profile)
	if err != nil {
		return nil, err
	}
	for _, v := range items {
		if v.Local && (v.ID == id || v.SourceID == id) {
			return v, nil
		}
	}
	for _, v := range items {
		if v.ID == id {
			return v, nil
		}
	}
	if twitchID.MatchString(id) {
		v, err := g.fetchTwitch(ctx, id)
		if err != nil {
			return nil, err
		}
		state, err := g.profileState(ctx, profile)
		if err != nil {
			return nil, err
		}
		state.attach(&v)
		return v, nil
	}
	if youtubeID.MatchString(id) {
		return g.fetchYouTubeDetail(ctx, profile, id, lookup)
	}
	return nil, clientError("Vidéo introuvable.")
}

func (g *Gateway) lookupYouTubeDetail(ctx context.Context, id string) ([]media.YouTubeVideo, error) {
	client, err := g.youtubeCatalogueClient(ctx)
	if err != nil {
		return nil, err
	}
	return client.Videos(ctx, []string{id})
}

func (g *Gateway) fetchYouTubeDetail(ctx context.Context, profile, id string, lookup func(context.Context, string) ([]media.YouTubeVideo, error)) (video, error) {
	request, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	items, err := lookup(request, id)
	if errors.Is(err, media.ErrYouTubeCredentials) {
		return video{}, clientError("Connecte ton compte Google pour retrouver cette fiche YouTube.")
	}
	if err != nil {
		return video{}, clientError("La fiche YouTube est momentanément indisponible.")
	}
	for _, entry := range items {
		if entry.ID != id {
			continue
		}
		// An explicit opening from viewing history may show a Short. Keep it
		// out of the catalogue and its series unless it passes the usual filter.
		if eligibleYouTubeVideo(entry) {
			if err := withWrite(ctx, g.db, func(tx *sql.Tx) error {
				return storeYouTubeVideo(ctx, tx, entry, epoch(time.Now()))
			}); err != nil {
				return video{}, err
			}
		}
		state, err := g.profileState(ctx, profile)
		if err != nil {
			return video{}, err
		}
		v := fromYouTube(entry)
		state.attach(&v)
		return v, nil
	}
	return video{}, clientError("Vidéo introuvable.")
}

func (g *Gateway) watchlist(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	items := []video{}
	err = queryRows(ctx, g.db, `select id,coalesce(title,''),coalesce(thumb,''),coalesce(duration,0),coalesce(channel,''),added
		from watchlist_profile where profile=? order by added desc`, []any{profile}, func(rows *sql.Rows) error {
		var v video
		if err := rows.Scan(&v.ID, &v.Title, &v.Thumbnail, &v.Duration, &v.Channel, &v.AddedAt); err != nil {
			return err
		}
		v.Watchlisted = true
		items = append(items, v)
		return nil
	})
	return items, err
}

func (g *Gateway) updateWatchlist(r *http.Request) (any, error) {
	input, err := body[struct {
		ID     string  `json:"id"`
		Title  string  `json:"title"`
		Thumb  string  `json:"thumbnail"`
		Length float64 `json:"duration"`
		Artist string  `json:"channel"`
		Remove bool    `json:"remove"`
	}](r)
	if err != nil {
		return nil, err
	}
	if input.ID == "" || len(input.ID) > 4096 {
		return nil, clientError("Vidéo introuvable.")
	}
	ctx := r.Context()
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		profile, err := activeProfile(ctx, tx)
		if err != nil {
			return err
		}
		if input.Remove {
			_, err := tx.ExecContext(ctx, "delete from watchlist_profile where profile=? and id=?", profile, input.ID)
			return err
		}
		var cachedTitle, cachedThumb, cachedArtist string
		var cachedLength float64
		err = tx.QueryRowContext(ctx, "select coalesce(title,''),coalesce(thumb,''),coalesce(duration,0),coalesce(channel,'') from videos where id=?",
			input.ID).Scan(&cachedTitle, &cachedThumb, &cachedLength, &cachedArtist)
		if err == nil {
			input.Title, input.Thumb, input.Length, input.Artist = cachedTitle, cachedThumb, cachedLength, cachedArtist
		} else if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if input.Title == "" {
			input.Title = "Vidéo"
		}
		_, err = tx.ExecContext(ctx, "insert or replace into watchlist_profile values(?,?,?,?,?,?,?)",
			profile, input.ID, input.Title, input.Thumb, input.Length, input.Artist, epoch(time.Now()))
		return err
	})
	return reply{"ok": true, "saved": !input.Remove}, err
}
