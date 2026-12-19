package portability

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

const (
	apiBase          = "https://dataportability.googleapis.com/v1/"
	maxAPIResponse   = 1 << 20
	maxDownloadBytes = 64 << 20
)

const (
	AccessOneTime = "ACCESS_TYPE_ONE_TIME"
	AccessTimed   = "ACCESS_TYPE_TIME_BASED"
)

var (
	errResponse = errors.New("réponse de portabilité Google illisible")
	errURL      = errors.New("lien d’archive Google inattendu")
	errSize     = errors.New("l’archive Google dépasse la taille prise en charge")
	jobPattern  = regexp.MustCompile(`^[A-Za-z0-9_=-]{1,256}$`)
)

type Client struct {
	api     http.Client
	storage http.Client
}

type ArchiveJob struct {
	ID         string `json:"archiveJobId"`
	AccessType string `json:"accessType"`
}

type ArchiveState struct {
	State      string    `json:"state"`
	URLs       []string  `json:"urls"`
	ExportTime time.Time `json:"exportTime"`
}

type HTTPError struct {
	Status  int
	Reason  string
	RetryAt time.Time
}

func (e *HTTPError) Error() string { return fmt.Sprintf("portabilité Google HTTP %d", e.Status) }

func NewClient(transport http.RoundTripper) *Client {
	noRedirect := func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	return &Client{
		api:     http.Client{Timeout: 25 * time.Second, Transport: transport, CheckRedirect: noRedirect},
		storage: http.Client{Timeout: 45 * time.Second, Transport: transport, CheckRedirect: noRedirect},
	}
}

func ValidJobID(id string) bool { return jobPattern.MatchString(id) }

func (c *Client) Initiate(ctx context.Context, token string, since time.Time) (ArchiveJob, error) {
	body := struct {
		Resources []string `json:"resources"`
		StartTime string   `json:"startTime,omitempty"`
	}{Resources: []string{"myactivity.youtube"}}
	if !since.IsZero() {
		body.StartTime = since.UTC().Format(time.RFC3339)
	}
	var job ArchiveJob
	err := c.request(ctx, http.MethodPost, "portabilityArchive:initiate", token, body, &job)
	if err == nil && (!ValidJobID(job.ID) || job.AccessType != AccessOneTime && job.AccessType != AccessTimed) {
		err = errResponse
	}
	return job, err
}

func (c *Client) Status(ctx context.Context, token, jobID string) (ArchiveState, error) {
	var state ArchiveState
	if !ValidJobID(jobID) {
		return state, errResponse
	}
	err := c.request(ctx, http.MethodGet, "archiveJobs/"+url.PathEscape(jobID)+"/portabilityArchiveState", token, nil, &state)
	return state, err
}

func (c *Client) request(ctx context.Context, method, path, token string, body any, result any) error {
	if token == "" || strings.ContainsAny(token, "\r\n\x00") {
		return errResponse
	}
	var reader io.Reader
	if body != nil {
		content, err := json.Marshal(body)
		if err != nil {
			return err
		}
		reader = bytes.NewReader(content)
	}
	req, err := http.NewRequestWithContext(ctx, method, apiBase+path, reader)
	if err != nil {
		return errResponse
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/json")
	if reader != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	res, err := c.api.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return errResponse
	}
	defer res.Body.Close()
	content, err := readBounded(res.Body, maxAPIResponse, errResponse)
	if res.StatusCode != http.StatusOK {
		return responseError(res.StatusCode, content)
	}
	if err != nil || json.Unmarshal(content, result) != nil {
		return errResponse
	}
	return nil
}

func responseError(status int, content []byte) *HTTPError {
	result := &HTTPError{Status: status}
	var payload struct {
		Error struct {
			Details []struct {
				Reason   string
				Metadata map[string]string
			}
		}
	}
	if json.Unmarshal(content, &payload) == nil {
		for _, detail := range payload.Error.Details {
			if detail.Reason == "SERVICE_DISABLED" {
				result.Reason = detail.Reason
			}
			when, err := time.Parse(time.RFC3339Nano, detail.Metadata["timestamp_after_24hrs"])
			if err == nil && when.After(result.RetryAt) {
				result.RetryAt = when
			}
		}
	}
	return result
}

// Download uses the provider-signed URL without forwarding any OAuth credentials.
func (c *Client) Download(ctx context.Context, rawURL string) ([]byte, error) {
	link, err := url.Parse(rawURL)
	if err != nil || link.Scheme != "https" || link.Opaque != "" || link.User != nil || link.Fragment != "" ||
		(link.Port() != "" && link.Port() != "443") {
		return nil, errURL
	}
	host := strings.ToLower(link.Hostname())
	if host != "storage.googleapis.com" && !strings.HasSuffix(host, ".storage.googleapis.com") {
		return nil, errURL
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, link.String(), nil)
	if err != nil {
		return nil, errURL
	}
	req.Header.Set("Accept-Encoding", "identity")
	res, err := c.storage.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, errResponse
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, &HTTPError{Status: res.StatusCode}
	}
	if res.ContentLength > maxDownloadBytes {
		return nil, errSize
	}
	return readBounded(res.Body, maxDownloadBytes, errSize)
}

func readBounded(r io.Reader, limit int64, sizeError error) ([]byte, error) {
	data, err := io.ReadAll(io.LimitReader(r, limit+1))
	if err != nil {
		return nil, errResponse
	}
	if int64(len(data)) > limit {
		return nil, sizeError
	}
	return data, nil
}
