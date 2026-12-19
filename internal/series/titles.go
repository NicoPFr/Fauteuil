package series

import (
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"golang.org/x/text/cases"
	"golang.org/x/text/unicode/norm"
)

var (
	episodePattern     = regexp.MustCompile(`(?i)(?:^|[^\pL\pN_])((?:[ée]pisode|[ée]p\.?)\s*#?\s*([0-9]{1,3})|#\s*([0-9]{1,3}))(?:$|[^\pL\pN_])`)
	seasonPattern      = regexp.MustCompile(`(?i)(^|[^\pL\pN_])(?:(?:saison|season)\s*|s)([0-9]{1,2})\b`)
	combinedPattern    = regexp.MustCompile(`(?i)(?:^|[^\pL\pN_])(s([0-9]{1,2})[ ._-]*e([0-9]{1,3}))(?:$|[^\pL\pN_])`)
	titleDivider       = regexp.MustCompile(`\s*(?:\||[:–—►▶»›➜➡→]\x{FE0F}?|\s-\s|\s•\s)\s*`)
	extraTitle         = regexp.MustCompile(`\b(?:bande annonce|trailer|teaser|opening|generique|making of|reaction|resume|extrait)\b`)
	genericTitle       = regexp.MustCompile(`^(?:youtube|videos?|vlogs?|best of|mes videos|films?|episodes?|shorts?|uploads|bonus|saison [0-9]+|[0-9]+)$`)
	formatTitle        = regexp.MustCompile(`^(?:films?|documentaires?|chansons?|clips?|emissions?|videos?|reportages?|tutoriels?|dessins? animes?)(?: (?:complet(?:e|s|es)?|integral(?:e|es|s)?|officiel(?:le|les|s)?|animalier(?:e|s|es)?|hommage|gratuit(?:e|es|s)?|en|francais|anglais|vf|vostfr|hd|4k|1080p))*$`)
	genreTitle         = regexp.MustCompile(`^(?:(?:animation|famille|comedie|drame|action|aventure|fantastique|enfants)(?: |$))+$`)
	incompleteTitle    = regexp.MustCompile(`(?i)(?:\b(?:l|d|j|t|s|n|qu)['’]|\b(?:de|du|des|le|la|les|un|une))\s*$`)
	bannerPattern      = regexp.MustCompile(`^\s*\[([^\]]{5,65})\]\s*\S`)
	creditDivider      = regexp.MustCompile(`(?i)\s+(?:et|and|&|×|\+)\s+`)
	variableTail       = regexp.MustCompile(`(?i)\s+(?:avec|with|chez|à|au|aux|dans|in|at)\s+`)
	durationLabel      = regexp.MustCompile(`^[0-9]+(?:h|hrs?|heures?|hours?)$`)
	programmeConnector = regexp.MustCompile(`(?i)(?:\b(?:et|and)\b|[&+])`)
	editionPattern     = regexp.MustCompile(`(?i)\b(?:[ée]dition|mill[ée]sime)\s+((?:19|20)[0-9]{2})\b`)
	editionOnly        = regexp.MustCompile(`^(?:19|20)[0-9]{2}$`)
	bannerExclusions   = []string{"video speciale", "video exclusive", "partenariat", "sponsorise"}
)

func normalized(s string) string {
	s = norm.NFKD.String(cases.Fold().String(s))
	var words strings.Builder
	for _, r := range s {
		switch {
		case unicode.IsLetter(r) || unicode.IsNumber(r):
			words.WriteRune(r)
		case !unicode.IsMark(r):
			words.WriteByte(' ')
		}
	}
	return strings.Join(strings.Fields(words.String()), " ")
}

func key(s string) string { return normalized(programmeConnector.ReplaceAllString(s, " et ")) }

func trimLabel(s string) string { return strings.Trim(s, " \t-–—:|•·[]()") }

func usefulLabel(label, channel string) bool {
	k := key(label)
	return len([]rune(k)) >= 5 && len([]rune(k)) <= 65 && k != key(channel) &&
		!genericTitle.MatchString(k) && !formatTitle.MatchString(k) &&
		!genreTitle.MatchString(k) && !incompleteTitle.MatchString(label)
}

