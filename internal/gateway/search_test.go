package gateway

import (
	"errors"
	"net/http"
	"testing"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

func TestSearchPreservesOfflineCopyAndHistory(t *testing.T) {
	g := testGateway(t, testConfig(t))
	ctx := t.Context()
	local := video{ID: "local-copy", SourceID: "AbcAAAAAAAA", Title: "Raid", Local: true}
	remote := media.YouTubeVideo{Details: media.Details{ID: "AbcBBBBBBBB", Title: "Raid en montagne", Duration: 240, Description: "Le synopsis."}}
	short := media.YouTubeVideo{Details: media.Details{ID: "AbcCCCCCCCC", Title: "Raid", Duration: 42}}
	localSource := media.YouTubeVideo{Details: media.Details{ID: local.SourceID, Title: local.Title, Duration: 360}}
	matches, err := g.searchYouTube(ctx, "default", "Raid", "", []video{local}, func() ([]media.YouTubeVideo, error) {
		return []media.YouTubeVideo{remote, short, localSource, remote}, nil
	})
	if err != nil || len(matches) != 2 || matches[0].ID != remote.ID || matches[1].ID != local.ID {
		t.Fatalf("recherche fusionnée: %+v, %v", matches, err)
	}
	history := jsonResult[[]recentSearch](t, request(t, g, http.MethodGet, "/api/search-history", nil, true, nil))
	if len(history) != 1 || history[0].Term != "Raid" || len(history[0].IDs) != 2 || history[0].IDs[1] != local.ID {
		t.Fatalf("historique: %+v", history)
	}
	details := jsonResult[video](t, request(t, g, http.MethodGet, "/api/details?id="+remote.ID, nil, true, nil))
	if details.Description != remote.Description {
		t.Fatalf("synopsis non conservé: %+v", details)
	}
	matches, err = g.searchYouTube(ctx, "default", "Raid", "", []video{local}, func() ([]media.YouTubeVideo, error) {
		return nil, errors.New("offline")
	})
	if err != nil || len(matches) != 1 || matches[0].ID != local.ID {
		t.Fatalf("recherche hors ligne: %+v, %v", matches, err)
	}
	matches, err = g.searchYouTube(ctx, "default", "https://youtu.be/"+local.SourceID, local.SourceID, []video{local}, func() ([]media.YouTubeVideo, error) {
		t.Fatal("le lien d’une copie locale a déclenché une requête")
		return nil, nil
	})
	if err != nil || len(matches) != 1 || !matches[0].Local {
		t.Fatalf("lien YouTube avec copie locale: %+v, %v", matches, err)
	}
}
