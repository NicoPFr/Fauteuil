package distribution

import (
	"archive/zip"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
)

// BundleIssue describes a file that cannot be shipped in a compiled-only build.
type BundleIssue struct {
	Path   string
	Reason string
}

var interpreter = regexp.MustCompile(`^(?:pythonw?[0-9.]*t?|pypy[0-9.]*|libpython[0-9.]*t?\.(?:a|dylib|so)|yt-dlp(?:\.exe)?|deno|node|bash|dash|sh|zsh|ruby|perl|php|lua|bun|tclsh|osascript)$`)

func interpretedName(name string) bool {
	name = strings.ToLower(name)
	switch path.Ext(name) {
	case ".py", ".pyc", ".pyo", ".pyz", ".whl", ".sh", ".command", ".js", ".mjs", ".cjs",
		".jsx", ".ts", ".tsx", ".rb", ".pl", ".php", ".lua", ".tcl":
		return true
	default:
		return interpreter.MatchString(name) || name == "__pycache__" || strings.HasSuffix(name, ".dist-info")
	}
}

func binaryIssue(open func() (io.ReadCloser, error), mode fs.FileMode) (string, error) {
	if !mode.IsRegular() {
		return "type de fichier inattendu", nil
	}
	header, n, err := readHeader(open)
	if err != nil {
		return "", err
	}
	if n >= 2 && string(header[:2]) == "#!" {
		return "script avec interpréteur", nil
	}
	if mode.Perm()&0o111 != 0 && !machO(header) {
		return "exécutable sans en-tête Mach-O", nil
	}
	return "", nil
}

func readHeader(open func() (io.ReadCloser, error)) (header [4]byte, size int, err error) {
	in, err := open()
	if err != nil {
		return header, 0, err
	}
	defer func() { _ = in.Close() }()
	n, err := io.ReadFull(in, header[:])
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		err = nil
	}
	return header, n, err
}

func machO(header [4]byte) bool {
	switch header {
	case [4]byte{0xfe, 0xed, 0xfa, 0xce}, [4]byte{0xce, 0xfa, 0xed, 0xfe},
		[4]byte{0xfe, 0xed, 0xfa, 0xcf}, [4]byte{0xcf, 0xfa, 0xed, 0xfe},
		[4]byte{0xca, 0xfe, 0xba, 0xbe}, [4]byte{0xbe, 0xba, 0xfe, 0xca},
		[4]byte{0xca, 0xfe, 0xba, 0xbf}, [4]byte{0xbf, 0xba, 0xfe, 0xca}:
		return true
	default:
		return false
	}
}

// AuditBundle inspects an app directory or ZIP without running its executables.
func AuditBundle(artifact string) ([]BundleIssue, error) {
	info, err := os.Lstat(artifact)
	if err != nil {
		return nil, err
	}
	if info.IsDir() && filepath.Ext(artifact) == ".app" {
		return auditApp(artifact)
	}
	if info.Mode().IsRegular() && filepath.Ext(artifact) == ".zip" {
		return auditZIP(artifact)
	}
	return nil, errors.New("indique un dossier .app ou une archive .zip")
}

