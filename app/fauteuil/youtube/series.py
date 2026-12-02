"""Find recent numbered episodes on a followed YouTube channel."""

import json
import re
import subprocess
import threading
import time
import unicodedata
from urllib.parse import urlsplit

from fauteuil.catalogue.series import EXTRA, hints, normalized, numbers, programme_key
from fauteuil.catalogue.metadata import store_videos
from fauteuil.catalogue.taxonomy import classify_video, youtube_metadata
from fauteuil.storage.database import connect, db
from fauteuil.youtube.episode_alerts import record_episode_alerts

CHECK_INTERVAL = 30 * 60
MAX_FOLLOWS = 10
RECENT_UPLOADS = 24
refresh_lock = threading.Lock()


def title_key(title):
    normalized = unicodedata.normalize("NFKD", title.casefold())
    plain = "".join(char for char in normalized if not unicodedata.combining(char))
    return " ".join(re.findall(r"[^\W_]+", plain))


def channel_path(value):
    if not isinstance(value, str):
        return None
    value = value.strip()
    if value.startswith("@"):
        path = value
    else:
        try:
            url = urlsplit(value)
            if (
                url.scheme not in ("http", "https")
                or url.hostname
                not in ("youtube.com", "www.youtube.com", "m.youtube.com")
                or url.username
                or url.password
            ):
                return None
        except ValueError:
            return None
        path = url.path.strip("/")
    if match := re.fullmatch(r"(@[A-Za-z0-9_.-]{3,30})(?:/(?:videos|featured))?", path):
        return match[1].lower()
    if match := re.fullmatch(
        r"(channel/UC[A-Za-z0-9_-]{22})(?:/(?:videos|featured))?", path
    ):
        return match[1]
    return None


def followed_series(profile):
    rows = db(
        """select f.id as subscription, f.title as series_title, f.channel as source_channel,
                  f.episode, f.checked_at, f.check_failed,
                  v.id, v.title, v.channel, v.thumb as thumbnail, v.duration, v.genre, v.tags
           from followed_series f left join videos v on v.id=f.video_id
           where f.profile=? order by f.title collate nocase""",
        (profile,),
    )
    return [
        {
            "id": row["subscription"],
            "title": row["series_title"],
            "channel": row["source_channel"],
            "episode": row["episode"],
            "checked": bool(row["checked_at"]),
            "check_failed": bool(row["check_failed"]),
            "video": classify_video(
                {
                    key: row[key]
                    for key in (
                        "id",
                        "title",
                        "channel",
                        "thumbnail",
                        "duration",
                        "genre",
                        "tags",
                    )
                }
            )
            if row["id"]
            else None,
        }
        for row in rows
    ]


def follow_series(profile, title, channel):
    channel = channel_path(channel)
    title = " ".join(title.split()) if isinstance(title, str) else ""
    key = title_key(title)
    if not key or len(title) > 100 or not channel:
        return {
            "ok": False,
            "error": "Indique le titre de la série et le lien de sa chaîne YouTube.",
        }
    with connect() as connection:
        connection.execute("begin immediate")
        existing = connection.execute(
            "select id from followed_series where profile=? and channel=? and title_key=?",
            (profile, channel, key),
        ).fetchone()
        if existing:
            return {"ok": True, "id": existing[0]}
        count = connection.execute(
            "select count(*) from followed_series where profile=?", (profile,)
        ).fetchone()[0]
        if count >= MAX_FOLLOWS:
            return {
                "ok": False,
                "error": "Tu peux suivre jusqu’à dix séries par profil.",
            }
        cursor = connection.execute(
            "insert into followed_series(profile,title,title_key,channel) values(?,?,?,?)",
            (profile, title, key, channel),
        )
        return {"ok": True, "id": cursor.lastrowid}


def unfollow_series(profile, ident):
    if type(ident) is not int:
        return {"ok": False, "error": "Série introuvable."}
    db(
        "delete from followed_series where id=? and profile=?",
        (ident, profile),
        write=True,
    )
    return {"ok": True}


def recent_uploads(channel):
    return video_list(f"https://www.youtube.com/{channel}/videos")


