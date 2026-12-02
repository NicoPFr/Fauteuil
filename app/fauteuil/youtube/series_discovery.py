"""Look for new episodes of series already recognised in the catalogue."""

from __future__ import annotations

from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from datetime import date
import re
import subprocess
import threading
import time

from fauteuil.catalogue.metadata import publication_date, store_videos
from fauteuil.catalogue.series import (
    YOUTUBE_ID, continuation_slot, edition_year, hints, nearby_publication,
    normalized, programme_key, published_date,
)
from fauteuil.catalogue.views import library_items
from fauteuil.storage.database import connect
from fauteuil.youtube.episode_alerts import record_detected_series_alerts
from fauteuil.youtube.series import CHECK_INTERVAL, recent_uploads, upload_videos, video_list


CHANNEL_ID = re.compile(r"UC[A-Za-z0-9_-]{22}")
MAX_SOURCES_PER_CHECK = 8
RETRY_INTERVAL = 5 * 60
last_check = {}
refresh_lock = threading.Lock()


@dataclass(frozen=True)
class Programme:
    title: str
    publisher: str
    seed: str
    numbered: bool
    has_gap: bool
    edition: str
    slots: frozenset
    dates: tuple[date, ...]
    anchors: tuple[tuple[str, int | None, int | None], ...]


def upload_dates(ids):
    try:
        output = subprocess.check_output(
            [
                "yt-dlp", "--no-warnings", "--ignore-errors", "--no-playlist",
                "--skip-download", "--ignore-no-formats-error", "--socket-timeout", "5",
                "--extractor-retries", "0", "--print", "%(id)s %(upload_date)s", "--",
                *("https://www.youtube.com/watch?v=" + ident for ident in ids),
            ],
            text=True, stderr=subprocess.DEVNULL, timeout=28,
        )
    except subprocess.TimeoutExpired as error:
        output = (error.output or b"").decode(errors="replace")
    except (OSError, subprocess.SubprocessError):
        return {}
    return dict(re.findall(r"^([A-Za-z0-9_-]{11}) (\d{8})$", output, re.M))



def channel_for_video(video_id):
    channel = subprocess.check_output(
        [
            "yt-dlp", "--no-warnings", "--no-playlist", "--skip-download",
            "--ignore-no-formats-error", "--socket-timeout", "5",
            "--extractor-retries", "0", "--print", "channel_id", "--",
            "https://www.youtube.com/watch?v=" + video_id,
        ],
        text=True, stderr=subprocess.DEVNULL, timeout=12,
    ).strip()
    if not CHANNEL_ID.fullmatch(channel):
        raise ValueError("No YouTube channel found for this video")
    return channel


def catalogue_sources(items, target):
    groups = defaultdict(list)
    for item in items:
        group = item.get("series_id") or ""
        if group.startswith("youtube:") and (target is None or target == group) and YOUTUBE_ID.fullmatch(item["id"]):
            groups[group].append(item)

    sources = defaultdict(dict)
    for group, videos in groups.items():
        seasons = defaultdict(set)
        for video in videos:
            if (number := video.get("episode_number")) is not None:
                seasons[video.get("season_number")].add(number)
        numbered = sum(map(len, seasons.values())) >= 2
        has_gap = any(max(numbers) - min(numbers) + 1 > len(numbers) for numbers in seasons.values())
        slots = frozenset((season, number) for season, numbers in seasons.items() for number in numbers)
        dates = tuple(sorted({day for video in videos if (day := published_date(video)) is not None}))
        anchors = tuple((video["title"], video.get("season_number"), video.get("episode_number")) for video in videos)
        by_name = defaultdict(set)
        for video in videos:
            name = normalized(video.get("channel"))
            channel = video.get("channel_id") or ""
            if CHANNEL_ID.fullmatch(channel):
                by_name[name].add(channel)
        for video in videos:
            name = normalized(video.get("channel"))
            channel = video.get("channel_id") or ""
            if CHANNEL_ID.fullmatch(channel):
                source = (channel, "")
            elif len(by_name[name]) == 1:
                source = (next(iter(by_name[name])), "")
            elif name and name != "youtube":
                # Resolve an older catalogue entry from a real video, never a guessed handle.
                source = ("", group + ":" + name)
            else:
                continue
            sources[source].setdefault(group, Programme(
                videos[0].get("series_label") or videos[0]["collection"],
                video.get("channel") or "", video["id"], numbered, has_gap,
                videos[0].get("series_edition") or "", slots, dates, anchors,
            ))
    return sources


