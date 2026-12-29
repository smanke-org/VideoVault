#!/bin/bash
# A simulated Apple Vision Pro is added by a paired iPad nearby, without a code, found over the network as real ones are: Tools/sim-near.sh <file>
cd "$(dirname "$0")/.."; O=.build/sim-near; rm -rf $O; mkdir -p $O; T=$(mktemp -d); PORT=8795; P=com.smanke.VideoVault; PAD="${PAD:-iPad Pro 13-inch (M5)}"; VP="${VP:-Apple Vision Pro}"
for d in "$PAD" "$VP"; do xcrun simctl boot "$d" 2>/dev/null; done; for d in "$PAD" "$VP"; do xcrun simctl bootstatus "$d" >/dev/null; done; D=Build/Products/Debug
xcrun simctl install "$PAD" .build/dd-VideoVaultPhone/$D-iphonesimulator/VideoVault.app; xcrun simctl install "$VP" .build/dd-VideoVaultVision/$D-xrsimulator/VideoVault.app
xcrun simctl spawn "$VP" notifyutil -w com.apple.BiometricKit.enrollmentChanged >/dev/null 2>&1 & PIDS=$!; sleep 1
for d in "$PAD" "$VP"; do xcrun simctl spawn "$d" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1; xcrun simctl spawn "$d" notifyutil -p com.apple.BiometricKit.enrollmentChanged; done
face() { for k in pearl oyster; do xcrun simctl spawn "$1" notifyutil -p com.apple.BiometricKit_Sim.$k.match; done; }
shot() { xcrun simctl io "$1" screenshot "$O/$2.png" >/dev/null 2>&1; }
wait_for() { for _ in $(seq 1 ${3:-60}); do grep -aq "$1" $O/$2.log 2>/dev/null && return 0; [ -n "$4" ] && face "$4"; sleep 0.5; done; echo "NO $1 in $2"; tail -3 $O/$2.log; shot "$PAD" failed-pad; shot "$VP" failed-vision; exit 1; }
app() { xcrun simctl launch --console --terminate-running-process "$1" $P.$2 > $O/$3.log 2>&1 & PIDS="$PIDS $!"; }
trap 'kill $MAC $PIDS 2>/dev/null; rm -rf "$T"' EXIT
B="$(swift build --show-bin-path)/VideoVault"; codesign -f -s "$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -1)" -i $P.test "$B" 2>/dev/null
VV_FIXTURES=x VIDEOVAULT_TEST_DIR="$T/mac" VIDEOVAULT_TEST_PORT=$PORT VIDEOVAULT_SHOTS="$O" VV_SERVE="$1" VV_PLACE="$T/disk" "$B" > $O/mac.log 2>&1 & MAC=$!
wait_for "SERVE CODE" mac 120; SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_SCAN="$(sed -n 's/^SERVE CODE //p' $O/mac.log)" SIMCTL_CHILD_VV_AUTO=1 app "$PAD" phone pair; wait_for "VV PAIRED" pair
app "$PAD" phone pad; wait_for "VV LIBRARY" pad 60 "$PAD"; sleep 1   # opened the usual way; nothing answers by itself
SIMCTL_CHILD_VV_RESET=1 app "$VP" vision vision; wait_for "VV NEAR" vision; wait_for "VV FOUND" pad; sleep 2; shot "$PAD" 1-pad-asks; shot "$VP" 1-vision-waits
[ -n "$STAY" ] && { echo READY; while [ ! -e "$O/stop" ]; do sleep 1; done; exit 0; }
SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_AUTO=1 app "$VP" vision vision2; wait_for "VV NEAR" vision2; SIMCTL_CHILD_VV_AUTO=1 SIMCTL_CHILD_VV_NEAR=1 app "$PAD" phone pad2; wait_for "VV NUMBER" pad2; wait_for "VV NUMBER" vision2; sleep 0.7; shot "$VP" 2-vision-number
[ "$(sed -n 's/^VV NUMBER //p' $O/pad2.log | head -1 | tr -d '\r')" = "$(sed -n 's/^VV NUMBER //p' $O/vision2.log | head -1 | tr -d '\r')" ] && echo "SAME NUMBER"
wait_for "VV ADDED near" pad2 60 "$PAD"; wait_for "VV PAIRED near" vision2; echo PAIRED; SIMCTL_CHILD_VV_PLAY=browse app "$VP" vision vision3; wait_for "VV LIBRARY" vision3 60 "$VP"; echo "OPEN"; grep -a devices $O/mac.log | tail -1 | cut -c1-60
