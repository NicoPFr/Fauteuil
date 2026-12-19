package gateway

import (
	"context"
	"database/sql"

	"github.com/NicoPFr/Fauteuil/internal/series"
)

func detectionVideo(v video) series.Video {
	return series.Video{ID: v.identity(), Title: v.Title, Channel: v.Channel, ChannelID: v.ChannelID, PublishedAt: v.PublishedAt}
}

func (g *Gateway) groupYouTubeSeries(ctx context.Context, profile string, items []video) error {
	videos := make(map[string]series.Video)
	for _, v := range items {
		if youtubeID.MatchString(v.ID) {
			videos[v.ID] = detectionVideo(v)
		}
	}
	for _, v := range items {
		if _, found := videos[v.SourceID]; !found && youtubeID.MatchString(v.SourceID) {
			videos[v.SourceID] = series.Video{ID: v.SourceID, Title: v.Title, Channel: v.Channel, ChannelID: v.ChannelID, PublishedAt: v.PublishedAt}
		}
	}
	if len(videos) < 2 {
		return nil
	}
	var playlists []series.PlaylistEntry
	err := queryRows(ctx, g.db, `select p.id,coalesce(p.title,''),i.video,i.position from youtube_playlists p
		join youtube_playlist_items i on p.profile=i.profile and p.id=i.playlist
		where p.profile=? order by p.id,i.position`, []any{profile}, func(rows *sql.Rows) error {
		var entry series.PlaylistEntry
		if err := rows.Scan(&entry.Playlist, &entry.Title, &entry.Video, &entry.Position); err != nil {
			return err
		}
		playlists = append(playlists, entry)
		return nil
	})
	if err != nil {
		return err
	}
	episodes := series.Detect(videos, playlists)
	for i, v := range items {
		if ep, found := episodes[v.identity()]; found {
			v.SeriesID, v.Collection = ep.SeriesID, ep.Title
			v.SeasonNumber, v.SeriesPosition = ep.Season, ep.Position
			v.EpisodeNumber = nil
			if ep.Number != 0 {
				v.EpisodeNumber = &ep.Number
			}
			items[i] = v
		}
	}
	return nil
}
