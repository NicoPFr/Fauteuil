package gateway

import (
	"context"
	"crypto/subtle"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"
)

const googleReconnectMessage = "Ton autorisation Google a expiré ou a été retirée. Reconnecte ton compte pour revoir tes abonnements."

type googleSettings struct {
	client       string
	reconnect    bool
	legacyAccess bool
}

func googleKeychainError() error {
	return clientError("Le Trousseau macOS n’a pas pu lire ou enregistrer la connexion Google.")
}

func (g *Gateway) readGoogleSettings(ctx context.Context) (googleSettings, error) {
	var settings googleSettings
	err := g.db.QueryRowContext(ctx, `select
		coalesce((select value from settings where key='google_client_id'),''),
		exists(select 1 from settings where key='google_reconnect' and value<>''),
		exists(select 1 from settings where key='google_access' and value<>'')`).
		Scan(&settings.client, &settings.reconnect, &settings.legacyAccess)
	return settings, err
}

func (g *Gateway) googleStatus(r *http.Request) (any, error) {
	ctx := r.Context()
	state := r.URL.Query().Get("state")
	if state == "" && r.URL.Query().Get("check") == "1" {
		_, _ = g.googleAccessToken(ctx, "")
	}
	auth := g.google
	auth.mu.Lock()
	defer auth.mu.Unlock()
	auth.expire()
	attempt := auth.attempt
	if state != "" {
		if attempt == nil || subtle.ConstantTimeCompare([]byte(state), []byte(attempt.state)) != 1 {
			return reply{"configured": true, "connected": false, "status": "error",
				"message": "Cette tentative de connexion a expiré."}, nil
		}
		return reply{"configured": true, "connected": attempt.status == "connected",
			"status": attempt.status, "message": attempt.message}, nil
	}
	settings, err := g.readGoogleSettings(ctx)
	if err != nil {
		return nil, err
	}
	client, err := auth.chooseClient(settings.client)
	if err != nil {
		return reply{"configured": false, "connected": false, "status": "configuration_required",
			"message": googleKeychainError().Error()}, nil
	}
	configured := client.valid()
	result := reply{"client_id": client.ID, "configured": configured, "connected": false,
		"status": "idle", "message": ""}
	if result["client_id"] == "" && settings.client != "" || client.ID != "" && !configured {
		result["status"] = "configuration_required"
		result["message"] = "La configuration Google doit être réimportée depuis ton fichier OAuth."
		return result, nil
	}
	if !configured {
		return result, nil
	}
	if attempt != nil && attempt.history == "" && attempt.status != "connected" {
		result["status"], result["message"] = attempt.status, attempt.message
		if attempt.status != "error" {
			return result, nil
		}
	}
	refresh, err := auth.secrets.get(googleRefreshToken)
	if err != nil {
		result["status"], result["message"] = "error", googleKeychainError().Error()
		return result, nil
	}
	if settings.reconnect || (refresh == "" && settings.legacyAccess) {
		result["status"], result["message"] = "reauthorize", googleReconnectMessage
		return result, nil
	}
	if refresh != "" {
		result["connected"] = true
		if result["status"] == "idle" {
			result["status"] = "connected"
		}
	}
	return result, nil
}

func (g *Gateway) cancelGoogle(r *http.Request) (any, error) {
	input, err := body[struct {
		State string `json:"state"`
	}](r)
	if err != nil {
		return nil, err
	}
	auth := g.google
	auth.mu.Lock()
	defer auth.mu.Unlock()
	if a := auth.attempt; a != nil && (a.status == "pending" || a.status == "exchanging") &&
		subtle.ConstantTimeCompare([]byte(input.State), []byte(a.state)) == 1 {
		auth.replaceAttempt(nil)
	}
	return reply{"ok": true}, nil
}

const clearGoogleAuthSQL = `delete from settings where key in
	('google_access','google_expiry','google_reconnect','google_subscription_feed')`

