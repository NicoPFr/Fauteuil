// Package bom inventories Fauteuil distribution artifacts in CycloneDX format.
package bom

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"debug/macho"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"
)

const (
	appID       = "io.github.nicopfr.fauteuil"
	sourceRepo  = "https://github.com/NicoPFr/Fauteuil"
	runtimePath = "Contents/Resources/runtime"
	binaryLimit = 128 << 20
)

type property struct {
	Name  string `json:"name"`
	Value string `json:"value"`
}

type digest struct {
	Algorithm string `json:"alg"`
	Content   string `json:"content"`
}

type licenseExpression struct {
	Expression string `json:"expression"`
}

type externalReference struct {
	Type string `json:"type"`
	URL  string `json:"url"`
}

type occurrence struct {
	Location string `json:"location"`
}

type evidence struct {
	Occurrences []occurrence `json:"occurrences"`
}

type component struct {
	Type       string              `json:"type"`
	Ref        string              `json:"bom-ref"`
	Name       string              `json:"name"`
	Version    string              `json:"version,omitempty"`
	PURL       string              `json:"purl,omitempty"`
	Licenses   []licenseExpression `json:"licenses,omitempty"`
	Hashes     []digest            `json:"hashes,omitempty"`
	References []externalReference `json:"externalReferences,omitempty"`
	Properties []property          `json:"properties,omitempty"`
	Evidence   *evidence           `json:"evidence,omitempty"`
}

type entry struct {
	Ref, Name, Type, Parent, Version, License, File, Source, PURL string
	Properties                                                    []property
}

type dependency struct {
	Ref       string   `json:"ref"`
	DependsOn []string `json:"dependsOn"`
}

type lifecycle struct {
	Phase string `json:"phase"`
}

type metadata struct {
	Timestamp  string      `json:"timestamp"`
	Lifecycles []lifecycle `json:"lifecycles"`
	Component  component   `json:"component"`
}

type composition struct {
	Aggregate  string   `json:"aggregate"`
	Assemblies []string `json:"assemblies"`
}

type document struct {
	Schema       string        `json:"$schema"`
	BOMFormat    string        `json:"bomFormat"`
	SpecVersion  string        `json:"specVersion"`
	Version      int           `json:"version"`
	SerialNumber string        `json:"serialNumber"`
	Metadata     metadata      `json:"metadata"`
	Components   []component   `json:"components"`
	Dependencies []dependency  `json:"dependencies"`
	Compositions []composition `json:"compositions"`
}

type inventory struct {
	bundle       fs.FS
	components   []component
	dependencies map[string][]string
	refs         map[string]bool
}

func (inv *inventory) add(e entry) error {
	if inv.refs[e.Ref] {
		return fmt.Errorf("duplicate SBOM component %q", e.Ref)
	}
	item := component{Type: e.Type, Ref: e.Ref, Name: e.Name, Version: e.Version, PURL: e.PURL, Properties: e.Properties}
	if e.License != "" {
		item.Licenses = []licenseExpression{{e.License}}
	}
	if e.Source != "" {
		item.References = []externalReference{{"vcs", e.Source}}
	}
	if e.File != "" {
		file, err := openRegular(inv.bundle, e.File)
		if err != nil {
			return err
		}
		hash, err := hashFile(file)
		_ = file.Close()
		if err != nil {
			return fmt.Errorf("hash %q: %w", e.File, err)
		}
		item.Hashes = []digest{hash}
		item.Evidence = &evidence{[]occurrence{{e.File}}}
	}
	inv.components = append(inv.components, item)
	inv.dependencies[e.Parent] = append(inv.dependencies[e.Parent], e.Ref)
	inv.refs[e.Ref] = true
	return nil
}

func hashFile(file io.Reader) (digest, error) {
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return digest{}, err
	}
	return digest{"SHA-256", hex.EncodeToString(hash.Sum(nil))}, nil
}

func serialNumber() (string, error) {
	var raw [16]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	raw[6] = raw[6]&0x0f | 0x40
	raw[8] = raw[8]&0x3f | 0x80
	return fmt.Sprintf("urn:uuid:%x-%x-%x-%x-%x", raw[:4], raw[4:6], raw[6:8], raw[8:10], raw[10:]), nil
}

func architectures(data []byte) ([]string, error) {
	var cpus []macho.Cpu
	fat, err := macho.NewFatFile(bytes.NewReader(data))
	if err == nil {
		for _, architecture := range fat.Arches {
			cpus = append(cpus, architecture.Cpu)
		}
	} else if errors.Is(err, macho.ErrNotFat) {
		file, err := macho.NewFile(bytes.NewReader(data))
		if err != nil {
			return nil, err
		}
		cpus = append(cpus, file.Cpu)
	} else {
		return nil, err
	}
	names := make([]string, 0, len(cpus))
	for _, cpu := range cpus {
		switch cpu {
		case macho.CpuArm64:
			names = append(names, "arm64")
		case macho.CpuAmd64:
			names = append(names, "x86_64")
		default:
			return nil, fmt.Errorf("unsupported Fauteuil architecture %s", cpu)
		}
	}
	sort.Strings(names)
	if len(names) == 0 || len(slices.Compact(slices.Clone(names))) != len(names) {
		return nil, errors.New("invalid or duplicate executable architectures")
	}
	return names, nil
}

