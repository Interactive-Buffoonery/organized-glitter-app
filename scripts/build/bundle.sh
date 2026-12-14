#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
export PREVIEW_SOURCE="$root"
export GLITTER_DATA="${GLITTER_DATA:-$root/.tmp}"
(
  cd "${OG_WEB_ROOT:?Set OG_WEB_ROOT to an absolute web checkout path}"
  test -f src/preview/mobile.ts
  export VITE_APP_URL=http://localhost:3000 VITE_APP_VERSION=capacitor-preview
  export VITE_POCKETBASE_URL=http://127.0.0.1:18173
  if [ "${PREVIEW_DEVICE:-0}" = 1 ]; then
    export VITE_POCKETBASE_URL="${GLITTER_DEV_URL:?Set GLITTER_DEV_URL for the private device build}"
    [[ "$VITE_POCKETBASE_URL" == https://* ]] || exit 1
    export VITE_APP_VERSION=capacitor-dev
  fi
  export VITE_PUBLIC_POSTHOG_KEY='' VITE_PUBLIC_POSTHOG_HOST=''
  node node_modules/vite/bin/vite.js build --mode capacitor --outDir "$root/www" --emptyOutDir
)
node scripts/feedback/configure-feedback.mjs > ios/App/App/CapacitorView.swift.new
mv ios/App/App/CapacitorView.swift.new ios/App/App/CapacitorView.swift
cp assets/preview.css www/
sed 's@</head>@<link rel="stylesheet" href="/preview.css"></head>@;s@<head>@<head><script>if (location.pathname === "/") history.replaceState(null, "", "/overview")</script>@' www/app.html > www/index.html
cp ios/App/App/Assets.xcassets/LaunchWordmark.imageset/*@3x.png www/
node_modules/.bin/cap sync ios
# The Swift 5.9 manifest needs the string overload for iOS 26.
sed -i '' 's/\.iOS(\.v26)/.iOS("26.0")/' ios/App/CapApp-SPM/Package.swift
