#!/bin/bash
# Builds and signs VideoVault.app, with the media libraries inside so it runs on a Mac without Homebrew.
set -euo pipefail
cd "$(dirname "$0")"; ROOT="$PWD"; APP="$ROOT/.build/app/VideoVault.app"; ARGS=(-c release)
[ -d .build/ffmpeg/lib ] || { echo "Run Tools/build-ffmpeg.sh first." >&2; exit 1; }
BIN="$(swift build "${ARGS[@]}" --show-bin-path)"; rm -f "$BIN/VideoVault" "$BIN/VideoVaultReader"; swift build "${ARGS[@]}" --product VideoVaultReader; swift build "${ARGS[@]}" --product VideoVault
if otool -L "$BIN/VideoVault" | grep -qE 'libav(format|codec|util)|libswscale'; then echo "The app itself must not contain the video code; only the sandboxed reader may." >&2; exit 1; fi
[ -x "$BIN/VideoVault" ] && [ -x "$BIN/VideoVaultReader" ] || { echo "The build made no app." >&2; exit 1; }
IDENTITY="${1:-$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application.*)"$/\1/p' | head -1)}"
[ -n "$IDENTITY" ] || { echo "No Developer ID identity in the keychain." >&2; exit 1; }
rm -rf "$APP"; mkdir -p "$APP/Contents/"{MacOS,Resources,Frameworks}
cp "$BIN/VideoVault" "$BIN/VideoVaultReader" "$APP/Contents/MacOS/"; cp Resources/Info.plist "$APP/Contents/"; cp Resources/AppIcon.icns Resources/Licenses.txt "$APP/Contents/Resources/"

# Copy every Homebrew library the app needs, and what those need, and point each at its neighbors.
FW="$APP/Contents/Frameworks"
deps() { otool -L "$1" | awk 'NR>1{print $1}' | grep -E '^(/opt/homebrew|@rpath|@loader_path)' | grep -v libswift || true; }
real() { case "$1" in /*) echo "$1";; *) for d in "$ROOT/.build/ffmpeg/lib" "$(dirname "$2")" /opt/homebrew/lib; do [ -e "$d/$(basename "$1")" ] && { echo "$d/$(basename "$1")"; return; }; done;; esac; }
walk() { local d s n; for d in $(deps "$1"); do s="$(real "$d" "$2")"; [ -n "$s" ] || { echo "Can't find $d" >&2; exit 1; }; n="$(basename "$d")"
  if [ ! -e "$FW/$n" ]; then cp -L "$s" "$FW/$n"; chmod u+w "$FW/$n"; walk "$FW/$n" "$(realpath "$s")"; install_name_tool -id "@rpath/$n" "$FW/$n" 2>/dev/null; fi
  install_name_tool -change "$d" "@rpath/$n" "$1" 2>/dev/null; done; }
for x in VideoVault VideoVaultReader; do
walk "$APP/Contents/MacOS/$x" "$BIN/$x"
for r in $(otool -l "$APP/Contents/MacOS/$x" | awk '/LC_RPATH/{f=1} f&&/ path /{print $2;f=0}' | grep -v '^/usr/lib/swift'); do install_name_tool -delete_rpath "$r" "$APP/Contents/MacOS/$x" 2>/dev/null || true; done
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/$x"; done
if for f in "$APP/Contents/MacOS/"* "$FW"/*; do otool -L "$f" | tail -n +2; done | grep -q /opt/homebrew; then echo "The app still depends on Homebrew." >&2; exit 1; fi
if ls "$FW" | grep -qE 'x264|x265|postproc' || strings "$FW"/libavcodec.*.dylib | grep -q -- --enable-gpl; then echo "GPL code got into the app." >&2; exit 1; fi

STAMP=--timestamp; [ -n "${NO_TIMESTAMP:-}" ] && STAMP=--timestamp=none
for f in "$FW"/*; do codesign --force --options runtime $STAMP --sign "$IDENTITY" "$f" 2>/dev/null; done
codesign --force --options runtime $STAMP --identifier com.smanke.VideoVault.reader --sign "$IDENTITY" "$APP/Contents/MacOS/VideoVaultReader"
codesign --force --options runtime $STAMP --entitlements Resources/VideoVault.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"; echo "Built $APP ($(ls "$FW" | wc -l | tr -d ' ') libraries)"
