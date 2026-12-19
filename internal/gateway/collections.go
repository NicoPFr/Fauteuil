package gateway

import (
	"cmp"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

var (
	folderSeason  = regexp.MustCompile(`(?i)^(?:season|saison|s)[ ._-]*([0-9]+)$`)
	stemSeason    = regexp.MustCompile(`(?i)(?:^|[^\pL\pN])s([0-9]{1,2})[ .-]*e[0-9]+`)
	markedEpisode = regexp.MustCompile(`(?i)(?:^|[^\pL\pN])(?:épisode\s*|episode\s*|s[0-9]{1,2}[ .-]*e)([0-9]{1,3})(?:$|[^\pL\pN])`)
	bareEpisode   = regexp.MustCompile(`(?i)^\s*(?:ep?\s*)?([0-9]{1,3})(?:\s*[-. ]|$)`)
	extraTitle    = regexp.MustCompile(`(?i)\s*[\[(][^\])]*(?:sub|subtitle|1080p|720p|4k|fr|en)[^\])]*[\])]\s*$`)
)

type collectionEntry struct {
	Path     string
	Root     string
	Season   int
	Position int
	Added    float64
}

func stem(path string) string { return withoutExtension(filepath.Base(path)) }

func titleStem(path string) string {
	return strings.TrimSpace(strings.ReplaceAll(stem(path), "_", " "))
}

func matchNumber(pattern *regexp.Regexp, text string) (int, bool) {
	match := pattern.FindStringSubmatch(text)
	if len(match) == 0 {
		return 0, false
	}
	number, err := strconv.Atoi(match[1])
	return number, err == nil
}

func episodeNumber(path string, allowBare bool) (int, bool) {
	title := titleStem(path)
	if number, found := matchNumber(markedEpisode, title); found || !allowBare {
		return number, found
	}
	return matchNumber(bareEpisode, title)
}

func displayTitle(path string) string {
	if episode, found := episodeNumber(path, true); found {
		return fmt.Sprintf("Épisode %02d", episode)
	}
	title := strings.Trim(extraTitle.ReplaceAllString(titleStem(path), ""), " -_.")
	if title == "" {
		return stem(path)
	}
	return title
}

func (g *Gateway) collectionID(root string) string {
	if root == "" {
		return ""
	}
	if relative, ok := relativeFile(g.config.MoviesDir, root); ok {
		return filepath.ToSlash(relative)
	}
	return fmt.Sprintf("imported:%x", sha256.Sum256([]byte(root)))
}

func (g *Gateway) collectFiles(ctx context.Context) ([]collectionEntry, error) {
	entries := []collectionEntry{}
	groups := make(map[string][]collectionEntry)
	err := filepath.WalkDir(g.config.MoviesDir, func(path string, entry fs.DirEntry, walkErr error) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		if walkErr != nil {
			if errors.Is(walkErr, fs.ErrNotExist) || (path != g.config.MoviesDir && errors.Is(walkErr, fs.ErrPermission)) {
				return nil
			}
			return walkErr
		}
		if entry.IsDir() {
			if path != g.config.MoviesDir && strings.HasPrefix(entry.Name(), ".") {
				return filepath.SkipDir
			}
			return nil
		}
		if !entry.Type().IsRegular() || videoTypes[strings.ToLower(filepath.Ext(path))] == "" ||
			strings.HasPrefix(entry.Name(), ".") {
			return nil
		}
		// If Data is nested in an explicitly configured library, only its
		// registered downloads belong to the catalogue.
		if _, protected := relativeFile(g.config.DataDir, path); protected {
			return nil
		}
		directory := filepath.Dir(path)
		item := collectionEntry{Path: path}
		if directory == g.config.MoviesDir {
			entries = append(entries, item)
			return nil
		}
		item.Root = directory
		item.Season, _ = matchNumber(stemSeason, titleStem(path))
		if number, found := matchNumber(folderSeason, filepath.Base(directory)); found && filepath.Dir(directory) != g.config.MoviesDir {
			item.Root, item.Season = filepath.Dir(directory), number
		}
		groups[item.Root] = append(groups[item.Root], item)
		return nil
	})
	if err != nil {
		return nil, err
	}
	imports, err := g.importedFiles(ctx)
	if err != nil {
		return nil, err
	}
	home, _ := os.UserHomeDir()
	for _, entry := range imports {
		if !entry.Available || videoTypes[strings.ToLower(filepath.Ext(entry.Path))] == "" {
			continue
		}
		_, inLibrary := relativeFile(g.config.MoviesDir, entry.Path)
		_, inData := relativeFile(g.config.DataDir, entry.Path)
		if inLibrary || inData {
			continue
		}
		item := collectionEntry{Path: entry.Path, Added: entry.AddedAt}
		item.Root, item.Season = importedCollection(entry.Path, home)
		if item.Root != "" {
			groups[item.Root] = append(groups[item.Root], item)
		} else {
			entries = append(entries, item)
		}
	}
	slices.SortFunc(entries, func(a, b collectionEntry) int { return naturalCompare(a.Path, b.Path) })
	roots := make([]string, 0, len(groups))
	for root := range groups {
		roots = append(roots, root)
	}
	slices.SortFunc(roots, naturalCompare)
	for _, root := range roots {
		items := groups[root]
		if len(items) == 1 && items[0].Season == 0 {
			items[0].Root = ""
		} else {
			for i := range items {
				items[i].Season = max(1, items[i].Season)
			}
			slices.SortFunc(items, compareEpisode)
			for i := range items {
				items[i].Position = i + 1
			}
		}
		entries = append(entries, items...)
	}
	return entries, nil
}

