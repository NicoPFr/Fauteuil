package gateway

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"sync"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
	"github.com/NicoPFr/Fauteuil/internal/portability"
)

const sessionHeader = "X-Cinema-Import"

// Gateway owns the catalogue connection and the capability key for this launch.
type Gateway struct {
	config               Config
	db                   *sql.DB
	covers               sync.Mutex
	removal              sync.Mutex
	workers              sync.WaitGroup
	running              context.Context
	cancel               context.CancelFunc
	jobs                 map[string]*twitchJob
	twitch               *media.TwitchClient
	google               *googleAuthorization
	feedRefresh          chan struct{}
	seriesRefresh        sync.Mutex
	historyCache         youtubeHistoryCache
	historyNotifications chan struct{}
}

// Open initializes the catalogue, including directories created by prior versions.
func Open(ctx context.Context, config Config) (*Gateway, error) {
	g, err := openGateway(ctx, config)
	if err != nil {
		return nil, err
	}
	g.startHistoryWorker(historyProcessor{api: portability.NewClient(nil), token: g.historyToken, commit: g.commitHistoryArchive})
	return g, nil
}

func openGateway(ctx context.Context, config Config) (*Gateway, error) {
	if err := config.validate(); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(config.DataDir, 0o700); err != nil {
		return nil, err
	}
	var err error
	if config.DataDir, err = establishedPath(config.DataDir); err != nil {
		return nil, err
	}
	if config.MoviesDir, err = establishedPath(config.MoviesDir); err != nil {
		return nil, err
	}
	db, err := openDatabase(ctx, config.DataDir)
	if err != nil {
		return nil, err
	}
	running, cancel := context.WithCancel(ctx)
	g := &Gateway{config: config, db: db, running: running, cancel: cancel,
		jobs: make(map[string]*twitchJob), twitch: media.NewTwitchClient(),
		feedRefresh: make(chan struct{}, 1), historyNotifications: make(chan struct{}, 1),
		google: newGoogleAuthorization(config.Runtime)}
	g.recoverFinishedDownloads(ctx)
	g.pruneRegisteredStreams(ctx)
	g.pruneAbandonedStages(ctx, time.Now())
	return g, nil
}

// Close releases the catalogue after the HTTP listener has shut down.
func (g *Gateway) Close() error {
	g.removal.Lock()
	g.cancel()
	g.removal.Unlock()
	g.workers.Wait()
	return g.db.Close()
}

type reply map[string]any
type endpoint func(*http.Request) (any, error)
type clientError string

func (e clientError) Error() string { return string(e) }

func writeJSON(w http.ResponseWriter, value any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	if err := json.NewEncoder(w).Encode(value); err != nil {
		// Usually the native window cancelled its request while navigating away.
		slog.Debug("écriture de la réponse interrompue", "error", err)
	}
}

func apiEndpoint(fn endpoint) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		result, err := fn(r)
		if err == nil {
			writeJSON(w, result)
			return
		}
		var failure clientError
		if errors.As(err, &failure) {
			writeJSON(w, reply{"ok": false, "error": failure.Error()})
			return
		}
		slog.Debug("requête de la médiathèque interrompue", "error", err)
		writeJSON(w, reply{"ok": false, "error": "La médiathèque locale n’a pas pu traiter la demande."})
	}
}

func body[T any](r *http.Request) (T, error) {
	var out T
	decoder := json.NewDecoder(r.Body)
	if err := decoder.Decode(&out); err != nil {
		return out, clientError("Requête invalide.")
	}
	if err := decoder.Decode(new(json.RawMessage)); !errors.Is(err, io.EOF) {
		return out, clientError("Requête invalide.")
	}
	return out, nil
}

func readAtMost(source io.Reader, limit int64) ([]byte, error) {
	data, err := io.ReadAll(io.LimitReader(source, limit+1))
	if err == nil && int64(len(data)) > limit {
		err = errors.New("réponse trop volumineuse")
	}
	return data, err
}

