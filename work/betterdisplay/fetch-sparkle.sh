#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=2.11.1
hash=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
dir="cache/Sparkle-$version"
archive="$dir.tar.xz"
mkdir -p cache
if [[ ! -f "$archive" ]]; then
  curl --proto '=https' --proto-redir '=https' -fLsS --retry 2 -o "$archive.part" "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz"
  echo "$hash  $archive.part" | shasum -a 256 -c -
  mv "$archive.part" "$archive"
fi
echo "$hash  $archive" | shasum -a 256 -c -
if [[ ! -x "$dir/bin/generate_appcast" || ! -f "$dir/Sparkle.framework/Sparkle" ]]; then
  mkdir -p "$dir"
  tar -xf "$archive" -C "$dir"
fi
