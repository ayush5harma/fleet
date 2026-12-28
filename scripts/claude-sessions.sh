#!/usr/bin/env bash
# claude-sessions: every Claude Code session as one file in this host's own
# Drive that `claude --resume` can be given back, and the way back
# (2026-12-28).
#
#   claude-sessions --pack [<id>...]      copy new and changed sessions to Drive
#   claude-sessions --count               how many are not packed as they are now
#   claude-sessions --list [<words>]      what Drive holds, newest first
#   claude-sessions --restore <words|id>...   bring matching sessions back
#   claude-sessions --restore --all       bring every session back
#   claude-sessions --restore --auto      the switch's form: once per Mac, the
#                                         sessions Claude Code would still keep
#
# WHY. archive-conversation writes a readable .md and the main .jsonl of a
# session, a new pair each time the session closes, named by topic. Nothing
# put those back, and a session is more than its .jsonl: the subagents' own
# transcripts and the tool results saved beside it were in no copy at all
# (1.7 GB in 2,906 files on the work Mac on 2026-12-28, against 1.4 GB of main
# transcripts). An erase kept every conversation readable and none resumable.
#
# THE FILE is <SC_ARCHIVE_DIR>/Resumable Sessions/<yyyymmdd>_<title>__<id>.tar.gz
# holding ./<project folder>/<id>.jsonl and ./<project folder>/<id>/, the
# exact tree of ~/.claude/projects. One per session: a session that grew is
# packed again under its new name and the older pack of the SAME id is removed
# after the new one is in place. The name carries everything --list and
# --restore need, so there is no index to lose or to rebuild wrongly.
#
# RESTORE NEVER OVERWRITES. A session that is on this Mac is left alone. The
# modification time comes back too, because the resume picker sorts by it and
# archive-conversation's ledger is keyed on it: the restored session is entered
# there as archived, or the next backfill would title and archive hundreds of
# old sessions again and re-export the artifacts they once published.
# Claude Code deletes sessions older than cleanupPeriodDays at start, so --auto
# takes only younger ones, and a session asked for by name gets today's time.
#
# PRIVACY. The same boundary as the transcripts: this host's own Drive, and
# only where sc.claude.archiveMode is "full". --pack checks that itself, so a
# run by hand is inside the gate its callers are inside. The nested titler's
# sessions are skipped, as the archive skips them. The log names sessions and
# folders, so only its owner reads it; what a switch or a pack prints ends up
# in another job's log, so it names a session by id alone.
set -uo pipefail

# Reading an online-only file or folder must download it here. A process
# started inside a Claude Code session inherits the opposite policy and gets
# EDEADLK ("Resource deadlock avoided") even from ls (measured 2026-12-28), so
# this run asks for it once: setiopolicy_np's IOPOL_TYPE_VFS_MATERIALIZE_
# DATALESS_FILES = ON, the call filing-system.sh makes with OFF.
if [ -z "${_CS_MATERIALIZE:-}" ] && [ -x /usr/bin/perl ] && [ "$(uname)" = Darwin ]; then
  exec /usr/bin/perl -e '
    my $p = pack("iii", 0, 3, 2);
    $ENV{_CS_MATERIALIZE} = (syscall(322, 2, $p) == 0) ? "1" : "0";
    exec { $ARGV[0] } @ARGV or exit 127' "${BASH:-/bin/bash}" "${BASH_SOURCE[0]}" "$@"
fi

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/log.sh
. "$_LIBDIR/log.sh"
unset _LIBDIR

