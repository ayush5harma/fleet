#!/usr/bin/env bash
# Gives every declared Chrome web-app shim the dark icon the rest of the Dock
# wears, and keeps it there (2026-09-10).
#
# Chrome renders a web app's icon as the site's favicon on a WHITE macOS plate.
# On this Mac's Dock -- pitch-black wallpaper, dark system icons either side --
# that is a row of white cards, and where the favicon is itself a full-bleed
# square (Amplitude's blue tile) it reads as a square inside a rounded square.
# scripts/chrome-web-app-icons.py re-renders one source favicon onto the dark
# plate; this installs the result as the bundle's CUSTOM FINDER ICON, the
# Icon\r resource-fork file at the bundle's root plus the has-custom-icon bit
# in its Finder info, written through NSWorkspace's own setIcon:forFile:.
#
# WHY NOT Contents/Resources/app.icns, which is where the icon nominally
# lives. Measured on Chrome 152, 2026-09-10, and each of the three reasons is
# on its own decisive:
#   - Chrome REWRITES a shim whose Contents is not what it would have written,
#     at the next launch of that web app: twice in a row, replacing app.icns
#     put the white icon back within a second of clicking the tile, and the
#     dark one only came back at the next switch. Leaving Contents alone is
#     what stops that, and a shim untouched since Chrome wrote it was never
#     rebuilt in the same test.
#   - A shim is ad-hoc signed with the kill and restrict flags
#     (flags=0x10a02), so a bundle whose sealed resources no longer match is
#     killed at exec rather than warned about -- editing app.icns means
#     re-signing the bundle on every switch to keep it launchable at all.
#   - The custom icon sits OUTSIDE Contents, so it seals nothing and breaks
#     nothing: with it attached, `codesign -v` still passes and the shim still
#     launches into its own window. (`codesign -v --strict` reports the
#     resource fork as detritus, and codesign refuses to re-sign such a bundle
#     -- which is exactly why nothing here re-signs. Chrome builds a
#     replacement shim in its own Temp directory and signs it there, so its
#     rebuilds are unaffected; a rebuild that replaces the whole bundle takes
#     the custom icon with it, and the agent below puts it back.)
#
# Chrome does replace whole bundles, and not only at a switch: on 2026-11-10
# at 00:53 Chrome's own profile rewrote the stored icons of Looker and
# Operations Dashboard (Manifest Resources, same second) and rebuilt both
# shims, and the two tiles stayed white on the Dock until the next switch.
# So the work host runs this as the chrome-web-app-icons launchd agent
# (the work host's home.nix) with --watch: it fires when an
# entry of the shims folder changes, which is what a rebuild is (the new
# bundle is moved in from Chrome's Temp), waits a few seconds for Chrome to
# finish the batch, and re-attaches the icon the last switch rendered (the
# cached .icns) to every declared shim that lost it. It never renders: TCC
# keeps a launchd job out of Chrome's profile (--reattach below). So a new
# favicon Chrome fetched shows on the Dock after the next switch, dark either
# way. Its own work never changes that folder's entries (the Icon\r file is
# written inside a bundle), so it does not re-trigger itself.
#
# The source is the favicon CHROME ITSELF downloaded --
# <profile>/Web Applications/Manifest Resources/<app id>/Icons/<n>.png, largest
# size -- so nothing is fetched over the network and no artwork is checked in:
# the source exists exactly when the shim does, because Chrome writes both. If
# that store is gone the shim's own app.icns is unpacked and used instead (the
# renderer lifts the mark off whatever plate it is on, white or dark alike).
#
# One exception, declared per app by the host (2026-11-04): artwork named by
# an https url and pinned by sha256 in /etc/system-config/chrome-web-app-icons.tsv
# is rendered instead. Looker's pages serve the employer's whitelabel favicon,
# so Chrome stored that, and Looker's own mark was in Chrome's cache only at
# 32 px, visibly soft on the Dock. The file is fetched once into
# <cache>/sources/<sha256>.png; a failed fetch or a wrong hash falls back to
# the favicon with a NOTE.
#
# Everyday cost is one sha256 per app: the stamp under
# ~/.cache/system-config/chrome-web-app-icons records the hash of the resource
# fork this script wrote, and a bundle still carrying it is left alone. When it
# does not match, the cached .icns is reused if the favicon has not changed, so
# only a changed favicon (or a changed renderer) runs the renderer at all.
#
# Always exits 0: a rebuild never fails over an icon.
#
# Usage: chrome-web-app-icons.sh <name> [<name>...]     (the shim names, no .app)
#        chrome-web-app-icons.sh --watch     (the agent: every app in
#                                             chrome-web-apps.tsv, output to
#                                             ~/.cache/system-config/chrome-web-app-icons.log)

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
SELFDIR="$(dirname "$_LIBDIR")"
unset _LIBDIR

