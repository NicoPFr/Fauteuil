package gateway

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

type downloadTestTransport func(*http.Request) (*http.Response, error)

func (transport downloadTestTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	return transport(req)
}

func TestOfflinePlaybackWhileTwitchDownloadIsActive(t *testing.T) {
	const offlineID = "twitch:2"
	const remoteID = "twitch:1"
	config := testConfig(t)
	g := testGateway(t, config)
	movie := filepath.Join(g.downloadsDir(), "0123456789abcdef", "Replay.mp4")
	writeFixture(t, movie, "0123456789")
	if _, err := g.db.Exec(`insert into temporary_downloads(id,path,created,kept) values(?,?,?,1)`,
		offlineID, movie, epoch(time.Now())); err != nil {
		t.Fatal(err)
	}

	// Hold the provider's playlist request after the real gateway has registered the job.
	hold, release := context.WithTimeout(t.Context(), 5*time.Second)
	defer release()
	playlistRequested := make(chan struct{})
	g.twitch = media.NewTwitchClientWithTransport(downloadTestTransport(func(req *http.Request) (*http.Response, error) {
		switch req.URL.Host {
		case "gql.twitch.tv":
			const details = `{"data":{"video":{"id":"1","title":"Replay distant","lengthSeconds":100},
				"videoPlaybackAccessToken":{"signature":"fixture","value":"fixture"}}}`
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(details))}, nil
		case "usher.ttvnw.net":
			close(playlistRequested)
			select {
			case <-hold.Done():
				return nil, hold.Err()
			case <-req.Context().Done():
				return nil, req.Context().Err()
			}
		default:
			return nil, fmt.Errorf("requête inattendue vers %s", req.URL.Host)
		}
	}))
	keepRequest := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "http://127.0.0.1:8765/api/download/keep",
		strings.NewReader(`{"id":"`+remoteID+`"}`))
	keepRequest.Header.Set(sessionHeader, g.config.Token)
	keepRequest.Header.Set("Content-Type", "application/json")
	keepResponse := httptest.NewRecorder()
	saved := make(chan struct{})
	go func() {
		defer close(saved)
		g.Handler(8765).ServeHTTP(keepResponse, keepRequest)
	}()
	select {
	case <-playlistRequested:
	case <-saved:
		t.Fatalf("le transfert s’est terminé avant la requête de playlist: %s", keepResponse.Body)
	case <-hold.Done():
		t.Fatal("le transfert n’a pas atteint la requête de playlist")
	}
	statusPath := "/api/download/status?id=" + remoteID
	if status := jsonResult[reply](t, request(t, g, http.MethodGet, statusPath, nil, true, nil)); status["active"] != true {
		t.Fatalf("le transfert n’est pas actif: %v", status)
	}

	source := jsonResult[playbackSource](t, request(t, g, http.MethodPost, "/api/play", reply{"id": offlineID}, true, nil))
	if !source.OK || source.ID != offlineID || source.Path != movie || source.Temporary {
		t.Fatalf("la copie hors ligne n’a pas été ouverte: %+v", source)
	}
	read := request(t, g, http.MethodGet, source.MediaURL, nil, false, http.Header{"Range": {"bytes=2-5"}})
	if read.Code != http.StatusPartialContent || read.Body.String() != "2345" {
		t.Fatalf("lecture hors ligne: HTTP %d %q", read.Code, read.Body)
	}
	progress := reply{"id": offlineID, "path": movie, "time": 27, "duration": 100}
	if result := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/progress", progress, true, nil)); result["ok"] != true {
		t.Fatalf("la progression n’a pas été enregistrée: %v", result)
	}
	var position float64
	if err := g.db.QueryRow(`select current from playback_profile where profile='default' and id=?`, offlineID).Scan(&position); err != nil || position != 27 {
		t.Fatalf("position enregistrée = %v, erreur = %v", position, err)
	}
	if status := jsonResult[reply](t, request(t, g, http.MethodGet, statusPath, nil, true, nil)); status["active"] != true || hold.Err() != nil {
		t.Fatalf("le transfert s’est arrêté avant la fin des opérations locales: %v", status)
	}

	release()
	select {
	case <-saved:
	case <-time.After(5 * time.Second):
		t.Fatal("le transfert de test est toujours actif après libération")
	}
	if status := jsonResult[reply](t, request(t, g, http.MethodGet, statusPath, nil, true, nil)); status["active"] != false {
		t.Fatalf("le transfert terminé est encore actif: %v", status)
	}
}
