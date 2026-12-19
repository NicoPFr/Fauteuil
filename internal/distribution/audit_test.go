package distribution

import (
	"archive/zip"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

var nativeHeader = []byte{0xcf, 0xfa, 0xed, 0xfe}

func TestAuditBundleDirectory(t *testing.T) {
	app := filepath.Join(t.TempDir(), "Fauteuil.app")
	writeFixture(t, filepath.Join(app, "Contents/MacOS/Cinema"), nativeHeader, 0o700)
	writeFixture(t, filepath.Join(app, "Contents/Resources/catalogue.json"), []byte("{}"), 0o600)
	issues, err := AuditBundle(app)
	if err != nil || len(issues) != 0 {
		t.Fatalf("bundle compilé rejeté: %v, %v", issues, err)
	}
	writeFixture(t, filepath.Join(app, "Contents/Resources/script"), []byte("#!/bin/sh\n"), 0o600)
	writeFixture(t, filepath.Join(app, "Contents/Resources/runtime/yt-dlp"), nativeHeader, 0o700)
	writeFixture(t, filepath.Join(app, "Contents/Resources/library.py"), []byte("# metadata"), 0o600)
	if err := os.Symlink("../..", filepath.Join(app, "Contents/externe")); err != nil {
		t.Fatal(err)
	}
	issues, err = AuditBundle(app)
	if err != nil || len(issues) != 4 {
		t.Fatalf("quatre fichiers incompatibles attendus: %v, %v", issues, err)
	}
}

type zipEntry struct {
	name string
	mode fs.FileMode
	data []byte
}

func zipFixture(t *testing.T, entries ...zipEntry) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "Fauteuil.zip")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = file.Close() }()
	writer := zip.NewWriter(file)
	for _, entry := range entries {
		header := &zip.FileHeader{Name: entry.name}
		header.SetMode(entry.mode)
		out, err := writer.CreateHeader(header)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := out.Write(entry.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestAuditBundleZIP(t *testing.T) {
	cinema := zipEntry{"Fauteuil.app/Contents/MacOS/Cinema", 0o700, nativeHeader}
	for _, entry := range []zipEntry{
		{"Fauteuil.app/Contents/Resources/programme.js", 0o600, []byte("console.log(1)")},
		{"Fauteuil.app/Contents/Resources/externe", fs.ModeSymlink | 0o777, []byte("../../..")},
		{"Fauteuil.app/Contents/MacOS/outils", 0o700, []byte("exécutable inconnu")},
		{"__MACOSX/Fauteuil.app/Contents/Resources/._outil", 0o600, []byte("#!/bin/sh\n")},
	} {
		issues, err := AuditBundle(zipFixture(t, cinema, entry))
		if err != nil || !slices.ContainsFunc(issues, func(issue BundleIssue) bool {
			return issue.Path == entry.name
		}) {
			t.Errorf("entrée incompatible %q acceptée: %v, %v", entry.name, issues, err)
		}
	}
	if _, err := AuditBundle(zipFixture(t, cinema, cinema)); err == nil {
		t.Error("une entrée ZIP dupliquée a été acceptée")
	}
	if _, err := AuditBundle(zipFixture(t, cinema, zipEntry{"../hors-archive", 0o600, nil})); err == nil {
		t.Error("un chemin hors de l’archive a été accepté")
	}
	if _, err := AuditBundle(zipFixture(t, zipEntry{"Fauteuil.app/Contents/Info.plist", 0o600, nil})); err == nil {
		t.Error("une archive sans lecteur a été acceptée")
	}
}
