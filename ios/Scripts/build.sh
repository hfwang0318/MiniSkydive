#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$IOS_DIR/.." && pwd)"

DESTINATION="${DESTINATION:-platform=iOS Simulator,name=MiniSkydive-iPhone17}"
DERIVED_DATA="${DERIVED_DATA:-/tmp/dd-miniskydive-ios}"

cd "$REPO_ROOT"
exec xcodebuild \
  -project ios/MiniSkydiveIOS.xcodeproj \
  -scheme MiniSkydiveIOS \
  -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" \
  build "$@"
