// Package series identifies programmes from recurring metadata in a video catalogue.
package series

import (
	"cmp"
	"crypto/sha256"
	"fmt"
	"maps"
	"slices"
	"strings"
	"time"
)

type Video struct {
	ID, Title, Channel, ChannelID, PublishedAt string
}

type PlaylistEntry struct {
	Playlist, Title, Video string
	Position               int
}

type Episode struct {
	SeriesID, Title string
	Season, Number  int
	Position        int
}

type assignment struct {
	Episode
	edition string
	rank    [4]int
}

type members map[string]hint

func addHint(m members, id string, value hint) {
	prior := m[id]
	if prior.strength >= value.strength {
		prior, value = value, prior
	}
	if value.season == 0 {
		value.season = prior.season
	}
	if value.episode == 0 {
		value.episode = prior.episode
	}
	m[id] = value
}

func credits(name string) []string {
	var parts []string
	for _, part := range creditDivider.Split(name, -1) {
		if name := normalized(part); name != "" && !slices.Contains(parts, name) {
			parts = append(parts, name)
		}
	}
	slices.Sort(parts)
	return parts
}

func publisherKeys(videos map[string]Video) map[string][]string {
	observed := make(map[string]map[string]bool)
	standalone := make(map[string]bool)
	parts := make(map[string][]string)
	for _, v := range videos {
		name := normalized(v.Channel)
		parts[v.ID] = credits(v.Channel)
		standalone[name] = standalone[name] || len(parts[v.ID]) == 1
		if v.ChannelID != "" {
			if observed[name] == nil {
				observed[name] = make(map[string]bool)
			}
			observed[name][v.ChannelID] = true
		}
	}
	knownPublisher := func(name string) string {
		if ids := observed[name]; len(ids) == 1 {
			for id := range ids {
				return id
			}
		}
		return name
	}
	keys := make(map[string][]string, len(videos))
	for _, v := range videos {
		name := normalized(v.Channel)
		if name == "" || name == "youtube" {
			continue
		}
		publisher := v.ChannelID
		if publisher == "" {
			publisher = knownPublisher(name)
		}
		group := []string{publisher}
		if len(parts[v.ID]) > 1 {
			group = append(group, "collab:"+strings.Join(parts[v.ID], "|"))
			for _, name := range parts[v.ID] {
				if source := knownPublisher(name); standalone[name] && len(observed[name]) <= 1 && !slices.Contains(group, source) {
					group = append(group, source)
				}
			}
		}
		keys[v.ID] = group
	}
	return keys
}

type publisherGroup struct {
	publisher string
	size      int
	videos    members
}

// linkedPublishers connects credits only if the same recording provides
// evidence for both publishers playing the same programme.
func linkedPublishers(byPublisher map[string]members) []publisherGroup {
	var groups []publisherGroup
	for _, publisher := range slices.Sorted(maps.Keys(byPublisher)) {
		direct := byPublisher[publisher]
		group := publisherGroup{publisher, len(direct), maps.Clone(direct)}
		remaining := groups[:0]
		for _, other := range groups {
			overlap := false
			for id := range other.videos {
				if _, exists := group.videos[id]; exists {
					overlap = true
					break
				}
			}
			if !overlap {
				remaining = append(remaining, other)
				continue
			}
			if other.size > group.size || other.size == group.size && other.publisher > group.publisher {
				group.publisher, group.size = other.publisher, other.size
			}
			for id, value := range other.videos {
				addHint(group.videos, id, value)
			}
		}
		groups = append(remaining, group)
	}
	return groups
}

type edition struct {
	year   string
	videos members
}

func publication(v Video) time.Time {
	date := v.PublishedAt
	var parsed time.Time
	switch {
	case len(date) == 8:
		parsed, _ = time.Parse("20060102", date)
	case len(date) >= 10:
		parsed, _ = time.Parse("2006-01-02", date[:10])
	}
	return parsed
}

