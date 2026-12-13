"""Canonical Twitch replay links and their catalogue metadata."""

import json
import math
import re
import subprocess
from urllib.parse import urlsplit

from fauteuil.catalogue.metadata import publication_date
from fauteuil.catalogue.taxonomy import genre_label, normalize_tags
from fauteuil.storage.database import db
from fauteuil.youtube.links import YOUTUBE_ID


TWITCH_ID = re.compile(r"twitch:([0-9]{1,20})")
TWITCH_REPLAY_FORMAT = "best[vcodec^=avc1][acodec^=mp4a]"


def twitch_link(value):
    try:
        url = urlsplit(value.strip())
        host = url.hostname
    except ValueError:
        return None, None
    if url.scheme not in ("http", "https") or host not in (
        "twitch.tv", "www.twitch.tv", "m.twitch.tv",
    ):
        return None, None
    match = re.fullmatch(r"/videos/([0-9]{1,20})/?", url.path)
    if match is None:
        return None, "Colle le lien d’un replay Twitch, de la forme twitch.tv/videos/…"
    return "twitch:" + match[1], None


def replay_url(video_id):
    match = TWITCH_ID.fullmatch(video_id)
    return "https://www.twitch.tv/videos/" + match[1] if match else None


def playback_id(value):
    return isinstance(value, str) and bool(YOUTUBE_ID.fullmatch(value) or TWITCH_ID.fullmatch(value))


def replay_error(diagnostic):
    if re.search(r"subscriber|private|login required|authentication required|HTTP Error 403",
                 diagnostic, re.I):
        return "Twitch refuse l’accès à ce replay. Il peut être réservé aux abonnés ou privé."
    if re.search(r"does not exist|not found|HTTP Error 404|no longer available|has been deleted",
                 diagnostic, re.I):
        return "Ce replay Twitch n’est plus disponible."
    if "Requested format is not available" in diagnostic:
        return "Twitch ne propose pas de format compatible pour ce replay."
    return "Fauteuil n’a pas pu accéder au replay Twitch. Réessaie dans un instant."


def cached_replays(video_id=None):
    if video_id is None:
        rows = db("select metadata from twitch_replays")
    else:
        rows = db("select metadata from twitch_replays where id=?", (video_id,))
    return [json.loads(row["metadata"]) for row in rows]


def replay_metadata(video_id):
    cached = cached_replays(video_id)
    if cached:
        return cached[0]
    command = [
        "yt-dlp", "--ignore-config", "--no-playlist", "--skip-download",
        "--dump-single-json", "--socket-timeout", "8", "--retries", "0",
        "--extractor-retries", "0", "-f", TWITCH_REPLAY_FORMAT, "--", replay_url(video_id),
    ]
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=25)
        if result.returncode:
            return {"error": replay_error(result.stderr)}
        data = json.loads(result.stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return {"error": replay_error("")}
    if not isinstance(data, dict):
        return {"error": replay_error("")}
    duration = data.get("duration")
    if data.get("availability") in ("subscriber_only", "private", "needs_auth", "premium_only"):
        return {"error": replay_error("subscriber only")}
    if not isinstance(duration, (int, float)) or not math.isfinite(duration) or duration <= 0:
        return {"error": "La durée de ce replay Twitch n’est pas encore disponible."}
    detail = {
        "id": video_id,
        "title": data.get("title") or "Replay Twitch",
        "description": (data.get("description") or "")[:12000],
        "duration": duration,
        "channel": data.get("uploader") or "Twitch",
        "thumbnail": data.get("thumbnail") or "",
        "published_at": publication_date({"published_at": data.get("upload_date")}),
        "genre": genre_label(next(iter(data.get("categories") or []), "")),
        "tags": normalize_tags(data.get("tags")),
    }
    db(
        "insert or replace into twitch_replays(id,metadata) values(?,?)",
        (video_id, json.dumps(detail)),
        write=True,
    )
    return detail
