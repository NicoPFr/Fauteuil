package main

import (
	"encoding/json"
	"fmt"
	"math"
	"math/big"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

const minimumReserve = 512 << 20

// Keep the plan as pairs of format ID and size for the legacy worker's
// progress reporting. These values come from estimates supplied by yt-dlp.
type formatPlan struct {
	Combined string   `json:"combined"`
	Formats  [][2]any `json:"formats"`
}

func size(value string) *big.Int {
	value = strings.TrimSpace(value)
	parsed, err := strconv.ParseFloat(value, 64)
	if err != nil || math.IsNaN(parsed) || math.IsInf(parsed, 0) || parsed <= 0 || strings.ContainsAny(value, "xX") {
		return new(big.Int)
	}
	integer, _ := new(big.Float).SetFloat64(parsed).Int(nil)
	return integer
}

func downloadBudget(args []string, reserveBytes string, twitch bool) (formatPlan, *big.Int) {
	total := size(args[1])
	combinedID, videoID, audioID := args[4], args[5], args[6]
	plan := formatPlan{Combined: combinedID}
	tracks := new(big.Int)
	addFormat := func(id string, bytes *big.Int) {
		plan.Formats = append(plan.Formats, [2]any{id, bytes})
		tracks.Add(tracks, bytes)
	}
	if videoID != "-" && audioID != "-" {
		addFormat(videoID, size(args[2]))
		addFormat(audioID, size(args[3]))
	} else {
		addFormat(combinedID, total)
	}
	for i := 9; i+1 < len(args); i += 2 {
		if args[i] != "-" {
			addFormat(args[i], size(args[i+1]))
		}
	}
	estimated := total
	if tracks.Cmp(estimated) > 0 {
		estimated = tracks
	}
	if twitch {
		bytes := new(big.Int).Mul(size(args[7]), size(args[8]))
		bytes.Mul(bytes, big.NewInt(1000/8))
		if bytes.Cmp(estimated) > 0 {
			estimated = bytes
		}
	}

	reserve := size(reserveBytes)
	if reserve.Cmp(big.NewInt(minimumReserve)) < 0 {
		reserve.SetInt64(minimumReserve)
	}
	// Remuxing can temporarily keep the original streams and the result.
	required := new(big.Int).Lsh(estimated, 1)
	return plan, required.Add(required, reserve)
}

func checkSpace(args []string, reserveBytes string, twitch bool) error {
	destination := args[0]
	plan, required := downloadBudget(args, reserveBytes, twitch)
	var disk syscall.Statfs_t
	if err := syscall.Statfs(destination, &disk); err != nil {
		return fmt.Errorf("espace disponible dans %s : %w", destination, err)
	}
	available := new(big.Int)
	if disk.Bavail > 0 && disk.Bsize > 0 {
		available.SetUint64(uint64(disk.Bavail))
		available.Mul(available, new(big.Int).SetUint64(uint64(disk.Bsize)))
	}
	if available.Cmp(required) < 0 {
		return fmt.Errorf("CINEMA_DISK_REQUIRED %s %s", required, available)
	}
	content, err := json.Marshal(plan)
	if err != nil {
		return err
	}
	return writeAtomic(filepath.Join(filepath.Dir(filepath.Clean(destination)), ".cinema-formats.json"), content)
}
