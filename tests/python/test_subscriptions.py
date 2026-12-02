from http.client import HTTPConnection
from io import BytesIO
import json
import time
from unittest.mock import call, patch
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit

from fauteuil.catalogue.metadata import add
from fauteuil import config
from fauteuil.storage.database import db
from fauteuil.youtube import google, subscriptions
from gateway_fixture import GatewayTestCase


class SubscriptionsTest(GatewayTestCase):
    def test_bundled_client_starts_a_fresh_install_and_renews_without_a_local_override(self):
        bundled_id = "distribution.apps.googleusercontent.com"
        desktop = self.data / "google-oauth-desktop.json"
        desktop.write_text(json.dumps({
            "installed": {"client_id": bundled_id, "client_secret": "fixture-desktop"},
        }), encoding="utf-8")
        self.enterContext(patch.object(config, "APP_ROOT", self.data))
        self.enterContext(patch.dict(google.oauth_attempt, {}, clear=True))
        self.enterContext(patch.dict("os.environ", {"CINEMA_IMPORT_TOKEN": "fixture-native"}))
        with patch.object(google, "keychain", return_value=None):
            status = self.request("/api/google/status")
            self.assertTrue(status["configured"])
            self.assertFalse(status["connected"])
            client = HTTPConnection("127.0.0.1", self.server.server_port, timeout=4)
            self.addCleanup(client.close)
            client.request("POST", "/api/google/start", json.dumps({"native": True}), {
                "Content-Type": "application/json", "X-Cinema-Import": "fixture-native",
            })
            response = client.getresponse()
            self.assertEqual(response.status, 200)
            query = parse_qs(urlsplit(json.loads(response.read())["authorization_url"]).query)
            self.assertEqual(query["client_id"], [bundled_id])
            self.assertEqual(query["code_challenge_method"], ["S256"])

        with (
            patch.object(google, "keychain", return_value="fixture-refresh"),
            patch.object(google.urllib.request, "urlopen", return_value=BytesIO(
                b'{"access_token":"fixture-new","expires_in":3600}'
            )) as exchange,
        ):
            self.assertEqual(google.google_access_token(), "fixture-new")
        form = parse_qs(exchange.call_args.args[0].data.decode())
        self.assertEqual(form["client_id"], [bundled_id])
        self.assertEqual(form["client_secret"], ["fixture-desktop"])
        self.assertGreater(float(db("select value from settings where key='google_expiry'")[0]["value"]), time.time())
        self.assertFalse(db("select value from settings where key='google_client_id'"))

    def test_feed_survives_an_outage_and_clears_on_disconnect(self):
        db("insert into settings values('google_access','fixture')", write=True)
        ident = "aaaaaaaaaaa"

        def api(resource, _params, _token):
            responses = {
                "subscriptions": {
                    "items": [
                        {
                            "snippet": {
                                "title": "Chaîne suivie",
                                "resourceId": {"channelId": "chan"},
                            }
                        }
                    ]
                },
                "channels": {
                    "items": [
                        {
                            "id": "chan",
                            "contentDetails": {
                                "relatedPlaylists": {"uploads": "uploads"}
                            },
                        }
                    ]
                },
                "playlistItems": {
                    "items": [
                        {
                            "snippet": {
                                "title": "Vidéo",
                                "resourceId": {"videoId": ident},
                            }
                        }
                    ]
                },
                "videos": {
                    "items": [{"id": ident, "contentDetails": {"duration": "PT10M"},
                               "statistics": {"viewCount": "1872"}}]
                },
            }
            return responses[resource]

        self.enterContext(patch.object(subscriptions, "subscription_cache", None))
        self.enterContext(
            patch.object(google, "google_access_token", return_value="fixture")
        )
        self.enterContext(patch.object(google, "keychain", return_value=True))
        with patch.object(google, "gapi", side_effect=api):
            feed = self.request("/api/google/suggestions")
        self.assertEqual(feed["channels"], [{"id": "chan", "title": "Chaîne suivie"}])
        self.assertEqual([video["id"] for video in feed["items"]], [ident])
        self.assertEqual(feed["items"][0]["view_count"], 1872)

        with patch.object(google, "gapi", side_effect=OSError("offline")):
            saved = self.request("/api/google/suggestions?cached=1")
            self.assertEqual(saved["channels"], feed["channels"])
            result = self.request("/api/google/suggestions?refresh=1")
            self.assertEqual(result["items"], saved["items"])
            self.assertIn("notice", result)

        self.assertTrue(self.request("/api/google/disconnect", {})["ok"])
        self.assertEqual(
            self.request("/api/google/suggestions?cached=1"),
            {"channels": [], "items": []},
        )


    def test_status_distinguishes_missing_configuration_from_missing_authorization(self):
        db("insert into settings values('google_client_id','fixture.apps.googleusercontent.com')", write=True)
        db("insert into settings values('google_access','old-token')", write=True)
        with patch.object(google, "keychain", return_value=None):
            status = self.request("/api/google/status")
        self.assertFalse(status["configured"])
        self.assertFalse(status["connected"])
        self.assertEqual(status["status"], "configuration_required")
        with patch.object(google, "keychain", side_effect=lambda _, name="google-refresh": (
            "fixture-secret" if name == "google-client-secret" else None
        )):
            status = self.request("/api/google/status")
        self.assertTrue(status["configured"])
        self.assertFalse(status["connected"])
        self.assertEqual(status["status"], "reauthorize")

    def test_unauthorized_feed_renews_a_rejected_token_and_retries_once(self):
        from fauteuil.http.routes import google as routes

        unauthorized = HTTPError("https://www.googleapis.com", 401, "unauthorized", {}, BytesIO(b"{}"))
        success = {"items": [], "channels": [], "connected": True}
        with (
            patch.object(google, "google_access_token", side_effect=["old", "new"]) as token,
            patch.object(routes, "subscription_suggestions", side_effect=[unauthorized, success]) as load,
        ):
            self.assertEqual(self.request("/api/google/suggestions"), success)
        self.assertEqual(token.call_args_list, [call(), call(rejected="old")])
        self.assertEqual(load.call_args_list, [call("old", force=False), call("new", force=True)])

    def test_native_authorization_redirects_to_the_app_after_saving_credentials(self):
        from fauteuil.http.routes import google as routes

        db("insert into settings values('google_client_id','fixture.apps.googleusercontent.com')", write=True)
        client = HTTPConnection("127.0.0.1", self.server.server_port, timeout=4)
        self.addCleanup(client.close)

        def post(path, body, native=True):
            headers = {"Content-Type": "application/json"}
            if native:
                headers["X-Cinema-Import"] = "fixture-native"
            client.request("POST", path, json.dumps(body), headers)
            return client.getresponse()

        self.enterContext(patch.dict(routes.oauth_attempt, {}, clear=True))
        self.enterContext(patch.dict("os.environ", {"CINEMA_IMPORT_TOKEN": "fixture-native"}))
        self.enterContext(patch.object(google, "keychain", return_value="fixture"))
        with patch.object(routes.webbrowser, "get") as browser:
            rejected = post("/api/google/start", {"native": True}, native=False)
            self.assertEqual(rejected.status, 403)
            rejected.read()

            response = post("/api/google/start", {"native": True})
            self.assertEqual(response.status, 200)
            authorization = json.loads(response.read())
            browser.assert_not_called()
        state = authorization["state"]
        params = parse_qs(urlsplit(authorization["authorization_url"]).query)
        self.assertEqual(params["state"], [state])
        self.assertEqual(params["code_challenge_method"], ["S256"])

        payload = {"access_token": "fixture-access", "refresh_token": "fixture-refresh"}
        with patch.object(routes.urllib.request, "urlopen", return_value=BytesIO(json.dumps(payload).encode())):
            client.request("GET", "/?" + urlencode({"state": state, "code": "fixture-auth-code"}))
            callback = client.getresponse()
            self.assertEqual(callback.status, 303)
            destination = urlsplit(callback.getheader("Location"))
            self.assertEqual((destination.scheme, destination.netloc), ("fauteuil-auth", "complete"))
            self.assertEqual(parse_qs(destination.query), {"state": [state]})
            self.assertEqual(callback.read(), b"")

        status = self.request("/api/google/status")
        self.assertTrue(status["connected"])
        self.assertEqual(status["status"], "connected")
        self.assertEqual(db("select value from settings where key='google_access'")[0]["value"], "fixture-access")

    def test_imported_history_is_profile_local_replaces_snapshot_and_preserves_playback(self):
        rows = [{"id": ident, "title": ident, "duration": 900} for ident in ("abcdefghijk", "otherVideo1")]
        add(rows)
        db("insert into completed_playback values('default','abcdefghijk',50)", write=True)
        client = HTTPConnection("127.0.0.1", self.server.server_port, timeout=4)
        self.addCleanup(client.close)
        self.enterContext(patch.dict("os.environ", {"CINEMA_IMPORT_TOKEN": "fixture-native"}))
        headers = {"Content-Type": "application/json", "X-Cinema-Import": "fixture-native"}

        def load(videos, native=True):
            body = json.dumps({"profile": "default", "videos": videos})
            client.request("POST", "/api/google/watch-history/import",
                           body, headers if native else {"Content-Type": "application/json"})
            response = client.getresponse()
            payload = response.read()
            return response.status, json.loads(payload) if response.status == 200 else None

        self.assertEqual(load({"abcdefghijk": 120}, native=False)[0], 403)
        self.assertEqual(load({"abcdefghijk": 120, "otherVideo1": 125})[1]["video_count"], 2)
        library = {item["id"]: item for item in self.request("/api/library")}
        self.assertEqual(library["abcdefghijk"]["youtube_watched_at"], 120)
        self.assertEqual(library["abcdefghijk"]["finished_at"], 50)
        self.assertIsNone(library["otherVideo1"]["finished_at"])
        fiche = self.request("/api/details?id=abcdefghijk&preview=1")
        self.assertEqual(fiche["youtube_watched_at"], 120)
        self.assertEqual(fiche["finished_at"], 50)

        self.assertIn("error", load({"invalid": 125})[1])
        self.assertEqual(len(db("select id from youtube_watch_history")), 2)
        self.assertEqual(load({"otherVideo1": 140})[1]["video_count"], 1)
        library = {item["id"]: item for item in self.request("/api/library")}
        self.assertNotIn("youtube_watched_at", library["abcdefghijk"])
        self.assertEqual(library["otherVideo1"]["youtube_watched_at"], 140)
        self.request("/api/profiles", {"name": "Autre"})
        self.assertTrue(all("youtube_watched_at" not in item for item in self.request("/api/library")))
