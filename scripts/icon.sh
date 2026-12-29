#!/bin/sh
# Redraws native/Bloodesk.icns from the widget's own liquid.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Bloodesk.iconset"
clang -O2 -fobjc-arc scripts/icon.m native/bloodesk_liquid.m -framework AppKit -o "$tmp/icon"
"$tmp/icon" "$tmp/Bloodesk.iconset"
iconutil -c icns "$tmp/Bloodesk.iconset" -o native/Bloodesk.icns
echo "Drew native/Bloodesk.icns"