// Handler accepts native application requests on the specified bound port.
// Only file URLs issued to the native window can be consumed without its header.
func (g *Gateway) Handler(port uint16) http.Handler {
	routes := http.NewServeMux()
	routes.HandleFunc("GET /api/health", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, reply{"ok": true})
	})
	for pattern, handle := range map[string]endpoint{
		"GET /api/profiles":                         g.profiles,
		"POST /api/profiles":                        g.createProfile,
		"POST /api/profiles/select":                 g.selectProfile,
		"POST /api/profiles/delete":                 g.deleteProfile,
		"GET /api/library":                          g.library,
		"GET /api/details":                          g.details,
		"GET /api/search":                           g.search,
		"GET /api/search-history":                   g.searchHistory,
		"GET /api/playlists":                        g.playlists,
		"GET /api/playlist":                         g.playlist,
		"POST /api/playlist/import":                 g.importPlaylist,
		"POST /api/playlists/sync":                  g.syncPlaylists,
		"GET /api/next":                             g.next,
		"GET /api/series/following":                 g.listFollowedSeries,
		"POST /api/series/follow":                   g.followSeries,
		"POST /api/series/unfollow":                 g.unfollowSeries,
		"POST /api/series/check":                    g.checkSeries,
		"GET /api/series/alerts":                    g.episodeAlerts,
		"POST /api/series/alerts":                   g.updateEpisodeAlerts,
		"GET /api/storage":                          g.storage,
		"POST /api/storage/clean-covers":            g.cleanCovers,
		"GET /api/viewing-history":                  g.viewingHistory,
		"GET /api/local/imports":                    g.localImports,
		"POST /api/local/import":                    g.importVideos,
		"POST /api/local/unlink":                    g.unlinkVideo,
		"GET /api/watchlist":                        g.watchlist,
		"POST /api/watchlist":                       g.updateWatchlist,
		"POST /api/play":                            g.play,
		"POST /api/download/keep":                   g.keepDownload,
		"GET /api/download/status":                  g.downloadStatus,
		"POST /api/download/remove":                 g.removeDownload,
		"POST /api/progress":                        g.progress,
		"GET /api/playback/preferences":             g.preferences,
		"POST /api/playback/preferences":            g.savePreferences,
		"POST /api/playback/resume":                 g.hideResume,
		"GET /api/google/status":                    g.googleStatus,
		"GET /api/google/watch-history":             g.historyStatus,
		"POST /api/google/watch-history/sync":       g.syncHistory,
		"POST /api/google/watch-history/disconnect": g.historyDisconnect,
		"GET /api/google/suggestions":               g.googleSuggestions,
		"GET /api/google/trending":                  g.googleTrending,
		"POST /api/google/start":                    func(r *http.Request) (any, error) { return g.startGoogle(r, port) },
		"POST /api/google/cancel":                   g.cancelGoogle,
		"POST /api/google/disconnect":               g.disconnectGoogle,
		"POST /api/google/settings":                 g.saveGoogleSettings,
	} {
		routes.HandleFunc(pattern, apiEndpoint(handle))
	}
	routes.HandleFunc("GET /api/media", g.media)
	routes.HandleFunc("GET /api/thumb", g.thumbnail)
	routes.HandleFunc("GET /api/subtitle", g.subtitle)
	routes.HandleFunc("GET /api/stream/{stage}/{ticket}/{file}", g.stream)
	routes.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		g.googleCallback(w, r, port)
	})

	localAddress := net.JoinHostPort("127.0.0.1", strconv.Itoa(int(port)))
	localHostname := net.JoinHostPort("localhost", strconv.Itoa(int(port)))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != localAddress && r.Host != localHostname {
			http.Error(w, "Serveur local", http.StatusForbidden)
			return
		}
		callback := r.Method == http.MethodGet && r.URL.Path == "/" && r.URL.Query().Has("state")
		if origin := r.Header.Get("Origin"); origin != "" && origin != "http://"+r.Host {
			http.Error(w, "Origine externe interdite", http.StatusForbidden)
			return
		}
		if site := r.Header.Get("Sec-Fetch-Site"); site == "cross-site" && !callback {
			http.Error(w, "Requête externe interdite", http.StatusForbidden)
			return
		}
		if len(r.URL.RawQuery) > 32768 {
			http.Error(w, "Requête trop longue", http.StatusRequestURITooLong)
			return
		}
		if r.URL.Path == "/" && (r.Method == http.MethodGet || r.Method == http.MethodHead) && !callback {
			http.NotFound(w, r)
			return
		}
		if !callback && !g.authorized(r) {
			w.Header().Set("Cache-Control", "no-store")
			http.Error(w, "Session invalide", http.StatusForbidden)
			return
		}
		if r.Method == http.MethodPost {
			kind, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
			if err != nil || kind != "application/json" {
				http.Error(w, "Une requête JSON est requise", http.StatusUnsupportedMediaType)
				return
			}
			r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		}
		w.Header().Set("X-Content-Type-Options", "nosniff")
		routes.ServeHTTP(w, r)
	})
}

func (g *Gateway) authorized(r *http.Request) bool {
	if subtle.ConstantTimeCompare([]byte(r.Header.Get(sessionHeader)), []byte(g.config.Token)) == 1 {
		return true
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		return false
	}
	switch r.URL.Path {
	case "/api/media", "/api/thumb", "/api/subtitle":
	default:
		return g.authorizedStream(r.URL.Path)
	}
	values, err := url.ParseQuery(r.URL.RawQuery)
	if err != nil || len(values["ticket"]) != 1 {
		return false
	}
	ticket := values.Get("ticket")
	values.Del("ticket")
	return hmac.Equal([]byte(ticket), []byte(g.signature(r.URL.Path, values)))
}

func (g *Gateway) signature(endpoint string, fields url.Values) string {
	mac := hmac.New(sha256.New, []byte(g.config.Token))
	_, _ = fmt.Fprintf(mac, "%s\n%s", endpoint, fields.Encode())
	return hex.EncodeToString(mac.Sum(nil))
}

func (g *Gateway) fileURL(endpoint, key, path string) string {
	fields := url.Values{key: []string{path}}
	fields.Set("ticket", g.signature(endpoint, fields))
	return endpoint + "?" + fields.Encode()
}
