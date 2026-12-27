#!/bin/bash
# A simulated iPhone or iPad pairs with a throwaway library, opens it locked, and plays: Tools/sim-phone.sh <file,file>
# PH picks the device; an Apple Vision Pro pairs by typing the code. STAY=1 leaves it all running for trying by hand, until the file .build/sim-phone/stop appears.
cd "$(dirname "$0")/.."; ROOT=$PWD; PH="${PH:-iPhone 17 Pro}"; PORT="${PORT:-8798}"; O=".build/sim-phone${TAG:+-$TAG}"; rm -rf "$O"; mkdir -p "$O"; T=$(mktemp -d)
APP=VideoVaultPhone; SDK=iphonesimulator; ID=com.smanke.VideoVault.phone; case "$PH" in *Vision*) APP=VideoVaultVision; SDK=xrsimulator; ID=com.smanke.VideoVault.vision;; esac
xcrun simctl boot "$PH" 2>/dev/null; xcrun simctl bootstatus "$PH" >/dev/null
xcrun simctl install "$PH" .build/dd-$APP/Build/Products/Debug-$SDK/VideoVault.app
# Something has to keep watching, or a simulated Vision Pro forgets that Optic ID is set up.
xcrun simctl spawn "$PH" notifyutil -w com.apple.BiometricKit.enrollmentChanged >/dev/null 2>&1 & W=$!; sleep 1
xcrun simctl spawn "$PH" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1; xcrun simctl spawn "$PH" notifyutil -p com.apple.BiometricKit.enrollmentChanged
face() { for k in pearl fingerTouch oyster; do xcrun simctl spawn "$PH" notifyutil -p com.apple.BiometricKit_Sim.$k.match; done; }
B="$(swift build --show-bin-path)/VideoVault"; [ -n "$NOSIGN" ] || codesign -f -s "$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -1)" -i com.smanke.VideoVault.test "$B" 2>/dev/null
VV_FIXTURES=x VIDEOVAULT_TEST_DIR="$T/mac" VIDEOVAULT_TEST_PORT=$PORT VIDEOVAULT_SHOTS="$O" VV_SERVE="$1" VV_PLACE="$T/disk" VV_LOCK=1 "$B" > "$O/mac.log" 2>&1 & MAC=$!
trap 'kill $MAC $P1 $NP $W 2>/dev/null; rm -rf "$T"' EXIT
wait_for() { for _ in $(seq 1 ${3:-60}); do grep -q "$1" "$2" 2>/dev/null && return 0; sleep 0.5; done; echo "NO $1"; tail -3 "$2"; return 1; }
run() { kill $P1 2>/dev/null; xcrun simctl launch --console --terminate-running-process "$PH" $ID > "$O/$1.log" 2>&1 & P1=$!; }
shot() { xcrun simctl io "$PH" screenshot "$O/$1.png" >/dev/null 2>&1; }
wait_for "SERVE CODE" "$O/mac.log" 120 || exit 1; C=$(sed -n 's/^SERVE CODE //p' "$O/mac.log")
[ $APP = VideoVaultVision ] && { export SIMCTL_CHILD_VV_PORT=$PORT; C=; TY=$(sed -n 's/^SERVE TYPED //p' "$O/mac.log"); }
SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_SCAN="$C" SIMCTL_CHILD_VV_TYPED="$TY" SIMCTL_CHILD_VV_AUTO=1 run pair; wait_for "VV PAIRED" "$O/pair.log" || exit 1; sleep 1
for s in ${SCREENS:-browse list detail settings}; do
  SIMCTL_CHILD_VV_PLAY=$s run $s; sleep 3; [ $s = browse ] && shot locked; for _ in 1 2 3 4 5 6 7 8; do face; grep -q "VV LIBRARY" "$O/$s.log" && break; sleep 1; done; wait_for "VV LIBRARY" "$O/$s.log" 10; sleep 2.5; shot $s
done
[ -n "$STAY" ] && { echo READY; while [ ! -e "$O/stop" ]; do sleep 1; done; exit 0; }
# NET="<kbps> <round trip ms> [from-to]" plays over a slow connection, cut off for a while if given
[ -n "$NET" ] && { python3 Tools/slow-net.py $((PORT+100)) $PORT $NET > "$O/net.log" 2>&1 & NP=$!; export SIMCTL_CHILD_VV_PORT=$((PORT+100)) SIMCTL_CHILD_VV_AWAY=1; }
SIMCTL_CHILD_VV_PLAY=${PLAY:-1} run play; sleep 3; for _ in 1 2 3 4 5 6 7 8; do face; grep -q "VV LIBRARY" "$O/play.log" && break; sleep 1; done; wait_for "VV START" "$O/play.log" 40; sleep 1; shot play; wait_for "VV DONE\|VV FAILED" "$O/play.log" 90; grep -h '^VV' "$O/play.log"; grep SERVE "$O/mac.log" | grep -v CODE | tail -2