func importedCollection(path, home string) (string, int) {
	root := filepath.Dir(path)
	season, folder := matchNumber(folderSeason, filepath.Base(root))
	if folder {
		root = filepath.Dir(root)
	} else {
		if _, found := episodeNumber(path, false); !found {
			return "", 0
		}
		season, _ = matchNumber(stemSeason, titleStem(path))
	}
	if root == home || filepath.Dir(root) == root ||
		(filepath.Dir(root) == home && slices.Contains([]string{"Desktop", "Downloads", "Documents", "Movies"}, filepath.Base(root))) {
		return "", 0
	}
	return root, max(1, season)
}

func compareEpisode(a, b collectionEntry) int {
	if order := cmp.Compare(a.Season, b.Season); order != 0 {
		return order
	}
	aEpisode, aFound := episodeNumber(a.Path, true)
	bEpisode, bFound := episodeNumber(b.Path, true)
	if aFound != bFound {
		if aFound {
			return -1
		}
		return 1
	}
	if order := cmp.Compare(aEpisode, bEpisode); order != 0 {
		return order
	}
	return naturalCompare(stem(a.Path), stem(b.Path))
}

func naturalCompare(a, b string) int {
	x, y := strings.ToLower(a), strings.ToLower(b)
	for i, j := 0, 0; i < len(x) && j < len(y); {
		xDigit, yDigit := digit(x[i]), digit(y[j])
		if xDigit && yDigit {
			xStart, yStart := i, j
			for i < len(x) && digit(x[i]) {
				i++
			}
			for j < len(y) && digit(y[j]) {
				j++
			}
			xNumber, yNumber := strings.TrimLeft(x[xStart:i], "0"), strings.TrimLeft(y[yStart:j], "0")
			if order := cmp.Compare(len(xNumber), len(yNumber)); order != 0 {
				return order
			}
			if order := strings.Compare(xNumber, yNumber); order != 0 {
				return order
			}
			continue
		}
		if x[i] != y[j] {
			return cmp.Compare(x[i], y[j])
		}
		i++
		j++
		if i == len(x) || j == len(y) {
			if order := cmp.Compare(len(x)-i, len(y)-j); order != 0 {
				return order
			}
		}
	}
	return strings.Compare(a, b)
}

func digit(value byte) bool { return value >= '0' && value <= '9' }
