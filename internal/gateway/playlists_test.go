package gateway

import (
	"context"
	"net/http"
	"testing"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

type fixturePlaylist struct {
	repeat bool
}

func (fixturePlaylist) Playlist(_ context.Context, id string) (media.YouTubePlaylist, error) {
	return media.YouTubePlaylist{ID: id, Title: "Série enregistrée", Count: 3}, nil
}

func (f fixturePlaylist) PlaylistVideos(context.Context, string, string) (media.YouTubeVideoPage, error) {
	if f.repeat {
		return media.YouTubeVideoPage{NextPageToken: "repeat"}, nil
	}
	start, end, short := 2, 8, 6
	return media.YouTubeVideoPage{Items: []media.YouTubeVideo{
		{Details: media.Details{ID: "EndAAAAAAAA", Title: "Final", Duration: 540}, Position: &end},
		{Details: media.Details{ID: "BegBBBBBBBB", Title: "Début", Duration: 600}, Position: &start},
		{Details: media.Details{ID: "ShoCCCCCCCC", Title: "Interlude", Duration: 49}, Position: &short},
	}}, nil
}

func TestPlaylistCachePreservesPositionsAndSurvivesFailedRefresh(t *testing.T) {
	config := testConfig(t)
	g := testGateway(t, config)
	const id = "PLFixtureABC"
	if got := parsePlaylistID("https://www.youtube.com/playlist?list=" + id); got != id {
		t.Fatal(got)
	}
	if parsePlaylistID("https://youtube.com.example.org/playlist?list="+id) != "" {
		t.Fatal("un domaine tiers a été accepté")
	}
	if err := g.refreshPlaylist(t.Context(), fixturePlaylist{}, "default", id); err != nil {
		t.Fatal(err)
	}
	if err := g.refreshPlaylist(t.Context(), fixturePlaylist{repeat: true}, "default", id); err == nil {
		t.Fatal("une pagination en boucle a écrasé le cache")
	}
	result := jsonResult[struct {
		playlistSummary
		Items []playlistItem
	}](t, request(t, g, http.MethodGet, "/api/playlist?id="+id, nil, true, nil))
	if result.Title != "Série enregistrée" || len(result.Items) != 2 || result.Items[0].Position != 2 ||
		result.Items[1].Position != 8 || result.Items[0].ID != "BegBBBBBBBB" {
		t.Fatalf("playlist reconstruite incorrectement: %+v", result)
	}
}