sc_load_paths
sc_seed_path
LOG="$HOME/.cache/system-config/claude-sessions.log"
log_init "$LOG"
# Its owner's alone, set when a line is written: --help leaves no file behind.
log() {
  ( umask 077; printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG" )
  chmod 600 "$LOG" 2>/dev/null
}

ROOT="${CLAUDE_SESSIONS_ROOT:-$HOME/.claude/projects}"
STATE="${CLAUDE_SESSIONS_STATE:-$HOME/.local/state/system-config/claude-sessions}"
PACKED="$STATE/packed.tsv"
HANDLED="$STATE/handled"   # ids a restore brought back or found here
LOCK_WAIT=600              # seconds for another run's pack of one session
ARCHIVE_LEDGER="${ARCHIVE_STATE_DIR:-$HOME/.local/state/system-config/archive}/ledger.tsv"
STORE=""
[ -n "${SC_ARCHIVE_DIR:-}" ] && STORE="$SC_ARCHIVE_DIR/Resumable Sessions"
TAB="$(printf '\t')"
export COPYFILE_DISABLE=1   # no ._ files in the archives

say() { printf '%s\n' "$*"; log "$*"; }
die() { say "claude-sessions: $*"; exit 1; }
usage() { awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; }

is_id() { case "$1" in *[!0-9a-f-]*) return 1 ;; ????????-????-????-????-????????????) return 0 ;; esac; return 1; }

# store_ready: the archive folder must already be there. An absent
# FileProvider mount must never become a real directory.
store_ready() {
  [ -n "$STORE" ] || die "this host declares no conversation archive (SC_ARCHIVE_DIR)"
  [ -d "$SC_ARCHIVE_DIR" ] || die "the conversation archive is not mounted: open Google Drive, then run this again"
}

# survey: "<size> <mtime> <id> <path>" (tabs) for every session on this Mac.
survey() {
  [ -d "$ROOT" ] || return 0
  /usr/bin/find "$(cd "$ROOT" && pwd -P)" -mindepth 2 -maxdepth 2 -name '*.jsonl' -type f -size +0 \
      ! -path '*-archive-titler/*' -exec /usr/bin/stat -f "%z${TAB}%m${TAB}%N" {} + 2>/dev/null \
    | awk -F "$TAB" -v OFS="$TAB" '{ id = $3; sub(/.*\//, "", id); sub(/\.jsonl$/, "", id); print $1, $2, id, $3 }'
}

# unpacked: the survey's rows that have no current pack: the session's LAST
# packed.tsv row must have its size and time, and the pack that row names must
# be in Drive with something in it. A stat alone, which downloads nothing.
unpacked() {
  local size mtime id path name
  survey | awk -F "$TAB" -v OFS="$TAB" -v f="$PACKED" '
    BEGIN { while ((getline r < f) > 0) { split(r, k, "\t"); was[k[1]] = k[2] FS k[3]; name[k[1]] = k[4] } }
    { print $1, $2, $3, $4, (was[$3] == $1 FS $2 ? name[$3] : "") }' \
  | while IFS="$TAB" read -r size mtime id path name; do
      [ -n "$name" ] && [ -s "$STORE/$name" ] && continue
      printf '%s\t%s\t%s\t%s\n' "$size" "$mtime" "$id" "$path"
    done
}

# title_of <jsonl>: the last title the session was given, as a file name part.
title_of() {
  local t
  t="$(LC_ALL=C grep -aoE '"(customTitle|aiTitle)":"[^"\\]{1,120}"' "$1" 2>/dev/null | tail -n 1 | sed 's/^"[^"]*":"//; s/"$//')"
  t="$(printf '%s' "$t" | LC_ALL=C tr -c 'A-Za-z0-9.\n' '-' | sed -E 's/-+/-/g; s/^[-.]+//; s/-+$//' | cut -c1-60)"
  printf '%s' "${t:-untitled}"
}

