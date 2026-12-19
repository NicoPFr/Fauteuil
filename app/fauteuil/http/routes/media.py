"""Byte-range media, HLS, subtitles, covers and playback HTTP endpoints."""

import os
import pathlib
import re
import urllib.parse
import urllib.parse as up

from fauteuil import config
from fauteuil.catalogue.playback import end_of_video
from fauteuil.catalogue.twitch import playback_id
from fauteuil.downloads.client import DownloadServiceUnavailable
from fauteuil.media.index import playback_source
from fauteuil.media.library import (
    VIDEO_CONTENT_TYPES,
    is_local_video,
    local_cover,
)
from fauteuil.media.preferences import playback_preferences, update_playback_preferences
from fauteuil.media.progress import record_progress, set_resume_visibility
from fauteuil.storage.database import active_profile, db
from fauteuil.storage.files import regular_file_size
from fauteuil.youtube.playlists import playlist_id


class MediaRoutes:
    def player_preferences(self, url):
        profile = active_profile()
        return self.send_json(dict(playback_preferences(profile), profile=profile))

    def save_player_preferences(self, data):
        profile = active_profile()
        if data.get("profile", profile) != profile:
            return self.send_json({"ok": False, "error": "Le profil actif a changé."})
        return self.send_json(
            dict(update_playback_preferences(profile, data), profile=profile)
        )

    def set_resume_visibility(self, data):
        return self.send_json(
            set_resume_visibility(active_profile(), data.get("id"), data.get("hidden"))
        )

    def send_media(self, query):
        path = pathlib.Path(urllib.parse.parse_qs(query).get("path", [""])[0]).resolve()
        temporary_root = config.DOWNLOAD_ROOT.resolve()
        content_type = VIDEO_CONTENT_TYPES.get(path.suffix.lower())
        if (
            not content_type
            or not path.is_file()
            or (temporary_root not in path.parents and not is_local_video(path))
        ):
            self.send_error(404)
            return
        try:
            stream = path.open("rb")
        except OSError:
            self.send_error(404)
            return
        with stream:
            size = os.fstat(stream.fileno()).st_size
            requested_range = (
                self.headers.get("Range") if self.command == "GET" else None
            )
            start, end = 0, size - 1
            if requested_range:
                match = re.fullmatch(r"bytes=(\d{0,20})-(\d{0,20})", requested_range)
                if match and match[1]:
                    start = int(match[1])
                    end = min(end, int(match[2])) if match[2] else end
                elif match and match[2]:
                    start = max(0, size - int(match[2]))
                else:
                    start = size
                if start > end:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.send_header("Accept-Ranges", "bytes")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
            self.send_response(206 if requested_range else 200)
            if requested_range:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Type", content_type)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(end - start + 1))
            self.end_headers()
            if self.command == "HEAD":
                return
            stream.seek(start)
            remaining = end - start + 1
            while remaining:
                chunk = stream.read(min(1024 * 1024, remaining))
                if not chunk:
                    break
                try:
                    self.wfile.write(chunk)
                except (BrokenPipeError, ConnectionResetError):
                    break
                remaining -= len(chunk)

    def send_stream(self, route):
        match = re.fullmatch(
            r"/api/stream/([0-9a-f]{16})/(?:"
            r"(index\.m3u8|rendition_(?:video|a[0-3])\.m3u8|init(?:_(?:video|a[0-3]))?\.mp4"
            r"|segment(?:_(?:video|a[0-3])_)?[0-9]{6}\.m4s))",
            route,
        )
        if not match:
            return self.send_error(404)
        stage = (config.DOWNLOAD_ROOT / match[1]).resolve()
        if stage.parent != config.DOWNLOAD_ROOT.resolve():
            return self.send_error(404)
        def registered():
            return any(
                pathlib.Path(row["path"]).resolve().is_relative_to(stage)
                for row in db("select path from temporary_downloads")
            )

        if not registered():
            try:
                active = self.server.downloads.is_active_stage(match[1])
            except DownloadServiceUnavailable:
                return self.send_error(503)
            # The worker can register the MP4 and release the stage between the two lookups.
            if not active and not registered():
                return self.send_error(404)
        folder = stage / "stream"
        path = folder / match[2]
        if folder.is_symlink() or path.is_symlink() or not path.is_file():
            return self.send_error(404)
        try:
            body = path.read_bytes()
        except OSError:
            return self.send_error(404)
        self.send_response(200)
        self.send_header(
            "Content-Type",
            "application/vnd.apple.mpegurl" if path.suffix == ".m3u8" else "video/mp4",
        )
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_HEAD(self):
        url = urllib.parse.urlparse(self.path)
        if url.path.startswith("/api/stream/"):
            return self.send_stream(url.path)
        if url.path == "/api/media":
            return self.send_media(url.query)
        return self.send_error(404)

    def download_trip_status(self, url):
        return self.send_json(self.server.downloads.trip_status(active_profile()))

    def download_progress(self, url):
        video_id = urllib.parse.parse_qs(url.query).get("id", [""])[0]
        return self.send_json(self.server.downloads.download_status(video_id))

    def warm_playback(self, data):
        if not self.native_request():
            return self.send_error(403)
        video_id = data.get("id")
        if not isinstance(video_id, str) or not re.fullmatch(r"[A-Za-z0-9_-]{11}", video_id):
            return self.send_json({"ok": False})
        self.server.downloads.warm_playback(video_id)
        return self.send_json({"ok": True})

    def subtitle(self, url):
        f = pathlib.Path(
            urllib.parse.parse_qs(url.query).get("path", [""])[0]
        ).resolve()
        downloads = config.DOWNLOAD_ROOT.resolve()
        if not f.is_file():
            parts = f.relative_to(downloads).parts if f.is_relative_to(downloads) else ()
            if (
                len(parts) < 3 or not re.fullmatch(r"[0-9a-f]{16}", parts[0])
                or parts[1] != "Movies" or f.suffix != ".mp4"
            ):
                return self.send_error(404)
            try:
                if not self.server.downloads.is_active_stage(parts[0]):
                    return self.send_error(404)
            except DownloadServiceUnavailable:
                return self.send_error(404)
        elif not (downloads in f.parents or is_local_video(f)):
            return self.send_error(404)
        candidates = [f.with_name(f.stem + ".fr.vtt"), f.with_suffix(".vtt")]
        sub = next((p for p in candidates if p.is_file() and not p.is_symlink()), None)
        if not sub:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/vtt; charset=utf-8")
        self.end_headers()
        self.wfile.write(sub.read_bytes())
        return

    def next_title(self, url):
        query = up.parse_qs(url.query)
        ident = query.get("id", [""])[0]
        playlist = playlist_id(query.get("playlist", [""])[0])
        try:
            position = int(query.get("position", ["-1"])[0])
        except ValueError:
            position = None
        return self.send_json(end_of_video(
            active_profile(), ident, playlist, position,
            include_related=query.get("related") == ["1"],
        ))

    def thumbnail(self, url):
        query = up.parse_qs(url.query)
        if "video" in query:
            source = pathlib.Path(query["video"][0]).resolve()
            f = local_cover(source) if is_local_video(source) else None
        else:
            f = pathlib.Path(query.get("path", [""])[0]).resolve()
            downloaded_cover = f.suffix == ".jpg" and bool(
                db(
                    "select 1 from temporary_downloads where path=?",
                    (str(f.with_suffix(".mp4")),),
                )
            )
            if not (
                config.MOVIES.resolve() in f.parents
                or (config.DATA / "jaquettes").resolve() in f.parents
                or downloaded_cover
            ):
                f = None
        content_type = (
            {
                ".jpg": "image/jpeg",
                ".jpeg": "image/jpeg",
                ".png": "image/png",
                ".webp": "image/webp",
            }.get(f.suffix.lower())
            if f
            else None
        )
        if not content_type or not regular_file_size(f):
            self.send_error(404)
            return
        try:
            cover = f.read_bytes()
        except OSError:
            return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.end_headers()
        self.wfile.write(cover)
        return

    def start_trip(self, d):
        return self.send_json(
            self.server.downloads.prepare_trip(active_profile(), d.get("ids"))
        )

    def cancel_download_trip(self, d):
        if self.headers.get_content_type() != "application/json":
            self.send_error(415)
            return
        return self.send_json(self.server.downloads.cancel_trip(active_profile()))

    def remove_download(self, d):
        if self.headers.get_content_type() != "application/json":
            self.send_error(415)
            return
        ident = d.get("id")
        if not playback_id(ident):
            return self.send_json({"ok": False, "error": "Téléchargement introuvable."})
        return self.send_json(self.server.downloads.remove_managed_download(ident))

    def update_progress(self, d):
        try:
            path = pathlib.Path(d.get("path", "")).resolve()
        except (OSError, TypeError, ValueError):
            return self.send_json({"ok": False, "error": "Vidéo introuvable."})
        profile = active_profile()
        if config.DOWNLOAD_ROOT.resolve() in path.parents:
            return self.send_json(self.server.downloads.record_progress(d, profile))
        return self.send_json(record_progress(d, profile))

    def start_playback_or_download(self, route, d):
        video_id = d.get("id")
        if isinstance(video_id, str) and video_id.startswith("local:"):
            path = pathlib.Path(video_id[6:]).resolve()
            if not is_local_video(path):
                return self.send_json(
                    {"ok": False, "error": "Le fichier vidéo local est introuvable."}
                )
            return self.send_json(playback_source(path))
        if not playback_id(video_id):
            return self.send_json(
                {"ok": False, "error": "Identifiant vidéo invalide."}
            )

        if route == "/api/play":
            return self.send_json(
                self.server.downloads.progressive_source(
                    video_id,
                    start=d.get("start", 0),
                    wait_for_file=d.get("wait_for_file") is True,
                    ready_only=d.get("ready_only") is True,
                )
            )
        return self.send_json(self.server.downloads.run_download(video_id, keep=True))