sc_seed_path

APPS_DIR="$HOME/Applications/Chrome Apps.localized"
CHROME_SUPPORT="$HOME/Library/Application Support/Google/Chrome"
CACHE="$HOME/.cache/system-config/chrome-web-app-icons"
WORK="$CACHE/.work"
RENDERER="$SELFDIR/chrome-web-app-icons.py"
ICON_FILE=$'Icon\r'          # the custom-icon file macOS keeps at a bundle's root
# Declared artwork, and the fetcher: seams for test/chrome-web-apps/icons.sh.
ICON_TSV="${CHROME_WEB_APP_ICONS_TSV:-/etc/system-config/chrome-web-app-icons.tsv}"
CURL="${CHROME_WEB_APP_ICONS_CURL:-/usr/bin/curl}"
ICON_MAX_BYTES=10485760      # a Dock icon source; anything larger is not one
# --watch: the declared apps (name<TAB>url, the host renders it) and how long
# to let Chrome finish a batch of rebuilds (it rebuilt two shims 2 s apart).
WEB_APPS_TSV="${CHROME_WEB_APPS_TSV:-/etc/system-config/chrome-web-apps.tsv}"
WATCH_SETTLE_SECS="${CHROME_WEB_APP_ICONS_SETTLE:-5}"

if [ "${1:-}" = --watch ]; then
  [ -r "$WEB_APPS_TSV" ] || exit 0
  # shellcheck disable=SC1091
  . "$SELFDIR/lib/log.sh"
  LOG="$HOME/.cache/system-config/chrome-web-app-icons.log"
  log_init "$LOG"
  sleep "$WATCH_SETTLE_SECS"
  names=()
  while IFS=$'\t' read -r n _; do
    [ -n "$n" ] && names+=("$n")
  done <"$WEB_APPS_TSV"
  [ "${#names[@]}" -gt 0 ] || exit 0
  # A shim Chrome has just built carries the name Chrome gave it, and the
  # Dock tile and the icon below go by the declared one: name it first.
  out="$("${BASH:-bash}" "$SELFDIR/chrome-web-apps.sh" --adopt "$WEB_APPS_TSV" 2>&1)"
  if [ -n "$out" ]; then
    while IFS= read -r line; do log "${line#  }"; done <<<"$out"
  fi
  # A pass with nothing to do prints nothing, so the log holds only repairs.
  out="$("${BASH:-bash}" "$SELFDIR/chrome-web-app-icons.sh" --reattach "${names[@]}" 2>&1)"
  if [ -n "$out" ]; then
    while IFS= read -r line; do log "${line#  }"; done <<<"$out"
  fi
  exit 0
fi

# --reattach: put back the icon a switch rendered, and never look for a
# source. A launchd job is refused Chrome's profile by TCC: measured
# 2026-11-10 from `launchctl submit`, `ls` of Manifest Resources/<id>/Icons
# and a shasum of its 256.png both failed with "Operation not permitted",
# while the same reads succeed from a terminal. The first agent run therefore
# fell back to each shim's white app.icns and re-rendered four apps from it,
# so the agent and the switch would have kept replacing each other's render
# (and restarting the Dock). Rendering stays the switch's job.
REATTACH_ONLY=0
if [ "${1:-}" = --reattach ]; then
  REATTACH_ONLY=1
  shift
