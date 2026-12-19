package media

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"unicode"
	"unicode/utf8"
)

var (
	ErrTransfer   = errors.New("le téléchargement de ce replay a été interrompu")
	ErrIncomplete = errors.New("le flux Twitch s’est arrêté avant la fin du replay")
	ErrDiskSpace  = errors.New("espace disque insuffisant pour préparer ce replay")
)

const defaultReserveBytes = 5 << 30

// Downloader uses the bundled compiled tools for stream copy and validation.
type Downloader struct {
	FFmpeg       string
	FFprobe      string
	ReserveBytes uint64
}

// Artifact gives the final MP4 and early playback locations within one stage.
type Artifact struct {
	Path       string
	StreamPath string
	Thumbnail  string
}

// Progress is published on the caller's goroutine. Playable means at least
// the initial manifest is present; a caller should also check Seconds on seek.
type Progress struct {
	Artifact  Artifact
	Duration  float64
	Seconds   float64
	Playable  bool
	Finishing bool
	Done      bool
}

// Run prepares filesystem-owned outputs in a fresh, private stage directory.
// The caller owns registration, retention, and cleanup of the stage on failure.
func (d Downloader) Run(ctx context.Context, source Source, stage string, notify func(Progress)) (Artifact, error) {
	if source.media == nil || source.http == nil || source.bitrate <= 0 ||
		!filepath.IsAbs(d.FFmpeg) || !filepath.IsAbs(d.FFprobe) {
		return Artifact{}, ErrUnsupported
	}
	body, err := readRemote(ctx, source.http, source.media, 4<<20)
	if err != nil {
		return Artifact{}, err
	}
	playlist, err := parseMediaPlaylist(source.media, body)
	if err != nil {
		return Artifact{}, err
	}
	if playlist.seconds < source.Details.Duration-durationTolerance(source.Details.Duration) {
		return Artifact{}, ErrIncomplete
	}
	return d.run(ctx, source, stage, playlist, notify)
}

func (d Downloader) run(ctx context.Context, source Source, stage string, playlist mediaPlaylist, notify func(Progress)) (Artifact, error) {
	stage, err := filepath.Abs(stage)
	if err != nil {
		return Artifact{}, err
	}
	info, err := os.Lstat(stage)
	if err != nil {
		return Artifact{}, err
	}
	if !info.IsDir() || info.Mode().Perm()&0o077 != 0 {
		return Artifact{}, errors.New("le dossier de téléchargement doit être un dossier privé")
	}
	state := Progress{Duration: playlist.seconds}
	budget, err := d.transferBudget(stage, playlist.seconds, source.bitrate)
	if err != nil {
		return Artifact{}, err
	}
	state.Artifact, err = prepareStage(stage, source.Details.Title)
	if err != nil {
		return Artifact{}, err
	}
	completed := false
	defer func() {
		if !completed {
			_ = os.RemoveAll(filepath.Dir(state.Artifact.StreamPath))
			_ = os.RemoveAll(filepath.Dir(state.Artifact.Path))
		}
	}()
	if notify == nil {
		notify = func(Progress) {}
	}
	notify(state)
	relay, err := startRelay(ctx, source.http, playlist, budget)
	if err != nil {
		return Artifact{}, err
	}
	defer relay.close()
	if err := d.fragment(ctx, relay, &state, notify); err != nil {
		return Artifact{}, err
	}
	state.Finishing = true
	notify(state)
	if err := d.checkFinalizationSpace(stage, filepath.Dir(state.Artifact.StreamPath)); err != nil {
		return Artifact{}, err
	}
	if err := d.finish(ctx, source.Details, state); err != nil {
		return Artifact{}, err
	}
	completed = true
	writeThumbnail(ctx, source, state.Artifact.Thumbnail)
	state.Done = true
	state.Seconds = state.Duration
	notify(state)
	return state.Artifact, nil
}

