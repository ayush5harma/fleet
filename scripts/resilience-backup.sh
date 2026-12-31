#!/usr/bin/env bash
# Weekly data-resilience snapshot, where the host DECLARES it goes (lib/resilience.sh
# resilience_dest_root, SC_RESILIENCE_DEST: icloud -> the iCloud backups root, the
# other provider from a hive kept in Drive; drive -> this Mac's own Drive, with a
# real local dir when it is not mounted; not said -> nothing is written). The
# personal role declares the first and the work role the second. It writes
# git bundles of system-config + historical Plans and tars of claude-hive and
# ~/.claude settings+skills; the age key is excluded by default
# (RESILIENCE_INCLUDE_AGE_KEY=1 overrides). Runs from a
# launchd agent (hosts/common/home/services.nix, Sun 04:30) and by hand as
# `resilience-backup`. Retention: last RESILIENCE_KEEP (default 8) snapshots per
# host. Log: ~/.cache/system-config/resilience-backup.log
#
# TWO THINGS CHANGED ON 2026-11-30 (the flake declares, Drive keeps; sign-ins never
# go to a cloud).
#  - A host that declares destination `drive` writes to its own Drive (lib/resilience.sh), not
#    the shared iCloud, which put a corporate Mac's hive in a personal Apple account.
#    A host that declares `icloud` did not change: its hive is in its own Drive, so its backup
#    stays in iCloud, the other provider. Snapshots written before then stay
#    readable at resilience_legacy_root. With `drive` this host's own folder
#    there is still PRUNED by the window it always had, because they hold
#    mcp-auth.tgz (sign-ins) and nothing else would ever remove them; with
#    `icloud` that root is the destination and the ordinary retention covers
#    it (prune_legacy does nothing there); the comment there says when the rest
#    can go.
#  - ~/.mcp-auth is no longer tarred. It holds OAuth sign-ins, which are not a
#    backup's business in any cloud: a lost login is repeated by hand
#    (`mcp-auth-warm`), a leaked one is an incident. Old snapshots still carry
#    mcp-auth.tgz in the legacy root.
#
# A REPOSITORY GOES ONLY TO ITS OWN SIDE'S CLOUD (2026-11-30, review finding 1).
# The first version of the move bundled system-config (it carries both Macs'
# encrypted secrets) and the plans history into whichever Drive this host has, so
# the work Mac put personal Git history in the work account. A repository
# is judged by git_wip_side, the rule the Git WIP backup keeps (PR #222): its GitHub
# owner against this host's role. One of this host's side goes into this host's
# snapshot; every other one (the other side's, an undeclared owner, no role)
# is bundled where it went before this change, <legacy root>/<host>/<same
# snapshot>/, so nothing loses its backup. With `icloud` the snapshot IS in
# the legacy root, so every bundle lands in the one folder.
#
# EVERYTHING IS BUILT AND CHECKED LOCALLY, THEN PUBLISHED BY COPY. A launchd job
# can stat a Drive folder but not list it or read a file there (measured
# 2026-11-30, scripts/lib/agent-hive.sh), so a tar or bundle written straight
# into the snapshot and read back for its check would fail from the weekly agent
# in the one place the destination now is. Each artefact is made in
# ~/.cache/system-config/resilience-stage, judged there, and published with a
# write-only copy whose result is confirmed by size alone.
#
# AN ARTEFACT THAT CANNOT BE PUBLISHED IS KEPT, NOT LOST (finding 9). Nobody has
# shown that a launchd job can CREATE a file in a Drive folder either (it cannot
# list or read one). When a publish fails -- the folder cannot be made, the copy
# fails, the size at the destination is not the size sent -- the artefact is
# staged under ~/.local/state/system-config/resilience-backup/unpublished/<key>/
# beside a DEST file naming where it belongs, one line is logged, and the run
# exits non-zero with the verdict `FAILED (unpublished)`: the parenthesised form
# `pending` leaves to `fleet doctor`, which reports whatever is still staged as a
# gap. Every run -- the switch's --hive-only pass is the one that can write there
# for certain -- first publishes what is staged, and never over a newer file.
#
# THE WEEKLY RUN CANNOT BACK UP THE HIVE, AND NEVER COULD (measured 2026-09-20).
# Reading the Google Drive FileProvider mount the hive lives on is TCC-gated,
# the agent's program is /bin/sh, which holds no Full Disk Access row, and a
# launchd agent has no responsible app to inherit one from -- so lstat of the
# hive succeeds while every read is refused, and `claude-hive.tgz` was an empty
# 124-byte archive in every snapshot from 2026-07-26 to 2026-09-20 while the run
# logged "COMPLETED WITH WARNINGS". Extended attributes and dataless stubs were
# both refuted; the measurement is beside
# pack_hive below. Granting /bin/sh Full Disk Access would grant every shell
# script on the Mac, so the agent is not fixable.
#
# THE SWITCH IS THEREFORE THE RUN THAT ACTUALLY COPIES THE HIVE. `--hive-only`
# is the --hive-backup drive job (sc.driveJobs, hosts/common/home/
# activation.nix, after the hive), forked from the switch as the user in the
# terminal that invoked it -- and that terminal HAS the grant. It packs the hive
# into the newest existing snapshot, repairing the one the weekly agent could
# not finish, and is free when the hive has not changed since the last good tar.
# The weekly agent keeps running as the FAILURE SIGNAL, not as the backup: it is
# what notices a hive that stopped being readable at all, and `pending` reads
# what it left.

set -uo pipefail

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# resilience_dest_root / resilience_newest_snapshot: shared with
# pending-setup.sh, which reports on what this writes.
# shellcheck disable=SC1091
. "$_LIBDIR/resilience.sh"
# single_flight_lock: the weekly agent and the switch's --hive-only run write
# into the same snapshot tree, and the switch can land on top of a long weekly
# run (or the reverse). The same lock claude-hive and the downloads sweep use.
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# sc_fleet_scripts: messages-backup.sh is fleet's, which a flake of your own
# does not hold.
# shellcheck disable=SC1091
. "$_LIBDIR/checkout-layout.sh"
# cloud_fetch_tree: the settings folder below may be in iCloud.
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
unset _LIBDIR

sc_seed_path "/usr/bin" "/bin"

USAGE='usage: resilience-backup [--hive-only | --messages]'
HIVE_ONLY=0
case "${1:-}" in
  --hive-only) HIVE_ONLY=1 ;;
  # The Messages backup under this command's name. It is a separate script with
  # its own log, lock, destination and retention -- the snapshot tree here is
  # not where a readable conversation archive belongs -- so this hands over
  # rather than growing a third mode, and there is still ONE implementation.
  # scripts/messages-backup.sh gates itself on the declared host feature.
  --messages)
    _MB="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/messages-backup.sh"
    if [ ! -f "$_MB" ]; then
      # The checkout: the environment, then paths.env, which sc_load_paths has
      # not read yet at this point (2026-12-13); the old probe built
      # "/scripts/messages-backup.sh" when neither named one and exec'd that.
      _sc_r="${SC_SYSTEM_REPO:-}"
      [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
      [ -n "$_sc_r" ] || { echo "resilience-backup: cannot find messages-backup.sh (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
      _MB="$(sc_fleet_scripts "$_sc_r")/messages-backup.sh"
      [ -f "$_MB" ] || { echo "resilience-backup: cannot find messages-backup.sh at $_MB" >&2; exit 1; }
    fi
    exec bash "$_MB" ;;
  -h|--help)   printf '%s\n' "$USAGE"; exit 0 ;;
  "")          ;;
  *)           printf '%s\n' "$USAGE" >&2; exit 2 ;;
esac

# The snapshot directory and retention window are keyed on the host name, so
# it must be the DECLARED one: paths.env (SC_HOST) first, then HostName, never
# LocalHostName -- macOS renames that on a Bonjour collision ("<name>-2"),
# which would start a second, unpruned directory.
sc_load_paths
HOST="$(sc_host)"
ICLOUD="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
KEEP="${RESILIENCE_KEEP:-8}"
# An integer of at least 1, checked before the log is made or anything is
# written (2026-12-13): 0 made the retention below delete every snapshot,
# the one this run had just written included, and a word made `$((KEEP + 1))`
# fail inside a subshell that hid it. 10# keeps a leading zero decimal ("08").
case "$KEEP" in
  ''|*[!0-9]*) echo "resilience-backup: RESILIENCE_KEEP must be an integer of at least 1 (got '$KEEP')" >&2; exit 2 ;;
esac
if [ "${#KEEP}" -gt 6 ] || [ "$((10#$KEEP))" -lt 1 ]; then
  echo "resilience-backup: RESILIENCE_KEEP must be an integer of at least 1 (got '$KEEP')" >&2; exit 2
fi
KEEP="$((10#$KEEP))"
LOG="$HOME/.cache/system-config/resilience-backup.log"
log_init "$LOG"

# Stdout is for a human running this by hand; $LOG is the durable record,
# per "Every scheduled job runs in the background band" in CLAUDE.md.
log() { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
# logq: the durable record only. The --hive-only run happens on EVERY switch,
# and a switch that changed nothing must print nothing (the "silent when clean"
# contract pending-setup.sh is held to); its uninteresting outcomes go here.
logq() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }

