"""Infer series from catalogue metadata without moving files or querying YouTube."""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass
from datetime import date
import hashlib
import re
import unicodedata

from fauteuil.catalogue.metadata import publication_date


EPISODE = re.compile(r"(?<!\w)(?:[ée]pisode|[ée]p\.?)\s*#?\s*(\d{1,3})\b|(?<!\w)#\s*(\d{1,3})\b", re.I)
SEASON = re.compile(r"(?<!\w)(?:saison|season)\s*(\d{1,2})\b|(?<!\w)s(\d{1,2})\b", re.I)
COMBINED = re.compile(r"(?<!\w)s(\d{1,2})[ ._-]*e(\d{1,3})(?!\w)", re.I)
MARKER = re.compile(r"\s*(?:\||[:–—►▶»›➜➡→]\ufe0f?|\s-\s|\s•\s)\s*")
EXTRA = re.compile(r"\b(?:bande annonce|trailer|teaser|opening|generique|making of|reaction|resume|extrait)\b")
GENERIC = re.compile(r"^(?:youtube|videos?|vlogs?|best of|mes videos|films?|episodes?|shorts?|uploads|bonus|saison \d+|\d+)$")
FORMAT_LABEL = re.compile(
    r"^(?:films?|documentaires?|chansons?|clips?|emissions?|videos?|reportages?|tutoriels?|dessins? animes?)"
    r"(?: (?:complet(?:e|s|es)?|integral(?:e|es|s)?|officiel(?:le|les|s)?|"
    r"animalier(?:e|s|es)?|hommage|gratuit(?:e|es|s)?|en|francais|anglais|vf|vostfr|hd|4k|1080p))*$"
)
GENRE_PAIR = re.compile(r"^(?:animation|famille|comedie|drame|action|aventure|fantastique|enfants)(?: (?:animation|famille|comedie|drame|action|aventure|fantastique|enfants))*$")
INCOMPLETE_LABEL = re.compile(r"(?:\b(?:l|d|j|t|s|n|qu)['’]|\b(?:de|du|des|le|la|les|un|une))\s*$", re.I)
TITLE_BANNER = re.compile(r"^\s*\[([^\]]{5,65})\]\s*\S")
CREDIT_SEPARATOR = re.compile(r"\s+(?:et|and|&|×|\+)\s+", re.I)
VARIABLE_TITLE_TAIL = re.compile(r"\s+(?:avec|with|chez|à|au|aux|dans|in|at)\s+", re.I)
DURATION_TOKEN = re.compile(r"^\d+(?:h|hrs?|heures?|hours?)$")
CONNECTOR = re.compile(r"(?<!\w)(?:et|and|&|\+)(?!\w)", re.I)
BANNER_EXCLUSIONS = {"video speciale", "video exclusive", "partenariat", "sponsorise"}
YOUTUBE_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")
EDITION_YEAR = re.compile(r"\b(?:[ée]dition|mill[ée]sime)\s+((?:19|20)\d{2})\b", re.I)
CONTINUATION_DAYS = 120


def normalized(text):
    words = unicodedata.normalize("NFKD", str(text or "").casefold())
    words = "".join(char for char in words if not unicodedata.combining(char))
    return " ".join(re.findall(r"[^\W_]+", words, flags=re.UNICODE))


def title_label(text):
    return text.strip(" \t-–—:|•·[]()")


def numbers(title):
    """Extract explicit numbering, including S02E08 and Saison 2 / Épisode 8."""
    match = COMBINED.search(title)
    if match:
        return int(match[1]), int(match[2]), match
    episode = EPISODE.search(title)
    season = SEASON.search(title)
    return (
        int(season[1] or season[2]) if season else None,
        int(episode[1] or episode[2]) if episode else None,
        episode,
    )


def programme_key(label):
    return normalized(CONNECTOR.sub(" et ", label))


def credit_parts(label):
    return {normalized(part) for part in CREDIT_SEPARATOR.split(label) if normalized(part)}


def useful_label(label, channel):
    key = programme_key(label)
    return (
        5 <= len(key) <= 65
        and key != programme_key(channel or "")
        and not GENERIC.fullmatch(key)
        and not FORMAT_LABEL.fullmatch(key)
        and not GENRE_PAIR.fullmatch(key)
        and not INCOMPLETE_LABEL.search(label)
        and not key.isdecimal()
    )


def heading_prefixes(title, marker):
    chunks = MARKER.split(SEASON.sub("", title[:marker.start()]))
    prefixes = [programme_key(" ".join(chunks[:end])) for end in range(1, len(chunks) + 1)]
    return tuple(dict.fromkeys(prefix for prefix in prefixes if len(set(prefix.split())) >= 4
                               and not INCOMPLETE_LABEL.search(prefix)))


