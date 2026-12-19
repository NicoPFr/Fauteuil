package media

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	youtubeAPI    = "https://youtube.googleapis.com/youtube/v3/"
	youtubeVideos = youtubeAPI + "videos"
	youtubeOEmbed = "https://www.youtube.com/oembed"
)

var (
	ErrYouTubeID            = errors.New("identifiant vidéo YouTube invalide")
	ErrYouTubeUnavailable   = errors.New("fiche YouTube indisponible")
	ErrYouTubeAuthorization = errors.New("accès à l’API YouTube refusé")
	ErrYouTubeQuota         = errors.New("quota de l’API YouTube atteint")
	ErrYouTubeCredentials   = errors.New("identifiant de projet ou connexion Google requis pour l’API YouTube")
	youtubeID               = regexp.MustCompile(`^[A-Za-z0-9_-]{11}$`)
	isoDuration             = regexp.MustCompile(`^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?$`)
	apiReason               = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)
)

// YouTubeAPIError reports the official status and a structured reason without
// exposing the request or any API response that might contain credentials.
type YouTubeAPIError struct {
	Status int
	Reason string
}

func (e *YouTubeAPIError) Error() string {
	return fmt.Sprintf("%v (HTTP %d)", e.Unwrap(), e.Status)
}

func (e *YouTubeAPIError) Unwrap() error {
	switch e.Reason {
	case "quotaExceeded", "dailyLimitExceeded", "userRateLimitExceeded", "rateLimitExceeded", "RESOURCE_EXHAUSTED":
		return ErrYouTubeQuota
	}
	switch e.Status {
	case http.StatusUnauthorized, http.StatusForbidden:
		return ErrYouTubeAuthorization
	case http.StatusTooManyRequests:
		return ErrYouTubeQuota
	default:
		return ErrYouTubeUnavailable
	}
}

// YouTubeClient retrieves public or authorized catalogue records from official
// interfaces. Neither interface supplies an audiovisual stream for a native player.
type YouTubeClient struct {
	key   string
	token string
	http  *http.Client
}

func NewYouTubeClient(apiKey string) *YouTubeClient {
	return NewYouTubeAuthorizedClient(apiKey, "")
}

// NewYouTubeAuthorizedClient consumes an access token supplied by the session
// owner. Refresh and revocation are the responsibility of that owner.
func NewYouTubeAuthorizedClient(apiKey, accessToken string) *YouTubeClient {
	return NewYouTubeClientWithTransport(apiKey, accessToken, nil)
}

// NewYouTubeClientWithTransport preserves fixed endpoints and the redirect
// policy while allowing an injected transport for network tests.
func NewYouTubeClientWithTransport(apiKey, accessToken string, transport http.RoundTripper) *YouTubeClient {
	return &YouTubeClient{strings.TrimSpace(apiKey), strings.TrimSpace(accessToken), &http.Client{
		Transport: transport,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}}
}

func (c *YouTubeClient) configured() bool { return c.key != "" || c.token != "" }

func (c *YouTubeClient) Details(ctx context.Context, id string) (Details, error) {
	if !youtubeID.MatchString(id) {
		return Details{}, ErrYouTubeID
	}
	if !c.configured() {
		return c.embedDetails(ctx, id)
	}
	return c.apiDetails(ctx, id)
}

func (c *YouTubeClient) embedDetails(ctx context.Context, id string) (Details, error) {
	var record struct {
		Title     string `json:"title"`
		Author    string `json:"author_name"`
		Thumbnail string `json:"thumbnail_url"`
		Type      string `json:"type"`
	}
	query := url.Values{
		"url":    {"https://www.youtube.com/watch?v=" + id},
		"format": {"json"},
	}
	if err := c.get(ctx, youtubeOEmbed, query, false, &record); err != nil {
		return Details{}, err
	}
	if record.Type != "video" || record.Title == "" {
		return Details{}, ErrYouTubeUnavailable
	}
	return Details{
		ID: id, Title: boundedText(record.Title, 1024), Channel: boundedText(record.Author, 128),
		Thumbnail: youtubeThumbnail(record.Thumbnail), Tags: []string{},
	}, nil
}

func (c *YouTubeClient) apiDetails(ctx context.Context, id string) (Details, error) {
	items, err := c.videoBatch(ctx, []string{id})
	if err != nil {
		return Details{}, err
	}
	if len(items) != 1 {
		return Details{}, ErrYouTubeUnavailable
	}
	return items[0].Details, nil
}

func youtubeDuration(value string) float64 {
	match := isoDuration.FindStringSubmatch(value)
	if match == nil {
		return 0
	}
	var total float64
	for index, unit := range []float64{86400, 3600, 60, 1} {
		raw := match[index+1]
		if raw == "" {
			continue
		}
		amount, err := strconv.ParseFloat(raw, 64)
		if err != nil {
			return 0
		}
		total += amount * unit
	}
	if math.IsInf(total, 0) {
		return 0
	}
	return total
}

func youtubeThumbnail(raw string) string {
	address, ok := secureHTTPS(raw)
	if ok && (strings.HasSuffix(address.Hostname(), ".ytimg.com") || address.Hostname() == "img.youtube.com") {
		return address.String()
	}
	return ""
}

func (c *YouTubeClient) get(ctx context.Context, endpoint string, query url.Values, api bool, output any) error {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint+"?"+query.Encode(), nil)
	if err != nil {
		return ErrYouTubeUnavailable
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("Accept-Language", "fr")
	if api {
		if c.token != "" {
			req.Header.Set("Authorization", "Bearer "+c.token)
		} else if c.key != "" {
			req.Header.Set("X-Goog-Api-Key", c.key)
		}
	}
	resp, err := c.http.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return ErrYouTubeUnavailable
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return parseYouTubeError(resp)
	}
	body, err := readBounded(resp.Body, 4<<20)
	if err != nil || json.Unmarshal(body, output) != nil {
		return ErrYouTubeUnavailable
	}
	return nil
}

func parseYouTubeError(resp *http.Response) error {
	var payload struct {
		Error struct {
			Status string
			Errors []struct{ Reason string }
		}
	}
	result := &YouTubeAPIError{Status: resp.StatusCode}
	body, err := readBounded(resp.Body, 64<<10)
	if err != nil || json.Unmarshal(body, &payload) != nil {
		return result
	}
	for _, entry := range payload.Error.Errors {
		if apiReason.MatchString(entry.Reason) {
			result.Reason = entry.Reason
			return result
		}
	}
	if apiReason.MatchString(payload.Error.Status) {
		result.Reason = payload.Error.Status
	}
	return result
}
