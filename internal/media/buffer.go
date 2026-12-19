package media

import (
	"bufio"
	"io"
	"math"
	"os"
	"strconv"
	"strings"
)

// manifestBuffer counts complete, published segments. FFmpeg publishes each
// EVENT playlist atomically while preserving its prior entries, so a reader can
// retain its cursor and visit only new lines instead of repeatedly parsing the
// entire replay during a long download.
type manifestBuffer struct {
	offset  int64
	seconds float64
	pending float64
}

func (buffer *manifestBuffer) update(path string) float64 {
	file, err := os.Open(path)
	if err != nil {
		return buffer.seconds
	}
	defer func() { _ = file.Close() }()
	info, err := file.Stat()
	if err != nil || info.Size() == buffer.offset {
		return buffer.seconds
	}
	if info.Size() < buffer.offset {
		*buffer = manifestBuffer{}
	}
	if _, err := file.Seek(buffer.offset, io.SeekStart); err != nil {
		return buffer.seconds
	}
	reader := bufio.NewReader(file)
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			break
		}
		buffer.offset += int64(len(line))
		line = strings.TrimSpace(line)
		if duration, ok := strings.CutPrefix(line, "#EXTINF:"); ok {
			buffer.pending = 0
			value, _, _ := strings.Cut(duration, ",")
			seconds, err := strconv.ParseFloat(value, 64)
			if err == nil && seconds > 0 && !math.IsInf(seconds, 0) {
				buffer.pending = seconds
			}
		} else if line != "" && !strings.HasPrefix(line, "#") && buffer.pending > 0 {
			buffer.seconds += buffer.pending
			buffer.pending = 0
		}
	}
	return buffer.seconds
}
