"""Resolve video details from local files, managed downloads or YouTube."""

import json
import pathlib
import subprocess
import time
import urllib.parse

from fauteuil.catalogue.metadata import add
from fauteuil.catalogue.taxonomy import classify_video, genre_label, youtube_metadata
from fauteuil.catalogue.twitch import TWITCH_ID, cached_replays, replay_metadata
from fauteuil.media.index import managed_downloads
from fauteuil.media.library import (
    display_title,
    embedded_source_id,
    is_local_video,
    local_cover_url,
    local_source_file,
    local_youtube_file,
    video_metadata,
)
from fauteuil.storage.database import connect, db
from fauteuil.youtube.links import (
    YOUTUBE_LOGIN_MESSAGE,
    YOUTUBE_ID,
    YOUTUBE_STATE_TTL,
    youtube_login_required,
    youtube_video_state,
)
from fauteuil.youtube.watch_history import catalogued_watches


def video_tags(tags, video_id):
    cached = (
        db("select genre,tags from videos where id=?", (video_id,)) if video_id else []
    )
    remote = dict(cached[0]) if cached else {}
    return {
        "genre": genre_label(tags.get("genre")) or remote.get("genre", ""),
        "tags": remote.get("tags", []),
    }


def local_details(profile, path, requested_id):
    local_id = "local:" + str(path)
    meta = video_metadata(path)
    tags = meta["tags"]
    source_id = embedded_source_id(tags)
    saved_id = source_id if source_id and TWITCH_ID.fullmatch(source_id) else requested_id
    saved = bool(
        db(
            "select id from watchlist_profile where profile=? and id in (?,?)",
            (profile, requested_id, saved_id),
        )
    )
    progress = db(
        "select current,duration,updated from playback_profile where profile=? and id=?",
        (profile, local_id),
    )
    return classify_video(
        {
            "id": requested_id,
            "source_id": source_id,
            "title": display_title(path),
            "local": True,
            "description": tags.get("synopsis")
            or tags.get("description")
            or "Vidéo locale de votre bibliothèque.",
            "channel": tags.get("artist") or path.parent.name,
            "duration": int(meta["duration"]),
            **video_tags(tags, source_id),
            "thumbnail": local_cover_url(path),
            "watchlisted": saved,
            "progress": dict(progress[0]) if progress else None,
        }
    )


def downloaded_details(profile, entry):
    video_id = entry["id"]
    path = entry["path"]
    saved = bool(
        db(
            "select 1 from watchlist_profile where profile=? and id=?",
            (profile, video_id),
        )
    )
    progress = db(
        "select current,duration,updated from playback_profile where profile=? and id=?",
        (profile, video_id),
    )
    metadata = video_metadata(path)
    tags = metadata["tags"]
    is_twitch = bool(TWITCH_ID.fullmatch(video_id))
    replays = cached_replays(video_id) if is_twitch else []
    replay = replays[0] if replays else {}
    description = (tags.get("synopsis") or "").strip() or (
        tags.get("description") or ""
    ).strip()
    if not description:
        # Legacy MP4s may still have the original description in the catalogue.
        cached = [] if is_twitch else db("select description from video_synopses where id=?", (video_id,))
        description = (cached[0]["description"] or "").strip() if cached else replay.get("description", "")
    cover = path.with_suffix(".jpg")
    return classify_video(
        {
            "id": video_id,
            "title": display_title(path),
            "downloaded": True,
            "kept": bool(entry["kept"]),
            "description": description,
            "channel": tags.get("artist") or replay.get("channel") or ("Twitch" if is_twitch else "YouTube"),
            "duration": int(metadata["duration"]),
            **video_tags(tags, video_id),
            "thumbnail": (
                "/api/thumb?path=" + urllib.parse.quote(str(cover))
                if cover.is_file()
                else replay.get("thumbnail", "")
            ),
            "watchlisted": saved,
            "progress": dict(progress[0]) if progress else None,
        }
    )