fi

[ "$#" -gt 0 ] || exit 0
[ -d "$APPS_DIR" ] || exit 0
if [ ! -f "$RENDERER" ]; then
  echo "  NOTE: chrome-web-app-icons.py is missing beside this script; Dock icons left as Chrome made them"
  exit 0
fi
if ! command -v uv >/dev/null 2>&1; then
  echo "  NOTE: uv is not on PATH; Chrome web-app icons left as Chrome made them"
  exit 0
fi

mkdir -p "$CACHE" || exit 0
rm -rf "$WORK"
trap 'rm -rf "$WORK"' EXIT

sha() { /usr/bin/shasum -a 256 "$1" 2>/dev/null | /usr/bin/awk '{print $1}'; }
stamp_get() { /usr/bin/sed -n "s/^$2=//p" "$1" 2>/dev/null | /usr/bin/head -1; }
icon_sha() { sha "$1/$ICON_FILE/..namedfork/rsrc"; }

app_id() {   # the Chrome app id, which is also the shim's signing identifier
  /usr/bin/codesign -dv "$1" 2>&1 | /usr/bin/sed -n 's/^Identifier=com\.google\.Chrome\.app\.//p'
}

biggest() {  # biggest <files named <n>.png or icon_<n>x...png>: the largest of them
  local f n best="" bestn=-1
  for f in "$@"; do
    [ -f "$f" ] || continue
    n="$(basename "$f" | /usr/bin/sed -n 's/^\(icon_\)\{0,1\}\([0-9][0-9]*\).*$/\2/p')"
    [ -n "$n" ] || continue
    if [ "$n" -gt "$bestn" ]; then bestn="$n"; best="$f"; fi
  done
  [ -n "$best" ] && printf '%s' "$best"
}

