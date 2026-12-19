// Package media resolves public sources and prepares native media files.
package media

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
	twitchGraphQL = "https://gql.twitch.tv/gql"
	twitchUsher   = "https://usher.ttvnw.net/vod/"
	// Anonymous client identifier from the public Twitch player. No account
	// secrets, browser state, or authorization cookies are sent.
	twitchClientID = "ue6666qo983tsx6so1t0vnawi233wa"
	videoFields    = `video(id: $id) {
		id title description lengthSeconds previewThumbnailURL publishedAt broadcastType
		owner { displayName }
		game { name }
	}`
	playbackFields = `videoPlaybackAccessToken(id: $id, params: {
		platform: "web", playerBackend: "mediaplayer", playerType: "site"
	}) { value signature }`
)

var (
	ErrReplayLink    = errors.New("colle le lien d’un replay Twitch, de la forme twitch.tv/videos/…")
	ErrUnavailable   = errors.New("ce replay Twitch n’est plus disponible")
	ErrRestricted    = errors.New("accès refusé par Twitch pour ce replay")
	ErrUnsupported   = errors.New("aucun format compatible proposé par Twitch pour ce replay")
	ErrSource        = errors.New("impossible d’accéder au replay Twitch")
	ErrLive          = errors.New("ce replay Twitch est encore en cours de diffusion")
	twitchID         = regexp.MustCompile(`^[0-9]{1,20}$`)
	twitchPath       = regexp.MustCompile(`^/videos/([0-9]{1,20})/?$`)
	processedPreview = regexp.MustCompile(`/404_processing_[^./]+\.png$`)
	previewSize      = strings.NewReplacer("%{width}", "640", "{width}", "640", "%{height}", "360", "{height}", "360")
)

// Details is the public catalogue projection. Download URLs and access tokens
// are restricted to the media service and never appear in the fiche payload.
type Details struct {
	ID          string   `json:"id"`
	Title       string   `json:"title"`
	Description string   `json:"description"`
	Duration    float64  `json:"duration"`
	Channel     string   `json:"channel"`
	Thumbnail   string   `json:"thumbnail"`
	PublishedAt string   `json:"published_at"`
	Genre       string   `json:"genre"`
	Tags        []string `json:"tags"`
}

// ParseTwitchLink returns a canonical replay ID. An unrelated provider's URL
// returns an empty ID and no error so the catalogue can try its other providers.
func ParseTwitchLink(raw string) (string, error) {
	link, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return "", nil
	}
	switch strings.ToLower(link.Hostname()) {
	case "www.twitch.tv", "m.twitch.tv", "twitch.tv":
	default:
		return "", nil
	}
	if (link.Scheme != "https" && link.Scheme != "http") || link.User != nil ||
		(link.Port() != "" && link.Port() != "443" && link.Port() != "80") {
		return "", ErrReplayLink
	}
	match := twitchPath.FindStringSubmatch(link.EscapedPath())
	if match == nil {
		return "", ErrReplayLink
	}
	return "twitch:" + match[1], nil
}

// Source carries the selected rendition and the dependencies required to read
// it. Keeping the playlist private prevents the signed request being logged or
// sent by a handler that encodes the public details as JSON.
type Source struct {
	Details Details
	bitrate int64
	media   *url.URL
	http    *http.Client
}

// TwitchClient resolves anonymous public replays through Twitch's player
// endpoints. Those endpoints are outside Helix and may change independently.
type TwitchClient struct {
	http *http.Client
}

func NewTwitchClient() *TwitchClient {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.ResponseHeaderTimeout = 15 * time.Second
	return NewTwitchClientWithTransport(transport)
}

// NewTwitchClientWithTransport supports an injected network transport without
// changing the provider endpoints or the redirect policy.
func NewTwitchClientWithTransport(transport http.RoundTripper) *TwitchClient {
	return &TwitchClient{http: &http.Client{
		Transport: transport,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}}
}

type twitchVideo struct {
	ID        string  `json:"id"`
	Title     string  `json:"title"`
	Text      string  `json:"description"`
	Seconds   float64 `json:"lengthSeconds"`
	Preview   string  `json:"previewThumbnailURL"`
	Published string  `json:"publishedAt"`
	Type      string  `json:"broadcastType"`
	Owner     struct {
		Name string `json:"displayName"`
	} `json:"owner"`
	Game struct {
		Name string `json:"name"`
	} `json:"game"`
}

type twitchReply struct {
	Video *twitchVideo `json:"video"`
	Token *struct {
		Value     string `json:"value"`
		Signature string `json:"signature"`
	} `json:"videoPlaybackAccessToken"`
}

