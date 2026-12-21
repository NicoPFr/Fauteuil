//go:build darwin

package packaging

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/distribution"
	_ "github.com/mattn/go-sqlite3"
)

// TestPackagedPlayback exercises the actual signed service, media tools and SQLite
// migration from a finished bundle without launching a macOS application window.
func TestPackagedPlayback(t *testing.T) {
	app := os.Getenv("FAUTEUIL_TEST_APP")
	if app == "" {
		t.Skip("FAUTEUIL_TEST_APP doit désigner un bundle compilé signé")
	}
	artifact, err := filepath.Abs(app)
	if err != nil {
		t.Fatal(err)
	}
	issues, err := distribution.AuditBundle(artifact)
	if err != nil || len(issues) != 0 {
		t.Fatalf("audit du bundle: %v, %v", issues, err)
	}
	bundleCommand(t, "/usr/bin/codesign", "--verify", "--deep", "--strict", artifact)
	resources := filepath.Join(artifact, "Contents", "Resources")
	runtimes, err := os.ReadDir(filepath.Join(resources, "runtime"))
	if err != nil {
		t.Fatal(err)
	}
	var checked int
	for _, entry := range runtimes {
		arch := entry.Name()
		if !entry.IsDir() || (arch != "arm64" && arch != "x86_64") {
			t.Fatalf("runtime inattendu: %s", arch)
		}
		if selected := os.Getenv("FAUTEUIL_TEST_ARCH"); selected != "" && arch != selected {
			continue
		}
		checked++
		t.Run(arch, func(t *testing.T) {
			checkPackagedPlayback(t, resources, arch)
		})
	}
	if checked == 0 {
		t.Fatal("aucune architecture à tester dans le bundle")
	}
}

func bundleCommand(t *testing.T, name string, args ...string) {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%s: %v\n%s", filepath.Base(name), err, output)
	}
}

