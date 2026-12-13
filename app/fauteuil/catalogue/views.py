"""Build library and watchlist views for one profile."""

from collections import defaultdict
import re
import urllib.parse

from fauteuil.catalogue.metadata import publication_date
from fauteuil.catalogue.series import group_youtube_series
from fauteuil.catalogue.taxonomy import classify_video, genre_label
from fauteuil.catalogue.twitch import TWITCH_ID, cached_replays
from fauteuil.media.index import managed_downloads
from fauteuil.media.library import (
    display_title,
    episode_number,
    local_catalogue,
    local_cover_url,
    local_source_id,
    series_identifier,
    source_title_index,
    video_metadata,
)
from fauteuil.storage.database import db
from fauteuil.youtube.links import YOUTUBE_ID
from fauteuil.youtube.subscriptions import saved_subscription_feed
from fauteuil.youtube.watch_history import catalogued_watches


def library_items(profile):
    downloads = {entry["id"]: entry for entry in managed_downloads()}
    saved = {
        r["id"]
        for r in db("select id from watchlist_profile where profile=?", (profile,))
    }
    progress = {
        r["id"]: dict(r)
        for r in db(
            "select id,current,duration,updated from playback_profile where profile=?",
            (profile,),
        )
    }
    finished = {
        row["id"]: row["finished_at"]
        for row in db(
            "select id,finished_at from completed_playback where profile=?",
            (profile,),
        )
    }
    hidden_resume = {
        row["id"]: row["hidden_at"]
        for row in db(
            "select id,hidden_at from hidden_resume where profile=?", (profile,)
        )
    }
    items = [
        dict(x)
        for x in db("select * from videos order by title")
        if int(x["duration"] or 0) > 180
        and not re.search(r"#shorts|\bshorts\b", x["title"] or "", re.I)
    ]
    known = {item["id"]: item for item in items}
    for replay in cached_replays():
        replay["thumb"] = replay["thumbnail"]
        known[replay["id"]] = replay
        items.append(replay)
    feed = saved_subscription_feed()
    for video in feed.get("items", []) if isinstance(feed, dict) else []:
        if not isinstance(video, dict) or not video.get("id"):
            continue
        duration = video.get("duration")
        if not isinstance(duration, (int, float)) or duration <= 180:
            continue
        if re.search(r"#shorts|\bshorts\b", video.get("title", ""), re.I):
            continue
        existing = known.get(video["id"])
        if existing is None:
            existing = dict(video, thumb=video.get("thumbnail", ""))
            known[video["id"]] = existing
            items.append(existing)
        for field in ("channel_id", "published_at"):
            if not existing.get(field) and video.get(field):
                existing[field] = video[field]
    for x in items:
        x["thumbnail"] = x.get("thumb", "")
        x["watchlisted"] = x["id"] in saved
        x["progress"] = progress.get(x["id"])
        x["finished_at"] = finished.get(x["id"])
    for video_id, entry in downloads.items():
        if video_id in known:
            continue
        metadata = video_metadata(entry["path"])
        items.append(
            {
                "id": video_id,
                "title": metadata["tags"].get("title") or display_title(entry["path"]),
                "duration": int(metadata["duration"]),
                "channel": metadata["tags"].get("artist") or "YouTube",
                "published_at": publication_date({"published_at": metadata["tags"].get("date")}),
                "genre": genre_label(metadata["tags"].get("genre")),
                "watchlisted": video_id in saved,
                "progress": progress.get(video_id),
                "finished_at": finished.get(video_id),
            }
        )
    for item in items:
        entry = downloads.get(item["id"])
        if entry:
            item["downloaded"] = True
            item["kept"] = bool(entry["kept"])
            if entry["kept"]:
                item["added_at"] = entry["created"]
            cover = entry["path"].with_suffix(".jpg")
            if cover.is_file():
                item["thumbnail"] = "/api/thumb?path=" + urllib.parse.quote(str(cover))
    imported = {
        row["path"]: row["added_at"]
        for row in db("select path,added_at from imported_videos")
    }
    remote_metadata = {item["id"]: item for item in items}
    titles = source_title_index(item for item in items if YOUTUBE_ID.fullmatch(item["id"]))
    positions = defaultdict(int)
    local_replays = set()
    for path, series_root, season in local_catalogue():
        try:
            file_stat = path.stat()
        except OSError:
            continue
        added_at = imported.get(
            str(path), getattr(file_stat, "st_birthtime", file_stat.st_mtime)
        )
        metadata = video_metadata(path)
        source_id = local_source_id(path, metadata, titles)
        if source_id and TWITCH_ID.fullmatch(source_id):
            local_replays.add(source_id)
        source = remote_metadata.get(source_id, {})
        video_id = "local:" + str(path)
        series = series_identifier(series_root) if series_root else None
        if series:
            positions[series] += 1
        items.append(
            {
                "id": video_id,
                "title": display_title(path),
                "thumbnail": local_cover_url(path),
                "duration": int(metadata["duration"]),
                "channel": metadata["tags"].get("artist") or source.get("channel") or "Sur cet appareil",
                "channel_id": source.get("channel_id", ""),
                "published_at": source.get("published_at") or publication_date(
                    {"published_at": metadata["tags"].get("date")}
                ),
                "genre": genre_label(metadata["tags"].get("genre"))
                or source.get("genre", ""),
                "tags": source.get("tags", []),
                "local": True,
                "path": str(path),
                "source_id": source_id,
                "source_title": metadata["tags"].get("title") or path.stem,
                "added_at": added_at,
                "collection": (
                    series_root.name.replace("_", " ") if series_root else "Films"
                ),
                "series_id": series,
                "season": "Saison " + str(season) if season else "",
                "season_number": season,
                "episode_number": episode_number(path, allow_bare_number=True) if series else None,
                "series_position": positions[series] if series else None,
                "watchlisted": video_id in saved or source_id in saved,
                "progress": progress.get(video_id) or progress.get(source_id),
                "finished_at": finished.get(video_id) or finished.get(source_id),
            }
        )
    items = [item for item in items if item["id"] not in local_replays]
    ids = [item.get("source_id") or item["id"] for item in items]
    history = catalogued_watches(profile, [ident for ident in ids if YOUTUBE_ID.fullmatch(ident)])
    for item in items:
        source_id = item.get("source_id") or item["id"]
        if source_id in history:
            item["youtube_watched_at"] = history[source_id]
        hidden_at = hidden_resume.get(source_id)
        # A subsequent viewing brings the title back into Continue Watching.
        item["resume_hidden"] = (
            hidden_at is not None
            and (item["progress"] or {}).get("updated", 0) <= hidden_at
        )
    playlists = db(
        """select p.id as playlist, p.title, i.video, i.position
           from youtube_playlists p join youtube_playlist_items i on i.profile=p.profile and i.playlist=p.id
           where p.profile=? order by p.id, i.position""",
        (profile,),
    )
    return [classify_video(item) for item in group_youtube_series(items, playlists)]


def watchlist_items(profile):
    rows = [
        dict(x)
        for x in db(
            "select id,title,thumb,duration,channel,added from watchlist_profile where profile=? order by added desc",
            (profile,),
        )
        if TWITCH_ID.fullmatch(x["id"]) or (
            int(x["duration"] or 0) > 180
            and not re.search(r"#shorts|\bshorts\b", x["title"] or "", re.I)
        )
    ]
    for x in rows:
        x["thumbnail"] = x.pop("thumb", "")
        x["watchlisted"] = True
    return rows