# pack_one <size> <mtime> <id> <path> <staging dir>
pack_one() {
  local size="$1" mtime="$2" id="$3" path="$4" stage="$5" slug name tmp old rc
  slug="$(basename "$(dirname "$path")")"
  name="$(/bin/date -r "$mtime" +%Y%m%d)_$(title_of "$path")__$id.tar.gz"
  set -- "./$slug/$id.jsonl"
  [ -d "${path%.jsonl}" ] && set -- "$@" "./$slug/$id"
  # Any tar failure fails the pack: one unreadable file makes bsdtar leave out
  # the whole side folder, with the transcript still listed. A transcript that
  # grows while tar reads it exits 0 (measured 2026-12-29), and counts as not
  # packed until the next run.
  /usr/bin/tar -C "$(dirname "$(dirname "$path")")" -czf "$stage/$name" "$@" 2>"$stage/err"; rc=$?
  if [ "$rc" -ne 0 ] || ! /usr/bin/tar -tzf "$stage/$name" >"$stage/list" 2>/dev/null \
     || ! grep -qxF "./$slug/$id.jsonl" "$stage/list"; then
    log "  tar: $(head -n 5 "$stage/err")"
    rm -f "$stage/$name"
    say "  FAILED to pack $id (tar $rc): an older pack of it is left as it was"; return 1
  fi
  tmp="$STORE/.$id.partial"
  if ! cp "$stage/$name" "$tmp" || ! cmp -s "$stage/$name" "$tmp" || ! mv -f "$tmp" "$STORE/$name"; then
    rm -f "$tmp" "$stage/$name"; say "  FAILED to write $id to Drive"; return 1
  fi
  rm -f "$stage/$name"
  for old in "$STORE/"*"__$id.tar.gz"; do
    [ -e "$old" ] && [ "$old" != "$STORE/$name" ] && rm -f "$old"
  done
  printf '%s\t%s\t%s\t%s\n' "$id" "$size" "$mtime" "$name" >> "$PACKED"
}

# pack_locked <size> <mtime> <id> <path> <staging dir>: one writer at a time.
# A switch's pack and a session's own, overlapping, left the older transcript
# in Drive. The size and time are read again once the lock is held, so the
# ledger row belongs to what tar is about to read. macOS has no flock(1).
pack_locked() {
  (
    /usr/bin/perl -e 'alarm shift; open(my $l, ">&=", 9) or exit 2; exit(flock($l, 2) ? 0 : 2)' "$LOCK_WAIT" 2>/dev/null \
      || { say "  FAILED to pack $3: another run has held the lock for $LOCK_WAIT s"; exit 1; }
    now="$(/usr/bin/stat -f "%z${TAB}%m" "$4")" || exit 1
    pack_one "${now%%"$TAB"*}" "${now##*"$TAB"}" "$3" "$4" "$5"
  ) 9>>"$STATE/lock"
}

pack() {
  local size mtime id path n=0 bad=0 want=" $* " stage
  [ "${SC_CLAUDE_ARCHIVE_MODE:-}" = full ] \
    || die "no session was packed: this Mac does not keep full transcripts in Drive (sc.claude.archiveMode is not \"full\")"
  store_ready
  mkdir -p "$STORE" "$STATE" || die "cannot create the session folder"
  chmod 700 "$STATE"
  stage="$(mktemp -d "${TMPDIR:-/tmp}/claude-sessions.XXXXXX")" || die "no staging folder"
  # shellcheck disable=SC2064  # the path of this run, expanded now
  trap "rm -rf '$stage'" EXIT
  while IFS="$TAB" read -r size mtime id path; do
    [ "$want" = "  " ] || case "$want" in *" $id "*) ;; *) continue ;; esac
    is_id "$id" || continue
    if pack_locked "$size" "$mtime" "$id" "$path" "$stage"; then n=$((n + 1)); else bad=$((bad + 1)); fi
  done < <(unpacked)
  { [ "$n" -gt 0 ] || [ "$bad" -gt 0 ]; } && say "claude-sessions: packed $n session(s), $bad failed"
  [ "$bad" -eq 0 ]
}

