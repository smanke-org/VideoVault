#!/bin/bash
# Builds the Apple TV, iPhone and Vision Pro apps. Tools/build_devices.sh sim | device
# Real devices get Release builds, without the test hooks. sim.sh on a real Apple TV needs CONFIG=Debug.
cd "$(dirname "$0")/.."; (cd Devices && xcodegen -q); K="${1:-sim}"
CONFIG="${CONFIG:-$([ "$K" = sim ] && echo Debug || echo Release)}"
b() { local d="generic/platform=$2"; local x=(-allowProvisioningUpdates); [ "$K" = sim ] && { d="$d Simulator"; x=(CODE_SIGN_IDENTITY=-); }
  xcodebuild -project Devices/VideoVaultDevices.xcodeproj -scheme "$1" -destination "$d" -derivedDataPath ".build/dd-$1" -configuration "$CONFIG" "${x[@]}" build > ".build/x-$1.txt" 2>&1; echo "$1: $(grep -E 'error:|BUILD' ".build/x-$1.txt" | sort -u | cut -c1-300)"; }
b VideoVaultTV tvOS & b VideoVaultPhone iOS & b VideoVaultVision visionOS & wait
