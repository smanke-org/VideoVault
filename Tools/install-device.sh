#!/bin/bash
# Builds VideoVault for an iPhone, iPad, Apple TV or Apple Vision Pro with your own Apple developer team, and installs it.
#   TEAM=<your team id> ID=<your own prefix, like com.example> Tools/install-device.sh phone|tv|vision ["device name or id"]
# Without a device it lists the ones paired with this Mac. Needs Xcode and: brew install xcodegen
set -euo pipefail
cd "$(dirname "$0")/.."; KIND="${1:-}"; DEVICE="${2:-}"
case "$KIND" in
  phone) SCHEME=VideoVaultPhone; OS=iOS; SDK=iphoneos;; tv) SCHEME=VideoVaultTV; OS=tvOS; SDK=appletvos;; vision) SCHEME=VideoVaultVision; OS=visionOS; SDK=xros;;
  *) sed -n '2,4p' "$0" | cut -c3-; exit 1;; esac
[ -n "$DEVICE" ] || { echo "Which device? Pass its name or identifier:"; xcrun devicectl list devices; exit 1; }
[ -n "${TEAM:-}" ] && [ -n "${ID:-}" ] || { echo "Set TEAM to your Apple developer team id (developer.apple.com › Membership) and ID to a prefix of your own, like com.example"; exit 1; }
[[ "$TEAM" =~ ^[A-Z0-9]{10}$ && "$ID" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "TEAM is ten letters and digits; ID is letters, digits, dots and dashes."; exit 1; }
command -v xcodegen >/dev/null || { echo "Install xcodegen first: brew install xcodegen"; exit 1; }
trap 'rm -f Devices/project.local.yml' EXIT
sed -e "s/DEVELOPMENT_TEAM: [A-Z0-9]*/DEVELOPMENT_TEAM: $TEAM/" -e "s/com\.smanke/$ID/g" Devices/project.yml > Devices/project.local.yml
(cd Devices && xcodegen -q --spec project.local.yml)
echo "Building…"; mkdir -p .build
xcodebuild -project Devices/VideoVaultDevices.xcodeproj -scheme "$SCHEME" -destination "generic/platform=$OS" -derivedDataPath ".build/dd-$SCHEME" -configuration Release -allowProvisioningUpdates build > ".build/x-$SCHEME.txt" 2>&1 \
  || { grep -E "error:" ".build/x-$SCHEME.txt" | sort -u | head -5; echo "The build failed. The whole log is .build/x-$SCHEME.txt"; exit 1; }
echo "Installing…"; xcrun devicectl device install app --device "$DEVICE" ".build/dd-$SCHEME/Build/Products/Release-$SDK/VideoVault.app" >/dev/null
echo "VideoVault is on $DEVICE. Open it there, then add it from the Mac that holds the library or from any device that's already paired."
