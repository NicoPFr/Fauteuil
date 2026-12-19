package gateway

import (
	"context"
	"crypto/hmac"
	"crypto/sha1"
	"database/sql"
	"errors"
	"fmt"
	"io/fs"
	"math"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

var videoTypes = map[string]string{
	".mp4": "video/mp4", ".m4v": "video/x-m4v", ".mov": "video/quicktime", ".webm": "video/webm",
}

var imageTypes = map[string]string{
	".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".webp": "image/webp",
}

var (
	stageName  = regexp.MustCompile(`^[a-f0-9]{16}$`)
	streamFile = regexp.MustCompile(`^(?:index\.m3u8|rendition_(?:video|a[0-3])\.m3u8|init(?:_(?:video|a[0-3]))?\.mp4|segment(?:_(?:video|a[0-3])_)?[0-9]{6}\.m4s)$`)
)

func (g *Gateway) downloadsDir() string {
	return filepath.Join(g.config.DataDir, "À regarder")
}

// relativeFile answers whether a path names an entry under a configured root.
func relativeFile(base, name string) (string, bool) {
	relative, err := filepath.Rel(base, name)
	return relative, err == nil && relative != "." && fs.ValidPath(filepath.ToSlash(relative))
}

func canonicalFile(path string) (string, bool) {
	if len(path) > 4096 || !filepath.IsAbs(path) || strings.ContainsRune(path, 0) {
		return "", false
	}
	name, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "", false
	}
	info, err := os.Lstat(name)
	return name, err == nil && info.Mode().IsRegular()
}

// openVerified binds the tested inode to the open file and confines traversal
// to the selected root, including changes to intermediate symlinks.
func openVerified(base, name string) (*os.File, os.FileInfo, error) {
	relative, allowed := relativeFile(base, name)
	if !allowed {
		return nil, nil, os.ErrNotExist
	}
	expected, err := os.Lstat(name)
	if err != nil || !expected.Mode().IsRegular() {
		return nil, nil, os.ErrNotExist
	}
	root, err := os.OpenRoot(base)
	if err != nil {
		return nil, nil, err
	}
	defer func() { _ = root.Close() }()

	file, err := root.Open(relative)
	if err != nil {
		return nil, nil, err
	}
	info, err := file.Stat()
	if err != nil || !os.SameFile(info, expected) {
		_ = file.Close()
		return nil, nil, os.ErrNotExist
	}
	return file, info, nil
}

type videoFile struct {
	path       string
	root       string
	downloadID string
}

func (g *Gateway) approvedVideo(ctx context.Context, name string) (videoFile, error) {
	path, exists := canonicalFile(name)
	if !exists || path != name || videoTypes[strings.ToLower(filepath.Ext(path))] == "" {
		return videoFile{}, os.ErrNotExist
	}
	if _, inside := relativeFile(g.downloadsDir(), path); inside {
		var id string
		err := g.db.QueryRowContext(ctx, "select id from temporary_downloads where path=? order by id limit 1", path).Scan(&id)
		return videoFile{path: path, root: g.config.DataDir, downloadID: id}, err
	}
	if _, inside := relativeFile(g.config.DataDir, path); inside {
		return videoFile{}, os.ErrNotExist
	}
	if _, inside := relativeFile(g.config.MoviesDir, path); inside {
		return videoFile{path: path, root: g.config.MoviesDir}, nil
	}
	var checked int
	err := g.db.QueryRowContext(ctx, "select 1 from imported_videos where path=?", path).Scan(&checked)
	return videoFile{path: path, root: filepath.Dir(path)}, err
}

func serveFile(w http.ResponseWriter, r *http.Request, root, path, contentType string) {
	file, _, err := openVerified(root, path)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer func() { _ = file.Close() }()
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Cache-Control", "no-store")
	http.ServeContent(w, r, filepath.Base(path), time.Time{}, file)
}

func (g *Gateway) media(w http.ResponseWriter, r *http.Request) {
	video, err := g.approvedVideo(r.Context(), r.URL.Query().Get("path"))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	serveFile(w, r, video.root, video.path, videoTypes[strings.ToLower(filepath.Ext(video.path))])
}

func withoutExtension(path string) string { return strings.TrimSuffix(path, filepath.Ext(path)) }

func (g *Gateway) subtitle(w http.ResponseWriter, r *http.Request) {
	video, err := g.approvedVideo(r.Context(), r.URL.Query().Get("path"))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	for _, extension := range []string{".fr.vtt", ".vtt"} {
		path := withoutExtension(video.path) + extension
		if info, err := os.Lstat(path); err == nil && info.Mode().IsRegular() {
			serveFile(w, r, video.root, path, "text/vtt; charset=utf-8")
			return
		}
	}
	http.NotFound(w, r)
}

func (g *Gateway) thumbnail(w http.ResponseWriter, r *http.Request) {
	query := r.URL.Query()
	if name := query.Get("video"); name != "" {
		video, err := g.approvedVideo(r.Context(), name)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		for _, extension := range []string{".jpg", ".png", ".webp", ".jpeg"} {
			cover := withoutExtension(video.path) + extension
			if info, err := os.Lstat(cover); err == nil && info.Mode().IsRegular() && info.Size() > 0 {
				serveFile(w, r, video.root, cover, imageTypes[extension])
				return
			}
		}
		if cover := g.generatedCover(r.Context(), video); cover != "" {
			serveFile(w, r, g.config.DataDir, cover, "image/jpeg")
			return
		}
	}
	http.NotFound(w, r)
}

