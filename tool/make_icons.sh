#!/bin/sh
# Regenerates the macOS and Windows app icons from assets/icon/icon.svg.
# Needs rsvg-convert (librsvg) and magick (ImageMagick 7): brew install librsvg imagemagick
set -eu
cd "$(dirname "$0")/.."

svg=assets/icon/icon.svg
mac=macos/Runner/Assets.xcassets/AppIcon.appiconset
ico=windows/runner/resources/app_icon.ico
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for size in 16 32 64 128 256 512 1024; do
  rsvg-convert -w "$size" -h "$size" "$svg" -o "$mac/app_icon_$size.png"
done

# Windows icons fill their square, so drop the macOS-style margin (the tile spans 100..924 of 1024).
# PNG-compress only the 256 px entry: older Windows shell code reads the small ones only as BMP.
for size in 16 24 32 48 64 128 256; do
  rsvg-convert -w 1024 -h 1024 "$svg" | magick - -crop 824x824+100+100 +repage \
    -filter Lanczos -resize "${size}x${size}" "PNG32:$tmp/$size.png"
done
magick -define icon:png-compression-size=256 "$tmp/16.png" "$tmp/24.png" "$tmp/32.png" "$tmp/48.png" "$tmp/64.png" "$tmp/128.png" "$tmp/256.png" "$ico"
