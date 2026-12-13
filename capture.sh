#!/bin/sh
# The frame is stored in native USB orientation and decoded for the mounted screen.
set -eu
cd "$(dirname "$0")"
mkdir -p review/frames
exe="Agent Display.app/Contents/MacOS/AgentDisplay"
base="review/frames/$1"
"$exe" --capture "$base.jpg"
magick "$base.jpg" -rotate 90 -strip -depth 8 "PNG24:$base.png"
"$exe" --status | tee "$base.json"
