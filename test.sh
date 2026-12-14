#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
/usr/bin/clang -O2 -Wall -Wextra -fobjc-arc -framework Foundation -framework CoreGraphics -framework CoreText \
    -framework ImageIO -framework Accelerate -lsqlite3 Tests.m Board.m Agents.m Context.m Costs.m CodexMonitor.m -o build/tests
./build/tests
/usr/bin/xxd -i transparent.png | sed 's/^unsigned/static const unsigned/' > build/Transparent.h
/usr/bin/clang -Ibuild -Wall -Wextra -O2 -c Panel.c -o build/Panel.o
/usr/bin/clang -Wall -Wextra -O2 -fobjc-arc -framework Cocoa -framework CoreGraphics -framework CoreText \
    -framework IOKit -framework ImageIO -framework Accelerate -lsqlite3 Agents.m Context.m Costs.m CodexMonitor.m Board.m MenuTests.m build/Panel.o -o build/test-menu
./build/test-menu
if test -f review/Agent-Display-Review.html && command -v node >/dev/null; then node review/check.cjs; fi
./test-build.sh
