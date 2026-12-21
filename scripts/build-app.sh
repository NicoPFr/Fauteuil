#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="${1:-native}"
case "$ARCH" in
  native) targets=("$(uname -m)") ;;
  universal) targets=(arm64 x86_64) ;;
  arm64|x86_64) targets=("$ARCH") ;;
  *) echo 'Usage: scripts/build-app.sh [native|universal|arm64|x86_64] [destination.app]' >&2; exit 2 ;;
esac
command -v swiftc >/dev/null || { echo 'Install Xcode Command Line Tools first: xcode-select --install' >&2; exit 1; }
command -v go >/dev/null || { echo 'Install Go to build the Fauteuil download helper.' >&2; exit 1; }
if [[ "${FAUTEUIL_REQUIRE_GOOGLE_CLIENT:-0}" == 1 && -z "${FAUTEUIL_GOOGLE_OAUTH_FILE:-}" ]]; then
  echo 'A public build with one-click Google sign-in requires the production Desktop OAuth client.' >&2
  exit 1
fi
DESTINATION="${2:-$ROOT/build/Fauteuil.app}"
PARENT="$(dirname -- "$DESTINATION")"
mkdir -p "$PARENT"
PARENT="$(cd -- "$PARENT" && pwd)"
DESTINATION="$PARENT/$(basename -- "$DESTINATION")"
WORK="$(mktemp -d "$PARENT/.fauteuil-build.XXXXXX")"
APP="$WORK/Fauteuil.app"
PREVIOUS="$WORK/previous.app"
cleanup() {
  if [[ -e "$PREVIOUS" && ! -e "$DESTINATION" ]]; then
    mv "$PREVIOUS" "$DESTINATION" || return
  fi
  find "$WORK" -depth -delete
}
trap cleanup EXIT
RESOURCES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$RESOURCES/downloader"
NATIVE_LIBRARY="$APP/Contents/Frameworks/FauteuilMediaScan.dylib"
DOWNLOAD_SUPPORT="$RESOURCES/downloader/fauteuil-download-support"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
NATIVE_FLAGS=(-isysroot "$SDK" -mmacosx-version-min=13.0 -O2 -Wall -Wextra -fvisibility=hidden -dynamiclib)
SWIFT_SOURCES=("$ROOT"/app/macos/{Cinema,CatalogueAPI,CatalogueModel,CatalogueView,Playback,PlaybackIntro,SettingsView,Subtitles,CinemaStyle,ProjectionDesign,FeaturedView,ShelfView,LibraryBrowser,PlayerControls,SeriesExperience,SeriesBrowseView,SubscriptionsView,AppDeployment,AppUpdates,GoogleAuthorization,GoogleConnectionView,YouTubeHistoryView,HistoryJournal,SeasonCalendar,SeasonEmblem,SeasonalAppIcon,SeasonalScene,EpisodeAlerts,RankedShelf,OrangeTVView,OrangeCapture}.swift)
for target in "${targets[@]}"; do
  swiftc -parse-as-library -O -sdk "$SDK" -target "$target-apple-macos13.0" -framework AppKit -framework SwiftUI -framework AVKit "${SWIFT_SOURCES[@]}" -o "$WORK/Cinema-$target"
  clang -arch "$target" "${NATIVE_FLAGS[@]}" "$ROOT/app/native/media_scan.c" -o "$WORK/MediaScan-$target.dylib"
  go_arch="$target"
  if [[ "$target" == x86_64 ]]; then go_arch=amd64; fi
  GOOS=darwin GOARCH="$go_arch" CGO_ENABLED=0 go -C "$ROOT" build -mod=readonly -trimpath \
    -ldflags '-s -w' -o "$WORK/DownloadSupport-$target" ./cmd/fauteuil-download-support
done
if [[ "$ARCH" == universal ]]; then
  lipo -create "$WORK/Cinema-arm64" "$WORK/Cinema-x86_64" -output "$APP/Contents/MacOS/Cinema"
  lipo -create "$WORK/MediaScan-arm64.dylib" "$WORK/MediaScan-x86_64.dylib" -output "$NATIVE_LIBRARY"
  lipo -create "$WORK/DownloadSupport-arm64" "$WORK/DownloadSupport-x86_64" -output "$DOWNLOAD_SUPPORT"
else
  cp "$WORK/Cinema-${targets[0]}" "$APP/Contents/MacOS/Cinema"
  cp "$WORK/MediaScan-${targets[0]}.dylib" "$NATIVE_LIBRARY"
  cp "$WORK/DownloadSupport-${targets[0]}" "$DOWNLOAD_SUPPORT"
