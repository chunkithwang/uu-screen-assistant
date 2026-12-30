#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p Panel.app/Contents/MacOS Panel.app/Contents/Resources cache
bash fetch-sparkle.sh
sparkle="cache/Sparkle-2.11.1"
mkdir -p Panel.app/Contents/Frameworks
ditto "$sparkle/Sparkle.framework" Panel.app/Contents/Frameworks/Sparkle.framework
cp "$sparkle/LICENSE" Panel.app/Contents/Resources/Sparkle-LICENSE.txt
bash build-bridge.sh
bash build-reader.sh
cp Panel.Info.plist Panel.app/Contents/Info.plist
clang -target arm64-apple-macosx14.0 -c CapsLock.c -o cache/CapsLock.o
clang -fobjc-arc -target arm64-apple-macosx14.0 -c VirtualDisplayBridge.m -o cache/VirtualDisplayBridge.o
swiftc -target arm64-apple-macosx14.0 -module-cache-path cache -parse-as-library -O -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  Panel.swift ReaderProtocol.swift ReaderClient.swift TailSync.swift WindowSync.swift IPhoneDisplayProfile.swift BuiltInVirtualDisplay.swift StarFlight.swift SyncRole.swift UUConnectionStatus.swift cache/CapsLock.o cache/VirtualDisplayBridge.o -framework IOKit -o Panel.app/Contents/MacOS/UUScreenAssistant
cp AppIcon.icns Panel.app/Contents/Resources/AppIcon.icns
codesign --force --sign "${CODESIGN_IDENTITY:--}" ${CODESIGN_KEYCHAIN:+--keychain "$CODESIGN_KEYCHAIN"} Panel.app
codesign --verify --deep --strict Panel.app
