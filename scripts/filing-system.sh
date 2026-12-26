#!/usr/bin/env bash
# Reconcile a cloud root against the Jeff Su filing system (from "This Simple
# File Management System Changed My Life!", youtube.com/watch?v=MM-MPS57qKA,
# adopted 2026-08-01) — `[NN]`-prefixed top-level folders, `[NN]`-prefixed
# subfolders, dated names, `[99] Archive` instead of deleting. Dry run by
# default, never deletes or overwrites, reports what it cannot confidently
# file rather than guessing.
#
# Each rule that belongs to one decision is stated at that decision below.
#
# ONE SCHEME, RENUMBERED PER ROOT (2026-09-19). Every root carries the same
# folder NAMES, numbered contiguously from [01], and [01] is that root's
# primary area: the personal system (iCloud's Documents/ and the personal
# Drive) is [01] Personal .. [05] Backups + [99] Archive, and the WORK Drive,
# which holds no personal material, starts at [01] Work and moves every later
# area down one. The retired work-Drive numbers are listed as ALIASES below,
# so a root the owner's layout migration has not renumbered yet is renumbered here.
#
# THE VIOLATION REPORT (2026-09-19). Filing that maintains itself needs to say
# what has drifted, so every run also counts three things -- names and
# metadata only, never a file opened: documents deeper than
# `[NN] Area/[NN] Topic/file`; containers a filing tree should not hold; and
# inbox items past SC_FILING_DOWNLOADS_EXPIRY_DAYS (60) /
# SC_FILING_QUICKSHARE_EXPIRY_DAYS (30), a FOLDER by the newest FILE inside it
# (`past_age`, shared with filing-sweep so the count and the sweep can never
# disagree). `--report` prints them; every run writes the counts to
# ~/.local/state/system-config/filing/<root>.counts, which is what `pending`
# reads -- a switch may not walk three cloud trees twice, and `pending` must
# stay fast. That file is `key<TAB>value` DATA and is never sourced (see
# `counts_read` in scripts/lib/filing.sh for what sourcing it cost). The scan
# is the LAST thing a run does, so a bound that kills it never costs the
# reconcile that already happened.
#
# Usage:
#   filing-system.sh [--apply] [--quiet] [--root <path>] [--report]
#                    [--tidy | --fix-depth | --dedupe | --names]
#   filing-system.sh --root "$SC_MY_DRIVE"            # dry run, this host's Drive
#   filing-system.sh --apply --root "$SC_ICLOUD/Documents"
#   filing-system.sh --report --root "$SC_MY_DRIVE"   # list the violations
#
# --tidy (issue #201) brings a root to three levels: --fix-depth flattens or
# zips every folder below Area/Topic, --dedupe drops exact duplicates (same size
# and sha256), --names gives dated names the yyyymmdd_Name shape. Dry run unless
# --apply is given; never overwrites; every change goes in the manifest.
#
# With no --root it reconciles this host's own Drive (SC_MY_DRIVE from
# /etc/system-config/paths.env), which is the account that holds this machine's
# Claude artifacts and hive.
#
# --quiet prints only what changed (the action lines, warnings and the
# manifest path), and nothing at all when nothing did: it is how every
# nix-switch runs this (the --filing job, sc.driveJobs in hosts/common/home/activation.nix,
# since 2026-09-19), and a healthy switch prints nothing. A root that does
# not exist is one line and exit 0 there, since an unmounted cloud is not an
# error of this configuration.
set -uo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:$PATH"

# NEVER A DOWNLOAD (the PR #217 review, M3). This script judges cloud files by
# their metadata and leaves their bytes in the cloud; a read of an online-only
# file would fault it in, or block for ever (the 2026-08-25 hang). Every check
# below is stat-first, but a stat-then-read pair has a gap in which the file
# can be evicted, so the whole run re-executes itself once with the
# process's dataless-materialisation policy OFF (setiopolicy_np's
# IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES = IOPOL_MATERIALIZE_DATALESS_FILES_OFF,
# through the iopolicysys syscall, 322 in <sys/syscall.h>): a read of a
# dataless file then fails with EDEADLK instead of downloading it, in this
# shell and in every child, ditto and shasum included. Measured 2026-10-25 on
# macOS 27.2: the policy reads back as 1 after the call and is inherited
# across exec (2 before it, the system's "on"). _FILING_NO_MATERIALIZE says
# which way it went; the tidy's ditto and hash set it again themselves and
# refuse to run without it.
if [ "${_FILING_NO_MATERIALIZE:-}" = "" ] && [ -x /usr/bin/perl ]; then
  exec /usr/bin/perl -e '
    my $p = pack("iii", 0, 3, 1);
    $ENV{_FILING_NO_MATERIALIZE} = (syscall(322, 2, $p) == 0) ? "1" : "0";
    exec { $ARGV[0] } @ARGV or exit 127' "${BASH:-/bin/bash}" "${BASH_SOURCE[0]}" "$@"
fi

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
# past_age and area_named: one copy, shared with filing-sweep, which moves by
# exactly what this counts (scripts/lib/filing.sh).
# shellcheck disable=SC1091
. "$_LIBDIR/filing.sh"
# single_flight_lock, the one-applying-run-per-root lock, and _sfl_pid_alive,
# which the interrupted-run recovery reads pids with (lib/proc.sh).
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# The --tidy actions (depth, dedupe, names): lib/filing-tidy.sh.
# shellcheck disable=SC1091
. "$_LIBDIR/filing-tidy.sh"
unset _LIBDIR

sc_load_paths

APPLY=0
QUIET=0
REPORT=0
DO_DEPTH=0; DO_DEDUPE=0; DO_NAMES=0
ROOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply)   APPLY=1; shift ;;
    --quiet)   QUIET=1; shift ;;
    # Read-only by construction: it never sets APPLY, so every note below is
    # a "[dry]" line and nothing is moved, renamed or written but the counts.
    --report)  REPORT=1; shift ;;
    # The tidy actions (issue #201), each opt-in: they zip, rename and remove,
    # so the switch's own run (--apply --quiet) never asks for them. Dry run
    # unless --apply is also given.
    --fix-depth) DO_DEPTH=1; shift ;;
    --dedupe)  DO_DEDUPE=1; shift ;;
    --names)   DO_NAMES=1; shift ;;
    --tidy)    DO_DEPTH=1; DO_DEDUPE=1; DO_NAMES=1; shift ;;
    --root)    [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "filing-system: --root needs a value" >&2; exit 2; }; ROOT="${2:-}"; shift 2 ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "filing-system: unknown argument '$1' (see --help)" >&2; exit 2 ;;
  esac
