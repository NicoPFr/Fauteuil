package gateway

import (
	"context"
	"database/sql"
	"errors"
	"math"
	"net/http"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/portability"
)

const (
	historyPollInterval = 5 * time.Minute
	historyDailyWindow  = 24 * time.Hour
	historyRetryBuffer  = time.Minute
)

type historyArchiveAPI interface {
	Initiate(context.Context, string, time.Time) (portability.ArchiveJob, error)
	Status(context.Context, string, string) (portability.ArchiveState, error)
	Download(context.Context, string) ([]byte, error)
}

type historyProcessor struct {
	api    historyArchiveAPI
	token  func(context.Context, historyJob, bool) (string, error)
	commit func(context.Context, historyJob, time.Time, map[string]float64) error
}

func (g *Gateway) startHistoryWorker(processor historyProcessor) {
	g.workers.Add(1)
	go func() {
		defer g.workers.Done()
		for g.running.Err() == nil {
			delay := g.historyCycle(g.running, processor)
			if delay == 0 {
				continue
			}
			var timer *time.Timer
			var due <-chan time.Time
			if delay > 0 {
				timer = time.NewTimer(delay)
				due = timer.C
			}
			select {
			case <-g.running.Done():
			case <-g.historyNotifications:
			case <-due:
			}
			if timer != nil {
				timer.Stop()
			}
		}
	}()
}

func (g *Gateway) wakeHistory() {
	select {
	case g.historyNotifications <- struct{}{}:
	default:
	}
}

// A negative delay suspends the worker until the app changes profile or grant.
func (g *Gateway) historyCycle(ctx context.Context, processor historyProcessor) time.Duration {
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return historyRetryBuffer
	}
	job, err := g.loadHistoryJob(ctx, profile)
	if errors.Is(err, sql.ErrNoRows) || job.State == "expired" || job.State == "one_time" {
		return -1
	}
	if err != nil {
		return historyRetryBuffer
	}
	if remaining := time.Until(historyWallTime(job.RunAfter)); remaining > 0 {
		return min(historyPollInterval, remaining)
	}
	operation, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	if err := g.advanceHistory(operation, processor, job, time.Now()); err != nil {
		return historyRetryBuffer
	}
	return 0
}

func historyWallTime(value float64) time.Time {
	if value <= 0 || math.IsNaN(value) || math.IsInf(value, 0) || value > 253402300799 {
		return time.Time{}
	}
	seconds, fraction := math.Modf(value)
	return time.Unix(int64(seconds), int64(fraction*1e9)).UTC()
}

func withHistoryToken[T any](ctx context.Context, p historyProcessor, job historyJob, call func(string) (T, error)) (T, error) {
	var zero T
	token, err := p.token(ctx, job, false)
	if err != nil {
		return zero, err
	}
	response, err := call(token)
	var failure *portability.HTTPError
	if !errors.As(err, &failure) || failure.Status != http.StatusUnauthorized {
		return response, err
	}
	token, err = p.token(ctx, job, true)
	if err != nil {
		return zero, err
	}
	return call(token)
}

func (g *Gateway) advanceHistory(ctx context.Context, p historyProcessor, job historyJob, now time.Time) error {
	if job.ID == "" {
		return g.initiateHistoryArchive(ctx, p, job, now)
	}
	if !portability.ValidJobID(job.ID) {
		return g.failHistoryArchive(ctx, job, now, "Google a renvoyé un identifiant d’archive invalide.")
	}
	response, err := withHistoryToken(ctx, p, job, func(token string) (portability.ArchiveState, error) {
		return p.api.Status(ctx, token, job.ID)
	})
	if err != nil {
		return g.retryHistoryArchive(ctx, job, now, err)
	}
	switch response.State {
	case "IN_PROGRESS":
		return g.updateHistorySchedule(ctx, job, "syncing", "", now.Add(historyPollInterval))
	case "COMPLETE":
		watches, err := portability.ReadArchives(ctx, response.URLs, p.api.Download, now)
		if err != nil {
			return g.retryHistoryArchive(ctx, job, now, err)
		}
		return p.commit(ctx, job, response.ExportTime, watches)
	default:
		return g.failHistoryArchive(ctx, job, now, "Google n’a pas pu préparer l’archive de l’historique.")
	}
}

