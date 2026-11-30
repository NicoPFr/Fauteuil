#!/bin/bash
# Build FFmpeg and FFprobe as separate LGPL executables using macOS Secure Transport.
set -Eeuo pipefail
arch="${1:?target architecture}"
destination="${2:?output directory}"
case "$arch" in arm64|x86_64) ;; *) exit 2 ;; esac
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
scratch="$(mktemp -d /tmp/fauteuil-ffmpeg.XXXXXX)"
trap 'rm -rf "$scratch"' EXIT
source_archive="${FAUTEUIL_FFMPEG_SOURCE:-$scratch/ffmpeg.tar.xz}"
if [[ ! -f "$source_archive" ]]; then
  curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 \
    https://ffmpeg.org/releases/ffmpeg-8.1.3.tar.xz -o "$source_archive"
fi
expected=7138d28c96d9d3e3af4ee3d8cad72741f8ffb40da90c1112235dea3ecd3178a3
actual="$(shasum -a 256 "$source_archive")"
[[ "${actual%% *}" == "$expected" ]]
tar -xf "$source_archive" -C "$scratch"
cd "$scratch/ffmpeg-8.1.3"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT="$sdk"
target="-arch $arch -isysroot $sdk -mmacosx-version-min=13.0"
cross=()
if [[ "$arch" != "$(uname -m)" ]]; then cross=(--enable-cross-compile); fi
./configure --cc="$(xcrun --find clang)" --arch="$arch" --target-os=darwin \
  "${cross[@]}" --extra-cflags="$target" --extra-ldflags="$target" \
  --disable-autodetect --enable-securetransport --disable-doc --disable-ffplay \
  --disable-avdevice --disable-x86asm --disable-debug --disable-encoders \
  --enable-encoder=mjpeg,png,aac,h264_videotoolbox > "$scratch/configure.log" ||
  { cat "$scratch/configure.log"; tail -n 65 ffbuild/config.log; exit 1; }
make -j"${FAUTEUIL_BUILD_JOBS:-4}" ffmpeg ffprobe > "$scratch/make.log" 2>&1 ||
  { tail -n 40 "$scratch/make.log"; exit 1; }
for tool in ffmpeg ffprobe; do
  install -m 755 "$tool" "$destination/$tool"
done
cp COPYING.LGPLv2.1 COPYING.LGPLv3 LICENSE.md "$destination/"
printf 'FFmpeg 8.1.3\nSources: https://ffmpeg.org/releases/ffmpeg-8.1.3.tar.xz\nSHA-256: %s\nBuild: scripts/build-bundled-ffmpeg.sh\n' "$expected" > "$destination/FFmpeg-SOURCES.txt"