func (g *Gateway) disconnectGoogle(r *http.Request) (any, error) {
	auth := g.google
	auth.mu.Lock()
	defer auth.mu.Unlock()
	auth.replaceAttempt(nil)
	auth.clearAccess()
	if err := auth.secrets.remove(googleRefreshToken); err != nil {
		return nil, googleKeychainError()
	}
	_, err := g.db.ExecContext(r.Context(), clearGoogleAuthSQL)
	return reply{"ok": true}, err
}

func (g *Gateway) saveGoogleSettings(r *http.Request) (any, error) {
	input, err := body[desktopGoogleClient](r)
	if err != nil {
		return nil, err
	}
	input.ID, input.Secret = strings.TrimSpace(input.ID), strings.TrimSpace(input.Secret)
	if !input.valid() {
		return nil, clientError("Ce fichier ne contient pas les identifiants attendus pour une application de bureau.")
	}
	auth := g.google
	auth.mu.Lock()
	defer auth.mu.Unlock()
	ctx := r.Context()
	settings, err := g.readGoogleSettings(ctx)
	if err != nil {
		return nil, err
	}
	priorClient := settings.client
	if priorClient == "" {
		priorClient = auth.desktop.ID
	}
	clientChanged := priorClient != input.ID
	priorSecret, err := auth.secrets.get(googleClientSecret)
	if err != nil {
		return nil, googleKeychainError()
	}
	previousRefresh := ""
	if clientChanged {
		previousRefresh, err = auth.secrets.get(googleRefreshToken)
		if err != nil {
			return nil, googleKeychainError()
		}
	}
	if err := auth.secrets.put(googleClientSecret, input.Secret); err != nil {
		return nil, googleKeychainError()
	}
	if clientChanged {
		if err := auth.secrets.remove(googleRefreshToken); err != nil {
			_ = restoreSecret(auth.secrets, googleClientSecret, priorSecret)
			return nil, googleKeychainError()
		}
	}
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if clientChanged {
			if _, err := tx.ExecContext(ctx, clearGoogleAuthSQL); err != nil {
				return err
			}
		}
		_, err := tx.ExecContext(ctx, "insert or replace into settings values('google_client_id',?)", input.ID)
		return err
	})
	if err != nil {
		rollback := restoreSecret(auth.secrets, googleClientSecret, priorSecret)
		if clientChanged {
			rollback = errors.Join(rollback, restoreSecret(auth.secrets, googleRefreshToken, previousRefresh))
		}
		return nil, errors.Join(err, rollback)
	}
	auth.replaceAttempt(nil)
	auth.clearAccess()
	return reply{"ok": true}, nil
}

// The caller holds google.mu. Refresh tokens stay in the Trousseau, and the
// new access token is cached in memory rather than replicated in SQLite.
func (g *Gateway) storeGoogleGrant(ctx context.Context, token googleToken) error {
	auth := g.google
	previous, err := auth.secrets.get(googleRefreshToken)
	if err != nil {
		return err
	}
	if err := auth.secrets.put(googleRefreshToken, token.Refresh); err != nil {
		return err
	}
	if _, err := g.db.ExecContext(ctx, clearGoogleAuthSQL); err != nil {
		return errors.Join(err, restoreSecret(auth.secrets, googleRefreshToken, previous))
	}
	auth.clearAccess()
	auth.access, auth.expires = token.Access, token.expiryTime()
	return nil
}

type googleHistoryCredential struct {
	Access   string  `json:"access"`
	Refresh  string  `json:"refresh"`
	Expiry   float64 `json:"expiry"`
	Grant    string  `json:"grant"`
	ClientID string  `json:"client_id"`
}

func historyGoogleSecret(profile string) string { return "youtube-portability-token-" + profile }

