package main

import (
	"errors"
	"fmt"
	"html"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

const page = `<!doctype html><html lang="fr"><meta charset="utf-8"><title>%s</title><style>body{margin:0;background:#090909;color:white;font:16px Arial}main{min-height:100vh;display:flex;align-items:end;padding:8vw;box-sizing:border-box;background:linear-gradient(90deg,#000e,transparent),linear-gradient(0deg,#090909,transparent 70%%),url("%s") center/cover}h1{font-size:clamp(2rem,7vw,6rem)}a{background:#e50914;color:white;padding:1rem;text-decoration:none}</style><main><section><h1>%s</h1><a href="%s">▶ Lire le film</a></section></main></html>`

func writePage(video string) error {
	absolute, err := filepath.Abs(video)
	if err != nil {
		return err
	}
	resolved, err := filepath.EvalSymlinks(absolute)
	if errors.Is(err, os.ErrNotExist) {
		folder, err := filepath.EvalSymlinks(filepath.Dir(absolute))
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		resolved = filepath.Join(folder, filepath.Base(absolute))
	} else if err != nil {
		return err
	}

	folder, filename := filepath.Dir(resolved), filepath.Base(resolved)
	title := filename
	if ext := filepath.Ext(filename); ext != filename && ext != "." {
		title = strings.TrimSuffix(filename, ext)
	}
	for _, extension := range []string{".jpg", ".webp", ".png"} {
		cover := title + extension
		info, err := os.Stat(filepath.Join(folder, cover))
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		label := html.EscapeString(title)
		markup := fmt.Sprintf(page, label, relativeURL(cover), label, html.EscapeString(relativeURL(filename)))
		return writeAtomic(filepath.Join(folder, "Accueil cinéma.html"), []byte(markup))
	}
	return nil
}

func relativeURL(filename string) string {
	// PathEscape retains colons. Encode them so a title cannot become a scheme.
	return strings.ReplaceAll(url.PathEscape(filename), ":", "%3A")
}