# publish_file <staged file> <destination>: a copy that only WRITES to the
# destination (a hidden temp beside it, renamed into place, so an interrupted run
# leaves the previous file) and is confirmed by size alone, because the
# destination may be a Drive folder this process cannot read.
publish_file() {
  local src="$1" dst="$2" tmp
  tmp="$(dirname "$dst")/.$(basename "$dst").$$"
  if cp "$src" "$tmp" 2>/dev/null && chmod 644 "$tmp" 2>/dev/null && mv -f "$tmp" "$dst" 2>/dev/null \
     && [ "$(/usr/bin/stat -f %z "$dst" 2>/dev/null || echo -1)" = "$(/usr/bin/stat -f %z "$src" 2>/dev/null || echo -2)" ]; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null
  return 1
}
# unpub_key <destination dir>: the staging folder's name. The snapshot's own name
# alone is not enough: the Drive and the legacy root both hold a folder of that name.
unpub_key() { printf '%s-%s' "$(basename "$1")" "$(printf '%s' "$1" | /usr/bin/cksum | /usr/bin/cut -d' ' -f1)"; }
# tidy_staged <staging folder>: remove it once nothing but DEST is left.
tidy_staged() {
  [ -d "$1" ] || return 0
  [ -z "$(/usr/bin/find "$1" -type f ! -name DEST 2>/dev/null | /usr/bin/head -1)" ] && rm -rf "$1"
  return 0
}
# stage_unpublished <file> <destination dir> <name>: keep an artefact that could
# not be published. Copied to a hidden name, renamed and confirmed by size, so a
# run killed here never leaves a short file that looks staged.
stage_unpublished() {
  local src="$1" ddir="$2" name="$3" keep
  keep="$UNPUB/$(unpub_key "$ddir")"
  mkdir -p "$keep" 2>/dev/null && printf '%s\n' "$ddir" > "$keep/DEST" 2>/dev/null \
    && cp "$src" "$keep/.$name.part" 2>/dev/null && mv -f "$keep/.$name.part" "$keep/$name" 2>/dev/null \
    && [ "$(/usr/bin/stat -f %z "$keep/$name" 2>/dev/null || echo -1)" = "$(/usr/bin/stat -f %z "$src" 2>/dev/null || echo -2)" ]
}
# publish_artefact <staged file> <destination dir> <name>: 0 published and
# confirmed by size at the destination; 1 not, and the artefact is kept staged.
publish_artefact() {
  local src="$1" ddir="$2" name="$3" keep
  keep="$UNPUB/$(unpub_key "$ddir")"
  if mkdir -p "$ddir" 2>/dev/null && publish_file "$src" "$ddir/$name"; then
    # A copy staged earlier for this same place is older than the one just written.
    rm -f "$keep/$name" 2>/dev/null; tidy_staged "$keep"
    return 0
  fi
  if stage_unpublished "$src" "$ddir" "$name"; then
    log "  FAILED: publishing $name into $ddir -- kept staged at $keep/$name; the next run that can write there (the switch's resilience-backup --hive-only) publishes it"
    note_fail unpublished
  else
    log "  FAILED: publishing $name into $ddir -- and it could not be staged under $UNPUB either, so this copy is lost"
    note_fail "$name"
  fi
  return 1
}
# publish_staged: publish whatever an earlier run kept. Never over a file at the
# destination that is newer than the staged one (a later run wrote it), and a
# destination that still cannot be written leaves the artefact where it is.
publish_staged() {
  local d dest f name n=0 left=0
  [ -d "$UNPUB" ] || return 0
  for d in "$UNPUB"/*/; do
    [ -d "$d" ] || continue
    dest="$(/usr/bin/head -1 "${d}DEST" 2>/dev/null)"
    [ -n "$dest" ] || { logq "resilience-backup: ${d%/} has no DEST file, so nothing says where its artefacts belong -- left alone"; continue; }
    for f in "$d"*; do
      [ -f "$f" ] || continue
      name="$(basename "$f")"
      [ "$name" != DEST ] || continue
      if [ -e "$dest/$name" ] && [ "$dest/$name" -nt "$f" ]; then
        rm -f "$f"; logq "resilience-backup: dropped the staged $name: a newer copy is already at $dest"
        continue
      fi
      if mkdir -p "$dest" 2>/dev/null && publish_file "$f" "$dest/$name"; then
        rm -f "$f"; n=$((n + 1))
      else
        left=$((left + 1))
      fi
    done
    tidy_staged "$d"
  done
  [ "$n" -eq 0 ] || log "resilience-backup: published $n staged artefact(s) that an earlier run could not write to their destination"
  [ "$left" -eq 0 ] || logq "resilience-backup: $left staged artefact(s) still cannot be published from this run"
  return 0
}

# The hive, in THIS host's declared account — see "One Google account per
# machine" in the root CLAUDE.md for why (globbing GoogleDrive-* could
# snapshot the OTHER machine's hive and report it as this host's backup).
# SC_HIVE_DIR only: the fallbacks this had until 2026-09-19 (whatever
# ~/.claude/commands pointed at, then <iCloud>/Configuration) are gone with
# that folder, and an unset value means no hive to back up, said below.
HIVE="${SC_HIVE_DIR:-}"

# The repo's working copy (canonical remote: private GitHub); the retired
# cloud copies are no longer probed (2026-09-19).
SYSTEM_REPO="${SC_SYSTEM_REPO:-}"
if [ -z "$SYSTEM_REPO" ]; then
  # Run from the checkout itself: its parent holds flake.nix.
  _sr="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/.." 2>/dev/null && pwd)" || _sr=""
  [ -f "$_sr/flake.nix" ] && SYSTEM_REPO="$_sr"
  unset _sr
fi

# The historical Plans history remains LOCAL after Apple Notes became the
# Master Plan on 2026-10-16. The bundle preserves that history off this Mac.
PLANS_GIT_DIR="${SC_PLANS_GIT_DIR:-$HOME/Github/plans.git}"

# Which cloud, and the local fallback, are scripts/lib/resilience.sh — the one
# copy, shared with pending-setup.sh so the check can never end up reporting on
# a different directory from the one this writes.
DEST_ROOT="$(resilience_dest_root)"
LEGACY_ROOT="$(resilience_legacy_root)"
# A paths.env that does not say where the snapshot goes (it is older than this
# script) is read as neither cloud: the iCloud root is the personal Apple
# account on a Mac an employer owns, a Drive is the hive's own provider on the
# other, and until 2026-12-03 the role told them apart. Nothing is written, and
# nothing an earlier run staged is published: this stands before the lock and
# publish_staged. The line says REFUSED, not a verdict: erase-readiness and
# `pending` count an OK or FAILED line as a run, and the first review of this
# found a refusal reported as "ran 0 day(s) ago" with nothing naming it. What
# tells the owner is `pending`, which reads the same declaration, not the log.
if ! resilience_dest_declared; then
  _refused="resilience-backup"
  [ "$HIVE_ONLY" -eq 0 ] || _refused="resilience-backup --hive-only"
  log "$_refused: REFUSED -- paths.env does not say where this host's weekly snapshot goes (SC_RESILIENCE_DEST; the file is older than this script: switch first). Nothing written: no cloud is guessed"
  exit 1
fi
# Where an artefact that could not be published waits (see the header). Under
# ~/.local/state, not the cache: it is the only copy until it is published.
UNPUB="$HOME/.local/state/system-config/resilience-backup/unpublished"

# ONE RUN AT A TIME, across both callers. The weekly agent and the switch's
# --hive-only pass write into the same snapshot tree and the switch can land on
# top of a long weekly run; two of them interleaving on one snapshot directory
# is how a half-written archive gets judged good. The loser SKIPS -- the switch
# quietly (the next one retries in seconds), the weekly run loudly, because a
# skipped weekly snapshot is a week without one.
LOCK="$HOME/.cache/system-config/resilience-backup.lock"
_lock_note() { logq "resilience-backup: $*"; }
single_flight_lock "$LOCK" _lock_note; _lock_rc=$?
STAGE="$HOME/.cache/system-config/resilience-stage"
case "$_lock_rc" in
  0) trap 'single_flight_release "$LOCK"; rm -rf "$STAGE"' EXIT ;;
  *) if [ "$HIVE_ONLY" -eq 1 ]; then
       logq "resilience-backup --hive-only: another run (pid ${SFL_PID:-?}) is in progress -- skipping this one"
     else
       log "resilience-backup: another run (pid ${SFL_PID:-?}) is in progress -- skipping this one"
     fi
     exit 0 ;;
esac
unset _lock_rc
# One run owns the staging directory (it holds the lock), so whatever a killed
# run left in it is swept here, and the EXIT trap above sweeps this run's own.
rm -rf "$STAGE"
mkdir -p "$STAGE" || { log "resilience-backup: cannot create $STAGE -- aborting"; exit 1; }
# Before anything is looked at: what an earlier run kept staged goes out first,
# so a hive-only pass that finds nothing to do still drains it.
publish_staged

# WHETHER THE HIVE CHANGED: a checksum of the sorted `name size mtime` listing
# of every entry, from one find and one batched stat. Measured 21 ms over the
# real hive's 497 entries on a warm FileProvider mount (2026-09-20), which is
# what lets the switch ask on every run.
#
# IT HAS TO CARRY THE NAMES (PR #40 review, measured twice). The first version
# reduced `-type f` to count, total bytes and newest mtime, and a RENAME
# changes none of the three: `mv f1.md renamed.md` logged "hive unchanged ...
# nothing to do" and the snapshot kept the old name indefinitely. Renames and
# deletions are routine here -- renames and removals of memory
# files. Adding directories to the walk was not enough either: a rename does
# bump the containing directory's mtime, but `%m` is whole seconds, so a rename
# in the same second as the last stamp is still invisible (reproduced). The
# checksum has no such window and costs the same single pass.
#
# An unreadable or absent hive checksums an empty listing, which no stamp this
# script wrote can hold -- a stamp is only written after a pack, and a pack
# needs at least one readable file -- so it is never mistaken for "unchanged".
HIVE_STAMP="$HOME/.local/state/system-config/resilience-backup/hive.stamp"

# WHAT THE HIVE ARCHIVE LEAVES OUT (2026-12-01), and why each is safe to leave.
# On 30 Nov and 1 Dec both switch jobs were killed at their 600 s bound, and a
# hand run of --hive-only took 3 h 54 min for 2.0 G in 12,084 files: Drive had
# evicted the files and tar fetched every one, one by one. Of the hive's 18,567
# entries 8,520 sat under agy/ (6,558 of them in agy/packs) and 1,769 under
# skills-export/. Both are COPIES the flake rewrites at every switch:
#  - agy/packs: agent_hive_agy (lib/agent-hive.sh) copies every directory named
#    in ~/.gemini/config/skills.json into packs/pack-<hash>/. The flake writes
#    that file, and every source in the 2026-12-01 switch log is a /nix/store
#    path. A skill directory registered by hand outside the store would be
#    copied there too and would not come back from the flake; none exists on the
#    fleet, and its own directory is the original.
#  - skills-export: claude-hive's rsync -aL --delete of ~/.claude/skills. Only
#    the entries that are Nix store links there (the packs claude-dev.nix
#    deploys) are left out, one skills-export/<name> each. A REAL directory in
#    ~/.claude/skills -- a skill made by hand, and `synced/`, the account skills
#    Claude Code downloads itself (884 of the 1,769 files) -- is not rebuilt by
#    the flake and stays in the archive. Without a readable ~/.claude/skills
#    nothing of skills-export is excluded.
# agy/brain, agy/conversations, codex/, claude/, memory/, rules/, plans/ and
# CLAUDE.md are never excluded. claude-hive.manifest.txt, written beside the
# tar, names what was left out and what was deferred, so a restore is not
# surprised.
hive_excludes() {   # hive-relative paths, one per line
  printf '%s\n' agy/packs
  local skills="${CLAUDE_DIR:-$HOME/.claude}/skills" d
  [ -d "$skills" ] || return 0
  for d in "$skills"/*; do
    [ -L "$d" ] || continue
    case "$(readlink "$d" 2>/dev/null)" in /nix/store/*) printf 'skills-export/%s\n' "${d##*/}" ;; esac
  done
}
# HIVE_PRUNE: the find expression that skips them. find -path is a glob and the
# hive's own folder name holds brackets, so find runs from INSIDE the hive on
# `./relative` patterns with their metacharacters escaped.
HIVE_PRUNE=()
hive_prune_args() {
  local p esc
  # A path holding a newline cannot be carried by the line-based list below
  # (find is NUL-safe, stat's output and tar's -T file are not): pruned here, and
  # named by hive_scan's own find.
  HIVE_PRUNE=( \( -path "*"$'\n'"*" )
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    esc="$(printf '%s' "./$p" | /usr/bin/sed 's/[][*?\\]/\\&/g')"
    HIVE_PRUNE+=( -o -path "$esc" )
  done < <(hive_excludes)
  HIVE_PRUNE+=( \) -prune -o )
}
# The fingerprint skips the same trees: a pack rewritten by every switch would
# otherwise repack the hive every switch.
hive_fingerprint() {
  hive_prune_args
  ( cd "$1" 2>/dev/null && /usr/bin/find . "${HIVE_PRUNE[@]}" -exec /usr/bin/stat -f '%N %z %m' {} + 2>/dev/null ) \
    | /usr/bin/sort | /usr/bin/cksum
}
# The stamp is `key<TAB>value` DATA and is READ, never sourced -- the rule the
# filing counts file exists to carry (a path with a space in it parsed as an
# env-prefixed COMMAND, and a crafted value would have executed).
hive_stamp_write() {   # hive_stamp_write <tar path>
  local fp; fp="$(hive_fingerprint "$HIVE")"
  mkdir -p "$(dirname "$HIVE_STAMP")" 2>/dev/null || return 0
  {
    printf 'FINGERPRINT\t%s\n' "$fp"
    printf 'TAR\t%s\n' "$1"
    printf 'TARSIZE\t%s\n' "$(/usr/bin/stat -f%z "$1" 2>/dev/null || echo 0)"
  } >"$HIVE_STAMP.new" 2>/dev/null && mv -f "$HIVE_STAMP.new" "$HIVE_STAMP" 2>/dev/null
  return 0
}
# hive_unchanged <tar path>: true only when the hive fingerprint still matches
# the recorded one AND that exact tar is still where it was, still the size it
# was. Anything unreadable, missing or different answers false, so the cheap
# path can only ever skip work that is provably already done.
hive_unchanged() {
  [ -f "$HIVE_STAMP" ] && [ -f "$1" ] || return 1
  local k v want_fp="" want_tar="" want_size=""
  while IFS="$(printf '\t')" read -r k v; do
    case "$k" in FINGERPRINT) want_fp="$v" ;; TAR) want_tar="$v" ;; TARSIZE) want_size="$v" ;; esac
  done <"$HIVE_STAMP"
  [ -n "$want_fp" ] && [ "$want_tar" = "$1" ] || return 1
  [ "$want_size" = "$(/usr/bin/stat -f%z "$1" 2>/dev/null || echo 0)" ] || return 1
  [ "$want_fp" = "$(hive_fingerprint "$HIVE")" ]
}

