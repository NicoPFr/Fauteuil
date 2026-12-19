package media

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"testing"
)

const alternateYouTubeID = "M7lc1UVf-VE"

func TestYouTubeSearchPaginatesAndHydratesInOfficialOrder(t *testing.T) {
	requests := []string{}
	client := NewYouTubeClientWithTransport("project-key", "", roundTripFunc(func(r *http.Request) (*http.Response, error) {
		requests = append(requests, r.URL.Path)
		switch r.URL.Path {
		case "/youtube/v3/search":
			q := r.URL.Query()
			if q.Get("q") != "Blender Foundation" || q.Get("pageToken") != "cursor-0" ||
				q.Get("relevanceLanguage") != "fr" || q.Get("type") != "video" {
				t.Fatal("la pagination ou le filtre de recherche a été perdu")
			}
			return testResponse(http.StatusOK, `{"nextPageToken":"cursor-1","items":[
				{"id":{"videoId":"M7lc1UVf-VE"}},{"id":{"videoId":"YE7VzlLtp-4"}},
				{"id":{"channelId":"UC0000000000000000000001"}},{"id":{"videoId":"00000000001"}}
			]}`), nil
		case "/youtube/v3/videos":
			q := r.URL.Query()
			if q.Get("id") != "M7lc1UVf-VE,YE7VzlLtp-4,00000000001" || q.Get("hl") != "fr" {
				t.Fatal("l’hydratation a inclus une chaîne ou n’a pas demandé les métadonnées localisées")
			}
			return testResponse(http.StatusOK, `{"items":[
				{"id":"YE7VzlLtp-4","snippet":{"title":"Big Buck Bunny","channelTitle":"Blender",
					"localized":{"title":"Big Buck Bunny en français","description":"Résumé"}},
					"contentDetails":{"duration":"PT9M56S","definition":"hd","dimension":"2d","caption":"true"},
					"status":{"embeddable":true,"license":"creativeCommon"}},
				{"id":"M7lc1UVf-VE","snippet":{"title":"Player API"},
					"contentDetails":{"duration":"PT4M"}}
			]}`), nil
		default:
			t.Fatal("requête inattendue", r.URL.Path)
			return nil, ErrYouTubeUnavailable
		}
	}))
	page, err := client.Search(t.Context(), " Blender Foundation ", "cursor-0")
	if err != nil || len(page.Items) != 2 || page.NextPageToken != "cursor-1" {
		t.Fatalf("page inattendue : %+v (%v)", page, err)
	}
	first, second := page.Items[0], page.Items[1]
	if first.ID != alternateYouTubeID || second.ID != blenderYouTubeID ||
		second.Title != "Big Buck Bunny en français" || second.Duration != 596 || !second.Captions ||
		!second.Embeddable || second.Definition != "hd" || second.Dimension != "2d" ||
		second.License != "creativeCommon" {
		t.Fatalf("résultats inattendus : %+v", page.Items)
	}
	if !slices.Equal(requests, []string{"/youtube/v3/search", "/youtube/v3/videos"}) {
		t.Fatal("une page doit être hydratée sans appels individuels par vidéo")
	}
}

func TestYouTubeVideosBatchesAndRestoresRepeatedIDs(t *testing.T) {
	ids := make([]string, 51)
	for i := range ids {
		ids[i] = fmt.Sprintf("%011d", i)
	}
	ids = append(ids, ids[0])
	count := 0
	client := NewYouTubeClientWithTransport("project-key", "", roundTripFunc(func(r *http.Request) (*http.Response, error) {
		count++
		requested := strings.Split(r.URL.Query().Get("id"), ",")
		if r.URL.Path != "/youtube/v3/videos" || len(requested) > 50 {
			t.Fatal("lot d’identifiants invalide")
		}
		items := make([]map[string]any, 0, len(requested))
		for _, id := range requested {
			items = append(items, map[string]any{"id": id, "snippet": map[string]string{"title": id}})
		}
		body, err := json.Marshal(map[string]any{"items": items})
		if err != nil {
			t.Fatal(err)
		}
		return testResponse(http.StatusOK, string(body)), nil
	}))
	videos, err := client.Videos(t.Context(), ids)
	if err != nil || len(videos) != len(ids) || count != 2 || videos[51].ID != ids[0] {
		t.Fatalf("résultat de lot : %d vidéos, %d requêtes (%v)", len(videos), count, err)
	}
}

