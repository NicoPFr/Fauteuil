// Command fauteuil-season-sounds renders the seasonal entrance motifs as stereo AAC.
package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"flag"
	"fmt"
	"math"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
)

const (
	sampleRate = 32000
	frameCount = 2.45 * sampleRate
	fadeFrames = .24 * sampleRate
	channels   = 2
)

func render(score []note) []byte {
	samples := make([][channels]float64, frameCount)
	for _, note := range score {
		voice := note.instrument
		angular := 2 * math.Pi * 440 * math.Pow(2, float64(note.midiPitch-69)/12)
		first := int(math.RoundToEven(note.onset * sampleRate))
		left := math.Sqrt((1 - note.pan) / 2)
		right := math.Sqrt((1 + note.pan) / 2)
		for i := first; i < frameCount; i++ {
			elapsed := float64(i-first) / sampleRate
			envelope := min(1, elapsed/voice.attack) * min(1, float64(frameCount-i-1)/fadeFrames)
			vibration := 0.0
			if voice.vibrato {
				vibration = .13 * math.Sin(2*math.Pi*4.8*elapsed)
			}
			var waveform float64
			for _, partial := range voice.partials {
				waveform += partial.amplitude * math.Exp(-partial.decay*elapsed) *
					math.Sin(partial.ratio*angular*elapsed+vibration)
			}
			samples[i][0] += left * note.level * envelope * waveform
			samples[i][1] += right * note.level * envelope * waveform
		}
	}

	var peak float64
	for _, frame := range samples {
		peak = max(peak, math.Abs(frame[0]), math.Abs(frame[1]))
	}
	pcm := make([]byte, frameCount*channels*2)
	if peak == 0 {
		return pcm
	}
	for i, frame := range samples {
		for channel, sample := range frame {
			value := int16(math.RoundToEven(sample * 15500 / peak))
			binary.LittleEndian.PutUint16(pcm[2*(i*channels+channel):], uint16(value))
		}
	}
	return pcm
}

func compose(ctx context.Context, ffmpeg, output string) error {
	if err := os.MkdirAll(output, 0o755); err != nil {
		return err
	}
	for _, scene := range scenes {
		// Encode into a sibling temporary file so a cancelled or failed encode
		// cannot leave a truncated motif in the output directory.
		file, err := os.CreateTemp(output, "."+scene.name+"-*.m4a")
		if err != nil {
			return err
		}
		staged := file.Name()
		if err := file.Close(); err != nil {
			_ = os.Remove(staged)
			return err
		}
		cmd := exec.CommandContext(ctx, ffmpeg, "-nostdin", "-loglevel", "error", "-y",
			"-f", "s16le", "-ar", strconv.Itoa(sampleRate), "-ac", strconv.Itoa(channels),
			"-i", "pipe:0", "-c:a", "aac", "-b:a", "80k", staged)
		cmd.Stdin = bytes.NewReader(render(scene.score))
		cmd.Stderr = os.Stderr
		err = cmd.Run()
		if err == nil {
			err = os.Chmod(staged, 0o644)
		}
		if err == nil {
			err = os.Rename(staged, filepath.Join(output, scene.name+".m4a"))
		}
		if err != nil {
			_ = os.Remove(staged)
			return fmt.Errorf("%s : %w", scene.name, err)
		}
	}
	return nil
}

func main() {
	output := flag.String("output", "branding/seasons", "dossier des fichiers AAC")
	ffmpeg := flag.String("ffmpeg", "ffmpeg", "chemin de l’exécutable FFmpeg")
	flag.Parse()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	if err := compose(ctx, *ffmpeg, *output); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
