package media

import (
	"os"
	"path/filepath"
	"testing"
)

func TestManifestBufferCountsPublishedSegmentsOnly(t *testing.T) {
	file := filepath.Join(t.TempDir(), "index.m3u8")
	const first = "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:EVENT\n#EXTINF:2.000000,\nsegment000000.m4s\n"
	const next = "#EXTINF:3.500000,\nsegment000001.m4s\n"
	var buffer manifestBuffer
	for _, test := range []struct {
		content string
		seconds float64
	}{
		{first, 2},
		{first, 2},
		{first + "#EXTINF:3.500000,\n", 2},
		{first + next, 5.5},
		{first + next + "#EXT-X-ENDLIST\n", 5.5},
	} {
		if err := os.WriteFile(file, []byte(test.content), 0o600); err != nil {
			t.Fatal(err)
		}
		if result := buffer.update(file); result != test.seconds {
			t.Fatalf("durée publiée = %g, attendue = %g", result, test.seconds)
		}
	}
}
