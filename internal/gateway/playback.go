package gateway

import (
	"context"
	"database/sql"
	"errors"
	"math"
	"net/http"
	"strings"
	"time"
)

type playbackSource struct {
	OK          bool    `json:"ok"`
	ID          string  `json:"id,omitempty"`
	Path        string  `json:"path"`
	MediaURL    string  `json:"media_url"`
	SubtitleURL string  `json:"subtitle_url,omitempty"`
	Duration    float64 `json:"duration,omitempty"`
	Progressive bool    `json:"progressive,omitempty"`
	Local       bool    `json:"local"`
	Temporary   bool    `json:"temporary"`
}

func (g *Gateway) fileSource(file videoFile, kept bool) playbackSource {
	id := "local:" + file.path
	if file.downloadID != "" {
		id = file.downloadID
	}
	return playbackSource{
		OK: true, ID: id, Path: file.path, Local: file.downloadID == "",
		Temporary:   file.downloadID != "" && !kept,
		MediaURL:    g.fileURL("/api/media", "path", file.path),
		SubtitleURL: g.fileURL("/api/subtitle", "path", file.path),
	}
}

type playInput struct {
	ID          string  `json:"id"`
	Start       float64 `json:"start"`
	ReadyOnly   bool    `json:"ready_only"`
	WaitForFile bool    `json:"wait_for_file"`
}

func (g *Gateway) play(r *http.Request) (any, error) {
	input, err := body[playInput](r)
	if err != nil {
		return nil, err
	}
	return g.resolvePlayback(r.Context(), input, false)
}

func (g *Gateway) keepDownload(r *http.Request) (any, error) {
	input, err := body[playInput](r)
	if err != nil {
		return nil, err
	}
	input.ReadyOnly, input.WaitForFile = false, true
	return g.resolvePlayback(r.Context(), input, true)
}

func (g *Gateway) resolvePlayback(ctx context.Context, input playInput, keep bool) (any, error) {
	if name, local := strings.CutPrefix(input.ID, "local:"); local {
		file, err := g.approvedVideo(ctx, name)
		if err == nil && file.downloadID == "" {
			return g.fileSource(file, true), nil
		}
		if err != nil && !fileUnavailable(err) {
			return nil, err
		}
		return nil, clientError("Le fichier vidéo local est introuvable.")
	}
	if !youtubeID.MatchString(input.ID) && !twitchID.MatchString(input.ID) {
		return nil, clientError("Identifiant vidéo invalide.")
	}

	var path string
	var kept bool
	err := g.db.QueryRowContext(ctx, "select path,kept from temporary_downloads where id=?", input.ID).Scan(&path, &kept)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	if err == nil {
		file, err := g.approvedVideo(ctx, path)
		if err == nil && file.downloadID == input.ID {
			if keep && !kept {
				if _, err := g.db.ExecContext(ctx, "update temporary_downloads set kept=1 where id=? and path=?", input.ID, path); err != nil {
					return nil, err
				}
				kept = true
			}
			return g.fileSource(file, kept), nil
		}
		if err != nil && !fileUnavailable(err) {
			return nil, err
		}
	}
	if input.ReadyOnly {
		return nil, nil
	}
	items, err := g.catalogue(ctx, "default")
	if err != nil {
		return nil, err
	}
	for _, v := range items {
		if v.Local && v.SourceID == input.ID {
			return g.fileSource(videoFile{path: v.Path}, true), nil
		}
	}
	if twitchID.MatchString(input.ID) {
		return g.playTwitch(ctx, input, keep)
	}
	return nil, clientError("Cette vidéo n’est pas encore disponible dans le service compilé.")
}

type progressInput struct {
	ID       string  `json:"id"`
	Path     string  `json:"path"`
	Position float64 `json:"time"`
	Duration float64 `json:"duration"`
	Closing  bool    `json:"closing"`
	Ended    bool    `json:"ended"`
}