func checkPackagedPlayback(t *testing.T, resources, arch string) {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	data, movies := filepath.Join(dir, "Data"), filepath.Join(dir, "Movies")
	for _, folder := range []string{data, movies} {
		if err := os.Mkdir(folder, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	stage := filepath.Join(resources, "runtime", arch)
	ffmpeg := filepath.Join(stage, "bin", "ffmpeg")
	file := filepath.Join(movies, "Un film de test.mp4")
	audio := filepath.Join(dir, "fixture.wav")
	if err := os.WriteFile(audio, fixtureAudio(), 0o600); err != nil {
		t.Fatal(err)
	}
	bundleCommand(t, "/usr/bin/arch", "-"+arch, ffmpeg, "-nostdin", "-v", "error",
		"-i", filepath.Join(resources, "ouverture-fauteuil.mp4"), "-i", audio,
		"-t", "2", "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-c:a", "aac", "-movflags", "+faststart", file)
	id := "local:" + file
	seedLegacyPlayback(t, data, id, file)
	server := startFixtureService(t, arch, stage, data, movies)
	checkPosition(t, server, id, 0.5)

	played := struct {
		OK       bool   `json:"ok"`
		MediaURL string `json:"media_url"`
	}{}
	server.json(t, http.MethodPost, "/api/play", map[string]string{"id": id}, &played)
	if !played.OK || !strings.HasPrefix(played.MediaURL, "/api/media?") || strings.Contains(played.MediaURL, server.token) {
		t.Fatalf("URL de lecture invalide: %+v", played)
	}
	checkRange(t, server, played.MediaURL, http.StatusPartialContent)
	bundleCommand(t, "/usr/bin/arch", "-"+arch, ffmpeg, "-nostdin", "-v", "error",
		"-protocol_whitelist", "http,tcp", "-i", server.origin+played.MediaURL, "-map", "0:v:0", "-map", "0:a:0",
		"-c:v", "mjpeg", "-c:a", "aac", "-t", "1", "-f", "null", "-")

	var progress struct {
		OK bool `json:"ok"`
	}
	server.json(t, http.MethodPost, "/api/progress", map[string]any{
		"id": id, "path": file, "time": 1.25, "duration": 2.0,
	}, &progress)
	if !progress.OK {
		t.Fatal("le service n’a pas enregistré la position")
	}
	server.stop(t)
	restarted := startFixtureService(t, arch, stage, data, movies)
	checkPosition(t, restarted, id, 1.25)
	checkRange(t, restarted, played.MediaURL, http.StatusForbidden)
}

// Generate two seconds of PCM directly so the test exercises the same stripped
// FFmpeg build as the product, which omits the virtual device inputs.
func fixtureAudio() []byte {
	const samples = 2 * 22050
	header := []byte("RIFF\x00\x00\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x22\x56\x00\x00\x44\xac\x00\x00\x02\x00\x10\x00data\x00\x00\x00\x00")
	binary.LittleEndian.PutUint32(header[4:8], 36+2*samples)
	binary.LittleEndian.PutUint32(header[40:44], 2*samples)
	data := make([]byte, len(header)+2*samples)
	copy(data, header)
	for i := range samples {
		level := int16(4000)
		if i%100 < 50 {
			level = -level
		}
		binary.LittleEndian.PutUint16(data[len(header)+2*i:], uint16(level))
	}
	return data
}

func seedLegacyPlayback(t *testing.T, data, id, file string) {
	t.Helper()
	db, err := sql.Open("sqlite3", filepath.Join(data, "catalogue.sqlite3"))
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = db.Close() }()
	if _, err := db.ExecContext(t.Context(), `create table playback(
		id text primary key, path text, current real, duration real, updated real)`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(t.Context(), "insert into playback values(?,?,0.5,2,1700000000)", id, file); err != nil {
		t.Fatal(err)
	}
}

type fixtureService struct {
	origin, token string
	http          *http.Client
	lifetime      io.WriteCloser
	stopped       chan struct{}
	err           error
}

func startFixtureService(t *testing.T, arch, stage, data, movies string) *fixtureService {
	t.Helper()
	token := rand.Text()
	cmd := exec.CommandContext(t.Context(), "/usr/bin/arch", "-"+arch, filepath.Join(stage, "bin", "fauteuil-service"))
	cmd.Env = append(os.Environ(), "CINEMA_DATA_DIR="+data, "CINEMA_MOVIES_DIR="+movies,
		"CINEMA_IMPORT_TOKEN="+token, "CINEMA_PORT=0", "FAUTEUIL_RUNTIME="+stage, "FAUTEUIL_LIFETIME_STDIN=1")
	cmd.Stderr = os.Stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	lifetime, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	service := &fixtureService{
		token: token, lifetime: lifetime, stopped: make(chan struct{}),
		http: &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{},
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
	}
	t.Cleanup(func() {
		_ = cmd.Process.Kill()
		<-service.stopped
		service.http.CloseIdleConnections()
	})
	ready := make(chan string, 1)
	go func() {
		scanner := bufio.NewScanner(stdout)
		if scanner.Scan() {
			ready <- scanner.Text()
			_, _ = io.Copy(io.Discard, stdout)
		}
		close(ready)
		service.err = cmd.Wait()
		close(service.stopped)
	}()
	select {
	case line := <-ready:
		address, hasPrefix := strings.CutPrefix(line, "ready ")
		host, port, err := net.SplitHostPort(address)
		if !hasPrefix || err != nil || host != "127.0.0.1" || port == "0" {
			t.Fatalf("adresse de test inattendue: %q", line)
		}
		service.origin = "http://" + net.JoinHostPort(host, port)
	case <-time.After(15 * time.Second):
		t.Fatal("le service n’a pas démarré")
	}
	return service
}

func (s *fixtureService) stop(t *testing.T) {
	t.Helper()
	if err := s.lifetime.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-s.stopped:
		if s.err != nil {
			t.Fatal(s.err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("le service ne s’est pas arrêté à temps")
	}
}

func (s *fixtureService) json(t *testing.T, method, path string, input, output any) {
	t.Helper()
	var body io.Reader
	if input != nil {
		payload, err := json.Marshal(input)
		if err != nil {
			t.Fatal(err)
		}
		body = bytes.NewReader(payload)
	}
	request, err := http.NewRequestWithContext(t.Context(), method, s.origin+path, body)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("X-Cinema-Import", s.token)
	request.Header.Set("Content-Type", "application/json")
	reply, err := s.http.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = reply.Body.Close() }()
	if reply.StatusCode != http.StatusOK {
		t.Fatalf("%s %s: %s", method, path, reply.Status)
	}
	if err := json.NewDecoder(io.LimitReader(reply.Body, 1<<20)).Decode(output); err != nil {
		t.Fatal(err)
	}
}

func checkPosition(t *testing.T, server *fixtureService, id string, expected float64) {
	t.Helper()
	var library []struct {
		ID       string  `json:"id"`
		Local    bool    `json:"local"`
		Duration float64 `json:"duration"`
		Progress struct {
			Current float64 `json:"current"`
		} `json:"progress"`
	}
	server.json(t, http.MethodGet, "/api/library", nil, &library)
	if len(library) != 1 || library[0].ID != id || !library[0].Local ||
		library[0].Duration < 1 || library[0].Progress.Current != expected {
		t.Fatalf("la médiathèque ou la position %g n’a pas survécu: %+v", expected, library)
	}
}

func checkRange(t *testing.T, server *fixtureService, path string, status int) {
	t.Helper()
	request, err := http.NewRequestWithContext(t.Context(), http.MethodGet, server.origin+path, nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Range", "bytes=0-31")
	response, err := server.http.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = response.Body.Close() }()
	if response.StatusCode != status {
		t.Fatalf("ticket de lecture: HTTP %d au lieu de %d", response.StatusCode, status)
	}
	if status == http.StatusPartialContent {
		data, err := io.ReadAll(io.LimitReader(response.Body, 33))
		if err != nil || len(data) != 32 || !strings.HasPrefix(response.Header.Get("Content-Range"), "bytes 0-31/") {
			t.Fatalf("lecture par plage incohérente (%d octets): %v", len(data), err)
		}
	}
}
