package gateway

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

const youtubeShortsHidden = clientError("Les vidéos YouTube de 3 minutes ou moins et les Shorts sont masqués.")

func (g *Gateway) youtubeCatalogueClient(ctx context.Context) (*media.YouTubeClient, error) {
	token, err := g.googleAccessToken(ctx, "")
	switch {
	case err != nil:
		return nil, err
	case token == "":
		return nil, media.ErrYouTubeCredentials
	default:
		return media.NewYouTubeAuthorizedClient("", token), nil
	}
}

func (g *Gateway) search(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	term := strings.Join(strings.Fields(r.URL.Query().Get("q")), " ")
	if term == "" {
		return []video{}, nil
	}
	if link := youtubeSourceURL(term); link != nil && !strings.EqualFold(link.Hostname(), "youtu.be") &&
		strings.HasPrefix(link.Path, "/shorts/") {
		return nil, youtubeShortsHidden
	}
	replay, err := media.ParseTwitchLink(term)
	if err != nil {
		return nil, replayError(err)
	}
	items, err := g.catalogue(ctx, profile)
	if err != nil {
		return nil, err
	}
	if replay != "" {
		return g.searchTwitch(ctx, profile, replay, items)
	}

	id := sourceID(term)
	if youtubeID.MatchString(term) {
		id = term
	}
	lookup, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	return g.searchYouTube(ctx, profile, term, id, items, func() ([]media.YouTubeVideo, error) {
		client, err := g.youtubeCatalogueClient(lookup)
		if err != nil {
			return nil, err
		}
		if id != "" {
			return client.Videos(lookup, []string{id})
		}
		page, err := client.Search(lookup, term, "")
		return page.Items, err
	})
}

func (g *Gateway) searchYouTube(ctx context.Context, profile, term, id string, items []video, lookup func() ([]media.YouTubeVideo, error)) ([]video, error) {
	needle := strings.ToLower(term)
	matches := []video{}
	byID := make(map[string]video, len(items))
	for _, v := range items {
		key := v.identity()
		if previous, found := byID[key]; !found || !previous.offline() {
			byID[key] = v
		}
		if id == "" && strings.Contains(strings.ToLower(v.Title+" "+v.Channel+" "+v.Collection+" "+strings.Join(v.Tags, " ")), needle) {
			matches = append(matches, v)
		}
	}
	if id != "" {
		if v, found := byID[id]; found {
			return []video{v}, nil
		}
	}
	sources, err := lookup()
	if err != nil {
		if len(matches) > 0 {
			return matches, g.rememberSearch(ctx, profile, term, matches)
		}
		if errors.Is(err, media.ErrYouTubeCredentials) {
			return nil, clientError("Connecte ton compte Google pour effectuer une recherche sur YouTube.")
		}
		return nil, clientError("La recherche YouTube est momentanément indisponible.")
	}
	state, err := g.profileState(ctx, profile)
	if err != nil {
		return nil, err
	}
	result := []video{}
	accepted := make([]media.YouTubeVideo, 0, len(sources))
	seen := make(map[string]bool)
	for _, entry := range sources {
		if !youtubeID.MatchString(entry.ID) || seen[entry.ID] {
			continue
		}
		if entry.Duration <= 180 || shorts.MatchString(entry.Title) {
			if id == entry.ID {
				return nil, youtubeShortsHidden
			}
			continue
		}
		v, exists := byID[entry.ID]
		if !exists || !v.offline() {
			v = fromYouTube(entry)
			state.attach(&v)
		}
		result = append(result, v)
		accepted = append(accepted, entry)
		seen[entry.ID] = true
	}
	if len(accepted) > 0 {
		if err := withWrite(ctx, g.db, func(tx *sql.Tx) error {
			now := epoch(time.Now())
			for _, entry := range accepted {
				if err := storeYouTubeVideo(ctx, tx, entry, now); err != nil {
					return err
				}
			}
			return nil
		}); err != nil {
			return nil, err
		}
	}
	if id != "" {
		if len(result) == 0 {
			return nil, clientError("Vidéo introuvable.")
		}
		return result, nil
	}
	for _, v := range matches {
		if key := v.identity(); !seen[key] {
			result = append(result, byID[key])
			seen[key] = true
		}
	}
	return result, g.rememberSearch(ctx, profile, term, result)
}

func storeYouTubeVideo(ctx context.Context, tx *sql.Tx, v media.YouTubeVideo, now float64) error {
	if v.Tags == nil {
		v.Tags = []string{}
	}
	tags, err := json.Marshal(v.Tags)
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `insert into videos(id,title,thumb,duration,channel,genre,tags,channel_id,published_at)
		values(?,?,?,?,?,?,?,?,?) on conflict(id) do update set title=excluded.title,
		thumb=coalesce(nullif(excluded.thumb,''),videos.thumb), duration=excluded.duration,
		channel=coalesce(nullif(excluded.channel,''),videos.channel), genre=coalesce(nullif(excluded.genre,''),videos.genre),
		tags=coalesce(nullif(excluded.tags,'[]'),videos.tags), channel_id=coalesce(nullif(excluded.channel_id,''),videos.channel_id),
		published_at=coalesce(nullif(excluded.published_at,''),videos.published_at)`,
		v.ID, v.Title, v.Thumbnail, v.Duration, v.Channel, v.Genre, string(tags), v.ChannelID, v.PublishedAt); err != nil {
		return err
	}
	if v.Description == "" {
		return nil
	}
	_, err = tx.ExecContext(ctx, `insert into video_synopses(id,description,fetched_at) values(?,?,?)
		on conflict(id) do update set description=excluded.description,fetched_at=excluded.fetched_at`,
		v.ID, v.Description, now)
	return err
}

type recentSearch struct {
	Term string   `json:"term"`
	IDs  []string `json:"ids"`
}

func (g *Gateway) rememberSearch(ctx context.Context, profile, term string, items []video) error {
	if len(items) == 0 {
		return nil
	}
	ids := make([]string, 0, len(items))
	seen := make(map[string]bool, len(items))
	for _, v := range items {
		if !seen[v.ID] {
			ids = append(ids, v.ID)
			seen[v.ID] = true
		}
	}
	data, err := json.Marshal(ids)
	if err != nil {
		return err
	}
	return withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `insert or replace into recent_searches(profile,term_key,term,video_ids,searched_at)
			select id,?,?,?,? from profiles where id=?`, strings.ToLower(term), term, string(data), epoch(time.Now()), profile); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `delete from recent_searches where profile=? and term_key not in
			(select term_key from recent_searches where profile=? order by searched_at desc, term_key limit 6)`, profile, profile)
		return err
	})
}

func (g *Gateway) searchHistory(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	items := []recentSearch{}
	err = queryRows(ctx, g.db, "select term,video_ids from recent_searches where profile=? order by searched_at desc, term_key limit 6",
		[]any{profile}, func(rows *sql.Rows) error {
			var item recentSearch
			var data string
			if err := rows.Scan(&item.Term, &data); err != nil {
				return err
			}
			if json.Unmarshal([]byte(data), &item.IDs) == nil {
				items = append(items, item)
			}
			return nil
		})
	return items, err
}
