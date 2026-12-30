#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p UUDisplayGuard.app/Contents/MacOS cache
cp Probe.Info.plist UUDisplayGuard.app/Contents/Info.plist
swiftc -target arm64-apple-macosx14.0 -module-cache-path cache probe.swift UUConnectionStatus.swift \
  -o UUDisplayGuard.app/Contents/MacOS/UUDisplayGuard
codesign --force --sign "${CODESIGN_IDENTITY:--}" ${CODESIGN_KEYCHAIN:+--keychain "$CODESIGN_KEYCHAIN"} UUDisplayGuard.app
codesign --verify --deep --strict UUDisplayGuard.app
