#!/usr/bin/env bash
# Removes every widget placed on the desktop (2026-09-26, the owner's request).
#
# macOS 27 keeps the desktop layout in Notification Center's container prefs:
# widgets.DesktopWidgetPlacementStorage, a nested binary plist whose
# NumberedDisplays list holds each display's placed items. Measured on
# the personal Mac: emptying that list, importing it through `defaults import` (so
# cfprefsd does not write its cached copy back) and restarting
# NotificationCenter removed the three placed widgets; Show Desktop then showed
# none. widgets.instances (the widgets' own data) is left alone, so nothing
# Notification Center itself uses is touched. The WindowManager
# StandardHideWidgets/StageManagerHideWidgets defaults (hosts/common/
# defaults.nix) keep a widget added later off the desktop in normal use.
#
# Idempotent: exits without writing or restarting anything when no widget is
# placed. The container is TCC-protected; without the terminal's Full Disk
# Access the read fails and this exits 0 with a note, like the other
# container writers in activation.
set -uo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

DOMAIN="$HOME/Library/Containers/com.apple.notificationcenterui/Data/Library/Preferences/com.apple.notificationcenterui"
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT

if ! defaults export "$DOMAIN" "$tmp" 2>/dev/null; then
  echo "  desktop-widgets: Notification Center prefs unreadable (Full Disk Access?) — skipped"
  exit 0
fi

placed=$(/usr/bin/python3 - "$tmp" <<'PY'
import plistlib, sys
p = sys.argv[1]
d = plistlib.load(open(p, "rb"))
blob = d.get("widgets", {}).get("DesktopWidgetPlacementStorage")
if not blob:
    print(0); sys.exit()
inner = plistlib.loads(blob)
n = sum(len(g.get("Items", []))
        for disp in inner.get("NumberedDisplays", [])
        for r in disp.get("Resolutions", [])
        for g in r.get("Groups", []))
if n:
    inner["NumberedDisplays"] = []
    d["widgets"]["DesktopWidgetPlacementStorage"] = plistlib.dumps(inner, fmt=plistlib.FMT_BINARY)
    plistlib.dump(d, open(p, "wb"), fmt=plistlib.FMT_BINARY)
print(n)
PY
) || { echo "  desktop-widgets: could not parse the widget layout — skipped"; exit 0; }

[ "${placed:-0}" -gt 0 ] || exit 0
if defaults import "$DOMAIN" "$tmp"; then
  killall NotificationCenter 2>/dev/null || true
  echo "  desktop-widgets: removed $placed widget(s) from the desktop"
fi
exit 0
