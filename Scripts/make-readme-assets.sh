#!/bin/bash
# Draws the README's pictures into docs/assets: each feature's keys as SVG and its animation as WebP.
# The keys come from a one-off `WindowQueue --render readme` process, so a running copy of the app
# is left alone. The animations need Google Chrome and Pillow 11 (`python3 -m pip install pillow`).
#
#   Scripts/make-readme-assets.sh [scene ...]
#
# With scene names it draws only those animations. `keys` draws only the keys.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=docs/assets
if [ $# -eq 0 ] || [ "$1" = keys ]; then
    swift build >/dev/null
    "$(swift build --show-bin-path)/WindowQueue" --render readme "$OUT"
    [ $# -eq 0 ] || exit 0
fi
"${PYTHON:-python3}" Scripts/readme-pictures/draw.py "$OUT" "$@"
