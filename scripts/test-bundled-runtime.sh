#!/bin/bash
# Validate an existing application with its own tools and a disposable HTTP fixture.
set -Eeuo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="$(cd "$1" && pwd)"
target="${2:-$(uname -m)}"
runtime="$app/Contents/Resources/runtime/$target"
export FAUTEUIL_RUNTIME="$runtime" FAUTEUIL_FIXTURE_FFMPEG="$runtime/bin/ffmpeg"
export PATH="$runtime/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export PYTHONPATH="$app/Contents/Resources" PYTHONDONTWRITEBYTECODE=1 PYTHONUTF8=1
for tool in python3 deno yt-dlp; do "$runtime/bin/$tool" --version; done
for tool in ffmpeg ffprobe; do "$runtime/bin/$tool" -version | sed -n '1p'; done
/usr/bin/arch "-$target" "$runtime/bin/python3" -m unittest discover -s "$root/tests/python" -p 'test_*download*.py'