# WHERE THIS RUN WRITES. The weekly run makes a new dated snapshot; the switch's
# --hive-only pass writes into the NEWEST existing one, so it REPAIRS the
# snapshot the agent could not finish rather than leaving a one-file directory
# beside it -- and the newest snapshot is exactly what `pending` reads. With no
# snapshot at all (a fresh Mac before its first Sunday) it starts one, which the
# next weekly run fills out.
# DEST_MADE records whether THIS run created the directory, because only then
# may a failure path rmdir it: under --hive-only $DEST is usually a snapshot
# somebody else wrote, and an empty one left there by some other failure is not
# this run's to remove (PR #40 review).
DEST_MADE=0
if [ "$HIVE_ONLY" -eq 1 ]; then
  DEST="$(resilience_newest_snapshot "$DEST_ROOT" "$HOST")"
  if [ -n "$DEST" ] && hive_unchanged "$DEST/claude-hive.tgz"; then
    logq "resilience-backup --hive-only: hive unchanged since the last good tar in $(basename "$DEST") -- nothing to do"
    exit 0
  fi
  # A snapshot older than a week is stale furniture: repairing its hive tar in
  # place would leave today's hive beside eight-day-old bundles under a
  # directory name that says otherwise, and `pending` reads only the newest one
  # (PR #40 review). Start a fresh one instead; the next weekly run fills it in.
  #
  # The UNCHANGED fast path above returns before this, so a hive that has not
  # moved leaves an old snapshot as the newest one and this guard never runs
  # (PR #40 delta review, measured). That is deliberate: the tar in it is
  # current -- the fingerprint says so -- and the alternative is copying the
  # same bytes into a new directory every week to keep a date tidy. The weekly
  # run makes a fresh snapshot anyway, which is what moves the vintage on.
  #
  # Judged by the snapshot's NAME, not its mtime. mtime is wrong twice over: a
  # repair WRITES into the directory, so after the first one it never looks old
  # again (caught by this change's own suite, which asked for the log line and
  # did not get it on the second pass), and the whole point is the date the
  # directory ANNOUNCES to anyone reading the backup. The names are
  # `YYYY-MM-DD_HHMMSS`, so a plain string compare against the date a week ago
  # is the test; a name that is not a date never compares less and is repaired
  # in place, which is the safe default.
  if [ -n "$DEST" ]; then
    _res_cutoff="$(date -v-7d '+%Y-%m-%d' 2>/dev/null || true)"
    if [ -n "$_res_cutoff" ] && [[ "${DEST##*/}" < "$_res_cutoff" ]]; then
      logq "resilience-backup --hive-only: newest snapshot ${DEST##*/} is older than $_res_cutoff -- starting a new one rather than mixing vintages"
      DEST=""
    fi
    unset _res_cutoff
  fi
  [ -n "$DEST" ] || { DEST="$DEST_ROOT/$HOST/$(date '+%Y-%m-%d_%H%M%S')"; DEST_MADE=1; }
else
  DEST="$DEST_ROOT/$HOST/$(date '+%Y-%m-%d_%H%M%S')"; DEST_MADE=1
fi
# An unwritable snapshot folder no longer ends the run: the artefacts are still
# built and judged here, and each is kept staged when it cannot be published.
mkdir -p "$DEST" 2>/dev/null || log "resilience-backup: cannot create $DEST -- the artefacts are built here and kept staged until a run that can write there publishes them"

fail=0
# WHICH parts failed, not just that something did (PR #40 delta review). On
# this fleet the weekly run's hive tar fails BY CONSTRUCTION -- pack_hive hits
# the TCC wall every Sunday and always will -- so a bare "FAILED" verdict is
# the steady state this change establishes, and `pending` reading it as "the
# weekly run failed, go and re-run it by hand" would fire on every switch of
# both Macs for ever, with a false explanation and the very toil this change
# abolished. The verdict therefore names the parts, and `pending` skips the
# one it already judges for itself (the hive, through the snapshot's own size).
FAILED_PARTS=""
note_fail() { fail=1; case " $FAILED_PARTS " in *" $1 "*) ;; *) FAILED_PARTS="${FAILED_PARTS:+$FAILED_PARTS }$1" ;; esac; }