func (d Downloader) fragment(ctx context.Context, relay *segmentRelay, progress *Progress, notify func(Progress)) error {
	stream := progress.Artifact.StreamPath
	command := bundledCommand(ctx, d.FFmpeg,
		"-nostdin", "-hide_banner", "-loglevel", "error", "-xerror",
		"-protocol_whitelist", "http,tcp", "-rw_timeout", "95000000", "-f", "hls", "-i", relay.address,
		"-map", "0:v:0", "-map", "0:a:0", "-c", "copy", "-bsf:a", "aac_adtstoasc",
		"-f", "hls", "-hls_time", "2", "-hls_playlist_type", "event",
		"-hls_segment_type", "fmp4", "-hls_flags", "temp_file", "-progress", "pipe:1", "-nostats",
		"-hls_fmp4_init_filename", "init.mp4",
		"-hls_segment_filename", filepath.Join(filepath.Dir(stream), "segment%06d.m4s"), stream,
	)
	out, err := command.StdoutPipe()
	if err != nil {
		return ErrTransfer
	}
	if err := command.Start(); err != nil {
		_ = out.Close()
		return transferError(ctx)
	}
	scanner := bufio.NewScanner(out)
	var buffer manifestBuffer
	for scanner.Scan() {
		if strings.HasPrefix(scanner.Text(), "out_time_us=") {
			progress.Seconds = buffer.update(stream)
			progress.Playable = progress.Seconds > 0
			notify(*progress)
		}
	}
	// Drain any remaining stdout before Wait so a parse failure cannot leave
	// the child blocked on a full pipe.
	_, _ = io.Copy(io.Discard, out)
	if err := command.Wait(); err != nil || scanner.Err() != nil {
		if failure := relay.failure(); failure != nil {
			return failure
		}
		return transferError(ctx)
	}
	if failure := relay.failure(); failure != nil {
		return failure
	}
	progress.Seconds = buffer.update(stream)
	progress.Playable = progress.Seconds > 0
	if !progress.Playable || progress.Seconds < progress.Duration-durationTolerance(progress.Duration) {
		return ErrIncomplete
	}
	return nil
}

func (d Downloader) finish(ctx context.Context, details Details, progress Progress) error {
	partial := filepath.Join(filepath.Dir(progress.Artifact.Path), ".fauteuil-part.mp4")
	defer func() { _ = os.Remove(partial) }()
	command := bundledCommand(ctx, d.FFmpeg,
		"-nostdin", "-hide_banner", "-loglevel", "error", "-xerror",
		"-protocol_whitelist", "file", "-i", progress.Artifact.StreamPath,
		"-map", "0:v:0", "-map", "0:a:0", "-c", "copy",
		"-metadata", "title="+details.Title, "-metadata", "artist="+details.Channel,
		"-metadata", "description="+details.Description, "-metadata", "date="+details.PublishedAt,
		"-metadata", "comment=https://www.twitch.tv/videos/"+strings.TrimPrefix(details.ID, "twitch:"),
		"-movflags", "+faststart", partial,
	)
	if err := command.Run(); err != nil {
		return transferError(ctx)
	}
	if err := d.validate(ctx, partial, progress.Duration); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	return os.Rename(partial, progress.Artifact.Path)
}

func (d Downloader) validate(ctx context.Context, file string, expected float64) error {
	command := bundledCommand(ctx, d.FFprobe, "-v", "error", "-protocol_whitelist", "file",
		"-show_entries", "stream=codec_type,codec_name:format=duration", "-of", "json", file)
	data, err := command.Output()
	if err != nil {
		return transferError(ctx)
	}
	var info struct {
		Streams []struct {
			Type  string `json:"codec_type"`
			Codec string `json:"codec_name"`
		}
		Format struct {
			Duration string
		}
	}
	if json.Unmarshal(data, &info) != nil {
		return ErrUnsupported
	}
	var video, audio bool
	for _, stream := range info.Streams {
		video = video || (stream.Type == "video" && stream.Codec == "h264")
		audio = audio || (stream.Type == "audio" && stream.Codec == "aac")
	}
	if !video || !audio {
		return ErrUnsupported
	}
	duration, err := strconv.ParseFloat(info.Format.Duration, 64)
	if err != nil || math.IsNaN(duration) || math.IsInf(duration, 0) || duration <= 0 ||
		duration < expected-durationTolerance(expected) {
		return ErrIncomplete
	}
	return nil
}