def remote_details(profile, video_id, preview=False, prepared=None):
    saved = db(
        "select title,thumb,duration,channel from watchlist_profile where profile=? and id=?",
        (profile, video_id),
    )
    progress = db(
        "select current,duration,updated from playback_profile where profile=? and id=?",
        (profile, video_id),
    )
    catalogued = (
        db(
            "select title,thumb,duration,channel,genre,tags from videos where id=?",
            (video_id,),
        )
        or saved
    )
    rows = db(
        "select description,fetched_at,youtube_state from video_synopses where id=?",
        (video_id,),
    )
    synopsis = dict(rows[0]) if rows else {}
    state = synopsis.get("youtube_state") or None
    # Older entries also used this value for transient failures listing formats.
    if state == "unavailable":
        state = None
    ttl = 7 * 86400 if state == "recorded" else YOUTUBE_STATE_TTL
    fresh = bool(state and time.time() - synopsis["fetched_at"] < ttl)
    details = None
    notice = ""
    if catalogued and (fresh or preview):
        details = dict(
            catalogued[0],
            description=synopsis.get("description", ""),
            thumbnail=catalogued[0]["thumb"],
            youtube_state=state if fresh else None,
            metadata_pending=not fresh,
        )
    else:
        try:
            data = prepared(video_id) if prepared else None
            if data is None:
                command = [
                    "yt-dlp", "--no-warnings", "--extractor-args", "youtube:lang=fr",
                    "--dump-single-json", "--skip-download", "--ignore-no-formats-error",
                    "--socket-timeout", "5", "--extractor-retries", "0",
                    "https://www.youtube.com/watch?v=" + video_id,
                ]
                result = subprocess.run(command, capture_output=True, text=True, timeout=12)
                if youtube_login_required(result.stderr):
                    details = dict(catalogued[0]) if catalogued else {"title": "Vidéo YouTube"}
                    return classify_video(
                        dict(
                            details, id=video_id, description=synopsis.get("description", ""),
                            thumbnail=details.get("thumb", ""), youtube_state="auth_required",
                            watchlisted=bool(saved), progress=dict(progress[0]) if progress else None,
                            notice=YOUTUBE_LOGIN_MESSAGE,
                        )
                    )
                result.check_returncode()
                data = json.loads(result.stdout)
            details = {
                "id": video_id,
                "title": data.get("title") or "Vidéo YouTube",
                "description": (data.get("description") or "")[:12000],
                "channel": data.get("channel") or data.get("uploader") or "YouTube",
                "channel_id": data.get("channel_id") or "",
                "published_at": data.get("upload_date") or "",
                "duration": data.get("duration") or 0,
                "thumbnail": data.get("thumbnail") or "",
                **youtube_metadata(
                    categories=data.get("categories"), tags=data.get("tags")
                ),
                "youtube_state": youtube_video_state(data),
            }
            add([details])
            with connect() as connection:
                connection.execute(
                    "insert or replace into video_synopses(id,description,fetched_at,youtube_state) values(?,?,?,?)",
                    (
                        video_id,
                        details["description"],
                        time.time(),
                        details["youtube_state"],
                    ),
                )
                connection.execute(
                    """delete from video_synopses where id in (
                        select s.id from video_synopses s
                        where not exists (select 1 from temporary_downloads d where d.id=s.id)
                        order by s.fetched_at desc limit -1 offset 500
                    )"""
                )
        except (OSError, ValueError, subprocess.SubprocessError):
            if not catalogued:
                return {"error": "Impossible de récupérer la fiche sur YouTube."}
            info = catalogued[0]
            details = dict(
                info,
                description=synopsis.get("description", ""),
                thumbnail=info["thumb"],
            )
            notice = "YouTube est indisponible. Fauteuil affiche les informations enregistrées."
    details.update(
        id=video_id,
        watchlisted=bool(saved),
        progress=dict(progress[0]) if progress else None,
        notice=notice,
    )
    return classify_video(details)


def viewing_details(profile, detail, source_id=None, local_id=None):
    if "error" in detail:
        return detail
    ident = detail["id"]
    source_id = source_id or detail.get("source_id") or ident
    completed = db(
        "select max(finished_at) as finished_at from completed_playback where profile=? and id in (?,?,?)",
        (profile, ident, source_id, local_id),
    )[0]["finished_at"]
    if completed is not None:
        detail["finished_at"] = completed
    if YOUTUBE_ID.fullmatch(source_id):
        watched = catalogued_watches(profile, [source_id]).get(source_id)
        if watched is not None:
            detail["youtube_watched_at"] = watched
    return detail


def title_details(profile, video_id, *, preview=False, prefer_local_id=False, prepared=None):
    if video_id.startswith("local:"):
        path = pathlib.Path(video_id[6:]).resolve()
        if not is_local_video(path):
            return {"error": "Fichier local introuvable"}
        return viewing_details(profile, local_details(profile, path, video_id))
    if TWITCH_ID.fullmatch(video_id):
        path = local_source_file(video_id)
        if path is not None:
            local_id = "local:" + str(path)
            return viewing_details(profile, local_details(profile, path, local_id))
        download = next(managed_downloads(video_id), None)
        if download:
            return viewing_details(profile, downloaded_details(profile, download))
        detail = replay_metadata(video_id)
        if "error" in detail:
            return detail
        rows = db(
            "select current,duration,updated from playback_profile where profile=? and id=?",
            (profile, video_id),
        )
        saved = db("select 1 from watchlist_profile where profile=? and id=?", (profile, video_id))
        return viewing_details(profile, classify_video(dict(
            detail, watchlisted=bool(saved), progress=dict(rows[0]) if rows else None,
        )))
    if not YOUTUBE_ID.fullmatch(video_id):
        return {"error": "Fiche vidéo introuvable."}
    path = local_youtube_file(video_id)
    if path is not None:
        detail = local_details(
            profile, path, "local:" + str(path) if prefer_local_id else video_id
        )
        return viewing_details(profile, detail, source_id=video_id, local_id="local:" + str(path))
    download = next(managed_downloads(video_id), None)
    if download:
        detail = downloaded_details(profile, download)
    else:
        detail = remote_details(profile, video_id, preview=preview, prepared=prepared)
    return viewing_details(profile, detail)
