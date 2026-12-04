#!/usr/bin/env bash
# finder-view-defaults: Finder's default LIST VIEW at the large icon size --
# the 32 px thumbnail rows Cmd+Plus produces in a list-view window -- for
# every folder that has no saved view of its own. Run on every switch by
# hosts/common/home/finder.nix (as the user; Finder reads these at launch,
# so Finder is relaunched only when something actually changed) and by hand
# as `finder-view-defaults`; `--reset-saved` also drops every folder's own
# saved list view (see below) so the default applies everywhere, which
# home/finder.nix does once per host. FINDER_LIST_ICON_SIZE overrides the size (16 is
# Finder's stock value); FINDER_LIST_TEXT_SIZE sets the text size too, and
# is unset on purpose: measured 2026-09-07 on macOS 27, the zoomed rows keep
# the 13 pt text and only the icon grows, so that is what "default" means.
#
# WHY A SCRIPT AND NOT system.defaults. Finder keeps every View Options value
# in nested dicts inside com.apple.finder -- FK_StandardViewSettings (with
# ListViewSettings, ExtendedListViewSettingsV2 for search results and smart
# folders, IconViewSettings), its legacy twin StandardViewSettings, which
# macOS 27 still writes alongside it, and the FK_DefaultListViewSettings
# template -- and `defaults write` replaces a top-level key whole. Declaring
# the key from Nix would mean declaring every column width and sort order too,
# and freezing them; nix-darwin has no typed option for any of it. So this
# reads the live dicts through cfprefsd (`defaults export`), changes iconSize
# in each list-view dict, and writes each top-level key back in full, so
# nothing else in it moves. Never edit the plist file in place: cfprefsd holds
# a cache and Finder writes from that on quit, which silently reverts the file.
#
# Folders you have already opened keep the view saved in their own .DS_Store
# (icon size included); Cmd+Plus once in such a window, or View > Show View
# Options > "Use as Defaults", brings them in line. Nothing here deletes a
# .DS_Store: the Desktop's holds its icon positions.
#
# EVERY macOS TOOL IS NAMED BY ABSOLUTE PATH (2026-09-12; scripts/lib/paths.sh
# carries the rule). home-manager's activate script, which runs this on every
# switch, replaces PATH with a store-only set: `defaults` and `killall` were
# bare, so neither was on PATH and the run printed "WARNING: could not read
# com.apple.finder" on every switch while changing nothing.
#
#   finder-view-defaults            apply (the switch's mode)
#   finder-view-defaults --check    report only: never writes, never relaunches
#                                   Finder. Exit 0 either way.
set -euo pipefail
DOMAIN=com.apple.finder
DEFAULTS=/usr/bin/defaults
KILLALL=/usr/bin/killall
ICON="${FINDER_LIST_ICON_SIZE:-32}"
TEXT="${FINDER_LIST_TEXT_SIZE:-}"
CHECK=0
RESET=0
case "${1:-}" in
  --check) CHECK=1 ;;
  --reset-saved) RESET=1 ;;
  "") ;;
  *) echo "finder-view-defaults: unknown argument ${1}" >&2; exit 2 ;;
esac

patch_key() {  # patch_key <top-level key>: prints the patched dict as XML, or exits 3 (absent) / 4 (already right)
  "$DEFAULTS" export "$DOMAIN" - 2>/dev/null | /usr/bin/python3 -c '
import plistlib, re, sys
top, icon, text = sys.argv[1], int(sys.argv[2]), sys.argv[3]
d = plistlib.loads(sys.stdin.buffer.read())
val = d.get(top)
if not isinstance(val, dict):
    sys.exit(3)
targets = [val] if top == "FK_DefaultListViewSettings" else \
          [v for k, v in val.items() if k in ("ListViewSettings", "ExtendedListViewSettingsV2") and isinstance(v, dict)]
changed = False
for t in targets:
    if t.get("iconSize") != icon:
        t["iconSize"] = icon; changed = True
    if text and t.get("textSize") != int(text):
        t["textSize"] = int(text); changed = True
if not changed:
    sys.exit(4)
xml = plistlib.dumps(val, fmt=plistlib.FMT_XML).decode()
# defaults(1) takes the value as a property-list fragment: keep the <dict> only.
m = re.search(r"<dict>.*</dict>", xml, re.S)
sys.stdout.write(m.group(0) if m else "")
' "$1" "$ICON" "$TEXT"
}

