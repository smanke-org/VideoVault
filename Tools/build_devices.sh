#!/bin/bash
# Builds the Apple TV and iPhone apps. Tools/build_devices.sh sim | device
cd "$(dirname "$0")/.."; (cd Devices && xcodegen -q); K="${1:-sim}"
b() { local d="generic/platform=$2"; local x=(-allowProvisioningUpdates); [ "$K" = sim ] && { d="$d Simulator"; x=(CODE_SIGN_IDENTITY=-); }
  xcodebuild -project Devices/VideoVaultDevices.xcodeproj -scheme "$1" -destination "$d" -derivedDataPath ".build/dd-$1" -configuration "${CONFIG:-Debug}" "${x[@]}" build > ".build/x-$1.txt" 2>&1; echo "$1: $(grep -E 'error:|BUILD' ".build/x-$1.txt" | sort -u | cut -c1-300)"; }
b VideoVaultTV tvOS & b VideoVaultPhone iOS & wait
