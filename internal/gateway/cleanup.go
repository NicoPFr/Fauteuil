package gateway

import (
	"context"
	"database/sql"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

func (g *Gateway) eraseStage(path string) error {
	relative, allowed := relativeFile(g.downloadsDir(), path)
	if !allowed || !stageName.MatchString(relative) {
		return clientError("Emplacement de téléchargement non reconnu.")
	}
	root, err := os.OpenRoot(g.config.DataDir)
	if err != nil {
		return err
	}
	defer func() { _ = root.Close() }()
	downloads, err := root.Lstat("À regarder")
	if err != nil || !downloads.IsDir() {
		return clientError("Emplacement de téléchargement non reconnu.")
	}
	stage := filepath.Join("À regarder", relative)
	info, err := root.Lstat(stage)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil || !info.IsDir() {
		return clientError("Emplacement de téléchargement non reconnu.")
	}
	return root.RemoveAll(stage)
}

func (g *Gateway) registeredStage(path string) (string, bool) {
	relative, allowed := relativeFile(g.downloadsDir(), path)
	parts := strings.Split(filepath.ToSlash(relative), "/")
	if !allowed || len(parts) < 3 || parts[1] != "Movies" || !stageName.MatchString(parts[0]) {
		return "", false
	}
	return filepath.Join(g.downloadsDir(), parts[0]), true
}

// Previous versions could leave watched copies on disk without a cleanup request.
// A newer resume position means someone has started watching the copy again.
func (g *Gateway) recoverFinishedDownloads(ctx context.Context) {
	_, err := g.db.ExecContext(ctx, `insert or ignore into pending_playback_cleanup(id,path)
		select d.id,d.path from temporary_downloads d
		where d.kept=0 and exists(select 1 from completed_playback h
			where h.id=d.id and h.finished_at>=d.created)
		and not exists(select 1 from playback_profile p where p.id=d.id and p.updated>=d.created)`)
	if err != nil {
		slog.Debug("reprise du nettoyage des vidéos", "error", err)
	}
	g.cleanupPlayback("")
}

// Completed, registered files no longer need the previous session's HLS copy.
func (g *Gateway) pruneRegisteredStreams(ctx context.Context) {
	root, err := os.OpenRoot(g.config.DataDir)
	if err != nil {
		return
	}
	defer func() { _ = root.Close() }()
	if info, err := root.Lstat("À regarder"); err != nil || !info.IsDir() {
		return
	}
	stages := make(map[string]bool)
	if err := queryRows(ctx, g.db, "select path from temporary_downloads", nil, func(rows *sql.Rows) error {
		var path string
		if err := rows.Scan(&path); err != nil {
			return err
		}
		stage, registered := g.registeredStage(path)
		if canonical, exists := canonicalFile(path); registered && exists && canonical == path {
			stages[filepath.Base(stage)] = true
		}
		return nil
	}); err != nil {
		return
	}
	for stage := range stages {
		folder := filepath.Join("À regarder", stage)
		if info, err := root.Lstat(folder); err == nil && info.IsDir() {
			if err := root.RemoveAll(filepath.Join(folder, "stream")); err != nil {
				slog.Debug("nettoyage du tampon de lecture", "error", err)
			}
		}
	}
}

func (g *Gateway) cleanupPlayback(id string) {
	g.removal.Lock()
	defer g.removal.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	pending := []struct{ id, path string }{}
	if err := queryRows(ctx, g.db, "select id,path from pending_playback_cleanup where ?='' or id=?",
		[]any{id, id}, func(rows *sql.Rows) error {
			var entry struct{ id, path string }
			if err := rows.Scan(&entry.id, &entry.path); err != nil {
				return err
			}
			pending = append(pending, entry)
			return nil
		}); err != nil {
		return
	}
	for _, entry := range pending {
		if g.jobs[entry.id] != nil {
			continue
		}
		_ = withWrite(ctx, g.db, func(tx *sql.Tx) error {
			var kept bool
			err := tx.QueryRowContext(ctx, "select kept from temporary_downloads where id=? and path=?", entry.id, entry.path).Scan(&kept)
			if err == nil && !kept {
				if err := g.eraseDownload(ctx, tx, entry.id, entry.path); err != nil {
					return err
				}
				if _, err := tx.ExecContext(ctx, "delete from temporary_downloads where id=? and path=? and kept=0", entry.id, entry.path); err != nil {
					return err
				}
			} else if err != nil && !errors.Is(err, sql.ErrNoRows) {
				return err
			}
			_, err = tx.ExecContext(ctx, "delete from pending_playback_cleanup where id=? and path=?", entry.id, entry.path)
			return err
		})
	}
}

func (g *Gateway) eraseDownload(ctx context.Context, tx *sql.Tx, id, path string) error {
	relative, allowed := relativeFile(g.config.DataDir, path)
	_, managed := relativeFile(g.downloadsDir(), path)
	if !allowed || !managed || filepath.Ext(path) != ".mp4" {
		return clientError("Emplacement de téléchargement non reconnu.")
	}
	stage, staged := g.registeredStage(path)
	shared := false
	if staged {
		prefix := stage + string(filepath.Separator)
		err := tx.QueryRowContext(ctx, `select exists(select 1 from temporary_downloads where id<>?
			and substr(path,1,length(?))=?)`, id, prefix, prefix).Scan(&shared)
		if err != nil {
			return err
		}
	}
	if staged && !shared {
		return g.eraseStage(stage)
	}
	var same bool
	if err := tx.QueryRowContext(ctx, "select exists(select 1 from temporary_downloads where id<>? and path=?)", id, path).Scan(&same); err != nil {
		return err
	}
	if same {
		return clientError("Le fichier est référencé par un autre téléchargement.")
	}
	root, err := os.OpenRoot(g.config.DataDir)
	if err != nil {
		return err
	}
	defer func() { _ = root.Close() }()
	if canonical, exists := canonicalFile(path); exists && canonical != path {
		return clientError("Emplacement de téléchargement non reconnu.")
	}
	err = root.Remove(relative)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

func (g *Gateway) removeDownload(r *http.Request) (any, error) {
	input, err := body[playInput](r)
	if err != nil {
		return nil, err
	}
	g.removal.Lock()
	defer g.removal.Unlock()
	if g.jobs[input.ID] != nil {
		return nil, clientError("Cette vidéo est en cours de préparation.")
	}
	ctx := r.Context()
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		var path string
		err := tx.QueryRowContext(ctx, "select path from temporary_downloads where id=?", input.ID).Scan(&path)
		if errors.Is(err, sql.ErrNoRows) {
			return clientError("Aucun téléchargement pour cette vidéo.")
		}
		if err != nil {
			return err
		}
		stage, managed := g.registeredStage(path)
		if !managed {
			return clientError("Emplacement de téléchargement non reconnu.")
		}
		prefix := stage + string(filepath.Separator)
		var shared bool
		if err := tx.QueryRowContext(ctx, "select exists(select 1 from temporary_downloads where id<>? and substr(path,1,length(?))=?)",
			input.ID, prefix, prefix).Scan(&shared); err != nil {
			return err
		}
		if shared {
			return clientError("Ce dossier contient aussi un autre téléchargement.")
		}
		if info, err := os.Lstat(stage); err == nil {
			resolved, err := filepath.EvalSymlinks(stage)
			if err != nil || !info.IsDir() || resolved != stage {
				return clientError("Emplacement de téléchargement non reconnu.")
			}
			trash, cancel := context.WithTimeout(ctx, 4*time.Second)
			defer cancel()
			if err := exec.CommandContext(trash, "/usr/bin/trash", "-s", stage).Run(); err != nil {
				return clientError("macOS n’a pas pu déplacer ce téléchargement vers la Corbeille.")
			}
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if _, err := tx.ExecContext(ctx, "delete from temporary_downloads where id=?", input.ID); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "delete from pending_playback_cleanup where id=?", input.ID)
		return err
	})
	return reply{"ok": true}, err
}