changed=0
# ICloudViewSettings, NetworkViewSettings and TrashViewSettings are the
# views of the iCloud Drive root, Network and the Trash, which Finder keeps
# here instead of in a .DS_Store (2026-09-19: the iCloud root opened small
# in a fresh window after every .DS_Store was gone, and this key said 16).
for top in FK_StandardViewSettings StandardViewSettings FK_DefaultListViewSettings \
           ICloudViewSettings NetworkViewSettings TrashViewSettings; do
  if xml="$(patch_key "$top")"; then
    # The same `[ -n "$xml" ]` guard apply mode uses, so --check cannot report
    # "would set" where a real run would print the failure line below: an empty
    # patch means the python step produced nothing to write.
    if [ "$CHECK" -eq 1 ] && [ -n "$xml" ]; then
      echo "  Finder $top: would set list-view icon size -> $ICON${TEXT:+, text size -> $TEXT}"
      changed=$((changed + 1))
    elif [ "$CHECK" -eq 1 ]; then
      echo "  WARNING: could not build the patch for $DOMAIN $top" >&2
    elif [ -n "$xml" ] && "$DEFAULTS" write "$DOMAIN" "$top" "$xml"; then
      echo "  Finder $top: list-view icon size -> $ICON${TEXT:+, text size -> $TEXT}"
      changed=$((changed + 1))
    else
      echo "  WARNING: could not write $DOMAIN $top" >&2
    fi
  else
    case $? in
      3) echo "  Finder $top: not present yet (Finder has never saved it); skipped" ;;
      4) : ;;   # already at the requested size
      *) echo "  WARNING: could not read $DOMAIN $top" >&2 ;;
    esac
  fi
done

# --reset-saved: the default above reaches only folders Finder has never
# shown. A folder it HAS shown keeps its own list view in its .DS_Store (the
# lsvC/lsvp records), and Cmd+Minus in any window saves 16 there for good,
# so "large everywhere" needs those records gone once (2026-09-19: the iCloud
# root and both Drive roots opened small although the default was 32; with
# their .DS_Store removed every root opened large, and Finder rewrote the
# root's .DS_Store at 32 on the next view). Costs only saved icon positions
# and window sizes. Runs over the content roots and the clouds, never
# ~/Library, and by absolute paths: the activation PATH is store-only.
if [ "$RESET" -eq 1 ]; then
  _LIBDIR="$(dirname "$(/usr/bin/readlink -f "${BASH_SOURCE[0]}")")/lib"
  # shellcheck disable=SC1091
  [ -f "$_LIBDIR/paths.sh" ] && . "$_LIBDIR/paths.sh" && sc_load_paths
  removed=0
  for r in "$HOME/Github" "$HOME/Downloads" "$HOME/Pictures" "$HOME/Movies" "$HOME/Music" \
           "$HOME/Public" "$HOME/Applications" "${SC_ICLOUD:-}" "${SC_PERSONAL_MY_DRIVE:-}" \
           "${SC_WORK_MY_DRIVE:-}" /Applications; do
    [ -n "$r" ] && [ -d "$r" ] || continue
    n=$(/usr/bin/find "$r" -name .DS_Store -type f -print -delete 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    removed=$((removed + n))
  done
  /usr/bin/find "$HOME" -maxdepth 1 -name .DS_Store -type f -delete 2>/dev/null || true
  echo "  Finder: removed $removed saved folder views; every folder now opens at the list-view default"
  changed=$((changed + 1))
fi

if [ "$changed" -gt 0 ]; then
  if [ "$CHECK" -eq 1 ]; then
    echo "  (--check: nothing written, Finder not relaunched)"
  else
    "$KILLALL" Finder 2>/dev/null || true
    echo "  Finder relaunched (it reads view defaults at launch)"
  fi
fi
exit 0
