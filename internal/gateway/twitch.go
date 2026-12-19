package gateway

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

func fromTwitch(source media.Details) video {
	return video{ID: source.ID, Title: source.Title, Description: source.Description,
		Duration: source.Duration, Channel: source.Channel, Thumbnail: source.Thumbnail,
		PublishedAt: source.PublishedAt, Genre: source.Genre, Tags: source.Tags}
}

func replayError(err error) error {
	switch {
	case errors.Is(err, media.ErrRestricted):
		return clientError("Ce replay Twitch est réservé à certains spectateurs.")
	case errors.Is(err, media.ErrLive):
		return clientError("Le replay Twitch est encore en cours de diffusion.")
	case errors.Is(err, media.ErrUnavailable):
		return clientError("Ce replay Twitch est indisponible.")
	case errors.Is(err, media.ErrUnsupported):
		return clientError("Ce replay Twitch ne propose pas de piste compatible avec le lecteur.")
	case errors.Is(err, media.ErrDiskSpace):
		return clientError("L’espace disponible est insuffisant pour préparer ce replay Twitch.")
	case errors.Is(err, media.ErrIncomplete):
		return clientError("Le flux Twitch s’est arrêté avant la fin du replay.")
	case errors.Is(err, media.ErrReplayLink):
		return clientError("Colle le lien d’un replay public Twitch.")
	case errors.Is(err, context.Canceled):
		return clientError("La préparation du replay Twitch a été interrompue.")
	default:
		return clientError("Le replay Twitch ne peut pas être récupéré pour le moment.")
	}
}

func (g *Gateway) cacheTwitch(ctx context.Context, source media.Details) error {
	data, err := json.Marshal(source)
	if err != nil {
		return err
	}
	_, err = g.db.ExecContext(ctx, "insert or replace into twitch_replays values(?,?)", source.ID, string(data))
	return err
}

func (g *Gateway) fetchTwitch(ctx context.Context, id string) (video, error) {
	lookup, cancel := context.WithTimeout(ctx, 22*time.Second)
	defer cancel()
	source, err := g.twitch.Details(lookup, id)
	if err != nil {
		return video{}, replayError(err)
	}
	if err := g.cacheTwitch(ctx, source); err != nil {
		return video{}, err
	}
	return fromTwitch(source), nil
}

func (g *Gateway) searchTwitch(ctx context.Context, profile, id string, items []video) ([]video, error) {
	for _, v := range items {
		if v.identity() == id {
			return []video{v}, nil
		}
	}
	v, err := g.fetchTwitch(ctx, id)
	if err != nil {
		return nil, err
	}
	state, err := g.profileState(ctx, profile)
	if err != nil {
		return nil, err
	}
	state.attach(&v)
	return []video{v}, nil
}

type twitchJob struct {
	stage    string
	keep     bool
	progress media.Progress
	source   playbackSource
	err      error
	finished bool
	changed  chan struct{}
}

func (g *Gateway) playTwitch(ctx context.Context, input playInput, keep bool) (any, error) {
	g.removal.Lock()
	job := g.jobs[input.ID]
	if job == nil {
		if err := g.running.Err(); err != nil {
			g.removal.Unlock()
			return nil, err
		}
		// The prior worker may have finished between resolvePlayback and this lock.
		var storedPath string
		var retained bool
		err := g.db.QueryRowContext(ctx, "select path,kept from temporary_downloads where id=?", input.ID).Scan(&storedPath, &retained)
		if err == nil {
			file, err := g.approvedVideo(ctx, storedPath)
			if err == nil && file.downloadID == input.ID {
				if keep && !retained {
					_, err = g.db.ExecContext(ctx, "update temporary_downloads set kept=1 where id=? and path=?", input.ID, storedPath)
				}
				g.removal.Unlock()
				return g.fileSource(file, keep || retained), err
			}
		} else if !errors.Is(err, sql.ErrNoRows) {
			g.removal.Unlock()
			return nil, err
		}
		job = &twitchJob{keep: keep, changed: make(chan struct{})}
		g.jobs[input.ID] = job
		g.workers.Add(1)
		go g.downloadTwitch(input.ID, job)
	} else if keep {
		job.keep = true
	}
	for {
		state := job.progress
		if job.finished {
			g.removal.Unlock()
			return job.source, job.err
		}
		start := max(0, input.Start)
		bufferReady := state.Seconds >= min(start+3, state.Duration)
		if !keep && !input.WaitForFile && state.Playable && bufferReady {
			source := g.streamSource(input.ID, job.stage, state.Artifact.Path, state.Duration)
			g.removal.Unlock()
			return source, nil
		}
		changed := job.changed
		g.removal.Unlock()
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-changed:
			g.removal.Lock()
		}
	}
}

