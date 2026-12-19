package gateway

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"net/http"
	"testing"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/portability"
)

type fixtureArchiveAPI struct {
	initiate func(context.Context, string, time.Time) (portability.ArchiveJob, error)
	state    func(context.Context, string, string) (portability.ArchiveState, error)
	download func(context.Context, string) ([]byte, error)
}

func (f fixtureArchiveAPI) Initiate(ctx context.Context, token string, since time.Time) (portability.ArchiveJob, error) {
	if f.initiate == nil {
		return portability.ArchiveJob{}, errors.New("initiation inattendue")
	}
	return f.initiate(ctx, token, since)
}

func (f fixtureArchiveAPI) Status(ctx context.Context, token, job string) (portability.ArchiveState, error) {
	if f.state == nil {
		return portability.ArchiveState{}, errors.New("lecture d’état inattendue")
	}
	return f.state(ctx, token, job)
}

func (f fixtureArchiveAPI) Download(ctx context.Context, address string) ([]byte, error) {
	if f.download == nil {
		return nil, errors.New("téléchargement inattendu")
	}
	return f.download(ctx, address)
}

func seedHistoryJob(t *testing.T, g *Gateway, job historyJob) {
	t.Helper()
	if _, err := g.db.ExecContext(t.Context(), `insert or replace into youtube_portability_jobs
		(profile,grant_id,job_id,access_type,requested_at,watermark,run_after,state,message) values(?,?,?,?,?,?,?,?,?)`,
		job.Profile, job.GrantID, job.ID, job.AccessType, job.RequestedAt, job.Watermark,
		job.RunAfter, job.State, job.Message); err != nil {
		t.Fatal(err)
	}
}

func fixtureHistoryToken(context.Context, historyJob, bool) (string, error) {
	return "jeton-de-test", nil
}

func loadFixtureJob(t *testing.T, g *Gateway, profile string) historyJob {
	t.Helper()
	job, err := g.loadHistoryJob(t.Context(), profile)
	if err != nil {
		t.Fatal(err)
	}
	return job
}

func TestHistoryInitiatesDeltaAndRetriesOnceAfterUnauthorized(t *testing.T) {
	g := testGateway(t, testConfig(t))
	now := time.Date(2026, 12, 14, 8, 0, 0, 0, time.UTC)
	watermark := now.Add(-2 * historyDailyWindow)
	job := historyJob{Profile: "default", GrantID: "autorisation", State: "ready", Watermark: epoch(watermark)}
	seedHistoryJob(t, g, job)
	count, refreshes := 0, 0
	processor := historyProcessor{
		api: fixtureArchiveAPI{initiate: func(_ context.Context, token string, since time.Time) (portability.ArchiveJob, error) {
			count++
			if expected := watermark.Add(-historyDailyWindow); !since.Equal(expected) {
				t.Fatalf("limite du delta %v, attendu %v", since, expected)
			}
			if count == 1 && token == "ancien" {
				return portability.ArchiveJob{}, &portability.HTTPError{Status: http.StatusUnauthorized}
			}
			if token != "renouvelé" || count != 2 {
				t.Fatalf("nouvelle tentative inattendue %q (%d)", token, count)
			}
			return portability.ArchiveJob{ID: "export-1", AccessType: portability.AccessTimed}, nil
		}},
		token: func(_ context.Context, fetched historyJob, force bool) (string, error) {
			if fetched.GrantID != job.GrantID {
				t.Fatalf("mauvaise autorisation %s", fetched.GrantID)
			}
			if force {
				refreshes++
				return "renouvelé", nil
			}
			return "ancien", nil
		},
	}
	if err := g.advanceHistory(t.Context(), processor, job, now); err != nil {
		t.Fatal(err)
	}
	recorded := loadFixtureJob(t, g, "default")
	if count != 2 || refreshes != 1 || recorded.ID != "export-1" || recorded.State != "syncing" ||
		recorded.RequestedAt != epoch(now) || recorded.RunAfter != epoch(now.Add(historyPollInterval)) {
		t.Fatalf("état enregistré %+v (appels %d, renouvellements %d)", recorded, count, refreshes)
	}
}

func TestHistoryRetryHonorsGoogleCooldownAndExpiredGrantStops(t *testing.T) {
	g := testGateway(t, testConfig(t))
	now := time.Date(2026, 12, 14, 8, 0, 0, 0, time.UTC)
	job := historyJob{Profile: "default", GrantID: "autorisation", ID: "export-1", State: "syncing",
		AccessType: portability.AccessTimed, RequestedAt: epoch(now.Add(-time.Hour))}
	seedHistoryJob(t, g, job)
	retry := now.Add(14 * time.Hour)
	processor := historyProcessor{token: fixtureHistoryToken, api: fixtureArchiveAPI{
		state: func(context.Context, string, string) (portability.ArchiveState, error) {
			return portability.ArchiveState{}, &portability.HTTPError{Status: http.StatusTooManyRequests, RetryAt: retry}
		},
	}}
	if err := g.advanceHistory(t.Context(), processor, job, now); err != nil {
		t.Fatal(err)
	}
	record := loadFixtureJob(t, g, "default")
	if record.RunAfter != epoch(retry.Add(historyRetryBuffer)) || record.State != "ready" || record.ID != job.ID {
		t.Fatalf("fenêtre de Google ignorée: %+v", record)
	}
	processor.token = func(context.Context, historyJob, bool) (string, error) {
		return "", errHistoryConsent
	}
	if err := g.advanceHistory(t.Context(), processor, record, retry.Add(historyRetryBuffer)); err != nil {
		t.Fatal(err)
	}
	record = loadFixtureJob(t, g, "default")
	if record.State != "expired" || record.RunAfter != 0 || g.historyCycle(t.Context(), processor) >= 0 {
		t.Fatalf("autorisation expirée toujours programmée: %+v", record)
	}
}

