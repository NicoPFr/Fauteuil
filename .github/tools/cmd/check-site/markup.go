package main

import (
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"regexp"
	"strconv"
	"strings"

	"golang.org/x/net/html"
)

var (
	titlePattern  = regexp.MustCompile(`<title>([^<]+)</title>`)
	jsonLDPattern = regexp.MustCompile(`(?s)<script type="application/ld[+]json">(.+?)</script>`)
)

type attributes map[string]string

type page struct {
	text     string
	elements map[string][]attributes
	ids      stringSet
}

func parsePage(text string) (page, error) {
	p := page{text: text, elements: make(map[string][]attributes), ids: stringSet{}}
	tokens := html.NewTokenizer(strings.NewReader(text))
	for {
		switch tokens.Next() {
		case html.ErrorToken:
			if err := tokens.Err(); err != io.EOF {
				return page{}, err
			}
			return p, nil
		case html.StartTagToken, html.SelfClosingTagToken:
			tag := tokens.Token()
			attrs := make(attributes, len(tag.Attr))
			for _, attr := range tag.Attr {
				attrs[attr.Key] = attr.Val
			}
			if id, found := attrs["id"]; found {
				p.ids[id] = true
			}
			p.elements[tag.Data] = append(p.elements[tag.Data], attrs)
		}
	}
}

func (p page) selectElements(tag string, wanted attributes) []attributes {
	var matching []attributes
	for _, attrs := range p.elements[tag] {
		match := true
		for key, value := range wanted {
			if attrs[key] != value {
				match = false
				break
			}
		}
		if match {
			matching = append(matching, attrs)
		}
	}
	return matching
}

func (p page) noIndex(ignoreCase bool) bool {
	for _, tag := range p.selectElements("meta", attributes{"name": "robots"}) {
		content := tag["content"]
		if ignoreCase {
			content = strings.ToLower(content)
		}
		if strings.Contains(content, "noindex") {
			return true
		}
	}
	return false
}

func (p page) check(address string, pairs map[string]attributes, titles, descriptions stringSet) error {
	doc := p.elements["html"]
	if len(doc) != 1 {
		return fmt.Errorf("%s: missing HTML element", address)
	}
	lang := doc[0]["lang"]
	if (lang != "fr" && lang != "en") || pairs[address][lang] != address {
		return fmt.Errorf("%s: wrong HTML language", address)
	}
	if len(p.elements["h1"]) != 1 {
		return fmt.Errorf("%s: expected a single H1", address)
	}
	canonical := p.selectElements("link", attributes{"rel": "canonical"})
	if len(canonical) != 1 || !maps.Equal(canonical[0], attributes{"rel": "canonical", "href": address}) {
		return fmt.Errorf("%s: expected one self-referencing canonical", address)
	}
	alternates := attributes{}
	for _, tag := range p.selectElements("link", attributes{"rel": "alternate"}) {
		if lang, hasLanguage := tag["hreflang"]; hasLanguage {
			alternates[lang] = tag["href"]
		}
	}
	if !maps.Equal(alternates, pairs[address]) {
		return fmt.Errorf("%s: page and sitemap language links differ", address)
	}
	if alternates["x-default"] != alternates["fr"] {
		return fmt.Errorf("%s: wrong default language", address)
	}
	for _, candidate := range alternates {
		if !maps.Equal(pairs[candidate], alternates) {
			return fmt.Errorf("%s: language links are not reciprocal", address)
		}
	}
	if p.noIndex(true) {
		return fmt.Errorf("%s: unexpected noindex", address)
	}
	title := titlePattern.FindStringSubmatch(p.text)
	if title == nil || strings.TrimSpace(title[1]) == "" || titles[title[1]] {
		return fmt.Errorf("%s: missing or duplicate title", address)
	}
	titles[title[1]] = true
	desc := p.selectElements("meta", attributes{"name": "description"})
	if len(desc) != 1 || desc[0]["content"] == "" || descriptions[desc[0]["content"]] {
		return fmt.Errorf("%s: missing or duplicate description", address)
	}
	descriptions[desc[0]["content"]] = true
	if len(p.selectElements("meta", attributes{"property": "og:url", "content": address})) == 0 {
		return fmt.Errorf("%s: wrong share URL", address)
	}
	for _, image := range p.elements["img"] {
		_, alt := image["alt"]
		width, _ := strconv.Atoi(strings.TrimSpace(image["width"]))
		height, _ := strconv.Atoi(strings.TrimSpace(image["height"]))
		if !alt || width <= 0 || height <= 0 {
			return fmt.Errorf("%s: images need alternative text and dimensions", address)
		}
	}
	return p.checkStructuredData(address)
}

func (p page) checkStructuredData(address string) error {
	payload := jsonLDPattern.FindStringSubmatch(p.text)
	if payload == nil {
		return fmt.Errorf("%s: missing JSON-LD", address)
	}
	var structured struct {
		Type     string            `json:"@type"`
		URL      string            `json:"url"`
		Elements []json.RawMessage `json:"itemListElement"`
	}
	if err := json.Unmarshal([]byte(payload[1]), &structured); err != nil {
		return fmt.Errorf("%s: invalid JSON-LD: %w", address, err)
	}
	if address == site || address == site+"en/" {
		if structured.Type != "SoftwareApplication" || structured.URL != address {
			return fmt.Errorf("%s: invalid software JSON-LD", address)
		}
		return nil
	}
	var last struct {
		Item string `json:"item"`
	}
	if structured.Type != "BreadcrumbList" || len(structured.Elements) == 0 ||
		json.Unmarshal(structured.Elements[len(structured.Elements)-1], &last) != nil || last.Item != address {
		return fmt.Errorf("%s: invalid breadcrumb JSON-LD", address)
	}
	return nil
}