func (g *Gateway) storeGoogleHistoryGrant(ctx context.Context, attempt *googleAttempt, token googleToken) error {
	g.historyCache.mu.Lock()
	defer g.historyCache.mu.Unlock()
	if !validToken(token.Refresh) {
		return clientError("Pour synchroniser l’historique, choisis une autorisation de 30 ou 180 jours dans Google.")
	}
	if !slices.Contains(strings.Fields(token.Scope), googleHistoryScope) {
		return clientError("Google n’a pas accordé l’accès à l’historique YouTube.")
	}
	name := historyGoogleSecret(attempt.history)
	encoded := googleHistoryCredential{Access: token.Access, Refresh: token.Refresh,
		Expiry: epoch(token.expiryTime()), Grant: opaqueGoogleValue(24), ClientID: attempt.client.ID}
	payload, err := json.Marshal(encoded)
	if err != nil {
		return err
	}
	secrets := g.google.secrets
	previous, err := secrets.get(name)
	if err != nil {
		return err
	}
	stored := false
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		if err := requireProfile(ctx, tx, attempt.history); err != nil {
			return err
		}
		if err := secrets.put(name, string(payload)); err != nil {
			return err
		}
		stored = true
		if _, err := tx.ExecContext(ctx, "delete from youtube_portability_history where profile=?", attempt.history); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, "insert or replace into youtube_portability_jobs(profile,grant_id) values(?,?)",
			attempt.history, encoded.Grant)
		return err
	})
	if err != nil && stored {
		return errors.Join(err, restoreSecret(secrets, name, previous))
	}
	if err == nil {
		g.historyCache.clear(attempt.history)
		g.wakeHistory()
	}
	return err
}

func (g *Gateway) googleAccessToken(ctx context.Context, rejected string) (string, error) {
	auth := g.google
	auth.refresh.Lock()
	defer auth.refresh.Unlock()
	client, refresh, revision, cached, err := g.refreshInputs(ctx, rejected)
	if err != nil || cached != "" || refresh == "" {
		return cached, err
	}
	token, err := auth.exchange(ctx, url.Values{
		"grant_type": {"refresh_token"}, "refresh_token": {refresh}, "client_id": {client.ID}, "client_secret": {client.Secret},
	})

	auth.mu.Lock()
	defer auth.mu.Unlock()
	if auth.revision != revision {
		return "", nil
	}
	if errors.Is(err, errGoogleRejected) {
		auth.clearAccess()
		_, dbErr := g.db.ExecContext(ctx, `delete from settings where key in ('google_access','google_expiry');
			insert or replace into settings values('google_reconnect','1');`)
		return "", errors.Join(dbErr, auth.secrets.remove(googleRefreshToken), err)
	}
	if err != nil {
		return "", err
	}
	if token.Refresh != "" && token.Refresh != refresh {
		if !validToken(token.Refresh) {
			return "", errGoogleTransport
		}
		if err := auth.secrets.put(googleRefreshToken, token.Refresh); err != nil {
			return "", err
		}
	}
	if _, err := g.db.ExecContext(ctx, "delete from settings where key in ('google_access','google_expiry')"); err != nil {
		return "", err
	}
	auth.access, auth.expires = token.Access, token.expiryTime()
	return token.Access, nil
}

func (g *Gateway) refreshInputs(ctx context.Context, rejected string) (desktopGoogleClient, string, uint64, string, error) {
	auth := g.google
	auth.mu.Lock()
	defer auth.mu.Unlock()
	if auth.access != "" && auth.access != rejected && time.Until(auth.expires) > time.Minute {
		return desktopGoogleClient{}, "", 0, auth.access, nil
	}
	settings, err := g.readGoogleSettings(ctx)
	if err != nil || settings.reconnect {
		return desktopGoogleClient{}, "", 0, "", err
	}
	client, err := auth.chooseClient(settings.client)
	if err != nil || !client.valid() {
		return client, "", 0, "", err
	}
	refresh, err := auth.secrets.get(googleRefreshToken)
	return client, refresh, auth.revision, "", err
}
