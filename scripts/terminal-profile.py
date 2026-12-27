#!/usr/bin/env python3
"""Print the flake's Terminal.app window-settings profile as an XML plist.

Terminal.app stores a profile as a dict under "Window Settings" in
com.apple.Terminal. Its colours and font are NSKeyedArchiver data, which
nobody can review or regenerate from a pasted blob, so this script builds them
from the values below, in the same shape Terminal writes itself (read off the
Clear Dark profile in this Mac's own preferences, 2026-12-01: an NSColor with
an NSRGB string and NSColorSpace 1, an NSFont with NSName, NSSize and
NSfFlags 16). hosts/common/home/terminal.nix runs it at build time and
scripts/terminal-defaults.sh applies the result; test/terminal checks that it
parses, holds every key, and that AppKit itself decodes the archives.

Palette: Warp's own default dark theme, github.com/warpdotdev/themes,
warp_bundled/warp_dark.yaml (blob 0e09a39b43e0907b2c66309eff136cfca9edc0a9,
last changed in commit 0c25023808ef683493c9404260844cb060a79c2f, 2022-05-05;
read from the repository on 2026-12-01). The accent #00c2ff is the cursor.

Performance, which the owner made a condition: the profile is OPAQUE. No
background blur, no transparency, no dimming of inactive windows, no
background image, line spacing 1 (a taller cell breaks the vertical box
drawing Claude Code and tmux borders use). A blur or a translucent background
is a compositor backdrop filter re-evaluated every frame the window changes;
an opaque window needs none, so the profile costs nothing beyond Terminal's
stock "Basic" rendering.
"""
import argparse
import plistlib
import sys

# Warp warp_dark.yaml, verbatim.
BACKGROUND = "#000000"
FOREGROUND = "#ffffff"
ACCENT = "#00c2ff"
NORMAL = {
    "Black": "#616161", "Red": "#ff8272", "Green": "#b4fa72", "Yellow": "#fefdc2",
    "Blue": "#a5d5fe", "Magenta": "#ff8ffd", "Cyan": "#d0d1fe", "White": "#f1f1f1",
}
BRIGHT = {
    "Black": "#8e8e8e", "Red": "#ffc4bd", "Green": "#d6fcb9", "Yellow": "#fefdd5",
    "Blue": "#c1e3fe", "Magenta": "#ffb1fe", "Cyan": "#e5e6fe", "White": "#feffff",
}
# Warp's accent at 40 percent over black: white text on the raw accent is 1.9:1,
# on this it is 9:1. Terminal draws the selection colour as an opaque fill.
SELECTION = "#004e66"

# The font is the strict-mono Nerd Font the flake installs (fonts.packages in
# hosts/common/default.nix): PostScript name read from the file's name table
# and confirmed through NSFont (isFixedPitch) on 2026-12-01.
FONT_NAME = "JetBrainsMonoNFM-Regular"
FONT_SIZE = 13.0

COLUMNS = 120
ROWS = 34
# Terminal's own profile version; the built-ins carry the same value, and a
# lower one would make Terminal migrate the profile.
PROFILE_VERSION = 2.09
# Large rather than unlimited: unlimited grows without bound in a session that
# runs for weeks, and tmux (history-limit 50000) keeps the real history.
SCROLLBACK_LINES = 100000


def _rgb(hex_color: str) -> tuple[float, float, float]:
    h = hex_color.lstrip("#")
    return tuple(int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))


def color_archive(hex_color: str, alpha: float = 1.0) -> bytes:
    """An NSColor as Terminal archives it."""
    r, g, b = _rgb(hex_color)
    # NSRGB is the components as decimal text, space separated, NUL ended.
    rgb = ("%.10g %.10g %.10g %.10g" % (r, g, b, alpha)).encode("ascii") + b"\x00"
    return plistlib.dumps({
        "$version": 100000,
        "$archiver": "NSKeyedArchiver",
        "$top": {"root": plistlib.UID(1)},
        "$objects": [
            "$null",
            {"NSRGB": rgb, "NSColorSpace": 1, "$class": plistlib.UID(2)},
            {"$classname": "NSColor", "$classes": ["NSColor", "NSObject"]},
        ],
    }, fmt=plistlib.FMT_BINARY)


