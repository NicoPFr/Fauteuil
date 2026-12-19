package bom

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

const plistLimit = 1 << 20

type bundleInfo struct {
	id, version, build, executable, minimumOS string
	bundledRuntime                            bool
	compiledService                           bool
}

type bundleSource struct {
	fs.FS
	io.Closer
	archive *io.SectionReader
}

// Open ZIPs as read-only file systems. Reading an inventory should never extract
// an archive, execute anything from it, or follow its symbolic links.
func openBundle(artifact string) (bundleSource, error) {
	info, err := os.Stat(artifact)
	if err != nil {
		return bundleSource{}, err
	}
	switch {
	case info.IsDir() && filepath.Ext(artifact) == ".app":
		root, err := os.OpenRoot(artifact)
		if err != nil {
			return bundleSource{}, err
		}
		return bundleSource{FS: root.FS(), Closer: root}, nil
	case info.Mode().IsRegular() && filepath.Ext(artifact) == ".zip":
		file, err := os.Open(artifact)
		if err != nil {
			return bundleSource{}, err
		}
		source, err := openArchive(file)
		if err != nil {
			_ = file.Close()
		}
		return source, err
	default:
		return bundleSource{}, errors.New("expected a Fauteuil .app directory or distribution ZIP")
	}
}

func openArchive(file *os.File) (bundleSource, error) {
	info, err := file.Stat()
	if err != nil {
		return bundleSource{}, err
	}
	if !info.Mode().IsRegular() {
		return bundleSource{}, errors.New("expected a regular distribution archive")
	}
	reader := io.NewSectionReader(file, 0, info.Size())
	archive, err := zip.NewReader(reader, info.Size())
	if err != nil {
		return bundleSource{}, err
	}
	directory, err := findApp(archive.File)
	if err != nil {
		return bundleSource{}, err
	}
	bundle, err := fs.Sub(archive, directory)
	if err != nil {
		return bundleSource{}, err
	}
	return bundleSource{FS: bundle, Closer: file, archive: reader}, nil
}

func findApp(files []*zip.File) (string, error) {
	app := ""
	seen := make(map[string]bool, len(files))
	for _, file := range files {
		name := strings.TrimSuffix(file.Name, "/")
		if name == "." || !fs.ValidPath(name) || strings.ContainsAny(name, "\\\x00") || seen[name] {
			return "", fmt.Errorf("invalid or duplicate ZIP path %q", file.Name)
		}
		seen[name] = true
		top, _, nested := strings.Cut(name, "/")
		if top == "__MACOSX" || !strings.HasSuffix(top, ".app") {
			continue
		}
		if !nested && !file.FileInfo().IsDir() {
			return "", fmt.Errorf("app root is not a directory: %q", top)
		}
		if app != "" && app != top {
			return "", errors.New("distribution ZIP must contain a single top-level app")
		}
		app = top
	}
	if app == "" {
		return "", errors.New("distribution ZIP must contain a top-level app")
	}
	return app, nil
}

func openRegular(bundle fs.FS, name string) (fs.File, error) {
	file, err := bundle.Open(name)
	if err != nil {
		return nil, err
	}
	info, err := file.Stat()
	if err == nil && info.Mode().IsRegular() {
		return file, nil
	}
	_ = file.Close()
	if err != nil {
		return nil, err
	}
	return nil, fmt.Errorf("not a regular bundle file: %q", name)
}

func readLimited(bundle fs.FS, name string, limit int64) ([]byte, error) {
	file, err := openRegular(bundle, name)
	if err != nil {
		return nil, err
	}
	defer func() { _ = file.Close() }()
	data, err := io.ReadAll(io.LimitReader(file, limit+1))
	if err != nil {
		return nil, fmt.Errorf("read %q: %w", name, err)
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("bundle file exceeds inventory limit: %q", name)
	}
	return data, nil
}

func readBundleInfo(ctx context.Context, bundle fs.FS) (bundleInfo, error) {
	data, err := readLimited(bundle, "Contents/Info.plist", plistLimit)
	if err != nil {
		return bundleInfo{}, err
	}
	if bytes.HasPrefix(data, []byte("bplist00")) {
		if runtime.GOOS != "darwin" {
			return bundleInfo{}, errors.New("binary property lists require macOS")
		}
		ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		// This system parser receives plist data on stdin. The app supplies no
		// executable, path argument, or environment variable to the command.
		command := exec.CommandContext(ctx, "/usr/bin/plutil", "-convert", "xml1", "-o", "-", "--", "-")
		command.Stdin = bytes.NewReader(data)
		data, err = command.Output()
		if err != nil {
			return bundleInfo{}, fmt.Errorf("convert binary Info.plist: %w", err)
		}
	}
	var plist struct {
		XMLName    xml.Name `xml:"plist"`
		Dictionary struct {
			Entries []struct {
				XMLName xml.Name
				Text    string `xml:",chardata"`
			} `xml:",any"`
		} `xml:"dict"`
	}
	if err := xml.Unmarshal(data, &plist); err != nil {
		return bundleInfo{}, fmt.Errorf("decode Info.plist: %w", err)
	}
	values := make(map[string]string)
	entries := plist.Dictionary.Entries
	for i, entry := range entries {
		if i%2 == 0 {
			if entry.XMLName.Local != "key" || i+1 == len(entries) {
				return bundleInfo{}, errors.New("invalid Info.plist dictionary")
			}
			if _, duplicate := values[entry.Text]; duplicate {
				return bundleInfo{}, fmt.Errorf("duplicate Info.plist key %q", entry.Text)
			}
			value := entries[i+1]
			values[entry.Text] = value.Text
			if value.XMLName.Local == "true" || value.XMLName.Local == "false" {
				values[entry.Text] = value.XMLName.Local
			}
		}
	}
	info := bundleInfo{
		id:              values["CFBundleIdentifier"],
		version:         values["CFBundleShortVersionString"],
		build:           values["CFBundleVersion"],
		executable:      values["CFBundleExecutable"],
		minimumOS:       values["LSMinimumSystemVersion"],
		bundledRuntime:  values["FauteuilBundledRuntime"] == "true",
		compiledService: values["FauteuilCompiledService"] == "true",
	}
	if info.id != appID || info.version == "" || info.build == "" || info.minimumOS == "" ||
		!fs.ValidPath(info.executable) || info.executable == "." || path.Base(info.executable) != info.executable ||
		strings.ContainsAny(info.executable, "\\\x00") {
		return bundleInfo{}, errors.New("invalid Fauteuil bundle identity or version metadata")
	}
	return info, nil
}
