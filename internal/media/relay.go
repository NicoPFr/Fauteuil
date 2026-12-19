package media

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

const maxSegmentBytes = 128 << 20

// segmentRelay keeps signed or remote URLs out of the transcoder. Its playlist
// contains only paths on a single short-lived loopback listener.
type segmentRelay struct {
	server  *http.Server
	address string
	mu      sync.Mutex
	err     error
	remain  uint64
}

func startRelay(ctx context.Context, client *http.Client, playlist mediaPlaylist, budget uint64) (*segmentRelay, error) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, ErrTransfer
	}
	host := listener.Addr().String()
	prefix := "/" + rand.Text() + "/"
	manifest := relayManifest(playlist)
	relay := &segmentRelay{address: "http://" + host + prefix + "index.m3u8", remain: budget}
	relay.server = &http.Server{
		ReadHeaderTimeout: 5 * time.Second,
		IdleTimeout:       15 * time.Second,
		WriteTimeout:      2 * time.Minute,
		BaseContext:       func(net.Listener) context.Context { return ctx },
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			entry, authorized := strings.CutPrefix(r.URL.Path, prefix)
			if !authorized || r.Host != host || r.Method != http.MethodGet ||
				r.Header.Get("Origin") != "" || r.Header.Get("Sec-Fetch-Site") == "cross-site" {
				http.NotFound(w, r)
				return
			}
			if entry == "index.m3u8" {
				w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
				_, _ = io.WriteString(w, manifest)
				return
			}
			index, err := strconv.Atoi(strings.TrimSuffix(entry, ".ts"))
			if !strings.HasSuffix(entry, ".ts") || err != nil || index < 0 || index >= len(playlist.segments) {
				http.NotFound(w, r)
				return
			}
			relay.segment(w, r, client, playlist.segments[index])
		}),
	}
	go func() { _ = relay.server.Serve(listener) }()
	return relay, nil
}

func relayManifest(playlist mediaPlaylist) string {
	var output strings.Builder
	_, _ = fmt.Fprintf(&output, "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-TARGETDURATION:%d\n#EXT-X-MEDIA-SEQUENCE:%d\n",
		playlist.target, playlist.sequence)
	for index, segment := range playlist.segments {
		if segment.discontinuity {
			output.WriteString("#EXT-X-DISCONTINUITY\n")
		}
		_, _ = fmt.Fprintf(&output, "#EXTINF:%.6f,\n%d.ts\n", segment.seconds, index)
	}
	output.WriteString("#EXT-X-ENDLIST\n")
	return output.String()
}

func (relay *segmentRelay) segment(w http.ResponseWriter, r *http.Request, client *http.Client, segment segment) {
	ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, segment.url.String(), nil)
	if err != nil {
		relay.fail(w, ErrSource)
		return
	}
	req.Header.Set("Accept-Encoding", "identity")
	resp, err := client.Do(req)
	if err != nil {
		relay.fail(w, sourceError(ctx))
		return
	}
	defer func() { _ = resp.Body.Close() }()
	if err := responseStatus(resp.StatusCode); err != nil {
		relay.fail(w, err)
		return
	}
	if resp.ContentLength == 0 || resp.ContentLength > maxSegmentBytes {
		relay.fail(w, ErrUnsupported)
		return
	}
	w.Header().Set("Content-Type", "video/mp2t")
	if resp.ContentLength > 0 {
		w.Header().Set("Content-Length", strconv.FormatInt(resp.ContentLength, 10))
	}
	n, err := io.Copy(relayWriter{w, relay}, io.LimitReader(resp.Body, maxSegmentBytes))
	if err != nil || n == 0 || (n == maxSegmentBytes && resp.ContentLength < 0) {
		if !errors.Is(err, ErrDiskSpace) {
			err = ErrTransfer
		}
		relay.record(err)
	}
}

// Charge bytes before forwarding them, including retries. The downloader
// reserves a separate allowance for assembly from the local fragments.
type relayWriter struct {
	to    io.Writer
	relay *segmentRelay
}

func (w relayWriter) Write(data []byte) (int, error) {
	w.relay.mu.Lock()
	if uint64(len(data)) > w.relay.remain {
		w.relay.mu.Unlock()
		return 0, ErrDiskSpace
	}
	w.relay.remain -= uint64(len(data))
	w.relay.mu.Unlock()
	return w.to.Write(data)
}

func (relay *segmentRelay) fail(w http.ResponseWriter, err error) {
	relay.record(err)
	http.Error(w, http.StatusText(http.StatusBadGateway), http.StatusBadGateway)
}

func (relay *segmentRelay) record(err error) {
	relay.mu.Lock()
	defer relay.mu.Unlock()
	if relay.err == nil {
		relay.err = err
	}
}

func (relay *segmentRelay) failure() error {
	relay.mu.Lock()
	defer relay.mu.Unlock()
	return relay.err
}

func (relay *segmentRelay) close() {
	_ = relay.server.Close()
}
