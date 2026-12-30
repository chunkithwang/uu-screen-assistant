#!/bin/bash
# Build the panel for release with the project's own self-signed certificate.
# macOS ties the reader's Accessibility grant to this certificate, so it must never change.
# The certificate holds only a generic name. Its private key lives in a separate keychain outside
# the repository. Back up that whole folder and keep it private: it is enough to sign as this app.
set -euo pipefail
cd "$(dirname "$0")/.."
identity=A3B2C9A097C2BAA03D1760F7B2665014B28C3FCD
signing="$HOME/.uu-screen-assistant-signing"
app="$PWD/work/betterdisplay/Panel.app"
fail() { echo "$1" >&2; exit 1; }

[[ -f "$signing/signing.keychain-db" && -f "$signing/keychain-password" ]] ||
  fail "Release signing key not found. Restore $signing from the backup. Do not create a new one."
# Sign from a short-lived private copy. The original is never unlocked or modified, and a stale
# lock state in macOS cannot block a release.
staging=$(mktemp -d)
keychain="$staging/signing.keychain-db"
trap 'security delete-keychain "$keychain" 2>/dev/null || true; rm -rf "${staging:?}"' EXIT
(umask 077; cp "$signing/signing.keychain-db" "$keychain")
security unlock-keychain -p "$(cat "$signing/keychain-password")" "$keychain"
security find-identity -p codesigning "$keychain" | grep -q "$identity" ||
  fail 'The signing keychain does not hold the release certificate.'
CODESIGN_IDENTITY="$identity" CODESIGN_KEYCHAIN="$keychain" bash work/betterdisplay/build-panel.sh

ditto -x -k "$app/Contents/Resources/WindowReader.zip" "$staging"
reader="$staging/UU 窗口读取器.app"
for target in "$app" "$app/Contents/Helpers/TailBridge" "$reader"; do
  codesign --verify --strict -R="certificate leaf = H\"$identity\"" "$target" ||
    fail "Not signed with the release certificate: $target"
done

# Nothing in the package may identify the maintainer's computer or mail address.
# The repository uses a noreply address, so the global one has to be checked as well.
for private in "$HOME" "$(git config user.email || true)" "$(git config --global user.email || true)"; do
  [[ -n "$private" ]] || continue
  if LC_ALL=C grep -rqaF -- "$private" "$app" "$reader"; then
    fail 'Private information found in the package. Release stopped.'
  fi
done
echo 'Release build signed and checked.'
