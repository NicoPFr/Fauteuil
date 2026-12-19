package gateway

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

func TestYouTubeDetailCacheMissKeepsViewingStateAndLocalCopy(t *testing.T) {
	config := testConfig(t)
	g := testGateway(t, config)
	ctx := t.Context()
	const id = "AbcAAAAAAAA"
	const watched = 86400
	if _, err := g.db.ExecContext(ctx, "insert into youtube_watch_history(profile,id,watched_at) values(?,?,?)",
		"default", id, watched); err != nil {
		t.Fatal(err)
	}
	endpoint := "/api/details?id=" + id
	r := httptest.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	lookup := func(_ context.Context, requested string) ([]media.YouTubeVideo, error) {
		if requested != id {
			t.Fatalf("identifiant de la fiche distante: %s", requested)
		}
		return []media.YouTubeVideo{{Details: media.Details{
			ID: id, Title: "Raid en montagne", Duration: 240, Description: "Le synopsis.",
		}}}, nil
	}
	result, err := g.detailsWithYouTube(r, lookup)
	if v, ok := result.(video); err != nil || !ok || v.ID != id || v.YouTubeWatchedAt != watched || v.Description != "Le synopsis." {
		t.Fatalf("fiche hors catalogue: %+v, %v", result, err)
	}

	cached := jsonResult[video](t, request(t, g, http.MethodGet, endpoint, nil, true, nil))
	if cached.ID != id || cached.Description != "Le synopsis." {
		t.Fatalf("métadonnées non conservées: %+v", cached)
	}

	local := filepath.Join(config.MoviesDir, "Le raid.mp4")
	writeFixture(t, local, "vidéo locale")
	info, err := os.Stat(local)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := g.db.ExecContext(ctx, "insert into local_metadata values(?,?,?,?,?,?,?)", local,
		epoch(info.ModTime()), info.Size(), 240, 1, 1,
		`{"title":"Le raid","comment":"https://www.youtube.com/watch?v=AbcAAAAAAAA"}`); err != nil {
		t.Fatal(err)
	}
	preferred := jsonResult[video](t, request(t, g, http.MethodGet, endpoint, nil, true, nil))
	if !preferred.Local || preferred.SourceID != id || preferred.YouTubeWatchedAt != watched {
		t.Fatalf("la copie locale doit rester prioritaire: %+v", preferred)
	}
}

func TestYouTubeDetailShortStaysOutOfCatalogue(t *testing.T) {
	g := testGateway(t, testConfig(t))
	const id = "AbcCCCCCCCC"
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/api/details?id="+id, nil)
	result, err := g.detailsWithYouTube(r, func(context.Context, string) ([]media.YouTubeVideo, error) {
		return []media.YouTubeVideo{{Details: media.Details{
			ID: id, Title: "Le raid #Shorts", Duration: 42,
		}}}, nil
	})
	if v, ok := result.(video); err != nil || !ok || v.ID != id {
		t.Fatalf("ouverture explicite depuis l’historique: %+v, %v", result, err)
	}
	var count int
	if err := g.db.QueryRowContext(t.Context(), "select count(*) from videos where id=?", id).Scan(&count); err != nil || count != 0 {
		t.Fatalf("le Short doit rester hors catalogue: %d, %v", count, err)
	}
}
