// check-site validates Fauteuil's Pages checkout and optionally its deployed site.
package main

import (
	"flag"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"net/http"
	"net/url"
	"os"
	"path"
	"slices"
	"strings"
	"time"
)

const (
	site               = "https://nicopfr.github.io/Fauteuil/"
	maxAssetBytes      = 160 * 1024
	maxShareImageBytes = 64 * 1024
)

type stringSet map[string]bool

type checker struct {
	files  fs.FS
	client *http.Client
}

func main() {
	root := flag.String("root", ".", "path to the Pages checkout")
	live := flag.Bool("live", false, "check the deployed site")
	flag.Parse()
	if flag.NArg() != 0 {
		flag.Usage()
		os.Exit(2)
	}
	check := checker{files: os.DirFS(*root)}
	if *live {
		check.client = &http.Client{Timeout: 20 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		}}
	}
	if err := check.run(os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func localTarget(address string) (string, error) {
	relative, ok := strings.CutPrefix(address, site)
	if !ok {
		return "", fmt.Errorf("%s: expected a site URL", address)
	}
	parsed, err := url.Parse(relative)
	if err != nil {
		return "", err
	}
	name := parsed.Path
	if name == "" || strings.HasSuffix(name, "/") {
		name += "index.html"
	}
	if !fs.ValidPath(name) || strings.Contains(name, "\\") {
		return "", fmt.Errorf("%s: invalid local path", address)
	}
	return name, nil
}

func resolve(base, reference string) (string, error) {
	origin, err := url.Parse(base)
	if err != nil {
		return "", err
	}
	target, err := origin.Parse(reference)
	if err != nil {
		return "", err
	}
	if target.Scheme != "https" {
		return "", fmt.Errorf("insecure link: %s", reference)
	}
	return target.String(), nil
}

func (c checker) fetch(address string, output io.Writer) error {
	response, err := c.client.Get(address)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	if response.StatusCode >= http.StatusBadRequest {
		return fmt.Errorf("%s: %s", address, response.Status)
	}
	_, err = io.Copy(output, response.Body)
	return err
}

func (c checker) load(address string) ([]byte, error) {
	if c.client != nil {
		var content strings.Builder
		if err := c.fetch(address, &content); err != nil {
			return nil, err
		}
		return []byte(content.String()), nil
	}
	name, err := localTarget(address)
	if err != nil {
		return nil, err
	}
	return fs.ReadFile(c.files, name)
}

func (c checker) localFile(address string) (string, fs.FileInfo, error) {
	name, err := localTarget(address)
	if err != nil {
		return "", nil, err
	}
	info, err := fs.Stat(c.files, name)
	if err == nil && !info.Mode().IsRegular() {
		err = fmt.Errorf("%s is not a regular file", name)
	}
	return name, info, err
}

func (c checker) run(output io.Writer) error {
	sitemap, alternates, err := c.loadSitemap()
	if err != nil {
		return err
	}
	pages := make(map[string]page, len(alternates))
	titles, descriptions := stringSet{}, stringSet{}
	for _, entry := range sitemap.Entries {
		address := entry.URL
		content, err := c.load(address)
		if err != nil {
			return err
		}
		p, err := parsePage(string(content))
		if err != nil {
			return fmt.Errorf("%s: %w", address, err)
		}
		if err := p.check(address, alternates, titles, descriptions); err != nil {
			return err
		}
		pages[address] = p
	}
	assets, err := c.checkLinks(pages)
	if err != nil {
		return err
	}
	if err := c.checkDiscovery(sitemap, pages, assets); err != nil {
		return err
	}
	errorHTML, err := fs.ReadFile(c.files, "404.html")
	if err != nil {
		return err
	}
	errorPage, err := parsePage(string(errorHTML))
	if err != nil {
		return err
	}
	if !errorPage.noIndex(false) {
		return fmt.Errorf("404.html: error page should be excluded from indexing")
	}
	shareOnly, size, err := c.checkAssetBudget(pages, assets)
	if err != nil {
		return err
	}
	if c.client != nil {
		allAssets := maps.Clone(assets)
		for name := range shareOnly {
			allAssets[site+name] = true
		}
		for _, address := range slices.Sorted(maps.Keys(allAssets)) {
			if err := c.fetch(address, io.Discard); err != nil {
				return err
			}
		}
	}
	fmt.Fprintf(output, "%d pages, %d linked assets and a %s-byte asset budget verified.\n", len(pages), len(assets), groupedBytes(size))
	return nil
}

func (c checker) checkLinks(pages map[string]page) (stringSet, error) {
	assets := stringSet{}
	reachable := make(map[string]stringSet, len(pages))
	for _, address := range slices.Sorted(maps.Keys(pages)) {
		p := pages[address]
		reachable[address] = stringSet{}
		for _, check := range []struct{ tag, field string }{{"a", "href"}, {"img", "src"}, {"link", "href"}} {
			for _, attrs := range p.elements[check.tag] {
				link := attrs[check.field]
				if link == "" {
					return nil, fmt.Errorf("%s: missing %s on %s", address, check.field, check.tag)
				}
				target, err := resolve(address, link)
				if err != nil {
					return nil, fmt.Errorf("%s: %w", address, err)
				}
				if !strings.HasPrefix(target, site) {
					continue
				}
				document, fragment, _ := strings.Cut(target, "#")
				if _, _, err := c.localFile(document); err != nil {
					return nil, fmt.Errorf("%s: broken link: %s", address, target)
				}
				targetPage, isPage := pages[document]
				if !isPage {
					assets[document] = true
				} else if check.tag == "a" {
					reachable[address][document] = true
					anchor, err := url.PathUnescape(fragment)
					if err != nil || fragment != "" && !targetPage.ids[anchor] {
						return nil, fmt.Errorf("%s: missing anchor: %s", address, target)
					}
				}
			}
		}
	}
	return assets, checkNavigation(reachable)
}

func checkNavigation(reachable map[string]stringSet) error {
	pending := []string{site, site + "en/"}
	for len(pending) > 0 {
		address := pending[0]
		pending = pending[1:]
		for next := range reachable[address] {
			if _, unvisited := reachable[next]; unvisited {
				pending = append(pending, next)
			}
		}
		delete(reachable, address)
	}
	if len(reachable) != 0 {
		return fmt.Errorf("navigation: orphan pages: %s", strings.Join(slices.Sorted(maps.Keys(reachable)), ", "))
	}
	return nil
}

func (c checker) checkAssetBudget(pages map[string]page, assets stringSet) (stringSet, int64, error) {
	shareOnly := stringSet{}
	for _, address := range slices.Sorted(maps.Keys(pages)) {
		for _, tag := range pages[address].selectElements("meta", attributes{"property": "og:image"}) {
			target := tag["content"]
			if !strings.HasPrefix(target, site+"assets/") {
				return nil, 0, fmt.Errorf("%s: invalid share image URL", address)
			}
			name, info, err := c.localFile(target)
			if err != nil {
				return nil, 0, fmt.Errorf("%s: missing share image", address)
			}
			if !assets[target] {
				if info.Size() > maxShareImageBytes {
					return nil, 0, fmt.Errorf("%s: share image too large", address)
				}
				// These images are fetched by social crawlers, outside the page's media budget.
				shareOnly[name] = true
			}
		}
	}
	entries, err := fs.ReadDir(c.files, "assets")
	if err != nil {
		return nil, 0, err
	}
	var size int64
	for _, entry := range entries {
		name := path.Join("assets", entry.Name())
		if shareOnly[name] {
			continue
		}
		info, err := fs.Stat(c.files, name)
		if err != nil {
			return nil, 0, err
		}
		if info.Mode().IsRegular() {
			size += info.Size()
		}
	}
	if size > maxAssetBytes {
		return nil, 0, fmt.Errorf("assets: asset budget exceeded (%d bytes)", size)
	}
	return shareOnly, size, nil
}

func groupedBytes(size int64) string {
	digits := fmt.Sprint(size)
	for index := len(digits) - 3; index > 0; index -= 3 {
		digits = digits[:index] + "," + digits[index:]
	}
	return digits
}