def video_list(source):
    raw = subprocess.check_output(
        [
            "yt-dlp",
            "--no-warnings",
            "--flat-playlist",
            "--dump-single-json",
            "--playlist-items",
            f"1:{RECENT_UPLOADS}",
            "--socket-timeout",
            "8",
            "--extractor-retries",
            "0",
            "--extractor-args",
            "youtube:lang=fr",
            "--",
            source,
        ],
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=25,
    )
    data = json.loads(raw)
    if not isinstance(data, dict) or not isinstance(data.get("entries"), list):
        raise ValueError("Invalid channel response")
    return data


def upload_videos(uploads, channel):
    """Use the same eligibility and metadata for followed and inferred series."""
    for entry in uploads["entries"]:
        if not isinstance(entry, dict):
            continue
        ident, title, duration = (entry.get(key) for key in ("id", "title", "duration"))
        if not isinstance(ident, str) or not re.fullmatch(r"[A-Za-z0-9_-]{11}", ident):
            continue
        if (
            not isinstance(title, str)
            or type(duration) not in (float, int)
            or duration <= 180
        ):
            continue
        if entry.get("live_status") in ("is_live", "is_upcoming", "post_live") or re.search(
            r"#shorts|\bshorts\b", title, re.I
        ):
            continue
        yield {
            "id": ident,
            "title": title,
            "duration": duration,
            "thumbnail": f"https://i.ytimg.com/vi/{ident}/hqdefault.jpg",
            "channel": entry.get("channel") or uploads.get("channel") or uploads.get("title") or channel,
            "channel_id": entry.get("channel_id") or uploads.get("channel_id") or "",
            "published_at": entry.get("upload_date") or "",
            **youtube_metadata(categories=entry.get("categories"), tags=entry.get("tags")),
        }


def matching_episodes(series, uploads):
    key = programme_key(series["title"])
    prefix = re.compile(rf"^{re.escape(key)} (?:ep|episode) (\d{{1,4}})\b")
    for video in upload_videos(uploads, series["channel"]):
        title = video["title"]
        if EXTRA.search(normalized(title)):
            continue
        candidates = hints(video)
        if any(programme_key(hint.title) == key and hint.episode is not None for hint in candidates):
            season, episode, _ = numbers(title)
            yield (season or 0, episode), video
        elif match := prefix.match(programme_key(title)):
            yield (0, int(match[1])), video


def refresh_series(profile, force=False):
    """Keep the saved episode on errors and avoid rescanning a channel per series."""
    if not refresh_lock.acquire(blocking=False):
        return followed_series(profile)
    try:
        timestamp = time.time()
        uploads_by_channel = {}
        rows = db(
            """select f.*, v.title as episode_title from followed_series f
               left join videos v on v.id=f.video_id where f.profile=?""",
            (profile,),
        )
        for series in rows:
            interval = 300 if series["check_failed"] else CHECK_INTERVAL
            if not force and timestamp - series["checked_at"] < interval:
                continue
            channel = series["channel"]
            if channel not in uploads_by_channel:
                try:
                    uploads_by_channel[channel] = recent_uploads(channel)
                except (OSError, ValueError, subprocess.SubprocessError):
                    uploads_by_channel[channel] = None
            uploads = uploads_by_channel[channel]
            matches = list(matching_episodes(series, uploads)) if uploads is not None else []
            newest = max(matches, key=lambda match: match[0], default=None)
            with connect() as connection:
                updated = connection.execute(
                    "update followed_series set checked_at=?, check_failed=? where id=? and profile=?",
                    (timestamp, int(uploads is None), series["id"], profile),
                )
                if not newest or not updated.rowcount:
                    continue
                store_videos(connection, [matched for _, matched in matches])
                (season, episode), video = newest
                previous_season, _, _ = numbers(series["episode_title"] or "")
                previous = (previous_season or 0, series["episode"])
                if (season, episode) > previous:
                    if series["video_id"] and series["episode"] > 0:
                        releases = {}
                        for slot, matched in matches:
                            if slot > previous:
                                releases.setdefault(slot, matched["id"])
                        record_episode_alerts(connection, profile, (
                            (ident, series["title"], slot[0], slot[1])
                            for slot, ident in releases.items()
                        ), timestamp)
                    connection.execute(
                        "update followed_series set episode=?, video_id=? where id=? and profile=?",
                        (episode, video["id"], series["id"], profile),
                    )
    finally:
        refresh_lock.release()
    return followed_series(profile)
