package bom

import (
	"archive/zip"
	"bytes"
	"debug/buildinfo"
	"debug/macho"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/mail"
	"net/url"
	"path"
	"regexp"
	"slices"
	"strings"
)

var (
	ffmpegVersion     = regexp.MustCompile(`(?m)^FFmpeg ([^\s]+)`)
	pythonVersion     = regexp.MustCompile(`(?m)^#define\s+PY_VERSION\s+"([^"]+)"`)
	opensslVersion    = regexp.MustCompile(`OpenSSL (\d+\.\d+\.\d+[a-z]?) \d{1,2} [A-Z][a-z]+ \d{4}`)
	denoVersion       = regexp.MustCompile(`deno-desktop/(\d+\.\d+\.\d+(?:-[\w.-]+)?)`)
	denoUserAgent     = regexp.MustCompile(`Deno/(\d+\.\d+\.\d+(?:-[\w.-]+)?)Deno/`)
	v8Version         = regexp.MustCompile(`\d+\.\d+\.\d+\.\d+-rusty`)
	denoEngines       = regexp.MustCompile(`(?s)\x00(\d+\.\d+\.\d+)\x00.{0,30}(\d+\.\d+\.\d+\.\d+-rusty).{0,30}(?:aarch64|x86_64)-apple-darwin`)
	embeddedVersion   = regexp.MustCompile(`(?m)^__version__\s*=\s*(?:version\s*=\s*)?['"]([^'"]+)`)
	normalizedPackage = regexp.MustCompile(`[-_.]+`)
	vendorVersion     = regexp.MustCompile(`(?m)^\s*([\w.-]+)==([\w.+!-]+)`)
)

func matchVersion(pattern *regexp.Regexp, data []byte) string {
	match := pattern.FindSubmatch(data)
	if len(match) > 1 {
		return string(match[1])
	}
	return ""
}

func packageURL(kind, name, version string) string {
	if version == "" {
		return ""
	}
	return "pkg:" + kind + "/" + url.PathEscape(name) + "@" + url.PathEscape(version)
}

func (inv *inventory) inspectRuntime(cpu string, info bundleInfo) error {
	root := path.Join(runtimePath, cpu)
	prefix := "runtime:" + cpu
	if info.compiledService {
		if err := inv.inspectService(root, prefix, cpu, info.version); err != nil {
			return err
		}
	}
	for _, legacy := range []struct {
		name string
		read func(string, string) error
	}{
		{"python", inv.inspectPython}, {"bin/deno", inv.inspectDeno}, {"bin/yt-dlp", inv.inspectYTDLP},
	} {
		_, err := fs.Stat(inv.bundle, path.Join(root, legacy.name))
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		if err := legacy.read(root, prefix); err != nil {
			return err
		}
	}
	sources, err := readLimited(inv.bundle, path.Join(root, "FFmpeg-SOURCES.txt"), 1<<20)
	if err != nil {
		return err
	}
	version := matchVersion(ffmpegVersion, sources)
	if version == "" {
		return errors.New("missing version in FFmpeg source manifest")
	}
	for _, name := range []string{"ffmpeg", "ffprobe"} {
		executable := path.Join(root, "bin", name)
		data, err := readLimited(inv.bundle, executable, binaryLimit)
		if err != nil {
			return err
		}
		if !bytes.Contains(data, []byte("\x00"+version+"\x00")) {
			return fmt.Errorf("%s version differs from its manifest", name)
		}
		var license string
		if bytes.Contains(data, []byte("version 2.1 of the License")) {
			license = "LGPL-2.1-or-later"
		}
		if err := inv.add(entry{Ref: prefix + ":" + name, Name: name, Type: "application", Parent: appID,
			Version: version, License: license, File: executable, Source: "https://git.ffmpeg.org/ffmpeg.git",
			PURL: packageURL("generic", "ffmpeg", version)}); err != nil {
			return err
		}
	}
	return nil
}

