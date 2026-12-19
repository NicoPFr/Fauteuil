// Command update-discovery refreshes the Fauteuil sitemap and localized Atom feeds.
package main

import (
	"bytes"
	"encoding/xml"
	"errors"
	"flag"
	"fmt"
	htmlstd "html"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"golang.org/x/net/html"
)

const (
	site         = "https://nicopfr.github.io/Fauteuil/"
	sitemapNS    = "http://www.sitemaps.org/schemas/sitemap/0.9"
	alternateNS  = "http://www.w3.org/1999/xhtml"
	imageNS      = "http://www.google.com/schemas/sitemap-image/1.1"
	atomNS       = "http://www.w3.org/2005/Atom"
	hub          = "https://pubsubhubbub.appspot.com/"
	atomTime     = "2006-01-02T15:04:05-07:00"
	calendarDate = "2006-01-02"
)

var titleTag = regexp.MustCompile(`<title>([^<]+)</title>`)

type article struct {
	language, link, title, summary string
	modified                       time.Time
}

func pagePath(link string) (string, error) {
	if !strings.HasPrefix(link, site) {
		return "", fmt.Errorf("sitemap URL is outside the site: %q", link)
	}
	parsed, err := url.Parse(strings.TrimPrefix(link, site))
	if err != nil {
		return "", err
	}
	path := parsed.Path
	if path == "" || strings.HasSuffix(path, "/") {
		path += "index.html"
	}
	if !filepath.IsLocal(path) {
		return "", fmt.Errorf("invalid sitemap URL: %q", link)
	}
	return filepath.Clean(path), nil
}

func modifiedDate(root, path string) (time.Time, error) {
	log := exec.Command("git", "log", "-1", "--format=%cI", "--", path)
	log.Dir = root
	output, err := log.Output()
	if err != nil {
		return time.Time{}, fmt.Errorf("git log for %s: %w", path, err)
	}
	diff := exec.Command("git", "diff", "--quiet", "HEAD", "--", path)
	diff.Dir = root
	err = diff.Run()
	committed := strings.TrimSpace(string(output))
	if err == nil && committed != "" {
		return time.Parse(time.RFC3339, committed)
	}
	var exit *exec.ExitError
	if err != nil && (!errors.As(err, &exit) || exit.ExitCode() != 1) {
		return time.Time{}, fmt.Errorf("git diff for %s: %w", path, err)
	}
	return time.Now().UTC(), nil
}

func pageMetadata(root, path string, entry *article) error {
	markup, err := os.ReadFile(filepath.Join(root, path))
	if err != nil {
		return err
	}
	title := titleTag.FindSubmatch(markup)
	if len(title) == 0 {
		return fmt.Errorf("%s is missing a title", path)
	}
	entry.title = htmlstd.UnescapeString(string(title[1]))
	tokenizer := html.NewTokenizer(bytes.NewReader(markup))
	var description bool
	for token := tokenizer.Next(); token != html.ErrorToken; token = tokenizer.Next() {
		if token != html.StartTagToken && token != html.SelfClosingTagToken {
			continue
		}
		tag := tokenizer.Token()
		switch tag.Data {
		case "html":
			entry.language = attributeValue(tag.Attr, "lang")
		case "meta":
			if !description && attributeValue(tag.Attr, "name") == "description" {
				entry.summary = attributeValue(tag.Attr, "content")
				description = true
			}
		}
		if entry.language != "" && description {
			return nil
		}
	}
	return fmt.Errorf("%s is missing a language or description", path)
}

func attributeValue(attrs []html.Attribute, key string) string {
	var value string
	for _, attr := range attrs {
		if attr.Key == key {
			value = attr.Val
		}
	}
	return value
}

