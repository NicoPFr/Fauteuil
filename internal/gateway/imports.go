package gateway

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"path/filepath"
	"strings"
	"time"
)

type importedFile struct {
	Path      string  `json:"path"`
	Title     string  `json:"title"`
	Available bool    `json:"available"`
	AddedAt   float64 `json:"-"`
}

func (g *Gateway) importedFiles(ctx context.Context) ([]importedFile, error) {
	rows, err := g.db.QueryContext(ctx, "select path,added_at from imported_videos order by added_at desc")
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	files := []importedFile{}
	for rows.Next() {
		var file importedFile
		if err := rows.Scan(&file.Path, &file.AddedAt); err != nil {
			return nil, err
		}
		file.Title = displayTitle(file.Path)
		candidate, ok := canonicalFile(file.Path)
		file.Available = ok && candidate == file.Path
		files = append(files, file)
	}
	return files, rows.Err()
}

func (g *Gateway) localImports(r *http.Request) (any, error) {
	return g.importedFiles(r.Context())
}

func (g *Gateway) importVideos(r *http.Request) (any, error) {
	input, err := body[struct {
		Paths []json.RawMessage `json:"paths"`
	}](r)
	if err != nil {
		return nil, err
	}
	if len(input.Paths) < 1 || len(input.Paths) > 1000 {
		return nil, clientError("Sélectionne entre une et mille vidéos.")
	}
	candidates := make([]string, 0, len(input.Paths))
	for _, entry := range input.Paths {
		var name string
		if err := json.Unmarshal(entry, &name); err != nil {
			continue
		}
		path, exists := canonicalFile(name)
		if !exists || videoTypes[strings.ToLower(filepath.Ext(path))] == "" {
			continue
		}
		if _, inside := relativeFile(g.config.DataDir, path); inside {
			continue
		}
		if _, inside := relativeFile(g.config.MoviesDir, path); inside {
			continue
		}
		file, _, err := openVerified(filepath.Dir(path), path)
		if err != nil {
			continue
		}
		if err := file.Close(); err != nil {
			continue
		}
		candidates = append(candidates, path)
	}
	ctx := r.Context()
	added := int64(0)
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		for _, path := range candidates {
			result, err := tx.ExecContext(ctx, "insert or ignore into imported_videos values(?,?)", path, epoch(time.Now()))
			if err != nil {
				return err
			}
			n, err := result.RowsAffected()
			if err != nil {
				return err
			}
			added += n
		}
		return nil
	})
	return reply{"ok": true, "added": added, "skipped": int64(len(input.Paths)) - added}, err
}

func (g *Gateway) unlinkVideo(r *http.Request) (any, error) {
	input, err := body[struct {
		Path string `json:"path"`
	}](r)
	if err != nil {
		return nil, err
	}
	result, err := g.db.ExecContext(r.Context(), "delete from imported_videos where path=?", input.Path)
	if err != nil {
		return nil, err
	}
	count, err := result.RowsAffected()
	if err != nil {
		return nil, err
	}
	if count != 1 {
		return nil, clientError("Référence introuvable.")
	}
	return reply{"ok": true}, nil
}

func epoch(t time.Time) float64 {
	return float64(t.Unix()) + float64(t.Nanosecond())/1e9
}