func auditApp(root string) ([]BundleIssue, error) {
	root, err := filepath.Abs(root)
	if err != nil {
		return nil, err
	}
	root, err = filepath.EvalSymlinks(root)
	if err != nil {
		return nil, err
	}
	var issues []BundleIssue
	var cinema bool
	err = filepath.WalkDir(root, func(file string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil || file == root {
			return walkErr
		}
		display, err := filepath.Rel(root, file)
		if err != nil {
			return err
		}
		if interpretedName(entry.Name()) {
			issues = append(issues, BundleIssue{display, "fichier ou runtime interprété"})
			if entry.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if entry.IsDir() {
			return nil
		}
		if entry.Type()&os.ModeSymlink != 0 {
			target, err := filepath.EvalSymlinks(file)
			if err != nil || !withinApp(root, target) {
				issues = append(issues, BundleIssue{display, "lien symbolique sortant ou invalide"})
			}
			return nil
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		reason, err := binaryIssue(func() (io.ReadCloser, error) { return os.Open(file) }, info.Mode())
		if display == "Contents/MacOS/Cinema" {
			cinema = info.Mode().IsRegular() && info.Mode().Perm()&0o111 != 0
		}
		if reason != "" {
			issues = append(issues, BundleIssue{display, reason})
		}
		return err
	})
	if err == nil && !cinema {
		err = errors.New("le bundle doit contenir l’exécutable Cinema")
	}
	return issues, err
}

func withinApp(app, candidate string) bool {
	relative, err := filepath.Rel(app, candidate)
	return err == nil && relative != ".." && !strings.HasPrefix(relative, "../")
}

func auditZIP(artifact string) ([]BundleIssue, error) {
	archive, err := zip.OpenReader(artifact)
	if err != nil {
		return nil, err
	}
	defer func() { _ = archive.Close() }()
	return auditZIPEntries(archive.File)
}

func auditZIPEntries(files []*zip.File) ([]BundleIssue, error) {
	var app string
	var cinema bool
	var issues []BundleIssue
	seen := make(map[string]bool)
	for _, file := range files {
		name := strings.TrimSuffix(file.Name, "/")
		if !fs.ValidPath(name) || name == "." || strings.ContainsAny(name, "\\\x00") {
			return nil, fmt.Errorf("chemin ZIP invalide %q", file.Name)
		}
		if seen[name] {
			return nil, fmt.Errorf("chemin ZIP dupliqué %q", name)
		}
		seen[name] = true
		top, rest, nested := strings.Cut(name, "/")
		if top == "__MACOSX" {
			if file.FileInfo().IsDir() {
				continue
			}
			header, _, err := readHeader(file.Open)
			if err != nil {
				return nil, err
			}
			if !file.Mode().IsRegular() || !strings.HasPrefix(path.Base(name), "._") ||
				header != [4]byte{0, 5, 0x16, 7} {
				issues = append(issues, BundleIssue{name, "métadonnées AppleDouble invalides"})
			}
			continue
		}
		if !strings.HasSuffix(top, ".app") || (app != "" && top != app) || (!nested && !file.FileInfo().IsDir()) {
			return nil, errors.New("le ZIP doit contenir exactement une application macOS")
		}
		app = top
		if !nested {
			continue
		}
		if rest == "Contents/MacOS/Cinema" {
			cinema = file.Mode().IsRegular() && file.Mode().Perm()&0o111 != 0
		}
		var reason string
		var err error
		switch {
		case interpretedName(path.Base(rest)):
			reason = "fichier ou runtime interprété"
		case file.FileInfo().IsDir():
			continue
		case file.Mode()&os.ModeSymlink != 0:
			reason, err = auditZIPLink(file, name, app)
		default:
			reason, err = binaryIssue(file.Open, file.Mode())
		}
		if err != nil {
			return nil, err
		}
		if reason != "" {
			issues = append(issues, BundleIssue{name, reason})
		}
	}
	if app == "" {
		return nil, errors.New("aucune application macOS dans le ZIP")
	}
	if !cinema {
		return nil, errors.New("le ZIP doit contenir l’exécutable Cinema")
	}
	return issues, nil
}

func auditZIPLink(file *zip.File, name, app string) (string, error) {
	in, err := file.Open()
	if err != nil {
		return "", err
	}
	defer func() { _ = in.Close() }()
	destination, err := readLimited(in, 4096)
	if err != nil {
		return "", err
	}
	target := string(destination)
	resolved := path.Join(path.Dir(name), target)
	if target == "" || path.IsAbs(target) || strings.ContainsAny(target, "\\\x00") ||
		(resolved != app && !strings.HasPrefix(resolved, app+"/")) {
		return "lien symbolique sortant ou invalide", nil
	}
	return "", nil
}
