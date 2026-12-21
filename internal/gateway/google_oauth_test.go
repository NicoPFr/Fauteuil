package gateway

import (
	"crypto/sha256"
	"encoding/base64"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
)

type googleTestTransport func(*http.Request) (*http.Response, error)

func (transport googleTestTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	return transport(req)
}

func TestGoogleDesktopAuthorizationLifecycle(t *testing.T) {
	g := testGateway(t, testConfig(t))
	secrets := fixtureHistorySecrets{}
	desktop := desktopGoogleClient{ID: "fixture.apps.googleusercontent.com", Secret: "fixture-secret"}
	g.google.secrets, g.google.desktop = secrets, desktop
	if _, err := g.db.Exec(`insert into settings values('google_access','old-access'),('google_expiry','3600')`); err != nil {
		t.Fatal(err)
	}

	started := jsonResult[struct {
		URL   string `json:"authorization_url"`
		State string `json:"state"`
	}](t, request(t, g, http.MethodPost, "/api/google/start", reply{"native": true}, true, nil))
	authorization, err := url.Parse(started.URL)
	if err != nil || authorization.Host != "accounts.google.com" || started.State == "" {
		t.Fatalf("autorisation inattendue : %+v (%v)", started, err)
	}
	params := authorization.Query()
	if params.Get("state") != started.State || params.Get("redirect_uri") != googleRedirectURI(8765) ||
		params.Get("access_type") != "offline" || params.Get("scope") != googleSubscriptionsScope ||
		params.Get("code_challenge_method") != "S256" || authorization.User != nil {
		t.Fatalf("paramètres de connexion inattendus : %v", params)
	}

	var grants []string
	revoked := false
	g.google.client.Transport = googleTestTransport(func(req *http.Request) (*http.Response, error) {
		if req.Method != http.MethodPost || req.URL.String() != googleTokenEndpoint || req.ParseForm() != nil ||
			req.Form.Get("client_id") != desktop.ID || req.Form.Get("client_secret") != desktop.Secret {
			t.Fatal("requête de jeton inattendue")
		}
		grant := req.Form.Get("grant_type")
		grants = append(grants, grant)
		status, payload := http.StatusOK, `{"access_token":"first-access","refresh_token":"first-refresh","expires_in":3600}`
		switch grant {
		case "authorization_code":
			challenge := sha256.Sum256([]byte(req.Form.Get("code_verifier")))
			if base64.RawURLEncoding.EncodeToString(challenge[:]) != params.Get("code_challenge") ||
				req.Form.Get("code") != "fixture-code" || req.Form.Get("redirect_uri") != params.Get("redirect_uri") {
				t.Fatal("le jeton ne correspond pas à la demande PKCE initiale")
			}
		case "refresh_token":
			if req.Form.Get("refresh_token") != secrets[googleRefreshToken] {
				t.Fatal("la reprise ne lit pas la dernière autorisation conservée")
			}
			payload = `{"access_token":"next-access","refresh_token":"next-refresh","expires_in":3600}`
			if revoked {
				status, payload = http.StatusBadRequest, `{"error":"invalid_grant"}`
			}
		default:
			t.Fatalf("type d’autorisation inattendu : %q", grant)
		}
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(payload))}, nil
	})

	callback := "/?code=fixture-code&state=" + url.QueryEscape(started.State)
	for _, target := range []string{"/?code=fixture-code&state=wrong", callback + "&state=wrong"} {
		if result := request(t, g, http.MethodGet, target, nil, false, nil); result.Code != http.StatusBadRequest {
			t.Fatalf("le retour invalide a répondu %d", result.Code)
		}
	}
	if len(grants) != 0 {
		t.Fatal("un retour invalide a atteint l’échange de jetons")
	}
	result := request(t, g, http.MethodGet, callback, nil, false, http.Header{"Sec-Fetch-Site": {"cross-site"}})
	if result.Code != http.StatusSeeOther || result.Header().Get("Location") != "fauteuil-auth://complete?state="+started.State ||
		secrets[googleRefreshToken] != "first-refresh" {
		t.Fatalf("le retour de connexion macOS n’a pas abouti : HTTP %d", result.Code)
	}
	if replay := request(t, g, http.MethodGet, callback, nil, false, nil); replay.Code != http.StatusBadRequest || len(grants) != 1 {
		t.Fatal("le retour de connexion a été accepté une deuxième fois")
	}

	status := func() reply {
		return jsonResult[reply](t, request(t, g, http.MethodGet, "/api/google/status?check=1", nil, true, nil))
	}
	if got := status(); got["connected"] != true || len(grants) != 1 {
		t.Fatalf("la session en mémoire n’est pas réutilisée : %v", got)
	}
	g.google.clearAccess()
	if got := status(); got["connected"] != true || len(grants) != 2 || secrets[googleRefreshToken] != "next-refresh" {
		t.Fatalf("la connexion n’a pas été renouvelée : %v", got)
	}
	var persisted int
	if err := g.db.QueryRow(`select count(*) from settings where key in ('google_access','google_expiry')`).Scan(&persisted); err != nil || persisted != 0 {
		t.Fatalf("anciens champs d’accès conservés en SQLite : %d (%v)", persisted, err)
	}

	revoked = true
	g.google.clearAccess()
	if got := status(); got["connected"] != false || got["status"] != "reauthorize" || len(grants) != 3 || secrets[googleRefreshToken] != "" {
		t.Fatalf("la révocation n’a pas été appliquée : %v", got)
	}
}