done
[ -n "$ROOT" ] || ROOT="${SC_MY_DRIVE:-}"
[ -n "$ROOT" ] || { echo "filing-system: no --root given and SC_MY_DRIVE is unset" >&2; exit 2; }
if [ ! -d "$ROOT" ]; then
  if [ "$QUIET" -eq 1 ]; then echo "filing-system: $ROOT is not mounted -- skipped"; exit 0; fi
  echo "filing-system: root does not exist: $ROOT" >&2; exit 1
fi

# ── An apply works on a DECLARED root only (the PR #217 review, round 2 M2) ──
# The lock is keyed by the root as given and the exemption table is relative
# to it, so `--root ".../My Drive/[01] Work" --apply` ran beside a full-root
# run's lock and planned to flatten the live Claude Hive and the transcripts,
# `*/Claude Hive` now matching one level too deep. An apply therefore needs the
# root's real path to be one of this host's own roots -- filing_declared_roots,
# the list the switch and the weekly sweep walk. A dry run of a sub-root still
# reports. FILING_ROOT_KIND does NOT lift this (round 3, L1: the classifier's
# own refusal named that variable, and following it turned off both checks on
# an iCloud sub-root); only the test suites' FILING_TEST_ANY_ROOT=1 does, for
# their scratch roots.
if [ "$APPLY" -eq 1 ] && [ "${FILING_TEST_ANY_ROOT:-}" != 1 ]; then
  _real_root="$(cd "$ROOT" 2>/dev/null && pwd -P)"; _declared=0
  while IFS= read -r _d; do
    [ -n "$_d" ] && [ -n "$_real_root" ] && [ "$(cd "$_d" 2>/dev/null && pwd -P)" = "$_real_root" ] && _declared=1
  done < <(filing_declared_roots)
  if [ "$_declared" -ne 1 ]; then
    echo "filing-system: --apply works on this host's declared roots only ($(filing_declared_roots | paste -sd ';' - | sed 's/;/; /g')); $ROOT is not one of them -- refusing (a dry run of it still reports)" >&2
    exit 2
  fi
  unset _real_root _declared _d
fi

# This repo's own durable state (the counts `pending` reads, the manifest
# buffers, the per-root lock) lives under ~/.local/state/system-config/.
STATE_DIR="${FILING_STATE_DIR:-$HOME/.local/state/system-config/filing}"
_root_slug() { printf '%s' "$1" | tr -c 'A-Za-z0-9' '-' | sed 's/--*/-/g; s/^-//; s/-$//'; }

# ── One applying run per root (the PR #217 review, H1) ───────────────────────
# Two applying runs on one root -- a hand-run `--tidy --apply` over the weekly
# sweep's, or two agent sessions -- interleaved their zips: the review had one
# run move the OTHER run's half-written archive into place, log it "verified"
# and delete the folder. So every --apply run holds single_flight_lock
# (lib/proc.sh, the claude-hive and resilience-backup pattern) for its whole
# length, keyed by the root's REAL path so a symlinked spelling of the same
# root is the same lock, and a second run says so and exits 0. A dry run
# takes no lock, as in filing-sweep and claude-hive: it mutates nothing, and
# a human must always be able to look.
_real_root="$(cd "$ROOT" 2>/dev/null && pwd -P)"
ROOT_KEY="$(_root_slug "${_real_root:-$ROOT}")"
unset _real_root
LOCK=""
if [ "$APPLY" -eq 1 ]; then
  mkdir -p "$STATE_DIR" 2>/dev/null
  LOCK="$STATE_DIR/$ROOT_KEY.lock"
  _lock_note() { printf 'filing-system: %s\n' "$*"; }
  single_flight_lock "$LOCK" _lock_note; _lock_rc=$?
  case "$_lock_rc" in
    0) ;;
    1) LOCK=""; printf 'filing-system: another run (pid %s) is applying to %s -- skipping this one\n' "${SFL_PID:-?}" "$ROOT"; exit 0 ;;
    *) LOCK=""; printf 'filing-system: could not take the lock %s -- skipping this run\n' "$STATE_DIR"; exit 0 ;;
  esac
fi
# Everything a run leaves behind is settled on ANY exit: the manifest is
# flushed beside the root (an interrupted tidy still leaves its record of what
# it removed), this run's scratch files go, and the lock is released last.
_on_exit() {
  [ -z "${MANIFEST_BUF:-}" ] || flush_manifest
  tidy_cleanup
  [ -z "$LOCK" ] || single_flight_release "$LOCK"
}
trap _on_exit EXIT

# say = context (headings, "ok", unfiled reports, the summary): dropped by
# --quiet. act = a change, a warning or the manifest: always printed, and in
# --quiet the root's name goes first, once.
HEADED=0
say() { [ "$QUIET" -eq 1 ] || printf '%s\n' "$*"; }
act() {
  if [ "$QUIET" -eq 1 ] && [ "$HEADED" -eq 0 ]; then printf 'filing-system: %s\n' "$ROOT"; HEADED=1; fi
  printf '%s\n' "$*"
}
note() { if [ "$APPLY" -eq 1 ]; then act "  $*"; else act "  [dry] $*"; fi; }

# Manifest lines are BUFFERED and flushed at the end
# (writing straight to "[99] Archive/<file>.tsv" created that folder before
# the rename step had decided its name).
MANIFEST=""
MANIFEST_BUF=""
if [ "$APPLY" -eq 1 ]; then
  # In this repo's own state directory, not TMPDIR: a run killed outright (no
  # EXIT trap) still leaves its record of what it removed somewhere a human
  # will look, beside the counts `pending` reads.
  mkdir -p "$STATE_DIR" 2>/dev/null
  # Named after the root, so the next run on it can find a buffer this one
  # never flushed (recover_manifests, below).
  MANIFEST_BUF="$(mktemp "$STATE_DIR/manifest-buffer.$ROOT_KEY.XXXXXX" 2>/dev/null || mktemp -t filing-manifest)"
  MANIFEST="$ROOT/[99] Archive/_filing-manifest-$(date +%Y%m%d-%H%M%S).tsv"
