package gateway

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/portability"
)

func TestHistoryArchiveCommitMergesDeltasAndRejectsSupersededJobs(t *testing.T) {
	g := testGateway(t, testConfig(t))
	ctx := t.Context()
	secrets := fixtureHistorySecrets{}
	g.google.secrets = secrets
	now := time.Now().Add(-30 * time.Minute)
	if _, err := g.db.ExecContext(ctx, `insert into youtube_portability_jobs
		(profile,grant_id,job_id,access_type,requested_at) values('default','grant','first',?,?)`, portability.AccessTimed, epoch(now)); err != nil {
		t.Fatal(err)
	}
	first, err := g.loadHistoryJob(ctx, "default")
	if err != nil {
		t.Fatal(err)
	}
	if err := g.commitHistoryArchive(ctx, first, now, map[string]float64{"AbcAAAAAAAA": 500, "AbcBBBBBBBB": 200}); err != nil {
		t.Fatal(err)
	}
	status, err := g.readGoogleHistoryStatus(ctx, "default")
	if err != nil || status.SyncState != "ready" || status.SyncedVideoCount != 2 || secrets[historySnapshotKey("default")] == "" {
		t.Fatalf("premier export: %+v, %v", status, err)
	}
	due, err := g.loadHistoryJob(ctx, "default")
	if err != nil || due.ID != "" || due.Watermark != epoch(now) || due.RunAfter <= epoch(now.Add(24*time.Hour)) {
		t.Fatalf("planification incrémentale: %+v, %v", due, err)
	}

	if _, err := g.db.ExecContext(ctx, "update youtube_portability_jobs set job_id='delta' where profile='default'"); err != nil {
		t.Fatal(err)
	}
	if err := g.commitHistoryArchive(ctx, first, now, map[string]float64{"AbcEEEEEEEE": 800}); err != nil {
		t.Fatal(err)
	}
	delta, err := g.loadHistoryJob(ctx, "default")
	if err != nil || delta.ID != "delta" {
		t.Fatalf("ancien export ayant modifié un nouveau travail: %+v, %v", delta, err)
	}
	if err := g.commitHistoryArchive(ctx, delta, now, map[string]float64{"AbcAAAAAAAA": 400, "AbcBBBBBBBB": 600, "AbcCCCCCCCC": 700}); err != nil {
		t.Fatal(err)
	}
	watches, err := g.syncedYouTubeWatches(ctx, "default")
	if err != nil || len(watches) != 3 || watches["AbcAAAAAAAA"] != 500 || watches["AbcBBBBBBBB"] != 600 || watches["AbcEEEEEEEE"] != 0 {
		t.Fatalf("fusion des exports: %v, %v", watches, err)
	}
}

func TestProfileDeletionCancelsPendingHistoryAndRemovesItsSecrets(t *testing.T) {
	g := testGateway(t, testConfig(t))
	ctx := t.Context()
	secrets := fixtureHistorySecrets{
		historyGoogleSecret("other"):   "fixture-token",
		historySnapshotKey("other"):    "fixture-encryption-key",
		historyGoogleSecret("default"): "other-profile",
	}
	g.google.secrets = secrets
	if _, err := g.db.ExecContext(ctx, `insert into profiles values('other','Autre','');
		insert into youtube_portability_jobs(profile,grant_id) values('other','fixture')`); err != nil {
		t.Fatal(err)
	}
	pending, cancel := context.WithCancel(ctx)
	defer cancel()
	g.google.attempt = &googleAttempt{history: "other", status: "exchanging", cancel: cancel}
	result := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/profiles/delete", reply{"id": "other"}, true, nil))
	if result["ok"] != true || g.google.attempt != nil || pending.Err() == nil ||
		secrets[historyGoogleSecret("other")] != "" || secrets[historySnapshotKey("other")] != "" ||
		secrets[historyGoogleSecret("default")] == "" {
		t.Fatalf("suppression de profil incomplète: %+v", result)
	}
}