func TestYouTubePlaylistPositionsAndPrivateCatalogues(t *testing.T) {
	const channelID = "UC0000000000000000000001"
	const uploadsID = "UU0000000000000000000001"
	client := NewYouTubeClientWithTransport("project-key", "session-token", roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.Header.Get("Authorization") != "Bearer session-token" || strings.Contains(r.URL.String(), "session-token") ||
			r.Header.Get("X-Goog-Api-Key") != "" {
			t.Fatal("le jeton de session doit rester dans Authorization")
		}
		query := r.URL.Query()
		switch r.URL.Path {
		case "/youtube/v3/playlists":
			if query.Get("mine") != "true" && query.Get("id") != "PLreplay" {
				t.Fatal("filtre de playlist inattendu")
			}
			return testResponse(http.StatusOK, `{"nextPageToken":"next","items":[
				{"id":"PLreplay","snippet":{"title":"Une série"},"contentDetails":{"itemCount":9}}
			]}`), nil
		case "/youtube/v3/playlistItems":
			if query.Get("playlistId") != "PLreplay" {
				t.Fatal("playlist inconnue")
			}
			return testResponse(http.StatusOK, `{"nextPageToken":"next","items":[
				{"snippet":{"position":2,"resourceId":{"videoId":"YE7VzlLtp-4"}}},
				{"snippet":{"position":3,"resourceId":{"videoId":"00000000001"}}},
				{"snippet":{"position":6,"resourceId":{"videoId":"YE7VzlLtp-4"}}}
			]}`), nil
		case "/youtube/v3/videos":
			return testResponse(http.StatusOK, `{"items":[{"id":"YE7VzlLtp-4","snippet":{"title":"Big Buck Bunny"}}]}`), nil
		case "/youtube/v3/subscriptions":
			if query.Get("mine") != "true" {
				t.Fatal("abonnements du compte attendus")
			}
			return testResponse(http.StatusOK, `{"nextPageToken":"next","items":[{"snippet":{
				"title":"Blender","resourceId":{"channelId":"UC0000000000000000000001"}}}]}`), nil
		case "/youtube/v3/channels":
			if query.Get("id") != channelID {
				t.Fatal("chaîne inattendue")
			}
			return testResponse(http.StatusOK, `{"items":[{"id":"UC0000000000000000000001",
				"snippet":{"title":"Blender"},"contentDetails":{"relatedPlaylists":{"uploads":"UU0000000000000000000001"}}}]}`), nil
		default:
			t.Fatal("requête inattendue", r.URL.Path)
			return nil, ErrYouTubeUnavailable
		}
	}))
	playlist, err := client.Playlist(t.Context(), "PLreplay")
	if err != nil || playlist.Count != 9 || playlist.Title != "Une série" {
		t.Fatalf("playlist inattendue : %+v (%v)", playlist, err)
	}
	page, err := client.PlaylistVideos(t.Context(), "PLreplay", "")
	if err != nil || len(page.Items) != 2 || page.NextPageToken != "next" ||
		page.Items[0].Position == nil || *page.Items[0].Position != 2 ||
		page.Items[1].Position == nil || *page.Items[1].Position != 6 {
		t.Fatalf("les positions ont été perdues : %+v (%v)", page, err)
	}
	mine, err := client.AccountPlaylists(t.Context(), "")
	if err != nil || mine.NextPageToken != "next" || len(mine.Items) != 1 {
		t.Fatalf("playlists du compte : %+v (%v)", mine, err)
	}
	subs, err := client.Subscriptions(t.Context(), "")
	if err != nil || subs.NextPageToken != "next" || len(subs.Items) != 1 || subs.Items[0].ID != channelID {
		t.Fatalf("abonnements inattendus : %+v (%v)", subs, err)
	}
	channels, err := client.Channels(t.Context(), []string{channelID})
	if err != nil || len(channels) != 1 || channels[0].UploadsPlaylist != uploadsID {
		t.Fatalf("playlist de mises en ligne manquante : %+v (%v)", channels, err)
	}
	if _, err := NewYouTubeClient("project-key").Subscriptions(t.Context(), ""); !errors.Is(err, ErrYouTubeCredentials) {
		t.Fatal("un accès OAuth est requis pour des abonnements privés")
	}
}

func TestYouTubeErrorsPreserveRefreshAndQuotaSignals(t *testing.T) {
	for _, test := range []struct {
		status int
		reason string
		want   error
	}{
		{401, "authError", ErrYouTubeAuthorization},
		{403, "quotaExceeded", ErrYouTubeQuota},
		{403, "forbidden", ErrYouTubeAuthorization},
		{404, "videoNotFound", ErrYouTubeUnavailable},
	} {
		client := NewYouTubeClientWithTransport("", "session-token", roundTripFunc(func(*http.Request) (*http.Response, error) {
			return testResponse(test.status, fmt.Sprintf(`{"error":{"message":"session-token", "errors":[{"reason":%q}]}}`, test.reason)), nil
		}))
		_, err := client.Details(t.Context(), blenderYouTubeID)
		var failure *YouTubeAPIError
		if !errors.Is(err, test.want) || !errors.As(err, &failure) || failure.Status != test.status ||
			failure.Reason != test.reason || strings.Contains(err.Error(), "session-token") {
			t.Fatalf("erreur inattendue : %v", err)
		}
	}
}
