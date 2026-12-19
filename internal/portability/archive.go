package portability

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/url"
	"path"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"golang.org/x/text/unicode/norm"
)

const (
	maxArchiveParts  = 24
	maxExpandedBytes = 128 << 20
)

// ErrArchive identifies an unsupported, corrupt, or oversized activity export.
var ErrArchive = errors.New("archive d’activité YouTube illisible")

var (
	activityName = regexp.MustCompile(`watch|histor|activit`)
	watchTitle   = regexp.MustCompile(`^(?:watched|viewed|(?:vous avez |a )?regarde|(?:vous avez )?visionne|vista|visto|angesehen|assistiu)\b`)
	videoID      = regexp.MustCompile(`^[A-Za-z0-9_-]{11}$`)
)

func archiveError(reason string) error { return fmt.Errorf("%w: %s", ErrArchive, reason) }

// ReadArchives reads a complete Portability job without writing files. Its
// caller supplies the bounded storage download and owns transport errors.
func ReadArchives(ctx context.Context, urls []string, download func(context.Context, string) ([]byte, error), now time.Time) (map[string]float64, error) {
	if len(urls) < 1 || len(urls) > maxArchiveParts || download == nil {
		return nil, archiveError("nombre de parties invalide")
	}
	cutoff := now.Add(24 * time.Hour)
	remaining := uint64(maxExpandedBytes)
	found := make(map[string]float64)
	recognized := false
	for _, address := range urls {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if strings.TrimSpace(address) == "" {
			return nil, archiveError("lien d’archive manquant")
		}
		data, err := download(ctx, address)
		if err != nil {
			return nil, err
		}
		if len(data) > maxDownloadBytes {
			return nil, archiveError("partie compressée trop volumineuse")
		}
		parsed, err := readArchive(ctx, data, &remaining, cutoff, found)
		if err != nil {
			return nil, err
		}
		recognized = recognized || parsed
	}
	if !recognized {
		return nil, archiveError("aucun fichier d’activité YouTube reconnu")
	}
	return found, nil
}

type activityMember struct {
	file      *zip.File
	json      bool
	dedicated bool
}

func archiveMembers(reader *zip.Reader) ([]activityMember, error) {
	members := make([]activityMember, 0)
	hasJSON := false
	for _, member := range reader.File {
		name := strings.TrimSuffix(member.Name, "/")
		if !fs.ValidPath(name) || name == "." || strings.ContainsAny(name, "\\\x00") {
			return nil, archiveError("chemin ZIP invalide")
		}
		suffix := strings.ToLower(path.Ext(name))
		if member.FileInfo().IsDir() || (suffix != ".html" && suffix != ".json") {
			continue
		}
		stem := strings.TrimSuffix(strings.ToLower(path.Base(name)), suffix)
		parent := strings.ToLower(path.Dir(name))
		if !activityName.MatchString(stem) && !strings.Contains(parent, "youtube") {
			continue
		}
		if !member.Mode().IsRegular() {
			return nil, archiveError("fichier d’activité invalide")
		}
		memberType := activityMember{member, suffix == ".json", strings.Contains(stem, "watch-history") || strings.Contains(stem, "regard")}
		members = append(members, memberType)
		hasJSON = hasJSON || memberType.json
	}
	if !hasJSON {
		return members, nil
	}
	jsonMembers := members[:0]
	for _, member := range members {
		if member.json {
			jsonMembers = append(jsonMembers, member)
		}
	}
	return jsonMembers, nil
}

func readArchive(ctx context.Context, data []byte, remaining *uint64, cutoff time.Time, found map[string]float64) (bool, error) {
	reader, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return false, archiveError("ZIP invalide")
	}
	members, err := archiveMembers(reader)
	if err != nil {
		return false, err
	}
	for _, member := range members {
		if member.file.UncompressedSize64 > *remaining {
			return false, archiveError("données décompressées trop volumineuses")
		}
		if err := readMember(ctx, member, cutoff, found); err != nil {
			return false, err
		}
		*remaining -= member.file.UncompressedSize64
	}
	return len(members) > 0, nil
}

type contextReader struct {
	ctx context.Context
	io.Reader
}

func (r contextReader) Read(data []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.Reader.Read(data)
}

