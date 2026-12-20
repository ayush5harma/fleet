#!/usr/bin/env bash
# filing-sweep: the half of the filing system that keeps itself tidy.
# `filing-system` reconciles the SHAPE of each root on every switch and counts
# what has drifted; nothing emptied the inboxes, so the numbered tree stayed
# tidy while Downloads/ and QuickShare grew for ever. This runs weekly
# (hosts/common/home/services.nix, Sunday, background band) over THIS host's
# own roots and archives every inbox item past its age into that root's
# `[99] Archive/[04] Download Dumps/`, flat, renamed `yyyymmdd_<name>` from the
# item's own mtime -- so the dump is chronological and a name never collides
# with a different day's.
#
# This header is what a reader of the code here needs; the reasons that
# belong to one decision sit at that decision.
#
# THE INBOXES, and their ages (sc.filing in hosts/common/sc.nix, rendered to
# paths.env so this script and filing-system's report can never disagree):
#   <root>/Downloads          SC_FILING_DOWNLOADS_EXPIRY_DAYS   (60)
#   <root>/[NN] QuickShare    SC_FILING_QUICKSHARE_EXPIRY_DAYS  (30)
# The QuickShare area is found by its PLAIN name, so the work Drive's [03] and
# the personal roots' [04] are the same rule. A FOLDER's age is the newest FILE
# inside it, never the folder's own mtime: on a FileProvider mount that is the
# sync time (`past_age`, scripts/lib/filing.sh, carries the measurement).
#
# A FOLDER IS ZIPPED, AND THAT IS THE ONE EXCEPTION TO "NEVER DELETE".
# A loose folder dumped flat into the archive is a second inbox, so a folder
# becomes one object through Apple's own `ditto` (resource forks kept, the
# folder itself the zip's top level, which is what a later double-click
# restores). The zip is VERIFIED with `unzip -t`, and ONLY THEN is the source
# removed -- after the replacement has been proved readable, logged, and
# written into the root's own manifest. A zip that does not verify is removed
# and the folder left exactly where it was.
#
# WHAT IS NEVER TAKEN: a credential-looking name, an item with no local bytes,
# a dotfile, anything still being written, and a file `drive-offload` parked
# here. Each is decided in archive_one, with its reason beside the test.
#
# Usage:
#   filing-sweep                 the agent's mode: apply when
#                                SC_FILING_SWEEP_APPLY is 1 (the flake's
#                                default), otherwise print the plan
#   filing-sweep --dry-run       print the plan, change nothing
#   filing-sweep --apply         sweep now whatever the flake declares
#   filing-sweep --root <path>   one root instead of this host's own
#
# Then, per root, `filing-system --tidy` (issue #201): applied when the sweep
# applies AND SC_FILING_TIDY_APPLY is 1 (sc.filing.tidyApply, off by
# default), otherwise its plan's counts are logged. See "The weekly tidy".
#
# Log: ~/.cache/system-config/filing-sweep.log (rotated at 5 MB). Held-back
# items: ~/.local/state/filing-sweep/left-in-place.tsv, rewritten every pass
# and read by `pending`. Moves also land in the root's own
# `[99] Archive/_filing-manifest-*.tsv`, the same file filing-system writes.
#
# Test overrides: FILING_SWEEP_ROOTS (colon-separated), FILING_SWEEP_STATE,
# FILING_SWEEP_LOG, FILING_SWEEP_SETTLE, FILING_SWEEP_TIDY, FILING_SYSTEM_BIN,
# FILING_SWEEP_TIDY_TIMEOUT.
set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/credentials.sh"
# past_age and area_named: the two predicates this script and filing-system's
# report must agree on, so there is one copy (scripts/lib/filing.sh).
# shellcheck disable=SC1091
. "$_LIBDIR/filing.sh"
unset _LIBDIR

# ditto, unzip and stat by absolute path: a launchd agent and an activation
# shell both hand this a store-only PATH where a bare `stat` is GNU's (`-f` =
# filesystem status). `find` is deliberately NOT in that list here -- the one
# predicate whose `find` semantics matter, `past_age`, lives in
# scripts/lib/filing.sh and names /usr/bin/find itself, so this script and
# filing-system (which runs under home.activation's GNU findutils) judge an
# item's age with the same binary.
sc_seed_path
sc_load_paths

