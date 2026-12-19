package gateway

import (
	"cmp"
	"container/heap"
	"context"
	"errors"
	"math"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

const (
	historyPageSize = 36
	historyScanSize = historyPageSize * 4
)

type historyItem struct {
	video
	HistoryAt     float64 `json:"history_at"`
	HistorySource string  `json:"history_source"`
}

type historyPageOptions struct {
	source       string
	before       string
	includeShort bool
}

type historyEvent struct {
	id     string
	at     float64
	source string
}

func compareHistory(a, b historyEvent) int {
	if order := cmp.Compare(a.at, b.at); order != 0 {
		return order
	}
	return strings.Compare(a.id, b.id)
}

type historyWindow []historyEvent

func (w historyWindow) Len() int           { return len(w) }
func (w historyWindow) Less(i, j int) bool { return compareHistory(w[i], w[j]) < 0 }
func (w historyWindow) Swap(i, j int)      { w[i], w[j] = w[j], w[i] }
func (w *historyWindow) Push(x any)        { *w = append(*w, x.(historyEvent)) }
func (w *historyWindow) Pop() any {
	last := len(*w) - 1
	event := (*w)[last]
	*w = (*w)[:last]
	return event
}

func (g *Gateway) viewingHistory(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	state, err := g.profileState(ctx, profile)
	if err != nil {
		return nil, err
	}
	items, err := g.catalogueWithState(ctx, profile, state)
	if err != nil {
		return nil, err
	}
	query := r.URL.Query()
	options := historyPageOptions{query.Get("source"), query.Get("before"), query.Get("shorts") == "1"}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	page, next := historyPage(ctx, options, items, state.watchedYT, g.historyMetadata)
	return reply{"profile": profile, "items": page, "next_cursor": next}, nil
}

func historyPage(ctx context.Context, options historyPageOptions, items []video, youtube map[string]float64,
	lookup func(context.Context, []string) ([]media.YouTubeVideo, error)) ([]historyItem, *string) {
	known := make(map[string]video, len(items))
	local := make(map[string]float64)
	for _, v := range items {
		key := v.identity()
		prior, found := known[key]
		if !found || (v.Local && !prior.Local) || (v.Downloaded && !prior.offline()) {
			known[key] = v
		}
		if options.source != "youtube" {
			watched := v.FinishedAt
			if v.Progress != nil && v.Progress.Position > 5 {
				watched = max(watched, v.Progress.Updated)
			}
			if watched > 0 {
				local[key] = max(local[key], watched)
			}
		}
	}
	limitDate, limitID := historyCursor(options.before)
	before := historyEvent{id: limitID, at: limitDate}
	window := make(historyWindow, 0, historyScanSize+1)
	// Retain the newest candidates before the cursor, plus one to detect another page.
	keep := func(event historyEvent) {
		if compareHistory(event, before) >= 0 {
			return
		}
		if len(window) < cap(window) {
			heap.Push(&window, event)
		} else if compareHistory(event, window[0]) > 0 {
			window[0] = event
			heap.Fix(&window, 0)
		}
	}
	if options.source != "local" {
		for id, watched := range youtube {
			if watched >= local[id] {
				keep(historyEvent{id, watched, "youtube"})
			}
		}
	}
	for id, watched := range local {
		if options.source == "local" || watched > youtube[id] {
			keep(historyEvent{id, watched, "local"})
		}
	}
	slices.SortFunc(window, func(a, b historyEvent) int { return compareHistory(b, a) })

	result := make([]historyItem, 0, min(len(window), historyPageSize))
	examined := 0
	for batch := range slices.Chunk(window[:min(len(window), historyScanSize)], historyPageSize) {
		remote := map[string]video{}
		var missing []string
		for _, event := range batch {
			if _, found := known[event.id]; !found && youtubeID.MatchString(event.id) {
				missing = append(missing, event.id)
			}
		}
		if len(missing) > 0 && lookup != nil {
			records, err := lookup(ctx, missing)
			if err != nil {
				// Keep watch events visible when account metadata is unavailable.
				lookup = nil
			}
			for _, record := range records {
				remote[record.ID] = fromYouTube(record)
			}
		}
		for _, event := range batch {
			examined++
			v, found := known[event.id]
			if !found {
				v, found = remote[event.id]
				if found && !options.includeShort && (v.Duration > 0 && v.Duration <= 180 || shorts.MatchString(v.Title)) {
					continue
				}
				if !found {
					v = video{ID: event.id, Title: "Vidéo YouTube", Channel: "YouTube"}
				}
			}
			v.YouTubeWatchedAt = youtube[event.id]
			result = append(result, historyItem{v, event.at, event.source})
			if len(result) == historyPageSize {
				break
			}
		}
		if len(result) == historyPageSize {
			break
		}
	}
	if examined > 0 && examined < len(window) {
		last := window[examined-1]
		cursor := strconv.FormatFloat(last.at, 'g', -1, 64) + ":" + last.id
		return result, &cursor
	}
	return result, nil
}

func (g *Gateway) historyMetadata(ctx context.Context, ids []string) ([]media.YouTubeVideo, error) {
	client, err := g.youtubeCatalogueClient(ctx)
	if errors.Is(err, media.ErrYouTubeCredentials) {
		return nil, err
	}
	if err != nil {
		return nil, err
	}
	return client.Videos(ctx, ids)
}

func historyCursor(cursor string) (float64, string) {
	raw, id, valid := strings.Cut(cursor, ":")
	if value, err := strconv.ParseFloat(raw, 64); valid && err == nil && value > 0 &&
		!math.IsInf(value, 0) && !math.IsNaN(value) && id != "" {
		return value, id
	}
	return math.MaxFloat64, ""
}