# Git repos -> single-file bundles, verified after writing.
# bundle_repo <name> <repo|bare> <path>: a working tree for system-config, a
# directory of its own (no work tree beside it) for Plans.
# Retention: keep the newest $KEEP snapshot dirs for this host. It needs to
# LIST the Drive folder, which the launchd agent cannot, so it is a no-op there
# and the switch's --hive-only pass (which can) prunes too.
prune_snapshots() {
  local old
  # shellcheck disable=SC2012
  ls -1dt "$DEST_ROOT/$HOST"/*/ 2>/dev/null | tail -n +"$((KEEP + 1))" | while IFS= read -r old; do
    rm -rf "$old" && log "  pruned old snapshot: $(basename "$old")"
  done
}
# The same window over this host's own folder in the legacy root (finding 3).
# Until 2026-11-30 a new snapshot landed there every Sunday and pushed the oldest
# out, so "the newest KEEP" WAS the retention. Now a host whose repositories are
# all of its own side writes nothing there, so that rule alone would keep the old
# snapshots -- and the OAuth sign-ins in their mcp-auth.tgz -- for ever. So they
# also go when their own name (YYYY-MM-DD_HHMMSS) is older than KEEP weeks, which
# is what KEEP snapshots meant. Only this host's folder; a name that is not a date
# is never judged by age.
prune_legacy() {
  local old d name cutoff
  [ "$LEGACY_ROOT" != "$DEST_ROOT" ] || return 0   # one root: prune_snapshots has it
  [ -d "$LEGACY_ROOT/$HOST" ] || return 0
  # shellcheck disable=SC2012
  ls -1dt "$LEGACY_ROOT/$HOST"/*/ 2>/dev/null | tail -n +"$((KEEP + 1))" | while IFS= read -r old; do
    rm -rf "$old" && log "  pruned old legacy snapshot: $(basename "$old")"
  done
  cutoff="$(date -v-"$((KEEP * 7))"d '+%Y-%m-%d' 2>/dev/null)" || return 0
  for d in "$LEGACY_ROOT/$HOST"/*/; do
    [ -d "$d" ] || continue
    name="$(basename "$d")"
    case "$name" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_*) ;; *) continue ;; esac
    if [[ "$name" < "$cutoff" ]]; then
      rm -rf "$d" && log "  pruned legacy snapshot older than $((KEEP * 7)) days: $name"
    fi
  done
}

bundle_repo() {
  local name="$1" type="$2" path="$3" opt ddir where
  case "$type" in bare) opt=(--git-dir="$path") ;; *) opt=(-C "$path") ;; esac
  if ! git "${opt[@]}" rev-parse --git-dir >/dev/null 2>&1; then
    log "  skip $name: no git history at $path"; return 0
  fi
  # Whose repository is it? Only this host's own side goes into this host's Drive
  # (header, finding 1); every other one goes where it went before this change.
  # RESILIENCE_DIR is an operator's own choice of destination (nothing the flake
  # installs sets it), so a run given one keeps every bundle there: a hand run
  # that asked for one folder must not scatter a bundle into a second.
  if [ -n "${RESILIENCE_DIR:-}" ] || [ "$DEST_ROOT" = "$LEGACY_ROOT" ] || resilience_repo_is_own "$type" "$path"; then
    ddir="$DEST"; where=""
  else
    ddir="$LEGACY_ROOT/$HOST/$(basename "$DEST")"; where=" into the legacy root (not of this host's side)"
  fi
  if git "${opt[@]}" bundle create "$STAGE/$name.bundle" --all >/dev/null 2>&1 \
     && git "${opt[@]}" bundle verify "$STAGE/$name.bundle" >/dev/null 2>&1 \
     && [ -s "$STAGE/$name.bundle" ]; then
    # publish_artefact logs and records its own failure: a bundle that was built
    # and verified but could not be published is staged, not a failed bundle.
    if publish_artefact "$STAGE/$name.bundle" "$ddir" "$name.bundle"; then
      log "  bundled $name ($(du -h "$STAGE/$name.bundle" | cut -f1 | tr -d ' '))$where"
    fi
  else
    log "  WARNING: bundling $name failed"; note_fail "$name"
  fi
  rm -f "$STAGE/$name.bundle"
}
if [ "$HIVE_ONLY" -eq 0 ]; then
  if [ -n "$SYSTEM_REPO" ]; then bundle_repo system-config repo "$SYSTEM_REPO"
  else log "  skip system-config: no checkout declared (SC_SYSTEM_REPO is not set)"; fi
  bundle_repo plans bare "$PLANS_GIT_DIR"
fi

# Small state tars. tar exits non-zero on missing paths; check first.
#
# TAR'S STDERR REACHES THE LOG (2026-09-12). It used to go to /dev/null, so the
# only record of a failure was "WARNING: tar claude-hive failed" with no reason
# -- which is what the log holds for 2026-08-23, 08-30 and 09-06, three weekly
# runs whose cause is now unrecoverable. The hive is a Drive FileProvider mount
# and the likely reasons all look alike from here (a file evicted to a dataless
# stub, a read the daemon could not serve, a file changing under tar), and they
# are exactly the reasons worth telling apart. Captured to a temp file and
# echoed back bounded to 4 lines, the same shape as mcp-auth-warm's failure
# tail: a tar of a wedged cloud mount can produce thousands of identical lines,
# and this log is rotated at 5 MB.
tar_state() {
  local name="$1" base="$2"; shift 2
  local existing=()
  local p; for p in "$@"; do [ -e "$base/$p" ] && existing+=("$p"); done
  [ "${#existing[@]}" -gt 0 ] || { log "  skip $name: nothing to back up"; return 0; }
  # NEVER WRITE STRAIGHT TO THE DESTINATION (PR #40 review, measured). On the
  # weekly run that was safe, the snapshot directory being new every time; the
  # switch's --hive-only pass writes into the NEWEST EXISTING snapshot, whose
  # claude-hive.tgz is the only good copy of the hive off this Mac -- every
  # older snapshot holds the 124-byte stub. The reviewer shortened the bound to
  # 3 s to stand in for the 600 s kill and measured the result: run_bounded
  # returned 124, the 1,774-byte good tar had become a 246 MB unreadable one,
  # the previous copy was gone, and `pending` stayed silent because a truncated
  # archive is far above its floor -- exactly the failure this whole change
  # exists to abolish, reintroduced in the repair path.
  # So: tar into a temp in the SAME directory (rename is atomic there), run the
  # files-in-it check on the temp, and publish only what passed. A run killed
  # at any point leaves the previous good archive untouched.
  # A run SIGKILLed mid-tar (the 600 s bound) leaves its temp behind in a cloud
  # folder, so every run sweeps them -- across ALL of this host's snapshots, not
  # just the one it is writing (PR #40 delta review, measured: a killed
  # --hive-only left a 129 MB temp in the snapshot it had targeted, and the next
  # run aimed at a different snapshot never saw it, so it lived there until
  # retention pruned that directory about eight weeks later; a new weekly
  # snapshot every Sunday makes that the normal outcome). No age guard: this run
  # holds the single-flight lock, and since run_bounded kills the process GROUP
  # there is no surviving orphan tar still writing one. Hidden, so `pending` and
  # retention never see them either way.
  /usr/bin/find "$DEST_ROOT/$HOST" -maxdepth 2 -type f -name ".$name.*" -delete 2>/dev/null || true
  local err rc t; err="$(mktemp)"
  t="$(mktemp "$STAGE/$name.XXXXXX")" || { log "  FAILED: $name: cannot create a temp file in $STAGE"; note_fail "$name"; rm -f "$err"; return 1; }
  # TAR_LIST (the hive only): the exact members to store, no recursion. The
  # archive is then built from a list that already left out the regenerable
  # trees and the cloud-only files, so tar never opens either.
  # TAR_CARRY_TAR: members taken from an earlier archive, for files that are
  # cloud-only in the hive right now, appended through bsdtar's `@archive`. A
  # second -C plus -T does not work (measured with bsdtar 3.5.3, 2026-12-01: -T
  # lists are read at the end of option parsing, under the LAST -C, and the first
  # list's files then went missing without an error).
  if [ -n "${TAR_LIST:-}" ] && [ -n "${TAR_CARRY_TAR:-}" ]; then
    tar czf "$t" -C "$base" -n -T "$TAR_LIST" "@$TAR_CARRY_TAR" 2>"$err"; rc=$?
  elif [ -n "${TAR_LIST:-}" ]; then
    tar czf "$t" -C "$base" -n -T "$TAR_LIST" 2>"$err"; rc=$?
  else
    tar czf "$t" -C "$base" "${existing[@]}" 2>"$err"; rc=$?
  fi
  # AN ARCHIVE IS JUDGED BY THE FILES IN IT, not by tar's exit code and not by
  # its entry count (2026-09-20). tar writes a valid archive before it gives
  # up, so a failed run still leaves a FILE that every `ls` of the snapshot
  # reads as present -- which is how `claude-hive.tgz` was 124 bytes in every
  # weekly snapshot from 2026-07-26 to 2026-09-20 while the run said only
  # "COMPLETED WITH WARNINGS" and nothing ever chased it.
  #
  # Counting ENTRIES is not enough, measured against those five real archives:
  # each one holds exactly ONE, the hive's own top directory, because tar had
  # stat'ed it before being refused the listing. `tar -tzf` prints a directory
  # with a trailing slash, so the test is "at least one entry that is not a
  # directory". An archive of only directories is worth nothing here whatever
  # produced it. These archives are all under a megabyte and were written
  # seconds ago, so this costs one local read.
  local entries files
  entries="$(tar -tzf "$t" 2>/dev/null | grep -c .)" || entries=0
  files="$(tar -tzf "$t" 2>/dev/null | grep -c '[^/]$')" || files=0
  if [ "$rc" -eq 0 ] && [ "$files" -gt 0 ]; then
    # mktemp makes 0600 and mv keeps it, which would silently change these
    # archives' mode from the 0644 a direct `tar czf` produced. Assert the
    # previous mode rather than drift: tightening it is a separate decision
    # from this fix, and the four other artefacts in a snapshot are 0644.
    chmod 644 "$t" 2>/dev/null || true
    if ! publish_artefact "$t" "$DEST" "$name.tgz"; then
      rm -f "$t" "$err"; return 1
    fi
    log "  packed $name ($(du -h "$t" | cut -f1 | tr -d ' '), $files file(s) in $entries entries)"
    rm -f "$t"
    # A tar that succeeded can still have complained; worth one line.
    [ -s "$err" ] && log "    (tar warned: $(head -1 "$err"))"
  else
    log "  FAILED: $name holds $files file(s) in $entries entries (tar exit $rc, $(wc -l <"$err" | tr -d ' ') line(s) of stderr, first 4 below); the previous $name.tgz is untouched:"
    local l
    while IFS= read -r l; do log "    $l"; done < <(head -4 "$err")
    note_fail "$name"
    rm -f "$t" "$err"; return 1
  fi
  rm -f "$err"; return 0
}
# READING THE HIVE IS TCC-GATED, AND THE LAUNCHD AGENT IS NOT GRANTED
# (measured 2026-09-20 on the personal Mac, Darwin 27.2, Google Drive FileProvider).
# The same probe was run two ways: interactively, and from a throwaway launchd
# agent carrying this agent's own program shape (/bin/sh -c 'wait4path /nix/store
# && exec ...').
#   interactive, under a terminal holding the grant (kTCCServiceSystemPolicyAllFiles = allowed):
#     tar exit 0, 718,965 bytes, 497 members.
#   launchd: lstat of the hive SUCCEEDS, and every read of it is refused --
#     `ls`, `head` of one file, `find` and `xattr` all return EPERM, as does
#     EVERY tar variant: plain, --no-xattrs --no-mac-metadata, COPYFILE_DISABLE=1
#     and bsdtar --disable-copyfile all die at "Couldn't visit directory".
# So it is NOT extended attributes and NOT a dataless stub (both hypotheses
# refuted by that run): the agent's program is /bin/sh, which holds no Full Disk
# Access, and a launchd agent has no responsible app to inherit one from. This
# is the same wall the retired photo sync hit (a bash that launchd spawned
# cannot list the Drive mount, TCC; that sync ran as a child of an app for that
# reason) -- and it cannot be granted to /bin/sh without granting every shell
# script on the Mac.
# One listing is the whole test and it costs one opendir, so the run says which
# failure this is instead of leaving three tar lines to be decoded later.
hive_readable() { ls "$1" >/dev/null 2>&1; }
# pack_hive: 0 packed, 1 failed, 2 nothing to pack. The one implementation both
# callers use, so the snapshot naming, the archive check and this diagnosis are
# never two copies. On success it records the fingerprint, which is what makes
# the next switch's --hive-only pass free.
#
# An EXPECTED skip (no declared hive, Drive not mounted yet on a fresh Mac) is
# quiet on the switch's pass, which runs on every single rebuild, and out loud
# on the weekly run, which is a report nobody reads live.
if [ "$HIVE_ONLY" -eq 1 ]; then logskip() { logq "$@"; }; else logskip() { log "$@"; }; fi
# CLOUD-ONLY (DATALESS) FILES IN THE HIVE.
# The hive IS the Drive mount, so this tar is the second copy, and Drive evicts
# file contents it has not been asked for lately (`dataless` flag, 0 blocks,
# logical size intact; `ls -lO`, `stat -f %Sf`). Measured on Darwin 27.2:
#  - 2026-10-25: 2,229 of the work hive's 2,276 files evicted and every read
#    failed in 1 s with ETIMEDOUT (Drive restarted on 2026-10-20), `tar` too, as
#    `lseek(SEEK_HOLE) failed`; before the restart the same job hung to its kill.
#  - 2026-11-30/12-01 on the personal Mac: Drive served them, one at a time. A hand run of
#    --hive-only took 3 h 54 min (2.0 G, 12,084 files in 18,567 entries); once
#    they were local it took 91 s. Both switch jobs were killed at 600 s on 30
#    Nov (twice) and on 1 Dec.
# So tar must never be the thing that reads a stub: it has no bound of its own
# and fetches in file order. The behaviour, chosen for a background job with a
# 600 s ceiling:
#  1. List the hive from metadata (one find, one batched stat), minus the
#     regenerable trees above, split into local files and cloud-only files.
#  2. Ask Drive for the cloud-only ones: a one-byte read of each, 8 at a time,
#     under ONE total bound (RESILIENCE_PREFETCH_SECS, 150) and a bound of its
#     own for each read (RESILIENCE_PREFETCH_READ_SECS, 20). Drive keeps what it
#     fetched when the bound kills the readers, so each run gets further. The
#     files already in the deferred ledger go first, oldest first, and the ones
#     whose read failed are asked for again (up to RESILIENCE_PREFETCH_PASSES,
#     3, passes) while time remains. Measured 2026-12-11 from the work Mac's
#     log: four runs in a week left 1218, 1484, 1480 and 262 files cloud-only
#     after one pass, one run took 5 s (every read failed at once), and Drive
#     served a file in 1 s when it was read alone: one pass is a throughput
#     gamble, so a file's failure has to follow several real tries.
#  3. Archive what is local, and CARRY OVER each file that is still cloud-only
#     from the newest earlier archive of this host that is not thin (below), so
#     a new archive never loses a file only because Drive has not served it yet.
#     The carried copy may be older than the file in the hive; the manifest says
#     which files were carried and from which archive. A file with no copy in
#     that archive is "deferred": the next run is expected to find it local.
#  4. Guards, so this is not a backup that reports success while holding a
#     fraction of the hive (the 2026-10-25 case, 46 of 2,276 files):
#     - when more than RESILIENCE_DEFER_MAX_PCT (20) of the files are cloud-only
#       and ANY earlier archive of this host is usable (looked for in every
#       snapshot, not only the one being written: a new snapshot is routine --
#       the weekly run, a snapshot older than a week, a manual full run), nothing
#       is published for the hive at all and the log says so;
#     - an archive is THIN when files with no copy anywhere made up more than
#       that share of it. It is only ever published when there is no usable
#       earlier archive at all (the local part beats nothing), and it is recorded
#       as thin in hive-archives.tsv, so it is never what "the previous archive"
#       means to a later run;
#     - a file with no copy in any earlier archive that stays deferred for
#       RESILIENCE_DEFER_DAYS (3) days AND has had RESILIENCE_DEFER_ATTEMPTS (6)
#       runs of prefetch aimed at it is a FAILED run, so a Drive that never
#       serves a file does not go on being "deferred". Days alone fired after
#       about four tries (2026-12-11), before the files had a fair number of
#       them. The first-seen day and the attempts of each are kept in
#       hive-deferred.tsv beside the stamp (`epoch<TAB>attempts<TAB>member`; an
#       older row, `epoch<TAB>member`, reads as no attempts). Files that were
#       carried over are not counted: they are in the archive. The FAILED line
#       says how many files and how large they are (from metadata), how many
#       reads failed and which bound fired (the step's or a read's own alarm), and the
#       owner's one action.
#  5. A name holding a newline cannot be carried by the line-based file list
#     (stat's output and tar's -T file are line-based). It is left out
#     explicitly, named in the log and the manifest, and the run stays green.
# The file with the `dataless` flag is the same test fs.sh's has_local_bytes
# makes first; a zero-byte file has its bytes. RESILIENCE_CLOUD_FLAG exists for
# the suite (a scratch file cannot be made dataless, but it can carry `hidden`),
# with RESILIENCE_PROBE_HEAD, RESILIENCE_PREFETCH_SECS, RESILIENCE_CARRY_SECS and
# the three thresholds.
HIVE_DEFER_LEDGER="$HOME/.local/state/system-config/resilience-backup/hive-deferred.tsv"
HIVE_ARCHIVES="$HOME/.local/state/system-config/resilience-backup/hive-archives.tsv"
HIVE_NFILES=0
# hive_scan <dir>: writes <dir>/local.list (every directory and local file, as
# member names under the hive's own folder name, for tar -n -T),
# <dir>/deferred.list (the cloud-only files, same naming) and
# <dir>/unlistable.list (names holding a newline, shown with ? for it); sets
# HIVE_NFILES.
hive_scan() {
  local out="$1" flag="${RESILIENCE_CLOUD_FLAG:-dataless}"
  : >"$out/local.list"; : >"$out/deferred.list"
  ( cd "$HIVE" 2>/dev/null && /usr/bin/find . -path "*"$'\n'"*" -print0 2>/dev/null ) \
    | /usr/bin/tr '\0\n' '\n?' | /usr/bin/sed 's#^\./##' >"$out/unlistable.list"
  hive_prune_args
  HIVE_NFILES="$( ( cd "$HIVE" 2>/dev/null && /usr/bin/find . "${HIVE_PRUNE[@]}" -print0 2>/dev/null \
      | /usr/bin/xargs -0 /usr/bin/stat -f '%Sf|%HT|%z|%N' 2>/dev/null ) \
    | /usr/bin/awk -v flag="$flag" -v base="$(basename "$HIVE")" -v loc="$out/local.list" -v def="$out/deferred.list" '
        { a = index($0, "|"); if (!a) next
          f = substr($0, 1, a - 1); r = substr($0, a + 1)
          b = index(r, "|"); if (!b) next
          t = substr(r, 1, b - 1); r = substr(r, b + 1)
          c = index(r, "|"); if (!c) next
          z = substr(r, 1, c - 1); n = substr(r, c + 1)
          if (n == ".") m = base; else if (substr(n, 1, 2) == "./") m = base "/" substr(n, 3); else next
          if (t == "Regular File") files++
          if (t == "Regular File" && z + 0 > 0 && index(f, flag)) print m > def; else print m > loc }
        END { print files + 0 }')"
  HIVE_NFILES="${HIVE_NFILES:-0}"
}
# The one parser of a ledger row (`epoch<TAB>attempts<TAB>member`, or the older
# `epoch<TAB>member`), as awk text both readers of the ledger take. ledrow()
# leaves lt (first-seen epoch), la (attempts, 0 for an old row) and lm (the
# member, which may itself hold tabs) for the current line. A member starts with
# the hive's folder name, so a numeric second field is never part of one.
HIVE_LEDGER_ROW_AWK='function ledrow() {
  lt = $1
  if (NF >= 3 && $2 ~ /^[0-9]+$/) { lm = substr($0, length($1) + length($2) + 3); la = $2 + 0 }
  else { lm = substr($0, length($1) + 2); la = 0 }
}'
# hive_order_deferred <dir>: <dir>/deferred.list with the files already in the
# ledger first (oldest first-seen first), then the rest in scan order. A file
# that has waited longest gets the most of the time budget. One awk ranks every
# line (rank<TAB>line number<TAB>member; the rest rank after any epoch) and one
# sort orders them.
hive_order_deferred() {
  local led="$HIVE_DEFER_LEDGER"
  [ -s "$led" ] || led=/dev/null
  /usr/bin/awk -F'\t' -v led="$led" "$HIVE_LEDGER_ROW_AWK"'
    FILENAME == led { ledrow(); t[lm] = lt; next }
    { print (($0 in t) ? t[$0] : 99999999999) "\t" FNR "\t" $0 }' "$led" "$1/deferred.list" \
    | /usr/bin/sort -t "$(printf '\t')" -k1,1n -k2,2n | /usr/bin/cut -f3-
}
# hive_prefetch <dir>: ask Drive for the files in <dir>/deferred.list, ledger
# files first, under one bound for the whole step and one for each read. A read
# that failed is asked again in a later pass while time remains. Writes
# <dir>/tried.list (the members a read was started for, one attempt each) and
# sets HIVE_PREFETCH_MODE: ok (every read succeeded), fast (some read failed and
# the step's own bound did not fire) or timeout (the step's bound fired, or its
# budget ran out before a pass could start). A read that hit its own alarm is
# one failed read like any other, retried in the next pass; counting it as the
# step running out of time ended passes 2 and 3 for every file that had failed
# fast, the files those passes exist for. HIVE_PREFETCH_NREAD, _NFAIL and
# _NALARM are the reads started, failed and killed by their alarm, over all passes.
HIVE_PREFETCH_MODE=ok
HIVE_PREFETCH_NREAD=0
HIVE_PREFETCH_NFAIL=0
HIVE_PREFETCH_NALARM=0
hive_prefetch() {
  local secs="${RESILIENCE_PREFETCH_SECS:-150}" par="${RESILIENCE_PREFETCH_PARALLEL:-8}"
  local rsecs="${RESILIENCE_PREFETCH_READ_SECS:-20}" passes="${RESILIENCE_PREFETCH_PASSES:-3}" gap="${RESILIENCE_PREFETCH_GAP:-2}"
  local head_cmd="${RESILIENCE_PROBE_HEAD:-/usr/bin/head}" d="$1" parent list t0 left pass=0 rc timed=0 nfail=0 nask nr nf na
  parent="$(dirname "$HIVE")"
  list="$d/prefetch.list"
  : >"$d/tried.list"; : >"$d/prefetch.started"
  HIVE_PREFETCH_NREAD=0; HIVE_PREFETCH_NFAIL=0; HIVE_PREFETCH_NALARM=0
  hive_order_deferred "$d" | /usr/bin/awk -v p="$parent" '{ print p "/" $0 }' | /usr/bin/tr '\n' '\0' >"$list"
  t0="$(date +%s)"
  while :; do
    pass=$((pass + 1))
    left=$((secs - ($(date +%s) - t0)))
    [ "$left" -ge 1 ] || { timed=1; break; }
    : >"$d/prefetch.done"
    # Each read has its own alarm: a read of a file Drive does not serve may
    # fail at once (EDEADLK) or hang, and the step's bound must not be the only
    # thing that ends the second kind.
    run_bounded "$left" /bin/sh -c '/usr/bin/xargs -0 -P "$1" -n 1 /bin/sh -c "$2" sh "$3" "$4" "$5" "$6" <"$7"' \
      sh "$par" 'printf "%s\n" "$5" >>"$3"; /usr/bin/perl -e "alarm shift; exec @ARGV" "$2" "$1" -c 1 "$5" >/dev/null 2>&1; printf "%s\t%s\n" "$?" "$5" >>"$4"' \
      "$head_cmd" "$rsecs" "$d/prefetch.started" "$d/prefetch.done" "$list"
    rc=$?
    [ "$rc" -ne 124 ] || timed=1
    # 142 is a read that hit its own alarm (128 + SIGALRM): a failed read, not
    # the end of the step.
    nr="$(/usr/bin/grep -c . "$d/prefetch.done")"
    nf="$(/usr/bin/awk -F'\t' '$1 != 0 { n++ } END { print n + 0 }' "$d/prefetch.done")"
    na="$(/usr/bin/awk -F'\t' '$1 == 142 { n++ } END { print n + 0 }' "$d/prefetch.done")"
    HIVE_PREFETCH_NREAD=$((HIVE_PREFETCH_NREAD + nr)); HIVE_PREFETCH_NFAIL=$((HIVE_PREFETCH_NFAIL + nf)); HIVE_PREFETCH_NALARM=$((HIVE_PREFETCH_NALARM + na))
    /usr/bin/awk -F'\t' '$1 != 0 { print substr($0, index($0, "\t") + 1) }' "$d/prefetch.done" >"$d/prefetch.failed"
    nfail="$(/usr/bin/grep -c . "$d/prefetch.failed")"
    [ "$timed" -eq 0 ] && [ "$nfail" -gt 0 ] && [ "$pass" -lt "$passes" ] || break
    left=$((secs - ($(date +%s) - t0)))
    if [ "$left" -le $((gap * pass)) ]; then timed=1; break; fi
    sleep $((gap * pass))
    /usr/bin/tr '\n' '\0' <"$d/prefetch.failed" >"$list"
  done
  /usr/bin/sort -u "$d/prefetch.started" | /usr/bin/awk -v p="$parent/" 'index($0, p) == 1 { print substr($0, length(p) + 1) }' >"$d/tried.list"
  nask="$(/usr/bin/grep -c . "$d/tried.list")"
  if [ "$timed" -eq 1 ]; then HIVE_PREFETCH_MODE=timeout
  elif [ "$nfail" -gt 0 ]; then HIVE_PREFETCH_MODE=fast
  else HIVE_PREFETCH_MODE=ok; fi
  case "$HIVE_PREFETCH_MODE" in
    timeout) logq "  claude-hive: asking Drive for the cloud-only files used its whole ${secs} s bound after $pass pass(es), $nask file(s) asked for ($HIVE_PREFETCH_NFAIL of $HIVE_PREFETCH_NREAD reads failed, $HIVE_PREFETCH_NALARM hit the ${rsecs} s per-read alarm); the rest are asked for on the next run" ;;
    fast)    logq "  claude-hive: Drive failed $HIVE_PREFETCH_NFAIL of $HIVE_PREFETCH_NREAD reads in $pass pass(es) ($HIVE_PREFETCH_NALARM hit the ${rsecs} s per-read alarm; $nask file(s) asked for); the $nfail still failing are asked for again on the next run" ;;
    *)       logq "  claude-hive: asked Drive for $nask cloud-only file(s) in $pass pass(es)" ;;
  esac
  return 0
}
# hive_archive_usable <tgz>: a real archive (the stubs of 2026-09-20 were 118 to
# 194 bytes) that is not recorded as thin. An archive with no record predates
# the record and was packed whole.
hive_archive_usable() {
  local size
  size="$(/usr/bin/stat -f %z "$1" 2>/dev/null || echo 0)"
  # A recorded archive was judged by the files in it when it was written; one
  # without a record gets the size floor pending uses.
  if ! [ -f "$HIVE_ARCHIVES" ] || ! /usr/bin/awk -F'\t' -v p="$1" '$1 == p { f = 1 } END { exit !f }' "$HIVE_ARCHIVES"; then
    [ "$size" -gt 512 ]
    return
  fi
  /usr/bin/awk -F'\t' -v p="$1" -v max="${RESILIENCE_DEFER_MAX_PCT:-20}" '
    $1 == p { t = $2; m = $3 }
    END { if (t == "" || t + 0 == 0) exit 0; exit (m * 100 / t > max ? 1 : 0) }' "$HIVE_ARCHIVES"
}
# hive_prev_archive: the newest usable claude-hive.tgz in ANY of this host's
# snapshots, same newest-first order retention prunes by.
hive_prev_archive() {
  local d t
  while IFS= read -r d; do
    t="${d%/}/claude-hive.tgz"
    if [ -f "$t" ] && hive_archive_usable "$t"; then printf '%s' "$t"; return 0; fi
  done < <(/bin/ls -1dt "$DEST_ROOT/$HOST"/*/ 2>/dev/null)
  return 1
}
# hive_record_archive <tgz> <files> <without a copy>: what the archive holds,
# for hive_archive_usable. The newest 40 are kept.
hive_record_archive() {
  mkdir -p "$(dirname "$HIVE_ARCHIVES")" 2>/dev/null || return 0
  { [ -f "$HIVE_ARCHIVES" ] && /usr/bin/awk -F'\t' -v p="$1" '$1 != p' "$HIVE_ARCHIVES"
    printf '%s\t%s\t%s\n' "$1" "$2" "$3"; } 2>/dev/null | /usr/bin/tail -40 >"$HIVE_ARCHIVES.new" \
    && mv -f "$HIVE_ARCHIVES.new" "$HIVE_ARCHIVES" 2>/dev/null
  return 0
}
# hive_carry <prev tgz> <scan dir>: extract the deferred members that <prev> holds
# into <scan dir>/carry, and list them in carried.list. The extraction has its own
# bound (a whole gzip stream is read once); a previous archive whose bytes are not
# local is not read at all. bsdtar takes member names as patterns, and the hive's
# own folder name holds brackets, so they are escaped.
hive_carry() {
  local prev="$1" scan="$2" secs="${RESILIENCE_CARRY_SECS:-120}" m xrc
  : >"$scan/carried.list"
  [ -s "$scan/deferred.list" ] || return 0
  case "$(/usr/bin/stat -f %Sf "$prev" 2>/dev/null)" in
    *dataless*) logq "  claude-hive: the previous archive ${prev##*/} is cloud-only itself; nothing carried over"; return 0 ;;
  esac
  # The stage directory outlives a run, and a killed or failed extraction
  # leaves half-written files: start empty, and carry nothing unless the whole
  # extraction succeeded (review, 2026-12-01: a leftover from an older archive,
  # or a cut-off file, would otherwise be packed as "carried over" and drop
  # off the no-copy list).
  rm -rf "$scan/carry" "$scan/carry.tar"
  mkdir -p "$scan/carry"
  /usr/bin/sed 's/[][*?\\]/\\&/g' "$scan/deferred.list" >"$scan/carry.pat"
  run_bounded "$secs" /usr/bin/tar xzf "$prev" -C "$scan/carry" -T "$scan/carry.pat" 2>/dev/null; xrc=$?
  # bsdtar exits 1 when a listed member is not in the archive, the ordinary
  # case of a file newer than the archive, and what it did extract is whole.
  # A timeout (124) leaves a cut-off file; any other failure is told from the
  # ordinary case by reading the archive through once.
  if [ "$xrc" -eq 124 ] || { [ "$xrc" -ne 0 ] && ! run_bounded "$secs" /usr/bin/tar tzf "$prev" >/dev/null 2>&1; }; then
    logq "  claude-hive: the previous archive ${prev##*/} could not be read whole within ${secs} s (exit $xrc); nothing carried over"
    rm -rf "$scan/carry"; return 0
  fi
  while IFS= read -r m; do
    [ -f "$scan/carry/$m" ] && printf '%s\n' "$m"
  done <"$scan/deferred.list" >"$scan/carried.list"
  [ ! -s "$scan/carried.list" ] || tar cf "$scan/carry.tar" -C "$scan/carry" -n -T "$scan/carried.list" 2>/dev/null || : >"$scan/carried.list"
  return 0
}
# hive_defer_ledger <list> <scan dir>: rewrite the ledger to exactly these
# files, each keeping the day it was first seen and its attempts (one more for
# each the prefetch of this run read, <scan dir>/tried.list); prints the age in
# whole days of the oldest (0 when there are none). The files that are overdue,
# deferred for RESILIENCE_DEFER_DAYS days AND tried RESILIENCE_DEFER_ATTEMPTS
# times, go to <scan dir>/overdue.list as `days<TAB>attempts<TAB>member`. A row is
# `epoch<TAB>attempts<TAB>member`; an older `epoch<TAB>member` row has no
# attempts. (A member always starts with the hive's folder name and a slash, so
# a numeric second field is never the start of a member.)
hive_defer_ledger() {
  local list="$1" scan="$2" now
  now="$(date +%s)"
  : >"$scan/overdue.list"
  mkdir -p "$(dirname "$HIVE_DEFER_LEDGER")" 2>/dev/null || { echo 0; return 0; }
  if [ ! -s "$list" ]; then : >"$HIVE_DEFER_LEDGER" 2>/dev/null; echo 0; return 0; fi
  [ -f "$HIVE_DEFER_LEDGER" ] || : >"$HIVE_DEFER_LEDGER"
  [ -f "$scan/tried.list" ] || : >"$scan/tried.list"
  /usr/bin/awk -F'\t' -v now="$now" -v out="$HIVE_DEFER_LEDGER.new" -v led="$HIVE_DEFER_LEDGER" -v tried="$scan/tried.list" \
      -v dl="${RESILIENCE_DEFER_DAYS:-3}" -v al="${RESILIENCE_DEFER_ATTEMPTS:-6}" -v ov="$scan/overdue.list" "$HIVE_LEDGER_ROW_AWK"'
    FILENAME == led { ledrow(); first[lm] = lt; att[lm] = la; next }
    FILENAME == tried { was[$0] = 1; next }
    { t = ($0 in first) ? first[$0] : now
      a = (($0 in att) ? att[$0] : 0) + (($0 in was) ? 1 : 0)
      print t "\t" a "\t" $0 > out
      age = int((now - t) / 86400)
      if (age >= dl + 0 && a >= al + 0) print age "\t" a "\t" $0 > ov
      if (min == "" || t + 0 < min + 0) min = t }
    END { close(out); close(ov); print int((now - min) / 86400) }' "$HIVE_DEFER_LEDGER" "$scan/tried.list" "$list" \
    && mv -f "$HIVE_DEFER_LEDGER.new" "$HIVE_DEFER_LEDGER" 2>/dev/null
}
# hive_manifest <scan dir> <previous tgz or empty>: what this archive does not
# hold, and where each deferred file's copy came from.
hive_manifest() {
  local out="$1/claude-hive.manifest.txt" p prev="$2" ncar nmiss nunl
  ncar="$(/usr/bin/grep -c . "$1/carried.list" 2>/dev/null)"; nmiss="$(/usr/bin/grep -c . "$1/nocopy.list" 2>/dev/null)"
  nunl="$(/usr/bin/grep -c . "$1/unlistable.list" 2>/dev/null)"
  {
    printf 'claude-hive.tgz: what this archive leaves out (resilience-backup, %s)\n\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'Left out because the flake rewrites them at every switch (scripts/resilience-backup.sh, hive_excludes):\n'
    while IFS= read -r p; do printf '  %s/%s\n' "$(basename "$HIVE")" "$p"; done < <(hive_excludes)
    if [ "${nunl:-0}" -gt 0 ]; then
      printf '\nLeft out: file names holding a newline, which the file list cannot carry (? stands for it): %s\n' "$nunl"
      sed 's/^/  /' "$1/unlistable.list"
    fi
    if [ "${ncar:-0}" -eq 0 ] && [ "${nmiss:-0}" -eq 0 ]; then
      printf '\nNothing was cloud-only: every other file is in this archive as it is in the hive.\n'
    fi
    if [ "${ncar:-0}" -gt 0 ]; then
      printf '\nCarried over from %s (Drive had these cloud-only; the copy may be older than the file in the hive): %s file(s)\n' "$(basename "$(dirname "$prev")")/claude-hive.tgz" "$ncar"
      sed 's/^/  /' "$1/carried.list"
    fi
    if [ "${nmiss:-0}" -gt 0 ]; then
      if [ -n "$prev" ]; then
        printf '\nNo copy in any earlier archive (the newest, %s, does not hold them) and cloud-only in the hive, requested and deferred to the next run: %s file(s)\n' "$(basename "$(dirname "$prev")")/claude-hive.tgz" "$nmiss"
      else
        printf '\nNo copy in any earlier archive (there is no earlier archive) and cloud-only in the hive, requested and deferred to the next run: %s file(s)\n' "$nmiss"
      fi
      sed 's/^/  /' "$1/nocopy.list"
    fi
  } >"$out"
  printf '%s' "$out"
}
# hive_not_in <list> <exclusion list>: the lines of the first not in the second.
hive_not_in() {
  /usr/bin/awk 'FILENAME == ARGV[1] { skip[$0] = 1; next } !($0 in skip)' "$2" "$1" 2>/dev/null
}
HIVE_NOTE=""; HIVE_KEPT=""
pack_hive() {
  HIVE_NOTE=""; HIVE_KEPT=""
  if [ -z "$HIVE" ]; then
    logskip "  skip claude-hive: SC_HIVE_DIR is unset (no paths.env?)"; return 2
  elif [ ! -d "$HIVE" ]; then
    logskip "  skip claude-hive: $HIVE is not there (Drive not mounted?)"; return 2
  elif ! hive_readable "$HIVE"; then
    log "  FAILED: claude-hive -- $HIVE is mounted but unreadable from here (TCC)."
    log "    This process has no Full Disk Access; the launchd agent cannot be given it (it is a shell script that launchd starts)."
    log "    Remedy: the SWITCH copies the hive -- nix-switch runs 'resilience-backup --hive-only' as the user, in a"
    log "    terminal that has the grant. Run nix-switch, or 'resilience-backup' by hand from such a terminal."
    note_fail claude-hive; return 1
  fi
  local scan="$STAGE/hive-scan" ndef nmiss ncar days max pct prev="" rc nunl
  mkdir -p "$scan"
  hive_scan "$scan"
  : >"$scan/tried.list"
  if [ -s "$scan/deferred.list" ]; then
    hive_prefetch "$scan"
    hive_scan "$scan"
  fi
  : >"$scan/carried.list"; cp "$scan/deferred.list" "$scan/nocopy.list"
  ndef="$(/usr/bin/grep -c . "$scan/deferred.list")"
  nunl="$(/usr/bin/grep -c . "$scan/unlistable.list")"
  if [ "$nunl" -gt 0 ]; then
    log "  claude-hive: $nunl file name(s) holding a newline were left out of the archive (? stands for it): $(/usr/bin/tr '\n' ' ' <"$scan/unlistable.list")"
  fi
  if [ "$ndef" -gt 0 ]; then
    prev="$(hive_prev_archive)" || prev=""
    max="${RESILIENCE_DEFER_MAX_PCT:-20}"
    pct=$(( ndef * 100 / (HIVE_NFILES > 0 ? HIVE_NFILES : 1) ))
    if [ "$pct" -gt "$max" ] && [ -n "$prev" ]; then
      # Nothing is published, so every cloud-only file is without a copy in a NEW
      # archive: they all count toward the failure.
      days="$(hive_defer_ledger "$scan/deferred.list" "$scan")"
      HIVE_KEPT=1
      HIVE_NOTE="kept the previous claude-hive.tgz ($(basename "$(dirname "$prev")")): $ndef of $HIVE_NFILES file(s) (${pct}%) are cloud-only and deferred to the next run"
      log "  claude-hive: $HIVE_NOTE"
      [ ! -s "$scan/overdue.list" ] || { hive_defer_overdue "$scan" "whose archive could not be refreshed"; return 1; }
      # A hive-only pass that started a new snapshot for nothing removes it, so
      # no empty snapshot becomes the newest one. A full run's snapshot is
      # missing its hive archive, which is a failure of that run.
      if [ "$HIVE_ONLY" -eq 1 ]; then return 0; fi
      log "  FAILED: claude-hive -- this snapshot has no hive archive: $HIVE_NOTE"
      note_fail claude-hive; return 1
    fi
    [ -z "$prev" ] || hive_carry "$prev" "$scan"
    hive_not_in "$scan/deferred.list" "$scan/carried.list" >"$scan/nocopy.list"
  fi
  nmiss="$(/usr/bin/grep -c . "$scan/nocopy.list")"; ncar="$(/usr/bin/grep -c . "$scan/carried.list")"
  days="$(hive_defer_ledger "$scan/nocopy.list" "$scan")"
  if [ "$ncar" -gt 0 ]; then TAR_CARRY_TAR="$scan/carry.tar"; fi
  TAR_LIST="$scan/local.list"
  # The member keeps the folder's own name ("[06] Claude Hive" since
  # 2026-09-19); the archive keeps the old name, so snapshots compare.
  tar_state claude-hive "$(dirname "$HIVE")" "$(basename "$HIVE")"; rc=$?
  unset TAR_LIST TAR_CARRY_TAR
  [ "$rc" -eq 0 ] || return 1
  hive_record_archive "$DEST/claude-hive.tgz" "$HIVE_NFILES" "$nmiss"
  publish_artefact "$(hive_manifest "$scan" "$prev")" "$DEST" claude-hive.manifest.txt || true
  if [ "$ndef" -gt 0 ]; then
    HIVE_NOTE="$ndef of $HIVE_NFILES file(s) were cloud-only and are deferred to the next run ($ncar carried over from the previous archive, $nmiss with no copy in any earlier archive; oldest of those first seen ${days} day(s) ago)"
    log "  claude-hive: $HIVE_NOTE"
    [ ! -s "$scan/overdue.list" ] || { hive_defer_overdue "$scan" "with no copy in any earlier archive"; return 1; }
    return 0
  fi
  hive_stamp_write "$DEST/claude-hive.tgz"
  return 0
}
# hive_defer_overdue <scan dir> <which files>: the FAILED verdict for the files in
# <scan dir>/overdue.list. How many and how large (stat only: a cloud-only file's
# size is metadata), how long and how often they were tried, whether Drive
# failed at once or the step ran out of time, and the one thing the owner does.
hive_defer_overdue() {
  local scan="$1" n days att bytes size why
  n="$(/usr/bin/grep -c . "$scan/overdue.list")"
  days="$(/usr/bin/awk -F'\t' '$1 + 0 > m { m = $1 + 0 } END { print m + 0 }' "$scan/overdue.list")"
  att="$(/usr/bin/awk -F'\t' '$2 + 0 > m { m = $2 + 0 } END { print m + 0 }' "$scan/overdue.list")"
  bytes="$(/usr/bin/awk -F'\t' '{ print substr($0, length($1) + length($2) + 3) }' "$scan/overdue.list" | /usr/bin/tr '\n' '\0' \
    | ( cd "$(dirname "$HIVE")" 2>/dev/null && /usr/bin/xargs -0 /usr/bin/stat -f %z 2>/dev/null ) \
    | /usr/bin/awk '{ b += $1 } END { print b + 0 }')"
  size="$(/usr/bin/awk -v b="$bytes" 'BEGIN { if (b >= 1048576) printf "%.1f MB", b / 1048576; else printf "%d KB", (b + 1023) / 1024 }')"
  case "$HIVE_PREFETCH_MODE" in
    timeout) why="the step's own ${RESILIENCE_PREFETCH_SECS:-150} s bound ran out ($HIVE_PREFETCH_NFAIL of $HIVE_PREFETCH_NREAD reads failed, $HIVE_PREFETCH_NALARM of them on the ${RESILIENCE_PREFETCH_READ_SECS:-20} s per-read alarm)" ;;
    fast)    why="Drive failed $HIVE_PREFETCH_NFAIL of $HIVE_PREFETCH_NREAD reads within the step's ${RESILIENCE_PREFETCH_SECS:-150} s bound ($HIVE_PREFETCH_NALARM of them hit the ${RESILIENCE_PREFETCH_READ_SECS:-20} s per-read alarm, the rest errored at once)" ;;
    *)       why="its reads succeeded but the files are still cloud-only" ;;
  esac
  log "  FAILED: claude-hive -- $n cloud-only file(s) ($size in total) $2 have stayed deferred for $days day(s) and $att prefetch attempt(s) (limits ${RESILIENCE_DEFER_DAYS:-3} days and ${RESILIENCE_DEFER_ATTEMPTS:-6} attempts): $why."
  log "    Remedy: mark the hive folder 'Available offline' in Google Drive (Finder: right-click it > Offline access > Available offline), then run 'resilience-backup --hive-only'."
  note_fail claude-hive
}
pack_hive; _hive_rc=$?

