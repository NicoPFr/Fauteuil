// Command fixture runs the production gateway with controlled AVKit test fixtures.
package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/gateway"
	"github.com/NicoPFr/Fauteuil/internal/media"
)

const (
	stageID     = "0123456789abcdef"
	recoveryID  = "abcdefghijk"
	readyID     = "readyVideo1"
	cachedID    = "cachedId111"
	twitchID    = "twitch:123456"
	pendingID   = "pendingId11"
	failureID   = "failureId11"
	queuedID    = "queuedId111"
	streamPath  = "/api/stream/" + stageID + "/"
	tokenHeader = "X-Cinema-Import"
)

type gate struct {
	once sync.Once
	done chan struct{}
}

func newGate() *gate { return &gate{done: make(chan struct{})} }

func (g *gate) release() { g.once.Do(func() { close(g.done) }) }

func (g *gate) wait(ctx context.Context) bool {
	timer := time.NewTimer(30 * time.Second)
	defer timer.Stop()
	select {
	case <-g.done:
		return true
	case <-timer.C:
		return false
	case <-ctx.Done():
		return false
	}
}

type fixture struct {
	config    gateway.Config
	db        *sql.DB
	handler   http.Handler
	host      string
	stream    string
	openings  map[float64]*gate
	transfers map[string]struct {
		progress int
		ready    *gate
	}

	mu      sync.Mutex
	running map[string]int
	order   []string
	active  int
	peak    int
}

func newFixture(config gateway.Config, db *sql.DB, handler http.Handler, host string) *fixture {
	mac := hmac.New(sha256.New, []byte(config.Token))
	fmt.Fprint(mac, "/api/stream/"+stageID+"\n")
	return &fixture{
		config: config, db: db, handler: handler, host: host,
		stream:   streamPath + hex.EncodeToString(mac.Sum(nil)) + "/",
		openings: map[float64]*gate{7: newGate(), 8: newGate()},
		transfers: map[string]struct {
			progress int
			ready    *gate
		}{
			pendingID: {37, newGate()},
			failureID: {47, newGate()},
			queuedID:  {57, newGate()},
		},
		running: make(map[string]int),
		order:   []string{},
	}
}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: native-fixture port-file")
		os.Exit(2)
	}
	if err := run(ctx, os.Args[1]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(ctx context.Context, portFile string) error {
	config, err := gateway.ConfigFromEnvironment()
	if err != nil {
		return err
	}
	config.Port = 0
	scratch, err := filepath.EvalSymlinks(filepath.Dir(portFile))
	if err != nil {
		return err
	}
	for _, folder := range []*string{&config.DataDir, &config.MoviesDir} {
		canonical, err := filepath.EvalSymlinks(*folder)
		if err != nil {
			return err
		}
		if filepath.Dir(canonical) != scratch {
			return errors.New("les dossiers de test doivent se trouver à côté du fichier de port")
		}
		*folder = canonical
	}
	service, err := gateway.Open(ctx, config)
	if err != nil {
		return err
	}
	defer service.Close()

	dbURL := url.URL{Scheme: "file", Path: filepath.Join(config.DataDir, "catalogue.sqlite3"), RawQuery: "_busy_timeout=5000"}
	db, err := sql.Open("sqlite3", dbURL.String())
	if err != nil {
		return err
	}
	defer db.Close()
	// Keep this clip available through successive AVKit recovery scenarios.
	recovery := filepath.Join(config.DataDir, "À regarder", stageID, "fixture.mp4")
	if err := registerDownload(ctx, db, recoveryID, recovery); err != nil {
		return err
	}

	listener, err := net.Listen("tcp4", config.Address())
	if err != nil {
		return err
	}
	defer listener.Close()
	bound := listener.Addr().(*net.TCPAddr)
	handler := newFixture(config, db, service.Handler(uint16(bound.Port)), bound.String())
	server := http.Server{
		Handler: handler, ReadHeaderTimeout: 5 * time.Second,
		BaseContext: func(net.Listener) context.Context { return ctx },
	}
	result := make(chan error, 1)
	go func() { result <- server.Serve(listener) }()
	if err := os.WriteFile(portFile, []byte(strconv.Itoa(bound.Port)), 0o600); err != nil {
		_ = server.Close()
		return err
	}
	select {
	case err := <-result:
		return err
	case <-ctx.Done():
		shutdown, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		return server.Shutdown(shutdown)
	}
}

func registerDownload(ctx context.Context, db *sql.DB, id, path string) error {
	if _, err := os.Stat(path); err != nil {
		return err
	}
	_, err := db.ExecContext(ctx, "insert into temporary_downloads(id,path,created,kept) values(?,?,?,1)", id, path, time.Now().Unix())
	return err
}

type request struct {
	ID        string  `json:"id"`
	Start     float64 `json:"start"`
	ReadyOnly bool    `json:"ready_only"`
}

func fixtureRequest(r *http.Request) (request, bool) {
	const limit = 1 << 20
	data, err := io.ReadAll(io.LimitReader(r.Body, limit+1))
	_ = r.Body.Close()
	r.Body = io.NopCloser(bytes.NewReader(data))
	var input request
	if err != nil || len(data) > limit || json.Unmarshal(data, &input) != nil {
		return request{}, false
	}
	return input, true
}

func (f *fixture) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if name, ok := strings.CutPrefix(r.URL.Path, streamPath); ok && name != "" && !strings.Contains(name, "/") &&
		(r.Method == http.MethodGet || r.Method == http.MethodHead) {
		// NativeSmoke's static HLS URLs use the legacy fixture path. Let the
		// production gateway validate the path and serve all media bytes.
		forwarded := r.Clone(r.Context())
		forwarded.URL.Path, forwarded.URL.RawPath = f.stream+name, ""
		f.handler.ServeHTTP(w, forwarded)
		return
	}
	if r.Host != f.host || r.Header.Get(tokenHeader) != f.config.Token {
		f.handler.ServeHTTP(w, r)
		return
	}
	if r.Method == http.MethodPost && f.post(w, r) ||
		r.Method == http.MethodGet && f.get(w, r) {
		return
	}
	f.handler.ServeHTTP(w, r)
}

