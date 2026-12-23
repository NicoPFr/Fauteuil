from unittest import TestCase

from fauteuil.catalogue.playback import recommendations


class RecommendationTests(TestCase):
    def test_ending_prefers_active_viewing_and_saved_titles(self):
        current = {"id": "current", "local": True, "tags": ["Randonnée"]}
        items = [
            current,
            {"id": "resume", "title": "Zéphyr", "local": True, "finished_at": 50,
             "progress": {"current": 53, "duration": 900, "updated": 100}},
            {"id": "saved", "title": "Yvelines", "local": True, "watchlisted": True},
            {"id": "recent", "title": "Vallée", "local": True, "added_at": 80},
            {"id": "ordinary", "title": "Ancienne archive", "local": True},
            {"id": "hidden", "title": "Château", "local": True, "resume_hidden": True,
             "progress": {"current": 40, "duration": 900, "updated": 109}},
            {"id": "watched", "title": "Aventure à pied", "local": True,
             "finished_at": 101, "tags": current["tags"]},
            {"id": "remote", "title": "Récit de randonnée", "tags": current["tags"]},
        ]
        matches = recommendations(items, current)
        self.assertEqual([item["id"] for item in matches], ["resume", "saved", "recent", "ordinary"])
        self.assertEqual(matches[0]["start"], 53)