def font_archive(name: str, size: float) -> bytes:
    """An NSFont as Terminal archives it."""
    return plistlib.dumps({
        "$version": 100000,
        "$archiver": "NSKeyedArchiver",
        "$top": {"root": plistlib.UID(1)},
        "$objects": [
            "$null",
            {"NSSize": float(size), "NSfFlags": 16, "NSName": plistlib.UID(2),
             "$class": plistlib.UID(3)},
            name,
            {"$classname": "NSFont", "$classes": ["NSFont", "NSObject"]},
        ],
    }, fmt=plistlib.FMT_BINARY)


def profile(name: str) -> dict:
    p = {
        "name": name,
        "type": "Window Settings",
        "ProfileCurrentVersion": PROFILE_VERSION,
        "columnCount": COLUMNS,
        "rowCount": ROWS,
        "Font": font_archive(FONT_NAME, FONT_SIZE),
        "FontAntialias": True,
        "FontWidthSpacing": 1.0,
        "FontHeightSpacing": 1.0,
        "BackgroundColor": color_archive(BACKGROUND),
        "TextColor": color_archive(FOREGROUND),
        "TextBoldColor": color_archive(FOREGROUND),
        "CursorColor": color_archive(ACCENT),
        "SelectionColor": color_archive(SELECTION),
        "CursorType": 0,
        "CursorBlink": False,
        "BlinkText": False,
        "UseBrightBold": False,
        # Opaque, undimmed, no image: see the module docstring.
        "BackgroundBlur": 0.0,
        "BackgroundBlurInactive": 0.0,
        "BackgroundAlphaInactive": 1.0,
        "BackgroundSettingsForInactiveWindows": False,
        # Option sends Meta: the tmux keys in hosts/common/home/tmux-keys.conf.
        "useOptionAsMetaKey": True,
        # Audible bell off; the visual one stays so a BEL (claude-attention)
        # still shows in an unfocused window.
        "Bell": False,
        "VisualBell": True,
        # 1 = close the window only if the shell exited cleanly (0 closes
        # always, 2 never; Pro.terminal in the app bundle carries 2).
        "shellExitAction": 1,
        "ShouldLimitScrollback": True,
        "ScrollbackLines": SCROLLBACK_LINES,
        # Terminal on macOS 27 answers COLORTERM=truecolor itself (measured in
        # a Terminal session, build 489.11); TERM stays the long-standing
        # xterm-256color, which every remote host and tmux knows.
        "TerminalType": "xterm-256color",
        # A tab and a window show the title they are given, which tmux sets
        # from the session and its active pane (tmux-panes.conf), and not the
        # command they run: three tabs read `tmux attach-session -t $0`, `$1`
        # and `$2` (2026-12-28). The names are the ones Terminal 489 holds in
        # its binary; its built-in profiles set none of them.
        "ShowActiveProcessInTitle": False,
        "ShowActiveProcessArgumentsInTitle": False,
        "ShowActiveProcessInTabTitle": False,
        "ShowActiveProcessArgumentsInTabTitle": False,
        "ShowShellCommandInTitle": False,
        "ShowCommandKeyInTitle": False,
        "ShowComponentsWhenTabHasCustomTitle": False,
    }
    ansi = [("ANSI%sColor", NORMAL), ("ANSIBright%sColor", BRIGHT)]
    for pattern, colors in ansi:
        for cname, hex_color in colors.items():
            p[pattern % cname] = color_archive(hex_color)
    return p


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--name", default="Warp Dark", help="profile name")
    args = ap.parse_args(argv)
    sys.stdout.buffer.write(plistlib.dumps(profile(args.name), fmt=plistlib.FMT_XML))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
