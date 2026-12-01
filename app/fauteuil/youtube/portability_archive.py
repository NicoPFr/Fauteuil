"""Read viewing events from Google Data Portability archives in memory."""

import io
import json
import re
import time
import unicodedata
import urllib.parse as up
import urllib.request
import zipfile
from datetime import datetime, timedelta, timezone
from html.parser import HTMLParser
from pathlib import PurePosixPath

from fauteuil.youtube.google import google_ssl_context
from fauteuil.youtube.links import youtube_link

MAX_ARCHIVE = 64 * 1024 * 1024
MAX_EXPANDED = 128 * 1024 * 1024
MAX_PARTS = 24
WATCH_TITLE = re.compile(r"^(?:watched|viewed|(?:vous avez |a )?regardé|(?:vous avez )?visionné|vista|visto|angesehen|assistiu)\b", re.I)



class ArchiveError(ValueError):
    """The provider returned an unsupported or unreadable export."""

def timestamp(value):
    try:
        # RFC 3339 normalizes to UTC. Israel and EU accounts may export explicit offsets.
        date = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return date.timestamp() if date.tzinfo else 0
    except (ValueError, AttributeError, OSError, OverflowError):
        return 0


def _watch_events(document, dedicated, cutoff):
    if not isinstance(document, list):
        raise ArchiveError("Le contenu de l’archive YouTube est inconnu.")
    found = {}
    for entry in document:
        if not isinstance(entry, dict):
            continue
        if not dedicated and not WATCH_TITLE.match(str(entry.get("title") or "")):
            continue
        source = entry.get("titleUrl")
        if not isinstance(source, str):
            continue
        details = entry.get("details")
        if isinstance(details, list) and any(
            "google ads" in str(item.get("name", "")).casefold()
            for item in details if isinstance(item, dict)
        ):
            continue
        if source.startswith("https://music.youtube.com/"):
            source = source.replace("https://music.youtube.com/", "https://www.youtube.com/", 1)
        ident, _ = youtube_link(source)
        date = timestamp(entry.get("time"))
        if ident and 0 < date <= cutoff:
            found[ident] = max(date, found.get(ident, 0))
    return found



MONTHS = """jan janv january janvier|feb fev fevr february fevrier|mar march mars|apr avr april avril|
may mai|jun juin june|jul juil july juillet|aug aout august|sep sept september septembre|
oct october octobre|nov november novembre|dec december decembre"""
MONTH_NUMBER = {
    name: index for index, choices in enumerate(MONTHS.split("|"), 1) for name in choices.split()
}
OFFSETS = {"utc": 0, "gmt": 0, "cet": 1, "cest": 2, "est": -5, "edt": -4,
           "cst": -6, "cdt": -5, "mst": -7, "mdt": -6, "pst": -8, "pdt": -7}


def _html_timestamp(value):
    fixed = timestamp(value)
    if fixed:
        return fixed
    normalized = unicodedata.normalize("NFKD", value.casefold())
    normalized = "".join(c for c in normalized if not unicodedata.combining(c))
    normalized = " ".join(normalized.replace(",", " ").replace(".", " ").split())
    match = re.fullmatch(
        r"(?:(\d{1,2}) ([a-z]+)|([a-z]+) (\d{1,2})) (\d{4})(?: a)? "
        r"(\d{1,2}):(\d{2}):(\d{2})(?: (am|pm))?(?: ([a-z]+))?", normalized
    )
    if not match:
        return 0
    day_a, month_a, month_b, day_b, year, hour, minute, second, meridiem, zone = match.groups()
    if zone and zone not in OFFSETS:
        return 0
    hour = int(hour)
    if meridiem:
        hour = hour % 12 + (12 if meridiem == "pm" else 0)
    try:
        date = datetime(int(year), MONTH_NUMBER[month_a or month_b], int(day_a or day_b), hour,
                        int(minute), int(second), tzinfo=timezone(timedelta(hours=OFFSETS.get(zone, 0))))
        return date.timestamp()
    except (ValueError, KeyError, OSError):
        return 0