func (inv *inventory) inspectService(root, prefix, cpu, version string) error {
	executable := path.Join(root, "bin/fauteuil-service")
	data, err := readLimited(inv.bundle, executable, binaryLimit)
	if err != nil {
		return err
	}
	arch, err := architectures(data)
	if err != nil || len(arch) != 1 || arch[0] != cpu {
		return errors.New("architecture du service compilé incohérente")
	}
	info, err := buildinfo.Read(bytes.NewReader(data))
	if err != nil || info.Path != "github.com/NicoPFr/Fauteuil/cmd/fauteuil-service" {
		return errors.New("métadonnées Go du service Fauteuil introuvables")
	}
	service := prefix + ":fauteuil-service"
	if err := inv.add(entry{Ref: service, Name: "fauteuil-service", Type: "application", Parent: appID,
		Version: version, License: "MIT", Source: sourceRepo, File: executable}); err != nil {
		return err
	}
	goVersion := strings.TrimPrefix(info.GoVersion, "go")
	if err := inv.add(entry{Ref: prefix + ":go", Name: "Go standard library", Type: "library", Parent: service,
		Version: goVersion, License: "BSD-3-Clause", PURL: packageURL("golang", "stdlib", goVersion)}); err != nil {
		return err
	}
	for _, module := range info.Deps {
		if module.Replace != nil {
			module = module.Replace
		}
		component := entry{Ref: prefix + ":go:" + module.Path, Name: module.Path, Type: "library",
			Parent: service, Version: module.Version}
		if module.Version != "" {
			component.PURL = "pkg:golang/" + module.Path + "@" + url.PathEscape(module.Version)
		}
		if err := inv.add(component); err != nil {
			return err
		}
	}
	file, err := macho.NewFile(bytes.NewReader(data))
	if err != nil {
		return err
	}
	libraries, err := file.ImportedLibraries()
	if err != nil {
		return err
	}
	for _, dependency := range libraries {
		if strings.HasPrefix(path.Base(dependency), "libsqlite3.") {
			return inv.add(entry{Ref: prefix + ":sqlite", Name: "SQLite", Type: "library", Parent: service,
				License: "blessing", Properties: []property{{"fauteuil:distribution", "external"}}})
		}
	}
	if sqlite := symbolString(file, data, "_sqlite3_version"); sqlite != "" {
		return inv.add(entry{Ref: prefix + ":sqlite", Name: "SQLite", Type: "library", Parent: service,
			Version: sqlite, License: "blessing", PURL: packageURL("generic", "sqlite", sqlite)})
	}
	return nil
}

const downloadSupportPath = "Contents/Resources/downloader/fauteuil-download-support"

func (inv *inventory) inspectDownloadSupport(appArchitectures []string, version string) error {
	data, err := readLimited(inv.bundle, downloadSupportPath, binaryLimit)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	arch, err := architectures(data)
	if err != nil {
		return err
	}
	if !slices.Equal(arch, appArchitectures) {
		return errors.New("download support architectures do not match the application")
	}
	goVersion, err := downloadSupportGoVersion(data)
	if err != nil {
		return err
	}
	const ref = "fauteuil:download-support"
	if err := inv.add(entry{Ref: ref, Name: "fauteuil-download-support", Type: "application", Parent: appID,
		Version: version, License: "MIT", Source: sourceRepo, File: downloadSupportPath,
		Properties: []property{{"fauteuil:architectures", strings.Join(arch, ",")}}}); err != nil {
		return err
	}
	return inv.add(entry{Ref: ref + ":go", Name: "Go standard library", Type: "library", Parent: ref,
		Version: goVersion, License: "BSD-3-Clause", PURL: packageURL("golang", "stdlib", goVersion)})
}

func downloadSupportGoVersion(data []byte) (string, error) {
	input := bytes.NewReader(data)
	var readers []io.ReaderAt
	fat, err := macho.NewFatFile(input)
	switch {
	case err == nil:
		for _, arch := range fat.Arches {
			readers = append(readers, io.NewSectionReader(input, int64(arch.Offset), int64(arch.Size)))
		}
	case errors.Is(err, macho.ErrNotFat):
		readers = append(readers, input)
	default:
		return "", err
	}
	var version string
	for _, reader := range readers {
		info, err := buildinfo.Read(reader)
		if err != nil || info.Path != "github.com/NicoPFr/Fauteuil/cmd/fauteuil-download-support" || info.GoVersion == "" {
			return "", errors.New("missing Go metadata for the Fauteuil download support binary")
		}
		if version != "" && info.GoVersion != version {
			return "", errors.New("download support architectures use different Go versions")
		}
		version = info.GoVersion
	}
	return strings.TrimPrefix(version, "go"), nil
}

