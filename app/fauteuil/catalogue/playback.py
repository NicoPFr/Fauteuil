"""Resolve post-play choices from the catalogue, including offline copies."""

from urllib.parse import urlencode

from fauteuil.catalogue.series import next_episode, normalized
from fauteuil.catalogue.taxonomy import classify_video
from fauteuil.catalogue.views import library_items
from fauteuil.media.index import playback_source
from fauteuil.youtube.playlists import playlist_entries


def identity(item):
    return item.get("source_id") or item["id"]


def offline(item):
    return bool(item.get("local") or item.get("downloaded"))


def resume_position(item):
    progress = item.get("progress") or {}
    current = progress.get("current") or 0
    remaining = (progress.get("duration") or 0) - current
    last_watched = max(item.get("finished_at") or 0, item.get("youtube_watched_at") or 0)
    recent_progress = not last_watched or (progress.get("updated") or 0) > last_watched
    return current if recent_progress and remaining > 30 else 0


def playable(item):
    result = dict(item, start=resume_position(item))
    if item.get("local") and item.get("path"):
        result.update(playback_source(item["path"]))
        result["subtitle_url"] = "/api/subtitle?" + urlencode({"path": item["path"]})
    return result


def playlist_next(profile, playlist, position, current_id, copies):
    cached = playlist_entries(profile, playlist)
    entries = cached["items"] if cached else []
    current = next((entry for entry in entries
                    if entry["position"] == position and entry["id"] == current_id), None)
    if not current:
        return None
    following = next((entry for entry in entries if entry["position"] > position), None)
    if not following:
        return None
    video = copies.get(following["id"], following)
    return playable(dict(video, playlist_id=playlist, position=following["position"],
                         playlist_position=following["position"]))


def recommendations(items, current, *, excluded=None, limit=4, themed_only=False):
    source = identity(current)
    series = current.get("series_id")
    channel = normalized(current.get("channel"))
    channel_id = current.get("channel_id")
    topics = set(current.get("topics") or ())
    generic_topics = {"Divertissement", "Vlogs", "Tutoriels et style"}
    tags = {normalized(tag) for tag in current.get("tags", [])}
    tags -= {"youtube", "video", "shorts", "vlog"}
    completed = {identity(item) for item in items if item.get("finished_at") or item.get("youtube_watched_at")}

    ranked = []
    for item in items:
        ident = identity(item)
        if ident in (source, excluded) or (series and item.get("series_id") == series):
            continue
        shared_tags = tags & {normalized(tag) for tag in item.get("tags", [])}
        shared_topics = (topics & set(item.get("topics") or ())) - generic_topics
        if themed_only and not (shared_tags or shared_topics):
            continue
        other_channel_id = item.get("channel_id")
        same_channel = (
            channel_id == other_channel_id if channel_id and other_channel_id
            else bool(channel and channel not in {"youtube", "sur cet appareil"}
                      and channel == normalized(item.get("channel")))
        )
        resumable = not item.get("resume_hidden") and resume_position(item) > 5
        updated = (item.get("progress") or {}).get("updated") if resumable else None
        activity = max(updated or 0, item.get("added_at") or 0)
        rank = (offline(current) and not offline(item), ident in completed and not resumable,
                -len(shared_tags), -len(shared_topics), not same_channel, not resumable,
                not item.get("watchlisted"), not offline(item), not item.get("thumbnail"),
                -activity, item["title"].casefold())
        ranked.append((rank, item))

    selected = {}
    for _, item in sorted(ranked, key=lambda entry: entry[0]):
        selected.setdefault(identity(item), item)
        if len(selected) == limit:
            break
    return [playable(item) for item in selected.values()]


def end_of_video(profile, ident, playlist=None, position=None, *, include_related=False):
    items = library_items(profile)
    copies = {}
    for item in sorted(items, key=lambda value: (not offline(value), not value.get("local"))):
        copies.setdefault(identity(item), item)
    current = next((item for item in items if item["id"] == ident), copies.get(ident))
    current_id = identity(current) if current else ident
    following = None
    if playlist:
        following = playlist_next(profile, playlist, position, current_id, copies)
    if not following and current and current.get("series_id"):
        following = next_episode(items, current["id"], current["series_id"])
        if following:
            following = playable(following)
    alternatives = []
    if ident and include_related:
        subject = current or classify_video({"id": ident})
        exclude = identity(following) if following else None
        themed = recommendations(items, subject, excluded=exclude, limit=12, themed_only=True)
        return {
            "next": following,
            "recommendations": themed or recommendations(items, subject, excluded=exclude, limit=12),
            "themed": bool(themed),
        }
    if ident and (not following or (current and offline(current) and not offline(following))):
        alternatives = recommendations(items, current or {"id": ident})
    return {"next": following, "recommendations": alternatives}
