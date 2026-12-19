package media

import (
	"context"
	"errors"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const videoFieldsAPI = "items(id,snippet(title,description,localized,channelId,channelTitle,publishedAt,thumbnails,tags,categoryId,liveBroadcastContent),contentDetails(duration,dimension,definition,caption),status(embeddable,license),statistics(viewCount))"

var (
	ErrYouTubePlaylistID = errors.New("identifiant de playlist YouTube invalide")
	ErrYouTubeChannelID  = errors.New("identifiant de chaîne YouTube invalide")
	ErrYouTubeQuery      = errors.New("recherche YouTube invalide")
	youTubePlaylistID    = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)
	youTubeChannelID     = regexp.MustCompile(`^UC[A-Za-z0-9_-]{22}$`)
)

// YouTubeVideo describes catalogue and publication attributes of a video.
// Definition and dimension are labels from contentDetails, not video streams.
type YouTubeVideo struct {
	Details
	ChannelID  string `json:"channel_id"`
	CategoryID string `json:"category_id"`
	LiveStatus string `json:"live_status"`
	Definition string `json:"definition"`
	Dimension  string `json:"dimension"`
	Captions   bool   `json:"captions"`
	Embeddable bool   `json:"embeddable"`
	License    string `json:"license"`
	ViewCount  *int64 `json:"view_count,omitempty"`
	Position   *int   `json:"position,omitempty"`
}

type YouTubeVideoPage struct {
	Items         []YouTubeVideo
	NextPageToken string
}

type YouTubePlaylist struct {
	ID          string
	Title       string
	Description string
	ChannelID   string
	Channel     string
	Thumbnail   string
	Count       int
}

type YouTubePlaylistPage struct {
	Items         []YouTubePlaylist
	NextPageToken string
}

type YouTubeChannel struct {
	ID              string
	Title           string
	Thumbnail       string
	UploadsPlaylist string
}

type YouTubeChannelPage struct {
	Items         []YouTubeChannel
	NextPageToken string
}

type playlistResource struct {
	ID      string
	Snippet struct {
		Title, ChannelTitle, ChannelID, Description string
		Thumbnails                                  map[string]thumbnailResource
	}
	ContentDetails struct{ ItemCount int }
}

type videoResource struct {
	ID      string
	Snippet struct {
		Title, ChannelTitle, ChannelID, Description, PublishedAt, CategoryID, LiveBroadcastContent string
		Thumbnails                                                                                 map[string]thumbnailResource
		Tags                                                                                       []string
		Localized                                                                                  struct{ Title, Description string }
	}
	ContentDetails struct{ Duration, Definition, Dimension, Caption string }
	Status         struct {
		Embeddable bool
		License    string
	}
	Statistics struct{ ViewCount string }
}

type thumbnailResource struct{ URL string }

func bestYouTubeThumbnail(variants map[string]thumbnailResource) string {
	for _, label := range []string{"maxres", "standard", "high", "medium", "default"} {
		if thumbnail := youtubeThumbnail(variants[label].URL); thumbnail != "" {
			return thumbnail
		}
	}
	return ""
}

func (item videoResource) public() YouTubeVideo {
	s := item.Snippet
	title, description := s.Title, s.Description
	if s.Localized.Title != "" {
		title, description = s.Localized.Title, s.Localized.Description
	}
	published := ""
	if date, err := time.Parse(time.RFC3339, s.PublishedAt); err == nil {
		published = date.UTC().Format("2006-01-02")
	}
	tagCount := min(len(s.Tags), 50)
	tags := make([]string, 0, tagCount)
	for _, tag := range s.Tags[:tagCount] {
		tags = append(tags, boundedText(tag, 128))
	}
	content := item.ContentDetails
	var views *int64
	if count, err := strconv.ParseInt(item.Statistics.ViewCount, 10, 64); err == nil && count >= 0 {
		views = &count
	}
	return YouTubeVideo{
		ViewCount: views,
		Details: Details{
			ID: item.ID, Title: boundedText(title, 1024), Channel: boundedText(s.ChannelTitle, 128),
			Description: boundedText(description, 12000), Duration: youtubeDuration(content.Duration),
			Thumbnail: bestYouTubeThumbnail(s.Thumbnails), PublishedAt: published, Tags: tags,
		},
		ChannelID: s.ChannelID, CategoryID: s.CategoryID, LiveStatus: s.LiveBroadcastContent,
		Definition: content.Definition, Dimension: content.Dimension, Captions: content.Caption == "true",
		Embeddable: item.Status.Embeddable, License: item.Status.License,
	}
}

