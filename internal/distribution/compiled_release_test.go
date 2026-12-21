package distribution

import (
	"crypto/sha256"
	"debug/macho"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const releasePlist = `<?xml version="1.0"?>
<plist version="1.0"><dict>
	<key>CFBundleIdentifier</key><string>io.github.nicopfr.fauteuil</string>
	<key>CFBundleExecutable</key><string>Cinema</string>
	<key>CFBundleShortVersionString</key><string>1.5.33</string>
	<key>CFBundleVersion</key><string>69</string>
	<key>FauteuilBundledRuntime</key><true/>
	<key>FauteuilCompiledService</key><true/>
	<key>CFBundleURLTypes</key><array><dict>
		<key>CFBundleIdentifier</key><string>nested.metadata</string>
	</dict></array>
</dict></plist>`

func testMachO(cpu macho.Cpu) []byte {
	header := make([]byte, 32)
	binary.LittleEndian.PutUint32(header[0:4], macho.Magic64)
	binary.LittleEndian.PutUint32(header[4:8], uint32(cpu))
	binary.LittleEndian.PutUint32(header[12:16], uint32(macho.TypeExec))
	return header
}

type compiledReleaseFixture struct {
	arch, variant                    string
	plist, cinema, service           zipEntry
	ffmpeg, ffprobe                  zipEntry
	omitEvidence, mismatchedEvidence string
	wrongEvidenceLocation            string
}

func newCompiledReleaseFixture(arch, variant string, cpu macho.Cpu) compiledReleaseFixture {
	bin := "Fauteuil.app/Contents/Resources/runtime/" + arch + "/bin/"
	return compiledReleaseFixture{
		arch: arch, variant: variant,
		plist:   zipEntry{"Fauteuil.app/Contents/Info.plist", 0o644, []byte(releasePlist)},
		cinema:  zipEntry{"Fauteuil.app/Contents/MacOS/Cinema", 0o755, testMachO(cpu)},
		service: zipEntry{bin + "fauteuil-service", 0o755, testMachO(cpu)},
		ffmpeg:  zipEntry{bin + "ffmpeg", 0o755, testMachO(cpu)},
		ffprobe: zipEntry{bin + "ffprobe", 0o755, testMachO(cpu)},
	}
}

func (f compiledReleaseFixture) archive(t *testing.T) (archive, sbom, digest string) {
	t.Helper()
	files := []zipEntry{f.plist, f.cinema}
	for _, file := range []zipEntry{f.service, f.ffmpeg, f.ffprobe} {
		if file.name != "" {
			files = append(files, file)
		}
	}
	payload, err := os.ReadFile(zipFixture(t, files...))
	if err != nil {
		t.Fatal(err)
	}
	digest = fmt.Sprintf("%x", sha256.Sum256(payload))
	dir := t.TempDir()
	name := "Fauteuil-macOS-" + f.variant
	archive = filepath.Join(dir, name+".zip")
	sbom = filepath.Join(dir, name+".cdx.json")
	writeFixture(t, archive, payload, 0o600)
	writeFixture(t, filepath.Join(dir, "SHA256SUMS.txt"), []byte(digest+"  "+filepath.Base(archive)+"\n"), 0o600)

	library := "runtime:" + f.arch + ":"
	var components []map[string]any
	for ref, file := range map[string]zipEntry{
		"fauteuil:cinema": f.cinema, library + "fauteuil-service": f.service,
		library + "ffmpeg": f.ffmpeg, library + "ffprobe": f.ffprobe,
	} {
		if ref == f.omitEvidence {
			continue
		}
		fileHash := fmt.Sprintf("%x", sha256.Sum256(file.data))
		if ref == f.mismatchedEvidence {
			fileHash = digest
		}
		location := strings.TrimPrefix(file.name, "Fauteuil.app/")
		if ref == f.wrongEvidenceLocation {
			location += ".old"
		}
		components = append(components, map[string]any{
			"bom-ref": ref, "hashes": []hash{{"SHA-256", fileHash}},
			"evidence": map[string]any{"occurrences": []map[string]string{{"location": location}}},
		})
	}
	document, err := json.Marshal(map[string]any{
		"bomFormat": "CycloneDX", "serialNumber": "urn:uuid:e17cb32c-68ba-4328-916d-94d1ed6db595",
		"metadata": map[string]any{
			"lifecycles": []map[string]string{{"phase": "post-build"}},
			"component": component{
				Ref: appID, Version: "1.5.33", Hashes: []hash{{"SHA-256", digest}},
				Properties: []property{{"fauteuil:runtime", "bundled"}, {"fauteuil:artifact", filepath.Base(archive)},
					{"fauteuil:architectures", f.arch}, {"fauteuil:build", "69"}},
			},
		},
		"components": components,
	})
	if err != nil {
		t.Fatal(err)
	}
	writeFixture(t, sbom, document, 0o600)
	return archive, sbom, digest
}

func TestVerifyCompiledArchive(t *testing.T) {
	for _, fixture := range []compiledReleaseFixture{
		newCompiledReleaseFixture("arm64", appleSilicon, macho.CpuArm64),
		newCompiledReleaseFixture("x86_64", intel, macho.CpuAmd64),
	} {
		t.Run(fixture.variant, func(t *testing.T) {
			archive, sbom, want := fixture.archive(t)
			got, err := VerifyCompiledArchive(archive, sbom, "v1.5.33")
			if err != nil || got != want {
				t.Fatalf("empreinte %s, erreur %v", got, err)
			}
			if _, err := VerifyCompiledArchive(archive, "", "v1.5.33"); err == nil {
				t.Fatal("le SBOM doit être fourni")
			}
		})
	}
}

func TestVerifyCompiledArchiveRejectsInvalidContract(t *testing.T) {
	replaceField := func(old, replacement string) func(*compiledReleaseFixture) {
		return func(f *compiledReleaseFixture) {
			f.plist.data = []byte(strings.Replace(string(f.plist.data), old, replacement, 1))
		}
	}
	for _, tt := range []struct {
		name, want string
		edit       func(*compiledReleaseFixture)
	}{
		{"legacy marker", "FauteuilCompiledService", replaceField("FauteuilCompiledService</key><true/>", "FauteuilCompiledService</key><false/>")},
		{"missing runtime marker", "FauteuilBundledRuntime", replaceField("<key>FauteuilBundledRuntime</key><true/>", "")},
		{"wrong app id", "CFBundleIdentifier", replaceField(appID, "example.incompatible")},
		{"wrong version", "CFBundleShortVersionString", replaceField("1.5.33", "1.5.34")},
		{"wrong build", "CFBundleVersion", replaceField("<string>69</string>", "<string>70</string>")},
		{"missing service", "bin/fauteuil-service", func(f *compiledReleaseFixture) { f.service.name = "" }},
		{"non-executable FFmpeg", "bin/ffmpeg", func(f *compiledReleaseFixture) { f.ffmpeg.mode = 0o644 }},
		{"wrong FFprobe architecture", "Mach-O x86_64", func(f *compiledReleaseFixture) { f.ffprobe.data = testMachO(macho.CpuArm64) }},
		{"missing SBOM component", "SBOM absent", func(f *compiledReleaseFixture) { f.omitEvidence = "runtime:x86_64:ffprobe" }},
		{"wrong SBOM hash", "SBOM incompatible", func(f *compiledReleaseFixture) { f.mismatchedEvidence = "runtime:x86_64:ffmpeg" }},
		{"wrong SBOM location", "SBOM incompatible", func(f *compiledReleaseFixture) { f.wrongEvidenceLocation = "runtime:x86_64:fauteuil-service" }},
	} {
		t.Run(tt.name, func(t *testing.T) {
			fixture := newCompiledReleaseFixture("x86_64", intel, macho.CpuAmd64)
			tt.edit(&fixture)
			archive, sbom, _ := fixture.archive(t)
			if _, err := VerifyArchive(archive, sbom, "v1.5.33"); err != nil {
				t.Fatalf("la vérification historique a changé : %v", err)
			}
			if _, err := VerifyCompiledArchive(archive, sbom, "v1.5.33"); err == nil || !strings.Contains(err.Error(), tt.want) {
				t.Fatalf("erreur %v, résultat attendu : %s", err, tt.want)
			}
		})
	}
}