# cached_favicon <app bundle> <scratch dir>: the largest favicon Chrome's own
# favicon cache holds that is SERVED FROM the app's host. A site behind SSO
# gives Chrome nothing to store with the app (measured 2026-10-26: Entry's
# install landed on the Google sign-in page, so Manifest Resources had no
# entry and the shim wore Chrome's grey placeholder cube, which rendered as an
# empty dark-blue tile); once the person has opened the app signed in, the
# cache has the real icon. Served from the app's host, so the sign-in page's
# own "G" (cached under the app's URLs too, but from gstatic) never counts.
cached_favicon() {
  local app="$1" scratch="$2" url host db
  url="$(/usr/bin/plutil -extract CrAppModeShortcutURL raw -o - "$app/Contents/Info.plist" 2>/dev/null)" || return 1
  host="${url#*://}"; host="${host%%/*}"
  [ -n "$host" ] || return 1
  for db in "$CHROME_SUPPORT"/*/Favicons; do
    [ -f "$db" ] || continue
    # A copy, write-ahead log included: Chrome holds the live file open.
    /bin/cp -f "$db" "$scratch/Favicons" 2>/dev/null || continue
    [ -f "$db-wal" ] && /bin/cp -f "$db-wal" "$scratch/Favicons-wal" 2>/dev/null
    /usr/bin/sqlite3 "$scratch/Favicons" "SELECT writefile('$scratch/favicon.png', b.image_data)
      FROM favicons f JOIN favicon_bitmaps b ON b.icon_id = f.id
      WHERE f.url LIKE 'https://$host/%' ORDER BY b.width DESC LIMIT 1" >/dev/null 2>&1
    /bin/rm -f "$scratch/Favicons" "$scratch/Favicons-wal"
    [ -s "$scratch/favicon.png" ] && { printf '%s' "$scratch/favicon.png"; return 0; }
  done
  return 1
}

# declared_icon <name> <scratch dir>: the artwork the host declares for this
# app. Prints the cached file and returns 0; returns 1 when none is declared
# and 2 when it could not be had, with the reason in <scratch>/declared.note.
declared_icon() {
  local name="$1" scratch="$2" n="" url="" want="" cached dl got rc
  [ -r "$ICON_TSV" ] || return 1
  while IFS=$'\t' read -r n url want; do
    [ "$n" = "$name" ] && break
  done <"$ICON_TSV"
  { [ "$n" = "$name" ] && [ -n "$url" ] && [ -n "$want" ]; } || return 1
  cached="$CACHE/sources/$want.png"
  if [ -f "$cached" ] && [ "$(sha "$cached")" = "$want" ]; then
    printf '%s' "$cached"; return 0
  fi
  case "$url" in
    https://*) ;;
    *) echo "the declared icon is not an https url ($url)" >"$scratch/declared.note"; return 2 ;;
  esac
  dl="$scratch/declared.download"
  # https for every hop of a redirect too, bounded in time and size; -q first
  # so the owner's ~/.curlrc (a proxy, `insecure`) cannot change the fetch.
  "$CURL" -q -fsSL --proto '=https' --connect-timeout 10 --max-time 30 \
    --max-filesize "$ICON_MAX_BYTES" -o "$dl" "$url" 2>/dev/null
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "could not fetch the declared icon $url (curl exit $rc)" >"$scratch/declared.note"; return 2
  fi
  got="$(sha "$dl")"
  if [ "$got" != "$want" ]; then
    echo "the declared icon $url has sha256 $got, not the pinned $want" >"$scratch/declared.note"
    return 2
  fi
  if ! { mkdir -p "$CACHE/sources" && /bin/mv -f "$dl" "$cached"; }; then
    echo "could not cache the declared icon under $CACHE/sources" >"$scratch/declared.note"; return 2
  fi
  printf '%s' "$cached"
}

source_icon() {   # source_icon <app id> <shim icns> <scratch dir> <app bundle>
  local id="$1" icns="$2" scratch="$3" app="$4" dir found
  for dir in "$CHROME_SUPPORT"/*/"Web Applications/Manifest Resources/$id/Icons"; do
    if [ -d "$dir" ] && found="$(biggest "$dir"/*.png)" && [ -n "$found" ]; then
      printf '%s' "$found"; return 0
    fi
  done
  cached_favicon "$app" "$scratch" && return 0
  # No profile store: unpack the shim's own icon and use its largest rep.
  [ -f "$icns" ] || return 1
  /usr/bin/iconutil -c iconset "$icns" -o "$scratch/from-icns.iconset" >/dev/null 2>&1 || return 1
  found="$(biggest "$scratch/from-icns.iconset"/*.png)"
  [ -n "$found" ] && printf '%s' "$found"
}

# set_custom_icon <app bundle> <icns>: NSWorkspace writes the resource fork and
# sets the Finder bit; no other supported way exists to attach a custom icon.
set_custom_icon() {
  ICON_APP="$1" ICON_ICNS="$2" uv run --quiet --no-project \
    --with pyobjc-framework-Cocoa python3 - <<'PY'
import os, sys
from AppKit import NSImage, NSWorkspace
app, icns = os.environ["ICON_APP"], os.environ["ICON_ICNS"]
image = NSImage.alloc().initWithContentsOfFile_(icns)
if image is None:
    sys.exit("could not read the rendered icon")
sys.exit(0 if NSWorkspace.sharedWorkspace().setIcon_forFile_options_(image, app, 0) else "setIcon refused")
PY
}

