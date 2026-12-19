package gateway

import (
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"testing"
)

func TestCompiledYouTubeSeriesUsesOfflineNextEpisode(t *testing.T) {
	config := testConfig(t)
	g := testGateway(t, config)
	ctx := t.Context()
	const first = "AbcAAAAAAAA"
	const second = "AbcBBBBBBBB"
	for _, row := range []struct{ id, title string }{
		{first, "La géologie au quotidien | S01E01"},
		{second, "La géologie au quotidien | S01E02"},
	} {
		if _, err := g.db.ExecContext(ctx, `insert into videos(id,title,thumb,duration,channel) values(?,?,?,?,?)`,
			row.id, row.title, "", 1200, "Télé Horizon"); err != nil {
			t.Fatal(err)
		}
	}

	path := filepath.Join(config.MoviesDir, "Le calcaire.mp4")
	writeFixture(t, path, "episode")
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := g.db.ExecContext(ctx, "insert into local_metadata values(?,?,?,?,?,?,?)", path,
		epoch(info.ModTime()), info.Size(), 1200, 1, 1,
		`{"title":"Le calcaire","comment":"https://www.youtube.com/watch?v=AbcBBBBBBBB"}`); err != nil {
		t.Fatal(err)
	}

	local := jsonResult[video](t, request(t, g, http.MethodGet, "/api/details?id="+url.QueryEscape("local:"+path), nil, true, nil))
	if local.SeriesID == "" || local.SourceID != second || local.EpisodeNumber == nil || *local.EpisodeNumber != 2 {
		t.Fatalf("copie locale de la série: %+v", local)
	}
	ending := jsonResult[struct {
		Next video `json:"next"`
	}](t, request(t, g, http.MethodGet, "/api/next?id="+first, nil, true, nil))
	if ending.Next.Path != path || ending.Next.SeriesID != local.SeriesID {
		t.Fatalf("épisode suivant hors ligne: %+v", ending.Next)
	}
}
