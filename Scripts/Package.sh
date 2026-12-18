#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
"${PYTHON:-python3}" Scripts/BuildCore.py
swift build -c release --arch arm64
bin="$(swift build --show-bin-path -c release --arch arm64)"
stage="$(mktemp -d .build/image.XXXXXXXX)"
app="$stage/DevHarbor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers" dist
cp .build/python/harbor-core "$app/Contents/Helpers/"
cp LICENSE .build/python/RUNTIME-LICENSES.txt "$app/Contents/Resources/"
codesign --force --sign - "$app/Contents/Helpers/harbor-core"
cp "$bin/DevHarbor" "$app/Contents/MacOS/"
cp Scripts/Info.plist "$app/Contents/"
swift Scripts/Icon.swift .build/Harbor.iconset
iconutil -c icns .build/Harbor.iconset -o "$app/Contents/Resources/Harbor.icns"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
"$app/Contents/Helpers/harbor-core" <<< '{"action":"ping"}'
ln -s /Applications "$stage/Applications"
hdiutil create -ov -format UDZO -volname DevHarbor -srcfolder "$stage" dist/DevHarbor-macos-arm64.dmg
hdiutil verify dist/DevHarbor-macos-arm64.dmg
echo "$stage"
