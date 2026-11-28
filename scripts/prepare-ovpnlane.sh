#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
cache="$PWD/.build/ovpnlane"
archive=ovpnlane-0.0.5-macos-arm64.tar.gz
digest=7722de2a6257274622ea9bb5141e7c3f25d17c1e74f33aca0e61466ea1ea24e4
mkdir -p "$cache"
if [ ! -f "$cache/$archive" ]; then
    download=$(mktemp "$cache/download.XXXXXX")
    trap 'rm -f "$download"' EXIT
    curl -fsSL --retry 2 "https://github.com/debba/ovpnlane/releases/download/v0.0.5/$archive" -o "$download"
    printf '%s  %s\n' "$digest" "$download" | shasum -a 256 --check --status
    mv "$download" "$cache/$archive"
fi
printf '%s  %s\n' "$digest" "$cache/$archive" | shasum -a 256 --check --status
tar -xzf "$cache/$archive" -C "$cache" ovpnlane LICENSE THIRD_PARTY.md THIRD_PARTY_LICENSES.txt