MODE=""
ROOTS_ARG=""
SETTLE="${FILING_SWEEP_SETTLE:-60}"
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run|-n) MODE=dry; shift ;;
    --apply)      MODE=apply; shift ;;
    --root)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "filing-sweep: --root needs a value" >&2; exit 2; }; ROOTS_ARG="${2:-}"; shift 2 ;;
    -h|--help)    awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "filing-sweep: unknown argument '$1' (see --help)" >&2; exit 2 ;;
  esac
done
# With no mode the flake decides (sc.filing.sweepApply), which is what the
# weekly agent runs with.
[ -n "$MODE" ] || { [ "${SC_FILING_SWEEP_APPLY:-0}" = "1" ] && MODE=apply || MODE=dry; }

DL_DAYS="${SC_FILING_DOWNLOADS_EXPIRY_DAYS:-60}"
QS_DAYS="${SC_FILING_QUICKSHARE_EXPIRY_DAYS:-30}"
STATE="${FILING_SWEEP_STATE:-$HOME/.local/state/filing-sweep}"
LEFT="$STATE/left-in-place.tsv"
LOG="${FILING_SWEEP_LOG:-$HOME/.cache/system-config/filing-sweep.log}"
log_init "$LOG"

# Stdout is for a human; the log is the durable record (the one-log-per-script
# convention in CLAUDE.md). The agent's stdout goes to /dev/null.
say() { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
disp() { printf '%s' "$1" | sed "s#$HOME#~#"; }

# THIS host's own roots, exactly the set hosts/common/home/activation.nix
# reconciles: the personal role its iCloud Documents tree and its own Drive,
# the work role its own Drive. Never the other Mac's, although both are
# mounted.
ROOTS=()
# `|| [ -n "$r" ]`: the last field has no trailing newline, so a bare `read`
# returns 1 with the value already in $r and the loop body would skip it --
# which, with one root, means no roots at all.
split_roots() { while IFS= read -r r || [ -n "$r" ]; do [ -n "$r" ] && ROOTS+=("$r"); done < <(printf '%s' "$1" | tr ':' '\n'); }
if [ -n "$ROOTS_ARG" ]; then
  split_roots "$ROOTS_ARG"
elif [ -n "${FILING_SWEEP_ROOTS:-}" ]; then
  split_roots "$FILING_SWEEP_ROOTS"
else
  while IFS= read -r r; do ROOTS+=("$r"); done < <(filing_declared_roots)
fi
if [ "${#ROOTS[@]}" -eq 0 ]; then
  say "filing-sweep: no roots (paths.env missing or predates SC_MY_DRIVE) — nothing swept"
  exit 0
fi

# ── One pass at a time ──────────────────────────────────────────────────────
# The weekly tick, a hand-run --apply and a catch-up after a long sleep can
# overlap, and two passes over one inbox is how "name" and "name (2)" appear
# (the downloads sweep measured exactly that). A dry run takes no lock: it
# mutates nothing, and a human must always be able to look.
if [ "$MODE" = apply ]; then
  LOCK="${FILING_SWEEP_LOCK:-$HOME/.cache/system-config/filing-sweep.lock}"
  mkdir -p "$(dirname "$LOCK")" 2>/dev/null
  _lock_note() { say "filing-sweep: $*"; }
  single_flight_lock "$LOCK" _lock_note; _lock_rc=$?
  case "$_lock_rc" in
    0) trap 'single_flight_release "$LOCK"' EXIT ;;
    1) say "filing-sweep: another pass (pid ${SFL_PID:-?}) is running — skipping this one"; exit 0 ;;
    *) say "filing-sweep: could not take the single-flight lock — skipping this pass"; exit 0 ;;
  esac
fi

# ── Helpers ─────────────────────────────────────────────────────────────────

# settled <path>: nothing at or under it modified in the last $SETTLE seconds.
# An item still being written must not be archived out from under its writer.
settled() {
  local newest
  newest="$(/usr/bin/find "$1" -newermt "-${SETTLE} seconds" -print -quit 2>/dev/null)"
  [ -z "$newest" ]
}

# dated_name <path>: yyyymmdd_<name> from the item's OWN last-modified day, so
# the flat dump reads chronologically and two different days' copies of one
# name do not collide.
dated_name() {
  local d
  d="$(/usr/bin/stat -f %Sm -t %Y%m%d "$1" 2>/dev/null)" || d=""
  [ -n "$d" ] || d="$(date +%Y%m%d)"
  printf '%s_%s' "$d" "$(basename "$1")"
}

