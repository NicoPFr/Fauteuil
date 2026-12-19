package gateway

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"time"
)

type videoMetadata struct {
	Duration float64
	Width    int
	Height   int
	Tags     map[string]string
}

func (g *Gateway) metadata(ctx context.Context, path string) (videoMetadata, error) {
	initial, err := os.Stat(path)
	if errors.Is(err, os.ErrNotExist) {
		return videoMetadata{}, nil
	}
	if err != nil {
		return videoMetadata{}, err
	}
	var result videoMetadata
	var tags sql.NullString
	modified := epoch(initial.ModTime())
	err = g.db.QueryRowContext(ctx, `
		select duration,width,height,tags from local_metadata where path=? and mtime=? and size=?`,
		path, modified, initial.Size()).Scan(&result.Duration, &result.Width, &result.Height, &tags)
	if err == nil && tags.Valid && json.Unmarshal([]byte(tags.String), &result.Tags) == nil {
		if _, ok := result.Tags["title"]; ok {
			return result, nil
		}
	}
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return videoMetadata{}, err
	}
	probe, err := g.tool("ffprobe")
	if err != nil {
		return videoMetadata{}, nil
	}
	result, valid := inspectVideo(ctx, probe, path)
	if !valid {
		return result, ctx.Err()
	}
	encoded, err := json.Marshal(result.Tags)
	if err != nil {
		return videoMetadata{}, err
	}
	_, err = g.db.ExecContext(ctx, `insert into local_metadata(path,mtime,size,duration,width,height,tags)
		values(?,?,?,?,?,?,?) on conflict(path) do update set mtime=excluded.mtime,size=excluded.size,
		duration=excluded.duration,width=excluded.width,height=excluded.height,tags=excluded.tags`,
		path, modified, initial.Size(), result.Duration, result.Width, result.Height, string(encoded))
	return result, err
}

func inspectVideo(ctx context.Context, probe, path string) (videoMetadata, bool) {
	file, _, err := openVerified(filepath.Dir(path), path)
	if err != nil {
		return videoMetadata{}, false
	}
	defer func() { _ = file.Close() }()

	deadline, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(deadline, probe, "-v", "error", "-protocol_whitelist", "file",
		"-f", demuxer(path), "-show_entries",
		"format=duration:format_tags=artist,title,date,description,synopsis,comment,genre:stream=codec_type,width,height:stream_disposition=attached_pic",
		"-of", "json", "/dev/fd/3")
	cmd.ExtraFiles = []*os.File{file}
	out, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return videoMetadata{}, false
	}
	var parsed struct {
		Format struct {
			Duration string            `json:"duration"`
			Tags     map[string]string `json:"tags"`
		} `json:"format"`
		Streams []struct {
			Type        string `json:"codec_type"`
			Width       int    `json:"width"`
			Height      int    `json:"height"`
			Disposition struct {
				Picture int `json:"attached_pic"`
			} `json:"disposition"`
		} `json:"streams"`
	}
	data, readErr := readAtMost(out, 1<<20)
	if readErr != nil {
		_ = cmd.Process.Kill()
	}
	waitErr := cmd.Wait()
	if readErr != nil || waitErr != nil || json.Unmarshal(data, &parsed) != nil {
		return videoMetadata{}, false
	}
	duration, err := strconv.ParseFloat(parsed.Format.Duration, 64)
	if err != nil || duration < 0 || math.IsNaN(duration) || math.IsInf(duration, 0) {
		duration = 0
	}
	result := videoMetadata{Duration: duration, Tags: parsed.Format.Tags}
	if result.Tags == nil {
		result.Tags = make(map[string]string)
	}
	for _, key := range []string{"genre", "title", "date"} {
		if _, ok := result.Tags[key]; !ok {
			result.Tags[key] = ""
		}
	}
	for _, stream := range parsed.Streams {
		if stream.Type == "video" && stream.Disposition.Picture == 0 {
			result.Width, result.Height = stream.Width, stream.Height
			break
		}
	}
	return result, true
}
