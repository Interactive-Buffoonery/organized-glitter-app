#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
ios="$PWD/archive/swiftui-prototype"
work="$PWD/.tmp/launch"
mkdir -p "$work/OrganizedGlitter/Resources/Assets.xcassets"
cp "$ios/OrganizedGlitter/Resources/Assets.xcassets/LaunchWordmark.imageset/Contents.json" ios/App/App/Assets.xcassets/LaunchWordmark.imageset/
ln -sfn "$PWD/ios/App/App/Assets.xcassets/LaunchWordmark.imageset" "$work/OrganizedGlitter/Resources/Assets.xcassets/LaunchWordmark.imageset"
ln -sfn "$ios/OrganizedGlitter/Resources/Fonts" "$work/OrganizedGlitter/Resources/Fonts"
cd "$work"
# Lilac Dusk foreground, primary and left glow from palettes.css
sed -e 's/46323E/392943/;s/D23C77/712994/;s/8535D4/B694FF/' \
    -e 's/F7F2F7/F9F1FF/;s/F58AB5/D4AEFF/;s/CAA4F9/B694FF/' \
    "$ios/script/render-launch-wordmark.swift" > Render.swift
swiftc -parse-as-library -o render Render.swift "$ios/OrganizedGlitter/Authentication/BrandWordmarkArt.swift"
./render