// Distinct editions share a programme name and must stay separate. A
// numbering reset after eight months is evidence of a separate release.
func separateEditions(group members, catalogue map[string]Video) []edition {
	explicit := make(map[string]members)
	var dated []string
	for id, evidence := range group {
		v := catalogue[id]
		if year := editionYear(v.Title); year != "" {
			if explicit[year] == nil {
				explicit[year] = make(members)
			}
			explicit[year][id] = evidence
		}
		if evidence.episode != 0 && !publication(v).IsZero() {
			dated = append(dated, id)
		}
	}
	if len(explicit) > 1 {
		for _, id := range dated {
			year := publication(catalogue[id]).Format("2006")
			if entries := explicit[year]; entries != nil && editionYear(catalogue[id].Title) == "" {
				entries[id] = group[id]
			}
		}
		var editions []edition
		for _, year := range slices.Sorted(maps.Keys(explicit)) {
			editions = append(editions, edition{year, explicit[year]})
		}
		return editions
	}
	slices.SortFunc(dated, func(a, b string) int { return chronological(catalogue[a], catalogue[b]) })
	runs := []edition{{videos: make(members)}}
	last := make(map[int]string)
	for _, id := range dated {
		value := group[id]
		date := publication(catalogue[id])
		year := date.Format("2006")
		if other := last[value.season]; other != "" && value.episode <= group[other].episode &&
			date.Sub(publication(catalogue[other])) >= 240*24*time.Hour {
			runs = append(runs, edition{videos: make(members)})
			clear(last)
		}
		run := &runs[len(runs)-1]
		if run.year == "" {
			run.year = year
		}
		run.videos[id] = value
		last[value.season] = id
	}
	if len(runs) == 1 {
		return []edition{{videos: group}}
	}
	for _, run := range runs {
		pruneDetachedEpisodes(run.videos, catalogue)
	}
	return runs
}

// A weak title fragment cannot attach an isolated episode to an edition
// whose explicitly numbered episodes were released years apart from it.
func pruneDetachedEpisodes(group members, catalogue map[string]Video) {
	var anchors []time.Time
	for id, evidence := range group {
		if evidence.strength >= 3 {
			anchors = append(anchors, publication(catalogue[id]))
		}
	}
	if len(anchors) == 0 {
		return
	}
	for id, evidence := range group {
		if evidence.strength >= 3 {
			continue
		}
		day := publication(catalogue[id])
		near := slices.ContainsFunc(anchors, func(anchor time.Time) bool {
			return day.Sub(anchor).Abs() <= 120*24*time.Hour
		})
		if !near {
			delete(group, id)
		}
	}
}

func chronological(a, b Video) int {
	left, right := publication(a), publication(b)
	if left.IsZero() != right.IsZero() {
		if left.IsZero() {
			return 1
		}
		return -1
	}
	if order := left.Compare(right); order != 0 {
		return order
	}
	return cmp.Compare(a.ID, b.ID)
}

func inferEvidence(videos map[string]Video, keys map[string][]string, playlists []PlaylistEntry) map[string]map[string]members {
	result := make(map[string]map[string]members)
	record := func(id, publisher string, value hint) {
		k := key(value.title)
		if result[k] == nil {
			result[k] = make(map[string]members)
		}
		if result[k][publisher] == nil {
			result[k][publisher] = make(members)
		}
		addHint(result[k][publisher], id, value)
	}
	for _, v := range videos {
		for _, value := range hints(v) {
			for _, publisher := range keys[v.ID] {
				record(v.ID, publisher, value)
			}
		}
	}
	type curated struct {
		id string
		hint
	}
	type groupKey struct{ playlist, publisher string }
	groups := make(map[groupKey][]curated)
	for _, entry := range playlists {
		v, exists := videos[entry.Video]
		season := parseNumber(entry.Title).season
		label := trimLabel(seasonPattern.ReplaceAllString(entry.Title, "$1"))
		if !exists || season == 0 || !usefulLabel(label, v.Channel) || extraTitle.MatchString(normalized(v.Title)) {
			continue
		}
		episode := parseNumber(v.Title).episode
		if episode == 0 {
			episode = entry.Position + 1
		}
		for _, publisher := range keys[v.ID] {
			k := groupKey{entry.Playlist, publisher}
			groups[k] = append(groups[k], curated{v.ID, hint{label, slot{season, episode}, 3}})
		}
	}
	for k, group := range groups {
		if len(group) >= 2 {
			for _, entry := range group {
				record(entry.id, k.publisher, entry.hint)
			}
		}
	}
	return result
}

