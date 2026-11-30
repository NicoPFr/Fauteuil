from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from fauteuil.catalogue import details
from fauteuil.downloads import jobs
from fauteuil.youtube.links import youtube_video_state


CHALLENGE = "ERROR: [youtube] Sign in to confirm you’re not a bot."


class YouTubeDownloadAccessTest(unittest.TestCase):
    def test_sign_in_is_distinct_from_empty_formats_and_restricted_access(self):
        self.assertEqual(youtube_video_state({"formats": []}), "unverified")
        self.assertEqual(youtube_video_state({"availability": "needs_auth"}), "auth_required")
        self.assertEqual(youtube_video_state({"availability": "private"}), "restricted")

    def test_legacy_unavailable_entry_allows_retry_and_reports_sign_in(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            downloader = root / "ytmp4.sh"
            downloader.touch()
            with (
                patch.object(jobs.config, "DATA", root),
                patch.object(jobs.config, "DOWNLOADER_SCRIPT", downloader),
                patch.object(jobs.shutil, "disk_usage", return_value=type("Space", (), {"free": 10 * 1024**3})()),
                patch.object(jobs, "managed_downloads", return_value=iter(())),
                patch.object(jobs, "db", return_value=[{"youtube_state": "unavailable"}]),
                patch.object(jobs, "download_attempt", return_value=(1, CHALLENGE)) as attempt,
            ):
                result = jobs.prepare_download("abcdefghijk", progressive=True)
        self.assertFalse(result["ok"])
        self.assertEqual(result["code"], "youtube_auth_required")
        self.assertEqual(attempt.call_count, 1)

    def test_sign_in_preserves_the_saved_details_without_overwriting_them(self):
        result = subprocess.CompletedProcess([], 1, "", CHALLENGE)
        with (
            patch.object(details, "db", side_effect=[[], [], [{"title": "Titre enregistré", "thumb": "/cover.jpg"}], []]),
            patch.object(details.subprocess, "run", return_value=result),
            patch.object(details, "add") as add,
        ):
            item = details.remote_details("test", "abcdefghijk")
        self.assertEqual(item["youtube_state"], "auth_required")
        self.assertEqual(item["title"], "Titre enregistré")
        self.assertEqual(item["thumbnail"], "/cover.jpg")
        add.assert_not_called()
