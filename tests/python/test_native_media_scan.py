import tempfile
import unittest
from pathlib import Path

from fauteuil.media.library import LOCAL_VIDEO_SUFFIXES
from fauteuil.media.native_scan import media_files


class NativeMediaScanTests(unittest.TestCase):
    def test_scan_does_not_follow_aliases_or_treat_folders_as_movies(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            nested = root / "Dossier.mp4"
            nested.mkdir()
            movie = nested / "Épisode\n01.MP4"
            movie.touch()
            (nested / ".mp4").touch()
            (nested / "Notes.txt").touch()
            (root / "Alias.mov").symlink_to(movie)
            (root / "Annexe").symlink_to(nested, target_is_directory=True)
            self.assertEqual(list(media_files(root, LOCAL_VIDEO_SUFFIXES)), [movie])
            self.assertEqual(list(media_files(root / "missing", LOCAL_VIDEO_SUFFIXES)), [])
