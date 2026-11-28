#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh scripts/prepare-ovpnlane.sh
swift build -c release --arch arm64
products=$(swift build -c release --arch arm64 --show-bin-path)
app="$PWD/dist/Cen Browser Hub.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers"
mkdir -p "$app/Contents/Resources/OvpnLane"
install -m 755 .build/ovpnlane/ovpnlane "$app/Contents/Helpers/ovpnlane"
install -m 644 .build/ovpnlane/LICENSE .build/ovpnlane/THIRD_PARTY.md .build/ovpnlane/THIRD_PARTY_LICENSES.txt "$app/Contents/Resources/OvpnLane/"
install -m 755 "$products/CenBrowserHub" "$app/Contents/MacOS/CenBrowserHub"
install -m 755 "$products/CenBrowserHubWorker" "$app/Contents/Helpers/CenBrowserHubWorker"
install -m 644 scripts/Info.plist "$app/Contents/Info.plist"
# Keep the worker's signing identifier for existing Keychain items.
codesign --force --sign - --identifier vn.cenproxy.worker "$app/Contents/Helpers/CenBrowserHubWorker"
codesign --force --sign - --identifier vn.cenbrowserhub.ovpnlane "$app/Contents/Helpers/ovpnlane"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
