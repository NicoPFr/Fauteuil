package gateway

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func testConfig(t *testing.T) Config {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return Config{DataDir: filepath.Join(root, "Data"), MoviesDir: filepath.Join(root, "Movies"),
		Runtime: filepath.Join(root, "fixture only"), Token: "test-session-token", Port: 8765}
}

func testGateway(t *testing.T, config Config) *Gateway {
	t.Helper()
	g, err := openGateway(t.Context(), config)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := g.Close(); err != nil {
			t.Error(err)
		}
	})
	return g
}

func writeFixture(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

func request(t *testing.T, g *Gateway, method, path string, input any, authenticated bool, extra http.Header) *httptest.ResponseRecorder {
	t.Helper()
	var body bytes.Buffer
	if input != nil {
		if err := json.NewEncoder(&body).Encode(input); err != nil {
			t.Fatal(err)
		}
	}
	r := httptest.NewRequestWithContext(t.Context(), method, "http://127.0.0.1:8765"+path, &body)
	if authenticated {
		r.Header.Set(sessionHeader, g.config.Token)
	}
	if method == http.MethodPost {
		r.Header.Set("Content-Type", "application/json")
	}
	for header, values := range extra {
		for _, value := range values {
			r.Header.Add(header, value)
		}
	}
	response := httptest.NewRecorder()
	g.Handler(8765).ServeHTTP(response, r)
	return response
}

func jsonResult[T any](t *testing.T, response *httptest.ResponseRecorder) T {
	t.Helper()
	if response.Code != http.StatusOK {
		t.Fatalf("HTTP %d: %s", response.Code, response.Body)
	}
	var result T
	if err := json.Unmarshal(response.Body.Bytes(), &result); err != nil {
		t.Fatalf("décoder le résultat: %v (%s)", err, response.Body)
	}
	return result
}

func TestLocalPlaybackByteRangesAndCapabilities(t *testing.T) {
	config := testConfig(t)
	g := testGateway(t, config)
	movie := filepath.Join(config.MoviesDir, "Un film.mp4")
	private := filepath.Join(config.DataDir, "secret.mp4")
	writeFixture(t, movie, "0123456789")
	writeFixture(t, private, "non autorisé")
	writeFixture(t, withoutExtension(movie)+".vtt", "WEBVTT")
	writeFixture(t, withoutExtension(movie)+".jpg", "visuel")

	if response := request(t, g, http.MethodGet, "/api/library", nil, false, nil); response.Code != 403 {
		t.Fatalf("catalogue sans jeton: HTTP %d", response.Code)
	}
	if response := request(t, g, http.MethodGet, "/api/health", nil, true, http.Header{
		"Origin": {"https://autre.example"},
	}); response.Code != 403 {
		t.Fatalf("requête externe: HTTP %d", response.Code)
	}
	if response := request(t, g, http.MethodGet, "/api/media?path="+url.QueryEscape(private), nil, true, nil); response.Code != 404 {
		t.Fatalf("fichier de la base privée accessible: HTTP %d", response.Code)
	}
	source := jsonResult[playbackSource](t, request(t, g, http.MethodPost, "/api/play",
		reply{"id": "local:" + movie}, true, nil))
	if source.Path != movie || !source.Local || strings.Contains(source.MediaURL, g.config.Token) {
		t.Fatalf("source invalide: %+v", source)
	}
	got := request(t, g, http.MethodGet, source.MediaURL, nil, false, http.Header{"Range": {"bytes=2-5"}})
	if got.Code != 206 || got.Body.String() != "2345" || got.Header().Get("Content-Range") != "bytes 2-5/10" {
		t.Fatalf("réponse partielle invalide: HTTP %d %q %v", got.Code, got.Body, got.Header())
	}
	head := request(t, g, http.MethodHead, source.MediaURL, nil, false, nil)
	if head.Code != 200 || head.Body.Len() != 0 || head.Header().Get("Content-Length") != "10" {
		t.Fatalf("HEAD invalide: HTTP %d %q %v", head.Code, head.Body, head.Header())
	}
	if invalid := request(t, g, http.MethodGet, source.MediaURL, nil, false,
		http.Header{"Range": {"bytes=20-"}}); invalid.Code != 416 {
		t.Fatalf("range invalide: HTTP %d", invalid.Code)
	}
	caption := request(t, g, http.MethodGet, source.SubtitleURL, nil, false, nil)
	if caption.Code != 200 || caption.Body.String() != "WEBVTT" {
		t.Fatalf("sous-titres signés: HTTP %d %q", caption.Code, caption.Body)
	}
	altered, err := url.Parse(source.MediaURL)
	if err != nil {
		t.Fatal(err)
	}
	query := altered.Query()
	query.Set("path", private)
	altered.RawQuery = query.Encode()
	if response := request(t, g, http.MethodGet, altered.String(), nil, false, nil); response.Code != 403 {
		t.Fatalf("ticket détourné: HTTP %d", response.Code)
	}
	items := jsonResult[[]video](t, request(t, g, http.MethodGet, "/api/library", nil, true, nil))
	if len(items) != 1 || items[0].ID != source.ID || items[0].Title != "Un film" {
		t.Fatalf("catalogue local invalide: %+v", items)
	}
	cover := request(t, g, http.MethodGet, items[0].Thumbnail, nil, false, nil)
	if cover.Code != 200 || cover.Body.String() != "visuel" {
		t.Fatalf("vignette signée: HTTP %d %q", cover.Code, cover.Body)
	}
}

func TestCatalogueAssociationSeriesAndProfileProgress(t *testing.T) {
	config := testConfig(t)
	g := testGateway(t, config)
	season := filepath.Join(config.MoviesDir, "Série", "Saison 1")
	first := filepath.Join(season, "Épisode 02.mp4")
	next := filepath.Join(season, "Épisode 10.mp4")
	writeFixture(t, next, "10")
	writeFixture(t, first, "02")
	info, err := os.Stat(first)
	if err != nil {
		t.Fatal(err)
	}
	const providerID = "dQw4w9WgXcQ"
	if _, err := g.db.Exec(`insert into videos(id,title,thumb,duration,channel) values(?,?,?,?,?)`,
		providerID, "Vidéo externe", "", 250, "Chaîne"); err != nil {
		t.Fatal(err)
	}
	if _, err := g.db.Exec("insert into local_metadata values(?,?,?,?,?,?,?)", first,
		epoch(info.ModTime()), info.Size(), 250, 1, 1,
		`{"title":"Test","comment":"https://www.youtube.com/watch?v=dQw4w9WgXcQ"}`); err != nil {
		t.Fatal(err)
	}
	progress := reply{"id": "local:" + first, "path": first, "time": 42, "duration": 250}
	if values := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/progress", progress, true, nil)); values["ok"] != true {
		t.Fatalf("progression envoyée: %v", values)
	}
	v := jsonResult[video](t, request(t, g, http.MethodGet, "/api/details?id="+url.QueryEscape("local:"+first), nil, true, nil))
	if v.Progress == nil || v.Progress.Position != 42 || v.SourceID != providerID || v.SeriesID != "Série" ||
		v.EpisodeNumber == nil || *v.EpisodeNumber != 2 || v.SeriesPosition != 1 {
		t.Fatalf("fiche locale et association: %+v", v)
	}
	ending := jsonResult[struct {
		Next video `json:"next"`
	}](t, request(t, g, http.MethodGet, "/api/next?id="+url.QueryEscape(v.ID), nil, true, nil))
	if ending.Next.Path != next || ending.Next.EpisodeNumber == nil || *ending.Next.EpisodeNumber != 10 {
		t.Fatalf("prochain épisode: %+v", ending.Next)
	}
	if created := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/profiles", reply{"name": "Second"}, true, nil)); created["ok"] != true {
		t.Fatalf("créer un profil: %v", created)
	}
	second := jsonResult[video](t, request(t, g, http.MethodGet, "/api/details?id="+url.QueryEscape(v.ID), nil, true, nil))
	if second.Progress != nil {
		t.Fatalf("position d’un autre profil divulguée: %+v", second.Progress)
	}
	if selected := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/profiles/select", reply{"id": "default"}, true, nil)); selected["ok"] != true {
		t.Fatalf("revenir au profil principal: %v", selected)
	}
	progress["ended"] = true
	progress["time"] = 250
	marked := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/progress", progress, true, nil))
	if marked["completed"] != true {
		t.Fatalf("fin de vidéo: %v", marked)
	}
	if _, err := os.Stat(first); err != nil {
		t.Fatalf("fichier personnel effacé: %v", err)
	}
	finished := jsonResult[video](t, request(t, g, http.MethodGet, "/api/details?id="+url.QueryEscape(v.ID), nil, true, nil))
	if finished.FinishedAt <= 0 || finished.Progress != nil {
		t.Fatalf("état après lecture: %+v", finished)
	}
}

