package gateway

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"math"
	"net/url"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/historysnapshot"
	"github.com/NicoPFr/Fauteuil/internal/portability"
)

var (
	errHistoryConsent  = errors.New("autorisation de l’historique YouTube expirée")
	errHistorySnapshot = errors.New("l’instantané YouTube enregistré est inaccessible")
)

type historyJob struct {
	Profile, GrantID, ID, AccessType, State, Message string
	RequestedAt, Watermark, RunAfter                 float64
}

func (g *Gateway) loadHistoryJob(ctx context.Context, profile string) (historyJob, error) {
	var job historyJob
	err := g.db.QueryRowContext(ctx, `select profile,grant_id,job_id,access_type,state,message,requested_at,watermark,run_after
		from youtube_portability_jobs where profile=?`, profile).Scan(&job.Profile, &job.GrantID, &job.ID, &job.AccessType,
		&job.State, &job.Message, &job.RequestedAt, &job.Watermark, &job.RunAfter)
	return job, err
}

func (g *Gateway) historyToken(ctx context.Context, job historyJob, force bool) (string, error) {
	auth := g.google
	auth.mu.Lock()
	settings, err := g.readGoogleSettings(ctx)
	var client desktopGoogleClient
	if err == nil {
		client, err = auth.chooseClient(settings.client)
	}
	auth.mu.Unlock()
	if err != nil {
		return "", err
	}
	if !client.valid() {
		return "", errHistoryConsent
	}
	credential, err := g.historyCredential(ctx, job)
	if err != nil {
		return "", err
	}
	if credential.ClientID != "" && credential.ClientID != client.ID {
		return "", errHistoryConsent
	}
	if !force && validToken(credential.Access) && credential.Expiry > epoch(time.Now().Add(time.Minute)) {
		return credential.Access, nil
	}
	if !validToken(credential.Refresh) {
		return "", errHistoryConsent
	}
	reply, err := auth.exchange(ctx, url.Values{
		"client_id": {client.ID}, "client_secret": {client.Secret},
		"refresh_token": {credential.Refresh}, "grant_type": {"refresh_token"},
	})
	if errors.Is(err, errGoogleRejected) {
		return "", errHistoryConsent
	}
	if err != nil {
		return "", err
	}
	if reply.Refresh != "" {
		if !validToken(reply.Refresh) {
			return "", errGoogleTransport
		}
		credential.Refresh = reply.Refresh
	}
	credential.Access, credential.Expiry = reply.Access, epoch(reply.expiryTime())
	data, err := json.Marshal(credential)
	if err != nil {
		return "", err
	}
	g.historyCache.mu.Lock()
	defer g.historyCache.mu.Unlock()
	if err := g.requireCurrentHistoryJob(ctx, job); err != nil {
		return "", err
	}
	if err := auth.secrets.put(historyGoogleSecret(job.Profile), string(data)); err != nil {
		return "", googleKeychainError()
	}
	return credential.Access, nil
}

func (g *Gateway) historyCredential(ctx context.Context, job historyJob) (googleHistoryCredential, error) {
	g.historyCache.mu.Lock()
	defer g.historyCache.mu.Unlock()
	var credential googleHistoryCredential
	if err := g.requireCurrentHistoryJob(ctx, job); err != nil {
		return credential, err
	}
	data, err := g.google.secrets.get(historyGoogleSecret(job.Profile))
	if err != nil {
		return credential, googleKeychainError()
	}
	if data == "" || json.Unmarshal([]byte(data), &credential) != nil || credential.Grant != job.GrantID {
		return credential, errHistoryConsent
	}
	return credential, nil
}

func (g *Gateway) requireCurrentHistoryJob(ctx context.Context, job historyJob) error {
	current, err := g.loadHistoryJob(ctx, job.Profile)
	if errors.Is(err, sql.ErrNoRows) || err == nil && (current.GrantID != job.GrantID || current.ID != job.ID) {
		return errHistoryConsent
	}
	return err
}

