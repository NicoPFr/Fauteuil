"""Catalogue metadata and per-profile search history."""

from datetime import datetime
import json
import re
import time

from fauteuil.catalogue.taxonomy import genre_label, normalize_tags
from fauteuil.storage.database import connect, db


def add(items):
    with connect() as connection:
        store_videos(connection, items)


def publication_date(item):
    raw = item.get("published_at") or ""
    if isinstance(raw, str):
        try:
            if re.fullmatch(r"\d{8}", raw):
                return datetime.strptime(raw, "%Y%m%d").date().isoformat()
            return datetime.fromisoformat(raw[:10]).date().isoformat()
        except ValueError:
            return ""
    return ""


def store_videos(connection, items):
    """Write metadata in the caller's transaction when updating a series."""
    connection.executemany(
        """insert into videos(id,title,thumb,duration,channel,genre,tags,channel_id,published_at) values(?,?,?,?,?,?,?,?,?)
      on conflict(id) do update set title=excluded.title, thumb=excluded.thumb,
      duration=excluded.duration, channel=excluded.channel,
      genre=coalesce(nullif(excluded.genre,''),videos.genre),
      tags=coalesce(nullif(excluded.tags,'[]'),videos.tags),
      channel_id=coalesce(nullif(excluded.channel_id,''),videos.channel_id),
      published_at=coalesce(nullif(excluded.published_at,''),videos.published_at)""",
        [
            (
                item["id"],
                item.get("title", "Vidéo"),
                item.get("thumbnail", ""),
                item.get("duration") or 0,
                item.get("channel", "YouTube"),
                genre_label(item.get("genre")),
                json.dumps(normalize_tags(item.get("tags")), ensure_ascii=False),
                item.get("channel_id") or "",
                publication_date(item),
            )
            for item in items
        ],
    )


def remember_search(profile, term, items):
    ids = list(dict.fromkeys(video["id"] for video in items))
    if not ids:
        return
    with connect() as connection:
        if not connection.execute(
            "select 1 from profiles where id=?", (profile,)
        ).fetchone():
            return
        connection.execute(
            "insert or replace into recent_searches values(?,?,?,?,?)",
            (profile, term.casefold(), term, json.dumps(ids), time.time()),
        )
        connection.execute(
            """delete from recent_searches where profile=? and term_key not in
   (select term_key from recent_searches where profile=? order by searched_at desc limit 6)""",
            (profile, profile),
        )


def recent_searches(profile):
    rows = db(
        "select term,video_ids from recent_searches where profile=? order by searched_at desc",
        (profile,),
    )
    return [{"term": row["term"], "ids": json.loads(row["video_ids"])} for row in rows]
