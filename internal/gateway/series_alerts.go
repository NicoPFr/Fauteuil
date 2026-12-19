package gateway

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
)

type episodeAlert struct {
	ID          string  `json:"id"`
	SeriesTitle string  `json:"series_title"`
	DetectedAt  float64 `json:"detected_at"`
	Read        bool    `json:"read"`
	Delivered   bool    `json:"delivered"`
	Video       video   `json:"video"`
}

func insertEpisodeAlert(ctx context.Context, tx *sql.Tx, profile, id, title string, slot episodeSlot, now float64) error {
	_, err := tx.ExecContext(ctx, `insert or ignore into episode_alerts
		(profile,video_id,series_title,season,episode,detected_at)
		select ?,?,?,nullif(?,0),nullif(?,0),? where exists(select 1 from profiles where id=?)`,
		profile, id, title, slot.season, slot.number, now, profile)
	return err
}

func (g *Gateway) episodeAlerts(r *http.Request) (any, error) {
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	return g.episodeAlertFeed(ctx, profile)
}

func (g *Gateway) episodeAlertFeed(ctx context.Context, profile string) (any, error) {
	items := []episodeAlert{}
	err := queryRows(ctx, g.db, `select a.video_id,a.series_title,a.detected_at,a.read_at is not null,
		a.delivered_at is not null,coalesce(a.season,0),a.episode,coalesce(v.title,''),coalesce(v.thumb,''),
		coalesce(v.duration,0),coalesce(v.channel,''),v.channel_id,v.genre,v.tags,v.published_at
		from episode_alerts a join videos v on v.id=a.video_id where a.profile=?
		order by a.detected_at desc,a.video_id limit 50`, []any{profile}, func(rows *sql.Rows) error {
		var entry episodeAlert
		var number sql.NullInt64
		var tags string
		v := &entry.Video
		if err := rows.Scan(&entry.ID, &entry.SeriesTitle, &entry.DetectedAt, &entry.Read, &entry.Delivered, &v.SeasonNumber,
			&number, &v.Title, &v.Thumbnail, &v.Duration, &v.Channel, &v.ChannelID, &v.Genre, &tags, &v.PublishedAt); err != nil {
			return err
		}
		v.ID, v.Collection = entry.ID, entry.SeriesTitle
		if number.Valid {
			value := int(number.Int64)
			v.EpisodeNumber = &value
		}
		_ = json.Unmarshal([]byte(tags), &v.Tags)
		items = append(items, entry)
		return nil
	})
	if err != nil {
		return nil, err
	}
	state, err := g.profileState(ctx, profile)
	if err != nil {
		return nil, err
	}
	for i := range items {
		state.attach(&items[i].Video)
	}
	return reply{"profile": profile, "items": items}, nil
}

func (g *Gateway) updateEpisodeAlerts(r *http.Request) (any, error) {
	input, err := body[struct {
		Profile   string          `json:"profile"`
		Read      json.RawMessage `json:"read"`
		Delivered []string        `json:"delivered"`
	}](r)
	if err != nil {
		return nil, err
	}
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	if input.Profile != profile {
		return nil, clientError("Le profil actif a changé.")
	}
	if len(input.Delivered) > 50 {
		return nil, clientError("Trop de notifications à actualiser.")
	}
	now := epoch(time.Now())
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if string(input.Read) == "true" {
			if _, err := tx.ExecContext(ctx, "update episode_alerts set read_at=? where profile=? and read_at is null", now, profile); err != nil {
				return err
			}
		} else if input.Read != nil {
			var id string
			if json.Unmarshal(input.Read, &id) != nil || !youtubeID.MatchString(id) {
				return clientError("Notification invalide.")
			}
			if _, err := tx.ExecContext(ctx, "update episode_alerts set read_at=? where profile=? and video_id=? and read_at is null", now, profile, id); err != nil {
				return err
			}
		}
		for _, id := range input.Delivered {
			if !youtubeID.MatchString(id) {
				return clientError("Notification invalide.")
			}
			if _, err := tx.ExecContext(ctx, "update episode_alerts set delivered_at=? where profile=? and video_id=? and delivered_at is null", now, profile, id); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return g.episodeAlertFeed(ctx, profile)
}

type seriesBaseline struct {
	episodeSlot
	published string
}

func (a seriesBaseline) newer(b seriesBaseline) bool {
	order := a.compare(b.episodeSlot)
	return order > 0 || order == 0 && a.number == 0 && a.published > b.published
}

func baselineFor(v video) seriesBaseline {
	if v.EpisodeNumber != nil {
		return seriesBaseline{episodeSlot{v.SeasonNumber, *v.EpisodeNumber}, ""}
	}
	return seriesBaseline{published: dateTag(v.PublishedAt)}
}

func (g *Gateway) detectEpisodeAlerts(ctx context.Context, profile string, items []video) error {
	now := epoch(time.Now())
	recent := now - (90 * 24 * time.Hour).Seconds()
	active := make(map[string]bool)
	for _, v := range items {
		if !detectedSeriesID.MatchString(v.SeriesID) {
			continue
		}
		seenAt := max(v.FinishedAt, v.YouTubeWatchedAt)
		if v.Progress != nil {
			seenAt = max(seenAt, v.Progress.Updated)
		}
		if v.Watchlisted || seenAt >= recent {
			active[v.SeriesID] = true
		}
	}
	if len(active) == 0 {
		return nil
	}
	series := make(map[string][]video)
	for _, v := range items {
		if active[v.SeriesID] && youtubeID.MatchString(v.ID) {
			series[v.SeriesID] = append(series[v.SeriesID], v)
		}
	}
	return withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if err := requireProfile(ctx, tx, profile); err != nil {
			return err
		}
		for id, episodes := range series {
			if err := recordSeriesReleases(ctx, tx, profile, id, episodes, now); err != nil {
				return err
			}
		}
		return nil
	})
}

func recordSeriesReleases(ctx context.Context, tx *sql.Tx, profile, id string, episodes []video, now float64) error {
	var previous, latest seriesBaseline
	err := tx.QueryRowContext(ctx, "select season,episode,published_at from episode_alert_baselines where profile=? and series_id=?",
		profile, id).Scan(&previous.season, &previous.number, &previous.published)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	for _, v := range episodes {
		if slot := baselineFor(v); slot.newer(latest) {
			latest = slot
		}
	}
	if !latest.newer(previous) {
		return nil
	}
	seen := make(map[episodeSlot]bool)
	for _, v := range episodes {
		value := baselineFor(v)
		numberedRelease := previous.number > 0 && value.number > 0 && !seen[value.episodeSlot]
		datedRelease := latest.number == 0 && previous.published != "" && value.published != ""
		if value.newer(previous) && (numberedRelease || datedRelease) {
			title := strings.TrimSpace(v.Collection)
			if title == "" {
				title = v.Title
			}
			if err := insertEpisodeAlert(ctx, tx, profile, v.ID, title, value.episodeSlot, now); err != nil {
				return err
			}
			seen[value.episodeSlot] = true
		}
	}
	_, err = tx.ExecContext(ctx, "insert or replace into episode_alert_baselines values(?,?,?,?,?)",
		profile, id, latest.season, latest.number, latest.published)
	return err
}
