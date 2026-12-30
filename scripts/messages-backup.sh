#!/usr/bin/env bash
# A point-in-time copy of ~/Library/Messages into this host's own Drive, plus a
# human-readable export of the conversations beside it.
#
#   messages-backup            a human, and the weekly resilience-backup run
#   messages-backup --switch   the per-switch pass: quiet, free when unchanged
#   resilience-backup --messages   the same thing under the backup's own name
#
# WHY THIS EXISTS. Messages in iCloud is the sync layer, not a backup: deleting
# a message or an attachment on any device deletes it everywhere, the Keep
# Messages retention window purges on a timer, and neither has a recovery
# window worth relying on -- so the only guard against losing a conversation is
# an independent copy made BEFORE anything is deleted. The research this was
# built from is ~/.cache/system-config/messages-backup/research-2026-09-20.md.
#
# WHAT IT COPIES, AND WHAT IT DELIBERATELY DOES NOT. chat.db (48 MB here) is
# the whole message corpus and its attachment inventory. The attachments are
# 3.0 GB, of which 2.9 GB is photos and video that the icloud-to-google-photos
# pipeline (retired since; see messages_is_media) was to back up and verify --
# so this takes only the attachments that are NOT media (documents, audio, link previews, sticker payloads,
# anything unrecognised), about 20 MB. The split is `messages_is_media` in
# scripts/lib/messages.sh, a deny list so an unknown extension is KEPT.
#
# NEVER A BARE `cp` OF A LIVE DATABASE. chat.db is open in WAL mode with
# Messages writing to it continuously, so a copy of the file alone is a torn
# read of an incomplete transaction. `sqlite3 -readonly ... .backup` uses the
# SQLite backup API, which reads a consistent snapshot THROUGH the WAL and
# writes one self-contained file -- measured on the live 48 MB database on
# 2026-09-20: 0.126 s, integrity_check ok, and the source's mtime untouched.
# `-readonly` is what guarantees the second half of that: the exporter's own
# maintainer treats chat.db as read-only for the same reason (a local write
# bypasses Messages' CloudKit path and can be resynced away or left
# disagreeing with iCloud), and this fleet never writes to it, ever. The
# triplet copy (db + -wal + -shm, together) is the FALLBACK for a `.backup`
# that cannot run at all, and it is logged as such.
#
# READING ~/Library/Messages IS TCC-GATED, SO THE SWITCH IS THE RUN THAT WORKS.
# This is the same wall the hive tar hit: a launchd
# agent's program is /bin/sh, which holds no Full Disk Access and has no
# responsible app to inherit one from, so the weekly resilience-backup run can
# stat the folder and read nothing in it. The copy that actually happens is the
# --messages drive job (sc.driveJobs, hosts/common/home/activation.nix),
# which runs as the user in the terminal that invoked the switch -- and that
# terminal HAS the grant. The weekly run stays as the failure SIGNAL, and
# `pending` names a backup that is missing or older than 8 days.
#
# Retention: the newest MESSAGES_BACKUP_KEEP (default 4) dated copies.
# Log: ~/.cache/system-config/messages-backup.log
#
# Status: ~/.local/state/system-config/messages-backup.json, rewritten by every
# run that gets as far as looking at the source (2026-09-26), written for the
# Photo Sync menu of the icloud-to-google-photos input (retired; nothing in this
# repository reads the file now). One object, written to a .new file and renamed, so a reader never
# sees half of one:
#   {"ok":true|false,              did this run leave a verified copy in place
#    "at":"2026-09-26T10:05:00Z",  when the run ended, UTC
#    "reason":"...",               "" after a fresh copy; "unchanged since
#                                  <day>"; "needs Full Disk Access" (TCC
#                                  refused the read), "Google Drive not
#                                  mounted", or the failure; a failing export
#                                  is appended to an ok one
#    "items":N,                    non-media attachments in that copy (0 when
#                                  there is none)
#    "dest":"<path>"}              the dated copy, or the backup folder when
#                                  there is no new one
# A host that does not declare the job, and a run that loses the lock to
# another, leave the previous status alone: neither says anything new.

set -uo pipefail

# Resolve scripts/lib/*.sh -- same probe order as scripts/lib/secrets.sh.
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
. "$_LIBDIR/proc.sh"
# messages_backup_root / messages_newest_backup / messages_backup_declared /
# messages_is_media: shared with pending-setup.sh, which reports on what this
# writes, so the two can never watch different directories.
# shellcheck disable=SC1091
. "$_LIBDIR/messages.sh"
unset _LIBDIR

sc_seed_path "/usr/bin" "/bin"

