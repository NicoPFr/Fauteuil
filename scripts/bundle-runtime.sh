#!/bin/bash
# Stage verified upstream tools at build time inside the application bundle.
set -euo pipefail
umask 077
destination="${1:?Missing runtime directory}"
parent="$(dirname "$destination")"
mkdir -p "$parent"
stage="$(mktemp -d "$parent/.runtime.XXXXXX")"
cleanup() {
  if [[ -d "$stage/previous" && ! -e "$destination" ]]; then
    /bin/mv "$stage/previous" "$destination" || return
  fi
  /bin/rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
case "${2:-$(/usr/bin/uname -m)}" in
  arm64)
    python_arch=aarch64
    python_hash=7a2384641584ab9984221fcb0fc9265df465922af71be71410529e2a9c3f0540
    deno_hash=9f0bf660393da2eaff044cdc7444cb08c73f235849b61d224d825a194ce7c98e
    ;;
  x86_64)
    python_arch=x86_64
    python_hash=d27d59a722db9f69926eb6d9564071247221f45a04da920ea7f3001c97e32f9b
    deno_hash=4b2f5edd2639b7470f034238b321d7002d8dfb4726d8558f52c17afac370eb2c
    ;;
  *) echo 'Architecture macOS non prise en charge.' >&2; exit 1 ;;
esac
fetch() {
  local label="$1" url="$2" checksum="$3" output="$4" actual
  echo "Téléchargement et vérification de ${label}…"
  /usr/bin/curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --connect-timeout 15 --max-time 240 --retry 2 --max-filesize 80000000 --output "$output" "$url"
  actual="$(/usr/bin/shasum -a 256 "$output")"
  if [[ "${actual%% *}" != "$checksum" ]]; then
    echo "L’empreinte de $label est incorrecte." >&2
    exit 1
  fi
}
mkdir -p "$stage/tools/bin"
fetch Python "https://github.com/astral-sh/python-build-standalone/releases/download/20261110/cpython-3.13.18%2B20261110-${python_arch}-apple-darwin-install_only_stripped.tar.gz" "$python_hash" "$stage/python.tar.gz"
fetch Deno "https://github.com/denoland/deno/releases/download/v2.9.8/deno-${python_arch}-apple-darwin.zip" "$deno_hash" "$stage/deno.zip"
fetch yt-dlp 'https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.23/yt-dlp' 'e8665ed64d6b9172773e812f891fb707a0cb1ee8d9ef4fc1acb00cabee4c5256' "$stage/tools/bin/yt-dlp"
/usr/bin/tar -xzf "$stage/python.tar.gz" -C "$stage/tools"
/usr/bin/unzip -q "$stage/deno.zip" deno -d "$stage/tools/bin"
/bin/ln -s ../python/bin/python3 "$stage/tools/bin/python3"
engine="${FAUTEUIL_FFMPEG_BUILD:-}"
if [[ -z "$engine" ]]; then
  engine="$stage/ffmpeg"
  bash "$(dirname "$0")/build-bundled-ffmpeg.sh" "${2:-$(/usr/bin/uname -m)}" "$engine"
fi
/bin/cp "$engine/"{ffmpeg,ffprobe} "$stage/tools/bin/"
/bin/cp "$engine/"{COPYING.LGPLv2.1,COPYING.LGPLv3,LICENSE.md,FFmpeg-SOURCES.txt} "$stage/tools/"
/bin/chmod +x "$stage/tools/bin/"{deno,ffmpeg,ffprobe,yt-dlp}
# The Unix yt-dlp archive uses the matching Python from this same bundle.
runtime_path="$stage/tools/bin:/usr/bin:/bin:/usr/sbin:/sbin"
for tool in python3 deno yt-dlp; do
  PATH="$runtime_path" "$stage/tools/bin/$tool" --version >/dev/null
done
for tool in ffmpeg ffprobe; do
  "$stage/tools/bin/$tool" -version >/dev/null
done
if ! "$stage/tools/bin/ffmpeg" -hide_banner -protocols | /usr/bin/grep -x '  https' >/dev/null; then
  echo 'FFmpeg ne prend pas en charge HTTPS.' >&2
  exit 1
fi
if [[ -e "$destination" ]]; then
  /bin/mv "$destination" "$stage/previous"
fi
if ! /bin/mv "$stage/tools" "$destination"; then
  if [[ -d "$stage/previous" ]]; then /bin/mv "$stage/previous" "$destination"; fi
  exit 1
fi
echo "Runtime embarqué pour ${2:-$(/usr/bin/uname -m)}."
