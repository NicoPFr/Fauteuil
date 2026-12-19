package media

import (
	"bytes"
	"context"
	"image"
	"image/jpeg"
	_ "image/png"
	"os"
	"path/filepath"
)

func writeThumbnail(ctx context.Context, source Source, path string) {
	address, ok := secureHTTPS(source.Details.Thumbnail)
	if !ok || !twitchCDN(address.Hostname()) {
		return
	}
	data, err := readRemote(ctx, source.http, address, 8<<20)
	if err != nil {
		return
	}
	config, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || config.Width <= 0 || config.Height <= 0 ||
		config.Height > 4096 || config.Width > 4096 {
		return
	}
	image, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return
	}
	temp, err := os.CreateTemp(filepath.Dir(path), ".cover-*.jpg")
	if err != nil {
		return
	}
	defer func() { _ = os.Remove(temp.Name()) }()
	encodeErr := jpeg.Encode(temp, image, &jpeg.Options{Quality: 90})
	closeErr := temp.Close()
	if encodeErr == nil && closeErr == nil {
		_ = os.Rename(temp.Name(), path)
	}
}