class ActivityHTML(HTMLParser):
    """Read the content cells without executing or rendering the exported page."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.depth = 0
        self.record_depth = 0
        self.content_depth = 0
        self.lines = []
        self.description = []
        self.source = None
        self.metadata_date = None
        self.records = []

    def handle_starttag(self, tag, attributes):
        attributes = dict(attributes)
        if tag == "div":
            self.depth += 1
            classes = attributes.get("class", "").split()
            if "outer-cell" in classes and not self.record_depth:
                self.record_depth = self.depth
            if ("content-cell" in classes and "mdl-typography--body-1" in classes
                    and not self.content_depth and not self.lines):
                self.content_depth = self.depth
                self.lines.append([])
        elif self.content_depth:
            if tag == "br":
                self.lines.append([])
            elif tag == "a" and self.source is None:
                self.source = attributes.get("href")
            elif tag == "time" and attributes.get("datetime"):
                self.metadata_date = attributes["datetime"]

    def handle_data(self, data):
        if self.content_depth:
            self.lines[-1].append(data)
        if self.record_depth:
            self.description.append(data)

    def handle_endtag(self, tag):
        if tag != "div":
            return
        if self.depth == self.content_depth:
            self.content_depth = 0
            if not self.record_depth:
                self.finish_record()
        if self.depth == self.record_depth:
            self.finish_record()
            self.record_depth = 0
        self.depth -= 1

    def finish_record(self):
        if self.source and self.lines:
            lines = ["".join(line).strip() for line in self.lines]
            self.records.append((lines[0], self.source, self.metadata_date, lines[1:], " ".join(self.description)))
        self.source, self.metadata_date = None, None
        self.lines, self.description = [], []


def _html_watch_events(stream, cutoff):
    parser = ActivityHTML()
    parser.feed(stream.read().decode("utf-8-sig"))
    parser.close()
    results = {}
    for title, source, documented_time, lines, description in parser.records:
        if not WATCH_TITLE.match(title) or "google ads" in description.casefold():
            continue
        begins = [documented_time] if documented_time else lines
        date = next((stamp for value in begins if (stamp := _html_timestamp(value))), 0)
        if not date:
            raise ArchiveError("Le format de date de l’activité YouTube est inconnu.")
        event = {"title": title, "titleUrl": source, "time": datetime.fromtimestamp(date, timezone.utc).isoformat()}
        for ident, watched_at in _watch_events([event], False, cutoff).items():
            results[ident] = max(watched_at, results.get(ident, 0))
    return results


def archive_events(data, cutoff, budget):
    results = {}
    try:
        archive = zipfile.ZipFile(io.BytesIO(data))
    except zipfile.BadZipFile as error:
        raise ArchiveError("Google n’a pas fourni une archive ZIP lisible.") from error
    with archive:
        members = []
        for member in archive.infolist():
            name = PurePosixPath(member.filename)
            stem = name.stem.casefold()
            suffix = name.suffix.casefold()
            if member.is_dir() or suffix not in (".json", ".html"):
                continue
            if re.search(r"watch|histor|activit", stem) or any(
                "youtube" in part.casefold() for part in name.parts[:-1]
            ):
                members.append((member, suffix, "watch-history" in stem or "regard" in stem))
        if any(suffix == ".json" for _, suffix, _ in members):
            members = [item for item in members if item[1] == ".json"]
        for member, suffix, dedicated in members:
            if member.file_size > budget:
                raise ArchiveError("L’archive d’historique dépasse la taille prise en charge.")
            budget -= member.file_size
            with archive.open(member) as stream:
                events = (
                    _watch_events(json.load(stream), dedicated, cutoff)
                    if suffix == ".json" else _html_watch_events(stream, cutoff)
                )
            for ident, date in events.items():
                results[ident] = max(date, results.get(ident, 0))
    return results, bool(members), budget


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def download_archive(url):
    parsed = up.urlsplit(url)
    host = parsed.hostname or ""
    if (parsed.scheme != "https" or parsed.username or parsed.password
        or parsed.port not in (None, 443) or not (
            host == "storage.googleapis.com" or host.endswith(".storage.googleapis.com")
        )):
        raise ArchiveError("Le lien d’archive fourni par Google est inattendu.")
    opener = urllib.request.build_opener(NoRedirect(), urllib.request.HTTPSHandler(context=google_ssl_context()))
    with opener.open(url, timeout=30) as response:
        data = response.read(MAX_ARCHIVE + 1)
    if len(data) > MAX_ARCHIVE:
        raise ArchiveError("L’archive d’historique dépasse la taille prise en charge.")
    return data


def downloaded_watches(urls):
    if not isinstance(urls, list) or not 1 <= len(urls) <= MAX_PARTS:
        raise ArchiveError("Google n’a pas fourni de liens d’archives utilisables.")
    cutoff = time.time() + 86400
    found = {}
    parsed = False
    budget = MAX_EXPANDED
    for url in urls:
        if not isinstance(url, str):
            raise ArchiveError("Le lien d’archive fourni par Google est inattendu.")
        try:
            matches, parsed_part, budget = archive_events(download_archive(url), cutoff, budget)
        except (UnicodeDecodeError, json.JSONDecodeError, zipfile.BadZipFile) as error:
            raise ArchiveError("Google a renvoyé un fichier d’activité illisible.") from error
        parsed = parsed or parsed_part
        for ident, date in matches.items():
            found[ident] = max(date, found.get(ident, 0))
    if not parsed:
        raise ArchiveError("Google n’a pas fourni de fichier d’activité YouTube reconnu.")
    return found
