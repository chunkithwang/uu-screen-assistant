#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -x "$PWD/cache/tools/go/bin/go" ]]; then
  export PATH="$PWD/cache/tools/go/bin:$PATH"
  export GOPATH="$PWD/cache/gopath" GOCACHE="$PWD/cache/gobuild"
fi
command -v go >/dev/null || { echo 'Install Go 1.27.5 or newer to build TailBridge.' >&2; exit 1; }
mkdir -p Panel.app/Contents/Helpers Panel.app/Contents/Resources
dst="$PWD/Panel.app/Contents"
cd tailbridge
export MACOSX_DEPLOYMENT_TARGET=14.0
export CGO_CFLAGS="-mmacosx-version-min=14.0" CGO_LDFLAGS="-mmacosx-version-min=14.0"
go build -tags ts_omit_logtail -trimpath -mod=readonly -ldflags='-s -w' -o "$dst/Helpers/TailBridge" .
codesign --force --sign "${CODESIGN_IDENTITY:--}" ${CODESIGN_KEYCHAIN:+--keychain "$CODESIGN_KEYCHAIN"} "$dst/Helpers/TailBridge"
{
  echo "Go $(go version)"
  if [[ -f "$(go env GOROOT)/LICENSE" ]]; then
    cat "$(go env GOROOT)/LICENSE"
  elif [[ -f "$(go env GOROOT)/../LICENSE" ]]; then
    cat "$(go env GOROOT)/../LICENSE"
  fi
  go list -mod=readonly -deps -tags ts_omit_logtail -f '{{if .Module}}{{if not .Module.Main}}{{.Module.Path}} {{.Module.Version}}|{{.Module.Dir}}{{end}}{{end}}' . |
    sort -u | while IFS='|' read -r module root; do
      [[ -n "$root" ]] || continue
      printf '\n\n%s\n\n' "$module"
      for f in "$root"/LICENSE* "$root"/NOTICE* "$root"/COPYING*; do
        if [[ -f "$f" ]]; then cat "$f"; fi
      done
    done
} > "$dst/Resources/ThirdPartyNotices.txt"