# free_name <dest dir> <name>: Finder-style " (2)", so nothing is overwritten.
free_name() {
  local dir="$1" name="$2" stem ext n=2
  [ -e "$dir/$name" ] || { printf '%s' "$name"; return; }
  case "$name" in
    *.*) stem="${name%.*}"; ext=".${name##*.}" ;;
    *)   stem="$name"; ext="" ;;
  esac
  while [ -e "$dir/$stem ($n)$ext" ]; do n=$((n + 1)); done
  printf '%s' "$stem ($n)$ext"
}

# Every destination drive-offload has ever parked in a swept folder, read once
# per pass from its own manifests (third column). Names only; the files
# themselves are never opened.
OFFLOADED=""
load_offloaded() {
  local m
  for m in "${DRIVE_OFFLOAD_STATE:-$HOME/.local/state/drive-offload}"/manifest-*.tsv; do
    [ -f "$m" ] || continue
    while IFS=$'\t' read -r _sz _from _to; do
      [ -n "${_to:-}" ] && OFFLOADED="${OFFLOADED}${_to}
"
    done < "$m"
  done
}
is_offloaded() {   # is_offloaded <path>
  case "
$OFFLOADED" in *"
$1
"*) return 0 ;; esac
  return 1
}
load_offloaded

# One marker per folder this sweep zipped and verified but could not fully
# remove; archive_one has the reason it exists.
PARTIAL_DIR="$STATE/partial-removal"
partial_marker() {   # partial_marker <path>
  printf '%s/%s' "$PARTIAL_DIR" \
    "$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-' | sed 's/--*/-/g; s/^-//; s/-$//')"
}

LEFTOVERS=""
held=0
hold() {   # hold <kind> <path> <why>
  LEFTOVERS="${LEFTOVERS}$1	$(dirname "$2")	$(basename "$2")	$3
"
  held=$((held + 1))
  say "  held     $(disp "$2")  ($3)"
}

# record <root> <action> <from> <to>: into the root's own manifest, the file
# filing-system writes and the README points at, so one file per root traces
# every automated move whichever script made it.
record() {
  local root="$1"; shift
  [ "$MODE" = apply ] || return 0
  local m
  m="$root/[99] Archive/_filing-manifest-$(date +%Y%m%d)-sweep.tsv"
  mkdir -p "$(dirname "$m")" 2>/dev/null || return 0
  printf '%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" "$3" >> "$m" 2>/dev/null || true
}

moved=0; failed=0; skipped=0