def check_source(job):
    (channel, _), groups, historical = job
    seed = next(iter(groups.values())).seed
    try:
        resolved = channel or channel_for_video(seed)
    except (OSError, ValueError, subprocess.SubprocessError):
        return None, [], {}
    programmes = defaultdict(list)
    for group in groups.values():
        programmes[programme_key(group.title)].append(group)
    found = {}
    archived = defaultdict(dict)
    undated_releases = set()

    def collect(uploads, *, search=False):
        for video in upload_videos(uploads, resolved):
            publisher = video["channel_id"]
            if publisher != resolved and (search or publisher):
                continue
            exact = {
                (programme, (hint.season, hint.episode))
                for hint in hints(video) for programme in programmes.get(programme_key(hint.title), ())
                if hint.episode is not None or not programme.numbered
            }
            continuations = []
            if not exact:
                for programme in groups.values():
                    slot = continuation_slot(video["title"], programme.anchors)
                    if slot is not None and slot not in programme.slots:
                        continuations.append((programme, slot))
            candidate = dict(video, channel_id=resolved)
            for programme, slot in exact:
                if slot in programme.slots:
                    continue
                if search or programme.edition or (programme.numbered and programme.dates):
                    archived[(programme, slot, False)].setdefault(video["id"], candidate)
                else:
                    found.setdefault(video["id"], candidate)
                    if slot[1] is None and programme.dates and not published_date(candidate):
                        undated_releases.add(video["id"])
            if len(continuations) == 1:
                programme, slot = continuations[0]
                archived[(programme, slot, True)].setdefault(video["id"], candidate)

    reachable = False
    try:
        collect(recent_uploads("channel/" + resolved))
        reachable = True
    except (OSError, ValueError, subprocess.SubprocessError):
        pass

    # Investigate bounded history for missing numbers or an explicit series refresh.
    # Channel uploads are only a recent window and cannot repair older gaps.
    archive = [group for group in groups.values() if group.has_gap or historical]
    for group in archive[:2]:
        try:
            collect(video_list(f"ytsearch18:{group.title} {group.publisher}"), search=True)
            reachable = True
        except (OSError, ValueError, subprocess.SubprocessError):
            continue
    if not reachable:
        return None, [], {}
    anchors = {
        programme.seed
        for programme, _, continuation in archived
        if not programme.dates and (continuation or (programme.numbered and not programme.edition))
    }
    undated = (
        vid
        for (programme, _, continuation), matches in archived.items()
        if programme.numbered or programme.edition or continuation
        for vid, video in matches.items()
        if not published_date(video) and (continuation or not edition_year(video["title"]))
    )
    needs_dates = list(dict.fromkeys([*sorted(anchors), *undated, *sorted(undated_releases)]))
    dates = upload_dates(needs_dates[:10]) if needs_dates else {}
    for ident in undated_releases & dates.keys():
        found[ident]["published_at"] = dates[ident]
    for (programme, slot, continuation), matches in archived.items():
        reference = programme.dates
        if not reference and (anchor := published_date({"published_at": dates.get(programme.seed)})):
            reference = (anchor,)
        accepted = []
        for video in matches.values():
            video["published_at"] = video["published_at"] or dates.get(video["id"], "")
            published = published_date(video)
            edition = edition_year(video["title"])
            if continuation and not nearby_publication(video, reference):
                continue
            if (programme.edition
                    and (edition or (str(published.year) if published else "")) != programme.edition):
                continue
            if programme.numbered and not programme.edition and (
                not reference or published is None or (reference[0] - published).days > 365
                or (published - reference[-1]).days > 365
            ):
                continue
            accepted.append(video)
        if len(accepted) == 1 or slot[1] is None:
            for video in accepted:
                found.setdefault(video["id"], video)
    source = (seed, resolved) if not channel else ()
    anchor_dates = {ident: dates[ident] for ident in anchors if ident in dates}
    return source, list(found.values()), anchor_dates


def discover_series(profile, *, force=False, target=None):
    if not refresh_lock.acquire(blocking=False):
        return
    try:
        items = library_items(profile)
        record_detected_series_alerts(profile, items)
        sources = catalogue_sources(items, target)
        now = time.monotonic()
        candidates = []
        for source, groups in sources.items():
            key = (profile, source, target)
            checked, interval = last_check.get(key, (-CHECK_INTERVAL, CHECK_INTERVAL))
            if force or now - checked >= interval:
                candidates.append((checked, source, groups))
        candidates.sort(key=lambda entry: (entry[0], not bool(entry[1][0]), entry[1]))
        jobs = [
            (source, groups, force and target is not None)
            for _, source, groups in candidates[:MAX_SOURCES_PER_CHECK]
        ]
        known = {item["id"] for item in items}
        catalogue_grew = False
        with ThreadPoolExecutor(max_workers=3) as pool:
            for job, (resolved, found, anchor_dates) in zip(jobs, pool.map(check_source, jobs)):
                source, _, _ = job
                key = (profile, source, target)
                if resolved is None:
                    last_check[key] = (now, RETRY_INTERVAL)
                    continue
                new_items = [video for video in found if video["id"] not in known]
                catalogue_grew = catalogue_grew or bool(new_items)
                if resolved or found or anchor_dates:
                    with connect() as connection:
                        if resolved:
                            seed, channel = resolved
                            connection.execute(
                                "update videos set channel_id=? where id=? and channel_id=''",
                                (channel, seed),
                            )
                        store_videos(connection, new_items)
                        for video in found:
                            if video["id"] in known:
                                connection.execute(
                                    "update videos set channel_id=coalesce(nullif(channel_id,''),?), "
                                    "published_at=coalesce(nullif(published_at,''),?) where id=?",
                                    (video["channel_id"], publication_date(video), video["id"]),
                                )
                        connection.executemany(
                            "update videos set published_at=? where published_at='' and id=?",
                            [(publication_date({"published_at": raw}), ident) for ident, raw in anchor_dates.items()],
                        )
                    known.update(video["id"] for video in new_items)
                last_check[key] = (now, CHECK_INTERVAL)
        for key, (checked, _) in tuple(last_check.items()):
            if now - checked >= CHECK_INTERVAL:
                last_check.pop(key)
        if catalogue_grew:
            record_detected_series_alerts(profile, library_items(profile))
    finally:
        refresh_lock.release()