fi
record() {   # record <action> <from> <to>
  [ -n "$MANIFEST_BUF" ] || return 0
  printf '%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" "$3" >> "$MANIFEST_BUF"
}
# _publish_manifest <buffer> <destination>: move a buffer into [99] Archive
# WITHOUT replacing anything there -- a manifest is the record of what was
# removed, and two runs finishing in one second share a timestamp (the
# review's LOW) -- so a taken name gets the pid and a counter. Prints the
# name it landed under; non-zero when it could not be placed.
_publish_manifest() {
  local buf="$1" dest="$2" try n=0
  mkdir -p "$(dirname "$dest")" 2>/dev/null
  try="$dest"
  while [ "$n" -lt 20 ]; do
    if /bin/mv -n "$buf" "$try" 2>/dev/null && [ ! -e "$buf" ]; then printf '%s' "$try"; return 0; fi
    n=$((n + 1)); try="${dest%.tsv}-$$-$n.tsv"
  done
  return 1
}
flush_manifest() {
  local landed
  [ -n "$MANIFEST_BUF" ] && [ -s "$MANIFEST_BUF" ] || { [ -n "$MANIFEST_BUF" ] && rm -f "$MANIFEST_BUF"; return 0; }
  if landed="$(_publish_manifest "$MANIFEST_BUF" "$MANIFEST")"; then
    act "  Manifest: $landed"
  else
    act "  WARNING: could not write the manifest to $MANIFEST — it is at $MANIFEST_BUF"
  fi
}
# recover_manifests: a run killed outright (SIGKILL, a power cut) never
# flushed; its buffer is named after the root, and the next APPLYING run --
# which holds the root's lock, so no live run can own another buffer for it --
# publishes it as that run's manifest, under the buffer's own time.
recover_manifests() {
  local b ts landed
  for b in "$STATE_DIR/manifest-buffer.$ROOT_KEY".*; do
    [ -f "$b" ] && [ "$b" != "$MANIFEST_BUF" ] || continue
    if [ ! -s "$b" ]; then rm -f "$b"; continue; fi
    ts="$(/usr/bin/stat -f %Sm -t %Y%m%d-%H%M%S "$b" 2>/dev/null)"
    if landed="$(_publish_manifest "$b" "$ROOT/[99] Archive/_filing-manifest-${ts:-unknown}-interrupted.tsv")"; then
      act "  Manifest of an interrupted run: $landed"
    else
      act "  WARNING: an interrupted run's manifest is at $b and could not be moved beside the root"
    fi
  done
}

# ── 0. What an interrupted run left (the PR #217 review, M1) ─────────────────
# A signal puts back the folder in hand (tidy_abort, lib/filing-tidy.sh) and
# the EXIT trap then flushes the manifest and drops the lock; a run killed
# outright leaves its set-aside folder, partial zip and manifest buffer by
# name, and the next applying run restores and publishes them BEFORE it
# changes anything else. A dry run lists the same.
_on_signal() {
  trap '' INT TERM HUP
  tidy_abort
  act "filing-system: interrupted; what was in progress has been put back"
  exit "$1"
}
trap '_on_signal 130' INT
trap '_on_signal 143' TERM
trap '_on_signal 129' HUP
[ "$APPLY" -ne 1 ] || recover_manifests
tidy_recover

