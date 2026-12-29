#!/bin/bash
# New devices show a code, a paired iPhone scans it: Tools/sim-scan.sh <file>
# An iPad, an Apple TV and another Mac copy join a throwaway library. Each code is read back from a picture of the screen, as a camera would.
cd "$(dirname "$0")/.."; O=.build/sim-scan; rm -rf $O; mkdir -p $O; T=$(mktemp -d); PORT=8796; P=com.smanke.VideoVault
PH="${PH:-iPhone 17 Pro}"; PAD="${PAD:-iPad Pro 13-inch (M5)}"; TV="${TV:-Apple TV 4K (3rd generation)}"
for d in "$PH" "$PAD" "$TV"; do xcrun simctl boot "$d" 2>/dev/null; done; for d in "$PH" "$PAD" "$TV"; do xcrun simctl bootstatus "$d" >/dev/null; done
D=Build/Products/Debug; for d in "$PH" "$PAD"; do xcrun simctl install "$d" .build/dd-VideoVaultPhone/$D-iphonesimulator/VideoVault.app; done
xcrun simctl install "$TV" .build/dd-VideoVaultTV/$D-appletvsimulator/VideoVault.app; swiftc -O Tools/readcode.swift -o $O/readcode 2>/dev/null
for d in "$PH" "$PAD"; do xcrun simctl spawn "$d" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1; xcrun simctl spawn "$d" notifyutil -p com.apple.BiometricKit.enrollmentChanged; done
face() { xcrun simctl spawn "$1" notifyutil -p com.apple.BiometricKit_Sim.pearl.match; }
wait_for() { for _ in $(seq 1 ${3:-60}); do grep -aq "$1" $O/$2.log 2>/dev/null && return 0; [ -n "$4" ] && face "$4"; sleep 0.5; done; echo "NO $1 in $2"; tail -3 $O/$2.log; return 1; }
app() { xcrun simctl launch --console --terminate-running-process "$1" $P.$2 > $O/$3.log 2>&1 & PIDS="$PIDS $!"; }
trap 'kill $MAC $PIDS 2>/dev/null; rm -rf "$T"' EXIT
B="$(swift build --show-bin-path)/VideoVault"; codesign -f -s "$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -1)" -i $P.test "$B" 2>/dev/null
VV_FIXTURES=x VIDEOVAULT_TEST_DIR="$T/mac" VIDEOVAULT_TEST_PORT=$PORT VIDEOVAULT_SHOTS="$O" VV_SERVE="$1" VV_PLACE="$T/disk" "$B" > $O/mac.log 2>&1 & MAC=$!
wait_for "SERVE CODE" mac 120 || exit 1; SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_SCAN="$(sed -n 's/^SERVE CODE //p' $O/mac.log)" SIMCTL_CHILD_VV_AUTO=1 app "$PH" phone phone; wait_for "VV PAIRED" phone || exit 1
export SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_PLAY=browse   # the iPad and the Mac hear from the iPhone, the Apple TV looks for the Mac
SIMCTL_CHILD_VV_TOLD=1 app "$PAD" phone pad; SIMCTL_CHILD_VV_HOST=$PORT app "$TV" phone tv
VV_CLIENT=1 VV_FIXTURES=x VIDEOVAULT_SHOTS="$O" VIDEOVAULT_TEST_DIR="$T/client" VV_TOLD=1 VV_JOIN=1 "$B" > $O/client.log 2>&1 & PIDS="$PIDS $!"
unset SIMCTL_CHILD_VV_RESET SIMCTL_CHILD_VV_PLAY
n=0; for d in pad tv client; do
  wait_for "VV CODE" $d || continue; sleep 2; case $d in pad) S=$PAD;; tv) S=$TV;; client) S=;; esac
  if [ -n "$S" ]; then xcrun simctl io "$S" screenshot $O/$d.png >/dev/null 2>&1; else for _ in $(seq 1 20); do [ -s $O/30-client-pair.png ] && break; sleep 0.5; done; cp $O/30-client-pair.png $O/client.png; fi
  C=$($O/readcode $O/$d.png | head -1); [ "$C" = "$(sed -n 's/^VV CODE //p' $O/$d.log | tail -1 | tr -d '\r')" ] && [ -n "$C" ] || { echo "$d: CODE NOT READABLE (${#C})"; continue; }
  SIMCTL_CHILD_VV_SCAN="$C" SIMCTL_CHILD_VV_AUTO=1 app "$PH" phone scan-$d; wait_for "VV ADDED" scan-$d 40 "$PH" && wait_for "VV PAIRED" $d 60 && echo "$d: PAIRED ($(sed -n 's/^VV ADDED //p' scan 2>/dev/null $O/scan-$d.log | tr -d '\r'))" && n=$((n+1))
  if [ $d = tv ]; then wait_for "VV LIBRARY" tv 40 "$PH" && echo "tv: OPEN"; elif [ -n "$S" ]; then wait_for "VV LIBRARY" $d 40 "$S" && echo "$d: OPEN"; else wait_for "VV LIBRARY" client 40 && echo "client: OPEN"; fi
done; grep -a devices $O/mac.log | tail -1 | cut -c1-90; echo "$n of 3 paired"
