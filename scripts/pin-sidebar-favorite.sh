#!/usr/bin/env bash
# Pin a folder into the Finder sidebar's Favorites (idempotent). A same-named
# favorite whose bookmark is dead, or which resolves to a different real path,
# is replaced in place.
#
# Usage: pin-sidebar-favorite.sh <display-name> <absolute-path>
#        pin-sidebar-favorite.sh --remove <display-name>
#
# Why not mysides: the nixpkgs build is x86_64-only and this fleet is Apple
# Silicon without Rosetta ("Bad CPU type in executable"). The LSSharedFileList
# API it wraps still works on macOS 27, so call it directly through a
# uv-provided pyobjc. Offline-friendly after the first run (uv caches the
# wheel); a fresh machine without the cache just skips (best-effort).
#
# Called from the Drive host's activation (the work host's folder) to
# pin Google Drive's "Shared drives"; runnable by hand for anything else.

set -uo pipefail
export PATH="/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:$HOME/.local/bin:/usr/bin:/bin:$PATH"

MODE=pin
if [ "${1:-}" = "--remove" ]; then
  MODE=remove
  NAME="${2:?display name required}"
  TARGET=""
else
  NAME="${1:?display name required}"
  TARGET="${2:?absolute path required}"
fi

[ "$MODE" = remove ] || [ -d "$TARGET" ] || { echo "  sidebar: target missing, skipping: $TARGET"; exit 0; }
command -v uv >/dev/null 2>&1 || { echo "  sidebar: uv not available, skipping"; exit 0; }

# UV_HTTP_TIMEOUT bounds the first, uncached run on a fresh Mac (index
# lookup, wheel or CPython download): a stalled network must fail this
# best-effort pin, not park the switch -- `|| true` covers a failure, not a hang.
UV_HTTP_TIMEOUT="${UV_HTTP_TIMEOUT:-30}" uv run --quiet --with pyobjc-framework-CoreServices python3 - "$MODE" "$NAME" "$TARGET" <<'PY' || true
import os, sys
from CoreServices import (LSSharedFileListCreate, LSSharedFileListInsertItemURL,
                          LSSharedFileListCopySnapshot, LSSharedFileListItemCopyDisplayName,
                          LSSharedFileListItemCopyResolvedURL, LSSharedFileListItemRemove,
                          kLSSharedFileListFavoriteItems, kLSSharedFileListItemLast,
                          kLSSharedFileListItemBeforeFirst)
from Foundation import NSURL

mode, name, path = sys.argv[1:]
lst = LSSharedFileListCreate(None, kLSSharedFileListFavoriteItems, None)
snap, _ = LSSharedFileListCopySnapshot(lst, None)
prev = None
removed = 0
for item in snap:
    if LSSharedFileListItemCopyDisplayName(item) == name:
        if mode == "remove":
            LSSharedFileListItemRemove(lst, item)
            removed += 1
            continue
        # Same-named item already pinned. Healthy -> nothing to do. Broken ->
        # replace IN PLACE: sidebar items are BOOKMARKS to the original inode,
        # so the stock "Documents" favorite dies with "original item can't be
        # found" the moment the real directory becomes a cloud-tree symlink
        # (both hosts do that). 0x03 = no UI, no volume mounting.
        # Since 2026-09-06 a same-named favorite that points SOMEWHERE ELSE is
        # retargeted too (compared by real path, so a favorite that resolves
        # through a home symlink to the same cloud folder is left alone): the
        # stock "Downloads" favorite must show the Drive folder the inbox is
        # swept into, not the inbox.
        url, _err = LSSharedFileListItemCopyResolvedURL(item, 0x03, None)
        current = url.path() if url is not None else None
        if current is not None and os.path.exists(current) \
                and os.path.realpath(current) == os.path.realpath(path):
            sys.exit(0)
        LSSharedFileListItemRemove(lst, item)
        after = prev if prev is not None else kLSSharedFileListItemBeforeFirst
        LSSharedFileListInsertItemURL(lst, after, None, None,
                                      NSURL.fileURLWithPath_(path), None, None)
        why = "stale bookmark" if current is None or not os.path.exists(current) else f"was {current}"
        print(f"  Finder sidebar: repaired {name} ({why})")
        sys.exit(0)
    prev = item
if mode == "remove":
    if removed:
        print(f"  Finder sidebar: removed {name}")
    sys.exit(0)
LSSharedFileListInsertItemURL(lst, kLSSharedFileListItemLast, None, None,
                              NSURL.fileURLWithPath_(path), None, None)
print(f"  Finder sidebar: added {name}")
PY
exit 0
