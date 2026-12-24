#!/bin/bash
# Package an already built panel. Only the maintainer needs this step.
set -euo pipefail
cd "$(dirname "$0")/.."
base="$PWD/work/betterdisplay"
app="$base/Panel.app"
bin="$base/cache/Sparkle-2.11.1/bin"
account=local.uudisplay.panel
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
codesign --verify --deep --strict "$app"
expected=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist")
[[ "$("$bin/generate_keys" --account "$account" -p)" == "$expected" ]] || { echo 'Update signing key mismatch.' >&2; exit 1; }
staging=$(mktemp -d "$base/cache/release.XXXXXXXX")
mkdir -p "$staging/artifacts" outputs
archive="UU-Screen-Assistant-$version-arm64.zip"
ditto "$app" "$staging/UU 屏幕助手.app"
ditto -c -k --norsrc --keepParent "$staging/UU 屏幕助手.app" "$staging/artifacts/$archive"
"$bin/generate_appcast" --account "$account" --download-url-prefix "https://github.com/chunkithwang/uu-screen-assistant/releases/download/v$version/" "$staging/artifacts"
feed="$staging/artifacts/appcast.xml"
"$bin/sign_update" --account "$account" --verify "$feed"
sig=$(python3 - "$feed" "$archive" <<'PY'
import sys, xml.etree.ElementTree as ET
e = ET.parse(sys.argv[1]).find('./channel/item/enclosure')
assert e.attrib['url'].endswith('/' + sys.argv[2])
print(e.attrib['{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature'])
PY
)
"$bin/sign_update" --account "$account" --verify "$staging/artifacts/$archive" "$sig"
cp "$feed" appcast.xml
cp "$staging/artifacts/$archive" outputs/
shasum -a 256 "outputs/$archive"
