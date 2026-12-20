#!/usr/bin/env bash
# artifacts-reconcile: keep "[04] Artifacts & Reports" FLAT in this host's Drive,
# named by the convention scripts/lib/artifacts.sh defines (2026-09-08).
#
#   artifacts-reconcile                       dry run: what would move, rename, be written
#   artifacts-reconcile --apply               do it
#   artifacts-reconcile --root <dir> [--apply]  another tree instead of this host's
#
# WHY. Until 2026-09-08 the SessionEnd hook wrote every published artifact as
# <root>/<project-slug>/<tool-supplied basename>.html, so one report published
# from two checkouts became two identical terse files in two folders
# ("prod004-storage-plan.html" twice). scripts/lib/artifacts.sh defines the name.
#
# WHAT IT TOUCHES, exactly. In each root, every first-level subfolder except
# morning-brief/ (its own publisher, and a stable path the brief's pinned
# Safari tab depends on): the .html/.htm/.md files DIRECTLY inside it, depth
# two. Never deeper and never another type -- app-accessibility/ on the work
# Mac holds a hand-made working tree (scripts, logs, a tarball) under the two
# hook files it also received, and that tree stays. A file byte-identical to
# one already at the root is deleted (the same artifact under its terse name);
# anything else moves to the root under its flat name, numbered "(2)" when a
# DIFFERENT file already holds that name. Its <file>.url.txt sidecar moves
# along as "<Title> (<date>).txt". A subfolder left empty is removed. Then
# every root .html/.md without a .txt gets one when the viewer link can be
# composed (artifact-url; when this account's DRIVE_VIEWER_URL_* is not in
# secrets that is one line, and `pending` names the step). Under signed links
# (2026-09-27) a page with no Drive id yet waits for a later switch, and a
# Markdown artifact gets none; html-sidecars relinks the older sidecars.
#
# Dry run by default; --apply moves. A root whose cloud is not mounted is
# skipped, never created (an absent FileProvider mount must not become a real
# directory). Exit 0 always, so a switch never fails on it. Log:
# ~/.cache/system-config/artifacts-reconcile.log.
set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/log.sh
. "$_LIBDIR/log.sh"
# shellcheck source=lib/artifacts.sh
. "$_LIBDIR/artifacts.sh"
unset _LIBDIR

LOG="$HOME/.cache/system-config/artifacts-reconcile.log"
log_init "$LOG"
sc_load_paths
sc_seed_path

APPLY=0
ROOTS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --root) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { printf 'artifacts-reconcile: --root needs a value\n' >&2; exit 0; }; shift; [ -n "$1" ] && ROOTS+=("$1") ;;
    # The header, however long it is: a hardcoded line range silently truncated
    # or over-ran the moment a paragraph moved. Same idiom as every sibling.
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) printf 'artifacts-reconcile: unknown argument %s\n' "$1" >&2; exit 0 ;;
  esac
  shift
