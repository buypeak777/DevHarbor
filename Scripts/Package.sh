#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --arch arm64
bin="$(swift build --show-bin-path -c release --arch arm64)"
stage="$(mktemp -d .build/image.XXXXXXXX)"
app="$stage/DevHarbor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" dist
cp "$bin/DevHarbor" "$app/Contents/MacOS/"
cp Scripts/Info.plist "$app/Contents/"
swift Scripts/Icon.swift .build/Harbor.iconset
iconutil -c icns .build/Harbor.iconset -o "$app/Contents/Resources/Harbor.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ln -s /Applications "$stage/Applications"
hdiutil create -ov -format UDZO -volname DevHarbor -srcfolder "$stage" dist/DevHarbor-1.0-arm64.dmg
hdiutil verify dist/DevHarbor-1.0-arm64.dmg
echo "$stage"
