#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export PREVIEW_DEVICE=1
export GLITTER_DATA="${GLITTER_DATA:-$PWD/.tmp}"
bash scripts/build/bundle.sh
plutil -replace CFBundleDisplayName -string 'Glitter Dev' ios/App/App/Info.plist
trap 'plutil -replace CFBundleDisplayName -string "Glitter Preview" ios/App/App/Info.plist' EXIT
xcodebuild -project ios/App/App.xcodeproj -scheme App -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$GLITTER_DATA/auto/DerivedData" \
  DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:?Set the local development team}" build
