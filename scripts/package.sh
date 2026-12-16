#!/bin/bash
# Builds a Release app for both Apple silicon and Intel and zips it with install notes,
# ready to send to someone else: dist/Posture-<version>.zip
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh ONLY_ACTIVE_ARCH=NO >/dev/null
app="$PWD/build/Build/Products/Release/Posture.app"
codesign --verify --deep --strict "$app"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/Posture" dist
ditto "$app" "$staging/Posture/Posture.app"
cp scripts/read-me-first.txt "$staging/Posture/Read me first.txt"

zip="dist/Posture-$version.zip"
rm -f "$zip"
ditto -c -k --keepParent "$staging/Posture" "$zip"
echo "$PWD/$zip"