SWITCH=0
case "${1:-}" in
  --switch)  SWITCH=1 ;;
  -h|--help) printf 'usage: messages-backup [--switch]\n'; exit 0 ;;
  "")        ;;
  *)         printf 'usage: messages-backup [--switch]\n' >&2; exit 2 ;;
esac

sc_load_paths

SRC="${MESSAGES_SOURCE_DIR:-$HOME/Library/Messages}"
DB="$SRC/chat.db"
ROOT="$(messages_backup_root)"
KEEP="${MESSAGES_BACKUP_KEEP:-4}"
CAP_GB="${MESSAGES_EXPORT_CAP_GB:-5}"
STATE="$HOME/.local/state/system-config/messages-backup"
STAMP="$STATE/copy.stamp"
EXPORT_STAMP="$STATE/export.stamp"
# A FAILED EXPORT HAS TO REACH A HUMAN, and the log alone does not (PR #49
# review): on a switch `run_bounded` discards stdout and stderr, and
# `export_run` deliberately returns 0 so that a broken exporter never reports
# the COPY as failed. So the reason is left here, removed by the next run that
# succeeds or finds itself up to date, and `pending` names it. One line of
# plain text; it is printed, never sourced.
EXPORT_FAIL="$STATE/export.failed"
LOG="$HOME/.cache/system-config/messages-backup.log"
log_init "$LOG"

# Stdout is for a human running this by hand (and for the weekly run, whose
# stdout the agent discards into its own log); $LOG is the durable record, per
# "Every scheduled job runs in the background band" in CLAUDE.md.
log()  { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
# logq: the durable record only. The --switch pass runs on EVERY rebuild and a
# switch that changed nothing must print nothing (the "silent when clean"
# contract pending-setup.sh is held to); its uninteresting outcomes go here.
logq() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
# say: loud on a hand or weekly run, quiet on the switch's pass.
if [ "$SWITCH" -eq 1 ]; then say() { logq "$@"; }; else say() { log "$@"; }; fi

STATUS_JSON="$HOME/.local/state/system-config/messages-backup.json"
json_str() {
  local v=$1
  v=${v//\\/\\\\}; v=${v//\"/\\\"}
  v=${v//$'\n'/\\n}; v=${v//$'\r'/\\r}; v=${v//$'\t'/\\t}
  printf '"%s"' "$v"
}
# status_write <true|false> <reason> [items] [dest]: never fails the run.
status_write() {
  local items=${3:-0}
  case "$items" in ''|*[!0-9]*) items=0 ;; esac
  mkdir -p "$(dirname "$STATUS_JSON")" 2>/dev/null || return 0
  printf '{"ok":%s,"at":%s,"reason":%s,"items":%s,"dest":%s}\n' \
    "$1" "$(json_str "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')")" "$(json_str "$2")" \
    "$items" "$(json_str "${4:-${ROOT:-}}")" >"$STATUS_JSON.new" 2>/dev/null \
    && mv -f "$STATUS_JSON.new" "$STATUS_JSON" 2>/dev/null
  return 0
}

# ── Is this host's job at all ────────────────────────────────────────────────
if ! messages_backup_declared; then
  say "messages-backup: this host does not declare the Messages backup (SC_MESSAGES_BACKUP) -- nothing to do"
  exit 0
fi

# ── ONE RUN AT A TIME ────────────────────────────────────────────────────────
# The weekly run and the switch's pass write into the same dated tree and a
# switch can land on top of a long weekly run; two of them interleaving on one
# staging directory is how a half-written copy gets published. The loser SKIPS
# -- the switch quietly (the next one retries in seconds), a hand or weekly run
# out loud.
LOCK="$HOME/.cache/system-config/messages-backup.lock"
_lock_note() { logq "messages-backup: $*"; }
single_flight_lock "$LOCK" _lock_note; _lock_rc=$?
case "$_lock_rc" in
  0) trap 'single_flight_release "$LOCK"' EXIT ;;
  *) say "messages-backup: another run (pid ${SFL_PID:-?}) is in progress -- skipping this one"
     exit 0 ;;
esac
unset _lock_rc

# ── The source has to be there and READABLE ──────────────────────────────────
if [ ! -f "$DB" ]; then
  say "messages-backup: skip -- $DB is not there (Messages has never run here?)"
  status_write false "no Messages database on this Mac"
  exit 0
fi
# A READ, not a stat: the TCC wall lets lstat through and refuses every read,
# which is exactly how the hive tar wrote eight weeks of empty archives while
# reporting success. One byte is the whole test.
if ! /usr/bin/head -c 1 "$DB" >/dev/null 2>&1; then
  log "messages-backup: FAILED -- $SRC is there but unreadable from here (TCC)."
  log "    This process has no Full Disk Access; the launchd agent cannot be given it (it is a shell script that launchd starts)."
  log "    Remedy: the SWITCH makes this copy -- nix-switch runs 'messages-backup --switch' as the user, in a"
  log "    terminal that has the grant. Run nix-switch, or 'messages-backup' by hand from such a terminal."
  status_write false "needs Full Disk Access"
  exit 1
