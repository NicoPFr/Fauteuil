package gateway

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

var playlistID = regexp.MustCompile(`^[A-Za-z0-9_-]{10,120}$`)

func parsePlaylistID(raw string) string {
	raw = strings.TrimSpace(raw)
	if playlistID.MatchString(raw) {
		return raw
	}
	link, err := url.Parse(raw)
	if err != nil || link.User != nil || (link.Scheme != "https" && link.Scheme != "http") {
		return ""
	}
	switch strings.ToLower(link.Hostname()) {
	case "youtube.com", "www.youtube.com", "m.youtube.com", "youtu.be":
		if id := link.Query().Get("list"); playlistID.MatchString(id) {
			return id
		}
	}
	return ""
}

type playlistSummary struct {
	ID          string  `json:"id"`
	Title       string  `json:"title"`
	Description string  `json:"description"`
	Thumbnail   string  `json:"thumbnail"`
	Channel     string  `json:"channel"`
	Total       int     `json:"total"`
	LoadedAt    float64 `json:"loaded_at"`
}

type playlistItem struct {
	video
	Position int `json:"position"`
}

const playlistColumns = "id, coalesce(title,''), coalesce(description,''), coalesce(thumbnail,''), coalesce(channel,''), coalesce(total,0), loaded_at"

func (p *playlistSummary) scan(row interface{ Scan(...any) error }) error {
	return row.Scan(&p.ID, &p.Title, &p.Description, &p.Thumbnail, &p.Channel, &p.Total, &p.LoadedAt)
}

func (g *Gateway) playlists(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	result := []playlistSummary{}
	err = queryRows(ctx, g.db, "select "+playlistColumns+" from youtube_playlists where profile=? order by title collate nocase",
		[]any{profile}, func(rows *sql.Rows) error {
			var item playlistSummary
			if err := item.scan(rows); err != nil {
				return err
			}
			result = append(result, item)
			return nil
		})
	return reply{"items": result}, err
}

type playlistSource interface {
	Playlist(context.Context, string) (media.YouTubePlaylist, error)
	PlaylistVideos(context.Context, string, string) (media.YouTubeVideoPage, error)
}

func (g *Gateway) playlistClient(ctx context.Context) (*media.YouTubeClient, error) {
	client, err := g.youtubeCatalogueClient(ctx)
	if err != nil {
		return nil, clientError("Connecte ton compte Google pour actualiser les playlists YouTube.")
	}
	return client, nil
}

func (g *Gateway) playlist(r *http.Request) (any, error) {
	return g.openPlaylist(r.Context(), parsePlaylistID(r.URL.Query().Get("id")), r.URL.Query().Get("refresh") == "1")
}

func (g *Gateway) importPlaylist(r *http.Request) (any, error) {
	input, err := body[struct {
		URL string `json:"url"`
		ID  string `json:"id"`
	}](r)
	if err != nil {
		return nil, err
	}
	if input.URL == "" {
		input.URL = input.ID
	}
	return g.openPlaylist(r.Context(), parsePlaylistID(input.URL), true)
}

func (g *Gateway) openPlaylist(ctx context.Context, id string, refresh bool) (any, error) {
	if id == "" {
		return nil, clientError("Lien de playlist invalide.")
	}
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	var item playlistSummary
	query := "select " + playlistColumns + " from youtube_playlists where profile=? and id=?"
	err = item.scan(g.db.QueryRowContext(ctx, query, profile, id))
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	if refresh || item.LoadedAt == 0 {
		client, refreshErr := g.playlistClient(ctx)
		if refreshErr == nil {
			refreshErr = g.refreshPlaylist(ctx, client, profile, id)
		}
		if refreshErr == nil {
			if err := item.scan(g.db.QueryRowContext(ctx, query, profile, id)); err != nil {
				return nil, err
			}
		} else if item.LoadedAt == 0 || refresh {
			return nil, refreshErr
		}
	}

	items, err := g.catalogue(ctx, profile)
	if err != nil {
		return nil, err
	}
	byID := make(map[string]video)
	for _, v := range items {
		if current, registered := byID[v.identity()]; !registered || !current.offline() {
			byID[v.identity()] = v
		}
	}
	videos := []playlistItem{}
	err = queryRows(ctx, g.db, "select video,position from youtube_playlist_items where profile=? and playlist=? order by position",
		[]any{profile, id}, func(rows *sql.Rows) error {
			var id string
			var position int
			if err := rows.Scan(&id, &position); err != nil {
				return err
			}
			if v, ok := byID[id]; ok {
				videos = append(videos, playlistItem{v, position})
			}
			return nil
		})
	return struct {
		playlistSummary
		Items []playlistItem `json:"items"`
	}{item, videos}, err
}

