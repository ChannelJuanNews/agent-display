#!/bin/sh
# Restart only the Agent Display binary built here, never a terminal or agent.
set -eu
cd "$(dirname "$0")"
app="$PWD/Agent Display.app"
exe="$app/Contents/MacOS/AgentDisplay"
/usr/bin/codesign --verify --strict "$app"
pid=$("$exe" --status 2>/dev/null | /usr/bin/plutil -extract pid raw -o - - 2>/dev/null || true)
case "$pid" in ''|*[!0-9]*) pid=0;; esac
if [ "$pid" -gt 1 ] && [ "$(/bin/ps -p "$pid" -o comm= 2>/dev/null || true)" = "$exe" ]; then
    /bin/kill -TERM "$pid"
    i=0
    while /bin/kill -0 "$pid" 2>/dev/null; do
        i=$((i+1))
        if [ "$i" -gt 40 ]; then echo "Display app is still closing" >&2; exit 1; fi
        /bin/sleep 0.05
    done
fi
/usr/bin/open -g "$app"