func chooseEpisodes(videos map[string]Video, evidence map[string]map[string]members) map[string]assignment {
	chosen := make(map[string]assignment)
	for _, key := range slices.Sorted(maps.Keys(evidence)) {
		for _, publisher := range linkedPublishers(evidence[key]) {
			for _, edition := range separateEditions(publisher.videos, videos) {
				applyEdition(chosen, videos, edition, publisher.publisher, key)
			}
		}
	}
	return chosen
}

func applyEdition(chosen map[string]assignment, videos map[string]Video, edition edition, publisher, key string) {
	slots := make(map[slot]bool)
	for _, evidence := range edition.videos {
		if evidence.episode != 0 {
			slots[evidence.slot] = true
		}
	}
	var best hint
	distinct := make(map[string]bool)
	count := 0
	for _, id := range slices.Sorted(maps.Keys(edition.videos)) {
		candidate := edition.videos[id]
		if len(slots) >= 2 && candidate.episode == 0 {
			continue
		}
		distinct[normalized(videos[id].Title)] = true
		count++
		if betterLabel(candidate, best) {
			best = candidate
		}
	}
	required := 2
	if best.strength < 2 {
		required = 3
	}
	if max(len(distinct), len(slots)) < required {
		return
	}
	identity, label := publisher+"\x00"+key, best.title
	if edition.year != "" {
		identity += "\x00" + edition.year
		if editionYear(label) == "" {
			label += " (" + edition.year + ")"
		}
	}
	sum := sha256.Sum256([]byte(identity))
	seriesID := fmt.Sprintf("youtube:%x", sum[:10])
	for id, evidence := range edition.videos {
		if len(slots) >= 2 && evidence.episode == 0 {
			continue
		}
		rank := [4]int{evidence.strength, best.strength, len(key), count}
		if previous := chosen[id]; slices.Compare(rank[:], previous.rank[:]) > 0 {
			chosen[id] = assignment{Episode{SeriesID: seriesID, Title: label, Season: evidence.season, Number: evidence.episode}, edition.year, rank}
		}
	}
}

func betterLabel(a, b hint) bool {
	if a.strength != b.strength {
		return a.strength > b.strength
	}
	upperA, upperB := strings.ToUpper(a.title) == a.title, strings.ToUpper(b.title) == b.title
	if upperA != upperB {
		return !upperA
	}
	return len(a.title) > len(b.title)
}

func Detect(videos map[string]Video, playlists []PlaylistEntry) map[string]Episode {
	keys := publisherKeys(videos)
	chosen := chooseEpisodes(videos, inferEvidence(videos, keys, playlists))
	attachContinuations(videos, keys, chosen)
	groups := make(map[string][]string)
	for id, episode := range chosen {
		groups[episode.SeriesID] = append(groups[episode.SeriesID], id)
	}
	result := make(map[string]Episode, len(chosen))
	for _, group := range groups {
		if len(group) < 2 {
			continue
		}
		slices.SortFunc(group, func(a, b string) int {
			left, right := chosen[a], chosen[b]
			if order := numberOrder(left.Season, right.Season); order != 0 {
				return order
			}
			if order := numberOrder(left.Number, right.Number); order != 0 {
				return order
			}
			return chronological(videos[a], videos[b])
		})
		for pos, id := range group {
			episode := chosen[id].Episode
			episode.Position = pos + 1
			result[id] = episode
		}
	}
	return result
}

func numberOrder(a, b int) int {
	if a == b {
		return 0
	}
	if a == 0 {
		return 1
	}
	if b == 0 {
		return -1
	}
	return cmp.Compare(a, b)
}
