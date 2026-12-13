from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from fauteuil.catalogue import details
from fauteuil.downloads import jobs
from fauteuil.storage import database
from gateway_fixture import GatewayTestCase

VIDEO_ID = "offlineTest"


class OfflineDownloadTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        config = jobs.config
        settings = patch.multiple(config, DATA=self.root, DB=self.root / "catalogue.sqlite3",
                                  DOWNLOAD_ROOT=self.root / "À regarder", MOVIES=self.root / "personal")
        settings.start()
        self.addCleanup(settings.stop)
        database.initialize()
        tools = patch.object(shutil, "which", return_value="/test/bundled-tool")
        tools.start()
        self.addCleanup(tools.stop)
        budget = patch.object(jobs, "MIN_DOWNLOAD_FREE_BYTES", 0)
        budget.start()
        self.addCleanup(budget.stop)
        self.addCleanup(jobs.registry.playback.pop, VIDEO_ID, None)

    @staticmethod
    def downloaded(stage, _command, environment, _cancel, _remaining):
        if environment.get("YT_CINEMA_STREAM") != "1":
            raise AssertionError("Le hors ligne doit d’abord utiliser le chemin de lecture vérifié.")
        output = stage / "Movies" / "Film français.mp4"
        output.parent.mkdir()
        output.write_bytes(b"Fixture MP4")
        (stage / "stream").mkdir()
        return 0, ""

    def test_keep_uses_stream_pipeline_and_removes_unused_segments(self):
        with patch.object(jobs, "download_attempt", side_effect=self.downloaded):
            result = jobs.run_download(VIDEO_ID, keep=True)
        self.assertTrue(result["ok"])
        self.assertTrue(next(jobs.managed_downloads(VIDEO_ID))["kept"])
        self.assertFalse(next((self.root / "À regarder").iterdir()).joinpath("stream").exists())

    def test_ready_only_returns_cached_media_without_starting_a_download(self):
        with patch.object(jobs, "run_download") as download:
            self.assertIsNone(jobs.progressive_source(VIDEO_ID, ready_only=True))
            download.assert_not_called()
        with patch.object(jobs, "download_attempt", side_effect=self.downloaded):
            saved = jobs.run_download(VIDEO_ID, keep=True)
        with patch.object(jobs, "run_download") as download:
            ready = jobs.progressive_source(VIDEO_ID, ready_only=True)
            self.assertEqual(ready["path"], saved["path"])
            download.assert_not_called()

    def test_keep_joins_in_progress_playback_and_preserves_the_same_file(self):
        started, complete = threading.Event(), threading.Event()

        def slow_download(*args):
            started.set()
            if not complete.wait(5):
                raise AssertionError("Le lancement du téléchargement hors ligne n’a pas été détecté.")
            return self.downloaded(*args)

        with patch.object(jobs, "download_attempt", side_effect=slow_download) as download:
            with ThreadPoolExecutor(max_workers=2) as executor:
                playing = executor.submit(jobs.progressive_source, VIDEO_ID, wait_for_file=True)
                self.assertTrue(started.wait(2))
                keeping = executor.submit(jobs.run_download, VIDEO_ID, keep=True)
                deadline = time.monotonic() + 2
                while not jobs.registry.playback[VIDEO_ID].get("retain") and time.monotonic() < deadline:
                    time.sleep(0.01)
                complete.set()
                playback_result, offline_result = playing.result(5), keeping.result(5)
        self.assertTrue(playback_result["ok"])
        self.assertTrue(offline_result["ok"])
        self.assertEqual(playback_result["path"], offline_result["path"])
        self.assertEqual(download.call_count, 1)
        self.assertTrue(next(jobs.managed_downloads(VIDEO_ID))["kept"])


class OfflineDetailsTest(GatewayTestCase):
    def setUp(self):
        super().setUp()
        output = self.data / "À regarder/1234567890abcdef/Movies/Film.mp4"
        output.parent.mkdir(parents=True)
        output.touch()
        database.db(
            "insert into temporary_downloads(id,path,created,kept) values(?,?,0,1)",
            (VIDEO_ID, str(output)),
            write=True,
        )
        self.tags = {"artist": "Studio du lac"}
        self.enterContext(patch.object(
            details, "video_metadata", return_value={"tags": self.tags, "duration": 245}
        ))

    def test_existing_download_uses_saved_description_even_after_cache_cleanup(self):
        synopsis = "L’histoire d’un voyage.\n\nLe retour au village."
        with database.connect() as connection:
            connection.execute(
                "insert into video_synopses values(?,?,1,'recorded')",
                (VIDEO_ID, synopsis),
            )
            connection.executemany(
                "insert into video_synopses values(?,'Autre vidéo',2,'recorded')",
                ((f"catalog{i:04}",) for i in range(500)),
            )
        details.remote_details(
            "default", "otherVideo1", prepared=lambda _: {"description": "Autre synopsis"}
        )
        rows = database.db("select count(*) as count from video_synopses")
        self.assertEqual(rows[0]["count"], 501)
        with patch.object(details, "remote_details") as remote:
            for query in ("", "&preview=1"):
                fiche = self.request("/api/details?id=" + VIDEO_ID + query)
                self.assertEqual(fiche["description"], synopsis)
                self.assertTrue(fiche["downloaded"])
                self.assertTrue(fiche["kept"])
            remote.assert_not_called()

    def test_download_uses_embedded_description_or_an_empty_field(self):
        with patch.object(details, "remote_details") as remote:
            self.tags.update(synopsis="  ", description="Synopsis dans le MP4.")
            fiche = self.request("/api/details?id=" + VIDEO_ID)
            self.assertEqual(fiche["description"], "Synopsis dans le MP4.")
            self.tags.pop("description")
            fiche = self.request("/api/details?id=" + VIDEO_ID)
            self.assertEqual(fiche["description"], "")
            remote.assert_not_called()