# ── The canonical set, per root ──────────────────────────────────────────────
# "<canonical>|<alias>,<alias>,…" — aliases are the drifted spellings seen in
# the wild, renamed onto the canonical name when found.
#
# Two sets since 2026-09-19. iCloud's Documents/ and the PERSONAL Drive keep
# all six; the WORK Drive has no [01] Personal, and this script must never
# create one there: personal material does not belong in the company's
# account. Which set applies is decided by comparing the root with the
# declared work My Drive (SC_WORK_MY_DRIVE); FILING_ROOT_KIND=work|personal
# overrides it, for a root that is neither mount (a test, a copy).
# The work Drive numbers from its own [01] since 2026-09-19. Each line's
# aliases carry the RETIRED numbering, so a work root that the owner's layout migration
# has not renumbered yet is renumbered here -- and in this order, so a rename
# never meets a name still in use.
CANON_WORK='[01] Work|[02] Work,[02] Job,[02] Office
[02] Reference Docs|[03] Reference Docs,[03] Reference Documents,[03] Reference
[03] QuickShare|[04] QuickShare,[04] Quick Share,[04] Sharing
[04] Backups|[05] Backups,[05] Backup
[99] Archive|[99] Archived,[99] Archives'
# The personal system is unchanged; it is written out rather than derived from
# the work one, because the two no longer share a single number. [01] Personal
# had a second older name, the owner's first name; it was retired on
# 2026-12-04 once no root on the personal Mac held it any more (issue #369).
CANON_PERSONAL='[01] Personal|[01] Me
[02] Work|[02] Job,[02] Office
[03] Reference Docs|[03] Reference Documents,[03] Reference
[04] QuickShare|[04] Quick Share,[04] Sharing
[05] Backups|[05] Backup
[99] Archive|[99] Archived,[99] Archives'
# A root it cannot classify is REFUSED (2026-09-19, the PR #22 review): the
# first version called anything not provably the work Drive "personal", so a
# stale paths.env or a mount absent at that moment would have let --apply
# create [01] Personal on the work Drive -- the one thing the split prevents.
# Known roots: the declared work and personal My Drive, iCloud's Documents,
# or a path under a GoogleDrive-<account> mount naming either account.
ROOT_KIND="${FILING_ROOT_KIND:-}"
if [ -z "$ROOT_KIND" ]; then
  _real() { [ -n "$1" ] && (cd "$1" 2>/dev/null && pwd -P); }
  _real_root="$(_real "$ROOT")"
  if [ -n "$_real_root" ] && [ "$_real_root" = "$(_real "${SC_WORK_MY_DRIVE:-}")" ]; then
    ROOT_KIND=work
  elif [ -n "$_real_root" ] && { [ "$_real_root" = "$(_real "${SC_PERSONAL_MY_DRIVE:-}")" ] \
       || [ "$_real_root" = "$(_real "${SC_ICLOUD:+$SC_ICLOUD/Documents}")" ]; }; then
    ROOT_KIND=personal
  else
    case "$_real_root" in
      */GoogleDrive-"${SC_WORK_ACCOUNT:-/nonexistent}"/*) ROOT_KIND=work ;;
      */GoogleDrive-"${SC_PERSONAL_ACCOUNT:-/nonexistent}"/*) ROOT_KIND=personal ;;
    esac
  fi
  unset _real_root
  if [ -z "$ROOT_KIND" ]; then
    echo "filing-system: cannot tell whether $ROOT is the work or a personal root (not the declared work/personal My Drive or iCloud Documents; paths.env stale or a Drive unmounted?) -- refusing$( [ "$APPLY" -eq 1 ] || printf '; for a dry run of a copy, FILING_ROOT_KIND=work|personal says which' )" >&2
    exit 2
  fi
fi
case "$ROOT_KIND" in
  work)     CANON="$CANON_WORK" ;;
  personal) CANON="$CANON_PERSONAL" ;;
  *) echo "filing-system: FILING_ROOT_KIND must be work or personal, not '$ROOT_KIND'" >&2; exit 2 ;;
esac

# Subfolder skeletons, created only when the parent exists and the child does
# not. Kept to the ones the README names, so a fresh root grows the same shape.
SUB_PERSONAL='[01] Finance & Tax
[02] Career
[03] Identity
[04] Legal & Patents
[05] Media & Chats'
SUB_ARCHIVE='[01] Untitled & Scratch
[02] Duplicates
[03] Desktop Dumps
[04] Download Dumps
[06] Misc'

# ── Filing rules for loose root files ────────────────────────────────────────
# "<shell glob>|<destination relative to root>". First match wins; anything
# unmatched is reported and left alone.
RULES='*ITR*|[01] Personal/[01] Finance & Tax
*FBP*|[01] Personal/[01] Finance & Tax
*Tax*|[01] Personal/[01] Finance & Tax
*tax*|[01] Personal/[01] Finance & Tax
*Salary*|[01] Personal/[01] Finance & Tax
*Payslip*|[01] Personal/[01] Finance & Tax
*1Cr*|[01] Personal/[01] Finance & Tax
*Portfolio*|[01] Personal/[01] Finance & Tax
Degree.*|[01] Personal/[02] Career
*Grades*|[01] Personal/[02] Career
*Marksheet*|[01] Personal/[02] Career
*Resume*|[01] Personal/[02] Career
*Certificate*|[01] Personal/[02] Career
*Aadhaar*|[01] Personal/[03] Identity
*PAN*|[01] Personal/[03] Identity
*Passport*|[01] Personal/[03] Identity
*LostProperty*|[01] Personal/[04] Legal & Patents
*Trip Plan*|[01] Personal/[05] Media & Chats
*Untitled*|[99] Archive/[01] Untitled & Scratch
*Colab*|[03] Reference Docs'

# Automation-owned or intentionally-loose names: never moved, never renamed.
protected() {
  case "$1" in
    # Adobe/Zoom/Desktop are app-owned, not filing candidates
    # (app-seeded dirs and the ~/Desktop symlink through the personal Mac's
    # tree).
    # Downloads is the downloads-sweep inbox's Drive side (2026-09-06), a
    # fixed name every host writes to. Claude/ and Configuration/ left this
    # list on 2026-09-19 with the layout that retired them: one still there
    # is a leftover to report, not a folder to protect.
    .*|"Meet Recordings"|"Google Meet"|Adobe|Zoom|Desktop|Downloads|"Shared drives") return 0 ;;
    # Folders Google's own apps create at the root and write back into by
    # that name. The `*Colab*` rule below is for a loose notebook; applied
    # to Colab's own folder on every switch it would move it into
    # [03] Reference Docs and Colab would make a fresh one at the root the
    # next time, the same fragmentation the fixed names avoid (2026-09-19).
    "Colab Notebooks"|"Google AI Studio") return 0 ;;
    "_Filing System README.md") return 0 ;;
    # The machine's own area in the iCloud tree (2026-09-19): the age key, the
    # SSH restore folder, Certificates and Apps. It is not one of the human's
    # areas, so nothing is ever filed INTO it, it is never renamed, and the
    # violation report does not look inside it. It is also never CREATED here
    # -- the owner's layout migration makes it by moving the files that belong in it.
    "[90] System") return 0 ;;
    # The Apps Script container is DOCUMENTED at the work Drive's root (the
    # viewer deployment; CLAUDE.md) — filing it away would only bury it.
    "Drive HTML Viewer.gscript") return 0 ;;
    # No trailing dash: the retired icloud-organise skill wrote plain _organise-manifest.tsv.
    _filing-manifest-*|_organise-manifest*) return 0 ;;
    *) return 1 ;;
  esac
}

say "filing-system: $ROOT ($ROOT_KIND root)"
[ "$APPLY" -eq 1 ] || say "  (dry run — nothing will be moved; re-run with --apply)"
if [ "$ROOT_KIND" = work ] && [ -e "$ROOT/[01] Personal" ]; then
  say "  NOTE: this work Drive holds a [01] Personal folder; personal files belong in the personal Drive — move them there by hand (never done by this script)"
fi

# ── 1. Canonical top-level folders ───────────────────────────────────────────
say ""
say "Top-level folders:"
while IFS='|' read -r canon aliases; do
  [ -n "$canon" ] || continue
  if [ -d "$ROOT/$canon" ]; then
    say "  ok       $canon"
    continue
  fi
  found=""
  IFS=',' read -ra alist <<< "$aliases"
  for a in "${alist[@]}"; do
    [ -n "$a" ] && [ -d "$ROOT/$a" ] && { found="$a"; break; }
  done
  # The "satisfied one level up" fallback is GONE (2026-09-19). It existed for
  # one case, iCloud's Backups/ sitting beside Documents/ rather than inside
  # it, and the owner's layout migration now moves that folder into the tree as the
  # real [05] Backups area. It was also unsound: it compared PLAIN names
  # against the parent directory, and on a case-insensitive volume a root
  # named "personal" made "[01] Personal" look satisfied by its own parent, so
  # the area was never created.
  if [ -n "$found" ]; then
    note "rename   $found -> $canon"
    if [ "$APPLY" -eq 1 ]; then
      mv "$ROOT/$found" "$ROOT/$canon" && record rename "$ROOT/$found" "$ROOT/$canon" \
        || act "  WARNING: could not rename $found"
    fi
  else
    note "create   $canon"
    [ "$APPLY" -eq 1 ] && { mkdir -p "$ROOT/$canon" && record create - "$ROOT/$canon"; }
  fi
done <<< "$CANON"

# ── 2. Subfolder skeletons ───────────────────────────────────────────────────
say ""
say "Subfolders:"
# A child counts as present by its PLAIN name, whatever number it carries:
# the roots number the same folder differently and matching the full name
# would create a duplicate. `area_named` is that lookup, shared with
# filing-sweep.
add_subs() {   # add_subs <parent> <newline-separated children>
  local parent="$1" list="$2" child plain existing
  [ -d "$ROOT/$parent" ] || return 0
  while IFS= read -r child; do
    [ -n "$child" ] || continue
    [ -d "$ROOT/$parent/$child" ] && continue
    plain="${child#\[*\] }"
    if existing="$(area_named "$ROOT/$parent" "$plain")"; then
      say "  ok       $parent/$(basename "$existing")  (matches '$plain')"
      continue
    fi
    note "create   $parent/$child"
    [ "$APPLY" -eq 1 ] && { mkdir -p "$ROOT/$parent/$child" && record create - "$ROOT/$parent/$child"; }
  done <<< "$list"
}
# Never on a work root, even one that still holds a [01] Personal folder.
[ "$ROOT_KIND" = personal ] && add_subs "[01] Personal" "$SUB_PERSONAL"
add_subs "[99] Archive"  "$SUB_ARCHIVE"
# Claude's own three folders are part of the canonical set too, but only in
# the ONE root paths.env actually places them in -- this host's own Drive.
# They are DERIVED from SC_ARCHIVE_DIR / SC_ARTIFACTS_DIR / SC_HIVE_DIR rather
# than listed, so the [NN] numbers stay flake.nix `claudeFolders`'s alone and
# both roles are covered by one rule: the work account's under its [01] Work,
# the personal account's under [01] Personal since 2026-09-20. iCloud's tree
# and the other account's Drive hold none of them, and a path that is not an
# "[NN] Area/[NN] Topic" pair under THIS root is skipped rather than guessed
# at. The violation report already prunes all three by name at any depth, so
# nothing here has to follow them into the new area.
# elsewhere_in_root <parent> <plain name>: the folder of that plain name under
# some OTHER area of this root, if there is one. Whatever number it carries --
# the retired spellings are the owner's layout migration's alone and are never typed
# here; `area_named` matches on the name with its "[NN] " stripped, which is
# exactly the lookup that makes this work without them.
elsewhere_in_root() {   # -> prints the path, or returns 1
  local parent="$1" plain="$2" area found
  while IFS= read -r area; do
    [ -d "$area" ] || continue
    [ "$area" = "$ROOT/$parent" ] && continue
    if found="$(area_named "$area" "$plain")"; then printf '%s' "$found"; return 0; fi
  done < <(find "$ROOT" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort)
  return 1
}
claude_subs() {
  local d rel parent child plain older
  for d in "${SC_ARCHIVE_DIR:-}" "${SC_ARTIFACTS_DIR:-}" "${SC_HIVE_DIR:-}"; do
    [ -n "$d" ] || continue
    case "$d" in "$ROOT"/*) rel="${d#"$ROOT"/}" ;; *) continue ;; esac
    parent="${rel%/*}"; child="${rel##*/}"
    [ "$parent" != "$rel" ] || continue          # directly at the root: not ours
    case "$parent" in */*) continue ;; esac      # deeper than one area
    # NEVER create it while the same folder still sits under another area (the
    # PR #54 review). The owner's layout migration runs first in the switch, but it can
    # be skipped -- an unmounted Drive, its 600 s bound, claude-hive holding
    # the lock -- and creating the destination behind it would cost that move
    # its ONE clean rename and send the next run down the entry-by-entry merge
    # path instead, for no gain: the folder is about to arrive with its
    # contents.
    plain="${child#\[*\] }"
    if [ ! -d "$ROOT/$parent/$child" ] && older="$(elsewhere_in_root "$parent" "$plain")"; then
      say "  wait     $parent/$child  (still at ${older#"$ROOT"/} — the owner's layout migration moves it; not created here)"
      continue
    fi
    add_subs "$parent" "$child"
  done
}
claude_subs

# ── 3. Loose files at the root ───────────────────────────────────────────────
say ""
say "Loose items at the root:"
moved=0; left=0
while IFS= read -r item; do
  name="$(basename "$item")"
  case "$name" in '['*) continue ;; esac      # already a numbered folder
  protected "$name" && continue
  dest=""
  while IFS='|' read -r pat target; do
    [ -n "$pat" ] || continue
    # shellcheck disable=SC2254
    case "$name" in $pat) dest="$target"; break ;; esac
  done <<< "$RULES"
  if [ -n "$dest" ] && [ "$ROOT_KIND" = work ]; then
    case "$dest" in
      "[01] Personal"*)
        say "  unfiled  $name   (looks personal; the work Drive has no [01] Personal — move it to the personal Drive by hand)"
        left=$((left + 1))
        continue ;;
    esac
  fi
  if [ -z "$dest" ]; then
    say "  unfiled  $name   (no rule matched — left at the root)"
    left=$((left + 1))
    continue
  fi
  if [ -e "$ROOT/$dest/$name" ]; then
    say "  SKIP     $name -> $dest (a file of that name is already there)"
    continue
  fi
  note "file     $name -> $dest/"
  moved=$((moved + 1))
  if [ "$APPLY" -eq 1 ]; then
    mkdir -p "$ROOT/$dest" 2>/dev/null
    mv "$item" "$ROOT/$dest/" && record move "$item" "$ROOT/$dest/$name" \
      || act "  WARNING: could not move $name"
  fi
done < <(find "$ROOT" -mindepth 1 -maxdepth 1 2>/dev/null | sort)

# ── 4. The spec itself, generated ────────────────────────────────────────────
# The README follows the map (2026-09-19): it is generated from the template
# for this root's kind and rewritten whenever it differs, so a change to the
# map in this file reaches every root at the next switch. Its first line is
# the marker below. A README that differs WITHOUT the marker is someone's own
# text (or one from before the marker existed): it is renamed once into
# [99] Archive under a dated name, never deleted, before the generated one is
# written. A rename needs no read, so a dataless README (Drive "Stream
# files", an evicted iCloud file) is never opened: reading a stub can block
# (scripts/lib/fs.sh). Such a stub is judged by its size alone -- the
# generated text is deterministic, so a stub the template's exact size is
# taken to be the generated one and left alone; any other size is archived
# and replaced.
README_MARKER='<!-- Generated by filing-system (system-config scripts/filing-system.sh) from its template for this root. Edits here are overwritten at the next nix-switch; change the template instead. -->'
readme_text() {   # readme_text <work|personal>
  local kind="$1"
  # The numbers THIS root's system uses (see "ONE SCHEME" in the header). The
  # names are the same in every root; only the numbers move, and they move
  # together, so they are computed once here and substituted into one
  # template. A quoted heredoc plus sed, not an unquoted one: the text is full
  # of backticks and an unquoted heredoc would run them.
  local n_work n_ref n_qs n_bk
  if [ "$kind" = work ]; then n_work='[01]'; n_ref='[02]'; n_qs='[03]'; n_bk='[04]'
  else                        n_work='[02]'; n_ref='[03]'; n_qs='[04]'; n_bk='[05]'; fi
  # Claude's three folders keep their own names out of this template: their
  # numbers differ per account (flake.nix `claudeFolders`) and a README that
  # spelled them would be a second place they live. paths.env's basenames are
  # the source; a root reconciled with no paths.env at all gets the names
  # without numbers, which is still true prose.
  # Each is escaped for the sed below because "Artifacts & Reports" contains
  # "&", which a sed replacement expands to the WHOLE MATCH -- the folder
  # would have been named "@CA@ Reports" in every README.
  local c_conv c_art c_hive
  c_conv="$(basename "${SC_ARCHIVE_DIR:-Claude Conversations}")"
  c_art="$(basename "${SC_ARTIFACTS_DIR:-Artifacts & Reports}")"
  c_hive="$(basename "${SC_HIVE_DIR:-Claude Hive}")"
  c_conv="${c_conv//&/\\&}"; c_art="${c_art//&/\\&}"; c_hive="${c_hive//&/\\&}"
  printf '%s\n' "$README_MARKER"
  cat <<'SPEC'
# Filing system (Jeff Su method)

From "This Simple File Management System Changed My Life!"
(youtube.com/watch?v=MM-MPS57qKA). ONE scheme in every root -- both Google
Drive accounts and iCloud (inside `Documents/`): the same folder NAMES,
numbered contiguously from `[01]`, with `[01]` the root's primary area. The
personal system starts at `[01] Personal`; the work Drive holds no personal
material, so it starts at `[01] Work` and every later area moves down one.
`scripts/filing-system.sh` in the system-config repo applies this spec to each
Mac's own roots on every nix-switch and writes this file.

## Rules

- Numbered top-level folders, `[NN]`-prefixed. Subfolders also get `[NN]`
  prefixes. `[NN] Area/[NN] Topic/file` is the deepest a document should sit;
  anything deeper is reported by `filing-system --report`.
- New dated files: `yyyymmdd_Keyword.ext` (e.g. `20260801_InboxZeroTraining.pptx`).
  Evergreen docs get stable, searchable names.
- Prefer Drive **shortcuts** over copies for anything shared with you.
- Star at most ~5 frequently-used items; rely on search operators
  (`type:spreadsheet`, `owner:me`, `before:2026-01-01`) instead of browsing.
- Inactive things go to `[99] Archive` -- archiving beats deleting AND beats
  letting the root rot. The weekly `filing-sweep` moves an inbox item past its
  age (Downloads after 60 days, QuickShare after 30) into
  `[99] Archive/[04] Download Dumps/` as `yyyymmdd_<name>`.

## The tree

SPEC
  if [ "$kind" = personal ]; then
    cat <<'SPEC' | sed -e "s/@CONV@/$c_conv/g" -e "s/@ART@/$c_art/g" -e "s/@HIVE@/$c_hive/g"
- `[01] Personal` -- finance & tax, career, identity, legal & patents, media,
  customisations; in the personal Drive also the historical `[06] Plans`
  folder if it still exists. Apple Notes became the Master Plan on 2026-10-16;
  the old folder is left in place, and its Git history stays local. Never in
  the work Drive.

  In the personal Drive it also holds that Mac's own Claude output, moved here
  from `[02] Work` on 2026-09-20 because it is personal material: `@CONV@`
  (transcripts), `@ART@` (every Artifact published from a Claude session, each
  with a viewer-link `.txt` beside it) and `@HIVE@` (that Mac's Claude memory,
  rules and plans). Not in iCloud, which holds none of the three.
SPEC
  fi
  cat <<'SPEC' | sed -e "s/@WORK@/$n_work/g"
- `@WORK@ Work` -- per-project folders, builds, recordings, screenshots,
  reports, presentations, trackers, scripts.
SPEC
  # The Claude paragraph is a continuation of the Work bullet above, so it is
  # written here rather than with the rest of the tree.
  if [ "$kind" = work ]; then
    cat <<'SPEC' | sed -e "s/@CONV@/$c_conv/g" -e "s/@ART@/$c_art/g" -e "s/@HIVE@/$c_hive/g"

  This Mac's own Claude output lives in that area too: `@CONV@` (transcripts),
  `@ART@` (every Artifact published from a Claude session, each with a
  viewer-link `.txt` beside it) and `@HIVE@` (that Mac's Claude memory, rules
  and plans). In the personal Drive the three sit under `[01] Personal`
  instead -- one scheme, each root's own numbers.
SPEC
  fi
  cat <<'SPEC' | sed -e "s/@REF@/$n_ref/g" \
                      -e "s/@QS@/$n_qs/g"    -e "s/@BK@/$n_bk/g"
- `@REF@ Reference Docs` -- templates, training material, rulesets; in iCloud
  also `bootstrap.sh`, the fresh-Mac bootstrapper every switch republishes.
- `@QS@ QuickShare` -- temporary staging for sharing; emptied into
  `[99] Archive/[04] Download Dumps/` once an item is 30 days old
- `@BK@ Backups` -- resilience snapshots per host, written by
  `resilience-backup` into the cloud that does NOT hold that Mac's hive
- `[99] Archive` -- dumps, duplicates, scratch. `_filing-manifest-*.tsv` there
  logs every move this script made (when, action, from, to), so anything can
  be traced back or undone.
SPEC
  # Said only where the machine's area still has that name: an owner may keep
  # it elsewhere (owner.nix `cloud.system`), and this file then has no
  # `[90] System` to describe.
  if [ "$kind" = personal ] && { [ -z "${SC_ICLOUD_SYSTEM:-}" ] || [ "${SC_ICLOUD_SYSTEM##*/}" = "[90] System" ]; }; then
    cat <<'SPEC'
