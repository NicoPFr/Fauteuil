//go:build cgo

package packaging

import (
	"os"
	"path/filepath"
	"testing"
)

func TestPublishBundle(t *testing.T) {
	dir := t.TempDir()
	output := filepath.Join(dir, "Fauteuil.app")
	stage := filepath.Join(dir, ".stage", "Fauteuil.app")
	writeBundle := func(path, id, executable string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Join(path, "Contents", "MacOS"), 0o755); err != nil {
			t.Fatal(err)
		}
		plist := `<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>` +
			id + `</string></dict></plist>`
		if err := os.WriteFile(filepath.Join(path, "Contents", "Info.plist"), []byte(plist), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(path, "Contents", "MacOS", "Cinema"), []byte(executable), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	checkBundle := func(path, executable string) {
		t.Helper()
		content, err := os.ReadFile(filepath.Join(path, "Contents", "MacOS", "Cinema"))
		if err != nil || string(content) != executable {
			t.Fatalf("contenu de %s : %q, %v", path, content, err)
		}
	}

	const bundleID = "io.github.nicopfr.fauteuil"
	writeBundle(stage, bundleID, "initial")
	if err := publishBundle(t.Context(), stage, output); err != nil {
		t.Fatal(err)
	}
	checkBundle(output, "initial")

	writeBundle(stage, bundleID, "remplacement")
	if err := publishBundle(t.Context(), stage, output); err != nil {
		t.Fatal(err)
	}
	checkBundle(output, "remplacement")
	checkBundle(stage, "initial")

	if err := publishBundle(t.Context(), filepath.Join(dir, "Manquant.app"), output); err == nil {
		t.Fatal("le remplacement sans source a réussi")
	}
	checkBundle(output, "remplacement")

	other := filepath.Join(dir, "Autre.app")
	writeBundle(other, "io.github.example.other", "autre")
	if err := publishBundle(t.Context(), stage, other); err == nil {
		t.Fatal("une autre application a été remplacée")
	}
	checkBundle(other, "autre")
	checkBundle(stage, "initial")

	link := filepath.Join(dir, "Alias.app")
	if err := os.Symlink(output, link); err != nil {
		t.Fatal(err)
	}
	if err := publishBundle(t.Context(), stage, link); err == nil {
		t.Fatal("un lien symbolique a été remplacé")
	}
	if target, err := os.Readlink(link); err != nil || target != output {
		t.Fatalf("lien modifié : %q, %v", target, err)
	}
	checkBundle(output, "remplacement")
}