fi

# ── Where it lands ───────────────────────────────────────────────────────────
# THE DECLARED CLOUD MUST BE MOUNTED, and `mkdir -p` cannot tell you that --
# it SUCCEEDS on an absent FileProvider mount, creating
# ~/Library/CloudStorage/GoogleDrive-<acct>/My Drive/[01] Personal/... as
# ordinary local directories (measured 2026-09-20). So the "(Drive not
# mounted?)" diagnosis below could never print, and a switch run before Drive
# came up -- a fresh Mac, a signed-out Drive, the first switch after a reboot
# -- would write 48 MB of database, the attachments and the whole export into
# a real local tree that Drive then REFUSES TO MOUNT OVER, which is the trap
# CLAUDE.md states in its own words. Worse, `pending`'s own "is the
# destination there" gate would then be satisfied by the tree this run had
# just created, so the Mac would look healthy.
#
# The guard is claude-hive.sh's, lifted verbatim: resolve the
# ~/Library/CloudStorage/<mount> root and skip when its "My Drive" is not
# there. Skipping is free -- the next switch retries in seconds -- and it is a
# `say`, so the switch stays silent and the weekly run says it out loud.
# drive-offload, artifacts-reconcile and the owner's layout migration all guard the
# same way; this was the one consumer that did not.
if ! messages_backup_mounted "$ROOT"; then
  say "messages-backup: the backup lands in a Google Drive that is not mounted -- skipping this run (nothing written)"
  status_write false "Google Drive not mounted"
  exit 0
fi
if ! mkdir -p "$ROOT" 2>/dev/null; then
  log "messages-backup: FAILED -- cannot create $ROOT"
  status_write false "cannot create the backup folder"
  exit 1
fi

# ── WHAT TO COPY, in one walk ────────────────────────────────────────────────
# `<size> <mtime> <path>` for every attachment that is not media, path LAST so
# a name with spaces survives `read -r a b rest`. One `find` and one batched
# `stat`, the same shape the hive fingerprint uses; the list feeds BOTH the
# change test and the copy, so the tree is walked once per run.
ATT_LIST="$(mktemp)" || { log "messages-backup: FAILED -- no temp file"; status_write false "no temp file"; exit 1; }
trap 'rm -f "$ATT_LIST"; single_flight_release "$LOCK"' EXIT
att_total=0
scan_attachments() {
  : > "$ATT_LIST"
  [ -d "$SRC/Attachments" ] || return 0
  local _sz _mt _p
  while read -r _sz _mt _p; do
    att_total=$((att_total + 1))
    messages_is_media "$_p" && continue
    printf '%s %s %s\n' "$_sz" "$_mt" "$_p" >> "$ATT_LIST"
  done < <(/usr/bin/find "$SRC/Attachments" -type f -exec /usr/bin/stat -f '%z %Fm %N' {} + 2>/dev/null)
}
scan_attachments

# ── HAS ANYTHING CHANGED ─────────────────────────────────────────────────────
# A checksum of the database's own `size mtime` plus the sorted listing of
# exactly the attachments this copies. It carries the NAMES, for the reason the
# hive fingerprint learned the hard way (PR #40): a rename changes neither the
# count nor the bytes nor the newest mtime, and a listing without names calls
# it "unchanged" for ever.
#
# `%Fm`, NOT `%m`: the nanosecond mtime, because whole seconds are too coarse
# for a single file. The hive fingerprint gets away with `%m` by covering
# hundreds of files; here the database IS the corpus, and two writes of the
# same byte count in the same second are one fingerprint -- which this change's
# own suite reproduced on the first run (two copies a fraction of a second
# apart, the second judged "unchanged", the prune that follows it never
# reaching the older copies). One stat either way, so the wider field is free.
#
# The stamp is `key<TAB>value` DATA and is READ, never sourced -- the rule
# scripts/lib/filing.sh exists to carry (a path with a space in it parsed as an
# env-prefixed COMMAND).
fingerprint() {
  { /usr/bin/stat -f '%z %Fm' "$DB" 2>/dev/null; /usr/bin/sort "$ATT_LIST"; } | /usr/bin/cksum
}
stamp_write() {   # stamp_write <dest dir>
  local fp; fp="$(fingerprint)"
  mkdir -p "$STATE" 2>/dev/null || return 0
  {
    printf 'FINGERPRINT\t%s\n' "$fp"
    printf 'DEST\t%s\n' "$1"
    printf 'DBSIZE\t%s\n' "$(/usr/bin/stat -f%z "$1/chat.db" 2>/dev/null || echo 0)"
    # What the copy holds, for the status file an unchanged run rewrites: the
    # attachments actually copied, which a failed copy makes fewer than listed.
    printf 'COPIED\t%s\n' "${copied:-0}"
  } >"$STAMP.new" 2>/dev/null && mv -f "$STAMP.new" "$STAMP" 2>/dev/null
  return 0
}
# copy_unchanged: true only when the fingerprint still matches AND the copy it
# recorded is still there, still the size it was. Anything missing or different
# answers false, so the cheap path can only ever skip work provably already
# done.
copy_unchanged() {
  [ -f "$STAMP" ] || return 1
  local k v want_fp="" want_dest="" want_size=""
  while IFS="$(printf '\t')" read -r k v; do
    case "$k" in FINGERPRINT) want_fp="$v" ;; DEST) want_dest="$v" ;; DBSIZE) want_size="$v" ;; esac
  done <"$STAMP"
  [ -n "$want_fp" ] && [ -n "$want_dest" ] && [ -f "$want_dest/chat.db" ] || return 1
  [ "$want_size" = "$(/usr/bin/stat -f%z "$want_dest/chat.db" 2>/dev/null || echo 0)" ] || return 1
  [ "$want_fp" = "$(fingerprint)" ]
}