fi
cp "$ROOT/app/macos/Info.plist" "$APP/Contents/Info.plist"
if [[ -n "${FAUTEUIL_GOOGLE_OAUTH_FILE:-}" ]]; then
  go -C "$ROOT" run -mod=readonly ./cmd/fauteuil-build copy-oauth \
    "$FAUTEUIL_GOOGLE_OAUTH_FILE" "$RESOURCES/google-oauth-desktop.json"
fi
if [[ "${FAUTEUIL_BUNDLE_RUNTIME:-0}" == 1 ]]; then
  /usr/libexec/PlistBuddy -c 'Add :FauteuilBundledRuntime bool true' "$APP/Contents/Info.plist"
  mkdir -p "$RESOURCES/runtime"
  for target in "${targets[@]}"; do
    runtime="$RESOURCES/runtime/$target"
    if [[ -n "${FAUTEUIL_RUNTIME_BUILD_DIR:-}" ]]; then
      ditto "$FAUTEUIL_RUNTIME_BUILD_DIR/$target" "$runtime"
    else
      bash "$ROOT/scripts/bundle-runtime.sh" "$runtime" "$target"
    fi
    while IFS= read -r -d '' file; do
      if [[ "$(/usr/bin/file -b "$file")" == *Mach-O* ]]; then
        codesign --force --sign - "$file" 2>/dev/null
      fi
    done < <(find "$runtime/python" "$runtime/bin" -type f \( -perm -100 -o -name '*.so' -o -name '*.dylib' \) -print0)
  done
fi
cp "$ROOT/ytmp4.sh" "$ROOT/ytmp4-stream.py" "$RESOURCES/downloader/"
(
  cd "$ROOT/app"
  while IFS= read -r -d '' source; do
    mkdir -p "$RESOURCES/$(dirname "$source")"
    cp "$source" "$RESOURCES/$source"
  done < <(find fauteuil -type f -name '*.py' -print0)
)
cp "$ROOT/branding/Fauteuil.icns" "$RESOURCES/Fauteuil.icns"
cp "$ROOT/branding/foyer-fauteuil.jpg" "$RESOURCES/foyer-fauteuil.jpg"
cp "$ROOT/branding/salle-fauteuil.jpg" "$RESOURCES/salle-fauteuil.jpg"
cp "$ROOT/branding/velours-projection.jpg" "$RESOURCES/velours-projection.jpg"
cp "$ROOT/branding/rideau-fauteuil.jpg" "$RESOURCES/rideau-fauteuil.jpg"
cp "$ROOT"/branding/ouverture-fauteuil.{jpg,mp4} "$RESOURCES/"
mkdir -p "$RESOURCES/seasons" "$RESOURCES/seasonal-icons"
for scene in hiver printemps paques ete musique automne halloween noel reveillon; do
  cp "$ROOT/branding/seasons/$scene.jpg" "$ROOT/branding/seasons/$scene.m4a" "$RESOURCES/seasons/"
  cp "$ROOT/branding/seasonal-icons/$scene.webp" "$RESOURCES/seasonal-icons/"
done
chmod +x "$APP/Contents/MacOS/Cinema" "$RESOURCES/downloader/ytmp4.sh"
(
  cd "$RESOURCES"
  for target in "${targets[@]}"; do
    if [[ "${FAUTEUIL_BUNDLE_RUNTIME:-0}" == 1 ]]; then
      interpreter="$RESOURCES/runtime/$target/bin/python3"
      [[ -x "$interpreter" ]]
    else
      [[ "$target" == "$(uname -m)" ]] || continue
      interpreter="$(command -v python3)"
    fi
    # Use the target architecture for the native SQLite catalogue scanner.
    env -u PYTHONPATH /usr/bin/arch "-$target" "$interpreter" -B -c 'import fauteuil.__main__; import fauteuil.downloads.worker; from fauteuil.media.native_scan import _scanner; assert _scanner is not None'
  done
)
codesign --force --sign - "$NATIVE_LIBRARY"
codesign --force --sign - "$DOWNLOAD_SUPPORT"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
if [[ -e "$DESTINATION" ]]; then
  mv "$DESTINATION" "$PREVIOUS"
fi
mv "$APP" "$DESTINATION"
echo "Built $DESTINATION ($ARCH, macOS 13+)"