def continuation_slot(title, anchors):
    """Find a nearby episode number whose leading heading survives a subtitle change."""
    season, episode, marker = numbers(title)
    if marker is None or EXTRA.search(normalized(title)):
        return None
    prefixes = heading_prefixes(title, marker)
    if not prefixes:
        return None
    matched = set()
    for other_title, other_season, other_episode in anchors:
        if other_season != season or other_episode is None:
            continue
        _, _, other_marker = numbers(other_title)
        if other_marker is None:
            continue
        other = heading_prefixes(other_title, other_marker)
        if other and (
            any(other[-1] == prefix or other[-1].startswith(prefix + " ") for prefix in prefixes)
            or any(prefixes[-1] == prefix or prefixes[-1].startswith(prefix + " ") for prefix in other)
        ):
            matched.add(other_episode)
    if len(matched) >= 2 and min(matched) <= episode <= max(matched) + 3 and episode not in matched:
        return season, episode
    return None


def published_date(video):
    value = publication_date(video)
    return date.fromisoformat(value) if value else None


def nearby_publication(video, anchors):
    published = published_date(video)
    return published is not None and any(abs((published - anchor).days) <= CONTINUATION_DAYS for anchor in anchors)


@dataclass(frozen=True)
class Hint:
    title: str
    season: int | None
    episode: int | None
    strength: int


def hints(item):
    title = str(item.get("title") or "")
    key = normalized(title)
    if EXTRA.search(key):
        return []
    channel = item.get("channel")
    season, episode, mark = numbers(title)
    result = []
    # A stable part followed by a guest, place or other variable title tail
    # becomes evidence only when future or existing titles repeat the pattern.
    for boundary in VARIABLE_TITLE_TAIL.finditer(title):
        prefix = title_label(title[:boundary.start()])
        tokens = normalized(prefix).split()
        if len(tokens) >= 4 or (len(tokens) >= 2 and DURATION_TOKEN.fullmatch(tokens[-1])):
            if useful_label(prefix, channel):
                result.append(Hint(prefix, season, episode, 1))
    banner = TITLE_BANNER.match(title)
    if banner and useful_label(banner[1], channel) and normalized(banner[1]) not in BANNER_EXCLUSIONS:
        result.append(Hint(banner[1], season, episode, 2))
    if mark:
        before = title[:mark.start()]
        after = title[mark.end():]
        before = SEASON.sub("", before)
        parts = MARKER.split(before)
        # Markers usually follow the programme or precede it at the start of a title.
        label = next((title_label(part) for part in reversed(parts) if title_label(part)), "")
        has_programme_before = useful_label(label, channel)
        if not has_programme_before:
            label = title_label(MARKER.split(SEASON.sub("", after))[0])
        if useful_label(label, channel):
            explicit = has_programme_before and not mark.group().lstrip().startswith("#")
            result.append(Hint(label, season, episode, 3 if explicit else 2))
    chunks = [title_label(part) for part in MARKER.split(title)]
    publisher_suffix = len(chunks) >= 3 and normalized(chunks[-1]) == normalized(channel)
    if len(chunks) > 1:
        for index, part in enumerate(chunks):
            label = title_label(SEASON.sub("", part))
            if (len(normalized(label).split()) >= 2 and not EPISODE.search(label)
                    and not COMBINED.search(label) and useful_label(label, channel)):
                # A named middle block followed by the publisher is stronger
                # evidence than an arbitrary title fragment.
                named_programme = publisher_suffix and 0 < index < len(chunks) - 1
                strength = 2 if named_programme or (mark and index == 0) else 1
                result.append(Hint(label, season, episode, strength))
    return result


def merge_hint(existing, incoming):
    if existing is None:
        return incoming
    best, other = sorted((existing, incoming), key=lambda hint: hint.strength, reverse=True)
    season = best.season if best.season is not None else other.season
    episode = best.episode if best.episode is not None else other.episode
    return Hint(best.title, season, episode, best.strength)


def publisher_groups(remote):
    """Bridge collaborative credits only through publisher names in the catalogue."""
    observed = defaultdict(set)
    standalone = set()
    for item in remote.values():
        channel = str(item.get("channel") or "")
        name = normalized(channel)
        if item.get("channel_id"):
            observed[name].add(item["channel_id"])
        if len(credit_parts(channel)) == 1:
            standalone.add(name)

    def keys(item):
        channel = str(item.get("channel") or "")
        name = normalized(channel)
        ids = observed[name]
        base = item.get("channel_id") or (next(iter(ids)) if len(ids) == 1 else name)
        result = {base} if base and name and name != "youtube" else set()
        parts = credit_parts(channel)
        if len(parts) > 1:
            result.add("collab:" + "|".join(sorted(parts)))
        for part in parts & standalone:
            known = observed[part]
            if len(known) <= 1:
                result.add(next(iter(known)) if known else part)
        return result

    return keys


