package gateway

import (
	"cmp"
	"context"
	"database/sql"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/NicoPFr/Fauteuil/internal/media"
	"github.com/NicoPFr/Fauteuil/internal/series"
)

var (
	channelHandle = regexp.MustCompile(`^(@[A-Za-z0-9_.-]{3,30})(?:/(?:videos|featured))?$`)
	channelPath   = regexp.MustCompile(`^channel/(UC[A-Za-z0-9_-]{22})(?:/(?:videos|featured))?$`)
	channelID     = regexp.MustCompile(`^UC[A-Za-z0-9_-]{22}$`)
)

func parseFollowChannel(raw string) string {
	path := strings.TrimSpace(raw)
	if !strings.HasPrefix(path, "@") {
		link, err := url.Parse(path)
		if err != nil || link.User != nil || link.Port() != "" ||
			(link.Scheme != "https" && link.Scheme != "http") {
			return ""
		}
		switch strings.ToLower(link.Hostname()) {
		case "youtube.com", "www.youtube.com", "m.youtube.com":
			path = strings.Trim(link.Path, "/")
		default:
			return ""
		}
	}
	if match := channelHandle.FindStringSubmatch(path); match != nil {
		return strings.ToLower(match[1])
	}
	if match := channelPath.FindStringSubmatch(path); match != nil {
		return "channel/" + match[1]
	}
	return ""
}

type followedSeries struct {
	ID          int64  `json:"id"`
	Title       string `json:"title"`
	Channel     string `json:"channel"`
	Episode     int    `json:"episode"`
	Video       *video `json:"video"`
	Checked     bool   `json:"checked"`
	CheckFailed bool   `json:"check_failed"`
	checkedAt   float64
	lastVideo   string
}

func (g *Gateway) followedSeries(ctx context.Context, profile string) ([]followedSeries, error) {
	result := []followedSeries{}
	err := queryRows(ctx, g.db, `select id,title,channel,episode,coalesce(video_id,''),checked_at,check_failed
		from followed_series where profile=? order by title collate nocase,id`, []any{profile}, func(rows *sql.Rows) error {
		var entry followedSeries
		err := rows.Scan(&entry.ID, &entry.Title, &entry.Channel, &entry.Episode, &entry.lastVideo, &entry.checkedAt, &entry.CheckFailed)
		entry.Checked = entry.checkedAt > 0
		result = append(result, entry)
		return err
	})
	return result, err
}

func attachFollowedVideos(result []followedSeries, items []video) {
	best := make(map[string]video)
	for _, v := range items {
		if previous, found := best[v.identity()]; !found || !previous.offline() {
			best[v.identity()] = v
		}
	}
	for i, entry := range result {
		if v, found := best[entry.lastVideo]; found {
			result[i].Video = &v
		}
	}
}

func (g *Gateway) listFollowedSeries(r *http.Request) (any, error) {
	profile, err := activeProfile(r.Context(), g.db)
	if err != nil {
		return nil, err
	}
	items, err := g.followedSeries(r.Context(), profile)
	if err != nil || len(items) == 0 {
		return reply{"profile": profile, "items": items}, err
	}
	catalogue, err := g.catalogue(r.Context(), profile)
	if err != nil {
		return nil, err
	}
	attachFollowedVideos(items, catalogue)
	return reply{"profile": profile, "items": items}, nil
}

func (g *Gateway) followSeries(r *http.Request) (any, error) {
	input, err := body[struct {
		Title   string `json:"title"`
		Channel string `json:"channel"`
	}](r)
	if err != nil {
		return nil, err
	}
	title := strings.Join(strings.Fields(input.Title), " ")
	channel, key := parseFollowChannel(input.Channel), series.TitleKey(title)
	if key == "" || utf8.RuneCountInString(title) > 100 || channel == "" {
		return nil, clientError("Indique le titre de la série et le lien de sa chaîne YouTube.")
	}
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	var id int64
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if err := requireProfile(ctx, tx, profile); err != nil {
			return err
		}
		row := tx.QueryRowContext(ctx, `insert into followed_series(profile,title,channel,title_key)
			select ?,?,?,? where exists(select 1 from followed_series where profile=? and channel=? and title_key=?)
			or (select count(*) from followed_series where profile=?)<10
			on conflict(profile,channel,title_key) do update set title=followed_series.title returning id`,
			profile, title, channel, key, profile, channel, key, profile)
		if err := row.Scan(&id); err != nil {
			if err == sql.ErrNoRows {
				return clientError("Tu peux suivre jusqu’à dix séries par profil.")
			}
			return err
		}
		return nil
	})
	return reply{"ok": true, "id": id}, err
}

