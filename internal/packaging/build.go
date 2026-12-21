// Package packaging builds and verifies the compiled Fauteuil macOS bundle.
package packaging

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"

	"github.com/NicoPFr/Fauteuil/internal/distribution"
)

type Options struct {
	Project, Output, Architecture, Runtime, OAuth string
}

type target struct {
	macos string
	goCPU string
}

func targets(architecture string) ([]target, error) {
	arm, intel := target{"arm64", "arm64"}, target{"x86_64", "amd64"}
	if architecture == "native" {
		architecture = runtime.GOARCH
		if architecture == "amd64" {
			architecture = intel.macos
		}
	}
	switch architecture {
	case arm.macos:
		return []target{arm}, nil
	case intel.macos:
		return []target{intel}, nil
	case "universal":
		return []target{arm, intel}, nil
	default:
		return nil, fmt.Errorf("architecture macOS inconnue %q", architecture)
	}
}

func run(ctx context.Context, directory string, environment []string, name string, args ...string) error {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Dir, cmd.Env = directory, environment
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("%s: %w", filepath.Base(name), err)
	}
	return nil
}

func verifySystemLibraries(ctx context.Context, binary string) error {
	list, err := exec.CommandContext(ctx, "/usr/bin/otool", "-L", binary).Output()
	if err != nil {
		return fmt.Errorf("dépendances de %s: %w", filepath.Base(binary), err)
	}
	for _, line := range strings.Split(string(list), "\n") {
		if !strings.HasPrefix(line, "\t") {
			continue
		}
		parts := strings.Fields(line)
		if len(parts) != 0 && !strings.HasPrefix(parts[0], "/usr/lib/") &&
			!strings.HasPrefix(parts[0], "/System/Library/") {
			return fmt.Errorf("%s dépend d’une bibliothèque extérieure au système: %s", filepath.Base(binary), parts[0])
		}
	}
	return nil
}

func copyFile(source, destination string, mode os.FileMode) error {
	info, err := os.Lstat(source)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("ressource inattendue %q", filepath.Base(source))
	}
	in, err := os.Open(source)
	if err != nil {
		return err
	}
	defer func() { _ = in.Close() }()
	out, err := os.OpenFile(destination, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	_, copyErr := io.Copy(out, in)
	return errors.Join(copyErr, out.Close())
}

func makeResources(project, resources, oauth string) error {
	branding := filepath.Join(project, "branding")
	for _, file := range []string{"Fauteuil.icns", "foyer-fauteuil.jpg", "salle-fauteuil.jpg", "velours-projection.jpg",
		"rideau-fauteuil.jpg", "ouverture-fauteuil.jpg", "ouverture-fauteuil.mp4"} {
		if err := copyFile(filepath.Join(branding, file), filepath.Join(resources, file), 0o644); err != nil {
			return err
		}
	}
	for _, directory := range []string{"seasons", "seasonal-icons"} {
		targetDir := filepath.Join(resources, directory)
		if err := os.Mkdir(targetDir, 0o755); err != nil {
			return err
		}
		for _, season := range []string{"hiver", "printemps", "paques", "ete", "musique", "automne", "halloween", "noel", "reveillon"} {
			extensions := []string{".webp"}
			if directory == "seasons" {
				extensions = []string{".jpg", ".m4a"}
			}
			for _, ext := range extensions {
				file := season + ext
				if err := copyFile(filepath.Join(branding, directory, file), filepath.Join(targetDir, file), 0o644); err != nil {
					return err
				}
			}
		}
	}
	if oauth != "" {
		return CopyDesktopOAuth(oauth, filepath.Join(resources, "google-oauth-desktop.json"))
	}
	return nil
}

var (
	desktopID     = regexp.MustCompile(`^[A-Za-z0-9_-]{1,200}\.apps\.googleusercontent\.com$`)
	desktopSecret = regexp.MustCompile(`^[A-Za-z0-9_-]{1,200}$`)
)

// CopyDesktopOAuth writes the two fields needed by the macOS desktop client.
func CopyDesktopOAuth(source, destination string) error {
	file, err := os.Open(source)
	if err != nil {
		return err
	}
	defer func() { _ = file.Close() }()
	data, err := io.ReadAll(io.LimitReader(file, 64<<10+1))
	if err != nil {
		return err
	}
	var client struct {
		Installed struct {
			ID     string `json:"client_id"`
			Secret string `json:"client_secret"`
		} `json:"installed"`
	}
	if len(data) > 64<<10 || json.Unmarshal(data, &client) != nil ||
		!desktopID.MatchString(client.Installed.ID) || !desktopSecret.MatchString(client.Installed.Secret) {
		return errors.New("le build exige un client OAuth Google de type Application de bureau")
	}
	result, err := json.Marshal(client)
	if err != nil {
		return err
	}
	return os.WriteFile(destination, result, 0o600)
}

