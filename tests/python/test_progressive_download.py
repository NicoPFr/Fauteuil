"""Run the actual yt-dlp metadata workflow and FFmpeg, entirely on disposable files."""
import functools
import http.server
import json
import os
from collections import OrderedDict
from pathlib import Path
import shlex
import subprocess
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from fauteuil.downloads import jobs, startup


class QuietServer(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


class ProgressiveDownloadTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.download_support = os.environ.get('FAUTEUIL_DOWNLOAD_SUPPORT')
        if cls.download_support is None:
            helper_dir = tempfile.TemporaryDirectory(prefix='fauteuil-download-support-test-')
            cls.addClassCleanup(helper_dir.cleanup)
            cls.download_support = str(Path(helper_dir.name) / 'fauteuil-download-support')
            repository = Path(__file__).resolve().parents[2]
            subprocess.run([
                os.environ.get('FAUTEUIL_FIXTURE_GO', 'go'), '-C', str(repository), 'build',
                '-mod=readonly', '-o', cls.download_support, './cmd/fauteuil-download-support',
            ], check=True)

    def test_seek_starts_after_slowest_audio_rendition_has_headroom(self):
        ident = "abcdefghijk"
        with tempfile.TemporaryDirectory() as directory:
            stage = Path(directory)
            folder = stage / "stream"
            folder.mkdir()
            (stage / ".cinema-stream.json").write_text(json.dumps({
                "duration": 20, "path": str(stage / "film.mp4"), "audio_tracks": 2,
            }))
            (folder / "index.m3u8").touch()
            for rendition, segments in (("video", 4), ("a0", 4), ("a1", 3)):
                (folder / f"rendition_{rendition}.m3u8").write_text("#EXTINF:2.0,\n" * segments)
            def wait(_timeout):
                if event.wait.call_count == 2:
                    (folder / "rendition_a1.m3u8").write_text("#EXTINF:2.0,\n" * 4)
                self.assertLessEqual(event.wait.call_count, 2)
                return False
            event = Mock(**{"is_set.return_value": False, "wait.side_effect": wait})
            state = SimpleNamespace(lock=threading.Lock(), closing=threading.Event(), active={ident: stage},
                                    playback={ident: {"event": event}})
            with (patch.object(jobs, "registry", state), patch.object(jobs, "local_source_file", return_value=None),
                  patch.object(jobs, "managed_downloads", return_value=iter(()))):
                source = jobs.progressive_source(ident, start=5.5)
            self.assertTrue(source["progressive"])
            self.assertEqual(event.wait.call_count, 2)

    def test_fiche_and_playback_share_one_extraction_without_disclosing_stream_urls(self):
        ident = "abcdefghijk"
        raw = json.dumps({
            "id": ident, "title": "Une vidéo", "duration": 1800,
            "requested_formats": [{"url": "https://example.com/signed-stream"}],
        }).encode()
        result = subprocess.CompletedProcess([], 0, raw, b"")
        with (
            tempfile.TemporaryDirectory() as directory,
            patch.object(startup, "cache", OrderedDict()),
            patch.object(startup.subprocess, "run", return_value=result) as extract,
        ):
            stage = Path(directory)
            startup.warm(ident)
            self.assertEqual(startup.prepared_details(ident), {"id": ident, "title": "Une vidéo", "duration": 1800})
            self.assertEqual(list(stage.iterdir()), [])
            startup.write_prepared_info(ident, stage)
            self.assertEqual((stage / ".cinema-startup.json").read_bytes(), raw)
            extract.assert_called_once()

    def test_downloader_keeps_vtt_sidecar_for_bundled_playback(self):
        script = Path(__file__).resolve().parents[2] / "ytmp4.sh"
        with tempfile.TemporaryDirectory(prefix="fauteuil-sidecar-") as temporary:
            root = Path(temporary)
            tools = root / "bin"
            tools.mkdir()
            # Record yt-dlp's actual arguments without downloading anything.
            for name, content in {
                "yt-dlp": '#!/bin/sh\nprintf "%s\\n" "$@"\n',
                "ffmpeg": "#!/bin/sh\nexit 0\n",
            }.items():
                tool = tools / name
                tool.write_text(content)
                tool.chmod(0o700)
            environment = dict(os.environ, FAUTEUIL_RUNTIME=str(root), FAUTEUIL_DOWNLOAD_SUPPORT=self.download_support,
                               YT_MOVIES_DIR=str(root / "media"), YT_CINEMA_STREAM="0")
            command = ["bash", str(script), "--no-archive", "--fr-subs",
                       "https://www.youtube.com/watch?v=abcdefghijk"]
            for app_download in ("0", "1"):
                result = subprocess.check_output(
                    command, env=dict(environment, YT_CINEMA_PROGRESS=app_download), text=True,
                ).splitlines()
                self.assertIn("--write-subs", result)
                self.assertIn("vtt", result)
                self.assertEqual(shlex.split(result[result.index('--exec') + 1]),
                                 [f'after_move:{self.download_support}', 'page', '%(filepath)q'])
                self.assertEqual("--embed-subs" in result, app_download == "0")
            (root / "media" / ".cinema-audio-formats").write_text("137+140-ja+140-fr\n")
            result = subprocess.check_output(
                command, env=dict(environment, YT_CINEMA_PROGRESS="1"), text=True,
            ).splitlines()
            self.assertIn("--audio-multistreams", result)
            self.assertTrue(result[result.index("--format") + 1].startswith("137+140-ja+140-fr/"))

    def test_real_extractor_destination_and_complete_media(self):
        helper = Path(__file__).resolve().parents[2] / 'ytmp4-stream.py'
        with tempfile.TemporaryDirectory(prefix='fauteuil-progressive-') as temporary:
            root = Path(temporary).resolve()
            stage = root / 'job'
            stage.mkdir()
            source = root / 'fixture.mp4'
            subprocess.run([
                os.environ.get('FAUTEUIL_FIXTURE_FFMPEG', 'ffmpeg'), '-nostdin', '-hide_banner', '-loglevel', 'error',
                '-f', 'lavfi', '-i', 'color=size=160x90:rate=12',
                '-f', 'lavfi', '-i', 'sine=sample_rate=48000', '-t', '4',
                '-c:v', 'libx264', '-preset', 'ultrafast', '-g', '24',
                '-c:a', 'aac', '-movflags', '+faststart', str(source)
            ], check=True)
            original = source.read_bytes()
            handler = functools.partial(QuietServer, directory=str(root))
            server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), handler)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)
            url = f'http://127.0.0.1:{server.server_port}/fixture.mp4'
            (root / 'fixture.vtt').write_text('WEBVTT\n\n00:00:00.000 --> 00:00:03.000\nBonjour\n')
            metadata = root / 'metadata.json'
            description = 'Premier paragraphe.\n\n' + 'Un récit de voyage à vélo. ' * 35 + 'Fin.'
            metadata.write_text(json.dumps({
                'id': 'fixture', 'title': 'Film : français / essai', 'duration': 4,
                'channel': 'Studio du lac', 'upload_date': '20261001',
                'description': description,
                'extractor': 'generic', 'extractor_key': 'Generic', 'webpage_url': url,
                'subtitles': {'fr': [{'url': url.replace('.mp4', '.vtt'), 'ext': 'vtt'}]},
                'formats': [{'format_id': 'mp4', 'url': url, 'ext': 'mp4',
                             'vcodec': 'avc1', 'acodec': 'mp4a', 'filesize': source.stat().st_size}]
            }))
            namespace = {'__file__': str(helper), '__name__': 'isolated_test'}
            exec(compile(helper.read_text(), str(helper), 'exec'), namespace)
            actual_run = subprocess.run

            def local_extraction(command, *args, **kwargs):
                # Substitute only YouTube extraction. The real yt-dlp executable still
                # selects formats, sanitizes paths and emits its current JSON schema.
                if command[0] == 'yt-dlp' and '--load-info-json' not in command:
                    command = command[:-2] + ['--load-info-json', str(metadata)]
                return actual_run(command, *args, **kwargs)

            with patch('subprocess.run', side_effect=local_extraction), \
                 patch('sys.argv', [str(helper), url]), \
                 patch.dict(os.environ, {'YT_MOVIES_DIR': str(stage), 'YT_CINEMA_RESERVE_BYTES': '0',
                                         'FAUTEUIL_DOWNLOAD_SUPPORT': self.download_support}):
                self.assertEqual(namespace['main'](), 0)
            state = json.loads((stage / '.cinema-stream.json').read_text())
            output = Path(state['path'])
            self.assertTrue(output.is_relative_to(stage / 'Movies'))
            self.assertTrue(output.is_file())
            self.assertTrue(output.with_suffix('.fr.vtt').is_file())
            self.assertTrue(state['complete'])
            playlist = (stage / 'stream/index.m3u8').read_text()
            self.assertIn('#EXT-X-ENDLIST', playlist)
            probe = json.loads(subprocess.check_output([
                'ffprobe', '-v', 'error', '-show_entries', 'format=duration:stream=codec_name:format_tags=artist,comment,date,description',
                '-of', 'json', str(output)
            ]))
            self.assertAlmostEqual(float(probe['format']['duration']), 4, delta=.2)
            self.assertEqual(probe['format']['tags']['artist'], 'Studio du lac')
            self.assertEqual(probe['format']['tags']['comment'], url)
            self.assertEqual(probe['format']['tags']['date'], '20261001')
            self.assertEqual(probe['format']['tags']['description'], description)
            self.assertEqual({s['codec_name'] for s in probe['streams']}, {'h264', 'aac'})
            self.assertEqual(source.read_bytes(), original)

            # YouTube's high quality formats normally have separate video/audio URLs.
            video = root / 'video.mp4'
            audio = root / 'audio.m4a'
            subprocess.run(['ffmpeg', '-nostdin', '-hide_banner', '-loglevel', 'error',
                            '-i', str(source), '-map', '0:v', '-c', 'copy', str(video)], check=True)
            subprocess.run(['ffmpeg', '-nostdin', '-hide_banner', '-loglevel', 'error',
                            '-i', str(source), '-map', '0:a', '-c', 'copy', str(audio)], check=True)
            info = json.loads(metadata.read_text())
            info['formats'] = [
                {'format_id': '137', 'url': url.replace('fixture.mp4', 'video.mp4'),
                 'ext': 'mp4', 'vcodec': 'avc1', 'acodec': 'none', 'available_at': 105},
                {'format_id': '140-ja', 'url': url.replace('fixture.mp4', 'audio.m4a'),
                 'ext': 'm4a', 'vcodec': 'none', 'acodec': 'mp4a', 'language': 'ja',
                 'language_preference': 10, 'available_at': 108},
                {'format_id': '140-fr', 'url': url.replace('fixture.mp4', 'audio.m4a'),
                 'ext': 'm4a', 'vcodec': 'none', 'acodec': 'mp4a', 'language': 'fr'},
                {'format_id': '140-en', 'url': url.replace('fixture.mp4', 'audio.m4a'),
                 'ext': 'm4a', 'vcodec': 'none', 'acodec': 'mp4a', 'language': 'en',
                 'format_note': 'English auto-dubbed', 'available_at': 110},
            ]
            metadata.write_text(json.dumps(info))
            separate = root / 'separate'
            separate.mkdir()
            sleep = Mock()
            warmed = local_extraction(namespace['extraction_command'](url), capture_output=True, text=True)
            self.assertEqual(warmed.returncode, 0)
            (separate / '.cinema-startup.json').write_text(warmed.stdout)
            with patch('subprocess.run', wraps=actual_run) as subprocess_run, \
                 patch('sys.argv', [str(helper), url]), \
                 patch.dict(namespace, {'sleep': sleep, 'time': lambda: 100}), \
                 patch.dict(os.environ, {'YT_MOVIES_DIR': str(separate), 'YT_CINEMA_RESERVE_BYTES': '0',
                                         'FAUTEUIL_DOWNLOAD_SUPPORT': self.download_support}):
                self.assertEqual(namespace['main'](), 0)
            sleep.assert_called_once_with(8)
            self.assertFalse((separate / '.cinema-startup.json').exists())
            self.assertFalse(any('--dump-single-json' in call.args[0] for call in subprocess_run.call_args_list))
            state = json.loads((separate / '.cinema-stream.json').read_text())
            self.assertEqual(state['audio_tracks'], 2)
            master = (separate / 'stream/index.m3u8').read_text()
            self.assertIn('DEFAULT=YES,LANGUAGE="ja"', master)
            self.assertIn('DEFAULT=NO,LANGUAGE="fr"', master)
            self.assertNotIn('LANGUAGE="en"', master)
            self.assertTrue((separate / 'stream/init_a1.mp4').is_file())
            self.assertEqual((separate / '.cinema-audio-formats').read_text().strip(), '137+140-ja+140-fr')
            output = Path(state['path'])
            self.assertTrue(output.is_relative_to(separate / 'Movies'))
            probe = json.loads(subprocess.check_output([
                'ffprobe', '-v', 'error',
                '-show_entries', 'format=duration:stream=codec_name:stream_tags=language:stream_disposition=default',
                '-of', 'json', str(output)
            ]))
            self.assertEqual({s['codec_name'] for s in probe['streams']}, {'h264', 'aac'})
            audible = [s for s in probe['streams'] if s['codec_name'] == 'aac']
            self.assertEqual([s['tags']['language'] for s in audible], ['jpn', 'fra'])
            self.assertEqual([s['disposition']['default'] for s in audible], [1, 0])
            self.assertAlmostEqual(float(probe['format']['duration']), 4, delta=.2)


if __name__ == '__main__':
    unittest.main()