func TestLegacyCatalogueMigrationIsIdempotent(t *testing.T) {
	config := testConfig(t)
	file := filepath.Join(config.DataDir, "catalogue.sqlite3")
	if err := os.MkdirAll(config.DataDir, 0o700); err != nil {
		t.Fatal(err)
	}
	legacy, err := sql.Open("sqlite3", file)
	if err != nil {
		t.Fatal(err)
	}
	_, err = legacy.Exec(`
		create table videos(id text primary key,title text,thumb text,duration integer,channel text);
		insert into videos values('dQw4w9WgXcQ','Archive','',240,'Chaîne');
		create table playback(id text primary key,path text,current real,duration real,updated real);
		insert into playback values('dQw4w9WgXcQ','/tmp/ancien.mp4',33,240,100);
		create table temporary_downloads(id text primary key,path text,created real);
	`)
	if err != nil {
		_ = legacy.Close()
		t.Fatal(err)
	}
	if err := legacy.Close(); err != nil {
		t.Fatal(err)
	}
	g := testGateway(t, config)
	if err := initializeDatabase(t.Context(), g.db); err != nil {
		t.Fatal(err)
	}
	var retrieved float64
	if err := g.db.QueryRow("select current from playback_profile where profile='default' and id='dQw4w9WgXcQ'").Scan(&retrieved); err != nil || retrieved != 33 {
		t.Fatalf("reprise non migrée: %v, %v", retrieved, err)
	}
	var genre string
	if err := g.db.QueryRow("select genre from videos where id='dQw4w9WgXcQ'").Scan(&genre); err != nil || genre != "" {
		t.Fatalf("colonne vidéo non migrée: %v, %v", genre, err)
	}
}

