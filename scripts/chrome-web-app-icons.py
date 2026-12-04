#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow>=10", "numpy>=1.26"]
# ///
"""Render a dark macOS app icon for a Chrome web-app shim (2026-09-10).

Chrome builds every web-app shim's icon the same way: the site's own favicon
centred on a WHITE macOS plate. On a dark Dock that is five white cards in a
row of black ones, and for a site whose favicon is itself a full-bleed square
(Amplitude) it is a square inside a rounded square. This turns one source
favicon into the dark icon the rest of the Dock wears, with no per-app artwork
checked in and nothing fetched from the network:

  1. DE-PLATE. If the source carries its own opaque background (Amplitude's
     blue square, OneLens' near-white rounded card), unmix it: the plate colour
     is read from a ring of samples just inside the artwork's bounding box, and
     every pixel's distance from it becomes the glyph's alpha, its residue the
     glyph's colour. That recovers antialiased edges instead of key-punching
     them, so no plate-coloured fringe survives onto the dark plate.
  2. LIFT. Measure the remaining glyph against the plate it is going onto (WCAG
     relative luminance). Below MIN_CONTRAST it is invisible, so neutral line
     art (Enigma's black shield) is inverted, and a saturated mark (OneLens'
     dark teal) keeps its hue and gets its value raised to LIFT_VALUE. A mark
     that already carries its own contrast (Fastly's red) is left alone.
  3. PLATE. Compose on the macOS icon grid: the body is 824/1024 of the canvas
     with a 185.4/1024 corner radius, filled with the near-black vertical
     gradient the system's own dark icons use (measured off the Dock: #1F1F1F
     to #111111), a faint rim light so the edge reads against a black Dock, and
     the usual soft shadow.
  4. FIT. The glyph is fitted by the geometric mean of its bounding box rather
     than its longest side, so a tall thin mark (Looker's rings) lands at the
     same visual weight as a square one, capped at GLYPH_MAX so nothing spills.

Writes a complete .iconset directory (every size iconutil wants, each
downsampled from the 1024 render rather than from the source), which
chrome-web-app-icons.sh turns into app.icns.

  chrome-web-app-icons.py --src <png> --iconset <dir>
"""

import argparse
import pathlib

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

CANVAS = 1024
PLATE = 824 / 1024        # the macOS icon grid: body side, as a fraction
RADIUS = 185.4 / 1024     # and its corner radius
GLYPH_FIT = 0.70          # glyph size as sqrt(w*h) / plate side
GLYPH_MAX = 0.80          # ... never wider or taller than this
PLATE_TOP = (35, 35, 37)
PLATE_BOTTOM = (17, 17, 19)
MIN_CONTRAST = 3.0        # WCAG ratio below which a glyph gets lifted
LIFT_VALUE = 0.78         # the value a lifted chromatic mark is raised to

# iconutil's expected names, as (file size, name).
ICONSET = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]


def load(path):
    return np.asarray(Image.open(path).convert("RGBA"), dtype=np.float64) / 255.0


def content_box(a, threshold=0.8):
    ys, xs = np.nonzero(a[..., 3] > threshold)
    if len(xs) == 0:
        return None
    return int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max())


def deplate(a):
    """Unmix the source's own background plate, when it has one."""
    box = content_box(a)
    if box is None:
        return a
    x0, y0, x1, y1 = box
    inset = max(1, int(0.02 * max(x1 - x0, y1 - y0)))
    pts = []
    for t in np.linspace(0.25, 0.75, 9):
        px, py = int(x0 + t * (x1 - x0)), int(y0 + t * (y1 - y0))
        pts += [(x0 + inset, py), (x1 - inset, py), (px, y0 + inset), (px, y1 - inset)]
    samples = np.array([a[y, x] for x, y in pts])
    # A plate is an edge that is opaque all the way round and one flat colour.
    if (samples[:, 3] > 0.9).mean() < 0.9:
        return a
    plate = samples[:, :3].mean(axis=0)
    if np.abs(samples[:, :3] - plate).max() > 0.10:
        return a
    distance = np.linalg.norm(a[..., :3] - plate, axis=-1) * a[..., 3]
    spread = distance.max()
    if spread < 0.15:                      # a plate with nothing on it
        return a
    # Saturate slightly below the furthest pixel so the mark's core stays solid.
    alpha = np.clip(distance / (spread * 0.92), 0, 1)
    colour = plate + (a[..., :3] - plate) / np.maximum(alpha[..., None], 1e-3)
    return np.dstack([np.clip(np.nan_to_num(colour), 0, 1), alpha])


