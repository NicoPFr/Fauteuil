from io import BytesIO
from unittest.mock import call, patch
from urllib.error import HTTPError

from fauteuil.storage.database import db
from fauteuil.youtube import google, subscriptions
from gateway_fixture import GatewayTestCase


class SubscriptionsTest(GatewayTestCase):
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
                    "items": [{"id": ident, "contentDetails": {"duration": "PT10M"}}]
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
