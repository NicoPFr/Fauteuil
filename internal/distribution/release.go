// Package distribution verifies release archives and their software inventories.
package distribution

import (
	"archive/zip"
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

const appID = "io.github.nicopfr.fauteuil"
const appleSilicon = "Apple-Silicon"
const intel = "Intel"

var (
	releaseVersion = regexp.MustCompile(`^v[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?$`)
	checksumLine   = regexp.MustCompile(`^([[:xdigit:]]{64})[ \t]+\*?(.+)$`)
	sha256Hex      = regexp.MustCompile(`^[a-f0-9]{64}$`)
	uuid           = regexp.MustCompile(`^[[:xdigit:]]{8}(?:-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$`)
)

type component struct {
	Ref        string     `json:"bom-ref"`
	Version    string     `json:"version"`
	Hashes     []hash     `json:"hashes"`
	Properties []property `json:"properties"`
	Evidence   struct {
		Occurrences []struct {
			Location string `json:"location"`
		} `json:"occurrences"`
	} `json:"evidence"`
}

type hash struct {
	Algorithm string `json:"alg"`
	Content   string `json:"content"`
}

type property struct {
	Name  string `json:"name"`
	Value string `json:"value"`
}

type bill struct {
	Format     string      `json:"bomFormat"`
	Serial     string      `json:"serialNumber"`
	Components []component `json:"components"`
	Metadata   struct {
		Component  component `json:"component"`
		Lifecycles []struct {
			Phase string `json:"phase"`
		} `json:"lifecycles"`
	} `json:"metadata"`
}

type releasePackage struct {
	variant    string
	tag        string
	bomName    string
	bom        []byte
	archiveSHA string
	cinemaSHA  string
	build      string
}

func (p releasePackage) versionKey() string {
	return p.tag + "-" + p.variant + "-" + p.archiveSHA
}

func (c component) sha256() string {
	var digest string
	for _, h := range c.Hashes {
		if h.Algorithm == "SHA-256" {
			if digest != "" || !sha256Hex.MatchString(h.Content) {
				return ""
			}
			digest = h.Content
		}
	}
	return digest
}

func readReleasePackage(name, tag string) (releasePackage, error) {
	if !releaseVersion.MatchString(tag) {
		return releasePackage{}, errors.New("RELEASE_TAG doit contenir un numéro de version Fauteuil")
	}
	filename := filepath.Base(name)
	var variant, architecture string
	switch filename {
	case "Fauteuil-macOS-Apple-Silicon.cdx.json":
		variant, architecture = appleSilicon, "arm64"
	case "Fauteuil-macOS-Intel.cdx.json":
		variant, architecture = intel, "x86_64"
	default:
		return releasePackage{}, fmt.Errorf("nom de SBOM inattendu %q", filename)
	}

	payload, err := readFile(name, 16<<20)
	if err != nil {
		return releasePackage{}, err
	}
	var document bill
	if err := json.Unmarshal(payload, &document); err != nil {
		return releasePackage{}, fmt.Errorf("lire le SBOM %s: %w", filename, err)
	}
	c := document.Metadata.Component
	properties := make(map[string]string, len(c.Properties))
	for _, entry := range c.Properties {
		if _, exists := properties[entry.Name]; exists {
			return releasePackage{}, fmt.Errorf("propriété répétée dans %s", filename)
		}
		properties[entry.Name] = entry.Value
	}
	hasPostBuild := slices.ContainsFunc(document.Metadata.Lifecycles, func(lifecycle struct {
		Phase string `json:"phase"`
	}) bool {
		return lifecycle.Phase == "post-build"
	})
	var cinemaSHA string
	for _, executable := range document.Components {
		if executable.Ref == "fauteuil:cinema" {
			if cinemaSHA != "" || executable.sha256() == "" {
				return releasePackage{}, fmt.Errorf("empreinte Cinema ambiguë dans %s", filename)
			}
			cinemaSHA = executable.sha256()
		}
	}
	version, _, _ := strings.Cut(strings.TrimPrefix(tag, "v"), "-")
	archiveSHA := c.sha256()
	if document.Format != "CycloneDX" || !strings.HasPrefix(document.Serial, "urn:uuid:") ||
		!uuid.MatchString(strings.TrimPrefix(document.Serial, "urn:uuid:")) || !hasPostBuild ||
		c.Ref != appID || c.Version != version || properties["fauteuil:runtime"] != "bundled" ||
		properties["fauteuil:architectures"] != architecture ||
		properties["fauteuil:artifact"] != "Fauteuil-macOS-"+variant+".zip" ||
		properties["fauteuil:build"] == "" || archiveSHA == "" || cinemaSHA == "" {
		return releasePackage{}, fmt.Errorf("%s ne décrit pas l’archive de distribution attendue", filename)
	}
	return releasePackage{variant, tag, filename, payload, archiveSHA, cinemaSHA, properties["fauteuil:build"]}, nil
}

func readFile(path string, limit int64) ([]byte, error) {
	in, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer func() { _ = in.Close() }()
	info, err := in.Stat()
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("%s n’est pas un fichier ordinaire", filepath.Base(path))
	}
	return readLimited(in, limit)
}