def linked_publishers(publishers):
    """Merge matching labels across publishers only when a video credits both."""
    groups = []
    for publisher, members in sorted(publishers.items()):
        merged = dict(members)
        identity = (len(members), publisher)
        remaining = []
        for previous, entries in groups:
            if not merged.keys() & entries.keys():
                remaining.append((previous, entries))
                continue
            identity = max(identity, previous)
            for video_id, hint in entries.items():
                merged[video_id] = merge_hint(merged.get(video_id), hint)
        groups = [*remaining, (identity, merged)]
    return groups


def edition_year(title):
    if match := EDITION_YEAR.search(title):
        return match[1]
    return next((part for part in MARKER.split(title) if re.fullmatch(r"(?:19|20)\d{2}", part)), "")


def episode_runs(members, remote):
    """Keep distinct editions when numbering restarts after a long break."""
    explicit = defaultdict(dict)
    dated = []
    for ident, hint in members.items():
        item = remote[ident]
        if year := edition_year(item["title"]):
            explicit[year][ident] = hint
        if hint.episode is not None and item.get("published_at"):
            try:
                dated.append((date.fromisoformat(item["published_at"][:10]), ident, hint))
            except ValueError:
                continue
    if len(explicit) > 1:
        for published, ident, hint in dated:
            if str(published.year) in explicit and not edition_year(remote[ident]["title"]):
                explicit[str(published.year)][ident] = hint
        return list(explicit.items())

    runs = [{"year": "", "members": {}}]
    last = {}
    previous_run = 0
    for published, ident, hint in sorted(dated):
        prior = last.get(hint.season)
        if prior and hint.episode <= prior[1] and (published - prior[0]).days >= 240:
            previous_run += 1
            runs.append({"year": str(published.year), "members": {}})
            last.clear()
        if not runs[previous_run]["year"]:
            runs[previous_run]["year"] = str(published.year)
        runs[previous_run]["members"][ident] = hint
        last[hint.season] = (published, hint.episode)
    if len(runs) == 1:
        return [("", members)]
    # Undated videos cannot disambiguate two numbered runs with the same title.
    return [(run["year"], run["members"]) for run in runs]


def attach_numbered_continuations(remote, chosen, ranks, publishers):
    groups = defaultdict(list)
    for ident, assignment in chosen.items():
        groups[assignment["series_id"]].append((remote[ident], assignment))
    established = []
    for group, members in groups.items():
        axes = tuple((video["title"], entry["season_number"], entry["episode_number"]) for video, entry in members)
        dates = {day for video, _ in members if (day := published_date(video))}
        sources = {source for video, _ in members for source in publishers(video)}
        slots = {(entry["season_number"], entry["episode_number"]) for _, entry in members}
        if dates and len({slot for slot in slots if slot[1] is not None}) >= 2:
            explicit = any(ranks[video["id"]][1] >= 3 for video, _ in members)
            established.append((group, members[0][1], axes, dates, sources, slots, explicit))

    pending = defaultdict(list)
    for ident, video in remote.items():
        assigned = chosen.get(ident)
        # Several new subtitles can form a weak duplicate of an established run.
        if ((assigned and ranks[ident][1] >= 3) or not video.get("channel_id") or not published_date(video)
                or numbers(video["title"])[1] is None):
            continue
        sources = publishers(video)
        matches = []
        for group, entry, axes, dates, group_sources, slots, explicit in established:
            if assigned and (assigned["series_id"] == group or not explicit):
                continue
            if not sources & group_sources or not nearby_publication(video, dates):
                continue
            edition = edition_year(video["title"])
            if edition and entry["series_edition"] and edition != entry["series_edition"]:
                continue
            slot = continuation_slot(video["title"], axes)
            if slot is not None and slot not in slots:
                matches.append((entry, slot))
        if len(matches) == 1:
            entry, (season, episode) = matches[0]
            pending[entry["series_id"], season, episode].append((ident, entry))
    for (_, season, episode), entries in pending.items():
        if len(entries) == 1:
            ident, parent = entries[0]
            chosen[ident] = dict(parent, season_number=season, episode_number=episode,
                                 season=f"Saison {season}" if season is not None else "")


