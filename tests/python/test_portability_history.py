import io
import json
import threading
import time
import unittest
import zipfile
from contextlib import ExitStack
from http.client import HTTPConnection
from urllib.parse import parse_qs, urlencode, urlsplit
from unittest.mock import ANY, patch

from fauteuil.catalogue import history
from fauteuil.catalogue.metadata import add
from fauteuil.http.routes import google as routes
from fauteuil.storage.database import db
from fauteuil.storage.protected_snapshot import open_snapshot, seal_snapshot
from fauteuil.youtube import google, portability
from fauteuil.youtube.portability_archive import archive_events, timestamp
from gateway_fixture import GatewayTestCase

ID = "abcdefghijk"
END = "2024-01-03T00:00:00Z"


def archive(name, content):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as result:
        result.writestr(name, content)
    return buffer.getvalue()


class PortabilityHistoryTests(GatewayTestCase):
    def setUp(self):
        super().setUp()
        self.secrets = {"google-client-secret": "fixture-client"}
        self.enterContext(patch.object(google, "keychain", side_effect=self.keychain))
        self.addCleanup(portability._snapshot.cache_clear)

    def keychain(self, action, value=None, name="google-refresh"):
        if action == "set":
            self.secrets[name] = value
            return True
        if action == "delete":
            self.secrets.pop(name, None)
            return True
        return self.secrets.get(name)

    def test_oauth_requests_only_history_and_preserves_subscription_authorization(self):
        db("insert into settings values('google_client_id','fixture.apps.googleusercontent.com')", write=True)
        client = HTTPConnection("127.0.0.1", self.server.server_port, timeout=4)
        self.addCleanup(client.close)
        self.enterContext(patch.dict(routes.oauth_attempt, {}, clear=True))
        self.enterContext(patch.dict("os.environ", {"CINEMA_IMPORT_TOKEN": "fixture-native"}))
        headers = {"Content-Type": "application/json", "X-Cinema-Import": "fixture-native"}
        client.request("POST", "/api/google/start", json.dumps({"native": True, "purpose": "history"}), headers)
        sign_in = json.loads(client.getresponse().read())
        params = parse_qs(urlsplit(sign_in["authorization_url"]).query)
        self.assertEqual(params["scope"], [portability.SCOPE])
        self.assertEqual(params["access_type"], ["offline"])
        self.assertEqual(params["include_granted_scopes"], ["false"])
        state = sign_in["state"]

        self.secrets["google-refresh"] = "untouched-subscription"
        grant = {"access_token": "fixture-history", "refresh_token": "fixture-reusable", "scope": portability.SCOPE}
        with patch.object(routes.urllib.request, "urlopen", return_value=io.BytesIO(json.dumps(grant).encode())):
            client.request("GET", "/?" + urlencode({"state": state, "code": "fixture"}))
            callback = client.getresponse()
            self.assertEqual(callback.status, 303)
            callback.read()
        client.request("GET", "/api/google/status?" + urlencode({"state": state}), headers=headers)
        self.assertTrue(json.loads(client.getresponse().read())["connected"])
        self.assertEqual(self.secrets["google-refresh"], "untouched-subscription")
        self.assertEqual(self.request("/api/google/status")["status"], "idle")
        self.assertEqual(portability.status("default")["sync_state"], "syncing")

    def test_archive_updates_viewing_flags_and_schedules_the_next_delta(self):
        add([{"id": ID, "title": "Sous les eaux", "duration": 900}])
        self.secrets["google-refresh"] = "untouched-subscription"
        portability.register_grant("default", {
            "scope": portability.SCOPE, "access_token": "fixture", "refresh_token": "fixture-reuse"
        })
        moments = {ID: timestamp(END)}
        with patch.object(portability, "_authorized_api", side_effect=[
            {"archiveJobId": "fixture-job", "accessType": "ACCESS_TYPE_TIME_BASED"},
            {"state": "IN_PROGRESS"},
            {"state": "COMPLETE", "exportTime": END, "urls": ["https://storage.googleapis.com/fixture"]},
        ]) as api, patch.object(portability, "downloaded_watches", return_value=moments):
            for _ in range(3):
                portability._advance("default", portability._job("default"))
        item = self.request("/api/library")[0]
        self.assertEqual(item["youtube_watched_at"], timestamp(END))
        self.assertIsNone(item["finished_at"])
        self.assertIsNone(item["progress"])
        self.assertEqual(portability.status("default")["video_count"], 1)
        blob = db("select encrypted from youtube_portability_history")[0]["encrypted"]
        self.assertNotIn(ID.encode(), blob)
        self.assertGreater(portability._job("default")["run_after"], time.time() + 86300)
        api.assert_any_call("default", ANY, "portabilityArchive:initiate",
                            {"resources": ["myactivity.youtube"]})
        with patch.object(portability, "_authorized_api", return_value={
            "archiveJobId": "later-job", "accessType": "ACCESS_TYPE_TIME_BASED"
        }) as next_request:
            portability._initiate("default", portability._job("default"))
        self.assertEqual(next_request.call_args.args[3]["startTime"], "2024-01-02T00:00:00Z")
        portability.forget("default")
        self.assertNotIn("youtube_watched_at", self.request("/api/library")[0])
        self.assertEqual(self.secrets["google-refresh"], "untouched-subscription")

    def test_worker_starts_after_consent_and_resumes_a_pending_archive(self):
        add([{"id": ID, "title": "Sous les eaux", "duration": 900}])

        def start_worker(cleanups):
            closing = threading.Event()
            worker = threading.Thread(target=portability.run_worker, args=(closing,), daemon=True)
            worker.start()

            def stop():
                closing.set()
                portability.wake_worker()
                worker.join(timeout=3)
                self.assertFalse(worker.is_alive())

            cleanups.callback(stop)

        def wait_until(condition):
            deadline = time.monotonic() + 3
            while not condition():
                self.assertLess(time.monotonic(), deadline, "La synchronisation n’a pas avancé.")
                time.sleep(0.01)

        with ExitStack() as cleanups, patch.object(portability, "_authorized_api", return_value={
            "archiveJobId": "fixture-pending", "accessType": "ACCESS_TYPE_TIME_BASED"
        }):
            start_worker(cleanups)
            portability.register_grant("default", {
                "scope": portability.SCOPE, "access_token": "fixture", "refresh_token": "fixture-reuse"
            })
            wait_until(lambda: portability._job("default")["job_id"] == "fixture-pending")

        # A reopened app resumes a due archive after a temporary network failure.
        db("update youtube_portability_jobs set run_after=?", (time.time() + 0.05,), write=True)
        with patch.object(portability, "_authorized_api", side_effect=[
            OSError("fixture: temporary network error"),
            {"state": "COMPLETE", "exportTime": END, "urls": ["https://storage.googleapis.com/fixture"]},
        ]) as api, patch.object(portability, "downloaded_watches", return_value={ID: timestamp(END)}):
            with ExitStack() as cleanups:
                start_worker(cleanups)
                wait_until(lambda: portability.status("default")["sync_state"] == "error")
                self.assertGreater(portability._job("default")["run_after"], time.time())
                db("update youtube_portability_jobs set run_after=?", (time.time() + 0.05,), write=True)
                portability.wake_worker()
                wait_until(lambda: portability.status("default")["sync_state"] == "ready")
            self.assertEqual(api.call_count, 2)
        self.assertEqual(self.request("/api/library")[0]["youtube_watched_at"], timestamp(END))

    def test_journal_pages_archive_items_outside_the_library_and_merges_local_plays(self):
        unknown, missing, short = "unknown0001", "missing0001", "shorts00001"
        add([{"id": ID, "title": "Sous les eaux", "duration": 900}])
        db("insert into completed_playback values('default',?,180)", (ID,), write=True)
        watches = {unknown: 200, short: 150, missing: 130, ID: 100}
        encrypted = seal_snapshot(watches, portability._key("default", create=True))
        db("insert into youtube_portability_history values('default',?,220,4)", (encrypted,), write=True)
        client = HTTPConnection("127.0.0.1", self.server.server_port, timeout=4)
        self.addCleanup(client.close)
        self.enterContext(patch.dict("os.environ", {"CINEMA_IMPORT_TOKEN": "fixture-native"}))
        self.enterContext(patch.object(history, "PAGE_SIZE", 2))
        self.enterContext(patch.object(google, "google_access_token", return_value="fixture"))

        def metadata(_method, params, _token):
            titles = {unknown: ("Vidéo hors catalogue", "PT10M"), short: ("Un short", "PT59S")}
            return {"items": [
                {"id": ident, "snippet": {"title": titles[ident][0]},
                 "contentDetails": {"duration": titles[ident][1]}}
                for ident in params["id"].split(",") if ident in titles
            ]}

        self.enterContext(patch.object(google, "gapi", side_effect=metadata))

        def page(**query):
            client.request("GET", "/api/viewing-history?" + urlencode(query),
                           headers={"X-Cinema-Import": "fixture-native"})
            return json.loads(client.getresponse().read())

        client.request("GET", "/api/viewing-history")
        denied = client.getresponse()
        self.assertEqual(denied.status, 403)
        denied.read()
        first = page()
        self.assertEqual([item["id"] for item in first["items"]], [unknown, ID])
        self.assertEqual(first["items"][0]["title"], "Vidéo hors catalogue")
        self.assertEqual(first["items"][1]["history_source"], "local")
        self.assertEqual(first["items"][1]["youtube_watched_at"], 100)
        second = page(before=first["next_cursor"])
        self.assertEqual([item["id"] for item in second["items"]], [missing])
        self.assertEqual(second["items"][0]["history_at"], 130)
        self.assertIsNone(second["next_cursor"])
        self.assertEqual([item["id"] for item in page(source="youtube", shorts="1")["items"]], [unknown, short])
        self.assertEqual([item["id"] for item in page(source="local")["items"]], [ID])
        self.assertEqual(len(db("select id from videos")), 1)

        self.request("/api/profiles", {"name": "Autre"})
        self.assertFalse(page(source="youtube")["items"])


