package media

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func testTools(t *testing.T) (string, string) {
	t.Helper()
	pair := contextTools("ffmpeg", "FAUTEUIL_TEST_FFMPEG")
	probe := contextTools("ffprobe", "FAUTEUIL_TEST_FFPROBE")
	if pair == "" || probe == "" {
		t.Skip("ffmpeg et ffprobe sont nécessaires pour ce test")
	}
	return pair, probe
}

func contextTools(name, setting string) string {
	if path := os.Getenv(setting); path != "" {
		return path
	}
	path, _ := exec.LookPath(name)
	return path
}

func nonemptyFile(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular() && info.Size() > 0
}

func TestDownloadTwitchFixture(t *testing.T) {
	ffmpeg, ffprobe := testTools(t)
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	fixtures := t.TempDir()
	// Copy encoded tracks so this fixture also runs with the bundled media tools.
	clip := filepath.Join("..", "..", "tests", "macos", "media", "two-audio-tracks.mp4")
	gen := exec.CommandContext(ctx, ffmpeg, "-nostdin", "-v", "error",
		"-i", clip, "-t", "4", "-map", "0:v:0", "-map", "0:a:0", "-c", "copy",
		"-f", "hls", "-hls_time", "2", "-hls_list_size", "0",
		filepath.Join(fixtures, "input.m3u8"))
	if out, err := gen.CombinedOutput(); err != nil {
		t.Fatalf("créer la fixture : %v (%s)", err, out)
	}
	client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.Hostname() != "test.ttvnw.net" {
			return nil, errors.New("untrusted request")
		}
		bytes, err := os.ReadFile(filepath.Join(fixtures, filepath.Base(r.URL.Path)))
		if err != nil {
			return nil, err
		}
		return testResponse(http.StatusOK, string(bytes)), nil
	})}
	address, _ := url.Parse("https://test.ttvnw.net/input.m3u8")
	source := Source{
		Details: Details{ID: "twitch:1", Title: "  Série: ../ replay  ", Duration: 4, Channel: "Test"},
		bitrate: 1 << 20,
		media:   address,
		http:    client,
	}
	stage := t.TempDir()
	if err := os.Chmod(stage, 0o700); err != nil {
		t.Fatal(err)
	}
	var updates []Progress
	downloader := Downloader{ffmpeg, ffprobe, 1}
	artifact, err := downloader.Run(ctx, source, stage, func(p Progress) { updates = append(updates, p) })
	if err != nil {
		t.Fatal(err)
	}
	if len(updates) == 0 || !updates[len(updates)-1].Done || !updates[len(updates)-1].Playable {
		t.Fatalf("dernière mise à jour inattendue : %v", updates)
	}
	if !strings.HasPrefix(artifact.Path, filepath.Join(stage, "Movies")+"/") ||
		!strings.HasSuffix(artifact.Path, ".mp4") || !nonemptyFile(artifact.StreamPath) {
		t.Fatalf("sorties inattendues : %+v", artifact)
	}
	decode := exec.CommandContext(ctx, ffmpeg, "-nostdin", "-v", "error", "-xerror",
		"-i", artifact.Path, "-map", "0:v:0", "-map", "0:a:0",
		"-t", "1", "-c:v", "mjpeg", "-c:a", "aac", "-f", "null", "-")
	if out, err := decode.CombinedOutput(); err != nil {
		t.Fatalf("décoder l’audio et la vidéo : %v (%s)", err, out)
	}
}