func (g *Gateway) commitHistoryArchive(ctx context.Context, job historyJob, exportTime time.Time, watches map[string]float64) error {
	if !portability.ValidJobID(job.ID) {
		return errHistorySnapshot
	}
	cache := &g.historyCache
	cache.mu.Lock()
	defer cache.mu.Unlock()
	secrets := g.google.secrets
	name := historySnapshotKey(job.Profile)
	createdKey := false
	err := withWrite(ctx, g.db, func(tx *sql.Tx) error {
		var exists bool
		err := tx.QueryRowContext(ctx, `select exists(select 1 from youtube_portability_jobs
			where profile=? and grant_id=? and job_id=?)`, job.Profile, job.GrantID, job.ID).Scan(&exists)
		if err != nil || !exists {
			return err
		}
		var old []byte
		var previousTime float64
		err = tx.QueryRowContext(ctx, `select case when length(encrypted) <= ? then encrypted end,synced_at
			from youtube_portability_history where profile=?`, historysnapshot.MaxCiphertext, job.Profile).Scan(&old, &previousTime)
		if (err != nil && !errors.Is(err, sql.ErrNoRows)) || (err == nil && len(old) == 0) {
			return errors.Join(err, errHistorySnapshot)
		}
		key, newKey, err := historyEncryptionKey(secrets, name, len(old) == 0)
		if err != nil {
			return err
		}
		defer clear(key)
		combined := make(map[string]float64, len(watches))
		if len(old) > 0 {
			combined, err = historysnapshot.Open(old, key)
			if err != nil || combined == nil {
				return errHistorySnapshot
			}
		}
		now := time.Now()
		cutoff := epoch(now.Add(24 * time.Hour))
		for id, watched := range watches {
			if !youtubeID.MatchString(id) || !(watched > 0 && watched <= cutoff) {
				return errHistorySnapshot
			}
			combined[id] = max(combined[id], watched)
		}
		sealed, err := historysnapshot.Seal(combined, key)
		if err != nil {
			return err
		}
		if newKey {
			if err := secrets.put(name, base64.StdEncoding.EncodeToString(key)); err != nil {
				return googleKeychainError()
			}
			createdKey = true
		}
		at := max(epoch(now), math.Nextafter(previousTime, math.Inf(1)))
		if _, err := tx.ExecContext(ctx, "insert or replace into youtube_portability_history values(?,?,?,?)", job.Profile, sealed, at, len(combined)); err != nil {
			return err
		}
		state := "ready"
		if job.AccessType == portability.AccessOneTime {
			state = "one_time"
		}
		mark := job.RequestedAt
		if !exportTime.IsZero() && epoch(exportTime) <= cutoff {
			mark = epoch(exportTime)
		}
		next := max(epoch(now.Add(time.Minute)), job.RequestedAt+(24*time.Hour+time.Minute).Seconds())
		_, err = tx.ExecContext(ctx, `update youtube_portability_jobs set job_id='',watermark=?,run_after=?,state=?,message=''
			where profile=? and grant_id=? and job_id=?`, max(job.Watermark, mark), next, state, job.Profile, job.GrantID, job.ID)
		return err
	})
	if err != nil && createdKey {
		return errors.Join(err, secrets.remove(name))
	}
	if err == nil {
		cache.clear(job.Profile)
	}
	return err
}

func historyEncryptionKey(secrets googleSecrets, name string, create bool) ([]byte, bool, error) {
	value, err := secrets.get(name)
	if err != nil {
		return nil, false, googleKeychainError()
	}
	if value == "" && create {
		key := make([]byte, historysnapshot.KeySize)
		rand.Read(key)
		return key, true, nil
	}
	key, err := base64.StdEncoding.Strict().DecodeString(value)
	if err != nil || len(key) != historysnapshot.KeySize {
		clear(key)
		return nil, false, errHistorySnapshot
	}
	return key, false, nil
}
