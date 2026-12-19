package gateway

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"net/http"
	"slices"
	"strconv"
	"strings"
)

type videoChoice struct {
	video
	Start      float64 `json:"start"`
	PlaylistID string  `json:"playlist_id,omitempty"`
	Position   *int    `json:"position,omitempty"`
}

func choice(v video) videoChoice {
	value := videoChoice{video: v}
	if v.Progress != nil && v.Progress.Duration-v.Progress.Position > 30 &&
		v.Progress.Updated > max(v.FinishedAt, v.YouTubeWatchedAt) {
		value.Start = v.Progress.Position
	}
	return value
}

func (g *Gateway) next(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	items, err := g.catalogue(ctx, profile)
	if err != nil {
		return nil, err
	}
	parameters := r.URL.Query()
	id := parameters.Get("id")
	byIdentity := make(map[string]video, len(items))
	var current video
	for _, v := range items {
		key := v.identity()
		existing, found := byIdentity[key]
		if !found || (v.Local && !existing.Local) || (v.Downloaded && !existing.offline()) {
			byIdentity[key] = v
		}
		if v.ID == id {
			current = v
		}
	}
	if current.ID == "" {
		current = byIdentity[id]
	}
	if current.ID == "" {
		current.ID = id
	}
	var following *videoChoice
	if position, err := strconv.Atoi(parameters.Get("position")); err == nil && parameters.Get("playlist") != "" {
		following, err = g.followPlaylist(ctx, profile, parameters.Get("playlist"), position, current.identity(), byIdentity)
		if err != nil {
			return nil, err
		}
	}
	if following == nil && current.SeriesID != "" && current.SeriesPosition > 0 {
		for _, video := range byIdentity {
			if video.SeriesID == current.SeriesID && video.SeriesPosition > current.SeriesPosition &&
				(following == nil || video.SeriesPosition < following.SeriesPosition) {
				candidate := choice(video)
				following = &candidate
			}
		}
	}
	exclude := ""
	if following != nil {
		exclude = following.identity()
	}
	alternatives := []videoChoice{}
	related := parameters.Get("related") == "1"
	themed := false
	if id != "" && (related || following == nil || (current.offline() && !following.offline())) {
		alternatives, themed = recommendations(byIdentity, current, exclude, related)
	}
	return reply{"next": following, "recommendations": alternatives, "themed": themed}, nil
}

func (g *Gateway) followPlaylist(ctx context.Context, profile, playlist string, position int, current string, videos map[string]video) (*videoChoice, error) {
	var nextID string
	var nextPosition int
	err := g.db.QueryRowContext(ctx, `select i.video,i.position from youtube_playlist_items i
		where i.profile=? and i.playlist=? and i.position>?
		and exists(select 1 from youtube_playlist_items earlier where earlier.profile=i.profile
			and earlier.playlist=i.playlist and earlier.position=? and earlier.video=?)
		order by i.position limit 1`, profile, playlist, position, position, current).Scan(&nextID, &nextPosition)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	v, found := videos[nextID]
	if !found {
		return nil, nil
	}
	result := choice(v)
	result.PlaylistID, result.Position = playlist, &nextPosition
	return &result, nil
}

type recommendation struct {
	video video
	rank  [5]int
}

func recommendations(byIdentity map[string]video, current video, exclude string, related bool) ([]videoChoice, bool) {
	candidates := make([]recommendation, 0, len(byIdentity))
	themed := false
	for key, v := range byIdentity {
		if key == current.identity() || key == exclude || (current.SeriesID != "" && v.SeriesID == current.SeriesID) {
			continue
		}
		shared := sharedCategory(current, v)
		if related && shared > 0 {
			themed = true
		}
		candidate := recommendation{video: v, rank: [5]int{
			priority(!current.offline() || v.offline()),
			priority(v.FinishedAt == 0 && v.YouTubeWatchedAt == 0),
			-shared,
			priority(current.Channel != "" && strings.EqualFold(current.Channel, v.Channel)),
			priority(v.Watchlisted || v.offline()),
		}}
		candidates = append(candidates, candidate)
	}
	if themed {
		candidates = slices.DeleteFunc(candidates, func(candidate recommendation) bool { return candidate.rank[2] == 0 })
	}
	slices.SortFunc(candidates, func(a, b recommendation) int {
		for i, value := range a.rank {
			if order := cmp.Compare(value, b.rank[i]); order != 0 {
				return order
			}
		}
		if order := naturalCompare(a.video.Title, b.video.Title); order != 0 {
			return order
		}
		return strings.Compare(a.video.ID, b.video.ID)
	})
	limit := 4
	if related {
		limit = 12
	}
	values := make([]videoChoice, 0, min(limit, len(candidates)))
	for _, item := range candidates[:min(limit, len(candidates))] {
		values = append(values, choice(item.video))
	}
	return values, themed
}

func sharedCategory(a, b video) int {
	shared := 0
	if a.Genre != "" && strings.EqualFold(a.Genre, b.Genre) {
		shared++
	}
	seen := make(map[string]bool)
	for _, tag := range a.Tags {
		value := strings.ToLower(tag)
		if seen[value] {
			continue
		}
		seen[value] = true
		switch value {
		case "", "youtube", "video", "shorts", "vlog":
			continue
		}
		if slices.ContainsFunc(b.Tags, func(other string) bool { return strings.EqualFold(tag, other) }) {
			shared++
		}
	}
	return shared
}

func priority(preferred bool) int {
	if preferred {
		return 0
	}
	return 1
}
