#!/bin/bash
# Walks a debug build through every screen with a throwaway library. Usage: Tools/snap.sh <folder for pictures>
set -e; cd "$(dirname "$0")/.."; OUT="${1:?folder}"; mkdir -p "$OUT"; FX="${VV_FIXTURES:-$PWD/.build/fixtures}"; [ -d "$FX" ] || Tools/make-fixtures.sh "$FX"
swift build --product VideoVault 2>&1 | grep -E 'error:' || true
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
VIDEOVAULT_TEST_DIR="$T" VIDEOVAULT_SHOTS="$OUT" VV_FIXTURES="$FX" "$(swift build --show-bin-path)/VideoVault" 2>&1 | grep -vE 'CoreData|objc|^$'