func readMember(ctx context.Context, member activityMember, cutoff time.Time, found map[string]float64) error {
	file, err := member.file.Open()
	if err != nil {
		return archiveError("membre ZIP illisible")
	}
	defer func() { _ = file.Close() }()
	size := int64(member.file.UncompressedSize64)
	bounded := &io.LimitedReader{R: contextReader{ctx, file}, N: size + 1}
	buffer := bufio.NewReader(bounded)
	if prefix, _ := buffer.Peek(3); bytes.Equal(prefix, []byte{0xef, 0xbb, 0xbf}) {
		_, _ = buffer.Discard(3)
	}
	if member.json {
		err = readJSONEvents(buffer, member.dedicated, cutoff, found)
	} else {
		err = readHTMLEvents(buffer, cutoff, found)
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		return err
	}
	if bounded.N != 1 {
		return archiveError("taille décompressée incohérente")
	}
	return nil
}

func readJSONEvents(source io.Reader, dedicated bool, cutoff time.Time, found map[string]float64) error {
	decoder := json.NewDecoder(source)
	if token, err := decoder.Token(); err != nil || token != json.Delim('[') {
		return archiveError("liste JSON d’activité attendue")
	}
	for decoder.More() {
		var raw json.RawMessage
		if err := decoder.Decode(&raw); err != nil || !utf8.Valid(raw) {
			return archiveError("entrée JSON d’activité illisible")
		}
		var entry struct {
			Title    string
			TitleURL string `json:"titleUrl"`
			Time     string
			Details  json.RawMessage
		}
		if err := json.Unmarshal(raw, &entry); err != nil || (!dedicated && !watchedTitle(entry.Title)) {
			continue
		}
		var details []struct{ Name string }
		_ = json.Unmarshal(entry.Details, &details)
		ads := false
		for _, detail := range details {
			if containsAds(detail.Name) {
				ads = true
				break
			}
		}
		if !ads {
			recordWatch(found, watchID(entry.TitleURL), archiveTime(entry.Time), cutoff)
		}
	}
	if token, err := decoder.Token(); err != nil || token != json.Delim(']') {
		return archiveError("liste JSON d’activité tronquée")
	}
	if _, err := decoder.Token(); !errors.Is(err, io.EOF) {
		return archiveError("données JSON supplémentaires inattendues")
	}
	return nil
}

func archiveTime(value string) time.Time {
	value = strings.TrimSpace(value)
	for _, layout := range []string{
		time.RFC3339Nano, "2006-01-02T15:04:05.999999999Z0700",
		"2006-01-02 15:04:05.999999999Z07:00", "2006-01-02 15:04:05.999999999Z0700",
	} {
		if date, err := time.Parse(layout, value); err == nil {
			return date
		}
	}
	return time.Time{}
}

func recordWatch(found map[string]float64, id string, date, cutoff time.Time) {
	if id == "" || date.Unix() < 0 || !date.After(time.Unix(0, 0)) || date.After(cutoff) {
		return
	}
	seconds := float64(date.Unix()) + float64(date.Nanosecond())/1e9
	found[id] = max(found[id], seconds)
}

func watchID(raw string) string {
	address, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || address.User != nil || (address.Scheme != "https" && address.Scheme != "http") {
		return ""
	}
	port := address.Port()
	if port != "" && port != "80" && port != "443" {
		return ""
	}
	urlPath := strings.TrimRight(address.Path, "/")
	var id string
	switch strings.ToLower(address.Hostname()) {
	case "youtu.be":
		id = strings.TrimPrefix(urlPath, "/")
	case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
		if urlPath == "/watch" {
			id = address.Query().Get("v")
		}
	}
	if videoID.MatchString(id) {
		return id
	}
	return ""
}

func watchedTitle(value string) bool {
	return watchTitle.MatchString(asciiWords(strings.TrimSpace(value[:min(len(value), 128)])))
}

func containsAds(value string) bool {
	return strings.Contains(strings.Join(strings.Fields(strings.ToLower(value)), " "), "google ads")
}

func asciiWords(value string) string {
	return strings.Map(func(r rune) rune {
		if unicode.Is(unicode.Mn, r) {
			return -1
		}
		return unicode.ToLower(r)
	}, norm.NFKD.String(value))
}