func prepareRuntime(ctx context.Context, project, source, resources string, cpu target) error {
	runtimePath := filepath.Join(resources, "runtime", cpu.macos)
	bin := filepath.Join(runtimePath, "bin")
	if err := os.MkdirAll(bin, 0o755); err != nil {
		return err
	}
	input := filepath.Join(source, cpu.macos)
	for _, license := range []string{"COPYING.LGPLv2.1", "COPYING.LGPLv3", "LICENSE.md", "FFmpeg-SOURCES.txt"} {
		if err := copyFile(filepath.Join(input, license), filepath.Join(runtimePath, license), 0o644); err != nil {
			return err
		}
	}
	for _, binary := range []string{"ffmpeg", "ffprobe"} {
		output := filepath.Join(bin, binary)
		if err := copyFile(filepath.Join(input, "bin", binary), output, 0o755); err != nil {
			return err
		}
		if err := run(ctx, project, nil, "/usr/bin/lipo", output, "-verify_arch", cpu.macos); err != nil {
			return err
		}
	}
	env := append(os.Environ(), "GOOS=darwin", "GOARCH="+cpu.goCPU, "CGO_ENABLED=1", "CC=/usr/bin/clang",
		"CGO_CFLAGS=-mmacosx-version-min=13.0", "CGO_LDFLAGS=-mmacosx-version-min=13.0",
		"CGO_CPPFLAGS=", "CGO_CXXFLAGS=", "PKG_CONFIG_PATH=", "GOWORK=off", "GOFLAGS=")
	goCommand, err := exec.LookPath("go")
	if err != nil {
		return err
	}
	if err := run(ctx, project, env, goCommand,
		"build", "-mod=readonly", "-trimpath", "-o", filepath.Join(bin, "fauteuil-service"), "./cmd/fauteuil-service"); err != nil {
		return err
	}
	for _, binary := range []string{"ffmpeg", "ffprobe", "fauteuil-service"} {
		file := filepath.Join(bin, binary)
		if err := verifySystemLibraries(ctx, file); err != nil {
			return err
		}
		if err := run(ctx, project, nil, "/usr/bin/codesign", "--force", "--sign", "-", file); err != nil {
			return err
		}
	}
	return nil
}

func buildWindow(ctx context.Context, project, stage, executable string, cpus []target) error {
	swiftSources, err := filepath.Glob(filepath.Join(project, "app", "macos", "*.swift"))
	if err != nil {
		return err
	}
	if len(swiftSources) == 0 {
		return errors.New("sources du lecteur macOS manquantes")
	}
	var executables []string
	for _, cpu := range cpus {
		output := filepath.Join(stage, "Cinema-"+cpu.macos)
		args := []string{"swiftc", "-parse-as-library", "-O", "-target", cpu.macos + "-apple-macos13.0",
			"-D", "FAUTEUIL_COMPILED_BACKEND", "-framework", "AppKit", "-framework", "SwiftUI", "-framework", "AVKit",
			"-o", output}
		if err := run(ctx, project, nil, "/usr/bin/xcrun", append(args, swiftSources...)...); err != nil {
			return err
		}
		executables = append(executables, output)
	}
	if len(executables) == 1 {
		return os.Rename(executables[0], executable)
	}
	args := append([]string{"-create", "-output", executable}, executables...)
	return run(ctx, project, nil, "/usr/bin/lipo", args...)
}

// Build prepares a complete bundle in a sibling temporary directory before publishing it.
func Build(ctx context.Context, options Options) error {
	if runtime.GOOS != "darwin" {
		return errors.New("le bundle doit être compilé avec Xcode sur macOS")
	}
	if options.Runtime == "" {
		return errors.New("indique la racine des outils FFmpeg avec -ffmpeg-runtime")
	}
	if os.Getenv("FAUTEUIL_REQUIRE_GOOGLE_CLIENT") == "1" && options.OAuth == "" {
		return errors.New("un client OAuth Google est requis pour cette distribution")
	}
	cpus, err := targets(options.Architecture)
	if err != nil {
		return err
	}
	project, err := filepath.Abs(options.Project)
	if err != nil {
		return err
	}
	output, err := filepath.Abs(options.Output)
	if err != nil {
		return err
	}
	if filepath.Ext(output) != ".app" {
		return errors.New("le nom de sortie doit se terminer par .app")
	}
	parent := filepath.Dir(output)
	if err := os.MkdirAll(parent, 0o755); err != nil {
		return err
	}
	stage, err := os.MkdirTemp(parent, ".fauteuil-compiled-*")
	if err != nil {
		return err
	}
	defer func() { _ = os.RemoveAll(stage) }()
	app := filepath.Join(stage, "Fauteuil.app")
	contents := filepath.Join(app, "Contents")
	resources := filepath.Join(contents, "Resources")
	macos := filepath.Join(contents, "MacOS")
	for _, dir := range []string{resources, macos} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	plist := filepath.Join(contents, "Info.plist")
	if err := copyFile(filepath.Join(project, "app/macos/Info.plist"), plist, 0o644); err != nil {
		return err
	}
	for _, key := range []string{"FauteuilBundledRuntime", "FauteuilCompiledService"} {
		if err := run(ctx, project, nil, "/usr/libexec/PlistBuddy", "-c", "Add :"+key+" bool true", plist); err != nil {
			return err
		}
	}
	if err := makeResources(project, resources, options.OAuth); err != nil {
		return err
	}
	for _, cpu := range cpus {
		if err := prepareRuntime(ctx, project, options.Runtime, resources, cpu); err != nil {
			return err
		}
	}
	if err := buildWindow(ctx, project, stage, filepath.Join(macos, "Cinema"), cpus); err != nil {
		return err
	}
	if err := run(ctx, project, nil, "/usr/bin/codesign", "--force", "--sign", "-", app); err != nil {
		return err
	}
	if err := run(ctx, project, nil, "/usr/bin/codesign", "--verify", "--deep", "--strict", app); err != nil {
		return err
	}
	issues, err := distribution.AuditBundle(app)
	if err != nil {
		return err
	}
	if len(issues) != 0 {
		return fmt.Errorf("bundle compilé non conforme: %s (%s)", strings.TrimSpace(issues[0].Path), issues[0].Reason)
	}
	return publishBundle(ctx, app, output)
}
