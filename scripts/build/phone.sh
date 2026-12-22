#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export PREVIEW_DEVICE=1
export GLITTER_DATA="${GLITTER_DATA:-$PWD/.tmp}"
settings=('APP_DISPLAY_NAME=Glitter Dev')
if [ "$GLITTER_DEV_URL" = https://data.organizedglitter.app ]; then
  settings=('APP_DISPLAY_NAME=OG Dev'
             PRODUCT_BUNDLE_IDENTIFIER=com.interactivebuffoonery.organizedglitter
             CODE_SIGN_ENTITLEMENTS=App/Login.entitlements)
fi
bash scripts/build/bundle.sh
xcodebuild -project ios/App/App.xcodeproj -scheme App -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$GLITTER_DATA/auto/DerivedData" \
  DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:?Set the local development team}" "${settings[@]}" build
