"""Video discovery, descriptions and YouTube playlist HTTP endpoints."""

import re
from urllib.parse import parse_qs

from fauteuil.catalogue.details import title_details
from fauteuil.catalogue.metadata import recent_searches
from fauteuil.downloads.client import DownloadServiceUnavailable
from fauteuil.storage.database import active_profile, connect, db
from fauteuil.youtube.episode_alerts import episode_alerts, update_episode_alerts
from fauteuil.youtube.playlists import (
    load_playlist,
    playlist_entries,
    playlist_id,
    sync_playlists,
)
from fauteuil.youtube.search import search_titles
from fauteuil.youtube.series import (
    follow_series,
    followed_series,
    refresh_series,
    unfollow_series,
)
from fauteuil.youtube.series_discovery import discover_series


class YoutubeRoutes:
    def series_alerts(self, url):
        if not self.native_request():
            return self.send_error(403)
        profile = active_profile()
        return self.send_json({"profile": profile, "items": episode_alerts(profile)})

    def set_series_alerts(self, data):
        if not self.native_request():
            return self.send_error(403)
        profile = active_profile()
        if data.get("profile") != profile:
            return self.send_json({"error": "Le profil actif a changé."})
        return self.send_json({"profile": profile, "items": update_episode_alerts(profile, data)})

    def series_updates(self, url):
        return self.send_json({"items": followed_series(active_profile())})

    def check_series(self, data):
        profile = active_profile()
        force = data.get("force") is True
        target = data.get("series")
        if target is not None:
            if not isinstance(target, str) or not re.fullmatch(r"youtube:[a-f0-9]{20}", target):
                return self.send_json({"error": "Série YouTube invalide."})
            discover_series(profile, force=force, target=target)
            items = followed_series(profile)
        else:
            items = refresh_series(profile, force=force)
            if data.get("detected") is True:
                discover_series(profile, force=force)
        return self.send_json({"items": items, "profile": profile})

    def follow_youtube_series(self, data):
        return self.send_json(
            follow_series(active_profile(), data.get("title"), data.get("channel"))
        )

    def unfollow_youtube_series(self, data):
        return self.send_json(unfollow_series(active_profile(), data.get("id")))

    def playlists(self, url):
        return self.send_json(
            {
                "items": [
                    dict(row)
                    for row in db(
                        "select id,title,description,thumbnail,channel,total,loaded_at from youtube_playlists where profile=? order by title collate nocase",
                        (active_profile(),),
                    )
                ]
            }
        )

    def playlist(self, url):
        query = parse_qs(url.query)
        return self.send_json(
            load_playlist(
                active_profile(),
                query.get("id", [""])[0],
                refresh=query.get("refresh") == ["1"],
            )
        )

    def playback_details(self, video_id):
        try:
            return self.server.downloads.prepared_details(video_id)
        except DownloadServiceUnavailable:
            return None

    def details(self, url):
        params = parse_qs(url.query)
        return self.send_json(
            title_details(
                active_profile(),
                params.get("id", [""])[0],
                preview=params.get("preview") == ["1"],
                prepared=self.playback_details if self.native_request() else None,
            )
        )

    def search_history(self, url):
        return self.send_json(recent_searches(active_profile()))

    def search(self, url):
        query = parse_qs(url.query).get("q", [""])[0]
        prepared = self.playback_details if self.native_request() else None
        return self.send_json(search_titles(active_profile(), query, prepared=prepared))

    def update_playlist(self, route, d):
        profile = active_profile()
        if route == "/api/playlists/sync":
            return self.send_json(sync_playlists(profile))
        ident = playlist_id(d.get("id") or d.get("url"))
        if not ident:
            return self.send_json({"error": "Lien de playlist invalide."})
        if route == "/api/playlist/import":
            return self.send_json(load_playlist(profile, ident, refresh=True))
        if route == "/api/playlist/remove":
            with connect() as connection:
                connection.execute(
                    "delete from youtube_playlist_items where profile=? and playlist=?",
                    (profile, ident),
                )
                connection.execute(
                    "delete from youtube_playlists where profile=? and id=?",
                    (profile, ident),
                )
            return self.send_json({"ok": True})
        if route == "/api/playlist/download":
            cached = playlist_entries(profile, ident)
            if not cached:
                return self.send_json({"error": "Playlist introuvable."})
            return self.send_json(
                self.server.downloads.prepare_trip(
                    profile,
                    d.get("ids"),
                    allowed={entry["id"]: entry["title"] for entry in cached["items"]},
                )
            )
        return self.send_error(404)