type slot struct{ season, episode int }

type titleNumber struct {
	slot
	start, end int
}

func parseNumber(title string) titleNumber {
	if combined := combinedPattern.FindStringSubmatchIndex(title); combined != nil {
		return titleNumber{slot{number(title[combined[4]:combined[5]]), number(title[combined[6]:combined[7]])}, combined[2], combined[3]}
	}
	result := titleNumber{start: -1}
	if season := seasonPattern.FindStringSubmatch(title); season != nil {
		result.season = number(season[2])
	}
	if match := episodePattern.FindStringSubmatchIndex(title); match != nil {
		capture := 4
		if match[capture] < 0 {
			capture = 6
		}
		result.episode = number(title[match[capture]:match[capture+1]])
		result.start, result.end = match[2], match[3]
	}
	return result
}

func number(s string) int {
	value, _ := strconv.Atoi(s)
	return value
}

type hint struct {
	title string
	slot
	strength int
}

func hints(v Video) []hint {
	if extraTitle.MatchString(normalized(v.Title)) {
		return nil
	}
	n := parseNumber(v.Title)
	var out []hint
	for _, boundary := range variableTail.FindAllStringIndex(v.Title, -1) {
		label := trimLabel(v.Title[:boundary[0]])
		tokens := strings.Fields(normalized(label))
		if (len(tokens) >= 4 || len(tokens) >= 2 && durationLabel.MatchString(tokens[len(tokens)-1])) && usefulLabel(label, v.Channel) {
			out = append(out, hint{label, n.slot, 1})
		}
	}
	if banner := bannerPattern.FindStringSubmatch(v.Title); banner != nil &&
		usefulLabel(banner[1], v.Channel) && !slices.Contains(bannerExclusions, normalized(banner[1])) {
		out = append(out, hint{banner[1], n.slot, 2})
	}
	if n.start >= 0 {
		parts := titleDivider.Split(seasonPattern.ReplaceAllString(v.Title[:n.start], "$1"), -1)
		var label string
		for i := len(parts) - 1; i >= 0 && label == ""; i-- {
			label = trimLabel(parts[i])
		}
		before := usefulLabel(label, v.Channel)
		if !before {
			label = trimLabel(titleDivider.Split(seasonPattern.ReplaceAllString(v.Title[n.end:], "$1"), -1)[0])
		}
		if usefulLabel(label, v.Channel) {
			strength := 2
			if before && !strings.HasPrefix(v.Title[n.start:], "#") {
				strength = 3
			}
			out = append(out, hint{label, n.slot, strength})
		}
	}
	parts := titleDivider.Split(v.Title, -1)
	if len(parts) < 2 {
		return out
	}
	publisherSuffix := len(parts) >= 3 && normalized(parts[len(parts)-1]) == normalized(v.Channel)
	for i, part := range parts {
		label := trimLabel(seasonPattern.ReplaceAllString(part, "$1"))
		if len(strings.Fields(normalized(label))) < 2 || episodePattern.MatchString(label) || combinedPattern.MatchString(label) || !usefulLabel(label, v.Channel) {
			continue
		}
		strength := 1
		if publisherSuffix && i > 0 && i < len(parts)-1 || n.start >= 0 && i == 0 {
			strength = 2
		}
		out = append(out, hint{label, n.slot, strength})
	}
	return out
}

func editionYear(title string) string {
	if match := editionPattern.FindStringSubmatch(title); match != nil {
		return match[1]
	}
	for _, part := range titleDivider.Split(title, -1) {
		if editionOnly.MatchString(part) {
			return part
		}
	}
	return ""
}

// TitleKey retains the normalized form stored by previous catalogue versions.
func TitleKey(title string) string { return normalized(title) }

func MatchNumbered(v Video, title string) (season, episode int, matched bool) {
	label := key(title)
	for _, hint := range hints(v) {
		if hint.episode != 0 && key(hint.title) == label {
			return hint.season, hint.episode, true
		}
	}
	return 0, 0, false
}

func Numbering(title string) (season, episode int) {
	n := parseNumber(title)
	return n.season, n.episode
}
