from fauteuil.catalogue.metadata import add
from fauteuil.storage.database import db
from gateway_fixture import GatewayTestCase


class PlaybackPreferencesTest(GatewayTestCase):
    def test_playback_settings_are_independent_per_profile(self):
        route = "/api/playback/preferences"
        self.assertEqual(
            self.request(route), {"autoplay": True, "speed": 1.0, "profile": "default"}
        )
        self.assertTrue(self.request(route, {"autoplay": False})["ok"])
        self.assertTrue(self.request(route, {"speed": 1.5})["ok"])
        self.assertFalse(self.request(route, {"speed": 100})["ok"])
        self.assertEqual(
            self.request(route), {"autoplay": False, "speed": 1.5, "profile": "default"}
        )
        other = self.request("/api/profiles", {"name": "Autre"})["id"]
        self.assertFalse(
            self.request(route, {"profile": "default", "autoplay": True})["ok"]
        )
        self.assertEqual(
            self.request(route), {"autoplay": True, "speed": 1.0, "profile": other}
        )

    def test_hiding_a_title_preserves_its_progress_and_is_reversible(self):
        ident = "aaaaaaaaaaa"
        add([{"id": ident, "title": "Vidéo", "duration": 600}])
        db(
            "insert into playback_profile values(?,?,?,?,?,?)",
            ("default", ident, "/fixture.mp4", 120, 600, 1),
            write=True,
        )
        route = "/api/playback/resume"
        self.assertTrue(self.request(route, {"id": ident, "hidden": True})["ok"])
        video = self.request("/api/library")[0]
        self.assertTrue(video["resume_hidden"])
        self.assertEqual(video["progress"]["current"], 120)
        self.assertTrue(self.request(route, {"id": ident, "hidden": False})["ok"])
        self.assertFalse(self.request("/api/library")[0]["resume_hidden"])
        self.assertTrue(self.request(route, {"id": ident, "hidden": True})["ok"])
        db(
            "update playback_profile set updated=9999999999 where id=?",
            (ident,),
            write=True,
        )
        self.assertFalse(self.request("/api/library")[0]["resume_hidden"])
