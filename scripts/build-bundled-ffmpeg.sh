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
version=8.1.4
archive_url="https://ffmpeg.org/releases/ffmpeg-$version.tar.xz"
source_archive="${FAUTEUIL_FFMPEG_SOURCE:-$scratch/ffmpeg.tar.xz}"
if [[ ! -f "$source_archive" ]]; then
  curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 \
    "$archive_url" -o "$source_archive"
fi
expected=8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac
actual="$(shasum -a 256 "$source_archive")"
[[ "${actual%% *}" == "$expected" ]]
tar -xf "$source_archive" -C "$scratch"
cd "$scratch/ffmpeg-$version"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT="$sdk"
target="-arch $arch -isysroot $sdk -mmacosx-version-min=13.0"
configure=(./configure --cc="$(xcrun --find clang)" --arch="$arch" --target-os=darwin
  --extra-cflags="$target" --extra-ldflags="$target"
  --disable-autodetect --enable-securetransport --disable-doc --disable-ffplay
  --disable-avdevice --disable-x86asm --disable-debug --disable-encoders
  --enable-encoder=mjpeg,png,aac,h264_videotoolbox)
if [[ "$arch" != "$(uname -m)" ]]; then configure+=(--enable-cross-compile); fi
"${configure[@]}" > "$scratch/configure.log" ||
  { cat "$scratch/configure.log"; tail -n 65 ffbuild/config.log; exit 1; }
make -j"${FAUTEUIL_BUILD_JOBS:-4}" ffmpeg ffprobe > "$scratch/make.log" 2>&1 ||
  { tail -n 40 "$scratch/make.log"; exit 1; }
for tool in ffmpeg ffprobe; do
  install -m 755 "$tool" "$destination/$tool"
done
cp COPYING.LGPLv2.1 COPYING.LGPLv3 LICENSE.md "$destination/"
printf 'FFmpeg %s\nSources: %s\nSHA-256: %s\nBuild: scripts/build-bundled-ffmpeg.sh\n' \
  "$version" "$archive_url" "$expected" > "$destination/FFmpeg-SOURCES.txt"