func (g *Gateway) progress(r *http.Request) (any, error) {
	input, err := body[progressInput](r)
	if err != nil {
		return nil, err
	}
	ctx := r.Context()
	if input.ID == "" {
		input.ID = "local:" + input.Path
	}
	duration, streaming := g.activePlayback(input.ID, input.Path)
	if streaming {
		input.Duration = duration
	} else {
		file, err := g.approvedVideo(ctx, input.Path)
		if err != nil {
			if !fileUnavailable(err) {
				return nil, err
			}
			return nil, clientError("Vidéo introuvable.")
		}
		expected := "local:" + file.path
		if file.downloadID != "" {
			expected = file.downloadID
		}
		if input.ID != expected {
			return nil, clientError("Vidéo introuvable.")
		}
	}
	if input.Position < 0 || input.Duration <= 0 ||
		math.IsNaN(input.Position) || math.IsNaN(input.Duration) ||
		math.IsInf(input.Position, 0) || math.IsInf(input.Duration, 0) {
		return nil, clientError("Position de lecture invalide.")
	}
	ended := input.Ended && (!streaming || input.Duration-input.Position <= 2)
	done := ended || (input.Closing && input.Duration-input.Position < 30)
	now := epoch(time.Now())
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		profile, err := activeProfile(ctx, tx)
		if err != nil {
			return err
		}
		if !done {
			_, err := tx.ExecContext(ctx, "insert or replace into playback_profile values(?,?,?,?,?,?)",
				profile, input.ID, input.Path, input.Position, input.Duration, now)
			return err
		}
		if !strings.HasPrefix(input.ID, "local:") {
			if _, err := tx.ExecContext(ctx, `insert or ignore into pending_playback_cleanup(id,path)
				select ?,? where ? or exists(select 1 from temporary_downloads where id=? and path=? and kept=0)`,
				input.ID, input.Path, streaming, input.ID, input.Path); err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, "delete from playback_profile where profile=? and id=?", profile, input.ID); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "insert or replace into completed_playback values(?,?,?)", profile, input.ID, now)
		return err
	})
	if err != nil {
		return nil, err
	}
	if done {
		// The worker may finish before this request records the pending cleanup.
		// Running it here as well lets whichever finishes second remove the copy.
		g.cleanupPlayback(input.ID)
	}
	return reply{"ok": true, "completed": done}, nil
}

func (g *Gateway) hideResume(r *http.Request) (any, error) {
	input, err := body[struct {
		ID     string `json:"id"`
		Hidden *bool  `json:"hidden"`
	}](r)
	if err != nil {
		return nil, err
	}
	if input.ID == "" || len(input.ID) > 4096 || input.Hidden == nil {
		return nil, clientError("Vidéo introuvable.")
	}
	ctx := r.Context()
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		profile, err := activeProfile(ctx, tx)
		if err != nil {
			return err
		}
		if *input.Hidden {
			_, err := tx.ExecContext(ctx, "insert or replace into hidden_resume values(?,?,?)", profile, input.ID, epoch(time.Now()))
			return err
		}
		_, err = tx.ExecContext(ctx, "delete from hidden_resume where profile=? and id=?", profile, input.ID)
		return err
	})
	return reply{"ok": true}, err
}

type preferences struct {
	Profile  string  `json:"profile"`
	Autoplay bool    `json:"autoplay"`
	Speed    float64 `json:"speed"`
}

func loadPreferences(ctx context.Context, tx rowQuery, profile string) (preferences, error) {
	p := preferences{Profile: profile, Autoplay: true, Speed: 1.0}
	err := tx.QueryRowContext(ctx, "select autoplay,speed from playback_preferences where profile=?", profile).Scan(&p.Autoplay, &p.Speed)
	if errors.Is(err, sql.ErrNoRows) {
		err = nil
	}
	return p, err
}

func (g *Gateway) preferences(r *http.Request) (any, error) {
	id, err := activeProfile(r.Context(), g.db)
	if err != nil {
		return nil, err
	}
	return loadPreferences(r.Context(), g.db, id)
}

func (g *Gateway) savePreferences(r *http.Request) (any, error) {
	input, err := body[struct {
		Profile  string   `json:"profile"`
		Autoplay *bool    `json:"autoplay"`
		Speed    *float64 `json:"speed"`
	}](r)
	if err != nil {
		return nil, err
	}
	if input.Speed != nil {
		switch *input.Speed {
		case 0.5, 0.75, 1, 1.25, 1.5, 2:
		default:
			return nil, clientError("Préférence de lecture invalide.")
		}
	}
	ctx := r.Context()
	var saved preferences
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		profile, err := activeProfile(ctx, tx)
		if err != nil {
			return err
		}
		if input.Profile != "" && input.Profile != profile {
			return clientError("Le profil actif a changé.")
		}
		if _, err := tx.ExecContext(ctx, `insert into playback_preferences(profile,autoplay,speed)
			values(?,coalesce(?,1),coalesce(?,1.0)) on conflict(profile) do update set
			autoplay=coalesce(?,playback_preferences.autoplay),speed=coalesce(?,playback_preferences.speed)`,
			profile, input.Autoplay, input.Speed, input.Autoplay, input.Speed); err != nil {
			return err
		}
		saved, err = loadPreferences(ctx, tx, profile)
		return err
	})
	return saved, err
}

func (g *Gateway) streamSource(id, stage, path string, duration float64) playbackSource {
	endpoint := "/api/stream/" + stage
	return playbackSource{OK: true, ID: id, Path: path, Progressive: true, Temporary: true, Duration: duration,
		MediaURL:    endpoint + "/" + g.signature(endpoint, nil) + "/index.m3u8",
		SubtitleURL: g.fileURL("/api/subtitle", "path", path)}
}
