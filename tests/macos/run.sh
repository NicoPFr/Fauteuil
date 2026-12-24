#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
scratch="$(mktemp -d /tmp/fauteuil-native-test.XXXXXX)"
gateway=""
cleanup() {
  if [[ -n "$gateway" ]]; then kill "$gateway" 2>/dev/null || true; wait "$gateway" 2>/dev/null || true; fi
  rm -rf -- "$scratch"
}
trap cleanup EXIT
export CINEMA_NATIVE_UI=1 CINEMA_MOVIES_DIR="$scratch/Films" CINEMA_DATA_DIR="$scratch/Data"
export CINEMA_IMPORT_TOKEN=native-integration PYTHONDONTWRITEBYTECODE=1
if [[ -n "${FAUTEUIL_TEST_FFMPEG_DIR:-}" ]]; then
  media_bin="$(cd "$FAUTEUIL_TEST_FFMPEG_DIR" && pwd -P)"
  ffmpeg_bin="$media_bin/ffmpeg"
  ffprobe_bin="$media_bin/ffprobe"
else
  ffmpeg_bin="$(command -v ffmpeg)"
  ffprobe_bin="$(command -v ffprobe)"
fi
[[ -x "$ffmpeg_bin" && -x "$ffprobe_bin" ]]
export FAUTEUIL_RUNTIME="$(cd "$(dirname "$ffmpeg_bin")/.." && pwd -P)"
season="$CINEMA_MOVIES_DIR/Série + Démo/Saison 1"
mkdir -p "$season"
cp tests/macos/media/local.mp4 "$season/Épisode 1.mp4"
cp tests/macos/media/local.mp4 "$season/Épisode 2.mp4"
cp tests/macos/media/local.mp4 "$CINEMA_MOVIES_DIR/Un autre film.mp4"
printf 'WEBVTT\n\n00:00:05.000 --> 00:00:20.000\nSous-titre de test.\n' > "$season/Épisode 1.fr.vtt"
stream="$CINEMA_DATA_DIR/À regarder/0123456789abcdef/stream"
mkdir -p "$stream"
"$ffmpeg_bin" -nostdin -loglevel error -i tests/macos/media/two-audio-tracks.mp4 \
  -map 0:v:0 -map 0:a:0 -map 0:a:1 -c copy \
  -f hls -hls_time 2 -hls_playlist_type event -hls_segment_type fmp4 -hls_flags temp_file \
  -hls_fmp4_init_filename init_%v.mp4 -hls_segment_filename "$stream/segment_%v_%06d.m4s" \
  -var_stream_map 'v:0,agroup:sound,name:video a:0,agroup:sound,language:jpn,default:yes,name:a0 a:1,agroup:sound,language:fra,default:no,name:a1' \
  -master_pl_name index.m3u8 "$stream/rendition_%v.m3u8"
# Serve a muxed HLS example in a spare allowlisted playlist slot.
"$ffmpeg_bin" -nostdin -loglevel error -i tests/macos/media/two-audio-tracks.mp4 \
  -map 0:v:0 -map 0:a:0 -c copy \
  -f hls -hls_time 2 -hls_playlist_type event -hls_segment_type fmp4 -hls_flags temp_file \
  -hls_fmp4_init_filename init.mp4 -hls_segment_filename "$stream/segment%06d.m4s" "$stream/rendition_a3.m3u8"
# Make the completed copy available to the same recovery route as a real download.
"$ffmpeg_bin" -nostdin -loglevel error -i "$stream/rendition_video.m3u8" -i "$stream/rendition_a0.m3u8" \
  -i "$stream/rendition_a1.m3u8" -map 0:v -map 1:a -map 2:a -c copy \
  -metadata:s:a:0 language=jpn -metadata:s:a:1 language=fra \
  -disposition:a:0 default -disposition:a:1 0 "$stream/../fixture.mp4"
printf 'WEBVTT\n\n00:00:00.000 --> 00:00:25.000\nSous-titre du fichier terminé.\n' > "$stream/../fixture.fr.vtt"
PYTHONPATH="${FAUTEUIL_TEST_PYTHONPATH:-app}" "${FAUTEUIL_TEST_PYTHON:-python3}" - "$scratch/port" <<'PY' &
import json
import sys
import threading
import time
from pathlib import Path