# ── Sweep the leftovers of a run that was killed mid-copy ────────────────────
# run_bounded kills the process GROUP, so there is no surviving writer; this
# run holds the single-flight lock, so no age guard is needed. Hidden names, so
# retention and `pending` never see them either way.
/usr/bin/find "$ROOT" -maxdepth 1 -type d \( -name '.incoming.*' -o -name '.retire.*' \) \
  -exec rm -rf {} + 2>/dev/null || true

DEST=""
if copy_unchanged; then
  DEST="$(/usr/bin/sed -n 's/^DEST\t//p' "$STAMP")"
  say "messages-backup: nothing has changed since the copy in $(basename "$DEST") -- not re-copying"
  STATUS_REASON="unchanged since $(basename "$DEST")"
  # The count the copy recorded; a stamp older than that key has none, and
  # then the listing is the nearest answer.
  STATUS_ITEMS="$(/usr/bin/sed -n 's/^COPIED\t//p' "$STAMP" 2>/dev/null)"
  [ -n "$STATUS_ITEMS" ] || STATUS_ITEMS="$(/usr/bin/grep -c . "$ATT_LIST" 2>/dev/null || true)"
else
  # ── THE COPY, published atomically ─────────────────────────────────────────
  # Everything is built in a hidden staging directory and moved into place in
  # one rename, so the dated directory only ever appears COMPLETE. The hive tar
  # learned the same lesson one file at a time (PR #40, measured: an
  # interrupted tar had destroyed the only good copy of the hive); a directory
  # of hundreds of files needs it at the directory level.
  STAGE="$ROOT/.incoming.$$"
  if ! mkdir -p "$STAGE"; then
    log "messages-backup: FAILED -- cannot create a staging directory in $ROOT"
    status_write false "cannot create a staging directory"
    exit 1
  fi

  db_err="$(mktemp)"
  db_how="backup"
  # `cd` into the staging directory and back the database up under a RELATIVE
  # name: `.backup` takes one dot-command argument and the destination here has
  # spaces, brackets and an ampersand in it ("[05] Media & Chats").
  if ( cd "$STAGE" && /usr/bin/sqlite3 -readonly "$DB" ".backup 'chat.db'" ) 2>"$db_err"; then
    # THE COPY INHERITS journal_mode=wal FROM THE SOURCE, AND THAT MAKES IT
    # UNREADABLE (measured 2026-09-20, on the first real run of this script:
    # the copy landed, 50,126,848 bytes, and every read-only open of it
    # answered "Parse error ... unable to open database file (14)", so this
    # script's own verification reported quick_check='none' and threw the copy
    # away). A read-only connection to a WAL database has to create the `-shm`
    # index beside it and may not, and `.backup` writes the source's journal
    # mode into the copy while writing none of its sidecars.
    #
    # So the archive is converted to rollback journalling, which is what makes
    # it a genuinely standalone file: `sqlite3 -readonly` then answers `ok` and
    # 42,197 rows, and so does anything else that opens it read-only --
    # imessage-exporter included. The conversion CHECKPOINTS the WAL into the
    # database first, so nothing is dropped, and it touches the COPY only. The
    # `-shm` it leaves behind is a shared-memory index and carries no data once
    # the mode is `delete`; the read-only verification below is what proves the
    # result, and it runs whether or not this line worked.
    if ! /usr/bin/sqlite3 "$STAGE/chat.db" 'pragma journal_mode=delete;' >/dev/null 2>>"$db_err"; then
      log "  WARNING: the copy could not be converted to rollback journalling; it may not open read-only"
    fi
    rm -f "$STAGE/chat.db-shm" 2>/dev/null || true
  else
    # THE FALLBACK IS THE TRIPLET, COPIED TOGETHER. A db whose -wal is not
    # beside it is missing every transaction since the last checkpoint, so the
    # three files are one artefact or none of them are.
    db_how="triplet"
    log "  .backup failed ($(head -1 "$db_err" 2>/dev/null)); falling back to copying chat.db with its -wal and -shm"
    ok=1
    /bin/cp -p "$DB" "$STAGE/chat.db" || ok=0
    for _s in -wal -shm; do
      [ -f "$DB$_s" ] || continue
      /bin/cp -p "$DB$_s" "$STAGE/chat.db$_s" || ok=0
    done
    if [ "$ok" -ne 1 ]; then
      log "messages-backup: FAILED -- could not copy the database at all; the previous dated copy is untouched"
      status_write false "could not copy the database"
      rm -f "$db_err"; rm -rf "$STAGE"; exit 1
    fi
  fi
  rm -f "$db_err"

  # JUDGED BY WHAT IS IN IT, not by sqlite3's exit code -- the rule the hive
  # tar's "at least one entry that is not a directory" check established. A
  # 48 MB local file two seconds old costs one read to verify.
  #
  # `-readonly` deliberately: the archive has to be openable the way every
  # later reader will open it, and this exact check is what caught the WAL
  # journal mode the copy inherits (see above). A copy only a read-WRITE
  # connection can open is not an archive.
  _chk="$(/usr/bin/sqlite3 -readonly "$STAGE/chat.db" 'pragma quick_check;' 2>/dev/null | head -1)"
  _msgs="$(/usr/bin/sqlite3 -readonly "$STAGE/chat.db" 'select count(*) from message;' 2>/dev/null)"
  if [ "$_chk" != "ok" ] || [ "${_msgs:-0}" -lt 1 ] 2>/dev/null; then
    log "messages-backup: FAILED -- the copied database does not check out (quick_check='${_chk:-none}', messages=${_msgs:-none}); the previous dated copy is untouched"
    status_write false "the copied database did not verify"
    rm -rf "$STAGE"; exit 1
  fi

  # ── The non-media attachments, keeping their tree ──────────────────────────
  copied=0; att_bytes=0; att_failed=0
  while read -r _sz _mt _p; do
    _rel="${_p#"$SRC/Attachments/"}"
    case "$_rel" in */*) _sub="${_rel%/*}" ;; *) _sub="" ;; esac
    _d="$STAGE/Attachments${_sub:+/$_sub}"
    if mkdir -p "$_d" 2>/dev/null && /bin/cp -p "$_p" "$_d/" 2>/dev/null; then
      copied=$((copied + 1)); att_bytes=$((att_bytes + _sz))
    else
      att_failed=$((att_failed + 1))
    fi
  done < "$ATT_LIST"
  [ "$att_failed" -gt 0 ] && log "  WARNING: $att_failed attachment(s) could not be copied"

  # ── Publish ────────────────────────────────────────────────────────────────
  NEW="$ROOT/$(date '+%Y-%m-%d')"
  RETIRE=""
  if [ -d "$NEW" ]; then
    # A second run on the same day replaces that day's copy. Moved aside first
    # rather than removed, so a failed rename leaves the old one recoverable.
    RETIRE="$ROOT/.retire.$$"
    if ! mv "$NEW" "$RETIRE"; then
      log "messages-backup: FAILED -- could not move today's previous copy aside; nothing was published"
      status_write false "could not publish the copy"
      rm -rf "$STAGE"; exit 1
    fi
  fi
  if ! mv "$STAGE" "$NEW"; then
    log "messages-backup: FAILED -- could not publish the staged copy"
    [ -n "$RETIRE" ] && mv "$RETIRE" "$NEW" 2>/dev/null
    status_write false "could not publish the copy"
    rm -rf "$STAGE"; exit 1
  fi
  [ -n "$RETIRE" ] && rm -rf "$RETIRE"
  DEST="$NEW"
  STATUS_REASON=""
  STATUS_ITEMS="$copied"

  _dbsz="$(/usr/bin/stat -f%z "$NEW/chat.db" 2>/dev/null || echo 0)"
  log "messages-backup: copied chat.db ($((_dbsz / 1048576)) MB, $_msgs messages, $db_how) and $copied of $att_total attachments ($((att_bytes / 1048576)) MB, media excluded) into $(basename "$NEW")"
  stamp_write "$NEW"

  # ── Retention ──────────────────────────────────────────────────────────────
  # By NAME, like messages_newest_backup, for the same reason.
  # shellcheck disable=SC2012
  /bin/ls -1d "$ROOT"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ 2>/dev/null \
    | /usr/bin/sort -r | /usr/bin/tail -n +"$((KEEP + 1))" \
    | while IFS= read -r old; do
        rm -rf "$old" && log "  pruned old copy: $(basename "$old")"
      done
fi

# ── THE READABLE EXPORT ──────────────────────────────────────────────────────
# imessage-exporter reads the COPY, never the live database, for the reason in
# this file's header. It has no "since last run" mode, so the previous run's
# cutoff is kept here and passed as --start-date; --end-date is exclusive and
# is set to TODAY, so the next run's --start-date is the same day and the two
# windows meet exactly -- no gap and no re-export of the same message. Today's
# own messages therefore land in tomorrow's export, which is the price of
# having no overlap.
export_fail_stamp() {   # export_fail_stamp <one-line reason>
  mkdir -p "$STATE" 2>/dev/null || return 0
  printf '%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >"$EXPORT_FAIL.new" 2>/dev/null \
    && mv -f "$EXPORT_FAIL.new" "$EXPORT_FAIL" 2>/dev/null
  return 0
}

export_run() {
  local exporter
  # MESSAGES_EXPORTER is the offline suite's seam and nothing else sets it: a
  # stub first on PATH cannot win, because sc_seed_path puts the Nix profiles
  # and ~/.local/bin (where tools-update installs the real one, upstream's
  # latest release, since 2026-10-26) ahead of the caller's PATH.
  exporter="${MESSAGES_EXPORTER:-$(command -v imessage-exporter 2>/dev/null)}" || exporter=""
  if [ -z "$exporter" ]; then
    say "  export skipped: imessage-exporter is not on PATH (tools-update installs the latest release into ~/.local/bin)"
    return 0
  fi
  [ -n "$DEST" ] && [ -f "$DEST/chat.db" ] || { say "  export skipped: no copied database to read"; return 0; }

  local out="$ROOT/export" today start end last
  today="$(date '+%Y-%m-%d')"
  last=""
  [ -f "$EXPORT_STAMP" ] && last="$(/usr/bin/sed -n 's/^LAST_END\t//p' "$EXPORT_STAMP")"
  if [ -n "$last" ] && [ ! "$last" \< "$today" ]; then
    say "  export: already carried up to $today -- nothing new to add"
    rm -f "$EXPORT_FAIL" 2>/dev/null || true
    return 0
  fi

  # THE WINDOW IS CHUNKED, AND THAT IS NOT A REFINEMENT -- WITHOUT IT THE FIRST
  # EXPORT CAN NEVER FINISH. The switch's entry bounds this whole script at
  # 600 s, and a first export is the WHOLE history with `--copy-method full`:
  # 3.0 GB here, 2.3 GB of it video that ffmpeg re-encodes to MP4. That job
  # does not fit in 600 s, the bound kills it, the cutoff stays where it was
  # by design, and the next switch starts the same impossible job again --
  # for ever, with nothing exported and the log saying only "killed".
  #
  # So each run carries MESSAGES_EXPORT_MAX_DAYS (default 7) forward from where
  # the last one stopped, and a Mac that is behind catches up one switch at a
  # time; the log says how far behind it still is and gives the human the
  # one-liner that finishes it now. The FIRST start comes from the database
  # itself -- the earliest message -- rather than from an arbitrary date, so
  # nothing before it is ever silently skipped.
  #
  # `date` is stored as nanoseconds since 2001-01-01 in modern chat.db and as
  # SECONDS in rows old enough; taking the min of the two units raw would give
  # a date in 2001 and hundreds of empty chunks, so the unit is normalised in
  # the query.
  if [ -n "$last" ]; then
    start="$last"
  else
    start="$(/usr/bin/sqlite3 -readonly "$DEST/chat.db" \
      "select date(min(case when date > 1000000000000 then date/1000000000 else date end) + 978307200, 'unixepoch', 'localtime') from message where date > 0;" 2>/dev/null)"
  fi
  end="$today"
  if [ -n "$start" ]; then
    # /bin/date, the BSD one, as everywhere else in this repo. `sc_seed_path`
    # at the top of this file passes /usr/bin and /bin as EXTRAS, which land
    # after the Nix profile directories, so a bare `date` here is GNU
    # coreutils' and `-j -v` is an invalid option (PR #49 delta review; the
    # same defect `pending` had at its own eight-day cutoff). It fails quietly:
    # `end` would come back empty, the `|| end="$today"` fallback would widen
    # every chunk to the whole remaining history, and the bound would then kill
    # the run -- the chunking undone without a word in the log.
    end="$(/bin/date -j -v+"${MESSAGES_EXPORT_MAX_DAYS:-7}"d -f '%Y-%m-%d' "$start" '+%Y-%m-%d' 2>/dev/null)"
    [ -n "$end" ] || end="$today"
    [ "$end" \< "$today" ] || end="$today"
  fi

  mkdir -p "$out" 2>/dev/null || { log "  export FAILED: cannot create $out"; return 1; }

  # THE CAP SWITCHES BOTH THE FORMAT AND THE ATTACHMENTS, because the bytes are
  # the attachments: an HTML transcript of twelve weeks is a few MB and the
  # copied media is gigabytes. Under the cap the export is the rich one
  # (threads, replies, tapbacks, inline attachments) with `--copy-method full`,
  # which converts HEIC to JPEG and MOV/CAF to MP4 so the pages open anywhere.
  # At or above it the export keeps growing only as text, which is what stops
  # a Drive folder from expanding without limit while still never losing a
  # conversation. `du -sk`, one stat walk of a folder this script owns.
  #
  # SAID PLAINLY, because it partly spends the rationale for the copy's own
  # split (PR #49 review): `full` copies and CONVERTS the media it renders, so
  # the photos and video the dated copy deliberately leaves to the photo
  # pipeline come back into this same Drive folder through the export -- the
  # first real chunk was 44 jpeg and 1 mp4 in 44 MB. That is the deliberate
  # trade: a transcript whose pictures are missing is not a readable archive,
  # and `MESSAGES_EXPORT_CAP_GB` is the whole of what bounds it. Set the cap to
  # 0 for a text-only export that never carries media at all.
  local used_kb=0 cap_kb fmt copy
  used_kb="$(/usr/bin/du -sk "$out" 2>/dev/null | /usr/bin/awk '{print $1}')"
  [ -n "$used_kb" ] || used_kb=0
  cap_kb=$((CAP_GB * 1024 * 1024))
  if [ "$used_kb" -lt "$cap_kb" ]; then fmt=html; copy=full; else fmt=txt; copy=disabled; fi

  # EACH CHUNK GETS ITS OWN DIRECTORY, and without that the SECOND chunk could
  # never run (PR #49 review, reproduced with the built 4.3.0 binary).
  # imessage-exporter's own `validate_path` refuses an export directory that
  # already holds a file of the format being written:
  #     Specified export path <dir> contains existing "html" export data!
  # and exits 1. The first chunk leaves `<chat>.html` and `orphaned.html` at
  # the top of the folder, so every later chunk was refused, the cutoff
  # correctly stayed put, and the next switch retried the identical window --
  # for ever, and SILENTLY, because a switch discards stdout. That is exactly
  # the shape the chunking commit set out to kill, moved one step later.
  #
  # So the folder accumulates `<start>_<end>/` directories and the `du` cap
  # above still measures the parent, which is what it was always about.
  #
  # A CHUNK DIRECTORY THAT ALREADY HOLDS AN EXPORT IS NEVER DELETED (PR #49
  # delta review). The first version called any existing chunk a failed partial
  # "by construction, since the cutoff only advances on success" and cleared it
  # -- true only while the cutoff itself is intact. Lose `export.stamp` (a
  # fresh Mac, a cleared ~/.local/state, a restore) and `start` regresses to
  # the earliest message, so the next run recomputes a window it has already
  # exported and would `rm -rf` a finished chunk on Drive: real transcripts and
  # converted media destroyed to satisfy a validation check, and this fleet's
  # whole rule is that a backup step never deletes what it did not just write.
  # So the directory is cleared only when it holds no transcript at all, and a
  # chunk that already has one is SKIPPED with its cutoff advanced -- which is
  # also how a lost stamp heals itself, one chunk per run, without re-exporting
  # anything.
  local chunk="$out/${start:-beginning}_${end}"
  if [ -d "$chunk" ] && /usr/bin/find "$chunk" -type f \( -name '*.html' -o -name '*.txt' \) -print -quit 2>/dev/null | /usr/bin/grep -q .; then
    mkdir -p "$STATE" 2>/dev/null || true
    printf 'LAST_END\t%s\n' "$end" >"$EXPORT_STAMP.new" 2>/dev/null \
      && mv -f "$EXPORT_STAMP.new" "$EXPORT_STAMP" 2>/dev/null
    rm -f "$EXPORT_FAIL" 2>/dev/null || true
    say "  export: ${start:-the beginning} to $end is already in $(basename "$chunk") -- skipped, cutoff advanced (nothing is ever deleted to re-export it)"
    return 0
  fi
  rm -rf "$chunk" 2>/dev/null || true
  if ! mkdir -p "$chunk" 2>/dev/null; then
    log "  export FAILED: cannot create $chunk"
    export_fail_stamp "cannot create the chunk directory"
    return 0
  fi

  local args=(-f "$fmt" -c "$copy" -p "$DEST/chat.db" -r "$SRC" -o "$chunk" -e "$end" --no-progress)
  [ -n "$start" ] && args+=(-s "$start")

  # `bounded_capture`, not `run_bounded`, because the exporter's output is the
  # diagnosis when it fails and run_bounded discards it. The cost, stated
  # rather than left to be discovered (PR #49 review): bounded_capture kills
  # only the PID, not the process group, so a run that hits
  # MESSAGES_EXPORT_TIMEOUT can leave an `ffmpeg` child still converting into
  # this chunk's directory. On a SWITCH that is covered -- the activation
  # entry's own `run_bounded` kills the whole group -- so the exposure is a
  # hand or weekly run that outlasts its bound, where the orphan writes into a
  # directory this run has already given up on and the next run clears before
  # reusing. Fixing it properly belongs in lib/proc.sh, which `install-apps`
  # and `pending` also call, and is not this change's to make.
  local eout rc=0
  eout="$(mktemp)"
  bounded_capture "${MESSAGES_EXPORT_TIMEOUT:-1800}" 1 "$eout" "$exporter" "${args[@]}" || rc=$?
  if [ "$rc" -eq 0 ]; then
    mkdir -p "$STATE" 2>/dev/null || true
    printf 'LAST_END\t%s\n' "$end" >"$EXPORT_STAMP.new" 2>/dev/null \
      && mv -f "$EXPORT_STAMP.new" "$EXPORT_STAMP" 2>/dev/null
    rm -f "$EXPORT_FAIL" 2>/dev/null || true
    local files behind=""
    files="$(/usr/bin/find "$out" -type f 2>/dev/null | /usr/bin/grep -c . || true)"
    # BOTH VARIABLES, and that is not belt and braces (PR #49 delta review):
    # MESSAGES_EXPORT_MAX_DAYS widens the WINDOW, but the run is still bounded
    # by MESSAGES_EXPORT_TIMEOUT below, which defaults to 1800 s. A
    # whole-history `-c full` export here is about 3 GB with ffmpeg re-encoding
    # every MOV, and that does not fit thirty minutes -- so the one-liner as it
    # first read would have been killed at the bound with the cutoff unchanged
    # and nothing added, which is exactly the trap this catch-up path exists to
    # avoid. Ten hours is headroom for the whole corpus, and a hand run has no
    # switch waiting on it.
    [ "$end" \< "$today" ] && behind=" -- still behind: the next run carries on from $end, or MESSAGES_EXPORT_MAX_DAYS=3650 MESSAGES_EXPORT_TIMEOUT=36000 messages-backup finishes it now"
    # `say`, not `log`: a Mac catching up exports a chunk on EVERY switch until
    # it is current, and a per-switch line for a job that is working as
    # designed is the "silent when clean" contract broken once a week for as
    # long as the catch-up takes. The log has every one of them, and `pending`
    # is what speaks up when something is actually wrong.
    say "  export: $fmt, attachments=$copy, ${start:-the beginning} to $end (exclusive) -- $out now holds $files file(s), $(/usr/bin/du -sh "$out" 2>/dev/null | /usr/bin/awk '{print $1}')$behind"
  elif [ "$rc" -eq 124 ]; then
    log "  export FAILED: imessage-exporter still running after ${MESSAGES_EXPORT_TIMEOUT:-1800} s -- killed; the cutoff is unchanged, so the next run retries the same window (a smaller MESSAGES_EXPORT_MAX_DAYS makes it fit)"
    export_fail_stamp "timed out after ${MESSAGES_EXPORT_TIMEOUT:-1800} s on ${start:-the beginning}..$end"
  else
    log "  export FAILED (exit $rc); the cutoff is unchanged, so the next run retries the same window. First lines:"
    local l
    while IFS= read -r l; do log "    $l"; done < <(head -4 "$eout")
    export_fail_stamp "exit $rc on ${start:-the beginning}..$end"
  fi
  rm -f "$eout"
  return 0
}
export_run

if [ -f "$EXPORT_FAIL" ]; then
  STATUS_REASON="${STATUS_REASON:+$STATUS_REASON; }export failing: $(/usr/bin/cut -f2 "$EXPORT_FAIL" 2>/dev/null | /usr/bin/head -1)"
fi
status_write true "${STATUS_REASON:-}" "${STATUS_ITEMS:-0}" "$DEST"

exit 0
