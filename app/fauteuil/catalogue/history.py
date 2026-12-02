"""Page the local and imported viewing records without indexing them as catalogue titles."""

import heapq
import math
import re

from fauteuil.catalogue.views import library_items
from fauteuil.youtube import google
from fauteuil.youtube.links import iso_duration
from fauteuil.youtube.watch_history import youtube_watches

PAGE_SIZE = 36
SHORT = re.compile(r"#shorts|\bshorts\b", re.I)
YOUTUBE_ID = re.compile(r"[A-Za-z0-9_-]{11}")


def _before(cursor):
    date, _, ident = cursor.partition(":")
    try:
        value = float(date)
        if math.isfinite(value) and value > 0 and ident:
            return value, ident
    except ValueError:
        pass
    return math.inf, ""


def _local_watches(profile):
    entries = {}
    dates = {}
    for item in library_items(profile):
        ident = item.get("source_id") or item["id"]
        if ident not in entries or (item.get("local") and not entries[ident].get("local")):
            entries[ident] = item
        progress = item.get("progress") or {}
        started = (progress.get("current") or 0) > 5
        latest = max(item.get("finished_at") or 0, (progress.get("updated") or 0) if started else 0)
        if latest > dates.get(ident, 0):
            dates[ident] = latest
    return entries, dates


def _metadata(ids):
    if not ids:
        return {}
    try:
        token = google.google_access_token()
        if not token:
            return {}
        result = google.gapi("videos", {
            "part": "snippet,contentDetails",
            "id": ",".join(ids),
            "hl": "fr",
            "fields": "items(id,snippet(title,localized,channelTitle,channelId,thumbnails),contentDetails(duration))",
        }, token)
    except (OSError, ValueError):
        return {}
    entries = {}
    for record in result.get("items", []):
        ident = record.get("id")
        if ident not in ids:
            continue
        snippet = record.get("snippet", {})
        pictures = snippet.get("thumbnails", {})
        cover = pictures.get("high") or pictures.get("medium") or {}
        entries[ident] = {
            "id": ident,
            "title": (snippet.get("localized") or {}).get("title") or snippet.get("title") or "Vidéo YouTube",
            "channel": snippet.get("channelTitle") or "YouTube",
            "channel_id": snippet.get("channelId"),
            "thumbnail": cover.get("url"),
            "duration": iso_duration(record.get("contentDetails", {}).get("duration")),
        }
    return entries


def history_page(profile, cursor="", source="all", include_short=False):
    entries, local = _local_watches(profile)
    youtube = youtube_watches(profile)
    if source == "youtube":
        dates = youtube
    elif source == "local":
        dates = local
    else:
        dates = dict(youtube) if local else youtube
        for ident, date in local.items():
            dates[ident] = max(date, dates.get(ident, 0))
    before = _before(cursor)
    scan_limit = PAGE_SIZE * 4
    window = heapq.nlargest(scan_limit + 1, (
        (date, ident) for ident, date in dates.items() if (date, ident) < before
    ))
    examined = 0
    items = []
    for offset in range(0, min(len(window), scan_limit), PAGE_SIZE):
        batch = window[offset:min(offset + PAGE_SIZE, scan_limit)]
        missing = [ident for _, ident in batch if ident not in entries and YOUTUBE_ID.fullmatch(ident)]
        remote = _metadata(missing)
        for date, ident in batch:
            examined += 1
            video = entries.get(ident) or remote.get(ident)
            if (not include_short and ident in remote
                and (0 < video["duration"] <= 180 or SHORT.search(video["title"]))):
                continue
            if not video:
                # Keep the watch event for titles YouTube can no longer resolve.
                if not YOUTUBE_ID.fullmatch(ident):
                    continue
                video = {"id": ident, "title": "Vidéo YouTube", "channel": "YouTube"}
            origin = source if source in ("youtube", "local") else (
                "youtube" if youtube.get(ident, 0) >= local.get(ident, 0) else "local"
            )
            items.append(dict(video, history_at=date, youtube_watched_at=youtube.get(ident),
                              history_source=origin))
            if len(items) == PAGE_SIZE:
                break
        if len(items) == PAGE_SIZE:
            break
    next_cursor = None
    if 0 < examined < len(window):
        date, ident = window[examined - 1]
        next_cursor = f"{date}:{ident}"
    return {"profile": profile, "items": items, "next_cursor": next_cursor}
