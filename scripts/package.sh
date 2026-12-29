#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
case "$#:${1:-}" in
    0:) distribute=false ;;
    1:--distribute)
        distribute=true
        : "${CEN_SIGN_IDENTITY:?Set the Developer ID Application signing identity}"
        : "${CEN_NOTARY_PROFILE:?Set the notarytool Keychain profile name}"
        ;;
    *) echo "Usage: sh scripts/package.sh [--distribute]" >&2; exit 2 ;;
esac
sh scripts/prepare-ovpnlane.sh
sh scripts/prepare-icon.sh
sparkle=false
if "$distribute" && [ -n "${CEN_UPDATE_FEED:-}${CEN_UPDATE_PUBLIC_KEY:-}" ]; then
    : "${CEN_UPDATE_PUBLIC_KEY:?Set the Sparkle public key}"
    case "${CEN_UPDATE_FEED:-}" in https://*) ;; *) echo 'Set CEN_UPDATE_FEED to the HTTPS appcast URL' >&2; exit 2 ;; esac
    sparkle=true
    sh scripts/prepare-sparkle.sh
    frameworks="$PWD/.build/sparkle/2.11.1/Sparkle.xcframework/macos-arm64_x86_64"
    swift build --scratch-path .build/sparkle-check -c release --arch arm64 \
        -Xswiftc -F"$frameworks" -Xlinker -F -Xlinker "$frameworks" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
    products=$(swift build --scratch-path .build/sparkle-check -c release --arch arm64 --show-bin-path)
else
    swift build -c release --arch arm64
    products=$(swift build -c release --arch arm64 --show-bin-path)
fi
app="$PWD/dist/Cen Browser Hub.app"
if "$distribute"; then
    mkdir -p "$PWD/dist"
    stage=$(mktemp -d "$PWD/dist/.release.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    app="$stage/Cen Browser Hub.app"
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers"
mkdir -p "$app/Contents/Resources/OvpnLane"
install -m 755 .build/ovpnlane/ovpnlane "$app/Contents/Helpers/ovpnlane"
install -m 644 .build/ovpnlane/LICENSE .build/ovpnlane/THIRD_PARTY.md .build/ovpnlane/THIRD_PARTY_LICENSES.txt "$app/Contents/Resources/OvpnLane/"
install -m 644 .build/icon/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
install -m 755 "$products/CenBrowserHub" "$app/Contents/MacOS/CenBrowserHub"
install -m 755 "$products/CenBrowserHubWorker" "$app/Contents/Helpers/CenBrowserHubWorker"
install -m 644 scripts/Info.plist "$app/Contents/Info.plist"
# Keep the worker's signing identifier for existing Keychain items.
sign() {
    if "$distribute"; then
        codesign --force --options runtime --timestamp --sign "$CEN_SIGN_IDENTITY" "$@"
    else
        codesign --force --sign - "$@"
    fi
}
sign --identifier vn.cenproxy.worker "$app/Contents/Helpers/CenBrowserHubWorker"
sign --identifier vn.cenbrowserhub.ovpnlane "$app/Contents/Helpers/ovpnlane"
if "$sparkle"; then
    framework="$app/Contents/Frameworks/Sparkle.framework"
    mkdir -p "$app/Contents/Frameworks"
    ditto "$frameworks/Sparkle.framework" "$framework"
    install -m 644 .build/sparkle/2.11.1/LICENSE "$app/Contents/Resources/Sparkle-LICENSE"
    plutil -insert SUFeedURL -string "$CEN_UPDATE_FEED" "$app/Contents/Info.plist"
    plutil -insert SUPublicEDKey -string "$CEN_UPDATE_PUBLIC_KEY" "$app/Contents/Info.plist"
    plutil -insert SUEnableAutomaticChecks -bool NO "$app/Contents/Info.plist"
    for component in XPCServices/Downloader.xpc XPCServices/Installer.xpc Autoupdate Updater.app; do
        sign --preserve-metadata=entitlements "$framework/Versions/B/$component"
    done
    sign "$framework"
fi
sign "$app"
codesign --verify --deep --strict "$app"
if "$distribute"; then
    ditto -c -k --keepParent "$app" "$stage/submit.zip"
    xcrun notarytool submit "$stage/submit.zip" --keychain-profile "$CEN_NOTARY_PROFILE" --wait --output-format plist > "$stage/result.plist"
    if [ "$(plutil -extract status raw -o - "$stage/result.plist")" != Accepted ]; then
        plutil -p "$stage/result.plist" >&2
        exit 1
    fi
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    codesign --verify --deep --strict "$app"
    ditto -c -k --keepParent "$app" "$stage/stapled.zip"
    mv "$stage/stapled.zip" "$PWD/dist/Cen Browser Hub.zip"
    printf '%s\n' "$PWD/dist/Cen Browser Hub.zip"
    exit 0
fi
printf '%s\n' "$app"