# The switch's pass stops here: it repairs ONE artefact inside a snapshot the
# weekly run made, so the other tars, the age key, the retired-folder note and
# retention all stay the full run's business.
if [ "$HIVE_ONLY" -eq 1 ]; then
  case "$_hive_rc" in
    0) if [ -n "${HIVE_KEPT:-}" ]; then log "resilience-backup --hive-only: nothing new packed into $(basename "$DEST") -- $HIVE_NOTE"
       else log "resilience-backup --hive-only: packed the hive into $(basename "$DEST")${HIVE_NOTE:+ -- $HIVE_NOTE}"; fi
       # A pass that started a snapshot of its own and published nothing into it
       # must not leave an empty one to become the newest.
       [ -z "${HIVE_KEPT:-}" ] || [ "$DEST_MADE" != 1 ] || rmdir "$DEST" 2>/dev/null
       prune_snapshots; prune_legacy; exit 0 ;;
    2) [ "$DEST_MADE" = 1 ] && rmdir "$DEST" 2>/dev/null; exit 0 ;;
    *) [ "$DEST_MADE" = 1 ] && rmdir "$DEST" 2>/dev/null
       log "resilience-backup --hive-only: FAILED (see above); pending names this until a run that can read the hive"
       exit 1 ;;
  esac