def relative_luminance(rgb):
    c = np.where(rgb <= 0.03928, rgb / 12.92, ((rgb + 0.055) / 1.055) ** 2.4)
    return 0.2126 * c[..., 0] + 0.7152 * c[..., 1] + 0.0722 * c[..., 2]


def contrast_ratio(a, b):
    hi, lo = max(a, b), min(a, b)
    return (hi + 0.05) / (lo + 0.05)


def lift(a, plate_luminance):
    """Raise a glyph that would disappear into a near-black plate."""
    rgb, alpha = a[..., :3], a[..., 3]
    mask = alpha > 0.35
    if not mask.any():
        return a
    luminance = relative_luminance(rgb)
    mean = float(np.average(luminance[mask], weights=alpha[mask]))
    if contrast_ratio(mean, plate_luminance) >= MIN_CONTRAST:
        return a
    value = rgb.max(axis=-1)
    saturation = np.where(value > 0, (value - rgb.min(axis=-1)) / np.maximum(value, 1e-6), 0)
    neutral = saturation < 0.18
    out = rgb.copy()
    out[neutral] = 1.0 - rgb[neutral]      # black line art becomes white line art
    chromatic = ~neutral
    if chromatic.any():
        want = np.maximum(value[chromatic], LIFT_VALUE)
        scale = (want / np.maximum(value[chromatic], 1e-6))[..., None]
        out[chromatic] = np.clip(rgb[chromatic] * scale, 0, 1)
    return np.dstack([out, alpha])


def plate_image(size):
    side = round(size * PLATE)
    offset = (size - side) // 2
    radius = round(size * RADIUS)

    column = Image.new("RGB", (1, side))
    for y in range(side):
        t = y / max(side - 1, 1)
        column.putpixel((0, y), tuple(
            round(PLATE_TOP[i] + (PLATE_BOTTOM[i] - PLATE_TOP[i]) * t) for i in range(3)))
    body = column.resize((side, side), Image.BILINEAR).convert("RGBA")

    # Supersampled so the squircle's edge and its rim light stay smooth.
    mask = Image.new("L", (side * 4, side * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, side * 4 - 1, side * 4 - 1], radius=radius * 4, fill=255)
    body.putalpha(mask.resize((side, side), Image.LANCZOS))

    rim = Image.new("RGBA", (side * 4, side * 4), (0, 0, 0, 0))
    ImageDraw.Draw(rim).rounded_rectangle(
        [2, 2, side * 4 - 3, side * 4 - 3], radius=radius * 4,
        outline=(255, 255, 255, 34), width=max(3, side // 170))
    body.alpha_composite(rim.resize((side, side), Image.LANCZOS))

    icon = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    drop = round(size * 0.012)
    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        [offset, offset + drop, offset + side, offset + side + drop],
        radius=radius, fill=(0, 0, 0, 90))
    icon.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(size * 0.014)))
    icon.alpha_composite(body, (offset, offset))
    return icon


def render(src):
    a = lift(deplate(load(src)),
             relative_luminance(np.array(
                 [(PLATE_TOP[i] + PLATE_BOTTOM[i]) / 2 / 255 for i in range(3)])))
    glyph = Image.fromarray((np.clip(a, 0, 1) * 255).round().astype(np.uint8), "RGBA")
    box = glyph.getchannel("A").point(lambda v: 255 if v > 24 else 0).getbbox()
    if box:
        glyph = glyph.crop(box)

    side = round(CANVAS * PLATE)
    w, h = glyph.size
    scale = min(GLYPH_FIT * side / (w * h) ** 0.5, GLYPH_MAX * side / max(w, h))
    glyph = glyph.resize((max(1, round(w * scale)), max(1, round(h * scale))), Image.LANCZOS)
    # Most of these favicons are small originals scaled well past their pixels.
    glyph = glyph.filter(ImageFilter.UnsharpMask(radius=CANVAS * 0.004, percent=90, threshold=2))

    icon = plate_image(CANVAS)
    icon.alpha_composite(glyph, ((CANVAS - glyph.width) // 2, (CANVAS - glyph.height) // 2))
    return icon


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--src", required=True, help="source icon (PNG with the site's mark)")
    ap.add_argument("--iconset", required=True, help="output .iconset directory")
    args = ap.parse_args()

    icon = render(args.src)
    out = pathlib.Path(args.iconset)
    out.mkdir(parents=True, exist_ok=True)
    for path in out.glob("*.png"):
        path.unlink()
    for size, name in ICONSET:
        rep = icon if size == CANVAS else icon.resize((size, size), Image.LANCZOS)
        rep.save(out / name)


if __name__ == "__main__":
    main()
