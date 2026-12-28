#!/bin/bash
# A Mac without Touch ID is let in by a simulated iPhone, first after pairing, then with keys from before 0.1.7, then by itself.
# Usage: Tools/sim-help.sh <video> <folder for pictures>. Build the phone app first: Tools/build_devices.sh sim
cd "$(dirname "$0")/.."; T=$(mktemp -d); O="${2:?folder}"; mkdir -p "$O" "$T/client"; PORT=8796; PH="${PH:-iPhone 17 Pro}"; ID=com.smanke.VideoVault.phone
swift build --product VideoVault 2>&1 | grep error:; B="$(swift build --show-bin-path)/VideoVault"
codesign -f -s "$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -1)" -i com.smanke.VideoVault.test "$B" 2>/dev/null
xcrun simctl boot "$PH" 2>/dev/null; xcrun simctl bootstatus "$PH" >/dev/null; xcrun simctl install "$PH" .build/dd-VideoVaultPhone/Build/Products/Debug-iphonesimulator/VideoVault.app
xcrun simctl spawn "$PH" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1; xcrun simctl spawn "$PH" notifyutil -p com.apple.BiometricKit.enrollmentChanged
VV_TWO=1 VV_LOCK=1 VV_FIXTURES=x VIDEOVAULT_TEST_DIR="$T/mac" VIDEOVAULT_TEST_PORT=$PORT VIDEOVAULT_SHOTS="$O" VV_SERVE="$1" VV_PLACE="$T/disk" "$B" > "$O/host.log" 2>&1 & H=$!
trap 'kill $H $C $P1 $F 2>/dev/null; rm -rf "$T"' EXIT
wait_for() { for _ in $(seq 1 ${3:-60}); do grep -q "$1" "$2" 2>/dev/null && return 0; sleep 0.5; done; echo "NO $1"; tail -3 "$2"; return 1; }
phone() { kill $P1 2>/dev/null; xcrun simctl launch --console --terminate-running-process "$PH" $ID > "$O/$1.log" 2>&1 & P1=$!; }
client() { VV_CLIENT=1 VV_FIXTURES=x VIDEOVAULT_SHOTS="$O/$1" VIDEOVAULT_TEST_DIR="$T/client" VV_TYPED="$CODE" VV_ADDRESS="127.0.0.1:$PORT" "$B" > "$O/$1.log" 2>&1 & C=$!; for _ in $(seq 1 90); do kill -0 $C 2>/dev/null || break; sleep 0.5; done; kill $C 2>/dev/null; echo "== $1"; grep -aE "^VV (PAIRED|OLD|ASK|NEW|KEYS|ERROR)|^CLIENT (open|asking)" "$O/$1.log"; }
mkdir -p "$O/first" "$O/old" "$O/after" "$O/alone"
wait_for "SERVE CODE" "$O/host.log" 120 || exit 1
SIMCTL_CHILD_VV_RESET=1 SIMCTL_CHILD_VV_SCAN="$(sed -n 's/^SERVE CODE //p' "$O/host.log")" SIMCTL_CHILD_VV_AUTO=1 phone phone; wait_for "VV PAIRED" "$O/phone.log" || exit 1; wait_for "SERVE SECOND" "$O/host.log" || exit 1
CODE=$(sed -n 's/^SERVE SECOND //p' "$O/host.log")
( while :; do xcrun simctl spawn "$PH" notifyutil -p com.apple.BiometricKit_Sim.pearl.match; sleep 1; done ) & F=$!
VV_AGAIN=1 VV_NOTOUCH=1 client first; ls "$T/client"
# What a Mac paired with 0.1.6 has: keys that say they take the login password, and no note about what they accept.
for k in approve unlock; do printf 'xxDeviceOwnerAuthenticationxx' > "$T/client/client-$k"; done; rm -f "$T/client/client-ways"
VV_AGAIN=1 VV_NOTOUCH=1 client old; sleep 1; VV_AGAIN=1 client after; sleep 1; VV_AGAIN=1 client alone
echo "== phone"; grep -a "^VV" "$O/phone.log" | sort | uniq -c; grep SERVE "$O/host.log" | grep -v "CODE\|TYPED\|SECOND" | tail -4
