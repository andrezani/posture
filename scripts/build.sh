#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project PostureTracker.xcodeproj -scheme Posture \
  -configuration "${CONFIGURATION:-Release}" -derivedDataPath build \
  -destination 'platform=macOS' build "$@"
