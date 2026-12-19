package gateway

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestPruneAbandonedStagesPreservesRegisteredAndLiveDownloads(t *testing.T) {
	g := testGateway(t, testConfig(t))
	const absentPID = 2147483647
	now := time.Now()
	old := now.Add(-2 * abandonedDownloadAge)
	for _, entry := range []struct {
		stage      string
		pid        int
		modified   time.Time
		registered bool
		removed    bool
	}{
		{"0123456789abcdef", absentPID, old, false, true},
		{"1123456789abcdef", os.Getpid(), old, false, false},
		{"2123456789abcdef", absentPID, now, false, false},
		{"3123456789abcdef", absentPID, old, true, false},
		{"4123456789abcdef", 0, old, false, false},
	} {
		folder := filepath.Join(g.downloadsDir(), entry.stage)
		movie := filepath.Join(folder, "Movies", "Vidéo.mp4")
		writeFixture(t, movie, "données de test")
		if entry.pid != 0 {
			marker := filepath.Join(folder, downloadMarker)
			writeFixture(t, marker, fmt.Sprintf(`{"server":%d,"group":null}`, entry.pid))
			if err := os.Chtimes(marker, entry.modified, entry.modified); err != nil {
				t.Fatal(err)
			}
		}
		if entry.registered {
			if _, err := g.db.Exec("insert into temporary_downloads values(?,?,?,?)", "twitch:1", movie, 100, true); err != nil {
				t.Fatal(err)
			}
		}
		t.Run(entry.stage, func(t *testing.T) {
			g.pruneAbandonedStages(t.Context(), now)
			_, err := os.Stat(movie)
			if entry.removed && !os.IsNotExist(err) || !entry.removed && err != nil {
				t.Fatalf("conservation inattendue: %v", err)
			}
		})
	}
}