# archive_one <root> <dump dir> <item> <inbox label> <days>
archive_one() {
  local root="$1" dump="$2" item="$3" label="$4" days="$5"
  local name target zip marker=""
  name="$(basename "$item")"
  case "$name" in .*) return 0 ;; esac
  # A real directory, as opposed to a file or a symlink to one, decides four
  # of the tests below; a symlink is never "a folder" here, it moves as a link.
  local isdir=0
  [ -d "$item" ] && [ ! -L "$item" ] && isdir=1

  # An online-only stub is never read: a read of one can block for ever
  # (scripts/lib/fs.sh), and the credential check cannot judge a `.key` it may
  # not read. has_local_bytes answers for a FILE; a directory has no bytes of
  # its own, so a folder is judged by whether any file under it is still a
  # stub -- ditto would have to fault the whole tree in, and the zip must not
  # be built from a file nobody has downloaded.
  if [ "$isdir" -eq 1 ]; then
    local f stub=""
    while IFS= read -r -d '' f; do
      has_local_bytes "$f" || { stub="$f"; break; }
    done < <(find "$item" -type f -print0 2>/dev/null)
    if [ -n "$stub" ]; then
      hold online-only "$item" "holds $(basename "$stub"), which is not downloaded to this Mac; open the folder once"
      return 0
    fi
  elif [ ! -L "$item" ] && ! has_local_bytes "$item"; then
    # A SYMLINK is never "online-only": it has no blocks of its own, so
    # has_local_bytes says false for every one of them and the reason printed
    # was simply wrong (the PR #26 delta review). A link moves as a link.
    hold online-only "$item" "not downloaded to this Mac; open it once, or move it by hand"
    return 0
  fi
  if [ "$isdir" -eq 1 ]; then
    if credential_inside "$item" >/dev/null 2>&1; then
      hold credential "$item" "holds a key-file name; file it where credentials belong, then it sweeps like anything else"
      return 0
    fi
  elif is_credential_top "$item"; then
    hold credential "$item" "the name says it holds a credential; move it to a password manager or ~/.ssh, or rename it"
    return 0
  fi
  if is_offloaded "$item"; then
    # drive-offload moved a large file HERE and left a symlink at its original
    # location, so archiving it would dangle that link with nothing reporting
    # it. SKIPPED with a log line, never HELD: parking a large file here is a
    # correct permanent state, the file is aged by construction, and a
    # `pending` line no human could ever clear is noise (PR #26 delta review).
    say "  skipped  $(disp "$item")  (drive-offload parked it here and left a symlink pointing at it)"
    return 0
  fi
  # A FOLDER THAT COULD NOT BE ARCHIVED IS NOT RE-ZIPPED EVERY WEEK. Both ways
  # a zip can end without its source going -- the folder changed while ditto
  # ran, or the removal was partial -- used to leave the zip in place and
  # record nothing, so the next pass picked the next free name: measured over
  # four passes, "20250101_stuck.zip", "… (2).zip", "… (3).zip", "… (4).zip",
  # which for a multi-gigabyte Downloads folder is a full extra copy uploaded
  # to Drive every week, for ever -- and "(2)" is the very symptom this script
  # exists to end. So a partial removal is remembered by a marker file: one
  # line, and no second zip, until it is gone or something under it changes.
  # The marker's own mtime is the record time, so "has it changed since?" is
  # one `find -newer` with no parsing and no clock arithmetic.
  if [ "$isdir" -eq 1 ]; then
    marker="$(partial_marker "$item")"
    if [ -f "$marker" ]; then
      if [ -z "$(/usr/bin/find "$item" -newer "$marker" -print -quit 2>/dev/null)" ]; then
        say "  skipped  $(disp "$item")  (already archived and verified on a previous pass; the source could not be removed then and has not changed since)"
        hold partial-removal "$item" "already archived to [99] Archive/[04] Download Dumps/ and verified on a previous pass, but the source could not be removed; delete what is left by hand once you have checked the zip"
        return 0
      fi
      # It changed, so the old zip no longer represents it: forget the marker
      # and treat it as a fresh item.
      rm -f "$marker" 2>/dev/null
    fi
  fi
  if ! settled "$item"; then
    say "  waiting  $(disp "$item")  (changed in the last ${SETTLE}s; next week's pass takes it)"
    skipped=$((skipped + 1)); return 0
  fi

  # RE-READ, deliberately, where the other three tests use the cached answer:
  # this is the branch that `rm -rf`s, and between the top of this function and
  # here we have walked the whole tree for stubs and run `settled`, which on a
  # FileProvider mount is minutes. Deciding "is it a folder" on an answer that
  # old, at the one place in the fleet that deletes, is not worth the two
  # builtins it saves (the 2026-09-20 review of this refactor).
  if [ -d "$item" ] && [ ! -L "$item" ]; then
    [ -n "$marker" ] || marker="$(partial_marker "$item")"
    # A folder becomes one verified zip (see the header for the one delete).
    zip="$(free_name "$dump" "$(dated_name "$item").zip")"
    if [ "$MODE" = dry ]; then
      say "  [dry] zip  $(disp "$item")  ->  $label -> [99] Archive/[04] Download Dumps/$zip  (over ${days}d)"
      moved=$((moved + 1)); return 0
    fi
    mkdir -p "$dump" 2>/dev/null || { say "  WARNING: could not create $(disp "$dump")"; failed=$((failed + 1)); return 0; }
    if ! /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$item" "$dump/$zip" 2>/dev/null; then
      rm -f "$dump/$zip" 2>/dev/null
      say "  WARNING: could not zip $(disp "$item") — left where it is"; failed=$((failed + 1)); return 0
    fi
    if ! /usr/bin/unzip -tqq "$dump/$zip" >/dev/null 2>&1; then
      rm -f "$dump/$zip" 2>/dev/null
      say "  WARNING: the zip of $(disp "$item") did not verify — removed it, left the folder"; failed=$((failed + 1)); return 0
    fi
    # The settle test again, ACROSS the ditto: the zip took however long it
    # took, and deleting a folder something wrote into during it would lose
    # what the zip does not hold (PR #26 review).
    if ! settled "$item"; then
      # The SOURCE is intact, so this zip holds nothing the inbox does not:
      # remove it rather than leave a full-size copy in the cloud archive that
      # the next pass would duplicate as "… (2).zip".
      rm -f "$dump/$zip" 2>/dev/null
      say "  WARNING: $(disp "$item") changed while it was being zipped — kept the folder, discarded the incomplete $zip; next week's pass takes it"
      failed=$((failed + 1)); return 0
    fi
    rm -rf "$item" 2>/dev/null
    # This is the one place in the fleet that deletes, so it is the one place
    # that must REPORT. A partial removal (a permission error, an open file, a
    # FileProvider hiccup) used to leave half the folder in the inbox while
    # the log, the manifest and the counters all said it was archived -- and
    # the remainder was zipped again as "… (2).zip" the next week.
    if [ -e "$item" ] || [ -L "$item" ]; then
      # Remembered, so later passes skip it instead of zipping it again. The
      # zip STAYS: it verified, and it is what the human checks before
      # deleting what is left.
      mkdir -p "$PARTIAL_DIR" 2>/dev/null \
        && printf '%s\n' "$item" > "$marker" 2>/dev/null
      say "  ERROR: zipped $(disp "$item") to $zip and VERIFIED it, but could not fully remove the source — what is left is still in the inbox"
      hold partial-removal "$item" "archived to [99] Archive/[04] Download Dumps/$zip and verified, but the source could not be removed; delete what is left by hand once you have checked the zip"
      failed=$((failed + 1)); return 0
    fi
    record "$root" zip "$item" "$dump/$zip"
    say "  zipped   $(disp "$item")  ->  [99] Archive/[04] Download Dumps/$zip  (verified, source removed)"
    moved=$((moved + 1)); return 0
  fi

  target="$(free_name "$dump" "$(dated_name "$item")")"
  if [ "$MODE" = dry ]; then
    say "  [dry] move $(disp "$item")  ->  $label -> [99] Archive/[04] Download Dumps/$target  (over ${days}d)"
    moved=$((moved + 1)); return 0
  fi
  mkdir -p "$dump" 2>/dev/null || { say "  WARNING: could not create $(disp "$dump")"; failed=$((failed + 1)); return 0; }
  # mv -n inside one root is a rename: no bytes travel and -n can never
  # clobber. It exits 0 when it skips, so the source going away is the proof.
  mv -n "$item" "$dump/$target" 2>/dev/null
  if [ -e "$item" ] || [ -L "$item" ]; then
    say "  WARNING: could not move $(disp "$item") — left where it is"; failed=$((failed + 1)); return 0
  fi
  record "$root" move "$item" "$dump/$target"
  say "  moved    $(disp "$item")  ->  [99] Archive/[04] Download Dumps/$target"
  moved=$((moved + 1))
}

