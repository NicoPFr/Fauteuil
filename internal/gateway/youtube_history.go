package gateway

import (
	"context"
	"database/sql"
	"encoding/base64"
	"errors"
	"net/http"
	"sync"

	"github.com/NicoPFr/Fauteuil/internal/historysnapshot"
)

type youtubeHistoryCache struct {
	mu      sync.Mutex
	profile string
	at      float64
	watches map[string]float64
}

func (c *youtubeHistoryCache) clear(profile string) {
	if c.profile == profile {
		c.profile, c.at, c.watches = "", 0, nil
	}
}

func historySnapshotKey(profile string) string { return "youtube-portability-key-" + profile }

// syncedYouTubeWatches keeps one immutable snapshot in memory. The database
// timestamp changes only when the encrypted snapshot is replaced.
func (g *Gateway) syncedYouTubeWatches(ctx context.Context, profile string) (map[string]float64, error) {
	cache := &g.historyCache
	cache.mu.Lock()
	defer cache.mu.Unlock()
	var at float64
	err := g.db.QueryRowContext(ctx, "select synced_at from youtube_portability_history where profile=?", profile).Scan(&at)
	if errors.Is(err, sql.ErrNoRows) {
		cache.clear(profile)
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if cache.profile == profile && cache.at == at && cache.watches != nil {
		return cache.watches, nil
	}
	secret, err := g.google.secrets.get(historySnapshotKey(profile))
	if err != nil || secret == "" {
		return nil, nil
	}
	key, err := base64.StdEncoding.Strict().DecodeString(secret)
	if err != nil {
		return nil, nil
	}
	defer clear(key)
	var encrypted []byte
	err = g.db.QueryRowContext(ctx, `select encrypted from youtube_portability_history
		where profile=? and synced_at=? and length(encrypted)<=?`, profile, at, historysnapshot.MaxCiphertext).Scan(&encrypted)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	watches, err := historysnapshot.Open(encrypted, key)
	if err != nil {
		return nil, nil
	}
	cache.profile, cache.at, cache.watches = profile, at, watches
	return watches, nil
}

func (g *Gateway) youtubeWatches(ctx context.Context, profile string) (map[string]float64, error) {
	synced, err := g.syncedYouTubeWatches(ctx, profile)
	if err != nil {
		return nil, err
	}
	watches := make(map[string]float64)
	err = queryRows(ctx, g.db, "select id,watched_at from youtube_watch_history where profile=?", []any{profile}, func(rows *sql.Rows) error {
		var id string
		var at float64
		if err := rows.Scan(&id, &at); err != nil {
			return err
		}
		if youtubeID.MatchString(id) && at > 0 {
			watches[id] = at
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if len(watches) == 0 {
		return synced, nil
	}
	for id, at := range synced {
		if at > watches[id] {
			watches[id] = at
		}
	}
	return watches, nil
}

type googleHistoryStatus struct {
	Profile          string   `json:"profile"`
	SyncedAt         *float64 `json:"synced_at"`
	SyncedVideoCount int      `json:"synced_video_count"`
	SyncState        string   `json:"sync_state"`
	SyncMessage      string   `json:"sync_message"`
	ImportedAt       *float64 `json:"imported_at"`
	VideoCount       int      `json:"video_count"`
}

func (g *Gateway) readGoogleHistoryStatus(ctx context.Context, profile string) (googleHistoryStatus, error) {
	status := googleHistoryStatus{Profile: profile, SyncState: "idle"}
	var state, job string
	err := g.db.QueryRowContext(ctx, `select local.imported_at,coalesce(local.video_count,0),synced.synced_at,
		coalesce(synced.video_count,0),coalesce(j.state,''),coalesce(j.job_id,''),coalesce(j.message,'')
		from profiles p left join youtube_history_imports local on p.id=local.profile
		left join youtube_portability_history synced on p.id=synced.profile
		left join youtube_portability_jobs j on p.id=j.profile where p.id=?`, profile).
		Scan(&status.ImportedAt, &status.VideoCount, &status.SyncedAt, &status.SyncedVideoCount, &state, &job, &status.SyncMessage)
	if err != nil {
		return status, err
	}
	switch {
	case state == "":
	case state == "expired" || state == "one_time":
		status.SyncState = state
	case status.SyncMessage != "":
		status.SyncState = "error"
	case job != "" || status.SyncedAt == nil:
		status.SyncState = "syncing"
	default:
		status.SyncState = "ready"
	}
	return status, nil
}

func (g *Gateway) googleWatchHistory(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	return g.readGoogleHistoryStatus(ctx, profile)
}

func (g *Gateway) disconnectWatchHistory(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	if err := g.purgeHistory(ctx, profile, nil); err != nil {
		return nil, err
	}
	return g.readGoogleHistoryStatus(ctx, profile)
}

func (g *Gateway) purgeHistory(ctx context.Context, profile string, change func(*sql.Tx) error) error {
	auth := g.google
	auth.mu.Lock()
	defer auth.mu.Unlock()
	cache := &g.historyCache
	cache.mu.Lock()
	defer cache.mu.Unlock()
	known := []string{historyGoogleSecret(profile), historySnapshotKey(profile)}
	removed := make(map[string]string, len(known))
	secrets := auth.secrets
	err := withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if err := requireProfile(ctx, tx, profile); err != nil {
			return err
		}
		var registered bool
		if err := tx.QueryRowContext(ctx, `select exists(select 1 from youtube_portability_jobs where profile=?)
		or exists(select 1 from youtube_portability_history where profile=?)`, profile, profile).Scan(&registered); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "delete from youtube_portability_jobs where profile=?", profile); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "delete from youtube_portability_history where profile=?", profile); err != nil {
			return err
		}
		if change != nil {
			if err := change(tx); err != nil {
				return err
			}
		}
		if !registered {
			return nil
		}
		for _, name := range known {
			previous, err := secrets.get(name)
			if err != nil {
				return googleKeychainError()
			}
			if previous == "" {
				continue
			}
			if err := secrets.remove(name); err != nil {
				return googleKeychainError()
			}
			removed[name] = previous
		}
		return nil
	})
	if err != nil {
		for _, name := range known {
			if previous, found := removed[name]; found {
				err = errors.Join(err, restoreSecret(secrets, name, previous))
			}
		}
		return err
	}
	if auth.attempt != nil && auth.attempt.history == profile {
		auth.replaceAttempt(nil)
	}
	cache.clear(profile)
	return nil
}
