#!/bin/bash
D="$HOME/Library/Application Support/UUDisplayGuard"
if /usr/bin/python3 "$D/guard.py" restore; then
  printf '\n自动切换已暂停，显示器恢复完成。\n'
else
  printf '\n自动切换已暂停，但显示器恢复未完成；请保留虚拟屏并打开 BetterDisplay 检查。\n' >&2
  exit 1
fi
