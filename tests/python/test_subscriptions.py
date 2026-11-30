from unittest.mock import patch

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