func change(job *twitchJob) {
	close(job.changed)
	job.changed = make(chan struct{})
}

func (g *Gateway) downloadTwitch(id string, job *twitchJob) {
	defer g.workers.Done()
	directory, path, err := g.runTwitch(id, job)
	g.removal.Lock()
	if err == nil {
		record, stop := context.WithTimeout(g.running, 10*time.Second)
		_, err = g.db.ExecContext(record, `insert into temporary_downloads(id,path,created,kept) values(?,?,?,?)
			on conflict(id) do update set path=excluded.path,created=excluded.created,kept=excluded.kept`,
			id, path, epoch(time.Now()), job.keep)
		stop()
	}
	if err != nil && directory != "" {
		_ = g.eraseStage(directory)
	}
	if err == nil {
		job.source = g.fileSource(videoFile{path: path, downloadID: id}, job.keep)
	}
	job.finished, job.err = true, err
	delete(g.jobs, id)
	change(job)
	g.removal.Unlock()
	g.cleanupPlayback(id)
}

func (g *Gateway) runTwitch(id string, job *twitchJob) (directory, path string, err error) {
	ctx, stop := context.WithTimeout(g.running, 4*time.Hour)
	defer stop()
	lookup, cancel := context.WithTimeout(ctx, 22*time.Second)
	source, err := g.twitch.Resolve(lookup, id)
	cancel()
	if err != nil {
		return "", "", replayError(err)
	}
	if err := g.cacheTwitch(ctx, source.Details); err != nil {
		return "", "", err
	}
	ffmpeg, err := g.tool("ffmpeg")
	if err != nil {
		return "", "", err
	}
	ffprobe, err := g.tool("ffprobe")
	if err != nil {
		return "", "", err
	}
	directory, err = g.newStage()
	if err != nil {
		return "", "", err
	}
	g.removal.Lock()
	job.stage = filepath.Base(directory)
	g.removal.Unlock()
	resolver := media.Downloader{FFmpeg: ffmpeg, FFprobe: ffprobe}
	artifact, err := resolver.Run(ctx, source, directory, func(progress media.Progress) {
		g.removal.Lock()
		job.progress = progress
		change(job)
		g.removal.Unlock()
	})
	if err != nil {
		return directory, "", replayError(err)
	}
	file, exists := canonicalFile(artifact.Path)
	if _, safe := relativeFile(directory, file); !safe || !exists || file != artifact.Path || filepath.Ext(file) != ".mp4" {
		return directory, "", clientError("Le téléchargement n’a pas produit un fichier vidéo valide.")
	}
	return directory, file, nil
}

func (g *Gateway) newStage() (string, error) {
	root, err := os.OpenRoot(g.config.DataDir)
	if err != nil {
		return "", err
	}
	defer func() { _ = root.Close() }()
	const downloads = "À regarder"
	if err := root.Mkdir(downloads, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
		return "", err
	}
	info, err := root.Lstat(downloads)
	if err != nil || !info.IsDir() {
		return "", clientError("Le dossier de téléchargement est invalide.")
	}
	var entropy [8]byte
	_, _ = rand.Read(entropy[:])
	relative := filepath.Join(downloads, hex.EncodeToString(entropy[:]))
	if err := root.Mkdir(relative, 0o700); err != nil {
		return "", err
	}
	if err := markStage(root, relative); err != nil {
		_ = root.RemoveAll(relative)
		return "", err
	}
	return filepath.Join(g.config.DataDir, relative), nil
}

func (g *Gateway) activePlayback(id, path string) (float64, bool) {
	g.removal.Lock()
	defer g.removal.Unlock()
	job := g.jobs[id]
	if job == nil || !job.progress.Playable || job.progress.Artifact.Path != path {
		return 0, false
	}
	return job.progress.Duration, true
}

func (g *Gateway) activeStage(stage string) bool {
	g.removal.Lock()
	defer g.removal.Unlock()
	for _, job := range g.jobs {
		if job.stage == stage && job.progress.Playable {
			return true
		}
	}
	return false
}

func (g *Gateway) downloadStatus(r *http.Request) (any, error) {
	g.removal.Lock()
	defer g.removal.Unlock()
	job := g.jobs[r.URL.Query().Get("id")]
	if job == nil {
		return reply{"active": false}, nil
	}
	status := reply{"active": true}
	if job.progress.Duration > 0 {
		status["percent"] = min(100, 100*job.progress.Seconds/job.progress.Duration)
	}
	return status, nil
}
