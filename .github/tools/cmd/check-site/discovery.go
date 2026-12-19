package main

import (
	"bytes"
	"encoding/xml"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"path"
	"strings"
	"time"
)

type sitemapDocument struct {
	XMLName xml.Name       `xml:"http://www.sitemaps.org/schemas/sitemap/0.9 urlset"`
	Entries []sitemapEntry `xml:"http://www.sitemaps.org/schemas/sitemap/0.9 url"`
}

type sitemapEntry struct {
	URL         string         `xml:"-"`
	Locations   []string       `xml:"http://www.sitemaps.org/schemas/sitemap/0.9 loc"`
	Modified    []string       `xml:"http://www.sitemaps.org/schemas/sitemap/0.9 lastmod"`
	Links       []xmlLink      `xml:"http://www.w3.org/1999/xhtml link"`
	Screenshots []sitemapImage `xml:"http://www.google.com/schemas/sitemap-image/1.1 image"`
}

type sitemapImage struct {
	URLs []string `xml:"http://www.google.com/schemas/sitemap-image/1.1 loc"`
}

type xmlLink struct {
	Attributes []xml.Attr `xml:",any,attr"`
}

func (link xmlLink) attributes() attributes {
	attrs := make(attributes, len(link.Attributes))
	for _, attr := range link.Attributes {
		switch attr.Name.Space {
		case "xmlns":
			continue
		case "":
			if attr.Name.Local != "xmlns" {
				attrs[attr.Name.Local] = attr.Value
			}
		default:
			attrs["{"+attr.Name.Space+"}"+attr.Name.Local] = attr.Value
		}
	}
	return attrs
}

type atomDocument struct {
	XMLName xml.Name    `xml:"http://www.w3.org/2005/Atom feed"`
	IDs     []string    `xml:"http://www.w3.org/2005/Atom id"`
	Updated []string    `xml:"http://www.w3.org/2005/Atom updated"`
	Links   []xmlLink   `xml:"http://www.w3.org/2005/Atom link"`
	Entries []atomEntry `xml:"http://www.w3.org/2005/Atom entry"`
}

type atomEntry struct {
	IDs     []string `xml:"http://www.w3.org/2005/Atom id"`
	Updated []string `xml:"http://www.w3.org/2005/Atom updated"`
}

func readXML[T any](c checker, address string) (T, error) {
	var document T
	content, err := c.load(address)
	if err != nil {
		return document, err
	}
	decoder := xml.NewDecoder(bytes.NewReader(content))
	if err := decoder.Decode(&document); err != nil {
		return document, fmt.Errorf("%s: %w", address, err)
	}
	for {
		token, err := decoder.Token()
		if err == io.EOF {
			return document, nil
		}
		if err != nil {
			return document, fmt.Errorf("%s: %w", address, err)
		}
		switch current := token.(type) {
		case xml.Comment, xml.ProcInst:
			continue
		case xml.CharData:
			if len(bytes.TrimSpace(current)) == 0 {
				continue
			}
		}
		return document, fmt.Errorf("%s: unexpected data after the XML document", address)
	}
}

func (c checker) loadSitemap() (sitemapDocument, map[string]attributes, error) {
	sitemap, err := readXML[sitemapDocument](c, site+"sitemap.xml")
	if err != nil {
		return sitemap, nil, err
	}
	pairs := make(map[string]attributes, len(sitemap.Entries))
	indexed := stringSet{}
	for index := range sitemap.Entries {
		entry := &sitemap.Entries[index]
		if len(entry.Locations) != 1 {
			return sitemap, nil, fmt.Errorf("sitemap: expected one location in entry %d, found %d", index+1, len(entry.Locations))
		}
		address := entry.Locations[0]
		name, err := localTarget(address)
		if _, duplicate := pairs[address]; err != nil || duplicate {
			return sitemap, nil, fmt.Errorf("%s: invalid sitemap URL", address)
		}
		links := attributes{}
		for _, link := range entry.Links {
			attrs := link.attributes()
			if lang, ok := attrs["hreflang"]; ok && attrs["href"] != "" {
				links[lang] = attrs["href"]
			}
		}
		if len(entry.Links) != 3 || links["fr"] == "" || links["en"] == "" || links["x-default"] == "" {
			return sitemap, nil, fmt.Errorf("%s: missing language alternate", address)
		}
		entry.URL = address
		pairs[address] = links
		indexed[name] = true
	}
	onDisk := stringSet{}
	if err := fs.WalkDir(c.files, ".", func(name string, entry fs.DirEntry, err error) error {
		if err == nil && path.Base(name) == "index.html" {
			onDisk[name] = true
		}
		return err
	}); err != nil {
		return sitemap, nil, err
	}
	if !maps.Equal(onDisk, indexed) {
		return sitemap, nil, fmt.Errorf("sitemap: HTML pages and sitemap differ")
	}
	return sitemap, pairs, nil
}