# attach_and_stamp <name> <app> <icns> <stamp> <source key>: attach the
# rendered icon and record what is attached and what it was rendered from.
attach_and_stamp() {
  local out
  if ! out="$(set_custom_icon "$2" "$3" 2>&1)"; then
    skipped+=("$1: could not attach the custom icon -- ${out##*$'\n'}")
    return 1
  fi
  {
    echo "attached_sha=$(icon_sha "$2")"
    echo "source_key=$5"
  } > "$4"
  changed+=("$1")
}

renderer_hash="$(sha "$RENDERER")"
changed=()
skipped=()
notes=()

for name in "$@"; do
  app="$APPS_DIR/$name.app"
  icns="$app/Contents/Resources/app.icns"
  [ -d "$app" ] || { skipped+=("$name: no shim yet"); continue; }

  stamp="$CACHE/$name.stamp"
  cached="$CACHE/$name.icns"
  attached="$(icon_sha "$app")"

  if [ "$REATTACH_ONLY" = 1 ]; then
    [ -n "$attached" ] && [ "$(stamp_get "$stamp" attached_sha)" = "$attached" ] && continue
    if [ ! -f "$cached" ]; then
      skipped+=("$name: no rendered icon cached yet; the next switch renders it")
      continue
    fi
    attach_and_stamp "$name" "$app" "$cached" "$stamp" "$(stamp_get "$stamp" source_key)"
    continue
  fi

  scratch="$WORK/$name"
  mkdir -p "$scratch" || { skipped+=("$name: no writable cache"); continue; }
  if ! src="$(declared_icon "$name" "$scratch")" || [ -z "$src" ]; then
    [ -s "$scratch/declared.note" ] \
      && notes+=("$name: $(cat "$scratch/declared.note"); falling back to Chrome's own icon")
    if ! src="$(source_icon "$(app_id "$app")" "$icns" "$scratch" "$app")" || [ -z "$src" ]; then
      skipped+=("$name: no source icon to render from")
      continue
    fi
  fi

  key="$(sha "$src")-$renderer_hash"
  # Still wearing the icon this script attached, from the same source: nothing
  # to do. A better source (the cached favicon above, once the app has been
  # opened signed in) re-renders even an attached icon.
  [ -n "$attached" ] && [ "$(stamp_get "$stamp" attached_sha)" = "$attached" ] \
    && [ "$(stamp_get "$stamp" source_key)" = "$key" ] && continue
  if [ ! -f "$cached" ] || [ "$(stamp_get "$stamp" source_key)" != "$key" ]; then
    if ! out="$(uv run --quiet --no-project --script "$RENDERER" \
                  --src "$src" --iconset "$scratch/icon.iconset" 2>&1)"; then
      skipped+=("$name: renderer failed -- ${out##*$'\n'}")
      continue
    fi
    if ! /usr/bin/iconutil -c icns "$scratch/icon.iconset" -o "$scratch/app.icns" >/dev/null 2>&1; then
      skipped+=("$name: iconutil could not pack the iconset")
      continue
    fi
    /bin/cp -f "$scratch/app.icns" "$cached" || { skipped+=("$name: could not cache the icon"); continue; }
  fi

  attach_and_stamp "$name" "$app" "$cached" "$stamp" "$key"
done

if [ "${#changed[@]}" -gt 0 ]; then
  # The Dock caches a tile's image per bundle and does not notice the new
  # resource fork on its own.
  [ "${CHROME_WEB_APP_ICONS_NO_DOCK:-0}" = 1 ] || /usr/bin/killall Dock >/dev/null 2>&1 || true
  if [ "$REATTACH_ONLY" = 1 ]; then
    echo "  Chrome web-app icons re-attached after a Chrome rebuild: ${changed[*]}"
  else
    echo "  Chrome web-app icons rendered dark: ${changed[*]}"
  fi
fi
for s in "${notes[@]:-}"; do
  [ -n "$s" ] && echo "  NOTE: Chrome web-app icon -- $s"
done
for s in "${skipped[@]:-}"; do
  [ -n "$s" ] && echo "  NOTE: Chrome web-app icon skipped -- $s"
done
exit 0