- `[90] System` -- iCloud only, and the MACHINE's area, not yours: the age
  key, `SSH/`, `Credentials/`, `Certificates/` and `Apps/`, and where they
  are turned on `Flake/` (the copy of a flake kept on no git host) and
  `iOS Setup/` (what `ios-setup` puts on a phone). `filing-system` never
  files into it, never renames it and never reports on it; nothing else
  should put anything there.
SPEC
  fi
  cat <<'SPEC'

## Fixed names outside the tree

- Each Drive: `Downloads/` (the Mac's download inbox is swept here within
  seconds; kept moving, never filed into), `Desktop/` on a Drive whose Mac has
  no iCloud Desktop (that Mac's Desktop; kept empty by the same sweep), and Google's own
  `Google Meet/`, `Zoom/`, `Drive HTML Viewer.gscript` (the viewer the
  artifact links go through).
- iCloud: `Desktop/` (kept empty) and `Downloads/` (where the iPhone's Safari
  saves; a Mac with iCloud filing empties it into its Drive's `Downloads/`). Both are
  Apple's own, which is why they stay at the root -- everything else this
  fleet used to keep there moved into `Documents/` on 2026-09-19, so the Files
  app on an iPhone opens straight onto the numbered tree.

## On an iPhone or iPad

Favourite `Documents`, `[01] Personal`, the work Drive's `[01] Work` and
QuickShare in the Files app, and turn on Keep Downloaded / Available offline
for the folders you need without a network. Neither can be set from the Mac.

Scripts reference these by path. Each Mac writes Claude data to ONE Google
account -- declared in hosts/registry.nix (`claudeAccount`), never discovered by
globbing the mounts -- so the two machines' Claude data never mixes.
SPEC
}

say ""
README="$ROOT/_Filing System README.md"
WANT="$(mktemp -t filing-readme)"
readme_text "$ROOT_KIND" > "$WANT"
readme_state=""   # current | missing | marked | foreign
if [ ! -e "$README" ] && [ ! -L "$README" ]; then
  readme_state=missing
elif [ -L "$README" ] || [ ! -f "$README" ]; then
  act "  WARNING: _Filing System README.md is not a regular file -- left alone"
elif ! has_local_bytes "$README"; then
  if [ "$(/usr/bin/stat -f %z "$README" 2>/dev/null)" = "$(/usr/bin/stat -f %z "$WANT")" ]; then
    readme_state=current
  else
    readme_state=foreign
  fi
elif cmp -s "$README" "$WANT"; then
  readme_state=current
elif [ "$(head -n 1 "$README" 2>/dev/null)" = "$README_MARKER" ]; then
  readme_state=marked
else
  readme_state=foreign
fi

case "$readme_state" in
  current) say "Spec: _Filing System README.md is current" ;;
  missing|marked|foreign)
    if [ "$readme_state" = foreign ]; then
      arch="$ROOT/[99] Archive/_Filing System README (replaced $(date +%Y-%m-%d)).md"
      [ -e "$arch" ] && arch="$ROOT/[99] Archive/_Filing System README (replaced $(date +%Y-%m-%d_%H%M%S)).md"
      note "archive  _Filing System README.md -> [99] Archive/$(basename "$arch")  (not generated by this script)"
      if [ "$APPLY" -eq 1 ]; then
        mkdir -p "$ROOT/[99] Archive" 2>/dev/null
        mv -n "$README" "$arch" 2>/dev/null
        # mv -n exits 0 when it skips: the rename happened only if the source is gone.
        if [ -e "$README" ]; then
          act "  WARNING: could not move the old README aside -- not replacing it"
          readme_state=""
        else
          record archive "$README" "$arch"
        fi
      fi
    fi
    if [ -n "$readme_state" ]; then
      case "$readme_state" in
        missing) note "create   _Filing System README.md" ;;
        foreign) note "write    _Filing System README.md (generated, in its place)" ;;
        *)       note "rewrite  _Filing System README.md (the template changed)" ;;
      esac
      if [ "$APPLY" -eq 1 ]; then
        # Written beside it and renamed over it, so a reader never sees half.
        if cp "$WANT" "$README.tmp.$$" 2>/dev/null && mv -f "$README.tmp.$$" "$README" 2>/dev/null; then
          record readme - "$README"
        else
          rm -f "$README.tmp.$$"
          act "  WARNING: could not write _Filing System README.md"
        fi
      fi
    fi
    ;;