func (c *TwitchClient) request(ctx context.Context, id string, resolve bool) (twitchReply, error) {
	var zero twitchReply
	number, ok := strings.CutPrefix(id, "twitch:")
	if !ok || !twitchID.MatchString(number) {
		return zero, ErrReplayLink
	}
	fields := videoFields
	if resolve {
		fields += playbackFields
	}
	body, err := json.Marshal(struct {
		Query     string            `json:"query"`
		Variables map[string]string `json:"variables"`
	}{
		Query:     "query Replay($id: ID!) {" + fields + "}",
		Variables: map[string]string{"id": number},
	})
	if err != nil {
		return zero, ErrSource
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, twitchGraphQL, bytes.NewReader(body))
	if err != nil {
		return zero, ErrSource
	}
	req.Header.Set("Client-ID", twitchClientID)
	req.Header.Set("Content-Type", "application/json")
	resp, err := c.http.Do(req)
	if err != nil {
		return zero, sourceError(ctx)
	}
	defer func() { _ = resp.Body.Close() }()
	if err := responseStatus(resp.StatusCode); err != nil {
		return zero, err
	}
	data, err := readBounded(resp.Body, 512<<10)
	if err != nil {
		return zero, sourceError(ctx)
	}
	var reply struct {
		Data   twitchReply
		Errors []struct {
			Message string
		}
	}
	if err := json.Unmarshal(data, &reply); err != nil {
		return zero, ErrSource
	}
	if len(reply.Errors) > 0 {
		for _, item := range reply.Errors {
			message := strings.ToLower(item.Message)
			if strings.Contains(message, "unauthorized") || strings.Contains(message, "entitlement") ||
				strings.Contains(message, "forbidden") {
				return zero, ErrRestricted
			}
		}
		return zero, ErrSource
	}
	if reply.Data.Video == nil {
		return zero, ErrUnavailable
	}
	if reply.Data.Video.ID != number {
		return zero, ErrSource
	}
	return reply.Data, nil
}

func (video *twitchVideo) details(id string) (Details, error) {
	if video.Seconds <= 0 {
		return Details{}, ErrUnavailable
	}
	title := video.Title
	if title == "" {
		title = "Replay Twitch"
	}
	channel := video.Owner.Name
	if channel == "" {
		channel = "Twitch"
	}
	preview := ""
	if thumb, ok := secureHTTPS(previewSize.Replace(video.Preview)); ok && twitchCDN(thumb.Hostname()) {
		if processedPreview.MatchString(thumb.Path) {
			if video.Type == "ARCHIVE" {
				return Details{}, ErrLive
			}
		} else {
			preview = thumb.String()
		}
	}
	published := ""
	if date, err := time.Parse(time.RFC3339, video.Published); err == nil {
		published = date.UTC().Format("2006-01-02")
	}
	return Details{
		ID: id, Title: boundedText(title, 1024), Description: boundedText(video.Text, 12000),
		Duration: video.Seconds, Channel: boundedText(channel, 128), Thumbnail: preview,
		PublishedAt: published, Genre: boundedText(video.Game.Name, 128), Tags: []string{},
	}, nil
}

func (c *TwitchClient) Details(ctx context.Context, id string) (Details, error) {
	reply, err := c.request(ctx, id, false)
	if err != nil {
		return Details{}, err
	}
	return reply.Video.details(id)
}

func (c *TwitchClient) Resolve(ctx context.Context, id string) (Source, error) {
	reply, err := c.request(ctx, id, true)
	if err != nil {
		return Source{}, err
	}
	details, err := reply.Video.details(id)
	if err != nil {
		return Source{}, err
	}
	if reply.Token == nil || reply.Token.Signature == "" || reply.Token.Value == "" {
		return Source{}, ErrRestricted
	}
	address := twitchUsher + reply.Video.ID + ".m3u8?" + url.Values{
		"sig": {reply.Token.Signature}, "token": {reply.Token.Value},
		"allow_source": {"true"}, "player": {"twitchweb"}, "platform": {"web"},
		"supported_codecs": {"h264"}, "playlist_include_framerate": {"true"},
	}.Encode()
	base, err := url.Parse(address)
	if err != nil {
		return Source{}, ErrSource
	}
	body, err := readRemote(ctx, c.http, base, 512<<10)
	if err != nil {
		return Source{}, err
	}
	best, err := selectPlaylist(base, body)
	if err != nil {
		return Source{}, err
	}
	return Source{details, best.bitrate, best.url, c.http}, nil
}

func boundedText(value string, maxRunes int) string {
	count := 0
	for i := range value {
		if count == maxRunes {
			return value[:i]
		}
		count++
	}
	return value
}

func secureHTTPS(raw string) (*url.URL, bool) {
	address, err := url.Parse(raw)
	if err != nil || address.Scheme != "https" || address.Hostname() == "" || address.User != nil ||
		(address.Port() != "" && address.Port() != "443") || address.Fragment != "" || address.Opaque != "" {
		return nil, false
	}
	return address, true
}

func twitchCDN(host string) bool {
	host = strings.ToLower(host)
	for _, domain := range []string{"ttvnw.net", "jtvnw.net", "twitch.tv", "cloudfront.net"} {
		if strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

func responseStatus(status int) error {
	switch status {
	case http.StatusOK:
		return nil
	case http.StatusUnauthorized, http.StatusForbidden:
		return ErrRestricted
	case http.StatusNotFound, http.StatusGone:
		return ErrUnavailable
	default:
		return fmt.Errorf("%w (HTTP %d)", ErrSource, status)
	}
}

func readRemote(ctx context.Context, client *http.Client, address *url.URL, limit int64) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address.String(), nil)
	if err != nil {
		return nil, ErrSource
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, sourceError(ctx)
	}
	defer func() { _ = resp.Body.Close() }()
	if err := responseStatus(resp.StatusCode); err != nil {
		return nil, err
	}
	body, err := readBounded(resp.Body, limit)
	if err != nil {
		return nil, sourceError(ctx)
	}
	return body, nil
}

func readBounded(body io.Reader, limit int64) ([]byte, error) {
	data, err := io.ReadAll(io.LimitReader(body, limit+1))
	if err != nil || len(data) > int(limit) {
		return nil, ErrSource
	}
	return data, nil
}

func sourceError(ctx context.Context) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	return ErrSource
}
