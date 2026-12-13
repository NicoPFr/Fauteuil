#!/usr/bin/env bash
set -Eeuo pipefail
if [[ -n "${FAUTEUIL_RUNTIME:-}" ]]; then
  export PATH="$FAUTEUIL_RUNTIME/bin:/usr/bin:/bin:/usr/sbin:/sbin"
else
  export PATH="/Library/Frameworks/Python.framework/Versions/3.13/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
fi
if [[ "${1:-}" == --cinema-check-space ]]; then
  shift
  exec python3 - "$@" <<'PYTHON'
import json
import os
from pathlib import Path
import shutil
import sys

def size(value):
    try:
        return max(0, int(float(value)))
    except (ValueError, OverflowError):
        return 0

destination, total, video, audio, combined_id, video_id, audio_id, bitrate, duration, *alternates = sys.argv[1:]
formats = [(video_id, size(video)), (audio_id, size(audio))] if video_id != '-' and audio_id != '-' else [(combined_id, size(total))]
formats.extend((ident, size(value)) for ident, value in zip(alternates[::2], alternates[1::2]) if ident != '-')
estimated_size = max(size(total), sum(weight for _, weight in formats))
if os.environ.get('YT_CINEMA_TWITCH_FORMAT'):
    estimated_size = max(estimated_size, size(bitrate) * 1000 * size(duration) // 8)
# ffmpeg can need room for the input streams and the merged output at once.
reserve = size(os.environ.get('YT_CINEMA_RESERVE_BYTES', 512 * 1024**2))
required = max(512 * 1024**2, reserve) + 2 * estimated_size
available = shutil.disk_usage(destination).free
if available < required:
    print(f"CINEMA_DISK_REQUIRED {required} {available}", file=sys.stderr)
    sys.exit(1)
Path(destination).parent.joinpath('.cinema-formats.json').write_text(
    json.dumps({'combined': combined_id, 'formats': formats}), encoding='utf-8')
PYTHON
fi
BASE_DIR="${YT_MOVIES_DIR:-${HOME}/Movies/Youtube}"
OUT_DIR="${BASE_DIR}/Movies"
LOG_DIR="${BASE_DIR}/logs"
mkdir -p "$OUT_DIR" "$LOG_DIR"
usage(){ echo "Usage: $(basename "$0") [--fr-subs] [--playlist] [--no-archive] URL [URL ...]"; }
SUBS=0; PLAYLIST=0; NO_ARCHIVE=0; URLS=()
while (($#)); do
  case "$1" in
    --fr-subs) SUBS=1;; --playlist) PLAYLIST=1;; --no-archive) NO_ARCHIVE=1;; -h|--help) usage; exit 0;;
    --) shift; URLS+=("$@"); break;; -* ) echo "Option inconnue: $1" >&2; usage >&2; exit 2;;
    *) URLS+=("$1");;
  esac
  shift
done
((${#URLS[@]})) || { usage >&2; exit 2; }
for tool in yt-dlp ffmpeg python3; do command -v "$tool" >/dev/null || { echo "Dépendance absente: $tool" >&2; exit 127; }; done
stamp="$(date +'%Y%m%d-%H%M%S')-$$"
LOG_FILE="$LOG_DIR/ytmp4-$stamp.log"; TRC_FILE="$LOG_DIR/ytmp4-$stamp.trc"
ln -sf "$LOG_FILE" "$LOG_DIR/latest.log"; ln -sf "$TRC_FILE" "$LOG_DIR/latest.trc"
exec > >(tee -a "$LOG_FILE") 2> >(tee -a "$TRC_FILE" >&2)
echo "Destination : $OUT_DIR"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PAGE_HOOK="${SCRIPT_DIR}/ytmp4-page.py"
if [[ "${YT_CINEMA_STREAM:-0}" == 1 ]]; then
  ((${#URLS[@]} == 1)) || { echo "La lecture progressive attend une seule vidéo." >&2; exit 2; }
  exec python3 "${SCRIPT_DIR}/ytmp4-stream.py" "${URLS[0]}"
fi
FORMAT='bestvideo[vcodec^=avc1]+bestaudio[acodec^=mp4a]/bestvideo[vcodec^=avc1]+bestaudio/best[ext=mp4]/best'
OPTS=(--paths "$OUT_DIR" --newline --concurrent-fragments 8 --format-sort lang --merge-output-format mp4 --remux-video mp4 --embed-metadata --embed-thumbnail --write-thumbnail --convert-thumbnails jpg -o "%(title)s/%(title)s.%(ext)s" --exec "after_move:python3 \"$PAGE_HOOK\" %(filepath)q")
if [[ -n "${YT_CINEMA_TWITCH_FORMAT:-}" ]]; then
  FORMAT="$YT_CINEMA_TWITCH_FORMAT"
  OPTS+=(--ignore-config --no-skip-unavailable-fragments)
fi
if [[ "${YT_CINEMA_PROGRESS:-0}" == 1 ]]; then
  # A fallback from HLS keeps the same alternate audio formats in the direct download.
  if [[ -f "$BASE_DIR/.cinema-audio-formats" ]] && IFS= read -r audio_formats < "$BASE_DIR/.cinema-audio-formats" &&
     [[ "$audio_formats" =~ ^[[:alnum:]_.-]+(\+[[:alnum:]_.-]+)+$ ]]; then
    FORMAT="$audio_formats/$FORMAT"
    OPTS+=(--audio-multistreams --extractor-args 'youtube:lang=fr')
  fi
  OPTS+=(--progress --progress-delta 0.5
    --match-filters 'live_status !=? is_live & live_status !=? is_upcoming & live_status !=? post_live'
    --progress-template 'download:CINEMA_MEDIA %(info.format_id)j %(progress._percent)j %(progress.status)s')
  printf -v cinema_script '%q' "$0"
  printf -v cinema_output '%q' "$OUT_DIR"
  space_check="before_dl:bash $cinema_script --cinema-check-space $cinema_output %(filesize,filesize_approx|0)q %(requested_formats.0.filesize,requested_formats.0.filesize_approx|0)q %(requested_formats.1.filesize,requested_formats.1.filesize_approx|0)q %(format_id|-)q %(requested_formats.0.format_id|-)q %(requested_formats.1.format_id|-)q %(tbr|0)q %(duration|0)q"
  for index in 2 3 4; do
    space_check+=" %(requested_formats.$index.format_id|-)q %(requested_formats.$index.filesize,requested_formats.$index.filesize_approx|0)q"
  done
  OPTS+=(--exec "$space_check")
fi
OPTS+=(--format "$FORMAT")
((NO_ARCHIVE)) || OPTS+=(--download-archive "$LOG_DIR/archive.txt")
((PLAYLIST)) || OPTS+=(--no-playlist)
if ((SUBS)); then
  OPTS+=(--write-subs --sub-langs fr --sub-format vtt)
  # Fauteuil reads the VTT sidecar and its bundled FFmpeg omits the mov_text encoder.
  if [[ "${YT_CINEMA_PROGRESS:-0}" != 1 ]]; then
    OPTS+=(--embed-subs)
  fi
fi
status=0
for url in "${URLS[@]}"; do yt-dlp "${OPTS[@]}" -- "$url" || status=1; done
exit "$status"