func (f *fixture) post(w http.ResponseWriter, r *http.Request) bool {
	switch r.URL.Path {
	case "/api/play", "/api/download/keep",
		"/api/native-smoke/continue", "/api/native-smoke/prepare-offline-copy", "/api/native-smoke/finish-download":
	default:
		return false
	}

	input, ok := fixtureRequest(r)
	if !ok {
		return false
	}
	switch r.URL.Path {
	case "/api/play":
		if input.ReadyOnly {
			if input.ID != readyID {
				reply(w, nil)
				return true
			}
			data, err := json.Marshal(map[string]any{"id": recoveryID, "start": input.Start, "ready_only": true})
			if err != nil {
				fail(w, err)
				return true
			}
			r.Body = io.NopCloser(bytes.NewReader(data))
			r.ContentLength = int64(len(data))
		}
		if opening, ok := f.openings[input.Start]; ok && !opening.wait(r.Context()) {
			fail(w, errors.New("Source de test restée en attente."))
			return true
		}
		return false
	case "/api/download/keep":
		transfer, ok := f.transfers[input.ID]
		if !ok {
			return false
		}
		f.holdDownload(w, r, input.ID, transfer.ready)
	case "/api/native-smoke/continue":
		opening, ok := f.openings[input.Start]
		if !ok {
			fail(w, errors.New("Position de test inconnue."))
			return true
		}
		opening.release()
		success(w)
	case "/api/native-smoke/prepare-offline-copy":
		if err := f.prepareOfflineCopy(r.Context()); err != nil {
			fail(w, err)
			return true
		}
		success(w)
	case "/api/native-smoke/finish-download":
		transfer, ok := f.transfers[input.ID]
		if !ok {
			fail(w, errors.New("Téléchargement de test inconnu."))
			return true
		}
		transfer.ready.release()
		success(w)
	}
	return true
}

func (f *fixture) get(w http.ResponseWriter, r *http.Request) bool {
	switch r.URL.Path {
	case "/api/download/status":
		id := r.URL.Query().Get("id")
		transfer, ok := f.transfers[id]
		if !ok {
			return false
		}
		f.mu.Lock()
		running := f.running[id] > 0
		f.mu.Unlock()
		var progress any
		if running {
			progress = transfer.progress
		}
		reply(w, map[string]any{"active": running, "percent": progress})
	case "/api/native-smoke/download-trace":
		f.mu.Lock()
		order, peak := append([]string{}, f.order...), f.peak
		f.mu.Unlock()
		reply(w, map[string]any{"ids": order, "max_parallel": peak})
	case "/api/search":
		id, _ := media.ParseTwitchLink(r.URL.Query().Get("q"))
		if id == twitchID {
			const metadata = `{"id":"twitch:123456","title":"Replay de test","duration":120,"description":"Un replay de démonstration.","channel":"Twitch","thumbnail":""}`
			if _, err := f.db.ExecContext(r.Context(), "insert or ignore into twitch_replays(id,metadata) values(?,?)", twitchID, metadata); err != nil {
				fail(w, err)
				return true
			}
		}
		return false
	default:
		return false
	}
	return true
}

func (f *fixture) holdDownload(w http.ResponseWriter, r *http.Request, id string, ready *gate) {
	f.mu.Lock()
	f.order = append(f.order, id)
	f.active++
	f.running[id]++
	f.peak = max(f.peak, f.active)
	f.mu.Unlock()

	completed := ready.wait(r.Context())
	f.mu.Lock()
	f.active--
	f.running[id]--
	f.mu.Unlock()

	if !completed {
		fail(w, errors.New("Téléchargement de test resté en attente."))
	} else if id == failureID {
		fail(w, errors.New("Échec de test attendu."))
	} else {
		success(w)
	}
}

func (f *fixture) prepareOfflineCopy(ctx context.Context) error {
	file, err := os.ReadFile(filepath.Join(f.config.MoviesDir, "Un autre film.mp4"))
	if err != nil {
		return err
	}
	directory := filepath.Join(f.config.DataDir, "À regarder", "fedcba9876543210")
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return err
	}
	name := filepath.Join(directory, "hors-ligne.mp4")
	if err := os.WriteFile(name, file, 0o600); err != nil {
		return err
	}
	if err := registerDownload(ctx, f.db, cachedID, name); err != nil {
		return err
	}
	_, err = f.db.ExecContext(ctx, "insert or ignore into videos(id,title,thumb,duration,channel) values(?,?,?,?,?)",
		failureID, "Échec de test", "", 400, "Fixture")
	return err
}

func reply(w http.ResponseWriter, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_ = json.NewEncoder(w).Encode(body)
}

func success(w http.ResponseWriter) { reply(w, map[string]bool{"ok": true}) }

func fail(w http.ResponseWriter, err error) { reply(w, map[string]string{"error": err.Error()}) }
