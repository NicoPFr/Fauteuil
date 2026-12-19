package media

import (
	"net/http"
	"testing"
)

func TestYouTubeSubscriptionMediaRequests(t *testing.T) {
	client := NewYouTubeClientWithTransport("", "fixture-token", roundTripFunc(func(r *http.Request) (*http.Response, error) {
		q := r.URL.Query()
		switch r.URL.Path {
		case "/youtube/v3/playlistItems":
			if q.Get("playlistId") != "UU0000000000000000000001" || q.Get("maxResults") != "10" {
				t.Fatal("les publications doivent être chargées par playlist")
			}
			return testResponse(http.StatusOK, `{"items":[{"contentDetails":{"videoId":"M7lc1UVf-VE","videoPublishedAt":"2026-01-02T03:04:05Z"}}]}`), nil
		case "/youtube/v3/videos":
			if q.Get("regionCode") != "FR" || q.Get("chart") != "mostPopular" || q.Get("hl") != "fr" {
				t.Fatal("la découverte n’est pas localisée")
			}
			return testResponse(http.StatusOK, `{"items":[{"id":"M7lc1UVf-VE","snippet":{"title":"Épisode"},"contentDetails":{"duration":"PT4M"},"statistics":{"viewCount":"172"}}]}`), nil
		}
		t.Fatalf("requête inattendue: %s", r.URL.Path)
		return nil, nil
	}))
	items, err := client.RecentUploads(t.Context(), "UU0000000000000000000001")
	if err != nil || len(items) != 1 || items[0].PublishedAt.IsZero() {
		t.Fatalf("publications: %+v, %v", items, err)
	}
	videos, err := client.PopularInFrance(t.Context())
	if err != nil || len(videos) != 1 || videos[0].ViewCount == nil || *videos[0].ViewCount != 172 {
		t.Fatalf("tendances: %+v, %v", videos, err)
	}
}