func (g *Gateway) refreshPlaylist(ctx context.Context, source playlistSource, profile, id string) error {
	ctx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	info, err := source.Playlist(ctx, id)
	if err != nil || info.ID != id {
		return clientError("La playlist YouTube n’a pas pu être ouverte.")
	}
	videos := make(map[int]media.YouTubeVideo)
	seen := map[string]bool{}
	for page := ""; !seen[page]; {
		seen[page] = true
		response, err := source.PlaylistVideos(ctx, id, page)
		if err != nil {
			return clientError("La playlist YouTube n’a pas pu être chargée en entier.")
		}
		for _, v := range response.Items {
			if v.Position != nil && *v.Position >= 0 && eligibleYouTubeVideo(v) {
				videos[*v.Position] = v
			}
		}
		page = response.NextPageToken
		if page == "" {
			return withWrite(ctx, g.db, func(tx *sql.Tx) error {
				return savePlaylist(ctx, tx, profile, info, videos)
			})
		}
	}
	return clientError("YouTube a renvoyé une page de playlist en double.")
}

func savePlaylist(ctx context.Context, tx *sql.Tx, profile string, info media.YouTubePlaylist, videos map[int]media.YouTubeVideo) error {
	now := epoch(time.Now())
	if _, err := tx.ExecContext(ctx, `insert into youtube_playlists values(?,?,?,?,?,?,?,?,?)
		on conflict(profile,id) do update set title=excluded.title,description=excluded.description,thumbnail=excluded.thumbnail,
		channel=excluded.channel,total=excluded.total,loaded_at=excluded.loaded_at`,
		profile, info.ID, info.Title, info.Description, info.Thumbnail, info.Channel, info.Count, now, nil); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "delete from youtube_playlist_items where profile=? and playlist=?", profile, info.ID); err != nil {
		return err
	}
	for position, v := range videos {
		if err := storeYouTubeVideo(ctx, tx, v, now); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "insert into youtube_playlist_items values(?,?,?,?)", profile, info.ID, position, v.ID); err != nil {
			return err
		}
	}
	return nil
}

func (g *Gateway) syncPlaylists(r *http.Request) (any, error) {
	ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
	defer cancel()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	client, err := g.playlistClient(ctx)
	if err != nil {
		return nil, err
	}
	items := []media.YouTubePlaylist{}
	seen := map[string]bool{}
	for page := ""; !seen[page]; {
		seen[page] = true
		result, err := client.AccountPlaylists(ctx, page)
		if err != nil {
			return nil, clientError("Les playlists de ton compte YouTube n’ont pas pu être chargées.")
		}
		items = append(items, result.Items...)
		page = result.NextPageToken
		if page == "" {
			err := withWrite(ctx, g.db, func(tx *sql.Tx) error {
				now := epoch(time.Now())
				for _, item := range items {
					if _, err := tx.ExecContext(ctx, `insert into youtube_playlists values(?,?,?,?,?,?,?,0,?)
						on conflict(profile,id) do update set title=excluded.title,description=excluded.description,
						thumbnail=excluded.thumbnail,channel=excluded.channel,total=excluded.total,synced_at=excluded.synced_at`,
						profile, item.ID, item.Title, item.Description, item.Thumbnail, item.Channel, item.Count, now); err != nil {
						return err
					}
				}
				return nil
			})
			return reply{"ok": true, "count": len(items)}, err
		}
	}
	return nil, clientError("YouTube a renvoyé une page de playlists en double.")
}