# in_store: the packs' names, newest first. A folder that cannot be read is an
# error, never "nothing there".
in_store() {
  store_ready
  [ -d "$STORE" ] || return 0
  local l; l="$(ls "$STORE")" || { say "claude-sessions: cannot list $STORE" >&2; return 1; }
  printf '%s\n' "$l" | grep -E '__[0-9a-f-]{36}\.tar\.gz$' | sort -r
}

# matching [<word>...]: names holding every word, whatever the case; no word at
# all is every name. ASCII punctuation separates words, as it does in a title's
# file name. Anything else is matched as typed, and words that leave nothing to
# match find nothing.
matching() {
  local names w words; names="$(in_store)" || return 1
  if [ $# -gt 0 ]; then
    words="$(printf '%s ' "$@" | LC_ALL=C tr '\001-\054\057\072-\100\133-\140\173-\177' ' ')"
    [ -n "${words//[ .-]/}" ] || return 0   # "." is in every name
    for w in $words; do
      names="$(printf '%s\n' "$names" | LC_ALL=C grep -iF -- "$w" || true)"
    done
  fi
  [ -z "$names" ] || printf '%s\n' "$names"
}

on_this_mac() { local f; for f in "$ROOT"/*/"$1.jsonl"; do [ -e "$f" ] && return 0; done; return 1; }

# merge_side <from> <to>: give <to> the files it lacks; what is there stays.
merge_side() {
  local rel
  [ -e "$2" ] || { mv "$1" "$2"; return; }
  while IFS= read -r -d '' rel; do
    [ -e "$2/$rel" ] && continue
    mkdir -p "$(dirname "$2/$rel")" && mv -n "$1/$rel" "$2/$rel" || return 1
  done < <(cd "$1" && find . ! -type d -print0)
}

# restore_one <name> <touch: 1|0>: 0 restored, 2 already here, 1 the pack
# cannot be read, 3 this Mac could not be written.
restore_one() {
  local name="$1" id stage slug f size mtime cwd
  id="${name%.tar.gz}"; id="${id##*__}"
  on_this_mac "$id" && return 2
  stage="$(mktemp -d "$ROOT/.restore.XXXXXX")" || return 3
  if ! /usr/bin/tar -C "$stage" -xzf "$STORE/$name" 2>/dev/null; then rm -rf "$stage"; return 1; fi
  f=""; for f in "$stage"/*/"$id.jsonl"; do break; done
  if [ ! -s "$f" ]; then rm -rf "$stage"; return 1; fi
  slug="$(basename "$(dirname "$f")")"
  [ "$2" -eq 0 ] || touch "$f"
  size="$(/usr/bin/stat -f %z "$f")"; mtime="$(/usr/bin/stat -f %m "$f")"
  mkdir -p "$ROOT/$slug"
  # The side folder first: a run cut short then leaves no .jsonl, and the next
  # one does the session again.
  if [ -d "${f%.jsonl}" ]; then
    merge_side "${f%.jsonl}" "$ROOT/$slug/$id" || { rm -rf "$stage"; return 3; }
  fi
  mv -n "$f" "$ROOT/$slug/$id.jsonl" || { rm -rf "$stage"; return 3; }
  rm -rf "$stage"
  mkdir -p "$STATE" "$(dirname "$ARCHIVE_LEDGER")"
  printf '%s\t%s\t%s\t%s\n' "$id" "$size" "$mtime" "$name" >> "$PACKED"
  printf '%s\t%s\t%s\t%s\ta\n' "$id" "$size" "$mtime" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" >> "$ARCHIVE_LEDGER"
  if [ "$2" -eq 1 ]; then
    cwd="$(head -n 60 "$ROOT/$slug/$id.jsonl" | jq -rR 'fromjson? | .cwd // empty' 2>/dev/null | head -n 1)"
    say "  restored ${name%__*}"
    say "    mkdir -p '$cwd' && cd '$cwd' && claude --resume $id"
  fi
}

restore() {
  local mode="$1" names name id days floor=0 n=0 here=0 bad=0 mark=0; shift
  if [ "$mode" = auto ] && [ -e "$STATE/restored" ]; then return 0; fi
  store_ready
  if [ "$mode" = auto ]; then
    # Drive's folder may not be listed yet on a Mac that has just signed in:
    # no packs means "not yet", so the once-only stamp is not written.
    names="$(in_store)" || return 1
    [ -n "$names" ] || { log "restore: no packed sessions in Drive yet"; return 0; }
    days="$(jq -r '.cleanupPeriodDays // 30' "$HOME/.claude/settings.json" 2>/dev/null || echo 30)"
    case "$days" in ''|*[!0-9]*) days=30 ;; esac
    floor="$(/bin/date -v "-${days}d" +%Y%m%d)"
    # Until one run ends with nothing failed, every switch comes here again.
    # What this Mac has already had, restored, found here or packed from here,
    # is left alone, so a session deleted since stays deleted.
    names="$(printf '%s\n' "$names" | awk -v h="$HANDLED" -v p="$PACKED" '
      BEGIN { while ((getline r < h) > 0) had[r] = 1
              while ((getline r < p) > 0) { sub(/\t.*/, "", r); had[r] = 1 } }
      { id = $0; sub(/\.tar\.gz$/, "", id); sub(/.*__/, "", id) } !(id in had)')"
  elif [ "$mode" = all ]; then names="$(in_store)" || return 1; mark=1
  else names="$(matching "$@")" || return 1; mark=1
  fi
  [ -n "$names" ] || [ "$mode" = auto ] || die "no session in Drive matches: $*"
  mkdir -p "$ROOT" "$STATE" || die "cannot create $ROOT"
  # What a run stopped half way (the switch job's bound) left behind. An hour:
  # longer than any run, so a restore in another window keeps its folder.
  /usr/bin/find "$ROOT/" -maxdepth 1 -name '.restore.*' -mmin +60 -exec rm -rf {} + 2>/dev/null
  # Each online-only pack costs seconds of latency before its first byte, one
  # after the other: 404 sessions took 29 minutes (2026-12-28), the length of
  # the switch job's bound. Reading eight at a time ahead of the loop brings
  # them down together; a failed read here is found by the loop itself.
  printf '%s\n' "$names" | awk -F_ -v f="$floor" '$1 > f + 0' | tr '\n' '\0' \
    | (cd "$STORE" && xargs -0 -P 8 -n 1 cat) >/dev/null 2>&1 &
  while IFS= read -r name; do
    [ "${name%%_*}" -gt "$floor" ] 2>/dev/null || continue
    id="${name%.tar.gz}"; id="${id##*__}"
    restore_one "$name" "$mark"
    case $? in
      0) n=$((n + 1)); printf '%s\n' "$id" >> "$HANDLED" ;;
      2) here=$((here + 1)); printf '%s\n' "$id" >> "$HANDLED" ;;
      3) bad=$((bad + 1)); say "  FAILED to restore $id: $ROOT could not be written" ;;
      *) bad=$((bad + 1)); say "  FAILED to restore $id: its pack in Drive is damaged or did not download" ;;
    esac
  done <<<"$names"
  say "claude-sessions: restored $n session(s), $here already on this Mac, $bad failed"
  [ "$bad" -eq 0 ] || return 1
  [ "$mode" != auto ] || : > "$STATE/restored"
}

cmd="${1:-}"; [ $# -eq 0 ] || shift
case "$cmd" in
  --pack)    pack "$@" ;;
  # A Mac with no session has nothing to look up in Drive.
  --count)   [ -z "$(survey)" ] || store_ready
             unpacked | wc -l | tr -d ' ' ;;
  --list)    matching "$@" ;;
  --restore)
    case "${1:-}" in
      --auto) restore auto ;;
      --all)  restore all ;;
      ''|-*)  usage; exit 2 ;;
      *)      restore some "$@" ;;
    esac ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
