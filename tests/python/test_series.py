from unittest.mock import patch

from fauteuil.catalogue.metadata import add
from fauteuil.catalogue.taxonomy import youtube_metadata
from gateway_fixture import GatewayTestCase


class SeriesTest(GatewayTestCase):
    def test_newest_episode_from_channel_and_offline_cache(self):
        form = {
            "title": "Série & Cie",
            "channel": "https://www.youtube.com/@StudioTest",
        }
        registration = self.request("/api/series/follow", form)
        self.assertTrue(registration["ok"])
        self.assertEqual(self.request("/api/series/follow", form), registration)
        uploads = {
            "channel": "Studio Test",
            "entries": [
                {"id": "aaaaaaaaaaa", "title": "Série & Cie | Ep. 4", "duration": 1300},
                {
                    "id": "bbbbbbbbbbb",
                    "title": "Série & Cie | Ep. 5",
                    "duration": 1300,
                    "live_status": "is_upcoming",
                },
                {"id": "ccccccccccc", "title": "Série & Cie | Ep. 6", "duration": 40},
                {
                    "id": "ddddddddddd",
                    "title": "Autre série | Ep. 12",
                    "duration": 1300,
                },
                {
                    "id": "eeeeeeeeeee",
                    "title": "Série & Cie | Bande annonce épisode 7",
                    "duration": 1300,
                },
            ],
        }
        with patch(
            "fauteuil.youtube.series.recent_uploads", return_value=uploads
        ) as source:
            (current,) = self.request("/api/series/check", {})["items"]
            self.assertEqual(current["episode"], 4)
            self.assertEqual(current["video"]["id"], "aaaaaaaaaaa")
            self.assertEqual(current["video"]["tag_labels"], ["Série & Cie"])
            self.assertEqual(self.request("/api/series/check", {})["items"], [current])
            source.assert_called_once_with("@studiotest")
        self.assertEqual(self.request("/api/series/following")["items"], [current])
        self.assertEqual(self.request("/api/library")[0]["id"], "aaaaaaaaaaa")
        self.request("/api/profiles", {"name": "Autre"})
        self.assertEqual(self.request("/api/series/following")["items"], [])

    def test_classification_survives_sparse_refresh(self):
        add(
            [
                {
                    "id": "aaaaaaaaaaa",
                    "title": "Océans",
                    "duration": 3600,
                    **youtube_metadata(
                        category_id=28, tags=["documentaire", "Océan", "océan"]
                    ),
                }
            ]
        )
        add([{"id": "aaaaaaaaaaa", "title": "Océans", "duration": 3600}])
        (video,) = self.request("/api/library")
        self.assertEqual(video["tags"], ["documentaire", "Océan"])
        self.assertEqual(video["topics"], ["Science et technologie", "Documentaires"])
        self.assertIn("Océan", video["tag_labels"])
        self.assertIn("Documentaires", video["tag_labels"])
