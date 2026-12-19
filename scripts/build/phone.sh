#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export PREVIEW_DEVICE=1
export GLITTER_DATA="${GLITTER_DATA:-$PWD/.tmp}"
name='Glitter Dev'
settings=(PRODUCT_BUNDLE_IDENTIFIER=com.interactivebuffoonery.ogpreview)
if [ "$GLITTER_DEV_URL" = https://data.organizedglitter.app ]; then
  name='OG Dev'
  settings=(PRODUCT_BUNDLE_IDENTIFIER=com.interactivebuffoonery.organizedglitter
             CODE_SIGN_ENTITLEMENTS=App/Login.entitlements)
fi
bash scripts/build/bundle.sh
plutil -replace CFBundleDisplayName -string "$name" ios/App/App/Info.plist
trap 'plutil -replace CFBundleDisplayName -string "Glitter Preview" ios/App/App/Info.plist' EXIT
xcodebuild -project ios/App/App.xcodeproj -scheme App -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$GLITTER_DATA/auto/DerivedData" \
  DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:?Set the local development team}" "${settings[@]}" build