func (item playlistResource) public() YouTubePlaylist {
	s := item.Snippet
	return YouTubePlaylist{
		ID: item.ID, Title: boundedText(s.Title, 1024), Description: boundedText(s.Description, 12000),
		ChannelID: s.ChannelID, Channel: boundedText(s.ChannelTitle, 128),
		Thumbnail: bestYouTubeThumbnail(s.Thumbnails), Count: item.ContentDetails.ItemCount,
	}
}

// Videos returns records in the requested order, omitting unavailable IDs.
// Requests cover at most 50 unique IDs each, as required by videos.list.
func (c *YouTubeClient) Videos(ctx context.Context, ids []string) ([]YouTubeVideo, error) {
	if len(ids) == 0 {
		return []YouTubeVideo{}, nil
	}
	if !c.configured() {
		return nil, ErrYouTubeCredentials
	}
	for _, id := range ids {
		if !youtubeID.MatchString(id) {
			return nil, ErrYouTubeID
		}
	}
	return c.videoBatch(ctx, ids)
}

func (c *YouTubeClient) videoBatch(ctx context.Context, ids []string) ([]YouTubeVideo, error) {
	unique := uniqueIDs(ids)
	records := make(map[string]YouTubeVideo, len(unique))
	for chunk := range slices.Chunk(unique, 50) {
		var page struct{ Items []videoResource }
		query := url.Values{
			"id": {strings.Join(chunk, ",")}, "part": {"snippet,contentDetails,status,statistics"},
			"hl": {"fr"}, "fields": {videoFieldsAPI},
		}
		if err := c.get(ctx, youtubeVideos, query, true, &page); err != nil {
			return nil, err
		}
		for _, record := range page.Items {
			if record.Snippet.Title != "" && slices.Contains(chunk, record.ID) {
				records[record.ID] = record.public()
			}
		}
	}
	result := make([]YouTubeVideo, 0, len(ids))
	for _, id := range ids {
		if record, available := records[id]; available {
			result = append(result, record)
		}
	}
	return result, nil
}

func uniqueIDs(values []string) []string {
	seen := make(map[string]bool, len(values))
	ids := make([]string, 0, len(values))
	for _, value := range values {
		if !seen[value] {
			seen[value] = true
			ids = append(ids, value)
		}
	}
	return ids
}

func pageQuery(pageToken string) url.Values {
	query := url.Values{"maxResults": {"50"}}
	if pageToken != "" {
		query.Set("pageToken", pageToken)
	}
	return query
}

// Search preserves the official relevance order while hydrating video duration
// and publication metadata in a single videos.list call per result page.
func (c *YouTubeClient) Search(ctx context.Context, term, pageToken string) (YouTubeVideoPage, error) {
	return c.search(ctx, term, pageToken, "")
}

func (c *YouTubeClient) SearchChannel(ctx context.Context, channel, term string) ([]YouTubeVideo, error) {
	if !youTubeChannelID.MatchString(channel) {
		return nil, ErrYouTubeChannelID
	}
	page, err := c.search(ctx, term, "", channel)
	return page.Items, err
}