esac
rm -f "$WANT"

# ── 5. The violation report ──────────────────────────────────────────────────
# See "THE VIOLATION REPORT" in the header. Names and metadata only: one
# `find` that prunes what it must never look at, plus one listing per inbox.
# LAST, so a bound that kills it never costs the reconcile above. The counts
# go to STATE_DIR (defined at the top, beside the lock).
DL_DAYS="${SC_FILING_DOWNLOADS_EXPIRY_DAYS:-60}"
QS_DAYS="${SC_FILING_QUICKSHARE_EXPIRY_DAYS:-30}"


V_DEEP=0; V_DDIR=0; V_CONT=0; V_AGE=0
# The four lists go to files in this run's scratch dir, one append per line:
# grown as shell strings they were quadratic (the PR #217 review, M4: 67 s for
# the report of a 20k-file root, 0.9 s at 2k).
_tidy_tmp || { act "filing-system: no scratch directory for the violation lists -- report skipped"; exit 1; }
DEEP_FILE="$TIDY_TMP/deep"; DDIR_FILE="$TIDY_TMP/ddir"; CONT_FILE="$TIDY_TMP/cont"; AGE_FILE="$TIDY_TMP/age"
: > "$DEEP_FILE"; : > "$DDIR_FILE"; : > "$CONT_FILE"; : > "$AGE_FILE"
# The exemption table is lib/filing.sh's FILING_EXEMPT, resolved once against
# this root; the report below and every tidy action walk through it.
ROOT_MEDIUM="$(filing_root_medium "$ROOT")"
EXEMPT_DIRS="$(filing_exempt_dirs "$ROOT" "$ROOT_KIND" "$ROOT_MEDIUM")"
filing_prune_args "$EXEMPT_DIRS"
if [ $((DO_DEPTH + DO_DEDUPE + DO_NAMES)) -gt 0 ]; then
  # Order matters: depth first (flattening is what creates the duplicates and
  # the names the next two see), then dedupe, then names, so a "Name (1)" that
  # is an exact copy is dropped rather than renamed onto its twin.
  [ "$DO_DEPTH" -eq 0 ] || filing_tidy_depth
  [ "$DO_DEDUPE" -eq 0 ] || filing_tidy_dedupe
  [ "$DO_NAMES" -eq 0 ] || filing_tidy_names
  filing_tidy_summary
