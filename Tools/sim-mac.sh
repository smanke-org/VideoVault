#!/bin/bash
# One Mac copy holds a throwaway library, another pairs with it, opens it, plays and locks. Usage: Tools/sim-mac.sh <video>[,<video>…] <folder for pictures>
cd "$(dirname "$0")/.."; T=$(mktemp -d); O="${2:?folder}"; mkdir -p "$O" "$T/client"; PORT=8797; swift build --product VideoVault 2>&1 | grep error:; B="$(swift build --show-bin-path)/VideoVault"
codesign -f -s "$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -1)" -i com.smanke.VideoVault.test "$B" 2>/dev/null
VV_FIXTURES=x VIDEOVAULT_TEST_DIR="$T/mac" VIDEOVAULT_TEST_PORT=$PORT VIDEOVAULT_SHOTS="$O" VV_SERVE="$1" VV_COVER="$COVER" VV_PLACE="$T/disk" "$B" > "$O/host.log" 2>&1 & H=$!
trap 'kill $H $C $K 2>/dev/null; rm -rf "$T"' EXIT
for _ in $(seq 1 120); do grep -q "SERVE TYPED" "$O/host.log" && break; sleep 0.5; done; CODE=$(sed -n 's/^SERVE TYPED //p' "$O/host.log" | tail -1); [ -n "$CODE" ] || { echo "NO CODE"; tail -3 "$O/host.log"; exit 1; }
VV_CLIENT=1 VV_FIXTURES=x VIDEOVAULT_SHOTS="$O" VIDEOVAULT_TEST_DIR="$T/client" VV_TYPED="$CODE" VV_ADDRESS="127.0.0.1:$PORT" VV_PLAY=1 "$B" > "$O/client.log" 2>&1 & C=$!
( sleep 75; kill $C ) & K=$!; wait $C; grep -aE "^VV|^CLIENT" "$O/client.log"
VV_CLIENT=1 VV_FIXTURES=x VIDEOVAULT_SHOTS="$O" VIDEOVAULT_TEST_DIR="$T/none" "$B" >/dev/null 2>&1 & C=$!; sleep 6; kill $C 2>/dev/null; ls "$O"
