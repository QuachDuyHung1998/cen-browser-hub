#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --arch arm64
products=$(swift build -c release --arch arm64 --show-bin-path)
app="$PWD/dist/Cen Proxy.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers"
install -m 755 "$products/CenProxy" "$app/Contents/MacOS/CenProxy"
install -m 755 "$products/CenProxyWorker" "$app/Contents/Helpers/CenProxyWorker"
install -m 644 scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - --identifier vn.cenproxy.worker "$app/Contents/Helpers/CenProxyWorker"
codesign --force --sign - --identifier vn.cenproxy.desktop "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
