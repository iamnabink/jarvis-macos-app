#!/usr/bin/env bash
#
# Render the app icon from its SVG masters.
#
#   ./Icon/build-icons.sh
#
# Sources (edit these, never the outputs):
#   Icon/icon.svg        full detail — 40px and up
#   Icon/icon-small.svg  reduced marks — 32px and below
#
# Outputs (committed, so this only needs re-running when a master changes):
#   Resources/AppIcon.icns  picked up automatically by ./build.sh
#   Icon/icon-1024.png      full-bleed artwork, for the README
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

python3 -c 'import cairosvg, PIL' 2>/dev/null \
    || { echo "needs cairosvg and Pillow — pip3 install cairosvg Pillow" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

render() {  # render <src.svg> <size> <out.png>
    python3 -c "
import cairosvg, sys
cairosvg.svg2png(url=sys.argv[1], write_to=sys.argv[3],
                 output_width=int(sys.argv[2]), output_height=int(sys.argv[2]))
" "$1" "$2" "$3"
}

echo "  · Icon/icon-1024.png"
render Icon/icon.svg 1024 Icon/icon-1024.png

# macOS insets icon artwork inside the canvas — 824/1024 of the square, centred
# — so it lines up with every other icon in Finder and the Dock. Rendering the
# master at 824 into a transparent 1024 canvas reproduces that grid.
echo "  · Resources/AppIcon.icns"
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
inset() {  # inset <canvas-size> <out.png>
    local canvas=$1 out=$2 art src=Icon/icon.svg
    art=$(python3 -c "print(round($canvas * 824 / 1024))")
    [ "$art" -le 32 ] && src=Icon/icon-small.svg
    render "$src" "$art" "$WORK/art.png"
    python3 -c "
import sys
from PIL import Image
canvas, out = int(sys.argv[1]), sys.argv[3]
art = Image.open(sys.argv[2]).convert('RGBA')
bg = Image.new('RGBA', (canvas, canvas), (0, 0, 0, 0))
bg.paste(art, ((canvas - art.width) // 2, (canvas - art.height) // 2), art)
bg.save(out)
" "$canvas" "$WORK/art.png" "$out"
}
for s in 16 32 128 256 512; do
    inset "$s"         "$ICONSET/icon_${s}x${s}.png"
    inset "$((s * 2))" "$ICONSET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns

echo "  ✓ icon built — rebuild the app with ./build.sh to pick it up"
