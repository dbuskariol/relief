#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$ROOT_DIR/Resources/AppIcon/Relief-1024.png"
ICONSET="$ROOT_DIR/Resources/AppIcon/Relief.iconset"
OUTPUT="$ROOT_DIR/Resources/AppIcon/Relief.icns"

[[ -f "$SOURCE" ]] || { printf 'Missing %s\n' "$SOURCE" >&2; exit 1; }
/bin/rm -rf "$ICONSET"
/bin/mkdir -p "$ICONSET"

for spec in \
  "16 icon_16x16.png" \
  "32 icon_16x16@2x.png" \
  "32 icon_32x32.png" \
  "64 icon_32x32@2x.png" \
  "128 icon_128x128.png" \
  "256 icon_128x128@2x.png" \
  "256 icon_256x256.png" \
  "512 icon_256x256@2x.png" \
  "512 icon_512x512.png" \
  "1024 icon_512x512@2x.png"
do
  size="${spec%% *}"
  name="${spec#* }"
  /usr/bin/sips -z "$size" "$size" "$SOURCE" --out "$ICONSET/$name" >/dev/null
done

/usr/bin/iconutil -c icns "$ICONSET" -o "$OUTPUT"
/bin/rm -rf "$ICONSET"
printf 'Built %s\n' "$OUTPUT"