func (c *YouTubeClient) search(ctx context.Context, term, pageToken, channel string) (YouTubeVideoPage, error) {
	term = strings.TrimSpace(term)
	if term == "" || len(term) > 4000 {
		return YouTubeVideoPage{}, ErrYouTubeQuery
	}
	if !c.configured() {
		return YouTubeVideoPage{}, ErrYouTubeCredentials
	}
	var result struct {
		NextPageToken string
		Items         []struct{ ID struct{ VideoID string } }
	}
	query := pageQuery(pageToken)
	query.Set("part", "snippet")
	query.Set("fields", "nextPageToken,items(id/videoId)")
	query.Set("type", "video")
	query.Set("q", term)
	query.Set("relevanceLanguage", "fr")
	if channel != "" {
		query.Set("channelId", channel)
	}
	if err := c.get(ctx, youtubeAPI+"search", query, true, &result); err != nil {
		return YouTubeVideoPage{}, err
	}
	ids := make([]string, 0, len(result.Items))
	for _, item := range result.Items {
		if youtubeID.MatchString(item.ID.VideoID) {
			ids = append(ids, item.ID.VideoID)
		}
	}
	videos, err := c.Videos(ctx, uniqueIDs(ids))
	return YouTubeVideoPage{videos, result.NextPageToken}, err
}

func (c *YouTubeClient) Playlist(ctx context.Context, id string) (YouTubePlaylist, error) {
	if !youTubePlaylistID.MatchString(id) {
		return YouTubePlaylist{}, ErrYouTubePlaylistID
	}
	if !c.configured() {
		return YouTubePlaylist{}, ErrYouTubeCredentials
	}
	var page struct{ Items []playlistResource }
	query := url.Values{"id": {id}, "part": {"snippet,contentDetails"}}
	if err := c.get(ctx, youtubeAPI+"playlists", query, true, &page); err != nil {
		return YouTubePlaylist{}, err
	}
	if len(page.Items) != 1 || page.Items[0].ID != id {
		return YouTubePlaylist{}, ErrYouTubeUnavailable
	}
	return page.Items[0].public(), nil
}

// PlaylistVideos preserves repeated IDs and authoritative positions, including
// gaps left by deleted or unavailable items.
func (c *YouTubeClient) PlaylistVideos(ctx context.Context, id, pageToken string) (YouTubeVideoPage, error) {
	if !youTubePlaylistID.MatchString(id) {
		return YouTubeVideoPage{}, ErrYouTubePlaylistID
	}
	if !c.configured() {
		return YouTubeVideoPage{}, ErrYouTubeCredentials
	}
	var result struct {
		NextPageToken string
		Items         []struct {
			Snippet struct {
				Position   *int
				ResourceID struct{ VideoID string }
			}
		}
	}
	query := pageQuery(pageToken)
	query.Set("part", "snippet")
	query.Set("fields", "nextPageToken,items(snippet(position,resourceId/videoId))")
	query.Set("playlistId", id)
	if err := c.get(ctx, youtubeAPI+"playlistItems", query, true, &result); err != nil {
		return YouTubeVideoPage{}, err
	}
	ids := make([]string, 0, len(result.Items))
	for _, item := range result.Items {
		if youtubeID.MatchString(item.Snippet.ResourceID.VideoID) {
			ids = append(ids, item.Snippet.ResourceID.VideoID)
		}
	}
	videos, err := c.Videos(ctx, uniqueIDs(ids))
	if err != nil {
		return YouTubeVideoPage{}, err
	}
	byID := make(map[string]YouTubeVideo, len(videos))
	for _, video := range videos {
		byID[video.ID] = video
	}
	page := YouTubeVideoPage{Items: make([]YouTubeVideo, 0, len(result.Items)), NextPageToken: result.NextPageToken}
	for _, item := range result.Items {
		if video, available := byID[item.Snippet.ResourceID.VideoID]; available {
			video.Position = item.Snippet.Position
			page.Items = append(page.Items, video)
		}
	}
	return page, nil
}

