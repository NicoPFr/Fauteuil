package media

import (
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

const blenderYouTubeID = "YE7VzlLtp-4"

// 30-second excerpt of Big Buck Bunny by the Blender Foundation (CC BY 3.0).
// The pinned source distributes this MP4 separately from the YouTube player.
const blenderExcerpt = "https://raw.githubusercontent.com/bower-media-samples/big-buck-bunny-1080p-60fps-30s/c4c7ec6aa5d68944d32faa28f332f999c8866cbc/video.mp4"

func TestYouTubeDataAPIUsesMetadataOnly(t *testing.T) {
	client := NewYouTubeClient("fixture-not-a-secret")
	client.http.Transport = roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.Hostname() != "youtube.googleapis.com" || r.URL.Path != "/youtube/v3/videos" ||
			r.URL.Query().Get("id") != blenderYouTubeID || r.URL.Query().Get("part") != "snippet,contentDetails,status,statistics" ||
			r.Header.Get("X-Goog-Api-Key") != "fixture-not-a-secret" ||
			strings.Contains(r.URL.String(), "fixture-not-a-secret") {
			t.Fatal("la requête de fiche n’est pas conforme au contrat")
		}
		return testResponse(http.StatusOK, `{"items":[{
			"id":"YE7VzlLtp-4",
			"snippet":{"title":"Big Buck Bunny","channelTitle":"Blender",
				"publishedAt":"2008-05-29T00:00:00Z","description":"Creative Commons",
				"thumbnails":{"high":{"url":"https://i.ytimg.com/vi/YE7VzlLtp-4/hqdefault.jpg"}}},
			"contentDetails":{"duration":"PT9M56S"}
		}]}`), nil
	})
	data, err := client.Details(t.Context(), blenderYouTubeID)
	if err != nil || data.Duration != 596 || data.Title != "Big Buck Bunny" ||
		data.PublishedAt != "2008-05-29" || data.Thumbnail == "" {
		t.Fatalf("métadonnées inattendues : %+v (%v)", data, err)
	}
}

// This optional integration separates the official YouTube record from the
// separately licensed excerpt. No watch page, player code or stream is fetched
// from YouTube.
func TestLiveYouTubeMetadataAndLicensedExcerpt(t *testing.T) {
	if os.Getenv("FAUTEUIL_TEST_LICENSED_MEDIA") != "1" {
		t.Skip("FAUTEUIL_TEST_LICENSED_MEDIA non défini")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 60*time.Second)
	defer cancel()
	client := NewYouTubeClient("")
	record, err := client.Details(ctx, blenderYouTubeID)
	if err != nil || record.Title != "Big Buck Bunny" || record.Channel != "Blender" {
		t.Fatalf("fiche publique officielle : %+v (%v)", record, err)
	}
	if key := os.Getenv("FAUTEUIL_TEST_YOUTUBE_API_KEY"); key != "" {
		record, err := NewYouTubeClient(key).Details(ctx, blenderYouTubeID)
		if err != nil || record.Title != "Big Buck Bunny" || record.Duration <= 0 {
			t.Fatalf("videos.list : %+v (%v)", record, err)
		}
		t.Logf("videos.list a confirmé la fiche (%g s)", record.Duration)
	} else {
		_, err := client.apiDetails(ctx, blenderYouTubeID)
		if !errors.Is(err, ErrYouTubeAuthorization) {
			t.Fatalf("le contrôle d’autorisation de videos.list a répondu %v", err)
		}
		t.Log("videos.list refuse l’appel sans identifiant de projet")
	}
	ffmpeg, ffprobe := testTools(t)
	address, err := url.Parse(blenderExcerpt)
	if err != nil {
		t.Fatal(err)
	}
	content, err := readRemote(ctx, client.http, address, 16<<20)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "Blender-Big-Buck-Bunny-extrait.mp4")
	if err := os.WriteFile(path, content, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := (Downloader{FFprobe: ffprobe}).validate(ctx, path, 29); err != nil {
		t.Fatal(err)
	}
	decode := exec.CommandContext(ctx, ffmpeg, "-nostdin", "-v", "error", "-xerror",
		"-protocol_whitelist", "file", "-i", path, "-map", "0:v:0", "-map", "0:a:0",
		"-t", "1", "-c:v", "mjpeg", "-c:a", "aac", "-f", "null", "-")
	if out, err := decode.CombinedOutput(); err != nil {
		t.Fatalf("décoder l’extrait autorisé : %v (%s)", err, out)
	}
	t.Logf("fiche publique %s (%s), extrait CC BY séparé H.264/AAC (%d octets)", record.Title, record.Channel, len(content))
}
