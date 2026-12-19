package gateway

import (
	"encoding/base64"
	"net/http"
	"testing"

	"github.com/NicoPFr/Fauteuil/internal/historysnapshot"
)

type fixtureHistorySecrets map[string]string

func (s fixtureHistorySecrets) get(name string) (string, error) { return s[name], nil }
func (s fixtureHistorySecrets) put(name, value string) error    { s[name] = value; return nil }
func (s fixtureHistorySecrets) remove(name string) error        { delete(s, name); return nil }

func TestCompiledHistoryMergesEncryptedAndImportedEventsByProfile(t *testing.T) {
	g := testGateway(t, testConfig(t))
	ctx := t.Context()
	const synced = "AbcAAAAAAAA"
	const imported = "AbcBBBBBBBB"
	key := make([]byte, historysnapshot.KeySize)
	encrypted, err := historysnapshot.Seal(map[string]float64{synced: 400, imported: 200}, key)
	if err != nil {
		t.Fatal(err)
	}
	g.google.secrets = fixtureHistorySecrets{
		historyGoogleSecret("default"): "fixture-grant",
		historySnapshotKey("default"):  base64.StdEncoding.EncodeToString(key),
	}
	if _, err := g.db.ExecContext(ctx, `insert into youtube_portability_history values('default',?,500,2);
		insert into youtube_portability_jobs(profile,grant_id,state) values('default','fixture','ready');
		insert into youtube_watch_history values('default','AbcBBBBBBBB',450);
		insert into youtube_history_imports values('default',425,1);
		insert into videos(id,title,thumb,duration,channel) values('AbcAAAAAAAA','Documentaire','','400','Studio')`, encrypted); err != nil {
		t.Fatal(err)
	}
	status := jsonResult[googleHistoryStatus](t, request(t, g, http.MethodGet, "/api/google/watch-history", nil, true, nil))
	if status.SyncState != "ready" || status.SyncedAt == nil || status.SyncedVideoCount != 2 || status.VideoCount != 1 {
		t.Fatalf("état de l’historique: %+v", status)
	}
	details := jsonResult[video](t, request(t, g, http.MethodGet, "/api/details?id="+synced, nil, true, nil))
	if details.YouTubeWatchedAt != 400 {
		t.Fatalf("historique absent de la fiche: %+v", details)
	}
	history := jsonResult[struct{ Items []historyItem }](t, request(t, g, http.MethodGet, "/api/viewing-history?source=youtube", nil, true, nil))
	if len(history.Items) != 2 || history.Items[0].ID != imported || history.Items[0].HistoryAt != 450 || history.Items[1].ID != synced {
		t.Fatalf("historique fusionné: %+v", history)
	}
	if _, err := g.db.ExecContext(ctx, "insert into profiles values('second','Second','')"); err != nil {
		t.Fatal(err)
	}
	selected := jsonResult[reply](t, request(t, g, http.MethodPost, "/api/profiles/select", reply{"id": "second"}, true, nil))
	if selected["ok"] != true {
		t.Fatalf("sélection du second profil: %+v", selected)
	}
	other := jsonResult[struct{ Items []historyItem }](t, request(t, g, http.MethodGet, "/api/viewing-history?source=youtube", nil, true, nil))
	if len(other.Items) != 0 {
		t.Fatalf("historique d’un autre profil divulgué: %+v", other)
	}
	selected = jsonResult[reply](t, request(t, g, http.MethodPost, "/api/profiles/select", reply{"id": "default"}, true, nil))
	if selected["ok"] != true {
		t.Fatalf("retour au profil principal: %+v", selected)
	}
	disconnected := jsonResult[googleHistoryStatus](t, request(t, g, http.MethodPost, "/api/google/watch-history/disconnect", nil, true, nil))
	if disconnected.SyncState != "idle" || disconnected.SyncedAt != nil || disconnected.VideoCount != 1 {
		t.Fatalf("déconnexion: %+v", disconnected)
	}
	after := jsonResult[struct{ Items []historyItem }](t, request(t, g, http.MethodGet, "/api/viewing-history?source=youtube", nil, true, nil))
	if len(after.Items) != 1 || after.Items[0].ID != imported {
		t.Fatalf("historique après déconnexion: %+v", after)
	}
}
