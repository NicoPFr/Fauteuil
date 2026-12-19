package gateway

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/media"
)

const subscriptionFeedKey = "google_subscription_feed"
const subscriptionFeedSize = 48

type subscriptionChannel struct {
	ID    string `json:"id"`
	Title string `json:"title"`
}

type subscriptionFeed struct {
	Channels  []subscriptionChannel `json:"channels"`
	Items     []video               `json:"items"`
	Connected *bool                 `json:"connected,omitempty"`
	Notice    string                `json:"notice,omitempty"`
	ExpiresAt float64               `json:"expires_at,omitempty"`
}

type subscriptionSource interface {
	Subscriptions(context.Context, string) (media.YouTubeChannelPage, error)
	Channels(context.Context, []string) ([]media.YouTubeChannel, error)
	RecentUploads(context.Context, string) ([]media.YouTubeUpload, error)
	Videos(context.Context, []string) ([]media.YouTubeVideo, error)
}

func fromYouTube(entry media.YouTubeVideo) video {
	return video{ID: entry.ID, Title: entry.Title, Thumbnail: entry.Thumbnail, Description: entry.Description,
		Duration: entry.Duration, Channel: entry.Channel, ChannelID: entry.ChannelID, ViewCount: entry.ViewCount,
		PublishedAt: entry.PublishedAt, Genre: entry.Genre, Tags: entry.Tags}
}

func eligibleYouTubeVideo(v media.YouTubeVideo) bool {
	return youtubeID.MatchString(v.ID) && v.Duration > 180 && !shorts.MatchString(v.Title)
}

func (g *Gateway) cachedSubscriptionFeed(ctx context.Context) (subscriptionFeed, error) {
	feed := subscriptionFeed{Channels: []subscriptionChannel{}, Items: []video{}}
	var data string
	err := g.db.QueryRowContext(ctx, "select value from settings where key=?", subscriptionFeedKey).Scan(&data)
	if errors.Is(err, sql.ErrNoRows) {
		return feed, nil
	}
	if err != nil {
		return feed, err
	}
	var saved subscriptionFeed
	if json.Unmarshal([]byte(data), &saved) == nil {
		if saved.Channels != nil {
			feed.Channels = saved.Channels
		}
		if saved.Items != nil {
			feed.Items = saved.Items
		}
		feed.Notice, feed.ExpiresAt = saved.Notice, saved.ExpiresAt
	}
	return feed, nil
}

