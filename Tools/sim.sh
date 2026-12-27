#!/bin/bash
# Pairs, unlocks and plays with a simulated iPhone and Apple TV against a throwaway library: Tools/sim.sh <file,file> [seconds]
cd "$(dirname "$0")/.."; ROOT=$PWD; O=.build/sim; rm -rf $O; mkdir -p $O; T=$(mktemp -d)
TV="${TV:-Apple TV 4K (3rd generation)}"; PH="${PH:-iPhone 17 Pro}"
xcrun simctl boot "$TV" 2>/dev/null; xcrun simctl boot "$PH" 2>/dev/null; xcrun simctl bootstatus "$TV" >/dev/null; xcrun simctl bootstatus "$PH" >/dev/null
xcrun simctl install "$TV" .build/dd-VideoVaultTV/Build/Products/Debug-appletvsimulator/VideoVault.app; xcrun simctl install "$PH" .build/dd-VideoVaultPhone/Build/Products/Debug-iphonesimulator/VideoVault.app
xcrun simctl spawn "$PH" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1; xcrun simctl spawn "$PH" notifyutil -p com.apple.BiometricKit.enrollmentChanged
face() { xcrun simctl spawn "$PH" notifyutil -p com.apple.BiometricKit_Sim.pearl.match; }
# A steady signature, so a firewall's answer for the test copy survives a rebuild
B="$(swift build --show-bin-path)/VideoVault"; codesign -f -s "$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -1)" -i com.smanke.VideoVault.test "$B" 2>/dev/null
VV_FIXTURES=x VIDEOVAULT_TEST_DIR="$T/mac" VIDEOVAULT_TEST_PORT=8799 VIDEOVAULT_SHOTS="$O" VV_SERVE="$1" VV_PLACE="$T/disk" VV_LOCK=1 "$B" > $O/mac.log 2>&1 & MAC=$!
wait_for() { for _ in $(seq 1 ${3:-60}); do grep -q "$1" $2 2>/dev/null && return 0; sleep 0.5; done; echo "NO $1"; return 1; }
trap 'kill $MAC $P1 $P2 2>/dev/null; rm -rf "$T"' EXIT
wait_for "SERVE CODE" $O/mac.log 120 || exit 1; C=$(sed -n 's/^SERVE CODE //p' $O/mac.log)
SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_SCAN="$C" SIMCTL_CHILD_VV_AUTO=1 xcrun simctl launch --console --terminate-running-process "$PH" com.smanke.VideoVault.phone > $O/phone.log 2>&1 & P1=$!
wait_for "VV PAIRED" $O/phone.log; kill $P1
if [ -n "$DEVICE" ]; then   # a real Apple TV, found over the network; the simulated iPhone still approves
  xcrun devicectl device install app --device "$DEVICE" .build/dd-VideoVaultTV/Build/Products/Debug-appletvos/VideoVault.app >/dev/null || exit 1
  xcrun devicectl device process launch --console --terminate-existing --environment-variables "{\"VV_RESET\":\"1\",\"VV_PLAY\":\"${PLAY:-1}\",\"VV_QUALITY\":\"${QUALITY:-auto}\"}" --device "$DEVICE" com.smanke.VideoVault.phone > $O/tv.log 2>&1 & P2=$!
else
SIMCTL_CHILD_VV_HOST="${VVHOST-8799}" SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_PLAY="${PLAY:-1}" SIMCTL_CHILD_VV_QUALITY="${QUALITY:-auto}" xcrun simctl launch --console --terminate-running-process "$TV" com.smanke.VideoVault.phone > $O/tv.log 2>&1 & P2=$!
fi
wait_for "VV CODE" $O/tv.log; C=$(sed -n 's/^VV CODE //p' $O/tv.log | tr -d '\r')
SIMCTL_CHILD_VV_SCAN="$C" SIMCTL_CHILD_VV_AUTO=1 xcrun simctl launch --console --terminate-running-process "$PH" com.smanke.VideoVault.phone > $O/phone2.log 2>&1 & P1=$!
sleep 2; xcrun simctl io "$PH" screenshot $O/phone.png >/dev/null 2>&1
if [ -n "$STAY" ]; then   # leaves it running for trying by hand, until .build/sim/stop appears
  for _ in $(seq 1 20); do face; grep -q "VV LIBRARY" $O/tv.log && break; sleep 1; done; wait_for "VV LIBRARY" $O/tv.log 10 || exit 1; echo READY; for _ in $(seq 1 1800); do [ -e $O/stop ] && break; sleep 1; done; exit 0
fi
for i in $(seq 1 ${2:-60}); do face; grep -q "VV DONE\|VV FAILED" $O/tv.log && break; [ $i = ${SHOT:-14} ] && xcrun simctl io "$TV" screenshot $O/tv.png >/dev/null 2>&1; sleep 1; done
sleep 1; xcrun simctl io "$TV" screenshot $O/tv-end.png >/dev/null 2>&1
[ -n "$HOME_AFTER" ] && { xcrun simctl launch "$TV" com.apple.TVSettings >/dev/null; sleep 4; }
grep -v CODE $O/mac.log | grep SERVE; echo "-- phone"; grep -h '^VV' $O/phone.log $O/phone2.log; echo "-- tv"; grep '^VV' $O/tv.log | grep -v CODE
