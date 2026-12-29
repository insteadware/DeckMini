#!/bin/bash
# Regenerate Resources/DeckMini.icns and Resources/DeckMini-icon.png.
# Dev tool only; the app itself never runs scripts.
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/DeckMini.iconset"
CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$WORK/cache}" \
  swiftc -O scripts/generate-icon.swift -o "$WORK/render"
"$WORK/render" "$WORK/icon-1024.png" "$WORK/DeckMini.obj"
mkdir -p dist
zip -qj "$WORK/DeckMini-model.zip" "$WORK/DeckMini.obj" "$WORK/DeckMini.mtl"
cp "$WORK/DeckMini-model.zip" dist/

# iconutil needs these exact names. The plain 16 and 32 pixel images are left out on purpose: macOS 26
# can't recognise the rounded shape in them and puts the icon in a grey frame. It scales down the
# sharper @2x images instead.
for size in 16 32 128 256 512; do
  if (( size >= 128 )); then
    sips -z "$size" "$size" "$WORK/icon-1024.png" --out "$WORK/DeckMini.iconset/icon_${size}x${size}.png" >/dev/null
  fi
  sips -z "$((size * 2))" "$((size * 2))" "$WORK/icon-1024.png" --out "$WORK/DeckMini.iconset/icon_${size}x${size}@2x.png" >/dev/null
done

# Keep rendered pixels and color management, omit EXIF and text metadata.
python3 - "$WORK/icon-1024.png" "$WORK/DeckMini.iconset"/*.png <<'PY'
from pathlib import Path
import struct
import sys

for name in sys.argv[1:]:
    path = Path(name)
    data = path.read_bytes()
    result = bytearray(data[:8])
    offset = 8
    while offset < len(data):
        length, kind = struct.unpack_from(">I4s", data, offset)
        end = offset + 12 + length
        if kind not in {b"eXIf", b"iTXt", b"tEXt", b"zTXt", b"tIME"}:
            result.extend(data[offset:end])
        offset = end
    path.write_bytes(result)
PY

# Use iconutil rather than assembling the file by hand: Finder shows PNG data in the older icp4 and
# icp5 records as coloured noise.
iconutil -c icns "$WORK/DeckMini.iconset" -o Resources/DeckMini.icns
echo "Wrote Resources/DeckMini.icns"

cp "$WORK/icon-1024.png" Resources/DeckMini-icon.png
echo "Wrote Resources/DeckMini-icon.png"
