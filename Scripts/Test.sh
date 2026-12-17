#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="$(xcode-select -p)"
if [[ -d "$sdk/Library/Developer/Frameworks/Testing.framework" ]]; then
  exec swift test --disable-xctest \
    -Xswiftc -F -Xswiftc "$sdk/Library/Developer/Frameworks" \
    -Xswiftc -plugin-path -Xswiftc "$sdk/usr/lib/swift/host/plugins/testing" \
    -Xlinker "-F$sdk/Library/Developer/Frameworks" \
    -Xlinker -rpath -Xlinker "$sdk/Library/Developer/Frameworks" \
    -Xlinker -rpath -Xlinker "$sdk/Library/Developer/usr/lib" "$@"
fi
exec swift test "$@"