fi
unset _hive_rc

# ~/.mcp-auth is deliberately not here any more (see the header).
tar_state claude-settings  "$HOME" .claude/settings.json .claude/skills
# Settings kept as plain files in iCloud (owner.nix cloud.config) have no git
# history, so the dated copy here is the only way back to an older one. They
# are the person's, not this Mac's side's, so they stay in the iCloud account
# they are already in: never an employer's Drive.
if [ -n "$SYSTEM_REPO" ] && [ ! -e "$SYSTEM_REPO/.git" ] && [ -f "$SYSTEM_REPO/flake.nix" ]; then
  # iCloud evicts a file nothing has read for a while, and tar cannot read one.
  if ! cloud_fetch_tree "$SYSTEM_REPO" 60; then
    log "  FAILED: settings: iCloud has not delivered every file of $SYSTEM_REPO"; note_fail settings
  elif [ -n "${RESILIENCE_DIR:-}" ] || [ "$DEST_ROOT" = "$LEGACY_ROOT" ]; then
    tar_state settings "$(dirname "$SYSTEM_REPO")" "$(basename "$SYSTEM_REPO")"
  else
    _settings_dest="$LEGACY_ROOT/$HOST/$(basename "$DEST")"
    DEST="$_settings_dest" tar_state settings "$(dirname "$SYSTEM_REPO")" "$(basename "$SYSTEM_REPO")"
    unset _settings_dest
  fi
