#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/work/betterdisplay/Panel.app"
mode="${1:-run}"
case "$mode" in run|--verify|--logs|--debug|--telemetry) ;; *) exit 2;; esac
# Only stop project-local builds. The installed panel and guard are independent.
if pgrep -f "^$app/Contents/MacOS/UUScreenAssistant( |$)" >/dev/null; then
  pkill -f "^$app/Contents/MacOS/UUScreenAssistant( |$)"
fi
bash work/betterdisplay/build-panel.sh
if [[ "$mode" == --verify ]]; then
  /usr/bin/open -n -g "$app" --args --background --verify-sync
  sleep 2
  pgrep -f "^$app/Contents/MacOS/UUScreenAssistant( |$)"
else
  /usr/bin/open -n "$app"
  case "$mode" in
    --debug) lldb -p "$(pgrep -f "^$app/Contents/MacOS/UUScreenAssistant( |$)" | head -1)" ;;
    --logs|--telemetry) /usr/bin/log stream --info --predicate 'process == "UUScreenAssistant"' ;;
  esac
fi
