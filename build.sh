#!/bin/sh
set -eu
cd "$(dirname "$0")"
app="Agent Display.app"
mkdir -p build "$app/Contents/MacOS"
/usr/bin/xxd -i transparent.png | sed 's/^unsigned/static const unsigned/' > build/Transparent.h
/usr/bin/clang -Ibuild -Wall -Wextra -O2 -c Panel.c -o build/Panel.o
/usr/bin/clang -Wall -Wextra -O2 -fobjc-arc -framework Cocoa -framework CoreGraphics -framework CoreText \
  -framework IOKit -framework ImageIO -framework Accelerate -lsqlite3 Agents.m Context.m Costs.m CodexMonitor.m Board.m Main.m build/Panel.o -o build/AgentDisplay
/usr/bin/plutil -lint Info.plist
cp Info.plist "$app/Contents/Info.plist"
cp -f build/AgentDisplay "$app/Contents/MacOS/AgentDisplay.next"
mv -f "$app/Contents/MacOS/AgentDisplay.next" "$app/Contents/MacOS/AgentDisplay"
/usr/bin/codesign -s - --force "$app"
/usr/bin/codesign --verify --strict "$app"