fi

# THE MESSAGES COPY, ATTEMPTED FROM HERE AS THE FAILURE SIGNAL (2026-09-20).
# Same shape as the hive: this run cannot read ~/Library/Messages either -- the
# agent's program is /bin/sh, which has no Full Disk Access -- so the copy that
# actually happens is the switch's `messages-backup --switch` pass. What the
# weekly run is FOR is noticing that the source has stopped being readable at
# all, which is a thing no per-switch pass can report if the switch itself has
# stopped happening. It writes nowhere near this snapshot: its own destination,
# its own log, its own lock and its own retention.
#
# Not run under --hive-only: the switch calls messages-backup directly, and
# running it twice per switch would be one wasted walk of the Attachments tree.
_MB_SCRIPT="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/messages-backup.sh"
[ -f "$_MB_SCRIPT" ] || [ -z "${SC_SYSTEM_REPO:-}" ] || _MB_SCRIPT="$(sc_fleet_scripts "$SC_SYSTEM_REPO")/messages-backup.sh"
if [ -f "$_MB_SCRIPT" ]; then
  if bash "$_MB_SCRIPT" >/dev/null 2>&1; then
    log "  messages: see ~/.cache/system-config/messages-backup.log"
  else
    log "  FAILED: messages -- see ~/.cache/system-config/messages-backup.log (the SWITCH makes this copy; this run has no Full Disk Access)"
    note_fail messages
  fi