func create(ctx context.Context, artifact string) (document, error) {
	bundle, err := openBundle(artifact)
	if err != nil {
		return document{}, err
	}
	defer func() { _ = bundle.Close() }()
	info, err := readBundleInfo(ctx, bundle)
	if err != nil {
		return document{}, err
	}
	executable := path.Join("Contents/MacOS", info.executable)
	binary, err := readLimited(bundle, executable, binaryLimit)
	if err != nil {
		return document{}, err
	}
	arch, err := architectures(binary)
	if err != nil {
		return document{}, fmt.Errorf("read executable architectures: %w", err)
	}
	application := component{
		Type: "application", Ref: appID, Name: "Fauteuil", Version: info.version,
		Licenses: []licenseExpression{{"MIT"}}, References: []externalReference{{"vcs", sourceRepo}},
		Properties: []property{{"fauteuil:architectures", strings.Join(arch, ",")},
			{"fauteuil:build", info.build}, {"fauteuil:artifact", filepath.Base(artifact)}},
	}
	if bundle.archive != nil {
		// The central directory, entries and digest refer to the same opened ZIP.
		hash, err := hashFile(bundle.archive)
		if err != nil {
			return document{}, err
		}
		application.Hashes = []digest{hash}
	}
	inv := inventory{bundle: bundle, dependencies: make(map[string][]string), refs: make(map[string]bool)}
	baseComponents := []entry{
		{Ref: "fauteuil:cinema", Name: "Cinema", Type: "file", Parent: appID, File: executable},
		{Ref: "external:macos", Name: "macOS", Type: "operating-system", Parent: appID,
			Properties: []property{{"fauteuil:distribution", "external"}, {"fauteuil:minimum-version", info.minimumOS}}},
	}
	if !info.compiledService {
		baseComponents = append(baseComponents, entry{Ref: "fauteuil:media-scan", Name: "FauteuilMediaScan", Type: "library",
			Parent: appID, Version: info.version, License: "MIT", File: "Contents/Frameworks/FauteuilMediaScan.dylib"})
	}
	for _, item := range baseComponents {
		if err := inv.add(item); err != nil {
			return document{}, err
		}
	}
	if !info.compiledService {
		if err := inv.inspectDownloadSupport(arch, info.version); err != nil {
			return document{}, fmt.Errorf("inventory download support: %w", err)
		}
	}
	runtimes, err := fs.ReadDir(bundle, runtimePath)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return document{}, err
	}
	var packaged []string
	for _, runtime := range runtimes {
		if runtime.IsDir() {
			packaged = append(packaged, runtime.Name())
		}
	}
	if (info.bundledRuntime || info.compiledService || len(packaged) != 0) && !slices.Equal(arch, packaged) {
		return document{}, errors.New("bundled runtime architectures do not match the application")
	}
	distribution := "external-provided-at-runtime"
	if len(packaged) != 0 {
		distribution = "bundled"
	}
	for _, cpu := range packaged {
		if err := inv.inspectRuntime(cpu, info); err != nil {
			return document{}, fmt.Errorf("inventory %s runtime: %w", cpu, err)
		}
	}
	application.Properties = append(application.Properties, property{"fauteuil:runtime", distribution})
	dependencies := make([]dependency, 0, len(inv.dependencies))
	for ref, children := range inv.dependencies {
		sort.Strings(children)
		dependencies = append(dependencies, dependency{ref, children})
	}
	sort.Slice(dependencies, func(i, j int) bool { return dependencies[i].Ref < dependencies[j].Ref })
	serial, err := serialNumber()
	if err != nil {
		return document{}, err
	}
	return document{
		Schema: "https://cyclonedx.org/schema/bom-1.6.schema.json", BOMFormat: "CycloneDX", SpecVersion: "1.6",
		Version: 1, SerialNumber: serial,
		Metadata:   metadata{time.Now().UTC().Format(time.RFC3339), []lifecycle{{"post-build"}}, application},
		Components: inv.components, Dependencies: dependencies,
		Compositions: []composition{{"incomplete_third_party_only", []string{appID}}},
	}, nil
}

// Write inspects a bundle and atomically writes its inventory to a separate file.
func Write(ctx context.Context, artifact, output string) error {
	input, err := filepath.EvalSymlinks(artifact)
	if err != nil {
		return err
	}
	input, err = filepath.Abs(input)
	if err != nil {
		return err
	}
	parent, err := filepath.EvalSymlinks(filepath.Dir(output))
	if err != nil {
		return err
	}
	target, err := filepath.Abs(filepath.Join(parent, filepath.Base(output)))
	if err != nil {
		return err
	}
	if target == input || strings.HasPrefix(target, input+string(os.PathSeparator)) {
		return errors.New("SBOM output must be separate from the input artifact")
	}
	inputInfo, err := os.Stat(input)
	if err != nil {
		return err
	}
	targetInfo, err := os.Lstat(target)
	if err == nil {
		if !targetInfo.Mode().IsRegular() || os.SameFile(inputInfo, targetInfo) {
			return errors.New("SBOM output is not a separate regular file")
		}
	} else if !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	report, err := create(ctx, input)
	if err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(target), ".fauteuil-sbom-*")
	if err != nil {
		return err
	}
	defer func() {
		_ = file.Close()
		_ = os.Remove(file.Name())
	}()
	encoder := json.NewEncoder(file)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(report); err != nil {
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(file.Name(), target)
}
