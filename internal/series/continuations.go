package series

import (
	"slices"
	"strings"
	"time"
)

type anchor struct {
	slot
	headings []string
	date     time.Time
}

type programme struct {
	assignment
	anchors []anchor
	slots   map[slot]bool
	sources map[string]bool
}

func headings(title string, marker int) []string {
	if marker < 0 {
		return nil
	}
	chunks := titleDivider.Split(seasonPattern.ReplaceAllString(title[:marker], "$1"), -1)
	var prefixes []string
	for end := 1; end <= len(chunks); end++ {
		prefix := key(strings.Join(chunks[:end], " "))
		words := strings.Fields(prefix)
		slices.Sort(words)
		if len(slices.Compact(words)) >= 4 && !slices.Contains(prefixes, prefix) && !incompleteTitle.MatchString(prefix) {
			prefixes = append(prefixes, prefix)
		}
	}
	return prefixes
}

func sameHeadings(a, b []string) bool {
	for _, prefix := range a {
		if tail := b[len(b)-1]; tail == prefix || strings.HasPrefix(tail, prefix+" ") {
			return true
		}
	}
	for _, prefix := range b {
		if tail := a[len(a)-1]; tail == prefix || strings.HasPrefix(tail, prefix+" ") {
			return true
		}
	}
	return false
}

func fitsContinuation(parent *programme, number titleNumber, prefixes []string, date time.Time) bool {
	if parent.slots[number.slot] {
		return false
	}
	matched := make(map[int]bool)
	first, last, nearby := 0, 0, false
	for _, anchor := range parent.anchors {
		if !anchor.date.IsZero() && date.Sub(anchor.date).Abs() <= 120*24*time.Hour {
			nearby = true
		}
		if anchor.season == number.season && len(anchor.headings) > 0 && sameHeadings(prefixes, anchor.headings) {
			if len(matched) == 0 {
				first = anchor.episode
			}
			matched[anchor.episode] = true
			first, last = min(first, anchor.episode), max(last, anchor.episode)
		}
	}
	return nearby && len(matched) >= 2 && number.episode >= first && number.episode <= last+3
}

func attachContinuations(videos map[string]Video, keys map[string][]string, chosen map[string]assignment) {
	programmes := make(map[string]*programme)
	for id, entry := range chosen {
		p := programmes[entry.SeriesID]
		if p == nil {
			p = &programme{assignment: entry, slots: make(map[slot]bool), sources: make(map[string]bool)}
			programmes[entry.SeriesID] = p
		}
		if entry.rank[0] > p.rank[0] {
			p.assignment = entry
		}
		for _, k := range keys[id] {
			p.sources[k] = true
		}
		if entry.Number != 0 {
			v := videos[id]
			slot := slot{entry.Season, entry.Number}
			p.slots[slot] = true
			p.anchors = append(p.anchors, anchor{slot, headings(v.Title, parseNumber(v.Title).start), publication(v)})
		}
	}
	bySource := make(map[string][]*programme)
	for _, p := range programmes {
		if len(p.slots) >= 2 {
			for k := range p.sources {
				bySource[k] = append(bySource[k], p)
			}
		}
	}
	type candidateSlot struct {
		series string
		slot
	}
	pending := make(map[candidateSlot][]string)
	for id, v := range videos {
		current := chosen[id]
		date := publication(v)
		if current.rank[0] >= 3 || v.ChannelID == "" || date.IsZero() || extraTitle.MatchString(normalized(v.Title)) {
			continue
		}
		number := parseNumber(v.Title)
		prefixes := headings(v.Title, number.start)
		if number.episode == 0 || len(prefixes) == 0 {
			continue
		}
		var match *programme
		seen := make(map[string]bool)
		for _, k := range keys[id] {
			for _, parent := range bySource[k] {
				if seen[parent.SeriesID] {
					continue
				}
				seen[parent.SeriesID] = true
				if current.SeriesID != "" && (current.SeriesID == parent.SeriesID || parent.rank[0] < 3) {
					continue
				}
				if year := editionYear(v.Title); year != "" && parent.edition != "" && year != parent.edition {
					continue
				}
				if fitsContinuation(parent, number, prefixes, date) {
					if match != nil {
						seen = nil
						break
					}
					match = parent
				}
			}
			if seen == nil {
				break
			}
		}
		if match != nil && seen != nil {
			k := candidateSlot{match.SeriesID, number.slot}
			pending[k] = append(pending[k], id)
		}
	}
	for k, ids := range pending {
		if len(ids) == 1 {
			parent := programmes[k.series].assignment
			parent.Season, parent.Number = k.season, k.episode
			chosen[ids[0]] = parent
		}
	}
}
