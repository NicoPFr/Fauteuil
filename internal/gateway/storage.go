package gateway

import (
	"context"
	"database/sql"
	"errors"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"syscall"
	"time"
)

var coverCacheKey = regexp.MustCompile(`^(?:[a-f0-9]{40}|[0-9]{1,19})\.jpg$`)

func regularSize(path string) int64 {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() {
		return 0
	}
	return info.Size()
}

func folderBytes(ctx context.Context, path string) (int64, error) {
	total := int64(0)
	err := filepath.WalkDir(path, func(path string, entry fs.DirEntry, walkErr error) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		if errors.Is(walkErr, fs.ErrNotExist) {
			return nil
		}
		if walkErr != nil {
			return walkErr
		}
		if entry.Type().IsRegular() {
			total += regularSize(path)
		}
		return nil
	})
	return total, err
}

func (g *Gateway) storage(r *http.Request) (any, error) {
	ctx := r.Context()
	var volume syscall.Statfs_t
	if err := syscall.Statfs(g.config.DataDir, &volume); err != nil {
		return nil, err
	}
	files, err := g.collectFiles(ctx)
	if err != nil {
		return nil, err
	}
	personal := int64(0)
	for _, file := range files {
		personal += regularSize(file.Path)
	}
	retained := int64(0)
	if err := queryRows(ctx, g.db, "select path from temporary_downloads where kept=1", nil, func(rows *sql.Rows) error {
		var path string
		if err := rows.Scan(&path); err != nil {
			return err
		}
		_, allowed := relativeFile(g.downloadsDir(), path)
		if canonical, exists := canonicalFile(path); allowed && exists && canonical == path {
			retained += regularSize(path)
		}
		return nil
	}); err != nil {
		return nil, err
	}
	temporary, err := folderBytes(ctx, g.downloadsDir())
	if err != nil {
		return nil, err
	}
	covers, err := folderBytes(ctx, filepath.Join(g.config.DataDir, "jaquettes"))
	if err != nil {
		return nil, err
	}
	other, err := folderBytes(ctx, filepath.Join(g.config.DataDir, "cache"))
	if err != nil {
		return nil, err
	}
	database := int64(0)
	for _, suffix := range []string{"", "-wal", "-shm", "-journal"} {
		database += regularSize(filepath.Join(g.config.DataDir, "catalogue.sqlite3"+suffix))
	}
	unused, err := g.unusedCovers(ctx, files, false)
	if err != nil {
		return nil, err
	}
	return reply{
		"available_bytes":      uint64(volume.Bavail) * uint64(volume.Bsize),
		"volume_bytes":         uint64(volume.Blocks) * uint64(volume.Bsize),
		"personal_video_bytes": personal, "retained_video_bytes": retained,
		"temporary_bytes": max(0, temporary-retained), "cover_bytes": covers,
		"unused_covers": unused, "database_bytes": database, "other_cache_bytes": other,
	}, nil
}

type unusedCoverStats struct {
	Count int   `json:"count"`
	Bytes int64 `json:"bytes"`
}

func (g *Gateway) unusedCovers(ctx context.Context, files []collectionEntry, remove bool) (unusedCoverStats, error) {
	var stats unusedCoverStats
	active := make(map[string]bool, len(files))
	for _, f := range files {
		active[coverFilename(f.Path)] = true
	}
	if err := queryRows(ctx, g.db, "select path from imported_videos union select path from temporary_downloads", nil, func(rows *sql.Rows) error {
		var path string
		if err := rows.Scan(&path); err != nil {
			return err
		}
		active[coverFilename(path)] = true
		return nil
	}); err != nil {
		return stats, err
	}
	g.covers.Lock()
	defer g.covers.Unlock()
	root, err := os.OpenRoot(g.config.DataDir)
	if err != nil {
		return stats, err
	}
	defer func() { _ = root.Close() }()
	info, err := root.Lstat("jaquettes")
	if errors.Is(err, os.ErrNotExist) || (err == nil && !info.IsDir()) {
		return stats, nil
	}
	if err != nil {
		return stats, err
	}
	cache, err := root.OpenRoot("jaquettes")
	if err != nil {
		return stats, err
	}
	defer func() { _ = cache.Close() }()
	dir, err := cache.Open(".")
	if err != nil {
		return stats, err
	}
	defer func() { _ = dir.Close() }()
	entries, err := dir.ReadDir(-1)
	if err != nil {
		return stats, err
	}
	cutoff := time.Now().Add(-10 * time.Minute)
	for _, entry := range entries {
		if err := ctx.Err(); err != nil {
			return stats, err
		}
		name := entry.Name()
		if active[name] || !coverCacheKey.MatchString(name) || !entry.Type().IsRegular() {
			continue
		}
		info, err := entry.Info()
		if errors.Is(err, os.ErrNotExist) || (err == nil && info.ModTime().After(cutoff)) {
			continue
		}
		if err != nil {
			return stats, err
		}
		if remove {
			if err := cache.Remove(name); errors.Is(err, os.ErrNotExist) {
				continue
			} else if err != nil {
				return stats, err
			}
		}
		stats.Count++
		stats.Bytes += info.Size()
	}
	return stats, nil
}

func (g *Gateway) cleanCovers(r *http.Request) (any, error) {
	files, err := g.collectFiles(r.Context())
	if err != nil {
		return nil, err
	}
	stats, err := g.unusedCovers(r.Context(), files, true)
	return reply{"ok": true, "count": stats.Count, "bytes": stats.Bytes}, err
}
