#!/bin/bash
# Build, sign and package the panel. Only the maintainer needs this step.
set -euo pipefail
cd "$(dirname "$0")/.."
base="$PWD/work/betterdisplay"
app="$base/Panel.app"
bin="$base/cache/Sparkle-2.11.1/bin"
account=local.uudisplay.panel
# The update key comes from the signing folder when it is there, otherwise from the login keychain.
# It must match the key inside installed copies, or they refuse the update. Check before building.
keyfile="$HOME/.uu-screen-assistant-signing/sparkle-key"
bash work/betterdisplay/fetch-sparkle.sh
expected=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$base/Panel.Info.plist")
if [[ -f "$keyfile" ]]; then
  key=(--ed-key-file "$keyfile")
  actual=$(swift - "$keyfile" <<'SWIFT'
import CryptoKit
import Foundation
let text = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
guard let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { exit(1) }
// Current exports hold the 32-byte seed. Older ones hold a 64-byte private key and the public key.
if data.count == 32 {
    print(try Curve25519.Signing.PrivateKey(rawRepresentation: data).publicKey.rawRepresentation.base64EncodedString())
} else if data.count == 96 {
    print(data.suffix(32).base64EncodedString())
}
SWIFT
  ) || actual=""
else
  key=(--account "$account")
  actual=$("$bin/generate_keys" --account "$account" -p 2>/dev/null) || actual=""
fi
[[ "$actual" == "$expected" ]] || { echo 'The update signing key is missing or does not match the published one.' >&2; exit 1; }
bash script/build-release.sh
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
codesign --verify --deep --strict "$app"
staging=$(mktemp -d "$base/cache/release.XXXXXXXX")
mkdir -p "$staging/artifacts" outputs
archive="UU-Screen-Assistant-$version-arm64.zip"
ditto "$app" "$staging/UU 屏幕助手.app"
ditto -c -k --norsrc --keepParent "$staging/UU 屏幕助手.app" "$staging/artifacts/$archive"
"$bin/generate_appcast" "${key[@]}" --download-url-prefix "https://github.com/chunkithwang/uu-screen-assistant/releases/download/v$version/" "$staging/artifacts"
feed="$staging/artifacts/appcast.xml"
"$bin/sign_update" "${key[@]}" --verify "$feed"
sig=$(python3 - "$feed" "$archive" <<'PY'
import sys, xml.etree.ElementTree as ET
e = ET.parse(sys.argv[1]).find('./channel/item/enclosure')
assert e.attrib['url'].endswith('/' + sys.argv[2])
print(e.attrib['{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature'])
PY
)
"$bin/sign_update" "${key[@]}" --verify "$staging/artifacts/$archive" "$sig"
cp "$feed" appcast.xml
cp "$staging/artifacts/$archive" outputs/
shasum -a 256 "outputs/$archive"
