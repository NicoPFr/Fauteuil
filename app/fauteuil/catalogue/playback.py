"""Resolve post-play choices from the catalogue, including offline copies."""

from urllib.parse import urlencode

from fauteuil.catalogue.series import next_episode, normalized
from fauteuil.catalogue.views import library_items
from fauteuil.media.index import playback_source
from fauteuil.youtube.playlists import playlist_entries


def identity(item):
    return item.get("source_id") or item["id"]


def offline(item):
    return bool(item.get("local") or item.get("downloaded"))


def playable(item):
    progress = item.get("progress") or {}
    current = progress.get("current") or 0
    remaining = (progress.get("duration") or 0) - current
    result = dict(item, start=current if not item.get("finished_at") and remaining > 30 else 0)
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


def recommendations(items, current):
    source = identity(current)
    series = current.get("series_id")
    channel = normalized(current.get("channel"))
    tags = {normalized(tag) for tag in current.get("tag_labels", [])}
    completed = {identity(item) for item in items if item.get("finished_at")}

    def rank(item):
        shared = tags & {normalized(tag) for tag in item.get("tag_labels", [])}
        same_channel = channel and channel == normalized(item.get("channel"))
        topic_match = bool(set(current.get("topics", [])) & set(item.get("topics", [])))
        return (offline(current) and not offline(item), identity(item) in completed,
                not same_channel, not topic_match, -len(shared), not item.get("watchlisted"),
                not offline(item), not item.get("thumbnail"), item["title"].casefold())

    candidates = [item for item in items if identity(item) != source and (not series or item.get("series_id") != series)]
    selected = {}
    for item in sorted(candidates, key=rank):
        selected.setdefault(identity(item), item)
        if len(selected) == 4:
            break
    return [playable(item) for item in selected.values()]


def end_of_video(profile, ident, playlist=None, position=None):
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
    if ident and (not following or (current and offline(current) and not offline(following))):
        alternatives = recommendations(items, current or {"id": ident})
    return {"next": following, "recommendations": alternatives}