sweep_root() {
  local root="$1" dump inbox label days
  [ -d "$root" ] || { say "filing-sweep: $(disp "$root") is not mounted — skipped"; return 0; }
  dump="$root/[99] Archive/[04] Download Dumps"
  for label in "Downloads|$DL_DAYS" "QuickShare|$QS_DAYS"; do
    days="${label#*|}"; label="${label%|*}"
    if [ "$label" = Downloads ]; then inbox="$root/Downloads"
    else inbox="$(area_named "$root" QuickShare)" || inbox=""; fi
    [ -n "$inbox" ] && [ -d "$inbox" ] || continue
    # Every top-level item, filtered by past_age: a `-mtime +N` in the find
    # itself would judge a folder by its own mtime (see past_age).
    while IFS= read -r -d '' e; do
      past_age "$e" "$days" || continue
      archive_one "$root" "$dump" "$e" "$label" "$days"
    done < <(find "$inbox" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | sort -z)
  done
}

for r in "${ROOTS[@]}"; do
  say "filing-sweep: $(disp "$r")  (Downloads over ${DL_DAYS}d, QuickShare over ${QS_DAYS}d; $MODE)"
  sweep_root "$r"
done

# What a human has to deal with, rewritten every pass so `pending` names each
# item until it is gone.
if [ "$MODE" = apply ]; then
  mkdir -p "$STATE" 2>/dev/null
  printf '%s' "$LEFTOVERS" > "$LEFT.tmp" 2>/dev/null && mv -f "$LEFT.tmp" "$LEFT"
  # A marker whose folder the human has since deleted is stale: drop it, so
  # the same name reappearing in the inbox is a new item again. Each marker
  # holds the path it stands for, which makes this one test.
  if [ -d "$PARTIAL_DIR" ]; then
    for _m in "$PARTIAL_DIR"/*; do
      [ -f "$_m" ] || continue
      _p="$(cat "$_m" 2>/dev/null)"
      [ -n "$_p" ] && [ -e "$_p" ] || rm -f "$_m" 2>/dev/null
    done
    unset _m _p
    rmdir "$PARTIAL_DIR" 2>/dev/null || true
  fi
fi
say "filing-sweep: $moved archived, $held held for a human, $skipped still settling, $failed failed"

# ── The weekly tidy (issue #201) ────────────────────────────────────────────
# The sweep empties the inboxes; `filing-system --tidy` keeps the rest of each
# root at three levels (flatten or zip every folder below Area/Topic, dated
# names, sha256-proved duplicates). It runs HERE and not in the switch: on a
# real root it hashes and zips, which is minutes, and a switch must stay
# seconds. Same roots, same lock, after the inboxes, so what the sweep just
# archived is tidied in the same pass. It APPLIES only when the agent applies
# AND sc.filing.tidyApply is on (off by default: the first pass over years of
# drift is a human's `filing-system --tidy --apply`); otherwise it logs the
# plan's counts. A dry plan is one line per change -- thousands on a first
# pass -- so the log keeps its summary and `filing-system --tidy --root <r>`
# prints the whole plan. FILING_SWEEP_TIDY=0 skips it (tests, a hand run).
#
# BOUNDED (the PR #217 review, M3): each root's tidy runs under
# bounded_capture (lib/proc.sh, the repo's bounded pattern), at
# FILING_SWEEP_TIDY_TIMEOUT seconds (default 7200: a dry plan is stat-only and
# takes seconds on the real roots, and one zip is bounded at an hour by its
# own tether), with BOUNDED_GRACE so filing-system's TERM trap can put back the
# folder in hand before the group is killed. A tidy stopped at the bound is a
# line in the log; the next run recovers anything it left.
FILING_SWEEP_TIDY_TIMEOUT="${FILING_SWEEP_TIDY_TIMEOUT:-7200}"
TIDY_MODE=dry
[ "$MODE" = apply ] && [ "${SC_FILING_TIDY_APPLY:-0}" = "1" ] && TIDY_MODE=apply
# Deployed, this script is a COPY in ~/.local/bin (mode 100644, so
# home-manager copies it), where filing-system is `filing-system` with no .sh:
# beside itself under the deployed name first, then the checkout's name, then
# PATH (the PR #217 review, round 2 M3: the weekly tidy never ran on a host).
FS_BIN="${FILING_SYSTEM_BIN:-}"
if [ -z "$FS_BIN" ]; then
  _here="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
  for _c in "$_here/filing-system" "$_here/filing-system.sh" "$(command -v filing-system 2>/dev/null)"; do
    if [ -n "$_c" ] && [ -f "$_c" ]; then FS_BIN="$_c"; break; fi
  done
  [ -n "$FS_BIN" ] || FS_BIN="$_here/filing-system"
  unset _here _c
fi
if [ "${FILING_SWEEP_TIDY:-1}" = "1" ]; then
  if [ ! -f "$FS_BIN" ]; then
    say "filing-sweep: tidy skipped -- $(disp "$FS_BIN") is missing"
  elif ! tidy_out="$(mktemp -t filing-sweep-tidy)"; then
    say "filing-sweep: tidy skipped -- no temporary file for its output"
  else
    for r in "${ROOTS[@]}"; do
      [ -d "$r" ] || continue
      say "filing-sweep: tidy $(disp "$r")  ($TIDY_MODE)"
      tidy_args=(--root "$r" --tidy --quiet)
      [ "$TIDY_MODE" = apply ] && tidy_args+=(--apply)
      BOUNDED_GRACE=30 bounded_capture "$FILING_SWEEP_TIDY_TIMEOUT" 1 "$tidy_out" "${BASH:-/bin/bash}" "$FS_BIN" "${tidy_args[@]}"
      tidy_rc=$?
      while IFS= read -r line; do
        [ "$TIDY_MODE" = apply ] || case "$line" in *"[dry] "*) continue ;; esac
        say "  $line"
      done < "$tidy_out"
      [ "$tidy_rc" -ne 124 ] || say "filing-sweep: tidy of $(disp "$r") stopped at its ${FILING_SWEEP_TIDY_TIMEOUT}s bound"
    done
    rm -f "$tidy_out"
  fi
fi
exit 0