from fauteuil import config
from fauteuil.http.server import GatewayHandler, GatewayServer
from fauteuil.media.index import playback_source
from fauteuil.storage.database import connect, initialize

opening_sources = {7: threading.Event(), 8: threading.Event()}

def play(handler, data):
    if data.get("ready_only") and data.get("id") != "readyVideo1":
        return handler.send_json(None)
    if (data.get("id") == "abcdefghijk" and data.get("wait_for_file")) or (
        data.get("id") == "readyVideo1" and data.get("ready_only")
    ):
        return handler.send_json(playback_source(config.DOWNLOAD_ROOT / "0123456789abcdef" / "fixture.mp4", temporary=True))
    # Keep the source pending until the client has observed or cancelled the clip.
    gate = opening_sources.get(data.get("start"))
    if gate is not None and not gate.wait(30):
        return handler.send_json({"error": "Source de test restée en attente."})
    return handler.start_playback_or_download("/api/play", data)

def release_opening_source(handler, data):
    opening_sources[data["start"]].set()
    return handler.send_json({"ok": True})

def search(handler, url):
    replay = {"id": "twitch:123456", "title": "Replay de test", "duration": 120,
              "description": "Un replay de démonstration.", "channel": "Twitch", "thumbnail": ""}
    with connect() as db:
        db.execute("insert or ignore into twitch_replays values(?,?)", (replay["id"], json.dumps(replay)))
    return handler.search(url)

GatewayHandler.POST_ROUTES["/api/play"] = play
GatewayHandler.POST_ROUTES["/api/native-smoke/continue"] = release_opening_source
GatewayHandler.GET_ROUTES["/api/search"] = search
config.configure_tools()
initialize()
with connect() as db:
    db.execute("insert into temporary_downloads(id,path,created) values(?,?,?)",
               ("abcdefghijk", str(config.DOWNLOAD_ROOT / "0123456789abcdef" / "fixture.mp4"), time.time()))
with GatewayServer(("127.0.0.1", 0)) as server:
    Path(sys.argv[1]).write_text(str(server.server_port))
    server.serve_forever()
PY
gateway=$!
for ((attempt = 0; attempt < 100; attempt++)); do
  [[ -s "$scratch/port" ]] && break
  kill -0 "$gateway"
  sleep 0.1
done
[[ -s "$scratch/port" ]]
test_app="$scratch/NativeSmoke.app/Contents"
mkdir -p "$test_app/MacOS" "$test_app/Resources"
cp app/macos/Info.plist "$test_app/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier io.github.nicopfr.fauteuil.native-smoke' "$test_app/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable native-smoke' "$test_app/Info.plist"
cp branding/ouverture-fauteuil.{jpg,mp4} "$test_app/Resources/"
ditto branding/seasonal-icons "$test_app/Resources/seasonal-icons"
echo "Compiling the native playback tests for $(uname -m)"
swiftc -parse-as-library -whole-module-optimization -num-threads 4 \
  -target "$(uname -m)-apple-macos13.0" \
  app/macos/{CatalogueAPI,CatalogueModel,CatalogueView,Playback,PlaybackIntro,SettingsView,Subtitles,CinemaStyle,ProjectionDesign,FeaturedView,ShelfView,LibraryBrowser,PlayerControls,SeriesExperience,SeriesBrowseView,SubscriptionsView,AppDeployment,AppUpdates,GoogleAuthorization,GoogleConnectionView,YouTubeHistoryView,HistoryJournal,SeasonCalendar,SeasonEmblem,SeasonalAppIcon,SeasonalScene,EpisodeAlerts,RankedShelf,OrangeTVView,OrangeCapture}.swift \
  tests/macos/NativeSmoke.swift -o "$test_app/MacOS/native-smoke"
codesign --force --sign - "$scratch/NativeSmoke.app"
echo "Running the native playback tests"
"$test_app/MacOS/native-smoke" "http://127.0.0.1:$(cat "$scratch/port")" "$CINEMA_IMPORT_TOKEN" "$@"