func (d Downloader) reserve() uint64 {
	if d.ReserveBytes == 0 {
		return defaultReserveBytes
	}
	return d.ReserveBytes
}

func availableBytes(stage string) (uint64, error) {
	var stat syscall.Statfs_t
	if err := syscall.Statfs(stage, &stat); err != nil {
		return 0, err
	}
	if stat.Bavail <= 0 || stat.Bsize <= 0 {
		return 0, nil
	}
	blocks, size := uint64(stat.Bavail), uint64(stat.Bsize)
	if blocks > ^uint64(0)/size {
		return ^uint64(0), nil
	}
	return blocks * size, nil
}

func (d Downloader) transferBudget(stage string, seconds float64, bitrate int64) (uint64, error) {
	available, err := availableBytes(stage)
	if err != nil {
		return 0, err
	}
	reserve := d.reserve()
	required := float64(reserve) + seconds*float64(bitrate)/4
	if math.IsNaN(required) || math.IsInf(required, 0) || available <= reserve || float64(available) < required {
		return 0, fmt.Errorf("%w (%.2f Gio requis, %.2f Gio libres)", ErrDiskSpace, required/(1<<30), float64(available)/(1<<30))
	}
	return (available - reserve) / 2, nil
}

func (d Downloader) checkFinalizationSpace(stage, stream string) error {
	available, err := availableBytes(stage)
	if err != nil {
		return err
	}
	if available <= d.reserve() {
		return ErrDiskSpace
	}
	remaining := available - d.reserve()
	entries, err := os.ReadDir(stream)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		info, err := entry.Info()
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() {
			return ErrTransfer
		}
		size := uint64(info.Size())
		if size > remaining {
			return ErrDiskSpace
		}
		remaining -= size
	}
	return nil
}

func prepareStage(stage, title string) (Artifact, error) {
	stream := filepath.Join(stage, "stream")
	movies := filepath.Join(stage, "Movies")
	if err := os.Mkdir(stream, 0o700); err != nil {
		return Artifact{}, err
	}
	if err := os.Mkdir(movies, 0o700); err != nil {
		_ = os.Remove(stream)
		return Artifact{}, err
	}
	title = portableTitle(title)
	return Artifact{
		Path:       filepath.Join(movies, title+".mp4"),
		StreamPath: filepath.Join(stream, "index.m3u8"),
		Thumbnail:  filepath.Join(movies, title+".jpg"),
	}, nil
}

func portableTitle(title string) string {
	title = strings.Map(func(r rune) rune {
		if strings.ContainsRune("/:\\", r) || unicode.IsControl(r) {
			return ' '
		}
		return r
	}, title)
	title = strings.Trim(strings.Join(strings.Fields(title), " "), ". ")
	size := 0
	for i, r := range title {
		size += utf8.RuneLen(r)
		if size > 200 {
			title = strings.TrimRight(title[:i], ". ")
			break
		}
	}
	if title == "" {
		return "Replay Twitch"
	}
	return title
}

func durationTolerance(duration float64) float64 {
	return min(10, max(0.25, duration*0.02))
}

func bundledCommand(ctx context.Context, path string, args ...string) *exec.Cmd {
	command := exec.CommandContext(ctx, path, args...)
	command.Env = []string{"PATH=/usr/bin:/bin", "LC_ALL=C"}
	return command
}

func transferError(ctx context.Context) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	return ErrTransfer
}
