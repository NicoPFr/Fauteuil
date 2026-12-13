"""YouTube URL parsing and video classification."""

import re
import urllib.parse

YOUTUBE_ID = re.compile(r"[A-Za-z0-9_-]{11}")


def youtube_link(value):
    try:
        url = urllib.parse.urlparse(value.strip())
        if url.scheme not in ("http", "https"):
            return None, None
        host = url.hostname
    except ValueError:
        return None, None
    if host not in ("www.youtube.com", "youtube.com", "m.youtube.com", "youtu.be"):
        return None, None
    path = url.path.rstrip("/")
    if path.startswith("/shorts/"):
        return None, "Les YouTube Shorts sont masqués dans Fauteuil."
    if host == "youtu.be":
        video_id = path.lstrip("/")
    elif path == "/watch":
        video_id = urllib.parse.parse_qs(url.query).get("v", [""])[0]
    else:
        video_id = ""
    if not YOUTUBE_ID.fullmatch(video_id):
        return None, "Colle un lien vers une vidéo YouTube individuelle."
    return video_id, None


def iso_duration(value):
    m = re.fullmatch(r"PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?", value or "")
    return (
        int(m.group(1) or 0) * 3600 + int(m.group(2) or 0) * 60 + int(m.group(3) or 0)
        if m
        else 0
    )


YOUTUBE_STATE_TTL = 5 * 60
YOUTUBE_LOGIN_MESSAGE = (
    "YouTube demande une vérification et n’a pas fourni le fichier vidéo. "
    "Tu peux réessayer depuis Fauteuil."
)


def youtube_login_required(diagnostic):
    return bool(
        re.search(
            r"(?:sign in|log in).{0,110}(?:not a bot|confirm your age)"
            r"|login required|authentication required",
            diagnostic,
            re.I,
        )
    )


def youtube_video_state(data):
    live_status = data.get("live_status")
    if live_status in ("is_live", "is_upcoming", "post_live"):
        return live_status
    availability = data.get("availability")
    if availability == "needs_auth":
        return "auth_required"
    if availability in ("private", "premium_only", "subscriber_only"):
        return "restricted"
    if data.get("formats") == []:
        return "unverified"
    return "recorded"
