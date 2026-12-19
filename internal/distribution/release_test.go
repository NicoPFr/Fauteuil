package distribution

import (
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeFixture(t *testing.T, name string, contents []byte, mode os.FileMode) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(name), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(name, contents, mode); err != nil {
		t.Fatal(err)
	}
}

func TestVerifyArchive(t *testing.T) {
	dir := t.TempDir()
	archive := filepath.Join(dir, "Fauteuil-macOS-Intel.zip")
	bom := filepath.Join(dir, "Fauteuil-macOS-Intel.cdx.json")
	checksums := filepath.Join(dir, "SHA256SUMS.txt")
	payload, err := os.ReadFile(zipFixture(t, zipEntry{"Fauteuil.app/Contents/MacOS/Cinema", 0o700, nativeHeader}))
	if err != nil {
		t.Fatal(err)
	}
	digest := fmt.Sprintf("%x", sha256.Sum256(payload))
	cinemaSHA := fmt.Sprintf("%x", sha256.Sum256(nativeHeader))
	line := digest + "  " + filepath.Base(archive) + "\n"
	writeFixture(t, archive, payload, 0o600)
	writeFixture(t, checksums, []byte(line), 0o600)
	document := fmt.Sprintf(`{
		"bomFormat":"CycloneDX","serialNumber":"urn:uuid:e17cb32c-68ba-4328-916d-94d1ed6db595",
		"metadata":{"lifecycles":[{"phase":"post-build"}],"component":{
			"bom-ref":"io.github.nicopfr.fauteuil","version":"1.5.33",
			"hashes":[{"alg":"SHA-256","content":%q}],
			"properties":[{"name":"fauteuil:runtime","value":"bundled"},
				{"name":"fauteuil:artifact","value":"Fauteuil-macOS-Intel.zip"},
				{"name":"fauteuil:architectures","value":"x86_64"},
				{"name":"fauteuil:build","value":"69"}]}},
		"components":[{"bom-ref":"fauteuil:cinema","hashes":[{"alg":"SHA-256","content":%q}]}]
	}`, digest, cinemaSHA)
	writeFixture(t, bom, []byte(document), 0o600)

	got, err := VerifyArchive(archive, bom, "v1.5.33")
	if err != nil || got != digest {
		t.Fatalf("empreinte %s, erreur %v", got, err)
	}
	if _, err := VerifyArchive(archive, bom, "v1.5.34"); err == nil {
		t.Fatal("le SBOM a été accepté pour une autre version")
	}
	writeFixture(t, bom, []byte(strings.Replace(document, cinemaSHA, digest, 1)), 0o600)
	if _, err := VerifyArchive(archive, bom, "v1.5.33"); err == nil {
		t.Fatal("une autre empreinte Cinema a été acceptée")
	}
	writeFixture(t, bom, []byte(document), 0o600)
	writeFixture(t, checksums, []byte(line+line), 0o600)
	if _, err := VerifyArchive(archive, "", ""); err == nil {
		t.Fatal("une empreinte dupliquée a été acceptée")
	}
	writeFixture(t, checksums, []byte(line), 0o600)
	writeFixture(t, archive, []byte("archive modifiée"), 0o600)
	if _, err := VerifyArchive(archive, bom, "v1.5.33"); err == nil {
		t.Fatal("une archive modifiée a été acceptée")
	}
}
