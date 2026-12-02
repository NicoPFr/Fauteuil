"""Persist one episode alert per video and profile."""

from collections import defaultdict
import re
import time

from fauteuil.catalogue.metadata import publication_date, store_videos
from fauteuil.catalogue.taxonomy import classify_video
from fauteuil.storage.database import connect, db

VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}")


def record_episode_alerts(connection, profile, entries, detected_at):
    connection.executemany(
        """insert or ignore into episode_alerts
           (profile,video_id,series_title,season,episode,detected_at)
           select ?,?,?,?,?,? where exists(select 1 from profiles where id=?)""",
        ((profile, ident, title, season or None, episode, detected_at, profile)
         for ident, title, season, episode in entries),
    )


def record_detected_series_alerts(profile, items):
    """Track YouTube series with recent viewing or an item in Ma liste."""
    now = time.time()
    recent = now - 90 * 86400
    active = set()
    numbered = defaultdict(dict)
    dated = defaultdict(dict)
    for video in items:
        series_id = video.get("series_id") or ""
        if not series_id.startswith("youtube:"):
            continue
        if video.get("watchlisted") or max(
            (video.get("progress") or {}).get("updated") or 0,
            video.get("finished_at") or 0,
            video.get("youtube_watched_at") or 0,
        ) >= recent:
            active.add(series_id)
        ident = video["id"]
        if not VIDEO_ID.fullmatch(ident):
            continue
        if (episode := video.get("episode_number")) is not None:
            slot = (video.get("season_number") or 0, episode)
            numbered[series_id].setdefault(slot, video)
        elif published := publication_date(video):
            dated[series_id][ident] = (published, video)
    if not active:
        return
    with connect() as connection:
        connection.execute("begin immediate")
        known = {
            ident: (season, episode, published) for ident, season, episode, published in connection.execute(
                "select series_id,season,episode,published_at from episode_alert_baselines where profile=?", (profile,)
            )
        }
        for series_id in active:
            previous_season, previous_episode, previous_date = known.get(series_id, (0, 0, ""))
            slots = numbered.get(series_id, {})
            releases = []
            if slots:
                previous = (previous_season, previous_episode)
                latest = (*max(slots), "")
                if previous_episode:
                    releases = [(video, *slot) for slot, video in slots.items() if slot > previous]
            elif dates := dated.get(series_id):
                latest = (0, 0, max(day for day, _ in dates.values()))
                if previous_date:
                    releases = [(video, None, None) for day, video in dates.values() if day > previous_date]
            else:
                continue
            if latest <= (previous_season, previous_episode, previous_date):
                continue
            for video, _, _ in releases:
                if not connection.execute("select 1 from videos where id=?", (video["id"],)).fetchone():
                    store_videos(connection, [video])
            record_episode_alerts(connection, profile, (
                (video["id"], video.get("series_label") or video.get("collection") or video["title"], season, episode)
                for video, season, episode in releases
            ), now)
            connection.execute(
                """insert or replace into episode_alert_baselines
                   select ?,?,?,?,? where exists(select 1 from profiles where id=?)""",
                (profile, series_id, *latest, profile),
            )


def episode_alerts(profile):
    rows = db(
        """select a.*, v.title, v.thumb as thumbnail, v.duration, v.channel,
                  v.genre, v.tags, v.channel_id, v.published_at
           from episode_alerts a join videos v on v.id=a.video_id
           where a.profile=? order by a.detected_at desc, a.season desc, a.episode desc, a.video_id
           limit 50""",
        (profile,),
    )
    return [{
        "id": row["video_id"],
        "series_title": row["series_title"],
        "detected_at": row["detected_at"],
        "read": row["read_at"] is not None,
        "delivered": row["delivered_at"] is not None,
        "video": classify_video(dict(
            id=row["video_id"], episode_number=row["episode"], season_number=row["season"],
            **{name: row[name] for name in (
                "title", "thumbnail", "duration", "channel", "genre", "tags", "channel_id", "published_at"
            )},
        )),
    } for row in rows]


def update_episode_alerts(profile, data):
    now = time.time()
    with connect() as connection:
        read = data.get("read")
        if read is True:
            connection.execute(
                "update episode_alerts set read_at=? where profile=? and read_at is null", (now, profile)
            )
        elif isinstance(read, str) and VIDEO_ID.fullmatch(read):
            connection.execute(
                "update episode_alerts set read_at=? where profile=? and video_id=? and read_at is null",
                (now, profile, read),
            )
        delivered = data.get("delivered")
        if isinstance(delivered, list) and len(delivered) <= 50:
            connection.executemany(
                "update episode_alerts set delivered_at=? where profile=? and video_id=? and delivered_at is null",
                ((now, profile, ident) for ident in delivered if isinstance(ident, str) and VIDEO_ID.fullmatch(ident)),
            )
    return episode_alerts(profile)