func TestHistoryDiscardsResultFromReplacedGrant(t *testing.T) {
	g := testGateway(t, testConfig(t))
	now := time.Date(2026, 12, 14, 8, 0, 0, 0, time.UTC)
	job := historyJob{Profile: "default", GrantID: "première", State: "syncing"}
	seedHistoryJob(t, g, job)
	replacement := historyJob{Profile: "default", GrantID: "nouvelle", State: "ready", RunAfter: epoch(now.Add(time.Hour))}
	processor := historyProcessor{token: fixtureHistoryToken, api: fixtureArchiveAPI{
		initiate: func(context.Context, string, time.Time) (portability.ArchiveJob, error) {
			seedHistoryJob(t, g, replacement)
			return portability.ArchiveJob{ID: "reçu-trop-tard", AccessType: portability.AccessTimed}, nil
		},
	}}
	if err := g.advanceHistory(t.Context(), processor, job, now); err != nil {
		t.Fatal(err)
	}
	if record := loadFixtureJob(t, g, "default"); record != replacement {
		t.Fatalf("l’ancien appel a modifié la nouvelle autorisation: %+v", record)
	}
}

func historyZip(t *testing.T) []byte {
	t.Helper()
	var data bytes.Buffer
	writer := zip.NewWriter(&data)
	entry, err := writer.Create("Takeout/My Activity/YouTube/MyActivity.json")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := entry.Write([]byte(`[{"header":"YouTube","title":"Watched Studio",
		"titleUrl":"https://www.youtube.com/watch?v=abcdefghijk","time":"2026-12-13T10:00:00Z",
		"products":["YouTube"]}]`)); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return data.Bytes()
}

func TestHistoryCommitsCompleteArchiveAndRetainsPollingForInProgress(t *testing.T) {
	g := testGateway(t, testConfig(t))
	now := time.Date(2026, 12, 14, 8, 0, 0, 0, time.UTC)
	job := historyJob{Profile: "default", GrantID: "autorisation", ID: "export-1", State: "syncing",
		AccessType: portability.AccessOneTime, RequestedAt: epoch(now.Add(-time.Hour))}
	seedHistoryJob(t, g, job)
	options := portability.ArchiveState{State: "IN_PROGRESS"}
	archive := historyZip(t)
	committed := false
	processor := historyProcessor{token: fixtureHistoryToken, api: fixtureArchiveAPI{
		state: func(_ context.Context, _ string, id string) (portability.ArchiveState, error) {
			if id != job.ID {
				t.Fatalf("interrogation d’une autre archive %q", id)
			}
			return options, nil
		},
		download: func(_ context.Context, address string) ([]byte, error) {
			if address != "https://storage.googleapis.com/fixture" {
				t.Fatalf("archive inattendue %q", address)
			}
			return archive, nil
		},
	}, commit: func(_ context.Context, current historyJob, exported time.Time, watches map[string]float64) error {
		if current.ID != job.ID || current.GrantID != job.GrantID || !exported.Equal(now) ||
			len(watches) != 1 || watches["abcdefghijk"] != epoch(time.Date(2026, 12, 13, 10, 0, 0, 0, time.UTC)) {
			t.Fatalf("archive traitée de manière inattendue %+v %v %v", current, exported, watches)
		}
		committed = true
		return nil
	}}
	if err := g.advanceHistory(t.Context(), processor, job, now); err != nil {
		t.Fatal(err)
	}
	next := loadFixtureJob(t, g, "default")
	if committed || next.State != "syncing" || next.RunAfter != epoch(now.Add(historyPollInterval)) {
		t.Fatalf("sondage de l’archive en cours: %+v (terminée %t)", next, committed)
	}
	options = portability.ArchiveState{State: "COMPLETE", URLs: []string{"https://storage.googleapis.com/fixture"}, ExportTime: now}
	if err := g.advanceHistory(t.Context(), processor, next, now.Add(historyPollInterval)); err != nil {
		t.Fatal(err)
	}
	if !committed {
		t.Fatal("archive terminée non remise au stockage chiffré")
	}
}

func TestHistoryWorkerWakesOnProfileSelectionAndStopsWithGateway(t *testing.T) {
	g := testGateway(t, testConfig(t))
	if _, err := g.db.Exec("insert into profiles values('second','Second','')"); err != nil {
		t.Fatal(err)
	}
	job := historyJob{Profile: "second", GrantID: "autorisation", State: "syncing"}
	seedHistoryJob(t, g, job)
	started, stopped := make(chan struct{}), make(chan struct{})
	g.startHistoryWorker(historyProcessor{token: fixtureHistoryToken, api: fixtureArchiveAPI{
		initiate: func(ctx context.Context, _ string, _ time.Time) (portability.ArchiveJob, error) {
			close(started)
			<-ctx.Done()
			close(stopped)
			return portability.ArchiveJob{}, ctx.Err()
		},
	}})
	// Nobody selected the only profile that owns an active consent yet.
	if delay := g.historyCycle(t.Context(), historyProcessor{}); delay >= 0 {
		t.Fatalf("le profil inactif est programmé après %s", delay)
	}
	selectResult := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/profiles/select", reply{"id": "second"}, true, nil))
	if selectResult["ok"] != true {
		t.Fatalf("sélection de profil %v", selectResult)
	}
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("le worker n’a pas repris le travail du profil sélectionné")
	}
	if err := g.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-stopped:
	default:
		t.Fatal("l’appel en arrière-plan n’a pas reçu l’annulation")
	}
}
