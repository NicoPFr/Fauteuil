"""Store the viewing events imported from a user's YouTube Takeout export."""

import math
import re
import time

from fauteuil.storage.database import connect
from fauteuil.youtube.portability import catalogued_portability_watches, portability_watches

MAX_WATCH_HISTORY_BYTES = 16 * 1024 * 1024


def watch_history_status(profile):
    with connect() as connection:
        row = connection.execute(
            "select imported_at,video_count from youtube_history_imports where profile=?",
            (profile,),
        ).fetchone()
    return {"imported_at": row[0], "video_count": row[1]} if row else {
        "imported_at": None, "video_count": 0
    }


def replace_watch_history(profile, videos):
    """Replace a complete snapshot while keeping it separate from local playback."""
    now = time.time()
    if (
        not isinstance(profile, str)
        or not isinstance(videos, dict)
        or not videos
        or any(
            not re.fullmatch(r"[A-Za-z0-9_-]{11}", video_id)
            or type(date) not in (int, float)
            or not 0 < date <= now + 86400
            or not math.isfinite(date)
            for video_id, date in videos.items()
        )
    ):
        return {"error": "Le fichier ne contient pas un historique YouTube valide."}
    with connect() as connection:
        connection.execute("begin immediate")
        if not connection.execute(
            "select 1 from profiles where id=?", (profile,)
        ).fetchone():
            return {"error": "Le profil destiné à cet historique est introuvable."}
        connection.execute("delete from youtube_watch_history where profile=?", (profile,))
        connection.executemany(
            "insert into youtube_watch_history values(?,?,?)",
            ((profile, video_id, watched_at) for video_id, watched_at in videos.items()),
        )
        connection.execute(
            "insert or replace into youtube_history_imports values(?,?,?)",
            (profile, now, len(videos)),
        )
    return {"imported_at": now, "video_count": len(videos)}


def catalogued_watches(profile, video_ids):
    ids = list(dict.fromkeys(video_ids))
    dates = {}
    if not ids:
        return dates
    with connect() as connection:
        connection.execute("begin")
        for index in range(0, len(ids), 500):
            batch = ids[index:index + 500]
            placeholders = ",".join("?" for _ in batch)
            rows = connection.execute(
                f"select id,watched_at from youtube_watch_history where profile=? and id in ({placeholders})",
                (profile, *batch),
            )
            dates.update(rows)
    for ident, watched_at in catalogued_portability_watches(profile, ids).items():
        dates[ident] = max(watched_at, dates.get(ident, 0))
    return dates


def youtube_watches(profile):
    dates = dict(portability_watches(profile))
    with connect() as connection:
        rows = connection.execute(
            "select id,watched_at from youtube_watch_history where profile=?",
            (profile,),
        )
        for ident, watched_at in rows:
            dates[ident] = max(watched_at, dates.get(ident, 0))
    return dates
