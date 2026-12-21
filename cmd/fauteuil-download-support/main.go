// Command fauteuil-download-support provides the file and space checks used by
// the legacy downloader.
package main

import (
	"fmt"
	"os"
	"path/filepath"
)

func main() {
	args := os.Args[1:]
	var err error
	switch {
	case len(args) == 2 && args[0] == "page":
		err = writePage(args[1])
	case len(args) >= 10 && args[0] == "check-space":
		err = checkSpace(args[1:], os.Getenv("YT_CINEMA_RESERVE_BYTES"), os.Getenv("YT_CINEMA_TWITCH_FORMAT") != "")
	default:
		fmt.Fprintln(os.Stderr, "usage: fauteuil-download-support page <vidéo>")
		fmt.Fprintln(os.Stderr, "       fauteuil-download-support check-space <destination> <taille> <taille vidéo> <taille audio> <format combiné> <format vidéo> <format audio> <débit> <durée> [<format> <taille>...]")
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func writeAtomic(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".fauteuil-write-*")
	if err != nil {
		return err
	}
	staged := file.Name()
	defer func() { _ = os.Remove(staged) }()
	_, writeErr := file.Write(data)
	closeErr := file.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(staged, path)
}