func (g *Gateway) unfollowSeries(r *http.Request) (any, error) {
	input, err := body[struct{ ID int64 }](r)
	if err != nil {
		return nil, err
	}
	if input.ID <= 0 {
		return nil, clientError("Série invalide.")
	}
	ctx := r.Context()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	_, err = g.db.ExecContext(ctx, "delete from followed_series where profile=? and id=?", profile, input.ID)
	return reply{"ok": true}, err
}

type episodeSlot struct{ season, number int }

func (a episodeSlot) compare(b episodeSlot) int {
	if a.season != b.season {
		return cmp.Compare(a.season, b.season)
	}
	return cmp.Compare(a.number, b.number)
}

func (g *Gateway) refreshFollowedSeries(ctx context.Context, profile string, rows []followedSeries, source *seriesLookup, force bool) error {
	now := epoch(time.Now())
	for _, entry := range rows {
		interval := 1800.
		if entry.CheckFailed {
			interval = 300
		}
		if !force && now-entry.checkedAt < interval {
			continue
		}

		channel, err := source.channel(ctx, entry.Channel)
		var uploads []media.YouTubeVideo
		if err == nil {
			uploads, err = source.uploads(ctx, channel)
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		type candidate struct {
			episodeSlot
			video media.YouTubeVideo
		}
		var matches []candidate
		for _, v := range uploads {
			if eligibleYouTubeVideo(v) && v.ChannelID == channel.ID {
				if season, episode, found := series.MatchNumbered(detectionVideo(fromYouTube(v)), entry.Title); found {
					matches = append(matches, candidate{episodeSlot{season, episode}, v})
				}
			}
		}
		slices.SortStableFunc(matches, func(a, b candidate) int { return a.compare(b.episodeSlot) })
		if err := withWrite(ctx, g.db, func(tx *sql.Tx) error {
			update, dbErr := tx.ExecContext(ctx, "update followed_series set checked_at=?, check_failed=? where profile=? and id=? and title=? and channel=?",
				now, err != nil, profile, entry.ID, entry.Title, entry.Channel)
			if dbErr != nil {
				return dbErr
			}
			affected, dbErr := update.RowsAffected()
			if dbErr != nil || affected == 0 || len(matches) == 0 {
				return dbErr
			}
			for _, item := range matches {
				if err := storeYouTubeVideo(ctx, tx, item.video, now); err != nil {
					return err
				}
			}
			var title string
			if err := tx.QueryRowContext(ctx, "select coalesce((select title from videos where id=?),'')", entry.lastVideo).Scan(&title); err != nil {
				return err
			}
			previousSeason, _ := series.Numbering(title)
			previous := episodeSlot{previousSeason, entry.Episode}
			for _, item := range matches {
				if item.compare(previous) > 0 && entry.lastVideo != "" && entry.Episode > 0 {
					if err := insertEpisodeAlert(ctx, tx, profile, item.video.ID, entry.Title, item.episodeSlot, now); err != nil {
						return err
					}
				}
			}
			latest := matches[len(matches)-1]
			if latest.compare(previous) <= 0 {
				return nil
			}
			_, dbErr = tx.ExecContext(ctx, "update followed_series set episode=?,video_id=? where profile=? and id=?",
				latest.number, latest.video.ID, profile, entry.ID)
			return dbErr
		}); err != nil {
			return err
		}
	}
	return nil
}
