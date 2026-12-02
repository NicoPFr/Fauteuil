"""Suggestions from a user's YouTube subscriptions."""

import hashlib
import json
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

from fauteuil.catalogue.metadata import add
from fauteuil.catalogue.taxonomy import classify_video, youtube_metadata
from fauteuil.storage.database import connect, db
from fauteuil.youtube import google
from fauteuil.youtube.links import iso_duration

SUBSCRIPTION_CHANNEL_LIMIT = 100
SUBSCRIPTION_TTL = 20 * 60
subscription_lock = threading.Lock()
subscription_cache = None


def saved_subscription_feed():
    rows = db("select value from settings where key='google_subscription_feed'")
    if rows:
        try:
            return json.loads(rows[0]["value"])
        except ValueError:
            pass
    return {"channels": [], "items": []}


def save_subscription_feed(token, result):
    with connect() as connection:
        # A request for the previous account may finish after disconnection.
        connection.execute(
            """insert or replace into settings(key,value)
               select 'google_subscription_feed', ?
               where exists(select 1 from settings where key='google_access' and value=?)""",
            (json.dumps(result, ensure_ascii=False), token),
        )


def subscription_playlists(token):
    channels = {}
    seen_pages = set()
    page = None
    while True:
        params = {
            "part": "snippet",
            "mine": "true",
            "maxResults": 50,
            "order": "relevance",
        }
        if page:
            params["pageToken"] = page
        response = google.gapi("subscriptions", params, token)
        for item in response.get("items", []):
            snippet = item.get("snippet", {})
            channel_id = snippet.get("resourceId", {}).get("channelId")
            if channel_id:
                channels.setdefault(
                    channel_id,
                    {"id": channel_id, "title": snippet.get("title") or "Abonnement"},
                )
        page = response.get("nextPageToken")
        if not page or page in seen_pages:
            break
        seen_pages.add(page)

    playlists = {}
    unavailable = False
    ids = list(channels)[:SUBSCRIPTION_CHANNEL_LIMIT]
    for offset in range(0, len(ids), 50):
        try:
            response = google.gapi(
                "channels",
                {
                    "part": "contentDetails,snippet",
                    "id": ",".join(ids[offset : offset + 50]),
                },
                token,
            )
        except (OSError, ValueError):
            unavailable = True
            continue
        for channel in response.get("items", []):
            entry = channels.get(channel.get("id"))
            playlist = (
                channel.get("contentDetails", {})
                .get("relatedPlaylists", {})
                .get("uploads")
            )
            if entry and playlist:
                entry["title"] = (
                    channel.get("snippet", {}).get("title") or entry["title"]
                )
                playlists[playlist] = entry
    return list(channels.values()), playlists, unavailable


def subscription_uploads(playlist, channel, token):
    params = {
        "part": "snippet,contentDetails",
        "playlistId": playlist,
        "maxResults": 10,
    }
    items = []
    for video in google.gapi("playlistItems", params, token).get("items", []):
        snippet = video.get("snippet", {})
        content = video.get("contentDetails", {})
        video_id = content.get("videoId") or snippet.get("resourceId", {}).get(
            "videoId"
        )
        title = snippet.get("title", "")
        if (
            not video_id
            or not title
            or title in ("Private video", "Deleted video")
            or re.search(r"#shorts|\bshorts\b", title, re.I)
        ):
            continue
        thumbnails = snippet.get("thumbnails", {})
        cover = thumbnails.get("high", thumbnails.get("medium", {}))
        items.append(
            {
                "id": video_id,
                "title": title,
                "thumbnail": cover.get("url", ""),
                "channel": channel["title"],
                "channel_id": channel["id"],
                "published_at": content.get("videoPublishedAt")
                or snippet.get("publishedAt", ""),
            }
        )
    return items


def subscription_suggestions(token, force=False):
    global subscription_cache
    fingerprint = hashlib.sha256(token.encode()).digest()
    with subscription_lock:
        if (
            subscription_cache
            and not force
            and subscription_cache[0] == fingerprint
            and subscription_cache[1] > time.monotonic()
        ):
            return subscription_cache[2]
        channels, playlists, unavailable = subscription_playlists(token)
        uploads = []
        failures = []
        with ThreadPoolExecutor(max_workers=10) as workers:
            futures = [
                workers.submit(subscription_uploads, playlist, channel, token)
                for playlist, channel in playlists.items()
            ]
            for future in as_completed(futures):
                try:
                    uploads.extend(future.result())
                except (OSError, ValueError) as error:
                    failures.append(error)
        uploads.sort(
            key=lambda video: (video["published_at"], video["id"]), reverse=True
        )
        unique = {}
        for video in uploads:
            unique.setdefault(video["id"], video)
        ids = list(unique)
        suggestions = []
        for offset in range(0, len(ids), 50):
            batch = ids[offset : offset + 50]
            try:
                response = google.gapi(
                    "videos",
                    {"part": "snippet,contentDetails,statistics", "id": ",".join(batch)},
                    token,
                )
            except (OSError, ValueError):
                unavailable = True
                break
            details = {row["id"]: row for row in response.get("items", [])}
            for video_id in batch:
                video = details.get(video_id, {})
                duration = iso_duration(video.get("contentDetails", {}).get("duration"))
                if duration <= 180:
                    continue
                snippet = video.get("snippet", {})
                metadata = youtube_metadata(
                    category_id=snippet.get("categoryId"), tags=snippet.get("tags")
                )
                try:
                    views = int(video.get("statistics", {}).get("viewCount", ""))
                except (ValueError, TypeError):
                    views = None
                suggestions.append(
                    classify_video(
                        dict(unique[video_id], duration=duration, view_count=views, **metadata)
                    )
                )
            if len(suggestions) >= 48:
                break
        partial = unavailable or bool(failures)
        if partial:
            channel_ids = {channel["id"] for channel in channels}
            seen = {video["id"] for video in suggestions}
            suggestions.extend(
                video
                for video in saved_subscription_feed()["items"]
                if video.get("channel_id") in channel_ids and video["id"] not in seen
            )
        result = {"connected": True, "channels": channels, "items": suggestions[:48]}
        if partial:
            result["notice"] = "Certaines chaînes n’ont pas pu être actualisées."
        if suggestions:
            add(suggestions[:48])
        save_subscription_feed(token, {"channels": channels, "items": result["items"]})
        subscription_cache = (
            fingerprint,
            time.monotonic() + (120 if partial else SUBSCRIPTION_TTL),
            result,
        )
        return result
