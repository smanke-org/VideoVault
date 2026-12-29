#!/bin/bash
# Devices look after devices: an iPhone pairs, adds an Apple TV; the Apple TV shows a code, an iPad scans it, the iPhone says yes; the iPad removes the Apple TV.
# A second round lets the Apple TV join by typing a code. All simulated, with a throwaway library: Tools/sim-devices.sh <file>
cd "$(dirname "$0")/.."; O=.build/sim-devices; rm -rf $O; mkdir -p $O; T=$(mktemp -d); ID=com.smanke.VideoVault.phone
TV="${TV:-Apple TV 4K (3rd generation)}"; PH="${PH:-iPhone 17 Pro}"; PAD="${PAD:-iPad Pro 13-inch (M5)}"
for d in "$TV" "$PH" "$PAD"; do xcrun simctl boot "$d" 2>/dev/null; done; for d in "$TV" "$PH" "$PAD"; do xcrun simctl bootstatus "$d" >/dev/null; done
xcrun simctl install "$TV" .build/dd-VideoVaultTV/Build/Products/Debug-appletvsimulator/VideoVault.app
for d in "$PH" "$PAD"; do xcrun simctl install "$d" .build/dd-VideoVaultPhone/Build/Products/Debug-iphonesimulator/VideoVault.app; xcrun simctl spawn "$d" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1; xcrun simctl spawn "$d" notifyutil -p com.apple.BiometricKit.enrollmentChanged; done
face() { xcrun simctl spawn "$1" notifyutil -p com.apple.BiometricKit_Sim.pearl.match; }
shot() { xcrun simctl io "$1" screenshot "$O/$2.png" >/dev/null 2>&1; }
wait_for() { for _ in $(seq 1 ${3:-60}); do grep -aq "$1" $O/$2.log 2>/dev/null && return 0; [ -n "$4" ] && face "$4"; sleep 0.5; done; echo "NO $1 in $2"; tail -3 $O/$2.log; shot "$TV" failed-tv; shot "$PH" failed-phone; exit 1; }
app() { xcrun simctl launch --console --terminate-running-process "$1" $ID > $O/$2.log 2>&1 & PIDS="$PIDS $!"; }
trap 'kill $MAC $PIDS 2>/dev/null; rm -rf "$T"' EXIT
B="$(swift build --show-bin-path)/VideoVault"; codesign -f -s "$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -1)" -i com.smanke.VideoVault.test "$B" 2>/dev/null
VV_FIXTURES=x VIDEOVAULT_TEST_DIR="$T/mac" VIDEOVAULT_TEST_PORT=8799 VIDEOVAULT_SHOTS="$O" VV_SERVE="$1" VV_PLACE="$T/disk" VV_TWO=$TYPE "$B" > $O/mac.log 2>&1 & MAC=$!
wait_for "SERVE CODE" mac 120; C=$(sed -n 's/^SERVE CODE //p' $O/mac.log)
SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_SCAN="$C" SIMCTL_CHILD_VV_AUTO=1 app "$PH" phone; wait_for "VV PAIRED" phone
if [ -n "$TYPE" ]; then   # the Apple TV types the Mac's second code
  wait_for "SERVE SECOND" mac; C=$(sed -n 's/^SERVE SECOND //p' $O/mac.log); SIMCTL_CHILD_VV_HOST=8799 SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_TYPED="$C" SIMCTL_CHILD_VV_PLAY=browse app "$TV" tv; wait_for "VV PAIRED typed" tv; wait_for "VV LIBRARY" tv 60 "$PH"; echo "TV TYPED OK"; exit 0
fi
SIMCTL_CHILD_VV_HOST=8799 SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_PLAY=invite app "$TV" tv; wait_for "VV CODE" tv; C=$(sed -n 's/^VV CODE //p' $O/tv.log | tr -d '\r')
SIMCTL_CHILD_VV_SCAN="$C" SIMCTL_CHILD_VV_AUTO=1 app "$PH" phone2; wait_for "VV INVITE" tv 80 "$PH"; sleep 1.5; shot "$TV" 1-tv-code; C=$(sed -n 's/^VV INVITE [^ ]* //p' $O/tv.log | tr -d '\r')
SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_SCAN="$C" SIMCTL_CHILD_VV_AUTO=1 app "$PAD" pad; wait_for "VV INVITED" tv; sleep 1; shot "$TV" 2-tv-number; shot "$PAD" 2-pad-number
wait_for "CHANGE waits" tv; sleep 1; shot "$TV" 3-tv-confirm; shot "$PH" 3-phone-confirm; wait_for "VV ADDED" tv 60 "$PH"; sleep 1.5; shot "$TV" 4-tv-list; wait_for "VV PAIRED" pad; echo "ADDED BY TV, CONFIRMED ON IPHONE"
SIMCTL_CHILD_VV_PLAY=invite SIMCTL_CHILD_VV_REMOVE=Apple app "$PAD" pad2; wait_for "VV DEVICES" pad2 60 "$PAD"; wait_for "VV REMOVED" pad2 60 "$PAD"; sleep 1.5; shot "$PAD" 5-pad-list; sleep 20; shot "$TV" 6-tv-removed; echo "REMOVED BY IPAD"; grep -a "devices" $O/mac.log | tail -1 | cut -c1-120