func (c *YouTubeClient) AccountPlaylists(ctx context.Context, pageToken string) (YouTubePlaylistPage, error) {
	if c.token == "" {
		return YouTubePlaylistPage{}, ErrYouTubeCredentials
	}
	var result struct {
		NextPageToken string
		Items         []playlistResource
	}
	query := pageQuery(pageToken)
	query.Set("part", "snippet,contentDetails")
	query.Set("mine", "true")
	if err := c.get(ctx, youtubeAPI+"playlists", query, true, &result); err != nil {
		return YouTubePlaylistPage{}, err
	}
	page := YouTubePlaylistPage{Items: make([]YouTubePlaylist, 0, len(result.Items)), NextPageToken: result.NextPageToken}
	for _, item := range result.Items {
		if youTubePlaylistID.MatchString(item.ID) {
			page.Items = append(page.Items, item.public())
		}
	}
	return page, nil
}

func (c *YouTubeClient) Subscriptions(ctx context.Context, pageToken string) (YouTubeChannelPage, error) {
	if c.token == "" {
		return YouTubeChannelPage{}, ErrYouTubeCredentials
	}
	var result struct {
		NextPageToken string
		Items         []struct {
			Snippet struct {
				Title      string
				Thumbnails map[string]thumbnailResource
				ResourceID struct{ ChannelID string }
			}
		}
	}
	query := pageQuery(pageToken)
	query.Set("part", "snippet")
	query.Set("fields", "nextPageToken,items(snippet(title,thumbnails,resourceId/channelId))")
	query.Set("order", "relevance")
	query.Set("mine", "true")
	if err := c.get(ctx, youtubeAPI+"subscriptions", query, true, &result); err != nil {
		return YouTubeChannelPage{}, err
	}
	page := YouTubeChannelPage{Items: make([]YouTubeChannel, 0, len(result.Items)), NextPageToken: result.NextPageToken}
	for _, item := range result.Items {
		s := item.Snippet
		if youTubeChannelID.MatchString(s.ResourceID.ChannelID) {
			page.Items = append(page.Items, YouTubeChannel{
				ID: s.ResourceID.ChannelID, Title: boundedText(s.Title, 1024),
				Thumbnail: bestYouTubeThumbnail(s.Thumbnails),
			})
		}
	}
	return page, nil
}

// Channels resolves official uploads playlists, which can be hydrated with
// PlaylistVideos without repeatedly performing a high-quota search.
func (c *YouTubeClient) Channels(ctx context.Context, ids []string) ([]YouTubeChannel, error) {
	if len(ids) == 0 {
		return []YouTubeChannel{}, nil
	}
	if !c.configured() {
		return nil, ErrYouTubeCredentials
	}
	for _, id := range ids {
		if !youTubeChannelID.MatchString(id) {
			return nil, ErrYouTubeChannelID
		}
	}
	records := make(map[string]YouTubeChannel, len(ids))
	for chunk := range slices.Chunk(uniqueIDs(ids), 50) {
		var result struct {
			Items []struct {
				ID      string
				Snippet struct {
					Title      string
					Thumbnails map[string]thumbnailResource
				}
				ContentDetails struct{ RelatedPlaylists struct{ Uploads string } }
			}
		}
		query := url.Values{
			"id": {strings.Join(chunk, ",")}, "part": {"snippet,contentDetails"},
			"fields": {"items(id,snippet(title,thumbnails),contentDetails/relatedPlaylists/uploads)"},
		}
		if err := c.get(ctx, youtubeAPI+"channels", query, true, &result); err != nil {
			return nil, err
		}
		for _, item := range result.Items {
			if slices.Contains(chunk, item.ID) {
				uploads := item.ContentDetails.RelatedPlaylists.Uploads
				if !youTubePlaylistID.MatchString(uploads) {
					uploads = ""
				}
				records[item.ID] = YouTubeChannel{
					ID: item.ID, Title: boundedText(item.Snippet.Title, 1024),
					Thumbnail: bestYouTubeThumbnail(item.Snippet.Thumbnails), UploadsPlaylist: uploads,
				}
			}
		}
	}
	channels := make([]YouTubeChannel, 0, len(ids))
	for _, id := range ids {
		if channel, available := records[id]; available {
			channels = append(channels, channel)
		}
	}
	return channels, nil
}