func TestDownloadCancellationStopsSegmentAndRemovesPartialOutput(t *testing.T) {
	ffmpeg, ffprobe := testTools(t)
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	started, stopped := make(chan struct{}), make(chan struct{})
	client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/input.m3u8" {
			return testResponse(http.StatusOK, "#EXTM3U\n#EXTINF:4.000,\n0.ts\n#EXT-X-ENDLIST\n"), nil
		}
		close(started)
		<-r.Context().Done()
		close(stopped)
		return nil, r.Context().Err()
	})}
	address, _ := url.Parse("https://test.ttvnw.net/input.m3u8")
	source := Source{
		Details: Details{ID: "twitch:1", Title: "Replay interrompu", Duration: 4},
		bitrate: 1 << 20,
		media:   address,
		http:    client,
	}
	stage := t.TempDir()
	if err := os.Chmod(stage, 0o700); err != nil {
		t.Fatal(err)
	}
	result := make(chan error, 1)
	go func() {
		_, err := (Downloader{ffmpeg, ffprobe, 1}).Run(ctx, source, stage, nil)
		result <- err
	}()
	select {
	case <-started:
		cancel()
	case err := <-result:
		t.Fatalf("le relais n’a pas demandé de segment : %v", err)
	case <-ctx.Done():
		t.Fatal("le relais n’a pas démarré")
	}
	select {
	case err := <-result:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("erreur d’annulation inattendue : %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("le téléchargement est toujours actif")
	}
	select {
	case <-stopped:
	case <-time.After(5 * time.Second):
		t.Fatal("la requête amont est toujours active")
	}
	if files, err := os.ReadDir(stage); err != nil || len(files) != 0 {
		t.Fatalf("le dossier provisoire n’est pas vide : %v (%v)", files, err)
	}
}

func TestRelayRespectsByteBudget(t *testing.T) {
	var output bytes.Buffer
	writer := relayWriter{&output, &segmentRelay{remain: 3}}
	if _, err := writer.Write([]byte("abc")); err != nil {
		t.Fatal(err)
	}
	if written, err := writer.Write([]byte("overflow")); written != 0 || !errors.Is(err, ErrDiskSpace) {
		t.Fatalf("dépassement accepté : %d octets (%v)", written, err)
	}
	if output.String() != "abc" {
		t.Fatalf("flux modifié hors budget : %q", output.String())
	}
}

// The opt-in network smoke test remuxes at most two Twitch segments in a
// temporary directory. It exercises the real signed manifest and both tracks.
func TestLiveTwitchReplay(t *testing.T) {
	raw := os.Getenv("FAUTEUIL_TEST_TWITCH")
	if raw == "" {
		t.Skip("FAUTEUIL_TEST_TWITCH non défini")
	}
	ffmpeg, ffprobe := testTools(t)
	id, err := ParseTwitchLink(raw)
	if err != nil || id == "" {
		t.Fatal("lien Twitch invalide")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 90*time.Second)
	defer cancel()
	client := NewTwitchClient()
	details, err := client.Details(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	source, err := client.Resolve(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	if details.Title != source.Details.Title || details.Duration != source.Details.Duration {
		t.Fatal("métadonnées fiche et lecture incohérentes")
	}
	content, err := readRemote(ctx, source.http, source.media, 4<<20)
	if err != nil {
		t.Fatal(err)
	}
	playlist, err := parseMediaPlaylist(source.media, content)
	if err != nil {
		t.Fatal(err)
	}
	playlist.segments = playlist.segments[:min(2, len(playlist.segments))]
	playlist.seconds = 0
	for _, segment := range playlist.segments {
		playlist.seconds += segment.seconds
	}
	stage := t.TempDir()
	if err := os.Chmod(stage, 0o700); err != nil {
		t.Fatal(err)
	}
	artifact, err := (Downloader{ffmpeg, ffprobe, 1}).run(ctx, source, stage, playlist, nil)
	if err != nil {
		t.Fatal(err)
	}
	if details.Thumbnail != "" && !nonemptyFile(artifact.Thumbnail) {
		t.Fatal("la jaquette du replay n’a pas été conservée")
	}
	decode := exec.CommandContext(ctx, ffmpeg, "-nostdin", "-v", "error", "-xerror",
		"-i", artifact.Path, "-map", "0:v:0", "-map", "0:a:0",
		"-t", "1", "-c:v", "mjpeg", "-c:a", "aac", "-f", "null", "-")
	if out, err := decode.CombinedOutput(); err != nil {
		t.Fatalf("décoder l’audio et la vidéo : %v (%s)", err, out)
	}
	t.Logf("%s — %g secondes audio et vidéo vérifiées", details.Title, playlist.seconds)
}
