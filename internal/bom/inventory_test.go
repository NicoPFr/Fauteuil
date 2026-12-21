package bom

import (
	"archive/zip"
	"crypto/sha256"
	"debug/macho"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const plist = `<?xml version="1.0"?>
<plist version="1.0"><dict>
 <key>CFBundleIdentifier</key><string>io.github.nicopfr.fauteuil</string>
 <key>CFBundleShortVersionString</key><string>1.5.33</string>
 <key>CFBundleVersion</key><string>84</string>
 <key>CFBundleExecutable</key><string>Cinema</string>
 <key>LSMinimumSystemVersion</key><string>13.0</string>
 <key>CFBundleURLTypes</key><array><dict><key>Unrelated</key><string>metadata</string></dict></array>
</dict></plist>`

func nativeExecutable(t *testing.T, arch macho.Cpu) []byte {
	t.Helper()
	header := make([]byte, 32)
	binary.LittleEndian.PutUint32(header[0:4], macho.Magic64)
	binary.LittleEndian.PutUint32(header[4:8], uint32(arch))
	binary.LittleEndian.PutUint32(header[12:16], uint32(macho.TypeExec))
	return header
}

func appFiles(t *testing.T) map[string][]byte {
	t.Helper()
	return map[string][]byte{
		"Contents/Info.plist":                         []byte(plist),
		"Contents/MacOS/Cinema":                       nativeExecutable(t, macho.CpuArm64),
		"Contents/Frameworks/FauteuilMediaScan.dylib": []byte("media scan"),
	}
}

func createZIP(t *testing.T, artifact string, files map[string][]byte) {
	t.Helper()
	file, err := os.Create(artifact)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = file.Close() }()
	writer := zip.NewWriter(file)
	for name, payload := range files {
		entry, err := writer.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := entry.Write(payload); err != nil {
			t.Fatal(err)
		}
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestWriteDistributionInventory(t *testing.T) {
	dir := t.TempDir()
	artifact := filepath.Join(dir, "Fauteuil-macOS-Apple-Silicon.zip")
	output := filepath.Join(dir, "Fauteuil-macOS-Apple-Silicon.cdx.json")
	files := make(map[string][]byte)
	for name, payload := range appFiles(t) {
		files["Fauteuil.app/"+name] = payload
	}
	createZIP(t, artifact, files)
	if err := Write(t.Context(), artifact, output); err != nil {
		t.Fatal(err)
	}
	payload, err := os.ReadFile(output)
	if err != nil {
		t.Fatal(err)
	}
	var report document
	if err := json.Unmarshal(payload, &report); err != nil {
		t.Fatal(err)
	}
	if report.BOMFormat != "CycloneDX" || report.SpecVersion != "1.6" || !strings.HasPrefix(report.SerialNumber, "urn:uuid:") {
		t.Errorf("incorrect CycloneDX identity: %+v", report)
	}
	app := report.Metadata.Component
	if app.Ref != appID || app.Version != "1.5.33" || len(report.Components) != 3 {
		t.Errorf("incorrect release metadata: %+v", app)
	}
	raw, err := os.ReadFile(artifact)
	if err != nil {
		t.Fatal(err)
	}
	sha := sha256.Sum256(raw)
	if len(app.Hashes) != 1 || app.Hashes[0].Content != hex.EncodeToString(sha[:]) {
		t.Errorf("incorrect archive digest: %+v", app.Hashes)
	}
	if fmt.Sprint(app.Properties) != "[{fauteuil:architectures arm64} {fauteuil:build 84} {fauteuil:artifact Fauteuil-macOS-Apple-Silicon.zip} {fauteuil:runtime external-provided-at-runtime}]" {
		t.Errorf("unexpected release properties: %+v", app.Properties)
	}
	if err := Write(t.Context(), artifact, artifact); err == nil {
		t.Fatal("expected inventory to refuse overwriting its input")
	}
}

func TestRejectArchiveTraversal(t *testing.T) {
	dir := t.TempDir()
	artifact := filepath.Join(dir, "Fauteuil.zip")
	createZIP(t, artifact, map[string][]byte{
		"Fauteuil.app/Contents/Info.plist": []byte(plist),
		"Fauteuil.app/../outside":          []byte("invalid entry"),
	})
	if err := Write(t.Context(), artifact, filepath.Join(dir, "inventory.json")); err == nil {
		t.Fatal("expected inventory to reject unsafe ZIP entries")
	}
}

func TestRejectInvalidDownloadSupport(t *testing.T) {
	tests := []struct {
		name string
		cpu  macho.Cpu
		want string
	}{
		{"wrong architecture", macho.CpuAmd64, "architectures do not match"},
		{"missing Go metadata", macho.CpuArm64, "missing Go metadata"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			artifact := filepath.Join(t.TempDir(), "Fauteuil.zip")
			files := make(map[string][]byte)
			for name, payload := range appFiles(t) {
				files["Fauteuil.app/"+name] = payload
			}
			files["Fauteuil.app/"+downloadSupportPath] = nativeExecutable(t, tt.cpu)
			createZIP(t, artifact, files)
			if _, err := create(t.Context(), artifact); err == nil || !strings.Contains(err.Error(), tt.want) {
				t.Fatalf("inventory returned %v, want %q", err, tt.want)
			}
		})
	}
}

func TestInventoryAndDigestUseSameArchive(t *testing.T) {
	dir := t.TempDir()
	artifact := filepath.Join(dir, "Fauteuil.zip")
	createZIP(t, artifact, map[string][]byte{"Fauteuil.app/Contents/Info.plist": []byte(plist)})
	original, err := os.ReadFile(artifact)
	if err != nil {
		t.Fatal(err)
	}
	bundle, err := openBundle(artifact)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = bundle.Close() }()
	if err := os.Rename(artifact, filepath.Join(dir, "previous.zip")); err != nil {
		t.Fatal(err)
	}
	createZIP(t, artifact, map[string][]byte{"Fauteuil.app/Contents/Info.plist": []byte("different")})
	info, err := readBundleInfo(t.Context(), bundle)
	if err != nil || info.version != "1.5.33" {
		t.Fatalf("read a different bundle after replacement: %+v, %v", info, err)
	}
	sum, err := hashFile(bundle.archive)
	if err != nil || sum.Content != fmt.Sprintf("%x", sha256.Sum256(original)) {
		t.Fatalf("hashed a different archive after replacement: %+v, %v", sum, err)
	}
}
