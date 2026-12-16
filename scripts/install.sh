#!/bin/bash
# Copies the Release build to ~/Applications and starts it.
set -euo pipefail
cd "$(dirname "$0")/.."
source_app="$PWD/build/Build/Products/Release/Posture.app"
destination_app="$HOME/Applications/Posture.app"

test -d "$source_app" || { echo "No Release build. Run scripts/build.sh first." >&2; exit 1; }
codesign --verify --deep --strict "$source_app"

osascript -e 'tell application id "dev.andrea.Posture" to quit' >/dev/null 2>&1 || true
sleep 1

mkdir -p "$HOME/Applications"
staging_dir="$(mktemp -d "$HOME/Applications/.Posture-install.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
ditto "$source_app" "$staging_dir/Posture.app"
rm -rf "$destination_app"
mv "$staging_dir/Posture.app" "$destination_app"
codesign --verify --deep --strict "$destination_app"

open "$destination_app"
echo "Installed and started $destination_app"
