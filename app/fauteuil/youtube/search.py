"""Search YouTube and resolve direct video links."""

import json
import re
import subprocess

from fauteuil.catalogue.details import title_details
from fauteuil.catalogue.metadata import add, remember_search
from fauteuil.catalogue.taxonomy import classify_video, youtube_metadata
from fauteuil.catalogue.twitch import twitch_link
from fauteuil.youtube.links import youtube_link


def search_titles(profile, query, *, prepared=None):
    raw_query = " ".join(query.split())
    q = raw_query[:200]
    if not q:
        return {"error": "Saisis un titre, un sujet ou un lien vidéo."}
    replay_id, link_error = twitch_link(raw_query[:2048])
    if link_error:
        return {"error": link_error}
    if replay_id:
        detail = title_details(profile, replay_id)
        return detail if detail.get("error") else [detail]
    video_id, link_error = youtube_link(raw_query[:2048])
    if link_error:
        return {"error": link_error}
    if video_id:
        details = title_details(profile, video_id, prefer_local_id=True, prepared=prepared)
        if details.get("error"):
            return details
        duration = details.get("duration", 0)
        live_without_duration = not duration and details.get("youtube_state") in (
            "is_live",
            "is_upcoming",
            "post_live",
        )
        if (duration <= 180 and not live_without_duration) or re.search(
            r"#shorts|\bshorts\b", details.get("title", ""), re.I
        ):
            return {
                "error": "Les vidéos YouTube de 3 minutes ou moins et les Shorts sont masqués."
            }
        return [details]
    try:
        raw = subprocess.check_output(
            [
                "yt-dlp",
                "--extractor-args",
                "youtube:lang=fr",
                "--flat-playlist",
                "--dump-single-json",
                f"ytsearch30:{q}",
            ],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=40,
        )
        results = json.loads(raw)
    except subprocess.TimeoutExpired:
        return {"error": "La recherche YouTube a pris trop de temps. Réessaie."}
    except (OSError, subprocess.SubprocessError, ValueError):
        return {"error": "La recherche YouTube est momentanément indisponible."}
    entries = results.get("entries") if isinstance(results, dict) else None
    if not isinstance(entries, list):
        return {"error": "YouTube a renvoyé une réponse inattendue. Réessaie."}
    items = []
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        video_id = entry.get("id")
        duration = entry.get("duration") or 0
        title = entry.get("title") or "Vidéo"
        if (
            not video_id
            or duration <= 180
            or re.search(r"#shorts|\bshorts\b", title, re.I)
        ):
            continue
        thumbnails = entry.get("thumbnails") or []
        thumbnail = thumbnails[-1].get("url") if thumbnails else None
        items.append(
            {
                "id": video_id,
                "title": title,
                "duration": duration,
                "thumbnail": thumbnail
                or f"https://i.ytimg.com/vi/{video_id}/hqdefault.jpg",
                "channel": entry.get("channel") or entry.get("uploader") or "YouTube",
                "channel_id": entry.get("channel_id") or "",
                "published_at": entry.get("upload_date") or "",
                **youtube_metadata(
                    categories=entry.get("categories"), tags=entry.get("tags")
                ),
            }
        )
    add(items)
    remember_search(profile, q, items)
    return [classify_video(item) for item in items]
