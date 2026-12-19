package gateway

import (
	"context"
	"fmt"
	"net/http"
	"testing"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

const fixtureSeriesChannel = "UC0000000000000000000001"

type fixtureSeriesLookup struct {
	searches int
	latest   bool
}

func (f *fixtureSeriesLookup) Channels(context.Context, []string) ([]media.YouTubeChannel, error) {
	return []media.YouTubeChannel{{ID: fixtureSeriesChannel, UploadsPlaylist: "UU0000000000000000000001"}}, nil
}

func (f *fixtureSeriesLookup) ChannelHandle(context.Context, string) (media.YouTubeChannel, error) {
	list, _ := f.Channels(context.Background(), nil)
	return list[0], nil
}

func fixtureEpisode(id string, number int, date string) media.YouTubeVideo {
	return media.YouTubeVideo{Details: media.Details{ID: id, Channel: "Télé Horizon",
		Title: fmt.Sprintf("Carnet des falaises – Épisode %d", number), Duration: 1200, PublishedAt: date},
		ChannelID: fixtureSeriesChannel}
}

func (f *fixtureSeriesLookup) PlaylistVideos(context.Context, string, string) (media.YouTubeVideoPage, error) {
	items := []media.YouTubeVideo{fixtureEpisode("BegAAAAAAAA", 1, "2026-09-01"), fixtureEpisode("BegCCCCCCCC", 3, "2026-09-14")}
	if f.latest {
		items = append(items, fixtureEpisode("BegDDDDDDDD", 4, "2026-09-20"))
	}
	return media.YouTubeVideoPage{Items: items}, nil
}

func (f *fixtureSeriesLookup) SearchChannel(_ context.Context, channel, term string) ([]media.YouTubeVideo, error) {
	f.searches++
	if channel != fixtureSeriesChannel || term != "Carnet des falaises" {
		return nil, fmt.Errorf("recherche non ciblée")
	}
	other := fixtureEpisode("BegEEEEEEEE", 5, "2026-09-28")
	other.ChannelID = "UC0000000000000000000002"
	return []media.YouTubeVideo{fixtureEpisode("BegBBBBBBBB", 2, "2026-09-08"),
		fixtureEpisode("BegGGGGGGGG", 2, "2020-09-08"), other}, nil
}

func (f *fixtureSeriesLookup) Videos(context.Context, []string) ([]media.YouTubeVideo, error) {
	return nil, fmt.Errorf("métadonnées d’ancrage déjà présentes")
}

func newFixtureLookup(source seriesSource) *seriesLookup {
	return &seriesLookup{source: source, channels: make(map[string]media.YouTubeChannel), cache: make(map[string]seriesUploadResult)}
}

func TestCompiledDiscoveryRestoresGapsAndNotifiesOnlyNewReleases(t *testing.T) {
	g := testGateway(t, testConfig(t))
	ctx := t.Context()
	for _, ep := range []media.YouTubeVideo{
		fixtureEpisode("BegAAAAAAAA", 1, "2026-09-01"),
		fixtureEpisode("BegCCCCCCCC", 3, "2026-09-14"),
	} {
		if _, err := g.db.ExecContext(ctx, `insert into videos(id,title,thumb,duration,channel,channel_id,published_at)
			values(?,?,?,?,?,?,?)`, ep.ID, ep.Title, "", ep.Duration, ep.Channel, ep.ChannelID, ep.PublishedAt); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := g.db.ExecContext(ctx, "insert into watchlist_profile(profile,id) values('default','BegAAAAAAAA')"); err != nil {
		t.Fatal(err)
	}
	items, err := g.catalogue(ctx, "default")
	if err != nil {
		t.Fatal(err)
	}
	if err := g.detectEpisodeAlerts(ctx, "default", items); err != nil {
		t.Fatal(err)
	}

	source := &fixtureSeriesLookup{latest: true}
	if err := g.discoverSeries(ctx, "default", items, newFixtureLookup(source), "", false); err != nil {
		t.Fatal(err)
	}
	items, err = g.catalogue(ctx, "default")
	if err != nil || len(items) != 4 || source.searches != 1 {
		t.Fatalf("épisodes détectés: %+v, %v, %d recherches", items, err, source.searches)
	}
	if err := g.detectEpisodeAlerts(ctx, "default", items); err != nil {
		t.Fatal(err)
	}
	alerts := jsonResult[struct{ Items []episodeAlert }](t, request(t, g, http.MethodGet, "/api/series/alerts", nil, true, nil))
	if len(alerts.Items) != 1 || alerts.Items[0].ID != "BegDDDDDDDD" {
		t.Fatalf("notifications: %+v", alerts)
	}
	result := jsonResult[struct{ Items []episodeAlert }](t, request(t, g, http.MethodPost, "/api/series/alerts",
		reply{"profile": "default", "read": "BegDDDDDDDD"}, true, nil))
	if len(result.Items) != 1 || !result.Items[0].Read {
		t.Fatalf("notification lue: %+v", result)
	}
}

func TestCompiledSeriesFollowAndRefresh(t *testing.T) {
	g := testGateway(t, testConfig(t))
	input := reply{"title": "Carnet des falaises", "channel": "https://www.youtube.com/@horizon/videos"}
	first := jsonResult[struct{ ID int64 }](t, request(t, g, http.MethodPost, "/api/series/follow", input, true, nil))
	again := jsonResult[struct{ ID int64 }](t, request(t, g, http.MethodPost, "/api/series/follow", input, true, nil))
	if first.ID == 0 || again.ID != first.ID {
		t.Fatalf("suivi idempotent: %+v, %+v", first, again)
	}
	ctx := t.Context()
	rows, err := g.followedSeries(ctx, "default")
	if err != nil {
		t.Fatal(err)
	}
	if err := g.refreshFollowedSeries(ctx, "default", rows, newFixtureLookup(&fixtureSeriesLookup{latest: true}), false); err != nil {
		t.Fatal(err)
	}
	followed := jsonResult[struct{ Items []followedSeries }](t, request(t, g, http.MethodGet, "/api/series/following", nil, true, nil))
	if len(followed.Items) != 1 || followed.Items[0].Episode != 4 || followed.Items[0].Video == nil || followed.Items[0].Video.ID != "BegDDDDDDDD" {
		t.Fatalf("série suivie: %+v", followed)
	}
}
