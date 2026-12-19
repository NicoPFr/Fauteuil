package media

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) {
	return f(req)
}

func testResponse(status int, content string) *http.Response {
	return &http.Response{
		StatusCode:    status,
		Header:        make(http.Header),
		Body:          io.NopCloser(strings.NewReader(content)),
		ContentLength: int64(len(content)),
	}
}

func TestParseTwitchLink(t *testing.T) {
	cases := []struct {
		input string
		id    string
		err   error
	}{
		{" https://www.twitch.tv/videos/2944566338/?t=12s ", "twitch:2944566338", nil},
		{"https://m.twitch.tv/videos/1", "twitch:1", nil},
		{"https://www.twitch.tv.evil.invalid/videos/1", "", nil},
		{"https://www.twitch.tv/streamer", "", ErrReplayLink},
		{"https://a@www.twitch.tv/videos/1", "", ErrReplayLink},
		{"https://www.twitch.tv:8080/videos/1", "", ErrReplayLink},
	}
	for _, test := range cases {
		t.Run(test.input, func(t *testing.T) {
			id, err := ParseTwitchLink(test.input)
			if id != test.id || !errors.Is(err, test.err) {
				t.Errorf("got (%q, %v), want (%q, %v)", id, err, test.id, test.err)
			}
		})
	}
}

func TestTwitchFicheAndPlaybackAreSeparate(t *testing.T) {
	const payload = `{"data":{"video":{"id":"1","title":"Épisode","description":"Résumé","lengthSeconds":30,
		"previewThumbnailURL":"https://v1.ttvnw.net/image-{width}x{height}.jpg","publishedAt":"2026-12-10T09:00:00Z",
		"owner":{"displayName":"Fauteuil"},"game":{"name":"Talk Shows"}}}}`
	calls := 0
	client := &TwitchClient{http: &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		calls++
		if req.URL.String() != twitchGraphQL || req.Header.Get("Authorization") != "" || req.Header.Get("Cookie") != "" {
			t.Fatal("unexpected Twitch request")
		}
		var gql struct{ Query string }
		if err := json.NewDecoder(req.Body).Decode(&gql); err != nil {
			t.Fatal(err)
		}
		if strings.Contains(gql.Query, "videoPlaybackAccessToken") != (calls > 1) {
			t.Fatal("playback was requested while opening the fiche")
		}
		return testResponse(http.StatusOK, payload), nil
	})}}
	details, err := client.Details(context.Background(), "twitch:1")
	if err != nil || details.Title != "Épisode" || details.Channel != "Fauteuil" ||
		details.PublishedAt != "2026-12-10" || details.Genre != "Talk Shows" || details.Duration != 30 ||
		details.Thumbnail != "https://v1.ttvnw.net/image-640x360.jpg" {
		t.Fatalf("unexpected details: %+v (%v)", details, err)
	}
	if _, err := client.Resolve(context.Background(), "twitch:1"); !errors.Is(err, ErrRestricted) {
		t.Fatalf("restricted replay error = %v", err)
	}
	if calls != 2 {
		t.Fatalf("unexpected network activity: %d calls", calls)
	}
}

func TestSelectCompatibleTwitchPlaylist(t *testing.T) {
	base, _ := url.Parse("https://usher.ttvnw.net/vod/1.m3u8")
	const master = `#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=4000000,CODECS="av01.0,mp4a.40.2"
https://vod.ttvnw.net/av1.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3500000,CODECS="avc1.640028,mp4a.40.2"
https://vod.ttvnw.net/full.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2800000,CODECS="avc1.640028,mp4a.40.2"
https://vod.ttvnw.net/medium.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3600000,CODECS="avc1.640028,mp4a.40.2"
https://invalid.example/other.m3u8
`
	mode, err := selectPlaylist(base, []byte(master))
	if err != nil || mode.url.Path != "/full.m3u8" || mode.bitrate != 3500000 {
		t.Fatalf("unexpected format: %+v (%v)", mode, err)
	}
}

func TestPlaylistRestrictsSegmentRequests(t *testing.T) {
	base, _ := url.Parse("https://vod.ttvnw.net/live/index.m3u8")
	valid := "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:2\n#EXTINF:2.5,\npart.ts?sig=example\n#EXT-X-ENDLIST\n"
	p, err := parseMediaPlaylist(base, []byte(valid))
	if err != nil || len(p.segments) != 1 || p.seconds != 2.5 || p.sequence != 2 || p.target != 3 {
		t.Fatalf("playlist = %+v (%v)", p, err)
	}
	if strings.Contains(relayManifest(p), "sig=example") {
		t.Fatal("signed remote URL leaked to the remuxer manifest")
	}
	cases := []struct {
		body string
		err  error
	}{
		{strings.Replace(valid, "part.ts", "http://vod.ttvnw.net/part.ts", 1), ErrUnsupported},
		{strings.Replace(valid, "part.ts", "//other.ttvnw.net/part.ts", 1), ErrUnsupported},
		{strings.Replace(valid, "part.ts", "file:///test.ts", 1), ErrUnsupported},
		{strings.Replace(valid, "#EXTINF", "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF", 1), ErrRestricted},
		{strings.TrimSuffix(valid, "#EXT-X-ENDLIST\n"), ErrLive},
	}
	for _, test := range cases {
		if _, err := parseMediaPlaylist(base, []byte(test.body)); !errors.Is(err, test.err) {
			t.Errorf("got %v, want %v", err, test.err)
		}
	}
}
