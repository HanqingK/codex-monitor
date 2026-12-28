#!/bin/zsh
set -euo pipefail
root="${0:A:h}/.."
app="/Applications/Codex Monitor.app"
if [ ! -d "$app" ]; then app="$root/app/.build/release/CodexMonitorMenu.app"; fi
if pgrep -x CodexMonitorMenu >/dev/null 2>&1; then
  exit 0
fi
open -n "$app"