func (inv *inventory) inspectPython(root, prefix string) error {
	headers, err := fs.Glob(inv.bundle, path.Join(root, "python/include/python*/patchlevel.h"))
	if err != nil || len(headers) != 1 {
		return errors.New("expected one legacy Python version header")
	}
	header, err := readLimited(inv.bundle, headers[0], 1<<20)
	if err != nil {
		return err
	}
	version := matchVersion(pythonVersion, header)
	majorMinor := path.Base(path.Dir(headers[0]))
	if !strings.HasPrefix(majorMinor, "python") || !strings.HasPrefix("python"+version, majorMinor+".") {
		return errors.New("invalid legacy Python version header")
	}
	pythonRef := prefix + ":python"
	if err := inv.add(entry{Ref: pythonRef, Name: "CPython", Type: "application", Parent: appID,
		Version: version, License: "PSF-2.0", File: path.Join(root, "python/bin", majorMinor),
		Source: "https://github.com/astral-sh/python-build-standalone"}); err != nil {
		return err
	}
	shared := path.Join(root, "python/lib/lib"+majorMinor+".dylib")
	if err := inv.add(entry{Ref: prefix + ":libpython", Name: "libpython", Type: "library", Parent: pythonRef,
		Version: version, License: "PSF-2.0", File: shared}); err != nil {
		return err
	}
	binary, err := readLimited(inv.bundle, shared, binaryLimit)
	if err != nil {
		return err
	}
	file, err := macho.NewFile(bytes.NewReader(binary))
	if err != nil {
		return err
	}
	openssl := matchVersion(opensslVersion, binary)
	sqlite := symbolString(file, binary, "_sqlite3_version")
	opensslLicense := ""
	if strings.HasPrefix(openssl, "3.") {
		opensslLicense = "Apache-2.0"
	}
	for _, item := range []entry{
		{Ref: prefix + ":openssl", Name: "OpenSSL", Type: "library", Parent: pythonRef,
			Version: openssl, License: opensslLicense, PURL: packageURL("generic", "openssl", openssl)},
		{Ref: prefix + ":sqlite", Name: "SQLite", Type: "library", Parent: pythonRef,
			Version: sqlite, License: "blessing", PURL: packageURL("generic", "sqlite", sqlite)},
		{Ref: prefix + ":zlib", Name: "zlib", Type: "library", Parent: pythonRef, License: "Zlib",
			Properties: linkedZlib(file)},
	} {
		if err := inv.add(item); err != nil {
			return err
		}
	}
	for _, library := range []struct{ key, name, glob string }{
		{"tcl", "Tcl", "libtcl[0-9.]*.dylib"}, {"tk", "Tk", "libtcl*tk*.dylib"},
	} {
		files, err := fs.Glob(inv.bundle, path.Join(root, "python/lib", library.glob))
		if err != nil {
			return err
		}
		for _, name := range files {
			if library.key == "tcl" && strings.Contains(path.Base(name), "tk") {
				continue
			}
			data, err := readLimited(inv.bundle, name, binaryLimit)
			if err != nil {
				return err
			}
			version, err := dylibVersion(data)
			if err != nil {
				return err
			}
			if err := inv.add(entry{Ref: prefix + ":" + library.key, Name: library.name, Type: "library",
				Parent: pythonRef, File: name, Version: version,
				PURL: packageURL("generic", library.key, version)}); err != nil {
				return err
			}
		}
	}
	return inv.inspectPythonPackages(root, prefix, pythonRef)
}

func symbolString(file *macho.File, data []byte, name string) string {
	if file.Symtab == nil {
		return ""
	}
	for _, sym := range file.Symtab.Syms {
		if sym.Name != name || sym.Sect == 0 || int(sym.Sect) > len(file.Sections) {
			continue
		}
		section := file.Sections[sym.Sect-1]
		if sym.Value < section.Addr {
			return ""
		}
		delta := sym.Value - section.Addr
		if delta >= section.Size || delta >= uint64(len(data)) || uint64(section.Offset)+delta >= uint64(len(data)) {
			return ""
		}
		start := uint64(section.Offset) + delta
		end := min(start+128, uint64(len(data)))
		text, _, zero := bytes.Cut(data[start:end], []byte{0})
		if zero && len(text) > 0 {
			return string(text)
		}
	}
	return ""
}

func linkedZlib(file *macho.File) []property {
	for _, load := range file.Loads {
		if dependency, ok := load.(*macho.Dylib); ok && strings.HasPrefix(dependency.Name, "/usr/lib/libz.") {
			return []property{{"fauteuil:distribution", "external"},
				{"fauteuil:linked-version", formatMachVersion(dependency.CurrentVersion)}}
		}
	}
	return nil
}

func dylibVersion(data []byte) (string, error) {
	file, err := macho.NewFile(bytes.NewReader(data))
	if err != nil {
		return "", err
	}
	for _, load := range file.Loads {
		raw := load.Raw()
		const dylibID = 0xd
		if len(raw) >= 24 && file.ByteOrder.Uint32(raw[:4]) == dylibID {
			return formatMachVersion(file.ByteOrder.Uint32(raw[16:20])), nil
		}
	}
	return "", nil
}