class ActivityArchiveTests(unittest.TestCase):
    def test_json_export_counts_distinct_views_and_skips_ads_and_visits(self):
        rows = [
            {"title": "Watched Film", "titleUrl": f"https://youtu.be/{ID}", "time": END},
            {"title": "Vous avez regardé Un titre", "titleUrl": f"https://youtu.be/{ID}",
             "time": "2024-01-02T00:00:00Z"},
            {"title": "Visited Vidéo", "titleUrl": "https://youtu.be/otherVideo1", "time": END},
            {"title": "Watched Ad", "titleUrl": "https://youtu.be/anotherId12", "time": END,
             "details": [{"name": "From Google Ads"}]},
        ]
        data = archive("Takeout/My Activity/YouTube/MyActivity.json", json.dumps(rows))
        found, parsed, _ = archive_events(data, time.time(), 100000)
        self.assertTrue(parsed)
        self.assertEqual(found, {ID: timestamp(END)})

    def test_french_html_export_is_read_without_rendering(self):
        data = archive("Takeout/My Activity/YouTube/MyActivity.html", f"""
          <div class="outer-cell"><div class="content-cell mdl-typography--body-1">
          Vous avez regardé <a href="https://youtu.be/{ID}">Un film</a><br />
          <a href="https://www.youtube.com/@chaine">Chaîne</a><br />
          3 janv. 2024 à 01:00:00 CET</div></div>
        """)
        found, parsed, _ = archive_events(data, time.time(), 100000)
        self.assertTrue(parsed)
        self.assertEqual(found, {ID: timestamp(END)})

    def test_a_modified_encrypted_snapshot_is_rejected(self):
        blob = seal_snapshot({ID: 125}, b"x" * 64)
        self.assertEqual(open_snapshot(blob, b"x" * 64), {ID: 125})
        tampered = blob[:-1] + bytes([blob[-1] ^ 1])
        with self.assertRaises(ValueError):
            open_snapshot(tampered, b"x" * 64)
