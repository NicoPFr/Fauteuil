import json
import subprocess
from unittest.mock import patch
from urllib.parse import urlencode

from fauteuil.catalogue import twitch
from fauteuil.downloads import cleanup, jobs
from fauteuil.media import library
from gateway_fixture import GatewayTestCase


REPLAY_ID = "twitch:2944566338"
REPLAY_URL = "https://www.twitch.tv/videos/2944566338"


class TwitchReplayTest(GatewayTestCase):
    def test_pasted_url_opens_a_cached_fiche_without_downloading(self):
        response = {
            "title": "Un replay Twitch",
            "uploader": "Une chaîne",
            "duration": 120,
            "description": "Un aperçu du replay.",
            "thumbnail": "https://static-cdn.jtvnw.net/preview.jpg",
        }
        with patch.object(twitch.subprocess, "run", return_value=subprocess.CompletedProcess(
            [], 0, json.dumps(response), "",
        )) as extract:
            results = self.request("/api/search?" + urlencode({"q": REPLAY_URL + "?t=30s"}))
            details = self.request("/api/details?" + urlencode({"id": REPLAY_ID}))
        self.assertEqual(extract.call_count, 1)
        command = extract.call_args.args[0]
        self.assertIn("--skip-download", command)
        self.assertEqual(command[-1], REPLAY_URL)
        self.assertEqual(results, [details])
        self.assertEqual(details["description"], response["description"])
        self.assertEqual(details["thumbnail"], response["thumbnail"])
        self.assertFalse(details.get("downloaded", False))
        self.assertEqual(self.request("/api/library")[0]["id"], REPLAY_ID)

    def test_reuses_an_mp4_already_imported_from_twitch(self):
        existing = self.personal / "Replay existant.mp4"
        existing.touch()
        metadata = {"duration": 200, "tags": {"comment": REPLAY_URL}}
        with patch.object(library, "video_metadata", return_value=metadata), patch(
            "fauteuil.catalogue.details.video_metadata", return_value=metadata
        ), patch.object(twitch.subprocess, "run") as extract:
            result = self.request("/api/search?" + urlencode({"q": REPLAY_URL}))[0]
            source = self.request("/api/play", {"id": result["id"]})
        extract.assert_not_called()
        self.assertEqual(result["source_id"], REPLAY_ID)
        self.assertTrue(result["local"])
        self.assertEqual(source["path"], str(existing))

    def test_keep_play_and_remove_use_the_same_managed_download(self):
        self.server.downloads.run_download = jobs.run_download
        self.server.downloads.progressive_source = jobs.progressive_source
        self.server.downloads.remove_managed_download = cleanup.remove_managed_download

        def finish(stage, command, environment, *_):
            self.assertEqual(command[-1], REPLAY_URL)
            self.assertEqual(environment["YT_CINEMA_TWITCH_FORMAT"], twitch.TWITCH_REPLAY_FORMAT)
            output = stage / "Movies" / "Replay.mp4"
            output.parent.mkdir()
            output.write_bytes(b"fixture")
            return 0, ""

        with patch.object(jobs, "download_attempt", side_effect=finish) as download, patch.object(
            jobs, "MIN_DOWNLOAD_FREE_BYTES", 0
        ), patch.object(jobs.shutil, "which", return_value="/test/tool"):
            result = self.request("/api/download/keep", {"id": REPLAY_ID})
            replay = self.request("/api/play", {"id": REPLAY_ID})
        self.assertTrue(result["kept"])
        self.assertEqual(result["path"], replay["path"])
        self.assertFalse(replay["temporary"])
        self.assertEqual(download.call_count, 1)
        self.assertTrue(self.request("/api/download/remove", {"id": REPLAY_ID})["ok"])
        self.assertIsNone(self.request("/api/play", {"id": REPLAY_ID, "ready_only": True}))

    def test_rejects_non_replay_twitch_links(self):
        for path in ("/une-chaine", "/videos/nope", "/videos/1/2"):
            reply = self.request("/api/search?" + urlencode({"q": "https://www.twitch.tv" + path}))
            self.assertIn("replay Twitch", reply["error"])
        self.assertEqual(twitch.twitch_link("https://twitch.tv.example.org/videos/1"), (None, None))