def group_youtube_series(items, playlists=()):
    """Infer series from repeated title patterns and named season playlists."""
    evidence = defaultdict(lambda: defaultdict(dict))
    remote = {item["id"]: item for item in items if YOUTUBE_ID.fullmatch(item["id"])}
    for item in items:
        source = item.get("source_id")
        if source and source not in remote and YOUTUBE_ID.fullmatch(source):
            remote[source] = dict(item, id=source, title=item.get("source_title") or item["title"])
    publishers = publisher_groups(remote)

    def register(item, hint):
        for publisher in publishers(item):
            members = evidence[programme_key(hint.title)][publisher]
            members[item["id"]] = merge_hint(members.get(item["id"]), hint)

    for item in remote.values():
        for hint in hints(item):
            register(item, hint)
    curated = defaultdict(list)
    for row in playlists:
        item = remote.get(row["video"])
        if not item or EXTRA.search(normalized(item.get("title"))):
            continue
        season, _, _ = numbers(row["title"])
        if season is None:
            continue
        label = title_label(SEASON.sub("", row["title"]))
        if useful_label(label, item.get("channel")):
            for publisher in publishers(item):
                curated[row["playlist"], publisher].append((item, label, season, row["position"]))

    for members in curated.values():
        if len(members) < 2:
            continue
        for item, label, season, position in members:
            _, episode, _ = numbers(str(item.get("title") or ""))
            register(item, Hint(label, season, episode if episode is not None else position + 1, 3))

    chosen = {}
    ranks = {}
    for key, candidates in sorted(evidence.items()):
        for (_, publisher), all_members in linked_publishers(candidates):
            for edition, members in episode_runs(all_members, remote):
                numbered = {(hint.season, hint.episode) for hint in members.values() if hint.episode is not None}
                if len(numbered) >= 2:
                    # A named trailer or discussion can share the programme title.
                    members = {vid: hint for vid, hint in members.items() if hint.episode is not None}
                if not members:
                    continue
                strongest = max(hint.strength for hint in members.values())
                distinct_titles = {normalized(remote[vid].get("title")) for vid in members}
                if max(len(distinct_titles), len(numbered)) < (2 if strongest >= 2 else 3):
                    continue
                label = max(members.values(), key=lambda hint: (hint.strength, not hint.title.isupper(), len(hint.title))).title
                identity = f"{publisher}\0{key}" if not edition else f"{publisher}\0{key}\0{edition}"
                ident = "youtube:" + hashlib.sha256(identity.encode()).hexdigest()[:20]
                collection = f"{label} ({edition})" if edition and not edition_year(label) else label
                for video_id, hint in members.items():
                    rank = (hint.strength, strongest, len(key), len(members))
                    if rank <= ranks.get(video_id, (0, 0, 0, 0)):
                        continue
                    ranks[video_id] = rank
                    chosen[video_id] = dict(
                        series_id=ident, collection=collection, series_label=label, series_edition=edition,
                        season_number=hint.season, episode_number=hint.episode,
                        season=f"Saison {hint.season}" if hint.season is not None else "",
                    )
    attach_numbered_continuations(remote, chosen, ranks, publishers)
    group_sizes = defaultdict(int)
    for assignment in chosen.values():
        group_sizes[assignment["series_id"]] += 1
    for item in items:
        assignment = chosen.get(item.get("source_id") or item["id"])
        if assignment and group_sizes[assignment["series_id"]] >= 2:
            item.update(assignment)
            item.pop("series_position", None)
    return items


def episode_order(item):
    if item.get("series_position") is not None:
        return (False, 0, False, item["series_position"], False, "", item["id"])
    season = item.get("season_number")
    published = item.get("published_at") or ""
    return (season is None, season or 0, item.get("episode_number") is None,
            item.get("episode_number") or 0, not published, published, item["id"])


def next_episode(items, ident, series):
    ordered = sorted(
        (item for item in items if item.get("series_id") == series),
        key=lambda item: (not item.get("local"), not item.get("downloaded"), episode_order(item)),
    )
    distinct = {}
    for item in ordered:
        distinct.setdefault(item.get("source_id") or item["id"], item)
    current = next(
        (item for item in ordered if ident in (item["id"], item.get("source_id"))),
        None,
    )
    if current is None:
        return None
    group = sorted(distinct.values(), key=episode_order)
    if current.get("series_position") is not None:
        return next((item for item in group if (item.get("series_position") or 0) > current["series_position"]), None)
    season, number = current.get("season_number"), current.get("episode_number")
    published = current.get("published_at")
    for item in group:
        if (item.get("source_id") or item["id"]) == (current.get("source_id") or current["id"]):
            continue
        item_season, item_number = item.get("season_number"), item.get("episode_number")
        if number is not None:
            if item_number is not None and (
                (item_season == season and item_number > number)
                or (season is not None and item_season is not None and item_season > season)
            ):
                return item
        elif published and item_season == season:
            item_date = item.get("published_at") or ""
            if item_date[:10] > published[:10]:
                return item
    return None
