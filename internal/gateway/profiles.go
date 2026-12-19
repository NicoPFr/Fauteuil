package gateway

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"net/http"
	"strings"
)

type profile struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Avatar string `json:"avatar"`
}

func (g *Gateway) profiles(r *http.Request) (any, error) {
	ctx := r.Context()
	active, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	rows, err := g.db.QueryContext(ctx, "select id,name,avatar from profiles order by rowid")
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	profiles := []profile{}
	for rows.Next() {
		var current profile
		if err := rows.Scan(&current.ID, &current.Name, &current.Avatar); err != nil {
			return nil, err
		}
		profiles = append(profiles, current)
	}
	return reply{"active": active, "profiles": profiles}, rows.Err()
}

type profileInput struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Avatar string `json:"avatar"`
}

func (g *Gateway) createProfile(r *http.Request) (any, error) {
	request, err := body[profileInput](r)
	if err != nil {
		return nil, err
	}
	name := []rune(strings.TrimSpace(request.Name))
	if len(name) == 0 {
		return nil, clientError("Donne un nom au profil.")
	}
	if len(name) > 40 {
		name = name[:40]
	}
	avatar := request.Avatar
	if avatar == "" {
		avatar = "🍿"
	}
	var entropy [8]byte
	_, _ = rand.Read(entropy[:])
	id := hex.EncodeToString(entropy[:])
	ctx := r.Context()
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, "insert into profiles values(?,?,?)", id, string(name), avatar); err != nil {
			return err
		}
		return setActiveProfile(ctx, tx, id)
	})
	if err == nil {
		g.wakeHistory()
	}
	return reply{"ok": true, "id": id}, err
}

func requireProfile(ctx context.Context, tx *sql.Tx, id string) error {
	var exists int
	err := tx.QueryRowContext(ctx, "select 1 from profiles where id=?", id).Scan(&exists)
	if errors.Is(err, sql.ErrNoRows) {
		return clientError("Profil introuvable.")
	}
	return err
}

func setActiveProfile(ctx context.Context, tx *sql.Tx, id string) error {
	_, err := tx.ExecContext(ctx, "insert or replace into settings values('active_profile',?)", id)
	return err
}

func (g *Gateway) selectProfile(r *http.Request) (any, error) {
	request, err := body[profileInput](r)
	if err != nil {
		return nil, err
	}
	ctx := r.Context()
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if err := requireProfile(ctx, tx, request.ID); err != nil {
			return err
		}
		return setActiveProfile(ctx, tx, request.ID)
	})
	if err == nil {
		g.wakeHistory()
	}
	return reply{"ok": true}, err
}

func (g *Gateway) deleteProfile(r *http.Request) (any, error) {
	request, err := body[profileInput](r)
	if err != nil {
		return nil, err
	}
	if request.ID == "default" {
		return nil, clientError("Le profil Principal ne peut pas être supprimé.")
	}
	ctx := r.Context()
	err = g.purgeHistory(ctx, request.ID, func(tx *sql.Tx) error {
		for _, table := range []string{
			"watchlist_profile", "playback_profile", "recent_searches", "completed_playback",
			"youtube_watch_history", "youtube_history_imports", "hidden_resume", "playback_preferences",
			"youtube_playlists", "youtube_playlist_items", "followed_series", "episode_alerts",
			"episode_alert_baselines", "series_refresh",
		} {
			if _, err := tx.ExecContext(ctx, "delete from "+table+" where profile=?", request.ID); err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, "delete from profiles where id=?", request.ID); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, "update settings set value='default' where key='active_profile' and value=?", request.ID)
		return err
	})
	if err == nil {
		g.wakeHistory()
	}
	return reply{"ok": true}, err
}