func (g *Gateway) initiateHistoryArchive(ctx context.Context, p historyProcessor, job historyJob, now time.Time) error {
	var since time.Time
	if watermark := historyWallTime(job.Watermark); !watermark.IsZero() {
		since = watermark.Add(-historyDailyWindow)
		if since.Unix() < 0 {
			since = time.Unix(0, 0).UTC()
		}
	}
	response, err := withHistoryToken(ctx, p, job, func(token string) (portability.ArchiveJob, error) {
		return p.api.Initiate(ctx, token, since)
	})
	if err != nil {
		return g.retryHistoryArchive(ctx, job, now, err)
	}
	if !portability.ValidJobID(response.ID) ||
		(response.AccessType != "ACCESS_TYPE_ONE_TIME" && response.AccessType != "ACCESS_TYPE_TIME_BASED") {
		return g.retryHistoryArchive(ctx, job, now, errors.New("réponse d’archivage Google invalide"))
	}
	_, err = g.db.ExecContext(ctx, `update youtube_portability_jobs
		set job_id=?,access_type=?,requested_at=?,run_after=?,state='syncing',message=''
		where profile=? and grant_id=? and job_id=? and requested_at=?`,
		response.ID, response.AccessType, epoch(now), epoch(now.Add(historyPollInterval)),
		job.Profile, job.GrantID, job.ID, job.RequestedAt)
	return err
}

func (g *Gateway) updateHistorySchedule(ctx context.Context, job historyJob, state, message string, next time.Time) error {
	runAfter := float64(0)
	if !next.IsZero() {
		runAfter = epoch(next)
	}
	// Match the exact grant and job that made the remote call. An old call may
	// finish after a new consent or a profile disconnection.
	_, err := g.db.ExecContext(ctx, `update youtube_portability_jobs
		set state=?,message=?,run_after=? where profile=? and grant_id=? and job_id=? and requested_at=?`,
		state, message, runAfter, job.Profile, job.GrantID, job.ID, job.RequestedAt)
	return err
}

func (g *Gateway) failHistoryArchive(ctx context.Context, job historyJob, now time.Time, message string) error {
	state := "ready"
	if job.AccessType == "ACCESS_TYPE_ONE_TIME" {
		state = "one_time"
	}
	cooldown := historyWallTime(job.RequestedAt).Add(historyDailyWindow + historyRetryBuffer)
	next := now.Add(historyRetryBuffer)
	if cooldown.After(next) {
		next = cooldown
	}
	_, err := g.db.ExecContext(ctx, `update youtube_portability_jobs
		set job_id='',state=?,message=?,run_after=? where profile=? and grant_id=? and job_id=? and requested_at=?`,
		state, message, epoch(next), job.Profile, job.GrantID, job.ID, job.RequestedAt)
	return err
}

func (g *Gateway) retryHistoryArchive(ctx context.Context, job historyJob, now time.Time, failure error) error {
	if err := ctx.Err(); err != nil {
		// A forced shutdown leaves the existing job due for the next launch.
		return err
	}
	if errors.Is(failure, errHistoryConsent) {
		return g.updateHistorySchedule(ctx, job, "expired", "", time.Time{})
	}
	var response *portability.HTTPError
	if errors.As(failure, &response) {
		switch response.Status {
		case http.StatusUnauthorized:
			return g.updateHistorySchedule(ctx, job, "expired", "", time.Time{})
		case http.StatusNotFound, http.StatusGone:
			if job.ID != "" {
				return g.failHistoryArchive(ctx, job, now, "L’archive Google a expiré. Fauteuil en demandera une nouvelle.")
			}
		case http.StatusForbidden:
			message := "Google refuse l’accès à l’historique. Vérifie l’autorisation dans ton compte Google."
			if response.Reason == "SERVICE_DISABLED" {
				message = "L’accès à l’historique est indisponible avec cette configuration Google."
			}
			return g.updateHistorySchedule(ctx, job, "ready", message, now.Add(time.Hour))
		case http.StatusTooManyRequests:
			next := now.Add(time.Hour)
			if !response.RetryAt.IsZero() {
				next = now.Add(historyPollInterval)
				if proposed := response.RetryAt.Add(historyRetryBuffer); proposed.After(next) {
					next = proposed
				}
			}
			return g.updateHistorySchedule(ctx, job, "ready",
				"Google limite les exports quotidiens. Fauteuil reprendra automatiquement.", next)
		}
	}
	return g.updateHistorySchedule(ctx, job, "ready",
		"Fauteuil n’a pas pu actualiser l’historique. Une nouvelle tentative est prévue.", now.Add(historyPollInterval))
}

func (g *Gateway) historyStatus(r *http.Request) (any, error) {
	status, err := g.googleWatchHistory(r)
	if err == nil {
		g.wakeHistory()
	}
	return status, err
}

func (g *Gateway) historyDisconnect(r *http.Request) (any, error) {
	status, err := g.disconnectWatchHistory(r)
	if err == nil {
		g.wakeHistory()
	}
	return status, err
}

func (g *Gateway) syncHistory(r *http.Request) (any, error) {
	// Wake the worker without overriding Google's retry windows.
	if _, err := body[struct{}](r); err != nil {
		return nil, err
	}
	return g.historyStatus(r)
}
