#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
scratch="$(mktemp -d /tmp/fauteuil-native-test.XXXXXX)"
scratch="$(cd "$scratch" && pwd -P)"
gateway=""
cleanup() {
  if [[ -n "$gateway" ]]; then kill "$gateway" 2>/dev/null || true; wait "$gateway" 2>/dev/null || true; fi
  rm -rf -- "$scratch"
}
trap cleanup EXIT
export CINEMA_MOVIES_DIR="$scratch/Films" CINEMA_DATA_DIR="$scratch/Data"
export CINEMA_IMPORT_TOKEN=native-integration FAUTEUIL_RUNTIME="$scratch/Resources/runtime/$(uname -m)"
if [[ -n "${FAUTEUIL_TEST_FFMPEG_DIR:-}" ]]; then
  media_bin="$(cd "$FAUTEUIL_TEST_FFMPEG_DIR" && pwd -P)"
  ffmpeg_bin="$media_bin/ffmpeg"
  ffprobe_bin="$media_bin/ffprobe"
else
  ffmpeg_bin="$(command -v ffmpeg)"
  ffprobe_bin="$(command -v ffprobe)"
fi
[[ -x "$ffmpeg_bin" && -x "$ffprobe_bin" ]]
mkdir -p "$FAUTEUIL_RUNTIME/bin"
ln -s "$ffmpeg_bin" "$FAUTEUIL_RUNTIME/bin/ffmpeg"
ln -s "$ffprobe_bin" "$FAUTEUIL_RUNTIME/bin/ffprobe"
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
# Make the completed copy available to the same recovery route as a real download.
"$ffmpeg_bin" -nostdin -loglevel error -i "$stream/rendition_video.m3u8" -i "$stream/rendition_a0.m3u8" \
  -i "$stream/rendition_a1.m3u8" -map 0:v -map 1:a -map 2:a -c copy \
  -metadata:s:a:0 language=jpn -metadata:s:a:1 language=fra "$stream/../fixture.mp4"
go build -trimpath -o "$scratch/native-fixture" ./tests/macos/fixture
"$scratch/native-fixture" "$scratch/port" &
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
swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" \
  app/macos/{CatalogueAPI,CatalogueModel,CatalogueView,Playback,PlaybackIntro,SettingsView,Subtitles,CinemaStyle,ProjectionDesign,FeaturedView,ShelfView,LibraryBrowser,PlayerControls,SeriesExperience,SeriesBrowseView,SubscriptionsView,AppDeployment,AppUpdates,GoogleAuthorization,GoogleConnectionView,YouTubeHistoryView,HistoryJournal,SeasonCalendar,SeasonEmblem,SeasonalAppIcon,SeasonalScene,EpisodeAlerts,RankedShelf,OrangeTVView,OrangeCapture}.swift \
  tests/macos/NativeSmoke.swift -o "$test_app/MacOS/native-smoke"
codesign --force --sign - "$scratch/NativeSmoke.app"
"$test_app/MacOS/native-smoke" "http://127.0.0.1:$(cat "$scratch/port")" "$CINEMA_IMPORT_TOKEN" "$@"
