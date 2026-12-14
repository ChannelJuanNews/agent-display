#!/bin/sh
set -eu
cd "$(dirname "$0")"

print_build_usage() {
    printf '%s\n' 'Usage: ./build.sh [--build-only]' \
        '  No arguments   Update Agent Display.app in this checkout.' \
        '  --build-only   Verify a separate copy in build/Agent Display.app.'
}

# Validate the entire command before touching either bundle.
case "$#:${1-}" in
    0:) isolated=false ;;
    1:--build-only) isolated=true ;;
    1:--help|1:-h) print_build_usage; exit 0 ;;
    *) print_build_usage >&2; exit 2 ;;
esac

work=build
app="Agent Display.app"
if "$isolated"; then
    target="build/$app"
    if [ -L build ] || [ -L "$target" ] || [ "$target" -ef "$app" ] ||
       { [ -e "$target" ] && [ ! -f "$target/Contents/MacOS/AgentDisplay" ]; }; then
        echo "Cannot safely replace the test build at $target" >&2
        exit 1
    fi
    mkdir -p build
    work=$(mktemp -d build/.agent-display.XXXXXXXX)
    clean_build_stage() {
        if [ -d "$work/previous.app" ] && [ ! -e "$target" ]; then
            mv "$work/previous.app" "$target" || return 1
        fi
        rm -rf "$work"
    }
    trap clean_build_stage EXIT
    trap 'exit 1' HUP INT TERM
    app="$work/$app"
fi

/usr/bin/plutil -lint Info.plist
mkdir -p "$work"
/usr/bin/xxd -i transparent.png | sed 's/^unsigned/static const unsigned/' > "$work/Transparent.h"
/usr/bin/clang -I"$work" -Wall -Wextra -O2 -c Panel.c -o "$work/Panel.o"
/usr/bin/clang -Wall -Wextra -O2 -fobjc-arc -framework Cocoa -framework CoreGraphics -framework CoreText \
  -framework IOKit -framework ImageIO -framework Accelerate -lsqlite3 Agents.m Context.m Costs.m CodexMonitor.m Board.m Main.m "$work/Panel.o" -o "$work/AgentDisplay"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
cp -f "$work/AgentDisplay" "$app/Contents/MacOS/AgentDisplay.next"
mv -f "$app/Contents/MacOS/AgentDisplay.next" "$app/Contents/MacOS/AgentDisplay"
/usr/bin/codesign -s - --force "$app"
/usr/bin/codesign --verify --strict "$app"

if "$isolated"; then
    # Publish only a signed, verified candidate. A failed build leaves the
    # previous test copy and everything used by restart.sh in place.
    if [ -d "$target" ]; then mv "$target" "$work/previous.app"; fi
    mv "$app" build/
    app=$target
fi
printf 'Built and verified %s\n' "$app"