func readLimited(in io.Reader, limit int64) ([]byte, error) {
	content, err := io.ReadAll(io.LimitReader(in, limit+1))
	if err == nil && int64(len(content)) > limit {
		err = errors.New("taille maximale dépassée")
	}
	return content, err
}

// VerifyArchive checks the named archive against its SHA-256 manifest and optional SBOM.
func VerifyArchive(archive, bomName, tag string) (string, error) {
	return verifyArchive(archive, bomName, tag, nil)
}

func verifyArchive(archive, bomName, tag string, inspect func(io.ReaderAt, int64, releasePackage) error) (string, error) {
	name := filepath.Base(archive)
	manifest, err := readFile(filepath.Join(filepath.Dir(archive), "SHA256SUMS.txt"), 1<<20)
	if err != nil {
		return "", err
	}
	var matches []string
	lines := bufio.NewScanner(strings.NewReader(string(manifest)))
	for lines.Scan() {
		match := checksumLine.FindStringSubmatch(strings.TrimSuffix(lines.Text(), "\r"))
		if match != nil && match[2] == name {
			matches = append(matches, strings.ToLower(match[1]))
		}
	}
	if err := lines.Err(); err != nil {
		return "", err
	}

	if len(matches) != 1 {
		return "", fmt.Errorf("SHA256SUMS.txt doit contenir une seule empreinte pour %s", name)
	}
	file, err := os.Open(archive)
	if err != nil {
		return "", err
	}
	defer func() { _ = file.Close() }()
	info, err := file.Stat()
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() {
		return "", fmt.Errorf("%s n’est pas un fichier ordinaire", name)
	}
	digest := sha256.New()
	if _, err := io.Copy(digest, file); err != nil {
		return "", err
	}
	actual := hex.EncodeToString(digest.Sum(nil))
	if matches[0] != actual {
		return "", fmt.Errorf("l’empreinte de %s diffère du manifeste", name)
	}
	if bomName != "" {
		bom, err := readReleasePackage(bomName, tag)
		if err != nil {
			return "", err
		}
		if name != "Fauteuil-macOS-"+bom.variant+".zip" || bom.archiveSHA != actual {
			return "", fmt.Errorf("%s décrit une autre archive", bom.bomName)
		}
		cinemaSHA, err := archiveCinemaDigest(file, info.Size())
		if err != nil {
			return "", err
		}
		if cinemaSHA != bom.cinemaSHA {
			return "", fmt.Errorf("%s contient une autre empreinte Cinema", bom.bomName)
		}
		if inspect != nil {
			if err := inspect(file, info.Size(), bom); err != nil {
				return "", err
			}
		}
	}
	return actual, nil
}

func archiveCinemaDigest(file io.ReaderAt, size int64) (string, error) {
	const maxExecutableSize = 128 << 20
	archive, err := zip.NewReader(file, size)
	if err != nil {
		return "", fmt.Errorf("ouvrir l’archive de distribution: %w", err)
	}
	var cinema *zip.File
	for _, entry := range archive.File {
		root, member, _ := strings.Cut(entry.Name, "/")
		if path.Ext(root) != ".app" || member != "Contents/MacOS/Cinema" {
			continue
		}
		if cinema != nil {
			return "", errors.New("plusieurs exécutables Cinema dans l’archive")
		}
		cinema = entry
	}
	if cinema == nil || !cinema.Mode().IsRegular() || cinema.UncompressedSize64 > maxExecutableSize {
		return "", errors.New("exécutable Cinema absent ou invalide dans l’archive")
	}
	member, err := cinema.Open()
	if err != nil {
		return "", err
	}
	defer func() { _ = member.Close() }()
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(member, maxExecutableSize+1))
	if err != nil {
		return "", err
	}
	if n == 0 || n > maxExecutableSize || uint64(n) != cinema.UncompressedSize64 {
		return "", errors.New("taille de l’exécutable Cinema incohérente")
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func readReleasePackages(directory, tag string) ([]releasePackage, error) {
	packages := make([]releasePackage, 0, 2)
	for _, variant := range []string{appleSilicon, intel} {
		pkg, err := readReleasePackage(filepath.Join(directory, "Fauteuil-macOS-"+variant+".cdx.json"), tag)
		if err != nil {
			return nil, err
		}
		packages = append(packages, pkg)
	}
	return packages, nil
}