func (g *Gateway) googleSuggestions(r *http.Request) (any, error) {
	ctx, cancel := context.WithTimeout(r.Context(), 155*time.Second)
	defer cancel()
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	if r.URL.Query().Get("cached") == "1" {
		feed, err := g.cachedSubscriptionFeed(ctx)
		if err != nil {
			return nil, err
		}
		return g.annotateSubscriptionFeed(ctx, profile, feed)
	}
	select {
	case g.feedRefresh <- struct{}{}:
		defer func() { <-g.feedRefresh }()
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	feed, err := g.refreshSubscriptionFeed(ctx, r.URL.Query().Get("refresh") == "1")
	if err != nil {
		return nil, err
	}
	return g.annotateSubscriptionFeed(ctx, profile, feed)
}

func (g *Gateway) annotateSubscriptionFeed(ctx context.Context, profile string, feed subscriptionFeed) (subscriptionFeed, error) {
	if len(feed.Items) == 0 {
		return feed, nil
	}
	state, err := g.profileState(ctx, profile)
	if err != nil {
		return feed, err
	}
	for i := range feed.Items {
		state.attach(&feed.Items[i])
	}
	return feed, nil
}

func (g *Gateway) refreshSubscriptionFeed(ctx context.Context, force bool) (subscriptionFeed, error) {
	auth := g.google
	token, tokenErr := g.googleAccessToken(ctx, "")
	auth.mu.Lock()
	revision, current := auth.revision, auth.access == token
	cached, err := g.cachedSubscriptionFeed(ctx)
	auth.mu.Unlock()
	if err != nil {
		return cached, err
	}
	connected := token != "" && current
	cached.Connected = &connected
	if !connected {
		cached.Notice = "Connecte ton compte Google pour retrouver tes abonnements."
		if tokenErr != nil && !errors.Is(tokenErr, errGoogleRejected) {
			cached.Notice = "Impossible d’actualiser les abonnements YouTube pour le moment."
		}
		return cached, nil
	}
	if !force && cached.ExpiresAt > epoch(time.Now()) {
		return cached, nil
	}
	fresh, records, err := collectSubscriptions(ctx, media.NewYouTubeAuthorizedClient("", token), cached)
	var apiError *media.YouTubeAPIError
	if errors.As(err, &apiError) && apiError.Status == http.StatusUnauthorized {
		newToken, refreshErr := g.googleAccessToken(ctx, token)
		if refreshErr == nil && newToken != "" {
			fresh, records, err = collectSubscriptions(ctx, media.NewYouTubeAuthorizedClient("", newToken), cached)
		}
	}

	auth.mu.Lock()
	defer auth.mu.Unlock()
	if revision != auth.revision {
		return g.cachedSubscriptionFeed(ctx)
	}
	if err != nil {
		cached.Notice = "Impossible d’actualiser les abonnements YouTube pour le moment."
		switch {
		case errors.Is(err, media.ErrYouTubeQuota):
			cached.Notice = "Le quota quotidien de YouTube est atteint. Les derniers abonnements chargés restent disponibles."
		case errors.As(err, &apiError) && (apiError.Status == http.StatusUnauthorized || apiError.Reason == "insufficientPermissions"):
			connected = false
			cached.Notice = "Reconnecte ton compte Google pour retrouver tes abonnements."
		}
		return cached, nil
	}
	if err := g.saveSubscriptionFeed(ctx, fresh, records); err != nil {
		return cached, err
	}
	fresh.Connected = &connected
	return fresh, nil
}

func subscribedChannels(ctx context.Context, source subscriptionSource) ([]subscriptionChannel, error) {
	channels := []subscriptionChannel{}
	known := make(map[string]bool)
	pages := make(map[string]bool)
	for page := ""; !pages[page]; {
		pages[page] = true
		result, err := source.Subscriptions(ctx, page)
		if err != nil {
			return nil, err
		}
		for _, channel := range result.Items {
			if !known[channel.ID] {
				title := strings.TrimSpace(channel.Title)
				if title == "" {
					title = "Abonnement"
				}
				channels = append(channels, subscriptionChannel{channel.ID, title})
				known[channel.ID] = true
			}
		}
		page = result.NextPageToken
		if page == "" {
			return channels, nil
		}
	}
	return nil, media.ErrYouTubeUnavailable
}

func recentSubscriptionUploads(ctx context.Context, source subscriptionSource, channels []media.YouTubeChannel) ([]media.YouTubeUpload, bool, error) {
	type response struct {
		uploads []media.YouTubeUpload
		err     error
	}
	jobs := make(chan int, len(channels))
	responses := make([]response, len(channels))
	for i := range channels {
		if channels[i].UploadsPlaylist != "" {
			jobs <- i
		}
	}
	close(jobs)
	var workers sync.WaitGroup
	for range min(len(jobs), 8) {
		workers.Go(func() {
			for i := range jobs {
				responses[i].uploads, responses[i].err = source.RecentUploads(ctx, channels[i].UploadsPlaylist)
			}
		})
	}
	workers.Wait()
	var uploads []media.YouTubeUpload
	partial := false
	for _, response := range responses {
		if errors.Is(response.err, media.ErrYouTubeAuthorization) || errors.Is(response.err, media.ErrYouTubeQuota) {
			return nil, false, response.err
		}
		partial = partial || response.err != nil
		uploads = append(uploads, response.uploads...)
	}
	slices.SortFunc(uploads, func(a, b media.YouTubeUpload) int {
		if a.PublishedAt.Equal(b.PublishedAt) {
			return strings.Compare(a.ID, b.ID)
		}
		return b.PublishedAt.Compare(a.PublishedAt)
	})
	return uploads, partial, ctx.Err()
}

func collectSubscriptions(ctx context.Context, source subscriptionSource, cached subscriptionFeed) (subscriptionFeed, []media.YouTubeVideo, error) {
	channels, err := subscribedChannels(ctx, source)
	if err != nil {
		return cached, nil, err
	}
	ids := make([]string, 0, min(len(channels), 100))
	for _, channel := range channels[:min(len(channels), 100)] {
		ids = append(ids, channel.ID)
	}
	resolved, err := source.Channels(ctx, ids)
	if err != nil {
		return cached, nil, err
	}
	uploads, partial, err := recentSubscriptionUploads(ctx, source, resolved)
	if err != nil {
		return cached, nil, err
	}
	ids = ids[:0]
	known := make(map[string]bool)
	for _, upload := range uploads {
		if !known[upload.ID] {
			ids = append(ids, upload.ID)
			known[upload.ID] = true
		}
	}
	feed := subscriptionFeed{Channels: channels, Items: []video{}}
	var records []media.YouTubeVideo
	for batch := range slices.Chunk(ids, 50) {
		items, err := source.Videos(ctx, batch)
		if err != nil {
			if errors.Is(err, media.ErrYouTubeAuthorization) || errors.Is(err, media.ErrYouTubeQuota) {
				return cached, nil, err
			}
			partial = true
			break
		}
		for _, item := range items {
			if eligibleYouTubeVideo(item) {
				records = append(records, item)
				feed.Items = append(feed.Items, fromYouTube(item))
			}
			if len(feed.Items) == subscriptionFeedSize {
				break
			}
		}
		if len(feed.Items) == subscriptionFeedSize {
			break
		}
	}
	ttl := 20 * time.Minute
	if partial {
		ttl = 2 * time.Minute
		feed.Notice = "Certaines chaînes n’ont pas pu être actualisées."
		feed.Items = restoreSubscriptionItems(feed, cached)
	}
	feed.ExpiresAt = epoch(time.Now().Add(ttl))
	return feed, records, nil
}

func restoreSubscriptionItems(feed, cached subscriptionFeed) []video {
	channels := make(map[string]bool, len(feed.Channels))
	seen := make(map[string]bool, len(feed.Items))
	for _, channel := range feed.Channels {
		channels[channel.ID] = true
	}
	for _, v := range feed.Items {
		seen[v.ID] = true
	}
	for _, v := range cached.Items {
		if len(feed.Items) == subscriptionFeedSize {
			break
		}
		if channels[v.ChannelID] && !seen[v.ID] {
			feed.Items = append(feed.Items, v)
			seen[v.ID] = true
		}
	}
	return feed.Items
}

func (g *Gateway) saveSubscriptionFeed(ctx context.Context, feed subscriptionFeed, records []media.YouTubeVideo) error {
	data, err := json.Marshal(feed)
	if err != nil {
		return err
	}
	return withWrite(ctx, g.db, func(tx *sql.Tx) error {
		now := epoch(time.Now())
		for _, v := range records {
			if err := storeYouTubeVideo(ctx, tx, v, now); err != nil {
				return err
			}
		}
		_, err := tx.ExecContext(ctx, "insert or replace into settings values(?,?)", subscriptionFeedKey, string(data))
		return err
	})
}

func (g *Gateway) googleTrending(r *http.Request) (any, error) {
	ctx, cancel := context.WithTimeout(r.Context(), 25*time.Second)
	defer cancel()
	items := []video{}
	client, err := g.youtubeCatalogueClient(ctx)
	if err != nil {
		return reply{"items": items}, nil
	}
	records, err := client.PopularInFrance(ctx)
	if err != nil {
		return reply{"items": items}, nil
	}
	profile, err := activeProfile(ctx, g.db)
	if err != nil {
		return nil, err
	}
	state, err := g.profileState(ctx, profile)
	if err != nil {
		return nil, err
	}
	err = withWrite(ctx, g.db, func(tx *sql.Tx) error {
		now := epoch(time.Now())
		for _, entry := range records {
			if eligibleYouTubeVideo(entry) {
				if err := storeYouTubeVideo(ctx, tx, entry, now); err != nil {
					return err
				}
				v := fromYouTube(entry)
				state.attach(&v)
				items = append(items, v)
			}
		}
		return nil
	})
	return reply{"items": items}, err
}
