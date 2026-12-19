package gateway

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	googleAuthorizeEndpoint  = "https://accounts.google.com/o/oauth2/v2/auth"
	googleTokenEndpoint      = "https://oauth2.googleapis.com/token"
	googleSubscriptionsScope = "https://www.googleapis.com/auth/youtube.readonly"
	googleHistoryScope       = "https://www.googleapis.com/auth/dataportability.myactivity.youtube"
	googleAuthorizeTTL       = 4 * time.Minute
)

var (
	googleClientPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{1,200}\.apps\.googleusercontent\.com$`)
	googleSecretPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{1,200}$`)
	errGoogleRejected   = errors.New("Google a refusé cette autorisation")
	errGoogleTransport  = errors.New("Google n’a pas pu être contacté")
)

type desktopGoogleClient struct {
	ID     string `json:"client_id"`
	Secret string `json:"client_secret"`
}

func (c desktopGoogleClient) valid() bool {
	return googleClientPattern.MatchString(c.ID) && googleSecretPattern.MatchString(c.Secret)
}

type googleAttempt struct {
	state    string
	verifier string
	uri      string
	history  string
	client   desktopGoogleClient
	expires  time.Time
	status   string
	message  string
	cancel   context.CancelFunc
}

func (a *googleAttempt) finish(status, message string) {
	if a.cancel != nil {
		a.cancel()
	}
	a.status, a.message, a.verifier, a.client.Secret, a.cancel = status, message, "", "", nil
}

type googleAuthorization struct {
	mu       sync.Mutex
	refresh  sync.Mutex
	secrets  googleSecrets
	client   *http.Client
	desktop  desktopGoogleClient
	attempt  *googleAttempt
	access   string
	expires  time.Time
	revision uint64
}

func newGoogleAuthorization(runtime string) *googleAuthorization {
	client := &http.Client{Timeout: 25 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	authorization := &googleAuthorization{client: client, secrets: systemGoogleSecrets{}}
	if runtime != "" {
		authorization.desktop = bundledGoogleDesktop(filepath.Join(runtime, "..", "..", "google-oauth-desktop.json"))
	}
	return authorization
}

func bundledGoogleDesktop(path string) desktopGoogleClient {
	file, err := os.Open(path)
	if err != nil {
		return desktopGoogleClient{}
	}
	defer func() { _ = file.Close() }()
	data, err := readAtMost(file, 64<<10)
	if err != nil {
		return desktopGoogleClient{}
	}
	var document struct {
		Client desktopGoogleClient `json:"installed"`
	}
	if json.Unmarshal(data, &document) == nil && document.Client.valid() {
		return document.Client
	}
	return desktopGoogleClient{}
}

func (auth *googleAuthorization) chooseClient(id string) (desktopGoogleClient, error) {
	if id == "" || id == auth.desktop.ID {
		return auth.desktop, nil
	}
	secret, err := auth.secrets.get(googleClientSecret)
	return desktopGoogleClient{ID: id, Secret: secret}, err
}

func (auth *googleAuthorization) replaceAttempt(attempt *googleAttempt) {
	if auth.attempt != nil {
		auth.attempt.finish("error", "Cette tentative de connexion a été remplacée.")
	}
	auth.attempt = attempt
}

func (auth *googleAuthorization) expire() {
	if a := auth.attempt; a != nil && a.status == "pending" && time.Now().After(a.expires) {
		a.finish("error", "La demande de connexion Google a expiré. Réessaie.")
	}
}

func (auth *googleAuthorization) clearAccess() {
	auth.revision++
	auth.access, auth.expires = "", time.Time{}
}

func opaqueGoogleValue(size int) string {
	data := make([]byte, size)
	_, _ = rand.Read(data)
	return base64.RawURLEncoding.EncodeToString(data)
}

func googleRedirectURI(port uint16) string {
	return "http://" + net.JoinHostPort("127.0.0.1", strconv.Itoa(int(port)))
}

func (g *Gateway) startGoogle(r *http.Request, port uint16) (any, error) {
	input, err := body[struct {
		Native  bool   `json:"native"`
		Purpose string `json:"purpose"`
	}](r)
	if err != nil {
		return nil, err
	}
	if !input.Native || (input.Purpose != "" && input.Purpose != "subscriptions" && input.Purpose != "history") {
		return nil, clientError("La demande de connexion Google est invalide.")
	}
	ctx := r.Context()
	auth := g.google
	auth.mu.Lock()
	defer auth.mu.Unlock()

	settings, err := g.readGoogleSettings(ctx)
	if err != nil {
		return nil, err
	}
	client, err := auth.chooseClient(settings.client)
	if err != nil {
		return nil, googleKeychainError()
	}
	if !client.valid() {
		return nil, clientError("Cette édition de Fauteuil doit être configurée avant de se connecter à Google.")
	}
	attempt := &googleAttempt{state: opaqueGoogleValue(24), verifier: opaqueGoogleValue(48), client: client,
		uri: googleRedirectURI(port), expires: time.Now().Add(googleAuthorizeTTL), status: "pending"}
	scope := googleSubscriptionsScope
	if input.Purpose == "history" {
		attempt.history, err = activeProfile(ctx, g.db)
		if err != nil {
			return nil, err
		}
		scope = googleHistoryScope
	}
	auth.replaceAttempt(attempt)
	challenge := sha256.Sum256([]byte(attempt.verifier))
	params := url.Values{
		"client_id": {client.ID}, "redirect_uri": {attempt.uri}, "response_type": {"code"}, "scope": {scope},
		"access_type": {"offline"}, "prompt": {"consent"}, "state": {attempt.state},
		"code_challenge": {base64.RawURLEncoding.EncodeToString(challenge[:])}, "code_challenge_method": {"S256"},
	}
	if attempt.history != "" {
		params.Set("include_granted_scopes", "false")
	}
	return reply{"authorization_url": googleAuthorizeEndpoint + "?" + params.Encode(), "state": attempt.state}, nil
}

type googleToken struct {
	Access  string `json:"access_token"`
	Refresh string `json:"refresh_token"`
	Expiry  int64  `json:"expires_in"`
	Scope   string `json:"scope"`
	Error   string `json:"error"`
}

func (token googleToken) expiryTime() time.Time {
	if token.Expiry <= 0 {
		return time.Now().Add(time.Hour)
	}
	return time.Now().Add(min(time.Duration(token.Expiry), 24*60*60) * time.Second)
}

func validToken(value string) bool {
	return value != "" && len(value) <= 64<<10 && !strings.ContainsAny(value, "\r\n\x00")
}

func (auth *googleAuthorization) exchange(ctx context.Context, form url.Values) (googleToken, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, googleTokenEndpoint, strings.NewReader(form.Encode()))
	if err != nil {
		return googleToken{}, errGoogleTransport
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Accept", "application/json")
	res, err := auth.client.Do(req)
	if err != nil {
		return googleToken{}, errGoogleTransport
	}
	defer func() { _ = res.Body.Close() }()
	data, err := readAtMost(res.Body, 1<<20)
	if err != nil {
		return googleToken{}, errGoogleTransport
	}
	var token googleToken
	if json.Unmarshal(data, &token) != nil {
		return googleToken{}, errGoogleTransport
	}
	if res.StatusCode == http.StatusBadRequest && token.Error == "invalid_grant" {
		return googleToken{}, errGoogleRejected
	}
	if res.StatusCode != http.StatusOK || !validToken(token.Access) {
		return googleToken{}, errGoogleTransport
	}
	return token, nil
}

func (g *Gateway) googleCallback(w http.ResponseWriter, r *http.Request, port uint16) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	params, err := url.ParseQuery(r.URL.RawQuery)
	if err != nil || len(params["state"]) != 1 || r.Host != net.JoinHostPort("127.0.0.1", strconv.Itoa(int(port))) {
		http.Error(w, "Cette demande de connexion Google est invalide ou expirée.", http.StatusBadRequest)
		return
	}
	if _, err := g.completeGoogleCallback(r.Context(), params); err != nil {
		http.Error(w, "Cette demande de connexion Google est invalide ou expirée.", http.StatusBadRequest)
		return
	}
	w.Header().Set("Location", "fauteuil-auth://complete?"+url.Values{"state": params["state"]}.Encode())
	w.Header().Set("Content-Length", "0")
	w.WriteHeader(http.StatusSeeOther)
}

