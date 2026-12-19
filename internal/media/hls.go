package media

import (
	"bufio"
	"bytes"
	"math"
	"net/url"
	"strconv"
	"strings"
)

type rendition struct {
	url     *url.URL
	bitrate int64
}

func selectPlaylist(base *url.URL, body []byte) (rendition, error) {
	scanner := bufio.NewScanner(bytes.NewReader(body))
	if !scanner.Scan() || strings.TrimSpace(scanner.Text()) != "#EXTM3U" {
		return rendition{}, ErrUnsupported
	}
	var best rendition
	var bandwidth int64
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if tag, ok := strings.CutPrefix(line, "#EXT-X-STREAM-INF:"); ok {
			bandwidth = compatibleBitrate(attributes(tag))
			continue
		}
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if bandwidth > best.bitrate {
			next := resolveHTTPS(base, line)
			if next != nil && twitchCDN(next.Hostname()) {
				best = rendition{next, bandwidth}
			}
		}
		bandwidth = 0
	}
	if scanner.Err() != nil || best.url == nil {
		return rendition{}, ErrUnsupported
	}
	return best, nil
}

func compatibleBitrate(fields map[string]string) int64 {
	var video, audio bool
	for _, codec := range strings.Split(fields["CODECS"], ",") {
		switch {
		case strings.HasPrefix(codec, "avc1."):
			video = true
		case strings.HasPrefix(codec, "mp4a."):
			audio = true
		}
	}
	bandwidth, err := strconv.ParseInt(fields["BANDWIDTH"], 10, 64)
	if !video || !audio || err != nil || bandwidth <= 0 {
		return 0
	}
	return bandwidth
}

// HLS attribute values can be quoted and contain commas, as with CODECS.
func attributes(input string) map[string]string {
	parsed := make(map[string]string)
	for input != "" {
		key, value, ok := strings.Cut(input, "=")
		if !ok || key == "" || strings.ContainsRune(key, ',') {
			return nil
		}
		tail := ""
		if inner, quoted := strings.CutPrefix(value, `"`); quoted {
			value, tail, ok = strings.Cut(inner, `"`)
			if !ok {
				return nil
			}
			if tail != "" {
				tail, ok = strings.CutPrefix(tail, ",")
				if !ok {
					return nil
				}
			}
		} else {
			value, tail, _ = strings.Cut(value, ",")
		}
		if _, repeated := parsed[key]; repeated {
			return nil
		}
		parsed[key] = value
		input = tail
	}
	return parsed
}

func resolveHTTPS(base *url.URL, raw string) *url.URL {
	reference, err := url.Parse(raw)
	if err != nil {
		return nil
	}
	result, ok := secureHTTPS(base.ResolveReference(reference).String())
	if !ok {
		return nil
	}
	return result
}

type segment struct {
	url           *url.URL
	seconds       float64
	discontinuity bool
}

type mediaPlaylist struct {
	segments []segment
	sequence uint64
	seconds  float64
	target   int
}

func parseMediaPlaylist(base *url.URL, body []byte) (mediaPlaylist, error) {
	scanner := bufio.NewScanner(bytes.NewReader(body))
	if !scanner.Scan() || strings.TrimSpace(scanner.Text()) != "#EXTM3U" {
		return mediaPlaylist{}, ErrUnsupported
	}
	var (
		playlist mediaPlaylist
		current  segment
		end      bool
	)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		kind, value, _ := strings.Cut(line, ":")
		switch kind {
		case "#EXTINF":
			if current.seconds > 0 {
				return mediaPlaylist{}, ErrUnsupported
			}
			duration, _, _ := strings.Cut(value, ",")
			seconds, err := strconv.ParseFloat(duration, 64)
			if err != nil || math.IsNaN(seconds) || math.IsInf(seconds, 0) || seconds <= 0 || seconds > 3600 {
				return mediaPlaylist{}, ErrUnsupported
			}
			current.seconds = seconds
		case "#EXT-X-MEDIA-SEQUENCE":
			sequence, err := strconv.ParseUint(value, 10, 64)
			if err != nil || len(playlist.segments) > 0 {
				return mediaPlaylist{}, ErrUnsupported
			}
			playlist.sequence = sequence
		case "#EXT-X-KEY":
			if attributes(value)["METHOD"] != "NONE" {
				return mediaPlaylist{}, ErrRestricted
			}
		case "#EXT-X-BYTERANGE", "#EXT-X-MAP", "#EXT-X-GAP", "#EXT-X-PART", "#EXT-X-SKIP",
			"#EXT-X-STREAM-INF", "#EXT-X-DEFINE":
			return mediaPlaylist{}, ErrUnsupported
		case "#EXT-X-DISCONTINUITY":
			current.discontinuity = true
		case "#EXT-X-ENDLIST":
			end = true
		default:
			if line == "" || strings.HasPrefix(line, "#") {
				continue
			}
			next := resolveHTTPS(base, line)
			if current.seconds <= 0 || end || next == nil || !strings.EqualFold(next.Hostname(), base.Hostname()) {
				return mediaPlaylist{}, ErrUnsupported
			}
			current.url = next
			playlist.segments = append(playlist.segments, current)
			playlist.seconds += current.seconds
			playlist.target = max(playlist.target, int(math.Ceil(current.seconds)))
			current = segment{}
		}
	}
	if scanner.Err() != nil || len(playlist.segments) == 0 || current.seconds > 0 {
		return mediaPlaylist{}, ErrUnsupported
	}
	if !end {
		return mediaPlaylist{}, ErrLive
	}
	return playlist, nil
}
