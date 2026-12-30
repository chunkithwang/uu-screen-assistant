#!/bin/bash
# Embed a bootstrap copy as data. Sparkle never owns the installed copy.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p cache Panel.app/Contents/Resources
staging=$(mktemp -d "$PWD/cache/reader.XXXXXXXX")
app="$staging/UU 窗口读取器.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Reader.Info.plist "$app/Contents/Info.plist"
cp AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
swiftc -target arm64-apple-macosx14.0 -module-cache-path cache -parse-as-library -O \
  WindowReader.swift ReaderProtocol.swift UUConnectionStatus.swift -o "$app/Contents/MacOS/UUWindowReader"
codesign --force --sign "${CODESIGN_IDENTITY:--}" ${CODESIGN_KEYCHAIN:+--keychain "$CODESIGN_KEYCHAIN"} "$app"
codesign --verify --strict "$app"
ditto -c -k --norsrc --keepParent "$app" "$staging/WindowReader.zip"
mv "$staging/WindowReader.zip" Panel.app/Contents/Resources/WindowReader.zip