var errGoogleAttempt = errors.New("demande de connexion invalide")

func (g *Gateway) completeGoogleCallback(ctx context.Context, params url.Values) (string, error) {
	auth := g.google
	auth.mu.Lock()
	auth.expire()
	attempt := auth.attempt
	if attempt == nil || attempt.status != "pending" ||
		subtle.ConstantTimeCompare([]byte(params.Get("state")), []byte(attempt.state)) != 1 {
		auth.mu.Unlock()
		return "", errGoogleAttempt
	}
	if len(params["error"]) != 0 || len(params["code"]) != 1 || !validToken(params.Get("code")) {
		attempt.finish("error", "Google a refusé l’autorisation. Tu peux réessayer depuis Fauteuil.")
		auth.mu.Unlock()
		return attempt.state, nil
	}
	tokenCtx, stop := context.WithTimeout(ctx, 25*time.Second)
	defer stop()
	attempt.status, attempt.cancel = "exchanging", stop
	form := url.Values{
		"code": params["code"], "redirect_uri": {attempt.uri}, "grant_type": {"authorization_code"},
		"client_id": {attempt.client.ID}, "client_secret": {attempt.client.Secret}, "code_verifier": {attempt.verifier},
	}
	auth.mu.Unlock()
	token, err := auth.exchange(tokenCtx, form)
	auth.mu.Lock()
	defer auth.mu.Unlock()
	if auth.attempt != attempt || tokenCtx.Err() != nil && ctx.Err() != nil {
		if auth.attempt == attempt {
			attempt.finish("error", "La connexion Google a été interrompue.")
		}
		return "", errGoogleAttempt
	}
	if err != nil {
		attempt.finish("error", "Fauteuil n’a pas pu terminer la connexion avec Google. Relance la connexion.")
		return attempt.state, nil
	}
	if !validToken(token.Refresh) {
		attempt.finish("error", "Google n’a pas fourni les jetons nécessaires. Relance la connexion.")
		return attempt.state, nil
	}
	if attempt.history != "" {
		if err := g.storeGoogleHistoryGrant(ctx, attempt, token); err != nil {
			var display clientError
			message := "L’autorisation de l’historique n’a pas pu être enregistrée."
			if errors.As(err, &display) {
				message = display.Error()
			}
			attempt.finish("error", message)
		} else {
			attempt.finish("connected", "L’historique YouTube est autorisé.")
		}
		return attempt.state, nil
	}
	if err := g.storeGoogleGrant(ctx, token); err != nil {
		attempt.finish("error", "Le trousseau macOS n’a pas pu enregistrer la connexion Google.")
	} else {
		attempt.finish("connected", "Compte Google connecté.")
	}
	return attempt.state, nil
}