done
if [ ${#ROOTS[@]} -eq 0 ]; then
  # This host's tree, only when its Drive is mounted. The iCloud twin it
  # also reconciled was retired on 2026-09-19 (the owner's layout migration merges
  # what it held into this one on the personal host).
  [ -n "${SC_MY_DRIVE:-}" ] && [ -d "$SC_MY_DRIVE" ] && [ -n "${SC_ARTIFACTS_DIR:-}" ] && ROOTS+=("$SC_ARTIFACTS_DIR")
fi

say() { printf '%s\n' "$*"; log "$*"; }
mode="dry run"; [ "$APPLY" -eq 1 ] && mode="apply"

# identical_at_root <root> <file>: a root file with the same bytes, or "".
# /usr/bin/stat by absolute path, for the reason scripts/lib/artifacts.sh's
# artifact_date records (2026-09-12): under home-manager's store-only activation
# PATH bare `stat` is GNU's, where -f is "filesystem status", so the size probe
# returned a multi-line filesystem report and no two files ever compared equal.
identical_at_root() {
  local root="$1" f="$2" c size
  size="$(/usr/bin/stat -f %z "$f" 2>/dev/null)" || return 0
  for c in "$root"/*.html "$root"/*.htm "$root"/*.md; do
    [ -f "$c" ] || continue
    [ "$(/usr/bin/stat -f %z "$c" 2>/dev/null)" = "$size" ] || continue
    if cmp -s "$c" "$f"; then printf '%s' "$c"; return 0; fi
  done
}

# free_target <root> <flat name> <file>: the path to move <file> to -- the flat
# name itself, or the same file already there (an overwrite in place), else
# "<stem> (2).<ext>", "(3)", ... past a DIFFERENT file holding the name.
free_target() {
  local root="$1" name="$2" f="$3" target digest n=1
  digest="$(artifact_digest "$f")" || return 1
  target="$root/$name"
  while [ -e "$target" ] || [ -L "$target" ]; do
    if [ -f "$target" ] && [ ! -L "$target" ] \
      && [ "$(artifact_digest_at_root "$target" "$root")" = "$digest" ]; then
      printf '%s' "$target"; return 0
    fi
    n=$((n + 1)); target="$root/${name%.*} ($n).${name##*.}"
  done
  printf '%s' "$target"
}

artifact_reconcile_move() {
  local source="$1" root="$2" name="$3" mode="$4" digest target rc
  ARTIFACT_RECONCILE_TARGET=""
  ARTIFACT_RECONCILE_OUTCOME="failed"
  digest="$(artifact_digest "$source")" || return 1
  target="$(free_target "$root" "$name" "$source")" || return 1
  while :; do
    if { [ -e "$target" ] || [ -L "$target" ]; }; then
      if [ -f "$target" ] && [ ! -L "$target" ] \
        && [ "$(artifact_digest_at_root "$target" "$root")" = "$digest" ]; then
        artifact_unlink_matching "$source" "$digest" || return 1
        ARTIFACT_RECONCILE_TARGET="$target"
        ARTIFACT_RECONCILE_OUTCOME="duplicate"
        return 0
      fi
      target="$(free_target "$root" "$name" "$source")" || return 1
      continue
    fi
    artifact_copy_exclusive "$source" "$root" "$(basename "$target")" "$digest" "$mode"
    rc=$?
    case "$rc" in
      0)
        if ! artifact_unlink_matching "$source" "$digest"; then
          ARTIFACT_RECONCILE_TARGET="$target"
          ARTIFACT_RECONCILE_OUTCOME="copied_source_retained"
          return 1
        fi
        ARTIFACT_RECONCILE_TARGET="$target"
        ARTIFACT_RECONCILE_OUTCOME="moved"
        return 0 ;;
      3) target="$(free_target "$root" "$name" "$source")" || return 1 ;;
      *) return "$rc" ;;
    esac
  done
}

reconcile_root() {
  local root="$1" dir f twin name target side newside link move_rc duplicate_digest
  local moved=0 deleted=0 linked=0 unlinked=0 viewer_missing=0 pending_id=0 lrc=0
  if [ ! -d "$root" ]; then say "skip (not mounted): $root"; return 0; fi
  say "root ($mode): $root"
  for dir in "$root"/*/; do
    dir="${dir%/}"
    [ -d "$dir" ] || continue
    case "$(basename "$dir")" in morning-brief) continue ;; esac
    for f in "$dir"/*.html "$dir"/*.htm "$dir"/*.md; do
      [ -f "$f" ] || continue
      twin="$(identical_at_root "$root" "$f")"
      if [ -n "$twin" ]; then
        say "  delete duplicate: ${f#"$root"/}  (same bytes as \"$(basename "$twin")\")"
        if [ "$APPLY" -eq 1 ]; then
          duplicate_digest="$(artifact_digest "$f")"
          if [ -n "$duplicate_digest" ] && artifact_unlink_matching "$f" "$duplicate_digest"; then
            deleted=$((deleted + 1))
            if [ -f "$f.url.txt" ] && [ ! -L "$f.url.txt" ]; then
              artifact_reconcile_move "$f.url.txt" "$root" \
                "$(artifact_sidecar_name "$(basename "$twin")")" 0600 \
                || say "  FAILED: duplicate sidecar reconcile ${f#"$root"/}.url.txt (source retained)"
            fi
          else
            say "  FAILED: duplicate removal ${f#"$root"/} (source retained)"
          fi
        else
          deleted=$((deleted + 1))
        fi
        continue
      fi
      name="$(artifact_flat_name "$f")"
      target="$(free_target "$root" "$name" "$f")"
      if [ "$APPLY" -eq 1 ]; then
        artifact_reconcile_move "$f" "$root" "$(basename "$target")" 0644
        move_rc=$?
        if [ "$move_rc" -ne 0 ]; then
          say "  FAILED: reconcile ${f#"$root"/} (source retained)"
          continue
        fi
        target="$ARTIFACT_RECONCILE_TARGET"
      fi
      if [ "$APPLY" -eq 1 ] && [ "$ARTIFACT_RECONCILE_OUTCOME" = "duplicate" ]; then
        say "  delete identical duplicate: ${f#"$root"/}"
        deleted=$((deleted + 1))
      else
        say "  move: ${f#"$root"/}  ->  $(basename "$target")"
        moved=$((moved + 1))
      fi
      if [ -f "$f.url.txt" ]; then
        newside="$root/$(artifact_sidecar_name "$(basename "$target")")"
        if [ "$APPLY" -eq 1 ]; then
          artifact_reconcile_move "$f.url.txt" "$root" "$(basename "$newside")" 0600
          move_rc=$?
          if [ "$move_rc" -ne 0 ]; then
            say "  FAILED: sidecar reconcile ${f#"$root"/}.url.txt (source retained)"
          else
            say "  move: ${f#"$root"/}.url.txt  ->  $(basename "$ARTIFACT_RECONCILE_TARGET")"
          fi
        else
          say "  move: ${f#"$root"/}.url.txt  ->  $(basename "$newside")"
        fi
      fi
    done
    if [ "$APPLY" -eq 1 ]; then
      rm -f "$dir/.DS_Store"
      rmdir "$dir" 2>/dev/null && say "  removed empty folder: $(basename "$dir")/"
    elif [ -z "$(find "$dir" -mindepth 1 -maxdepth 1 -not -name .DS_Store \
                  -not \( -type f \( -name '*.html' -o -name '*.htm' -o -name '*.md' -o -name '*.url.txt' \) \) \
                  -print -quit 2>/dev/null)" ]; then
      say "  would remove the then-empty folder: $(basename "$dir")/"
    fi
  done
  # The viewer link beside every root artifact that lacks one. artifact-url is
  # given the bare name: it resolves under SC_ARTIFACTS_DIR.
  for f in "$root"/*.html "$root"/*.htm "$root"/*.md; do
    [ -f "$f" ] || continue
    side="$(artifact_sidecar_name "$f")"
    [ -e "$side" ] && continue
    if [ "$viewer_missing" -eq 1 ]; then unlinked=$((unlinked + 1)); continue; fi
    link="$(artifact-url "$(basename "$f")" 2>/dev/null)"; lrc=$?
    link="$(printf '%s\n' "$link" | head -1)"
    # Under signed links (2026-09-27) artifact-url has two per-FILE answers
    # that say nothing about the viewer: 3, no Drive id yet (a later switch
    # links it), and 4, a Markdown file the signed viewer does not serve.
    # Only another failure means the viewer itself is not set up.
    case "$lrc:$link" in
      0:http://*|0:https://*)
        say "  link: $(basename "$side")"
        if [ "$APPLY" -eq 1 ]; then
          newside="$(artifact_write_sidecar_exclusive "$root" "$(basename "$f")" "$link")" || {
            say "  FAILED: safe sidecar creation for $(basename "$f")"; continue;
          }
          say "  link: $(basename "$newside")"
        fi
        linked=$((linked + 1)) ;;
      3:*|4:*) pending_id=$((pending_id + 1)) ;;
      *) viewer_missing=1; unlinked=$((unlinked + 1)) ;;
    esac
  done
  [ "$viewer_missing" -eq 1 ] && say "  $unlinked viewer link(s) skipped: DRIVE_VIEWER_URL_* for this account is not in secrets (pending names the step)"
  local waiting=""
  [ "$pending_id" -gt 0 ] && waiting=", $pending_id waiting on a Drive id or not a page"
  say "  $moved moved, $deleted duplicate(s) deleted, $linked link(s) written$waiting"
}

[ ${#ROOTS[@]} -gt 0 ] || say "nothing to do: no artifacts root is mounted"
for r in "${ROOTS[@]}"; do reconcile_root "$r"; done
[ "$APPLY" -eq 1 ] || [ ${#ROOTS[@]} -eq 0 ] || say "dry run; re-run with --apply to make these changes"
exit 0
