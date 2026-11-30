"""Find recent numbered episodes on a followed YouTube channel."""

import json
import re
import subprocess
import threading
import time
import unicodedata
from urllib.parse import urlsplit

from fauteuil.catalogue.metadata import store_videos
from fauteuil.catalogue.taxonomy import classify_video, youtube_metadata
from fauteuil.storage.database import connect, db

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
            f"https://www.youtube.com/{channel}/videos",
        ],
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=25,
    )
    data = json.loads(raw)
    if not isinstance(data, dict) or not isinstance(data.get("entries"), list):
        raise ValueError("Invalid channel response")
    return data


def newest_episode(series, uploads):
    # Match the series name at the start, followed by a numbered episode marker.
    number = re.compile(
        rf"^{re.escape(series['title_key'])} (?:ep|episode) (\d{{1,4}})\b"
    )
    newest = None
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
        if entry.get("live_status") in ("is_live", "is_upcoming", "post_live"):
            continue
        match = number.match(title_key(title))
        if not match:
            continue
        episode = int(match[1])
        if episode <= (newest[0] if newest else series["episode"]):
            continue
        newest = (
            episode,
            {
                "id": ident,
                "title": title,
                "duration": duration,
                "thumbnail": f"https://i.ytimg.com/vi/{ident}/hqdefault.jpg",
                "channel": entry.get("channel")
                or uploads.get("channel")
                or uploads.get("title")
                or series["channel"],
                **youtube_metadata(
                    categories=entry.get("categories"), tags=entry.get("tags")
                ),
            },
        )
    return newest


def refresh_series(profile, force=False):
    """Keep the saved episode on errors and avoid rescanning a channel per series."""
    if not refresh_lock.acquire(blocking=False):
        return followed_series(profile)
    try:
        timestamp = time.time()
        uploads_by_channel = {}
        rows = db("select * from followed_series where profile=?", (profile,))
        for series in rows:
            if not force and timestamp - series["checked_at"] < CHECK_INTERVAL:
                continue
            channel = series["channel"]
            if channel not in uploads_by_channel:
                try:
                    uploads_by_channel[channel] = recent_uploads(channel)
                except (OSError, ValueError, subprocess.SubprocessError):
                    uploads_by_channel[channel] = None
            uploads = uploads_by_channel[channel]
            newest = newest_episode(series, uploads) if uploads is not None else None
            with connect() as connection:
                updated = connection.execute(
                    "update followed_series set checked_at=?, check_failed=? where id=? and profile=?",
                    (timestamp, int(uploads is None), series["id"], profile),
                )
                if newest and updated.rowcount:
                    episode, video = newest
                    store_videos(connection, [video])
                    connection.execute(
                        "update followed_series set episode=?, video_id=? where id=? and profile=?",
                        (episode, video["id"], series["id"], profile),
                    )
    finally:
        refresh_lock.release()
    return followed_series(profile)
