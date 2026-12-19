package portability

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func response(code int, body string) *http.Response {
	return &http.Response{StatusCode: code, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}
}

func TestPortabilityRequestsScopeHistoryAndProtectCredentials(t *testing.T) {
	since := time.Date(2026, 12, 12, 15, 20, 0, 0, time.UTC)
	client := NewClient(roundTripFunc(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Hostname() {
		case "dataportability.googleapis.com":
			if got := r.Header.Get("Authorization"); got != "Bearer fixture" {
				t.Fatalf("autorisation Google inattendue: %t", got != "")
			}
			if r.URL.Path == "/v1/portabilityArchive:initiate" && r.Method == http.MethodPost {
				var input struct {
					Resources []string
					StartTime string
				}
				if err := json.NewDecoder(r.Body).Decode(&input); err != nil || len(input.Resources) != 1 ||
					input.Resources[0] != "myactivity.youtube" || input.StartTime != since.Format(time.RFC3339) {
					t.Fatalf("portée et date de l’export: %+v, %v", input, err)
				}
				return response(http.StatusOK, `{"archiveJobId":"archive-id","accessType":"ACCESS_TYPE_TIME_BASED"}`), nil
			}
			if r.URL.Path != "/v1/archiveJobs/archive-id/portabilityArchiveState" || r.Method != http.MethodGet {
				t.Fatalf("appel de statut inattendu: %s %s", r.Method, r.URL.Path)
			}
			return response(http.StatusOK, `{"state":"COMPLETE","urls":["https://fixture.storage.googleapis.com/archive?signature=hidden"],"exportTime":"2026-12-13T10:30:00Z"}`), nil
		case "fixture.storage.googleapis.com":
			if r.Header.Get("Authorization") != "" || r.Header.Get("Cookie") != "" {
				t.Fatal("les secrets ne doivent pas être transmis au stockage")
			}
			return response(http.StatusOK, "zip fixture"), nil
		default:
			t.Fatal("domaine hors contrat")
			return nil, nil
		}
	}))
	job, err := client.Initiate(t.Context(), "fixture", since)
	if err != nil || job.ID != "archive-id" || job.AccessType != AccessTimed {
		t.Fatalf("nouvelle archive: %+v, %v", job, err)
	}
	state, err := client.Status(t.Context(), "fixture", job.ID)
	if err != nil || state.State != "COMPLETE" || len(state.URLs) != 1 || state.ExportTime.IsZero() {
		t.Fatalf("état de l’archive: %+v, %v", state, err)
	}
	data, err := client.Download(t.Context(), state.URLs[0])
	if err != nil || string(data) != "zip fixture" {
		t.Fatalf("téléchargement: %q, %v", data, err)
	}
}

func TestDownloadRejectsForeignURLsAndRedirects(t *testing.T) {
	requests := 0
	client := NewClient(roundTripFunc(func(r *http.Request) (*http.Response, error) {
		requests++
		res := response(http.StatusFound, "")
		res.Header.Set("Location", "https://example.org/archive")
		return res, nil
	}))
	for _, target := range []string{
		"https://storage.googleapis.com.example.org/file", "http://storage.googleapis.com/file",
		"https://storage.googleapis.com:444/file", "https://user@storage.googleapis.com/file",
	} {
		if _, err := client.Download(t.Context(), target); !errors.Is(err, errURL) {
			t.Fatalf("URL refusée incorrectement: %v", err)
		}
	}
	_, err := client.Download(t.Context(), "https://storage.googleapis.com/archive?signature=hidden")
	var result *HTTPError
	if requests != 1 || !errors.As(err, &result) || result.Status != http.StatusFound || strings.Contains(err.Error(), "signature") {
		t.Fatalf("redirection: %d requêtes, %v", requests, err)
	}
}
