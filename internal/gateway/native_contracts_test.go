package gateway

import (
	"net/http"
	"net/url"
	"path/filepath"
	"strings"
	"testing"
)

func TestNativeRootIsNotAWebInterface(t *testing.T) {
	g := testGateway(t, testConfig(t))
	for _, tc := range []struct {
		path string
		want int
	}{
		{"/", http.StatusNotFound},
		{"/?state=unknown", http.StatusBadRequest},
		{"/api/library", http.StatusForbidden},
	} {
		got := request(t, g, http.MethodGet, tc.path, nil, false, nil)
		if got.Code != tc.want {
			t.Errorf("%s: HTTP %d, attendu %d", tc.path, got.Code, tc.want)
		}
	}
}

func TestLocalDetailProvidesDescriptionWithoutTags(t *testing.T) {
	config := testConfig(t)
	g := testGateway(t, config)
	path := filepath.Join(config.MoviesDir, "Un film.mp4")
	writeFixture(t, path, "vidéo locale")
	v := jsonResult[video](t, request(t, g, http.MethodGet,
		"/api/details?id="+url.QueryEscape("local:"+path), nil, true, nil))
	if !v.Local || v.Description == "" {
		t.Fatalf("fiche locale sans synopsis: %+v", v)
	}
}

func TestSearchMasksYouTubeShortLinkWithoutGoogle(t *testing.T) {
	g := testGateway(t, testConfig(t))
	short := "https://www.youtube.com/shorts/abcdefghijk"
	result := jsonResult[struct{ Error string }](t, request(t, g, http.MethodGet,
		"/api/search?q="+url.QueryEscape(short), nil, true, nil))
	if !strings.Contains(result.Error, "Shorts") {
		t.Fatalf("lien Shorts sans message de filtrage: %+v", result)
	}
	for _, fake := range []string{
		"https://www.youtube.com.example.org/shorts/abcdefghijk",
		"https://youtube.com@other.example.org/shorts/abcdefghijk",
		"https://other.example.org@www.youtube.com/shorts/abcdefghijk",
	} {
		if youtubeSourceURL(fake) != nil {
			t.Errorf("domaine non autorisé pris pour Youtube: %s", fake)
		}
	}
}
