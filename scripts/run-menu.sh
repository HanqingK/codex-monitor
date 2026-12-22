#!/bin/zsh
set -euo pipefail
root="${0:A:h}/.."
if ! curl -fsS --max-time 1 http://127.0.0.1:8765/api >/dev/null 2>&1; then
  mkdir -p "$root/.monitor-cache"
  python3 -B -c 'import subprocess,sys; root=sys.argv[1]; log=open(root+"/.monitor-cache/server.log","ab",buffering=0); subprocess.Popen([sys.executable,"-B",root+"/server.py"],cwd=root,stdin=subprocess.DEVNULL,stdout=log,stderr=log,start_new_session=True,close_fds=True)' "$root"
fi
app="/Applications/Codex Monitor.app"
if [ ! -d "$app" ]; then app="$root/app/.build/release/CodexMonitorMenu.app"; fi
if pgrep -x CodexMonitorMenu >/dev/null 2>&1; then
  exit 0
fi
open -n "$app"