func updateSitemap(root string, sitemap *element) ([]article, error) {
	var articles []article
	for i := range sitemap.Children {
		row := &sitemap.Children[i]
		if row.XMLName != xmlName(sitemapNS, "url") {
			continue
		}
		var link string
		for _, child := range row.Children {
			if child.XMLName == xmlName(sitemapNS, "loc") {
				link = child.Text
				break
			}
		}
		path, err := pagePath(link)
		if err != nil {
			return nil, err
		}
		modified, err := modifiedDate(root, path)
		if err != nil {
			return nil, err
		}
		row.Children = slices.DeleteFunc(row.Children, func(child element) bool {
			return child.XMLName == xmlName(sitemapNS, "lastmod") || child.XMLName == xmlName(imageNS, "image")
		})
		row.Children = slices.Insert(row.Children, 1, textElement(sitemapNS, "lastmod", modified.Format(calendarDate)))
		if link == site || link == site+"en/" {
			for _, name := range []string{"bibliotheque.jpg", "playlists.jpg"} {
				row.Children = append(row.Children, element{
					XMLName:  xmlName(imageNS, "image"),
					Children: []element{textElement(imageNS, "loc", site+"assets/"+name)},
				})
			}
			continue
		}
		entry := article{link: link, modified: modified}
		if err := pageMetadata(root, path, &entry); err != nil {
			return nil, err
		}
		articles = append(articles, entry)
	}
	return articles, nil
}

type feedConfig struct {
	language, path, title, summary, home string
}

var feeds = []feedConfig{
	{"fr", "actualites.atom", "Guides et versions de Fauteuil",
		"Dernières pages et guides de Fauteuil pour macOS", site},
	{"en", "en/updates.atom", "Fauteuil guides and releases",
		"Recent Fauteuil pages and guides for macOS", site + "en/"},
}

func feedLink(rel, href string) element {
	return element{
		XMLName: xmlName(atomNS, "link"),
		Attrs: []xml.Attr{
			{Name: xmlName("", "rel"), Value: rel},
			{Name: xmlName("", "href"), Value: href},
		},
	}
}

func buildFeed(config feedConfig, articles []article) (element, error) {
	items := slices.DeleteFunc(slices.Clone(articles), func(entry article) bool {
		return entry.language != config.language
	})
	slices.SortFunc(items, func(first, second article) int {
		if date := second.modified.Compare(first.modified); date != 0 {
			return date
		}
		return strings.Compare(second.link, first.link)
	})
	if len(items) == 0 {
		return element{}, fmt.Errorf("no articles for %s", config.path)
	}
	link := site + config.path
	feed := element{
		XMLName: xmlName(atomNS, "feed"),
		Attrs:   []xml.Attr{{Name: xmlName(xmlNS, "lang"), Value: config.language}},
		Children: []element{
			textElement(atomNS, "title", config.title),
			textElement(atomNS, "subtitle", config.summary),
			textElement(atomNS, "id", link),
			textElement(atomNS, "updated", items[0].modified.Format(atomTime)),
			feedLink("self", link),
			feedLink("hub", hub),
			feedLink("alternate", config.home),
			{XMLName: xmlName(atomNS, "author"), Children: []element{textElement(atomNS, "name", "Fauteuil")}},
		},
	}
	for _, item := range items {
		feed.Children = append(feed.Children, element{
			XMLName: xmlName(atomNS, "entry"),
			Children: []element{
				textElement(atomNS, "id", item.link),
				textElement(atomNS, "title", item.title),
				textElement(atomNS, "summary", item.summary),
				textElement(atomNS, "updated", item.modified.Format(atomTime)),
				feedLink("alternate", item.link),
			},
		})
	}
	return feed, nil
}

func refresh(root string) error {
	const sitemapPath = "sitemap.xml"
	content, err := os.ReadFile(filepath.Join(root, sitemapPath))
	if err != nil {
		return err
	}
	var sitemap element
	if err := xml.Unmarshal(content, &sitemap); err != nil {
		return err
	}
	if sitemap.XMLName != xmlName(sitemapNS, "urlset") {
		return fmt.Errorf("%s is missing the sitemap root", sitemapPath)
	}
	articles, err := updateSitemap(root, &sitemap)
	if err != nil {
		return err
	}
	type document struct {
		path    string
		content []byte
	}
	documents := []document{{sitemapPath, render(sitemap)}}
	for _, config := range feeds {
		feed, err := buildFeed(config, articles)
		if err != nil {
			return err
		}
		documents = append(documents, document{config.path, render(feed)})
	}
	for _, doc := range documents {
		path := filepath.Join(root, doc.path)
		old, err := os.ReadFile(path)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if !bytes.Equal(old, doc.content) {
			if err := os.WriteFile(path, doc.content, 0o644); err != nil {
				return err
			}
		}
	}
	return nil
}

func main() {
	root := flag.String("root", ".", "worktree containing the GitHub Pages site")
	flag.Parse()
	if err := refresh(*root); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
