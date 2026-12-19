package distribution

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
)

func TestSyncRequiresTLSAndRejectsRedirects(t *testing.T) {
	for _, address := range []string{"http://service.invalid", "https://user@service.invalid", "https://service.invalid/?x=1"} {
		if _, err := newService(address, nil); err == nil {
			t.Errorf("adresse acceptée %q", address)
		}
	}
	requests := make(chan string, 2)
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests <- r.URL.Path
		http.Redirect(w, r, "/autre", http.StatusFound)
	}))
	defer srv.Close()
	client, err := newService(srv.URL, http.Header{"Authorization": {"user_token fixture"}})
	if err != nil {
		t.Fatal(err)
	}
	client.client.Transport = srv.Client().Transport
	if _, err := client.request(t.Context(), http.MethodGet, "initial", nil, nil, nil); err == nil {
		t.Fatal("la redirection a été traitée comme un succès")
	}
	if len(requests) != 1 || <-requests != "/initial" {
		t.Fatal("la redirection a été suivie")
	}
}

func TestGLPIContentRangePagination(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/Item_Project" || r.URL.Query().Get("searchText[itemtype]") != "Software" {
			t.Errorf("requête inattendue %s", r.URL)
		}
		switch r.URL.Query().Get("range") {
		case "0-99":
			w.Header().Set("Content-Range", "0-0/2")
			_, _ = fmt.Fprintln(w, `[{"name":"premier"}]`)
		case "1-100":
			w.Header().Set("Content-Range", "1-1/2")
			_, _ = fmt.Fprintln(w, `[{"name":"second"}]`)
		default:
			w.WriteHeader(http.StatusBadRequest)
		}
	}))
	defer srv.Close()
	client, err := newService(srv.URL+"/api", make(http.Header))
	if err != nil {
		t.Fatal(err)
	}
	client.client.Transport = srv.Client().Transport
	items, err := client.list(t.Context(), "Item_Project", url.Values{"searchText[itemtype]": {"Software"}})
	if err != nil || len(items) != 2 || items[1]["name"] != "second" {
		t.Fatalf("pagination incorrecte: %v, %v", items, err)
	}
}

func TestGLPIStopsWhenPageIsRepeated(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Range", "0-0/2")
		_, _ = fmt.Fprintln(w, `[{"name":"premier"}]`)
	}))
	defer srv.Close()
	client, err := newService(srv.URL, nil)
	if err != nil {
		t.Fatal(err)
	}
	client.client.Transport = srv.Client().Transport
	if _, err := client.list(t.Context(), "Software/1/SoftwareVersion", nil); err == nil {
		t.Fatal("la pagination a accepté plusieurs fois la même page")
	}
}
