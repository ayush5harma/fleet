#!/usr/bin/env bash
# Offload large local files into a Google Drive folder, leaving a symlink at the
# original path so existing references still resolve.
#
# Saves space only when
# two things hold: Drive is in "Stream files" mode (a "Mirror files" folder
# is ALSO local, so a move frees nothing), and the move genuinely relocates
# bytes (local -> FileProvider is a copy+delete, so large files take a while).
#
# The origin is replaced by a symlink into the Drive mount. When Stream mode
# later evicts the file the symlink still resolves (faults in on access); undo
# is `rm <symlink> && mv <dest> <origin>` (the manifest logs both paths).
#
# Dry run by default. Nothing moves without --apply.
#
#   drive-offload.sh [--apply] [--min-size BYTES] [--dest DIR]
#                    [--exclude REGEX] [--no-symlink] SRC [SRC...]
#
# Defaults: --min-size 209715200 (200 MB), --dest "$SC_DOWNLOADS_DIR" (this
# host's My Drive/Downloads -- which, since 2026-09-05, is also what
# ~/Downloads itself resolves to, so a file already under the destination is
# skipped rather than moved onto itself).
# --exclude is an extended-regex tested against each basename (skip matches).

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
unset _LIBDIR

sc_load_paths

APPLY=0
MIN_SIZE=209715200            # 200 MB
DEST="${SC_DOWNLOADS_DIR:-${SC_MY_DRIVE:-}/Downloads}"
EXCLUDE=""
SYMLINK=1
SRCS=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --apply)      APPLY=1; shift ;;
    --min-size)   [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "drive-offload: --min-size needs a value" >&2; exit 2; }; MIN_SIZE="$2"; shift 2 ;;
    --dest)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "drive-offload: --dest needs a value" >&2; exit 2; }; DEST="$2"; shift 2 ;;
    --exclude)    [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "drive-offload: --exclude needs a value" >&2; exit 2; }; EXCLUDE="$2"; shift 2 ;;
    --no-symlink) SYMLINK=0; shift ;;
    -h|--help)    awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --*)          echo "unknown flag: $1" >&2; exit 2 ;;
    *)            SRCS+=("$1"); shift ;;
  esac
done

[ "${#SRCS[@]}" -gt 0 ] || { echo "usage: drive-offload.sh [--apply] [opts] SRC..." >&2; exit 2; }
[ -n "${DEST:-}" ] || { echo "drive-offload: no --dest and SC_MY_DRIVE is unset" >&2; exit 2; }

# The dest's Drive must be MOUNTED. Writing into an absent FileProvider mount
# leaves a real local dir that Drive then refuses to mount over (the same trap
# the archive/hive scripts guard against).
case "$DEST" in
  "$HOME/Library/CloudStorage/"*|"$HOME/Library/Mobile Documents/"*)
    top="$(printf '%s' "$DEST" | awk -F/ '{print "/"$2"/"$3"/"$4"/"$5"/"$6}')"
    [ -d "$top" ] || { echo "drive-offload: Drive not mounted at $top — refusing" >&2; exit 1; } ;;
esac

# Resolved once: a SRC given through the ~/Downloads symlink already lives
# under DEST, and mv-ing a file onto itself is a failure, not an offload.
dest_real="$(cd "$DEST" 2>/dev/null && pwd -P || printf '%s' "$DEST")"

STATE="$HOME/.local/state/drive-offload"; mkdir -p "$STATE"
MANIFEST="$STATE/manifest-$(date +%Y%m%d-%H%M%S).tsv"

pfx=""; [ "$APPLY" -eq 0 ] && pfx="[dry-run] "
moved=0; skipped=0; bytes=0
echo "${pfx}drive-offload -> $DEST  (min $(( MIN_SIZE/1048576 )) MB)"

for src in "${SRCS[@]}"; do
  [ -d "$src" ] || { echo "  skip (not a dir): $src"; continue; }
  # maxdepth 1: offload top-level files only, never descend into .app bundles
  # or package dirs where a symlink swap would corrupt the container.
  while IFS= read -r f; do
    base="$(basename "$f")"
    [ -L "$f" ] && { continue; }                       # already a symlink
    case "$base" in *.crdownload|*.download|*.part) skipped=$((skipped+1)); continue ;; esac
    [ -n "$EXCLUDE" ] && printf '%s' "$base" | grep -qE "$EXCLUDE" && { echo "  skip (excluded): $base"; skipped=$((skipped+1)); continue; }
    # Already offloaded (macOS dataless / online-only): nothing to move, and
    # never fault it in (scripts/lib/fs.sh's shared metadata-only guard).
    has_local_bytes "$f" || { skipped=$((skipped+1)); continue; }
    case "$(cd "$(dirname "$f")" 2>/dev/null && pwd -P)/" in
      "$dest_real"/*) echo "  skip (already in Drive): $base"; skipped=$((skipped+1)); continue ;;
    esac
    sz="$(/usr/bin/stat -f %z "$f" 2>/dev/null || echo 0)"
    [ "$sz" -ge "$MIN_SIZE" ] || continue

    target="$DEST/$base"
    if [ -e "$target" ]; then target="$DEST/${base%.*}.$(date +%s).${base##*.}"; fi
    printf '  %s%6.2f GB  %s\n' "$pfx" "$(echo "$sz/1073741824" | bc -l)" "$base"
    bytes=$((bytes+sz))
    if [ "$APPLY" -eq 1 ]; then
      mkdir -p "$DEST" 2>/dev/null
      if mv "$f" "$target" 2>/dev/null; then
        [ "$SYMLINK" -eq 1 ] && ln -s "$target" "$f" 2>/dev/null
        printf '%s\t%s\t%s\n' "$sz" "$f" "$target" >> "$MANIFEST"
        moved=$((moved+1))
      else
        echo "    FAILED to move $base"
      fi
    else
      moved=$((moved+1))
    fi
  done < <(find "$src" -maxdepth 1 -type f 2>/dev/null)
done

printf '%s%d file(s), %.2f GB; %d skipped\n' "$pfx" "$moved" "$(echo "$bytes/1073741824" | bc -l)" "$skipped"
[ "$APPLY" -eq 1 ] && echo "manifest: $MANIFEST"
[ "$APPLY" -eq 1 ] && echo "NOTE: disk is freed only once Drive is in 'Stream files' mode and evicts the moved copies."
exit 0