fi
unset _MB_SCRIPT

# The key moved into the tree's machine-owned area on 2026-09-19; the retired
# root path stays a fallback until this Mac's iCloud has taken that switch.
AGE_KEY="${SC_AGE_KEY:-$ICLOUD/Documents/[90] System/age-key.txt}"
[ -f "$AGE_KEY" ] || AGE_KEY="$ICLOUD/age-key.txt"
if [ "${RESILIENCE_INCLUDE_AGE_KEY:-0}" = "1" ] && [ -f "$AGE_KEY" ]; then
  cp "$AGE_KEY" "$DEST/age-key.txt" && chmod 600 "$DEST/age-key.txt" \
    && log "  copied the age key (RESILIENCE_INCLUDE_AGE_KEY=1)"
fi

# The local-only credentials (#202): a weekly --check, logged. Until
# 2026-10-26 this ran --capture into the iCloud Credentials folder, as plain
# 0600 files; the copy is the CRED_*_B64 secret in secrets.env.age now, a
# git-tracked file this job cannot commit (the switch's self-sync needs a
# clean tree), so the owner captures and `pending` names the drift every
# switch. The check reads names and hashes only and prints states, never a
# content; a failure is logged and never fails the snapshot.
# The sibling in the store, else the deployed command: the launchd agent runs
# ~/.local/bin/resilience-backup, a COPY (this file is not executable in git),
# which has no sibling; ~/.local/bin/sync-credentials links into the store.
_CS_SCRIPT="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/sync-credentials.sh"
[ -f "$_CS_SCRIPT" ] || _CS_SCRIPT="$HOME/.local/bin/sync-credentials"
_cs_out="$(bash "$_CS_SCRIPT" --check ${SC_CREDENTIALS_DIR:+"$SC_CREDENTIALS_DIR"} 2>&1)" \
  || case "$_cs_out" in *'  undeclared '*) ;; *) log "  credentials: sync-credentials --check names a missing credential (pending lists it)" ;; esac
printf '%s\n' "$_cs_out" | grep -E '^  (uncaptured|differs|missing|plaintext|unknown|undeclared) ' \
  | while IFS= read -r _l; do log "  credentials:$_l"; done
unset _CS_SCRIPT _cs_out _l

# The iCloud roots this script used to write. The pre-2026-09-19 <iCloud>/Backups
# is read-only and only reported. The shared <iCloud>/Documents/[05] Backups both
# Macs wrote until 2026-11-30 (resilience_legacy_root) still takes the bundles of
# the repositories that are not of this host's side, and this host's own folder
# in it is pruned by the window below (prune_legacy); a restore can still read
# it, and the comment on resilience_legacy_root (lib/resilience.sh) says when it
# can be deleted.
if [ -d "$ICLOUD/Backups/$HOST" ] && [ "$ICLOUD/Backups" != "$DEST_ROOT" ]; then
  log "  note: older snapshots for $HOST are still at $ICLOUD/Backups/$HOST -- readable for a restore, never written or pruned again"
fi
if [ -d "$LEGACY_ROOT/$HOST" ] && [ "$LEGACY_ROOT" != "$DEST_ROOT" ]; then
  log "  note: older snapshots for $HOST are still at $LEGACY_ROOT/$HOST -- readable for a restore; they age out with the same retention window"
fi

prune_snapshots
prune_legacy

if [ "$fail" -eq 0 ]; then
  log "resilience-backup: OK -> $DEST"
  exit 0
fi
# FAILED, not "COMPLETED WITH WARNINGS" (2026-09-20). A snapshot missing one of
# its five artefacts is not a snapshot with a warning: for eight weeks the hive
# -- the only copy of this machine's Claude memory outside one Drive account --
# was in none of them, and the word "COMPLETED" is why nobody looked. `pending`
# reads the newest snapshot after every switch, so this line is no longer the
# only place the failure is written down.
#
# The verdict NAMES the parts (PR #40 delta review), and its PUNCTUATION says
# who has to act. "FAILED (claude-hive)" is the expected weekly outcome on this
# fleet, not news: the agent cannot read the Drive mount and the switch's
# --hive-only pass is what fills that tar in. `pending` skips exactly that form
# and judges the hive by the snapshot's own size instead, so what it reports is
# a bundle, mcp-auth or claude-settings -- something a human really does need
# to look at.
#
# SWITCH_OWNED is that set, and it grew on 2026-09-20 (the Messages backup) and on
# 2026-11-30 (`unpublished`: an artefact kept staged because its destination could
# not be written; the next --hive-only pass publishes it and `fleet doctor` names
# it as a gap for as long as it is staged, so `pending` adds nothing).
# Both entries fail from the launchd agent BY CONSTRUCTION, for one reason --
# no Full Disk Access -- and both are made by a `home.activation` pass that
# `pending` judges on its own evidence. Parenthesised means "the switch owns
# these, pending judges each itself"; the bracket list means "a human".
# What is pinned on both sides is the SUBSTRING
# `resilience-backup: FAILED (claude-hive)` -- what `pending` matches and what
# test/resilience asserts. The TAIL of the line after it did change with this
# commit and may change again; an earlier comment here claimed the whole line
# was byte-identical, which was simply wrong (PR #49 review).
SWITCH_OWNED="claude-hive messages unpublished"
_switch_owned_only() {
  [ -n "$FAILED_PARTS" ] || return 1
  local p
  for p in $FAILED_PARTS; do
    case " $SWITCH_OWNED " in *" $p "*) ;; *) return 1 ;; esac
  done
  return 0
}
if _switch_owned_only; then
  log "resilience-backup: FAILED ($FAILED_PARTS) -> $DEST (see above); the switch's own passes are what make these, and pending judges each itself"
  exit 1
fi
log "resilience-backup: FAILED [$FAILED_PARTS] -> $DEST (see above); pending will name this until the next good run"
exit 1
