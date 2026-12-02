from http.client import HTTPConnection
import json
from unittest.mock import patch
from urllib.parse import urlencode

from fauteuil.catalogue.metadata import add
from fauteuil.catalogue.series import programme_key
from fauteuil.catalogue.taxonomy import youtube_metadata
from fauteuil.media.library import local_youtube_file
from fauteuil.youtube.episode_alerts import episode_alerts
from gateway_fixture import GatewayTestCase


class SeriesTest(GatewayTestCase):
    def test_offline_copies_keep_the_source_series_and_next_prefers_offline(self):
        channel = "UC" + "a" * 22
        add([
            {"id": ident, "title": title, "channel": "Studio du lac",
             "channel_id": channel, "duration": 900, "genre": "Voyages"}
            for ident, title in [
                ("aaaaaaaaaaa", "Carnet du lac ► Ép. 1"),
                ("bbbbbbbbbbb", "Carnet du lac ► Ép. 2"),
                ("ccccccccccc", "Un autre voyage"),
            ]
        ])
        folder = self.personal / "Archives"
        folder.mkdir()
        first, second, film = (folder / name for name in (
            "Copie renommée.mp4", "Carnet du lac ► Ép. 2.mp4", "Un autre voyage.mp4",
        ))
        for file in (first, second, film):
            file.touch()
        metadata = {
            first: {"comment": "https://www.youtube.com/watch?v=aaaaaaaaaaa"},
            second: {"artist": "Studio du lac"},
            film: {"comment": "https://youtu.be/ccccccccccc"},
        }
        def probe(path):
            return {"duration": 900, "tags": metadata[path]}

        with (
            patch("fauteuil.catalogue.views.video_metadata", side_effect=probe),
            patch("fauteuil.media.library.video_metadata", side_effect=probe),
        ):
            indexed = {video["id"]: video for video in self.request("/api/library")}
            a, b, other = ("local:" + str(file) for file in (first, second, film))
            self.assertEqual(indexed[a]["series_id"], indexed["aaaaaaaaaaa"]["series_id"])
            self.assertEqual(indexed[b]["series_id"], indexed[a]["series_id"])
            self.assertEqual(indexed[b]["source_id"], "bbbbbbbbbbb")
            self.assertEqual(local_youtube_file("bbbbbbbbbbb"), second)
            self.assertEqual(self.request("/api/next?" + urlencode({"id": a}))["next"]["id"], b)
            end = self.request("/api/next?" + urlencode({"id": b}))
            self.assertIsNone(end["next"])
            self.assertEqual([video["id"] for video in end["recommendations"]], [other])

    def test_detail_recommendations_have_the_next_episode_and_thematic_alternatives(self):
        add([
            {"id": ident, "title": title, "channel": "Studio du lac", "duration": 900, "genre": genre, "tags": tags}
            for ident, title, genre, tags in [
                ("aaaaaaaaaaa", "Carnet du lac ► Ép. 1", "Travel & Events", ["Randonnée"]),
                ("bbbbbbbbbbb", "Carnet du lac ► Ép. 2", "Voyages", ["Randonnée"]),
                ("ccccccccccc", "Balade en montagne", "", ["randonnee"]),
                ("ddddddddddd", "Tutoriel de mixage", "Musique", []),
            ]
        ])
        result = self.request("/api/next?id=aaaaaaaaaaa&related=1")
        self.assertEqual(result["next"]["id"], "bbbbbbbbbbb")
        self.assertTrue(result["themed"])
        self.assertEqual([item["id"] for item in result["recommendations"]], ["ccccccccccc"])
        self.assertEqual(self.request("/api/next?id=aaaaaaaaaaa")["recommendations"], [])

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

    def test_detects_programmes_seasons_and_numeric_episode_order(self):
        add([
            {"id": "aaaaaaaaaaa", "title": "Japon : le ramen | Voyage en cuisine | ARTE Évasion", "duration": 1500, "channel": "ARTE Évasion", "published_at": "2026-07-11T00:00:00Z"},
            {"id": "bbbbbbbbbbb", "title": "La Turquie : le mulet | VOYAGE EN CUISINE | ARTE Évasion", "duration": 1500, "channel": "ARTE Évasion", "published_at": "20260715"},
            {"id": "ccccccccccc", "title": "WELSH & SHEDAR | S01E10 - Tourte", "duration": 1500, "channel": "Krosmoz"},
            {"id": "ddddddddddd", "title": "Welsh et Shedar - Saison 1 - Épisode 2", "duration": 1500, "channel": "Krosmoz"},
            {"id": "eeeeeeeeeee", "title": "Welsh & Shedar | Bande-annonce", "duration": 250, "channel": "Krosmoz"},
            {"id": "fffffffffff", "title": "Carnet d’atelier #2 - Les gyroscopes", "duration": 1000, "channel": "Mitsu"},
            {"id": "ggggggggggg", "title": "Carnet d’Atelier #10 - La boîte", "duration": 1200, "channel": "Mitsu"},
            {"id": "hhhhhhhhhhh", "title": "Une sortie au hasard", "duration": 600, "channel": "Mitsu"},
            {"id": "iiiiiiiiiii", "title": "Carnet d’atelier #4 - Les roues", "duration": 900, "channel": "Louis"},
        ])
        items = {row["id"]: row for row in self.request("/api/library")}
        arte = items["aaaaaaaaaaa"]
        self.assertEqual(arte["collection"], "Voyage en cuisine")
        self.assertEqual(arte["theme"], "Cuisine")
        self.assertEqual(arte["series_id"], items["bbbbbbbbbbb"]["series_id"])
        self.assertIsNone(arte["season_number"])
        first = items["ddddddddddd"]
        self.assertEqual(programme_key(first["collection"]), programme_key("Welsh & Shedar"))
        self.assertEqual(first["season_number"], 1)
        self.assertEqual(first["episode_number"], 2)
        self.assertEqual(first["series_id"], items["ccccccccccc"]["series_id"])
        self.assertEqual(items["fffffffffff"]["series_id"], items["ggggggggggg"]["series_id"])
        for excluded in ("eeeeeeeeeee", "hhhhhhhhhhh", "iiiiiiiiiii"):
            self.assertNotIn("series_id", items[excluded])
        next_url = "/api/next?id=" + first["id"] + "&series=" + first["series_id"]
        self.assertEqual(self.request(next_url)["next"]["episode_number"], 10)
        next_arte = "/api/next?id=" + arte["id"] + "&series=" + arte["series_id"]
        self.assertEqual(self.request(next_arte)["next"]["id"], "bbbbbbbbbbb")

    def test_playlist_season_keeps_arbitrary_playlists_separate(self):
        from fauteuil.storage.database import connect
        add([
            {"id": "aaaaaaaaaaa", "title": "Le balcon", "duration": 1500, "channel": "Studio Test"},
            {"id": "bbbbbbbbbbb", "title": "La cuisine", "duration": 1500, "channel": "Studio Test"},
            {"id": "ccccccccccc", "title": "Le soir", "duration": 1500, "channel": "Studio Test"},
        ])
        with connect() as connection:
            connection.executemany("insert into youtube_playlists(profile,id,title) values('default',?,?)",
                                   [("seasonPlaylist", "Une maison - Saison 3"), ("favourites", "Mes vidéos")])
            connection.executemany("insert into youtube_playlist_items(profile,playlist,position,video) values('default',?,?,?)",
                                   [("seasonPlaylist", 0, "aaaaaaaaaaa"), ("seasonPlaylist", 1, "bbbbbbbbbbb"),
                                    ("favourites", 0, "aaaaaaaaaaa"), ("favourites", 1, "ccccccccccc")])
        items = {row["id"]: row for row in self.request("/api/library")}
        self.assertEqual(items["aaaaaaaaaaa"]["series_id"], items["bbbbbbbbbbb"]["series_id"])
        self.assertEqual(items["bbbbbbbbbbb"]["season_number"], 3)
        self.assertNotIn("series_id", items["ccccccccccc"])

    def test_merges_official_collaborations_and_detects_repeated_formats(self):
        add([
            {"id": "aaaaaaaaaaa", "title": "WELSH & SHEDAR | Ép. 1 | Tourte", "duration": 1600, "channel": "Krosmoz et Ankama Animations", "channel_id": "partner"},
            {"id": "bbbbbbbbbbb", "title": "Welsh & Shedar | Ép. 4 | Brochettes", "duration": 1600, "channel": "Krosmoz", "channel_id": "publisher"},
            {"id": "ccccccccccc", "title": "Welsh & Shedar : la suite du film DOFUS", "duration": 500, "channel": "Ankama Animations et Krosmoz"},
            {"id": "ddddddddddd", "title": "[Road Trip IJC] On nous a menti sur la Bretagne", "duration": 1000, "channel": "Ici Japon Corp."},
            {"id": "eeeeeeeeeee", "title": "[Road Trip IJC] La saison la plus sous-côté", "duration": 1000, "channel": "Ici Japon Corp."},
            {"id": "fffffffffff", "title": "[Vidéo spéciale] Le Japon à moto", "duration": 1000, "channel": "Ici Japon Corp."},
            {"id": "ggggggggggg", "title": "[Vidéo spéciale] Une nuit en train", "duration": 1000, "channel": "Ici Japon Corp."},
            {"id": "hhhhhhhhhhh", "title": "Survivre 24h à Osaka", "duration": 1000, "channel": "Tev - Ici Japon"},
            {"id": "iiiiiiiiiii", "title": "Survivre 24h à Kyoto", "duration": 1000, "channel": "Tev - Ici Japon"},
            {"id": "jjjjjjjjjjj", "title": "Voyage en train - Épisode 2", "duration": 1000, "channel": "YouTube Studio"},
            {"id": "kkkkkkkkkkk", "title": "Survivre 24h à Nagoya", "duration": 1100, "channel": "Tev - Ici Japon"},
        ])
        items = {row["id"]: row for row in self.request("/api/library")}
        self.assertEqual(items["aaaaaaaaaaa"]["series_id"], items["bbbbbbbbbbb"]["series_id"])
        self.assertEqual(items["ddddddddddd"]["series_id"], items["eeeeeeeeeee"]["series_id"])
        self.assertEqual(items["ddddddddddd"]["collection"], "Road Trip IJC")
        self.assertEqual(items["hhhhhhhhhhh"]["series_id"], items["iiiiiiiiiii"]["series_id"])
        self.assertEqual(items["hhhhhhhhhhh"]["collection"], "Survivre 24h")
        for excluded in ("ccccccccccc", "fffffffffff", "ggggggggggg", "jjjjjjjjjjj"):
            self.assertNotIn("series_id", items[excluded])

    def test_excludes_generic_format_labels_and_unfinished_phrases(self):
        add([
            {"id": "aaaaaaaaaaa", "title": "La colline | Film complet en français", "duration": 2500, "channel": "Studio"},
            {"id": "bbbbbbbbbbb", "title": "La cascade | Film complet en français", "duration": 2500, "channel": "Studio"},
            {"id": "ccccccccccc", "title": "Le passage | Film complet en français", "duration": 2500, "channel": "Studio"},
            {"id": "ddddddddddd", "title": "On décrypte l' | Épisode 1", "duration": 900, "channel": "Studio"},
            {"id": "eeeeeeeeeee", "title": "On décrypte l' | Épisode 2", "duration": 900, "channel": "Studio"},
        ])
        self.assertTrue(all(not item.get("series_id") for item in self.request("/api/library")))

    def test_refresh_backfills_missed_episodes_and_resolves_next_without_series_id(self):
        self.request("/api/series/follow", {"title": "Carnet des mers", "channel": "@StudioTest"})
        uploads = {"channel": "Studio Test", "entries": [
            {"id": ident, "title": f"Carnet des mers | Ep. {number}", "duration": 1000}
            for ident, number in [("eeeeeeeeeee", 5), ("bbbbbbbbbbb", 2), ("aaaaaaaaaaa", 1)]
        ]}
        with patch("fauteuil.youtube.series.recent_uploads", side_effect=[
            dict(uploads, entries=uploads["entries"][:1]), uploads,
        ]):
            self.request("/api/series/check", {})
            (followed,) = self.request("/api/series/check", {"force": True})["items"]
        self.assertEqual(followed["episode"], 5)
        self.assertEqual({row["episode_number"] for row in self.request("/api/library")}, {1, 2, 5})
        following = self.request("/api/next?id=aaaaaaaaaaa")["next"]
        self.assertEqual(following["id"], "bbbbbbbbbbb")
        self.assertIsNone(self.request("/api/next?id=eeeeeeeeeee")["next"])

    def test_detected_series_checks_publisher_without_manual_follow(self):
        channel = "UC" + "a" * 22
        old = [
            {"id": "aaaaaaaaaaa", "title": "Carnet des mers | Ép. 1 | Au port",
             "channel": "Studio des mers", "duration": 900},
            {"id": "bbbbbbbbbbb", "title": "Carnet des mers | Ép. 2 | Marée haute",
             "channel": "Studio des mers", "duration": 900},
        ]
        add(old)
        uploads = {"channel": "Studio des mers", "channel_id": channel, "entries": [
            {"id": "ccccccccccc", "title": "Carnet des mers | Ép. 3 | Au large", "duration": 1000},
            {"id": "ddddddddddd", "title": "Un autre projet | Ép. 3", "duration": 1000},
            {"id": "eeeeeeeeeee", "title": "Carnet des mers | Ép. 4 | Bande annonce", "duration": 210},
        ]}
        with (
            patch("fauteuil.youtube.series_discovery.last_check", {}),
            patch("fauteuil.youtube.series_discovery.channel_for_video", return_value=channel) as source,
            patch("fauteuil.youtube.series_discovery.recent_uploads", return_value=uploads) as fetch,
        ):
            self.assertEqual(self.request("/api/series/check", {"detected": True})["items"], [])
            source.assert_called_once()
            fetch.assert_called_once_with("channel/" + channel)
        items = {item["id"]: item for item in self.request("/api/library")}
        self.assertEqual(set(items), {"aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc"})
        self.assertEqual(items["aaaaaaaaaaa"]["series_id"], items["ccccccccccc"]["series_id"])
        self.assertEqual(self.request("/api/next?id=bbbbbbbbbbb")["next"]["id"], "ccccccccccc")

    def test_followed_series_recognises_season_change_with_restarted_numbering(self):
        self.request("/api/series/follow", {"title": "Carnet des mers", "channel": "@StudioTest"})
        old = {"id": "aaaaaaaaaaa", "title": "Carnet des mers | S01E08 | Au port", "duration": 1000}
        new = {"id": "bbbbbbbbbbb", "title": "Carnet des mers | S02E01 | Au large", "duration": 1000}
        with patch("fauteuil.youtube.series.recent_uploads", side_effect=[
            {"entries": [old]}, {"entries": [new, old]},
        ]):
            self.request("/api/series/check", {})
            (current,) = self.request("/api/series/check", {"force": True})["items"]
        self.assertEqual(current["video"]["id"], new["id"])
        self.assertEqual([item["id"] for item in episode_alerts("default")], [new["id"]])

    def test_follow_alerts_persist_without_duplicates_and_native_read_is_profile_local(self):
        self.request("/api/series/follow", {"title": "Carnet des mers", "channel": "@StudioTest"})
        episodes = [
            {"id": letter * 11, "title": f"Carnet des mers | Ép. {number} | Au port", "duration": 900}
            for number, letter in enumerate("abc", start=1)
        ]
        with patch("fauteuil.youtube.series.recent_uploads", side_effect=[
            {"entries": episodes[:1]}, {"entries": episodes}, {"entries": episodes}
        ]):
            self.request("/api/series/check", {})
            self.assertEqual(episode_alerts("default"), [])
            self.request("/api/series/check", {"force": True})
            self.request("/api/series/check", {"force": True})
        found = episode_alerts("default")
        self.assertEqual([alert["id"] for alert in found], ["ccccccccccc", "bbbbbbbbbbb"])
        self.assertFalse(any(alert["read"] or alert["delivered"] for alert in found))

        self.enterContext(patch.dict("os.environ", {"CINEMA_IMPORT_TOKEN": "fixture-native"}))
        client = HTTPConnection("127.0.0.1", self.server.server_port, timeout=4)
        self.addCleanup(client.close)
        client.request("GET", "/api/series/alerts")
        rejected = client.getresponse()
        self.assertEqual(rejected.status, 403)
        rejected.read()

        def mark(payload):
            client.request("POST", "/api/series/alerts", json.dumps(payload), {
                "X-Cinema-Import": "fixture-native", "Content-Type": "application/json",
            })
            return json.loads(client.getresponse().read())

        summary = mark({"profile": "default", "read": "ccccccccccc", "delivered": ["bbbbbbbbbbb"]})
        self.assertTrue(summary["items"][0]["read"])
        self.assertTrue(summary["items"][1]["delivered"])
        self.assertFalse(summary["items"][1]["read"])
        self.request("/api/profiles", {"name": "Autre"})
        self.assertIn("error", mark({"profile": "default", "read": True}))
        self.assertFalse(episode_alerts("default")[1]["read"])

    def test_recent_detected_series_alerts_for_new_number_but_not_archive_gap(self):
        channel = "UC" + "a" * 22
        sample = [
            {"id": letter * 11, "title": f"Carnet des mers | Ép. {number} | Au port",
             "duration": 900, "channel": "Studio des mers", "channel_id": channel}
            for number, letter in enumerate("abcd", start=1)
        ]
        add([sample[0], sample[2]])
        self.request("/api/watchlist", {"id": sample[0]["id"]})
        # A previous scan sets the watermark. The series can also grow via the feed.
        with patch("fauteuil.youtube.series_discovery.recent_uploads", return_value={"entries": []}), \
                patch("fauteuil.youtube.series_discovery.last_check", {}), \
                patch("fauteuil.youtube.series_discovery.video_list", return_value={"entries": []}):
            self.request("/api/series/check", {"detected": True})
            self.assertEqual(episode_alerts("default"), [])
            add([sample[1], sample[3]])
            self.request("/api/series/check", {"detected": True, "force": True})
        self.assertEqual([alert["id"] for alert in episode_alerts("default")], [sample[3]["id"]])

    def test_unnumbered_series_alerts_only_for_newer_publications(self):
        from fauteuil.youtube.episode_alerts import record_detected_series_alerts

        series = {"series_id": "youtube:studio:journal", "series_label": "Journal des escales",
                  "channel": "Studio des mers", "duration": 900}
        initial = dict(series, id="aaaaaaaaaaa", title="La première escale",
                       published_at="2026-11-18", watchlisted=True)
        archived = dict(series, id="bbbbbbbbbbb", title="Une escale d’archives", published_at="2025-03-19")
        release = dict(series, id="ccccccccccc", title="La nouvelle escale", published_at="2026-12-01")
        record_detected_series_alerts("default", [initial])
        self.assertEqual(episode_alerts("default"), [])
        record_detected_series_alerts("default", [initial, archived, release])
        record_detected_series_alerts("default", [initial, archived, release])
        (alert,) = episode_alerts("default")
        self.assertEqual(alert["id"], release["id"])
        self.assertIsNone(alert["video"]["episode_number"])

    def test_repairs_archive_gaps_and_rejects_cross_channel_matches(self):
        publisher = "UC" + "b" * 22
        other_publisher = "UC" + "c" * 22
        def episode(ident, number, publisher_id=publisher, programme="Traversée boréale"):
            return {
                "id": ident, "title": f"{programme} ► Ép.{number} ► Carnet",
                "channel": "Chaîne de test", "channel_id": publisher_id, "duration": 1200,
            }
        add([episode("aaaaaaaaaaa", 1), episode("ccccccccccc", 3)])
        archive = {"entries": [
            episode("bbbbbbbbbbb", 2), episode("ddddddddddd", 4),
            episode("eeeeeeeeeee", 5, other_publisher),
            episode("ffffffffffF", 5, programme="Traversée australe"),
        ]}
        with (
            patch("fauteuil.youtube.series_discovery.last_check", {}),
            patch("fauteuil.youtube.series_discovery.recent_uploads", return_value={"entries": []}),
            patch("fauteuil.youtube.series_discovery.video_list", return_value=archive) as search,
            patch("fauteuil.youtube.series_discovery.upload_dates",
                  return_value={"aaaaaaaaaaa": "20230101", "bbbbbbbbbbb": "20230102",
                                "ddddddddddd": "20230104"}),
        ):
            self.request("/api/series/check", {"detected": True})
            search.assert_called_once()
        indexed = self.request("/api/library")
        self.assertEqual({item["episode_number"] for item in indexed}, {1, 2, 3, 4})
        self.assertEqual({item["collection"] for item in indexed}, {"Traversée boréale"})
        self.assertEqual(self.request("/api/next?id=aaaaaaaaaaa")["next"]["id"], "bbbbbbbbbbb")

    def test_reissued_programme_keeps_chronologically_distinct_runs(self):
        add([
            {"id": ident, "title": f"Carnet des mers ► Ép. {number} ► {subtitle}",
             "channel": "Studio des mers", "duration": 1000, "published_at": day}
            for ident, number, subtitle, day in [
                ("aaaaaaaaaaa", 1, "Au port", "2021-09-01"),
                ("bbbbbbbbbbb", 2, "En mer", "2021-09-08"),
                ("ccccccccccc", 1, "Sur la côte", "2025-03-01"),
                ("ddddddddddd", 2, "À la marina", "2025-03-08"),
            ]
        ])
        items = {item["id"]: item for item in self.request("/api/library")}
        self.assertEqual(items["aaaaaaaaaaa"]["series_id"], items["bbbbbbbbbbb"]["series_id"])
        self.assertEqual(items["ccccccccccc"]["series_id"], items["ddddddddddd"]["series_id"])
        self.assertNotEqual(items["aaaaaaaaaaa"]["series_id"], items["ccccccccccc"]["series_id"])
        self.assertIsNone(self.request("/api/next?id=bbbbbbbbbbb")["next"])

    def test_archived_episode_from_a_new_run_does_not_fill_an_older_gap(self):
        publisher = "UC" + "a" * 22
        def entry(ident, number, day):
            return {"id": ident, "title": f"Carnet des mers ► Ép. {number}",
                    "channel": "Studio des mers", "channel_id": publisher,
                    "duration": 1000, "published_at": day}
        add([entry("aaaaaaaaaaa", 1, "2021-09-01"), entry("ccccccccccc", 3, "2021-09-15")])
        archive = {"entries": [entry("bbbbbbbbbbb", 2, ""), entry("xxxxxxxxxxx", 2, "")]}
        with (
            patch("fauteuil.youtube.series_discovery.last_check", {}),
            patch("fauteuil.youtube.series_discovery.recent_uploads", return_value={"entries": []}),
            patch("fauteuil.youtube.series_discovery.video_list", return_value=archive),
            patch("fauteuil.youtube.series_discovery.upload_dates",
                  return_value={"bbbbbbbbbbb": "20210908", "xxxxxxxxxxx": "20251120"}),
        ):
            self.request("/api/series/check", {"detected": True})
        self.assertEqual(self.request("/api/next?id=aaaaaaaaaaa")["next"]["id"], "bbbbbbbbbbb")
        self.assertNotIn("xxxxxxxxxxx", {item["id"] for item in self.request("/api/library")})

    def test_recent_episodes_keep_their_series_when_the_subtitle_changes(self):
        channel = "UC" + "a" * 22
        foreign_channel = "UC" + "b" * 22
        def video(ident, title, publisher=channel):
            return {"id": ident, "title": title, "channel": "Studio", "channel_id": publisher,
                    "duration": 1200}

        add([
            video("aaaaaaaaaaa", "Expédition sur les crêtes - Traversée en autonomie ► Ép1"),
            video("bbbbbbbbbbb", "Expédition sur les crêtes - Traversée en autonomie ► Ép2"),
            video("eeeeeeeeeee", "Un soir le long du fleuve - Journal du bord ► Ép1"),
            video("ffffffffffF", "Un soir le long du fleuve - Journal du bord ► Ép2"),
        ])
        uploads = {"entries": [
            video("ccccccccccc", "Expédition sur les crêtes - 80 kilomètres sous la pluie - Ép3"),
            video("ddddddddddd", "Expédition sur les crêtes - Deux sommets dans la journée - Ép4"),
            video("ggggggggggg", "Un soir le long du fleuve - Au dernier phare - Ép3"),
            video("xxxxxxxxxxx", "Expédition sur les crêtes - Première traversée - Ép5"),
            video("yyyyyyyyyyy", "Expédition sur les crêtes - Un autre journal - Ép5", foreign_channel),
            video("zzzzzzzzzzz", "Expédition sur les crêtes - Bande annonce - Ép5"),
        ]}
        dates = {ident: day for ident, day in [
            ("aaaaaaaaaaa", "20261001"), ("eeeeeeeeeee", "20261002"), ("ccccccccccc", "20261009"),
            ("ddddddddddd", "20261016"), ("ggggggggggg", "20261010"), ("xxxxxxxxxxx", "20221101"),
        ]}
        with (
            patch("fauteuil.youtube.series_discovery.last_check", {}),
            patch("fauteuil.youtube.series_discovery.recent_uploads", return_value=uploads),
            patch("fauteuil.youtube.series_discovery.upload_dates", return_value=dates),
        ):
            self.request("/api/series/check", {"detected": True})
        indexed = {item["id"]: item for item in self.request("/api/library")}
        for anchor, candidate in [
            ("aaaaaaaaaaa", "ccccccccccc"), ("aaaaaaaaaaa", "ddddddddddd"),
            ("eeeeeeeeeee", "ggggggggggg"),
        ]:
            self.assertEqual(indexed[anchor]["series_id"], indexed[candidate]["series_id"])
        for rejected in ("xxxxxxxxxxx", "yyyyyyyyyyy", "zzzzzzzzzzz"):
            self.assertNotIn(rejected, indexed)
        self.assertEqual(self.request("/api/next?id=bbbbbbbbbbb")["next"]["id"], "ccccccccccc")
