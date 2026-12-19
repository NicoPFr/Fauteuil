package portability

import (
	"errors"
	"io"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/net/html"
)

var (
	localDate = regexp.MustCompile(`^(?:(\d{1,2}) ([a-z]+)|([a-z]+) (\d{1,2})) (\d{4})(?: a)? (\d{1,2}):(\d{2}):(\d{2})(?: (am|pm))?(?: ([a-z]+))?$`)
	months    = map[string]time.Month{
		"jan": 1, "janv": 1, "january": 1, "janvier": 1,
		"feb": 2, "fev": 2, "fevr": 2, "february": 2, "fevrier": 2,
		"mar": 3, "march": 3, "mars": 3, "apr": 4, "avr": 4, "april": 4, "avril": 4,
		"may": 5, "mai": 5, "jun": 6, "juin": 6, "june": 6,
		"jul": 7, "juil": 7, "july": 7, "juillet": 7,
		"aug": 8, "aout": 8, "august": 8, "sep": 9, "sept": 9, "september": 9, "septembre": 9,
		"oct": 10, "october": 10, "octobre": 10, "nov": 11, "november": 11, "novembre": 11,
		"dec": 12, "december": 12, "decembre": 12,
	}
	zones = map[string]int{
		"": 0, "utc": 0, "gmt": 0, "cet": 1, "cest": 2,
		"est": -5, "edt": -4, "cst": -6, "cdt": -5,
		"mst": -7, "mdt": -6, "pst": -8, "pdt": -7,
	}
)

func htmlTime(value string) time.Time {
	if date := archiveTime(value); !date.IsZero() {
		return date
	}
	value = strings.NewReplacer(",", " ", ".", " ").Replace(asciiWords(value))
	match := localDate.FindStringSubmatch(strings.Join(strings.Fields(value), " "))
	if match == nil {
		return time.Time{}
	}
	dayText, monthText := match[1], match[2]
	if dayText == "" {
		dayText, monthText = match[4], match[3]
	}
	day, _ := strconv.Atoi(dayText)
	year, _ := strconv.Atoi(match[5])
	hour, _ := strconv.Atoi(match[6])
	minute, _ := strconv.Atoi(match[7])
	second, _ := strconv.Atoi(match[8])
	month, zone := months[monthText], match[10]
	offset, known := zones[zone]
	if !known || month == 0 || day < 1 || hour > 23 || minute > 59 || second > 59 {
		return time.Time{}
	}
	if meridiem := match[9]; meridiem != "" {
		if hour < 1 || hour > 12 {
			return time.Time{}
		}
		hour %= 12
		if meridiem == "pm" {
			hour += 12
		}
	}
	date := time.Date(year, month, day, hour, minute, second, 0, time.FixedZone(zone, offset*3600))
	if date.Day() != day || date.Month() != month {
		return time.Time{}
	}
	return date
}

type htmlActivity struct {
	divDepth, recordDepth, contentDepth int
	hasContent, firstLine, watched, ad  bool
	hidden, source, explicit, adTail    string
	line                                strings.Builder
	date                                time.Time
	cutoff                              time.Time
	found                               map[string]float64
}

func readHTMLEvents(source io.Reader, cutoff time.Time, found map[string]float64) error {
	parser := html.NewTokenizer(source)
	parser.SetMaxBuf(4 << 20)
	activity := htmlActivity{found: found, cutoff: cutoff}
	for {
		kind := parser.Next()
		if kind == html.ErrorToken {
			if !errors.Is(parser.Err(), io.EOF) || activity.contentDepth > 0 || activity.recordDepth > 0 {
				return archiveError("document HTML tronqué ou illisible")
			}
			return nil
		}
		if !utf8.Valid(parser.Raw()) {
			return archiveError("document HTML non UTF-8")
		}
		switch kind {
		case html.StartTagToken, html.SelfClosingTagToken:
			token := parser.Token()
			activity.start(token)
			if kind == html.SelfClosingTagToken {
				if err := activity.end(token.Data); err != nil {
					return err
				}
			}
		case html.EndTagToken:
			if err := activity.end(parser.Token().Data); err != nil {
				return err
			}
		case html.TextToken:
			activity.text(string(parser.Text()))
		}
	}
}

func attr(token html.Token, name string) string {
	for _, attribute := range token.Attr {
		if attribute.Key == name {
			return attribute.Val
		}
	}
	return ""
}

func (a *htmlActivity) start(token html.Token) {
	if a.hidden != "" {
		return
	}
	switch token.Data {
	case "script", "style":
		a.hidden = token.Data
	case "div":
		a.divDepth++
		classes := strings.Fields(attr(token, "class"))
		if a.recordDepth == 0 && slices.Contains(classes, "outer-cell") {
			a.recordDepth = a.divDepth
		}
		if !a.hasContent && slices.Contains(classes, "content-cell") && slices.Contains(classes, "mdl-typography--body-1") {
			a.contentDepth, a.hasContent, a.firstLine = a.divDepth, true, true
		}
	case "br":
		if a.contentDepth > 0 {
			a.finishLine()
		}
	case "a":
		if a.contentDepth > 0 && a.source == "" {
			a.source = attr(token, "href")
		}
	case "time":
		if a.contentDepth > 0 && attr(token, "datetime") != "" {
			a.explicit = attr(token, "datetime")
		}
	}
}

func (a *htmlActivity) text(value string) {
	if a.hidden != "" {
		return
	}
	if a.contentDepth > 0 {
		remaining := max(0, 4096-a.line.Len())
		a.line.WriteString(value[:min(len(value), remaining)])
	}
	if !a.ad && (a.recordDepth > 0 || a.contentDepth > 0) {
		normalized := strings.Join(strings.Fields(strings.ToLower(value)), " ")
		a.ad = strings.Contains(a.adTail+" "+normalized, "google ads")
		if normalized != "" {
			a.adTail = normalized[max(0, len(normalized)-32):]
		}
	}
}

func (a *htmlActivity) finishLine() {
	line := a.line.String()
	a.line.Reset()
	if a.firstLine {
		a.watched, a.firstLine = watchedTitle(line), false
	} else if a.watched && a.date.IsZero() {
		a.date = htmlTime(line)
	}
}

func (a *htmlActivity) end(tag string) error {
	if a.hidden != "" {
		if tag == a.hidden {
			a.hidden = ""
		}
		return nil
	}
	if tag != "div" || a.divDepth == 0 {
		return nil
	}
	defer func() { a.divDepth-- }()
	if a.divDepth == a.contentDepth {
		a.contentDepth = 0
		a.finishLine()
		if a.recordDepth == 0 {
			return a.finishRecord()
		}
	}
	if a.divDepth == a.recordDepth {
		a.recordDepth = 0
		return a.finishRecord()
	}
	return nil
}

func (a *htmlActivity) finishRecord() error {
	defer func() {
		a.hasContent, a.firstLine, a.watched, a.ad = false, false, false, false
		a.source, a.explicit, a.adTail = "", "", ""
		a.date = time.Time{}
		a.line.Reset()
	}()
	if !a.watched || a.ad {
		return nil
	}
	id := watchID(a.source)
	if id == "" {
		return nil
	}
	if a.explicit != "" {
		a.date = htmlTime(a.explicit)
	}
	if a.date.IsZero() {
		return archiveError("format de date HTML inconnu")
	}
	recordWatch(a.found, id, a.date, a.cutoff)
	return nil
}