func (g *Gateway) tool(name string) (string, error) {
	if g.config.Runtime != "" {
		return exec.LookPath(filepath.Join(g.config.Runtime, "bin", name))
	}
	return exec.LookPath(name)
}

func coverFilename(video string) string {
	// This digest is the cache key used by existing installations, not a seal.
	return fmt.Sprintf("%x.jpg", sha1.Sum([]byte(video)))
}

func (g *Gateway) generatedCover(ctx context.Context, video videoFile) string {
	cache := filepath.Join(g.config.DataDir, "jaquettes")
	cover := filepath.Join(cache, coverFilename(video.path))
	g.covers.Lock()
	defer g.covers.Unlock()

	if err := os.Mkdir(cache, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
		return ""
	}
	info, err := os.Lstat(cache)
	if err != nil || !info.IsDir() {
		return ""
	}
	if info, err := os.Lstat(cover); err == nil && info.Mode().IsRegular() {
		if info.Size() > 0 {
			return cover
		}
		if time.Since(info.ModTime()) < 5*time.Minute {
			return ""
		}
	}
	ffmpeg, err := g.tool("ffmpeg")
	if err != nil {
		return ""
	}
	meta, err := g.metadata(ctx, video.path)
	if err != nil {
		return ""
	}
	at := math.Max(0, math.Min(meta.Duration*0.35, meta.Duration-0.1))
	work, err := os.MkdirTemp("", "fauteuil-cover-")
	if err != nil {
		return ""
	}
	image := filepath.Join(work, "frame.jpg")
	defer func() {
		_ = os.Remove(image)
		_ = os.Remove(work)
	}()
	deadline, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	input, _, err := openVerified(video.root, video.path)
	if err != nil {
		return ""
	}
	defer func() { _ = input.Close() }()
	cmd := exec.CommandContext(deadline, ffmpeg,
		"-v", "error", "-nostdin", "-threads", "1",
		"-ss", strconv.FormatFloat(at, 'f', 3, 64), "-protocol_whitelist", "file",
		"-f", demuxer(video.path), "-i", "/dev/fd/3", "-map", "0:V:0",
		"-frames:v", "1", "-vf", "scale=480:-2", image)
	cmd.ExtraFiles = []*os.File{input}
	var data []byte
	if err := cmd.Run(); err == nil {
		file, err := os.Open(image)
		if err != nil {
			return ""
		}
		data, err = readAtMost(file, 8<<20)
		_ = file.Close()
		if err != nil {
			return ""
		}
	} else if ctx.Err() != nil {
		return ""
	}
	root, err := os.OpenRoot(g.config.DataDir)
	if err != nil {
		return ""
	}
	defer func() { _ = root.Close() }()
	name := filepath.Join("jaquettes", ".cover-"+filepath.Base(work))
	temporary, err := root.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return ""
	}
	defer func() { _ = root.Remove(name) }()
	_, writeErr := temporary.Write(data)
	if err := errors.Join(writeErr, temporary.Close()); err != nil {
		return ""
	}
	if err := root.Rename(name, filepath.Join("jaquettes", filepath.Base(cover))); err != nil || len(data) == 0 {
		return ""
	}
	return cover
}

func demuxer(path string) string {
	if strings.EqualFold(filepath.Ext(path), ".webm") {
		return "matroska"
	}
	return "mov"
}

func (g *Gateway) authorizedStream(path string) bool {
	parts := strings.Split(path, "/")
	if len(parts) != 6 || parts[1] != "api" || parts[2] != "stream" ||
		!stageName.MatchString(parts[3]) || !streamFile.MatchString(parts[5]) {
		return false
	}
	return hmac.Equal([]byte(parts[4]), []byte(g.signature("/api/stream/"+parts[3], nil)))
}

func (g *Gateway) stream(w http.ResponseWriter, r *http.Request) {
	stage, file := r.PathValue("stage"), r.PathValue("file")
	if !stageName.MatchString(stage) || !streamFile.MatchString(file) {
		http.NotFound(w, r)
		return
	}
	folder := filepath.Join(g.downloadsDir(), stage)
	stream := filepath.Join(folder, "stream", file)
	if cleaned, ok := canonicalFile(stream); !ok || cleaned != stream {
		http.NotFound(w, r)
		return
	}
	var registered int
	if !g.activeStage(stage) {
		if err := g.db.QueryRowContext(r.Context(),
			"select 1 from temporary_downloads where substr(path,1,length(?))=? limit 1",
			folder+string(filepath.Separator), folder+string(filepath.Separator)).Scan(&registered); err != nil {
			http.NotFound(w, r)
			return
		}
	}
	contentType := "video/mp4"
	if strings.HasSuffix(file, ".m3u8") {
		contentType = "application/vnd.apple.mpegurl"
	}
	serveFile(w, r, g.config.DataDir, stream, contentType)
}

func fileUnavailable(err error) bool {
	return errors.Is(err, os.ErrNotExist) || errors.Is(err, sql.ErrNoRows)
}
