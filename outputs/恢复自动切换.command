#!/bin/bash
D="$HOME/Library/Application Support/UUDisplayGuard"
B=/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay
tag=36
if [[ -f "$D/displays.json" ]]; then
  tag=$(/usr/bin/plutil -extract virtualTag raw -o - "$D/displays.json") || exit 1
  [[ "$tag" =~ ^[0-9]+$ ]] || exit 1
fi
if [ "$(defaults read pro.betterdisplay.BetterDisplay displayAllowDisconnectAll 2>/dev/null)" != 1 ] || ! "$B" get "-tagID=$tag" -identifiers >/dev/null 2>&1; then
  printf '自动切换未开启：请检查 BetterDisplay 的连接设置和虚拟屏。\n' >&2
  exit 1
fi
if ! /usr/bin/python3 "$D/guard.py" resume; then
  printf "自动切换未能恢复，请稍后重试。\n" >&2
  exit 1
fi
printf '自动切换已恢复。\n'