fi
scan_violations() {
  local p rel name cont_prefix="" slashes n is_cont
  exec 3>>"$DEEP_FILE" 4>>"$DDIR_FILE" 5>>"$CONT_FILE" 6>>"$AGE_FILE"
  # Three things are counted, none of them by name: a FILE past level 3, a
  # FOLDER past level 2, and a container (an .app, venv, .git ...) wherever it
  # sits. Nothing is pruned but the table's machine-owned trees -- not
  # [99] Archive, not a container (the 2026-10-21 survey found 11,000 files
  # the old pruning never saw). A container is counted ONCE: find lists a
  # parent before its children, so everything under the last container seen
  # is skipped as a container (its files and folders still count as deep).
  while IFS= read -r -d '' p; do
    rel="${p#./}"
    # A document package is a folder on disk and a FILE to its owner: the walk
    # prints one only at file depth, and it counts as a file here.
    if [ -d "$ROOT/$rel" ] && ! filing_is_package "${rel##*/}"; then
      name="${rel##*/}"
      is_cont=0
      for n in $FILING_CONTAINER_NAMES; do
        # shellcheck disable=SC2254
        case "$name" in $n) is_cont=1 ;; esac
      done
      if [ "$is_cont" -eq 1 ] && { [ -z "$cont_prefix" ] || [ "${rel#"$cont_prefix"/}" = "$rel" ]; }; then
        cont_prefix="$rel"
        printf '%s\n' "$rel" >&5; V_CONT=$((V_CONT + 1))
      fi
      slashes="${rel//[!\/]/}"
      if [ "${#slashes}" -ge 2 ]; then
        printf '%s\n' "$rel" >&4; V_DDIR=$((V_DDIR + 1))
      fi
    else
      printf '%s\n' "$rel" >&3; V_DEEP=$((V_DEEP + 1))
    fi
  done < <(filing_walk "$ROOT")

  # The inboxes, by age of the item itself. -mtime is metadata; a dotfile is
  # Finder state, never an inbox item.
  local dir label days e
  for label in "Downloads|$DL_DAYS" "QuickShare|$QS_DAYS"; do
    days="${label#*|}"; label="${label%|*}"
    if [ "$label" = Downloads ]; then dir="$ROOT/Downloads"
    else dir="$(area_named "$ROOT" QuickShare)" || dir=""; fi
    [ -n "$dir" ] && [ -d "$dir" ] || continue
    while IFS= read -r -d '' e; do
      case "$(basename "$e")" in .*) continue ;; esac
      past_age "$e" "$days" || continue
      printf '%s\tover %sd\n' "${e#"$ROOT"/}" "$days" >&6; V_AGE=$((V_AGE + 1))
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  done
  exec 3>&- 4>&- 5>&- 6>&-
}

