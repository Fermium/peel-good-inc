#!/bin/sh
# Render at 3840x2160 using the larger recordings in assets-4k/.
# Usage: ./render-4k.sh renders/video-4k.mp4
set -eu
[ $# -eq 1 ] || { echo "usage: $0 out.mp4" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$(dirname "$1")"
out=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
# index.html names the files in assets/, so render a temporary copy with the larger ones swapped in.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -R "$here/index.html" "$here/hyperframes.json" "$here/meta.json" "$here/package.json" "$here/assets" "$tmp"/
cp "$here"/assets-4k/*.mp4 "$tmp/assets/"
cd "$tmp"
npm run render -- --resolution 4k --quality high --output "$out"
