#!/usr/bin/env python3
"""icns-pack OUT.icns SIZE=FILE.png ...

Writes an Apple icon file from PNGs of the sizes given (16, 32, 64, 128, 256,
512, 1024). For the identity apps' build (hosts/common/identity-apps.nix):
/usr/bin/iconutil is not there inside a Nix build, and the container is small
enough to write: "icns", the total length, then one entry per image, each a
four-letter type, its length and the PNG as it is.

The types are the ones `iconutil -c icns` writes for an .iconset on macOS 27
(read back 2026-12-28 from a file it made: ic12 ic07 ic13 ic08 ic04 ic14 ic09
ic05 ic11 ic10 and the table of contents). A size has one entry per role it
plays: 32 pixels is both "32" and "16 at 2x". The two smallest are written as
PNG under icp4 and icp5, which macOS reads; iconutil's ic04 and ic05 hold a
packed format this does not write. `sips` and `iconutil -c iconset` both read
the result back (same date).
"""
import struct
import sys

# size in pixels -> the entry types that hold it
TYPES = {
    16: ["icp4"],
    32: ["icp5", "ic11"],
    64: ["ic12"],
    128: ["ic07"],
    256: ["ic08", "ic13"],
    512: ["ic09", "ic14"],
    1024: ["ic10"],
}
PNG = b"\x89PNG\r\n\x1a\n"


def main(argv):
    if len(argv) < 3:
        sys.stderr.write(__doc__)
        return 64
    out, entries = argv[1], []
    for arg in argv[2:]:
        size, _, path = arg.partition("=")
        if not size.isdigit() or int(size) not in TYPES or not path:
            sys.stderr.write("icns-pack: not SIZE=FILE with a size it knows: %s\n" % arg)
            return 64
        with open(path, "rb") as fh:
            data = fh.read()
        if not data.startswith(PNG):
            sys.stderr.write("icns-pack: not a PNG: %s\n" % path)
            return 1
        # The picture's own header must say the size it is filed under.
        width, height = struct.unpack(">II", data[16:24])
        if width != int(size) or height != int(size):
            sys.stderr.write("icns-pack: %s is %dx%d, not %s\n" % (path, width, height, size))
            return 1
        for kind in TYPES[int(size)]:
            entries.append((kind, data))
    body = b"".join(kind.encode("ascii") + struct.pack(">I", len(data) + 8) + data for kind, data in entries)
    with open(out, "wb") as fh:
        fh.write(b"icns" + struct.pack(">I", len(body) + 8) + body)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
