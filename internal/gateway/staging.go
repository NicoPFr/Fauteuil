package gateway

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const downloadMarker = ".cinema-download"
const abandonedDownloadAge = 24 * time.Hour

// Match the staging marker from the previous download worker so interrupted
// transfers from either version can be identified on the next launch.
type stageOwner struct {
	Server int32 `json:"server"`
	Group  int32 `json:"group,omitempty"`
}

func markStage(root *os.Root, stage string) error {
	marker, err := root.OpenFile(filepath.Join(stage, downloadMarker), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	err = json.NewEncoder(marker).Encode(stageOwner{Server: int32(os.Getpid())})
	return errors.Join(err, marker.Close())
}

func ownerExited(pid int) bool {
	return errors.Is(syscall.Kill(pid, 0), syscall.ESRCH)
}

func abandonedStage(root *os.Root, stage string, cutoff time.Time) bool {
	path := filepath.Join(stage, downloadMarker)
	info, err := root.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 1024 || !info.ModTime().Before(cutoff) {
		return false
	}
	marker, err := root.Open(path)
	if err != nil {
		return false
	}
	defer func() { _ = marker.Close() }()
	opened, err := marker.Stat()
	if err != nil || !os.SameFile(info, opened) {
		return false
	}
	data, err := readAtMost(marker, 1024)
	var owner stageOwner
	return err == nil && json.Unmarshal(data, &owner) == nil && owner.Server > 1 && ownerExited(int(owner.Server)) &&
		(owner.Group == 0 || owner.Group > 1 && ownerExited(-int(owner.Group)))
}

func (g *Gateway) pruneAbandonedStages(ctx context.Context, now time.Time) {
	info, err := os.Lstat(g.downloadsDir())
	if err != nil || !info.IsDir() {
		return
	}
	root, err := os.OpenRoot(g.downloadsDir())
	if err != nil {
		return
	}
	defer func() { _ = root.Close() }()
	folder, err := root.Open(".")
	if err != nil {
		return
	}
	entries, err := folder.ReadDir(-1)
	_ = folder.Close()
	if err != nil {
		return
	}
	registered := make(map[string]bool)
	if err := queryRows(ctx, g.db, "select path from temporary_downloads", nil, func(rows *sql.Rows) error {
		var path string
		if err := rows.Scan(&path); err != nil {
			return err
		}
		for _, name := range []string{path, canonicalOrOriginal(path)} {
			if relative, within := relativeFile(g.downloadsDir(), name); within {
				stage, _, _ := strings.Cut(relative, string(filepath.Separator))
				registered[stage] = true
			}
		}
		return nil
	}); err != nil {
		return
	}
	cutoff := now.Add(-abandonedDownloadAge)
	for _, entry := range entries {
		if ctx.Err() != nil {
			return
		}
		name := entry.Name()
		if entry.IsDir() && stageName.MatchString(name) && !registered[name] && abandonedStage(root, name, cutoff) {
			_ = g.eraseStage(filepath.Join(g.downloadsDir(), name))
		}
	}
}

func canonicalOrOriginal(path string) string {
	if name, exists := canonicalFile(path); exists {
		return name
	}
	return path
}
