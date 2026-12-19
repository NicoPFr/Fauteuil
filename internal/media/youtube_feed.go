package media

import (
	"context"
	"net/url"
	"time"
)

type YouTubeUpload struct {
	ID          string
	PublishedAt time.Time
}

// RecentUploads fetches the first ten uploads of a channel. It leaves
// hydration to the caller so uploads across channels can share videos.list.
func (c *YouTubeClient) RecentUploads(ctx context.Context, playlist string) ([]YouTubeUpload, error) {
	if !youTubePlaylistID.MatchString(playlist) {
		return nil, ErrYouTubePlaylistID
	}
	if !c.configured() {
		return nil, ErrYouTubeCredentials
	}
	var result struct {
		Items []struct {
			ContentDetails struct{ VideoID, VideoPublishedAt string }
		}
	}
	query := url.Values{
		"playlistId": {playlist}, "part": {"contentDetails"}, "maxResults": {"10"},
		"fields": {"items(contentDetails(videoId,videoPublishedAt))"},
	}
	if err := c.get(ctx, youtubeAPI+"playlistItems", query, true, &result); err != nil {
		return nil, err
	}
	uploads := make([]YouTubeUpload, 0, len(result.Items))
	for _, item := range result.Items {
		details := item.ContentDetails
		if youTubeID := details.VideoID; youtubeID.MatchString(youTubeID) {
			published, _ := time.Parse(time.RFC3339, details.VideoPublishedAt)
			uploads = append(uploads, YouTubeUpload{youTubeID, published})
		}
	}
	return uploads, nil
}

func (c *YouTubeClient) PopularInFrance(ctx context.Context) ([]YouTubeVideo, error) {
	if !c.configured() {
		return nil, ErrYouTubeCredentials
	}
	var result struct{ Items []videoResource }
	query := url.Values{
		"part": {"snippet,contentDetails,status,statistics"}, "chart": {"mostPopular"},
		"regionCode": {"FR"}, "hl": {"fr"}, "maxResults": {"50"}, "fields": {videoFieldsAPI},
	}
	if err := c.get(ctx, youtubeVideos, query, true, &result); err != nil {
		return nil, err
	}
	items := make([]YouTubeVideo, 0, len(result.Items))
	for _, item := range result.Items {
		if youtubeID.MatchString(item.ID) && item.Snippet.Title != "" {
			items = append(items, item.public())
		}
	}
	return items, nil
}

// ChannelHandle resolves a creator's public handle to its immutable channel ID.
func (c *YouTubeClient) ChannelHandle(ctx context.Context, handle string) (YouTubeChannel, error) {
	if !c.configured() {
		return YouTubeChannel{}, ErrYouTubeCredentials
	}
	if len(handle) < 4 || len(handle) > 31 || handle[0] != '@' {
		return YouTubeChannel{}, ErrYouTubeChannelID
	}
	var result struct {
		Items []struct {
			ID             string
			Snippet        struct{ Title string }
			ContentDetails struct{ RelatedPlaylists struct{ Uploads string } }
		}
	}
	query := url.Values{
		"forHandle": {handle}, "part": {"snippet,contentDetails"},
		"fields": {"items(id,snippet/title,contentDetails/relatedPlaylists/uploads)"},
	}
	if err := c.get(ctx, youtubeAPI+"channels", query, true, &result); err != nil {
		return YouTubeChannel{}, err
	}
	if len(result.Items) != 1 {
		return YouTubeChannel{}, ErrYouTubeUnavailable
	}
	item := result.Items[0]
	if !youTubeChannelID.MatchString(item.ID) || !youTubePlaylistID.MatchString(item.ContentDetails.RelatedPlaylists.Uploads) {
		return YouTubeChannel{}, ErrYouTubeUnavailable
	}
	return YouTubeChannel{ID: item.ID, Title: boundedText(item.Snippet.Title, 1024),
		UploadsPlaylist: item.ContentDetails.RelatedPlaylists.Uploads}, nil
}
