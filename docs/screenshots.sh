#!/bin/sh
# Rebuild the README examples without opening the USB device or reading sessions.
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
    '') ;;
    --motion) command -v ffmpeg >/dev/null || { echo "Install FFmpeg to regenerate the GIF." >&2; exit 1; } ;;
    *) echo "Usage: $0 [--motion]" >&2; exit 2 ;;
esac
mkdir -p build/doc-frames docs/images
/usr/bin/clang -I. -fobjc-arc -Wall -Wextra -O2 -framework Foundation -framework CoreText \
    -framework CoreGraphics -framework ImageIO -framework Accelerate -lsqlite3 Agents.m Context.m Costs.m Board.m \
    docs/screenshots.m -o build/screenshots
build/screenshots "$@"
if [ "${1:-}" = --motion ]; then
    ffmpeg -nostdin -hide_banner -loglevel error -y -framerate 15 -i build/doc-frames/%03d.png \
        -filter_complex 'scale=1200:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=none:diff_mode=rectangle' \
        -loop 0 docs/images/activity.gif
fi