func formatMachVersion(version uint32) string {
	// Mach-O stores a 16-bit major, an 8-bit minor and an 8-bit patch.
	return fmt.Sprintf("%d.%d.%d", version>>16, (version>>8)&0xff, version&0xff)
}

func (inv *inventory) inspectPythonPackages(root, prefix, pythonRef string) error {
	files, err := fs.Glob(inv.bundle, path.Join(root, "python/lib/python*/site-packages/*.dist-info/METADATA"))
	if err != nil {
		return err
	}
	for _, file := range files {
		raw, err := readLimited(inv.bundle, file, 1<<20)
		if err != nil {
			return err
		}
		metadata, err := mail.ReadMessage(bytes.NewReader(raw))
		if err != nil {
			return fmt.Errorf("read wheel metadata %q: %w", file, err)
		}
		name, version := metadata.Header.Get("Name"), metadata.Header.Get("Version")
		if name == "" || version == "" {
			return fmt.Errorf("wheel metadata missing name or version: %q", file)
		}
		pkg := normalizedPackage.ReplaceAllString(strings.ToLower(name), "-")
		ref := prefix + ":pypi:" + pkg
		if err := inv.add(entry{Ref: ref, Name: name, Type: "library", Parent: pythonRef, File: file,
			Version: version, License: metadata.Header.Get("License-Expression"),
			PURL: packageURL("pypi", pkg, version)}); err != nil {
			return err
		}
		if pkg != "pip" {
			continue
		}
		vendor, err := readLimited(inv.bundle, path.Join(path.Dir(path.Dir(file)), "pip/_vendor/vendor.txt"), 1<<20)
		if err != nil {
			return err
		}
		for _, match := range vendorVersion.FindAllSubmatch(vendor, -1) {
			name, version := string(match[1]), string(match[2])
			key := normalizedPackage.ReplaceAllString(strings.ToLower(name), "-")
			if err := inv.add(entry{Ref: ref + ":" + key, Name: name, Type: "library", Parent: ref,
				Version: version, PURL: packageURL("pypi", key, version)}); err != nil {
				return err
			}
		}
	}
	return nil
}

func (inv *inventory) inspectDeno(root, prefix string) error {
	executable := path.Join(root, "bin/deno")
	data, err := readLimited(inv.bundle, executable, binaryLimit)
	if err != nil {
		return err
	}
	version := matchVersion(denoVersion, data)
	if version == "" {
		version = matchVersion(denoUserAgent, data)
	}
	v8 := string(v8Version.Find(data))
	typeScript := matchVersion(denoEngines, data)
	denoRef := prefix + ":deno"
	for _, item := range []entry{
		{Ref: denoRef, Name: "Deno", Type: "application", Parent: appID, File: executable,
			Version: version, License: "MIT", Source: "https://github.com/denoland/deno"},
		{Ref: prefix + ":v8", Name: "V8", Type: "library", Parent: denoRef, Version: v8,
			Source: "https://chromium.googlesource.com/v8/v8"},
		{Ref: prefix + ":typescript", Name: "TypeScript", Type: "library", Parent: denoRef, Version: typeScript,
			License: "Apache-2.0", PURL: packageURL("npm", "typescript", typeScript)},
	} {
		if err := inv.add(item); err != nil {
			return err
		}
	}
	return nil
}

func (inv *inventory) inspectYTDLP(root, prefix string) error {
	executable := path.Join(root, "bin/yt-dlp")
	data, err := readLimited(inv.bundle, executable, 16<<20)
	if err != nil {
		return err
	}
	archive, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return err
	}
	ref := prefix + ":yt-dlp"
	for _, item := range []struct{ key, file, kind, parent, source string }{
		{"yt-dlp", "yt_dlp/version.py", "application", appID, "https://github.com/yt-dlp/yt-dlp"},
		{"yt-dlp-ejs", "yt_dlp_ejs/_version.py", "library", ref, "https://github.com/yt-dlp/ejs"},
	} {
		raw, err := readLimited(archive, item.file, 1<<20)
		if err != nil {
			return err
		}
		version := matchVersion(embeddedVersion, raw)
		if version == "" {
			return fmt.Errorf("missing version in %s", item.file)
		}
		file := ""
		if item.key == "yt-dlp" {
			file = executable
		}
		if err := inv.add(entry{Ref: prefix + ":" + item.key, Name: item.key, Type: item.kind, Parent: item.parent,
			File: file, Version: version, Source: item.source, PURL: packageURL("pypi", item.key, version)}); err != nil {
			return err
		}
	}
	for _, dependency := range []string{prefix + ":python", prefix + ":deno"} {
		if inv.refs[dependency] {
			inv.dependencies[ref] = append(inv.dependencies[ref], dependency)
		}
	}
	return nil
}
