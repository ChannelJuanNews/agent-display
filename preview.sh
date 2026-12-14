#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
/usr/bin/clang -fobjc-arc -Wall -Wextra -O2 -framework Foundation -framework CoreText -framework CoreGraphics -framework ImageIO -framework Accelerate -lsqlite3 Agents.m Context.m Costs.m Board.m preview.m -o build/preview
build/preview
