#!/usr/bin/env bash
# Set the desktop wallpaper to a still image on every desktop/display.
#
# The legacy System Events AppleScript API is exactly what still images need,
# so that is all this uses. Measured on macOS 27 (the personal Mac, 2026-09-20, index
# restored in the same command): one call flips
# com.apple.wallpaper's Index.plist from Type "linked" / Provider "default" to
# Type "idle"/"individual" with Provider "com.apple.wallpaper.choice.image", so
# it really does reach WallpaperKit and is not merely writing a legacy key.
# The aerial counterpart this used to name was deleted the same day: it wrote
# its Choices into `<top>.Desktop.Content`, a subtree macOS 27's index does not
# have, so it had been a silent no-op on every switch.
#
# Usage: set-image-wallpaper.sh <image-path> [--generate-solid RRGGBB | --generate-black]
#
#   --generate-solid RRGGBB  If <image-path> does not exist, write a solid PNG
#                     of that colour there first (via /usr/bin/python3 stdlib).
#   --generate-black  The same with 000000 (kept for older callers).
#
# Called by shared activation on every switch with a colour-named file,
# ~/Pictures/Wallpapers/solid-<RRGGBB>.png, so changing the colour writes a new
# file instead of reusing a stale one. 2026-10-15: both Macs request 000000;
# the menu bar may remain #202020 under Reduce Transparency (measured on
# the personal Mac, 2026-09-26), but the desktop itself is black. Idempotent; exits 0 on TCC denial so
# activation never fails on it (grant the terminal Automation > System Events
# if the wallpaper doesn't change).

set -uo pipefail

IMG="${1:?image path required}"
COLOR=""
case "${2:-}" in
  --generate-black) COLOR=000000 ;;
  --generate-solid) COLOR="${3:-}" ;;
esac
case "$COLOR" in
  ""|[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) ;;
  *) echo "  Wallpaper colour must be RRGGBB, got: $COLOR — skipping"; exit 0 ;;
esac

if [ ! -f "$IMG" ] && [ -n "$COLOR" ]; then
  mkdir -p "$(dirname "$IMG")"
  /usr/bin/python3 - "$IMG" "$COLOR" <<'PY'
import struct, sys, zlib

path, hexcolor = sys.argv[1], sys.argv[2]
rgb = bytes.fromhex(hexcolor)
w = h = 64  # solid colour; size is irrelevant, macOS scales it

def chunk(tag, data):
    return (struct.pack(">I", len(data)) + tag + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

raw = b"".join(b"\x00" + rgb * w for _ in range(h))  # RGB rows, filter 0
png = (b"\x89PNG\r\n\x1a\n"
       + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
       + chunk(b"IDAT", zlib.compress(raw, 9))
       + chunk(b"IEND", b""))
with open(path, "wb") as f:
    f.write(png)
print(f"  Generated #{hexcolor} wallpaper at {path}")
PY
fi

if [ ! -f "$IMG" ]; then
  echo "  Wallpaper image not found: $IMG — skipping"
  exit 0
fi

# The path travels as an argument (2026-12-13): pasted into the AppleScript
# source, a quote or a backslash in it ended the string and ran as script.
# SC_OSASCRIPT is the seam test/arg-parsing/applescript-args.sh uses.
if "${SC_OSASCRIPT:-/usr/bin/osascript}" -e 'on run argv' \
     -e 'tell application "System Events" to set picture of every desktop to POSIX file (item 1 of argv)' \
     -e 'end run' "$IMG" >/dev/null 2>&1; then
  echo "  Wallpaper set to $IMG"
else
  echo "  WARNING: could not set wallpaper (System Events Automation not granted"
  echo "           to this terminal?) — set it once manually or grant and re-run."
fi

exit 0