func (c checker) checkDiscovery(sitemap sitemapDocument, pages map[string]page, assets stringSet) error {
	for _, entry := range sitemap.Entries {
		if len(entry.Modified) != 1 {
			return fmt.Errorf("%s: missing modification date", entry.URL)
		}
		if _, err := time.Parse(time.DateOnly, entry.Modified[0]); err != nil {
			return fmt.Errorf("%s: missing modification date: %w", entry.URL, err)
		}
		for _, image := range entry.Screenshots {
			for _, address := range image.URLs {
				if _, _, err := c.localFile(address); err != nil {
					return fmt.Errorf("%s: missing screenshot", entry.URL)
				}
				assets[address] = true
			}
		}
	}
	for _, home := range []struct{ lang, address string }{{"fr", site}, {"en", site + "en/"}} {
		links := pages[home.address].selectElements("link", attributes{"rel": "alternate", "type": "application/atom+xml"})
		if len(links) != 1 {
			return fmt.Errorf("%s: missing Atom feed link", home.address)
		}
		address, err := resolve(home.address, links[0]["href"])
		if err != nil {
			return err
		}
		if err := c.checkFeed(address, home.address, home.lang, pages); err != nil {
			return err
		}
	}
	return nil
}

func (c checker) checkFeed(address, home, lang string, pages map[string]page) error {
	feed, err := readXML[atomDocument](c, address)
	if err != nil {
		return err
	}
	if len(feed.IDs) != 1 || feed.IDs[0] != address {
		return fmt.Errorf("%s: unexpected feed identifier", address)
	}
	self := false
	for _, link := range feed.Links {
		if maps.Equal(link.attributes(), attributes{"rel": "self", "href": address}) {
			self = true
			break
		}
	}
	if !self {
		return fmt.Errorf("%s: missing feed self link", address)
	}
	entries, expected := stringSet{}, stringSet{}
	for url, p := range pages {
		if p.elements["html"][0]["lang"] == lang && url != home {
			expected[url] = true
		}
	}
	for index, item := range feed.Entries {
		if len(item.IDs) != 1 || item.IDs[0] == "" {
			return fmt.Errorf("%s: expected one identifier in feed entry %d", address, index+1)
		}
		entries[item.IDs[0]] = true
	}
	if !maps.Equal(entries, expected) || len(entries) != len(feed.Entries) {
		return fmt.Errorf("%s: feed entries differ from the site", address)
	}
	var newest time.Time
	for _, item := range feed.Entries {
		if len(item.Updated) != 1 {
			return fmt.Errorf("%s: expected one update date in feed entry %s", address, item.IDs[0])
		}
		stamp, err := time.Parse(time.RFC3339Nano, strings.TrimSpace(item.Updated[0]))
		if err != nil {
			return fmt.Errorf("%s: incorrect feed update date: %w", address, err)
		}
		if stamp.After(newest) {
			newest = stamp
		}
	}
	if len(feed.Updated) != 1 {
		return fmt.Errorf("%s: expected one feed update date", address)
	}
	stamp, err := time.Parse(time.RFC3339Nano, strings.TrimSpace(feed.Updated[0]))
	if err != nil || newest.IsZero() || !stamp.Equal(newest) {
		return fmt.Errorf("%s: incorrect feed update date", address)
	}
	return nil
}