# The counts file `pending` reads: one per root, named after the root, so the
# two roots a Mac with iCloud filing reconciles never overwrite each other. Written by
# every run, so the numbers a switch prints are that switch's -- and it carries
# the PREVIOUS run's counts forward, because `pending` names a root only when
# something CHANGED (or on the first report). A standing number nobody can
# drive to zero is not a reminder, it is noise (PR #26 review).
write_counts() {
  local slug f first=1 tab tmp
  tab="$(printf '\t')"
  slug="$(_root_slug "$ROOT")"
  mkdir -p "$STATE_DIR" 2>/dev/null || return 0
  f="$STATE_DIR/$slug.counts"
  # A temporary name of this run's own (a dry run holds no lock, so two runs
  # can write the counts at once), renamed over the file in one step.
  tmp="$(mktemp "$f.XXXXXX" 2>/dev/null)" || return 0
  # The previous run's numbers, read as DATA (counts_read validates every
  # count as an integer). A file that cannot be read at all counts as a first
  # report, so a genuine change is never swallowed by a corrupt one.
  if counts_read "$f"; then first=0; else CNT_DEEP=""; CNT_CONTAINERS=""; CNT_AGED=""; fi
  {
    printf 'ROOT%s%s\n' "$tab" "$ROOT"
    printf 'KIND%s%s\n' "$tab" "$ROOT_KIND"
    printf 'DEEP%s%s\nCONTAINERS%s%s\nAGED%s%s\n' \
      "$tab" "$V_DEEP" "$tab" "$V_CONT" "$tab" "$V_AGE"
    printf 'PREV_DEEP%s%s\nPREV_CONTAINERS%s%s\nPREV_AGED%s%s\n' \
      "$tab" "${CNT_DEEP:-$V_DEEP}" "$tab" "${CNT_CONTAINERS:-$V_CONT}" "$tab" "${CNT_AGED:-$V_AGE}"
    printf 'FIRST%s%s\n' "$tab" "$first"
    printf 'SCANNED%s%s\n' "$tab" "$(date +%s)"
  } > "$tmp" 2>/dev/null && mv -f "$tmp" "$f" 2>/dev/null || rm -f "$tmp"
  # The retired location (this PR's own first shape), removed once: its files
  # are orphaned the moment the state moves, and a stale counts file that
  # nothing updates would be read by nothing and puzzle whoever found it.
  if [ -d "$HOME/.local/state/filing-system" ]; then
    rm -f "$HOME/.local/state/filing-system"/*.counts 2>/dev/null
    rmdir "$HOME/.local/state/filing-system" 2>/dev/null || true
  fi
}

scan_violations
write_counts
if [ "$REPORT" -eq 1 ]; then
  printf '\nViolations in %s (names and metadata only; nothing was opened)\n' "$ROOT"
  # A real root lists thousands of these, so the lists are capped (the
  # counts are not): FILING_REPORT_LIMIT=0 prints every line.
  limit_list() {   # limit_list <list file> <total>
    local lim="${FILING_REPORT_LIMIT:-200}"
    if [ "$lim" -gt 0 ] && [ "$2" -gt "$lim" ]; then
      head -n "$lim" "$1" | sed 's/^/    /'
      printf '    ... and %s more (FILING_REPORT_LIMIT=0 lists all)\n' "$(($2 - lim))"
    else
      sed 's/^/    /' "$1"
    fi
  }
  printf '\n  Deeper than [NN] Area/[NN] Topic/file (%s):\n' "$V_DEEP"
  limit_list "$DEEP_FILE" "$V_DEEP"
  printf '\n  Folders deeper than [NN] Area/[NN] Topic (%s):\n' "$V_DDIR"
  limit_list "$DDIR_FILE" "$V_DDIR"
  printf '\n  Containers a filing tree should not hold (%s):\n' "$V_CONT"
  sed 's/^/    /' "$CONT_FILE"
  printf '\n  Inbox items past their age -- Downloads %sd, QuickShare %sd (%s):\n' \
    "$DL_DAYS" "$QS_DAYS" "$V_AGE"
  sed 's/^/    /' "$AGE_FILE"
  printf '\n  filing-sweep --dry-run shows what the weekly sweep would move.\n'
elif [ $((V_DEEP + V_DDIR + V_CONT + V_AGE)) -gt 0 ]; then
  say ""
  say "Violations: $V_DEEP file(s) and $V_DDIR folder(s) too deep, $V_CONT container(s), $V_AGE inbox item(s) past their age."
  say "  filing-system --report --root \"$ROOT\"   lists them"
fi

say ""
say "Summary: $moved item(s) to file, $left unfiled (left at the root)."
flush_manifest
[ "$APPLY" -eq 1 ] || [ "$REPORT" -eq 1 ] || say "Re-run with --apply to make these changes."
exit 0
