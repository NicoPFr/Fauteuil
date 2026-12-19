package gateway

import (
	"context"
	"fmt"
	"net/http"
	"testing"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

type fixtureSubscriptions struct{}

func (fixtureSubscriptions) Subscriptions(_ context.Context, page string) (media.YouTubeChannelPage, error) {
	if page == "" {
		return media.YouTubeChannelPage{Items: []media.YouTubeChannel{{ID: "channel1", Title: "Première chaîne"}}, NextPageToken: "2"}, nil
	}
	return media.YouTubeChannelPage{Items: []media.YouTubeChannel{{ID: "channel2", Title: "Deuxième chaîne"}}}, nil
}

func (fixtureSubscriptions) Channels(_ context.Context, ids []string) ([]media.YouTubeChannel, error) {
	channels := make([]media.YouTubeChannel, 0, len(ids))
	for _, id := range ids {
		channels = append(channels, media.YouTubeChannel{ID: id, UploadsPlaylist: id})
	}
	return channels, nil
}

func (fixtureSubscriptions) RecentUploads(_ context.Context, playlist string) ([]media.YouTubeUpload, error) {
	if playlist == "channel2" {
		return nil, fmt.Errorf("actualisation indisponible")
	}
	return []media.YouTubeUpload{
		{ID: "BegBBBBBBBB", PublishedAt: time.Unix(1, 0)},
		{ID: "BegAAAAAAAA", PublishedAt: time.Unix(2, 0)},
		{ID: "BegAAAAAAAA", PublishedAt: time.Unix(2, 0)},
	}, nil
}

func (fixtureSubscriptions) Videos(_ context.Context, ids []string) ([]media.YouTubeVideo, error) {
	if len(ids) != 2 || ids[0] != "BegAAAAAAAA" || ids[1] != "BegBBBBBBBB" {
		return nil, fmt.Errorf("lots incorrects: %v", ids)
	}
	views := int64(120)
	return []media.YouTubeVideo{
		{Details: media.Details{ID: ids[0], Title: "Nouvelle vidéo", Duration: 1200}, ChannelID: "channel1", ViewCount: &views},
		{Details: media.Details{ID: ids[1], Title: "Court extrait", Duration: 40}, ChannelID: "channel1"},
	}, nil
}

func TestSubscriptionFeedPreservesAvailableChannelsAndLegacyCache(t *testing.T) {
	g := testGateway(t, testConfig(t))
	ctx := t.Context()
	legacy := `{"channels":[{"id":"channel2","title":"Deuxième chaîne"}],"items":[{"id":"BegCCCCCCCC","title":"Épisode précédent","channel_id":"channel2","duration":300},{"id":"BegDDDDDDDD","title":"Chaîne désabonnée","channel_id":"channel3","duration":1200}]}`
	if _, err := g.db.ExecContext(ctx, "insert into settings values(?,?)", subscriptionFeedKey, legacy); err != nil {
		t.Fatal(err)
	}
	cached, err := g.cachedSubscriptionFeed(ctx)
	if err != nil || len(cached.Items) != 2 {
		t.Fatalf("ancien cache: %+v, %v", cached, err)
	}
	fresh, records, err := collectSubscriptions(ctx, fixtureSubscriptions{}, cached)
	if err != nil || len(records) != 1 || len(fresh.Channels) != 2 || len(fresh.Items) != 2 ||
		fresh.Items[0].ID != "BegAAAAAAAA" || fresh.Items[1].ID != "BegCCCCCCCC" || fresh.Notice == "" {
		t.Fatalf("flux partiel: %+v, %v", fresh, err)
	}
	if err := g.saveSubscriptionFeed(ctx, fresh, records); err != nil {
		t.Fatal(err)
	}
	result := jsonResult[subscriptionFeed](t, request(t, g, http.MethodGet, "/api/google/suggestions?cached=1", nil, true, nil))
	if len(result.Items) != 2 || result.Items[0].ViewCount == nil || *result.Items[0].ViewCount != 120 {
		t.Fatalf("flux enregistré: %+v", result)
	}
}
