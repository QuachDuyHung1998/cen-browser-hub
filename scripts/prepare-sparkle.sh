#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
cache="$PWD/.build/sparkle"
version=2.11.1
archive="$cache/Sparkle-$version.zip"
digest=a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628
mkdir -p "$cache"
if [ ! -f "$archive" ]; then
    download=$(mktemp "$cache/download.XXXXXX")
    trap 'rm -f "$download"' EXIT
    curl -fsSL --retry 2 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-for-Swift-Package-Manager.zip" -o "$download"
    printf '%s  %s\n' "$digest" "$download" | shasum -a 256 --check --status
    mv "$download" "$archive"
fi
printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 --check --status
ditto -x -k "$archive" "$cache/$version"
