package distribution

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"debug/macho"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"path"
	"strings"
)

// VerifyCompiledArchive also checks the runtime shipped in a compiled release
// and its file evidence. The build pipeline writes its property list as XML.
func VerifyCompiledArchive(archive, bomName, tag string) (string, error) {
	if bomName == "" {
		return "", errors.New("le SBOM est requis pour vérifier une archive compilée")
	}
	return verifyArchive(archive, bomName, tag, inspectCompiledArchive)
}

func inspectCompiledArchive(file io.ReaderAt, size int64, pkg releasePackage) error {
	archive, err := zip.NewReader(file, size)
	if err != nil {
		return err
	}
	issues, err := auditZIPEntries(archive.File)
	if err != nil {
		return err
	}
	if len(issues) != 0 {
		return fmt.Errorf("%s : %s", issues[0].Path, issues[0].Reason)
	}

	arch, cpu := "x86_64", macho.CpuAmd64
	if pkg.variant == appleSilicon {
		arch, cpu = "arm64", macho.CpuArm64
	}
	const runtimeRoot = "Fauteuil.app/Contents/Resources/runtime/"
	files := make(map[string]*zip.File, len(archive.File))
	for _, entry := range archive.File {
		name := strings.TrimSuffix(entry.Name, "/")
		files[name] = entry
		if rest, ok := strings.CutPrefix(name, runtimeRoot); ok {
			archDir, _, _ := strings.Cut(rest, "/")
			if archDir != arch {
				return fmt.Errorf("architecture de runtime inattendue : %q", archDir)
			}
		}
	}
	plist, err := readCompiledEntry(files, "Contents/Info.plist", 1<<20, false)
	if err != nil {
		return err
	}
	if err := verifyCompiledPlist(plist, pkg); err != nil {
		return err
	}
	var inventory bill
	if err := json.Unmarshal(pkg.bom, &inventory); err != nil {
		return err
	}
	ref := "runtime:" + arch + ":"
	bin := "Contents/Resources/runtime/" + arch + "/bin/"
	for _, tool := range []struct{ file, ref string }{
		{"Contents/MacOS/Cinema", "fauteuil:cinema"},
		{bin + "fauteuil-service", ref + "fauteuil-service"},
		{bin + "ffmpeg", ref + "ffmpeg"},
		{bin + "ffprobe", ref + "ffprobe"},
	} {
		data, err := readCompiledEntry(files, tool.file, 128<<20, true)
		if err != nil {
			return err
		}
		executable, err := macho.NewFile(bytes.NewReader(data))
		if err != nil || executable.Magic != macho.Magic64 || executable.Cpu != cpu || executable.Type != macho.TypeExec {
			return fmt.Errorf("%s : exécutable Mach-O %s attendu", tool.file, arch)
		}
		if err := verifyExecutableEvidence(inventory.Components, tool.file, tool.ref, data); err != nil {
			return err
		}
	}
	return nil
}

func readCompiledEntry(files map[string]*zip.File, relativePath string, limit int64, executable bool) ([]byte, error) {
	name := "Fauteuil.app/" + relativePath
	entry := files[name]
	if entry == nil || !entry.Mode().IsRegular() || entry.UncompressedSize64 > uint64(limit) ||
		(executable && entry.Mode().Perm()&0o111 == 0) {
		return nil, fmt.Errorf("fichier absent ou invalide dans l’archive compilée : %s", relativePath)
	}
	for parent := path.Dir(name); parent != "."; parent = path.Dir(parent) {
		if entry := files[parent]; entry != nil && !entry.FileInfo().IsDir() {
			return nil, fmt.Errorf("répertoire invalide dans l’archive compilée : %s", parent)
		}
	}
	contents, err := entry.Open()
	if err != nil {
		return nil, err
	}
	defer func() { _ = contents.Close() }()
	data, err := readLimited(contents, limit)
	if err != nil {
		return nil, fmt.Errorf("lire %s : %w", relativePath, err)
	}
	return data, nil
}

func verifyCompiledPlist(data []byte, pkg releasePackage) error {
	type field struct {
		XMLName xml.Name
		Text    string `xml:",chardata"`
	}
	var plist struct {
		XMLName      xml.Name `xml:"plist"`
		Dictionaries []struct {
			Entries []field `xml:",any"`
		} `xml:"dict"`
	}
	if err := xml.Unmarshal(data, &plist); err != nil {
		return fmt.Errorf("lire le fichier Info.plist XML : %w", err)
	}
	if len(plist.Dictionaries) != 1 {
		return errors.New("dictionnaire Info.plist absent ou ambigu")
	}
	entries := plist.Dictionaries[0].Entries
	fields := make(map[string]field, len(entries)/2)
	for i := 0; i < len(entries); i += 2 {
		key := entries[i]
		if key.XMLName.Local != "key" || i+1 == len(entries) {
			return errors.New("dictionnaire Info.plist invalide")
		}
		if _, exists := fields[key.Text]; exists {
			return fmt.Errorf("champ Info.plist répété : %q", key.Text)
		}
		fields[key.Text] = entries[i+1]
	}
	version, _, _ := strings.Cut(strings.TrimPrefix(pkg.tag, "v"), "-")
	for _, expected := range []struct{ key, kind, value string }{
		{"CFBundleIdentifier", "string", appID},
		{"CFBundleExecutable", "string", "Cinema"},
		{"CFBundleShortVersionString", "string", version},
		{"CFBundleVersion", "string", pkg.build},
		{"FauteuilBundledRuntime", "true", ""},
		{"FauteuilCompiledService", "true", ""},
	} {
		value := fields[expected.key]
		if value.XMLName != (xml.Name{Local: expected.kind}) || value.Text != expected.value {
			return fmt.Errorf("champ Info.plist incompatible avec la distribution compilée : %s", expected.key)
		}
	}
	return nil
}

func verifyExecutableEvidence(components []component, location, ref string, data []byte) error {
	digest := sha256.Sum256(data)
	found := false
	for _, item := range components {
		if item.Ref != ref {
			continue
		}
		if found || item.sha256() != hex.EncodeToString(digest[:]) || len(item.Evidence.Occurrences) != 1 ||
			item.Evidence.Occurrences[0].Location != location {
			return fmt.Errorf("élément SBOM incompatible avec le fichier %s", location)
		}
		found = true
	}
	if !found {
		return fmt.Errorf("élément SBOM absent pour le fichier %s", location)
	}
	return nil
}