func TestManagedPlaybackCleanupPreservesPinnedAndPersonalFiles(t *testing.T) {
	g := testGateway(t, testConfig(t))
	for _, entry := range []struct {
		id, stage string
		kept      bool
	}{
		{"twitch:2", "0123456789abcdef", false},
		{"twitch:3", "fedcba9876543210", true},
	} {
		path := filepath.Join(g.downloadsDir(), entry.stage, "Movies", "Vidéo.mp4")
		writeFixture(t, path, entry.id)
		if _, err := g.db.Exec("insert into temporary_downloads values(?,?,?,?)", entry.id, path, 1, entry.kept); err != nil {
			t.Fatal(err)
		}
		state := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/progress",
			reply{"id": entry.id, "path": path, "time": 95, "duration": 100, "closing": true}, true, nil))
		if state["completed"] != true {
			t.Fatalf("état de fin de lecture: %v", state)
		}
		_, err := os.Stat(path)
		if entry.kept && err != nil || !entry.kept && !os.IsNotExist(err) {
			t.Fatalf("conservation de %v incorrecte: %v", entry, err)
		}
	}
}

func TestDownloadRecoveryUsesHistoryAndPrunesOnlyRegisteredStreams(t *testing.T) {
	g := testGateway(t, testConfig(t))
	cases := []struct {
		id, stage             string
		kept, resume, removed bool
		finished              float64
	}{
		{"twitch:2", "0123456789abcdef", false, false, true, 200},
		{"twitch:3", "fedcba9876543210", true, false, false, 200},
		{"twitch:4", "1123456789abcdef", false, true, false, 200},
		{"twitch:5", "2123456789abcdef", false, false, false, 50},
	}
	for _, entry := range cases {
		folder := filepath.Join(g.downloadsDir(), entry.stage)
		file := filepath.Join(folder, "Movies", "Vidéo.mp4")
		stream := filepath.Join(folder, "stream", "index.m3u8")
		writeFixture(t, file, entry.id)
		writeFixture(t, stream, "tampon de lecture")
		if _, err := g.db.Exec("insert into temporary_downloads values(?,?,?,?)", entry.id, file, 100, entry.kept); err != nil {
			t.Fatal(err)
		}
		if _, err := g.db.Exec("insert into completed_playback values(?,?,?)", "default", entry.id, entry.finished); err != nil {
			t.Fatal(err)
		}
		if entry.resume {
			if _, err := g.db.Exec("insert into playback_profile values(?,?,?,?,?,?)", "default", entry.id, file, 52, 200, 220); err != nil {
				t.Fatal(err)
			}
		}
	}
	unregistered := filepath.Join(g.downloadsDir(), "3123456789abcdef", "stream", "index.m3u8")
	writeFixture(t, unregistered, "dossier non enregistré")
	g.recoverFinishedDownloads(t.Context())
	g.pruneRegisteredStreams(t.Context())
	if _, err := os.Stat(unregistered); err != nil {
		t.Fatalf("le dossier non enregistré a été touché: %v", err)
	}
	for _, entry := range cases {
		folder := filepath.Join(g.downloadsDir(), entry.stage)
		if _, err := os.Stat(filepath.Join(folder, "stream")); !os.IsNotExist(err) {
			t.Errorf("tampon encore présent pour %s: %v", entry.id, err)
		}
		_, err := os.Stat(filepath.Join(folder, "Movies", "Vidéo.mp4"))
		if entry.removed && !os.IsNotExist(err) || !entry.removed && err != nil {
			t.Errorf("conservation inattendue pour %s: %v", entry.id, err)
		}
	}
}

func TestFFprobeReadsOnlyTheOpenVideo(t *testing.T) {
	probe, err := exec.LookPath("ffprobe")
	if err != nil {
		t.Skip("FFprobe indisponible")
	}
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("FFmpeg indisponible")
	}
	config := testConfig(t)
	name := filepath.Join(config.MoviesDir, "Clair.mp4")
	if err := os.MkdirAll(config.MoviesDir, 0o700); err != nil {
		t.Fatal(err)
	}
	command := exec.CommandContext(t.Context(), ffmpeg, "-v", "error", "-f", "lavfi", "-i", "color=c=red:s=64x64",
		"-t", "1", "-threads", "1", "-c:v", "mpeg4", "-metadata", "title=Fixture", name)
	if text, err := command.CombinedOutput(); err != nil {
		t.Fatalf("générer la fixture: %v %s", err, text)
	}
	result, ok := inspectVideo(t.Context(), probe, name)
	if !ok || result.Width != 64 || result.Height != 64 || result.Duration < 0.9 || result.Tags["title"] != "Fixture" {
		t.Fatalf("métadonnées FFprobe: %+v, %v", result, ok)
	}
}
