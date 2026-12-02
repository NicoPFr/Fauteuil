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
season="$CINEMA_MOVIES_DIR/Série + Démo/Saison 1"
mkdir -p "$season"
ffmpeg -nostdin -loglevel error -f lavfi -i color=red:s=160x90:r=12 -t 45 -c:v libx264 \
  -pix_fmt yuv420p -movflags +faststart "$season/Épisode 1.mp4"
cp "$season/Épisode 1.mp4" "$season/Épisode 2.mp4"
cp "$season/Épisode 1.mp4" "$CINEMA_MOVIES_DIR/Un autre film.mp4"
printf 'WEBVTT\n\n00:00:05.000 --> 00:00:20.000\nSous-titre de test.\n' > "$season/Épisode 1.fr.vtt"
PYTHONPATH=app python3 - "$scratch/port" <<'PY' &
import sys
from pathlib import Path

from fauteuil import config
from fauteuil.http.server import GatewayServer
from fauteuil.storage.database import initialize

config.configure_tools()
initialize()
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
swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" \
  app/macos/{CatalogueAPI,CatalogueModel,CatalogueView,Playback,SettingsView,Subtitles,CinemaStyle,FeaturedView,ShelfView,LibraryBrowser,PlayerControls,SeriesExperience,SeriesBrowseView,SubscriptionsView,GoogleAuthorization,GoogleConnectionView,YouTubeHistoryView,HistoryJournal,SeasonCalendar,SeasonEmblem,SeasonalScene,EpisodeAlerts,RankedShelf}.swift \
  tests/macos/NativeSmoke.swift -o "$scratch/native-smoke"
"$scratch/native-smoke" "http://127.0.0.1:$(cat "$scratch/port")" "$CINEMA_IMPORT_TOKEN"
