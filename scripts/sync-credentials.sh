#!/usr/bin/env bash
# Restore the local-only credentials a fresh Mac cannot recreate from
# secrets.env.age, and keep the secrets' copy current.
#
# Usage: sync-credentials [<icloud-dir>]                 restore what this Mac never held
#        sync-credentials --check [<icloud-dir>]         live file, secret and iCloud copy by sha256
#        sync-credentials --capture [<icloud-dir>]       store live files that changed into secrets.env.age
#        sync-credentials --purge-icloud [<icloud-dir>]  move each iCloud copy its secret matches to the Trash
#        sync-credentials --force <name> [<icloud-dir>]  restore <name> again (into an absent path only)
# <icloud-dir>: the RETIRED plain-text folder, $SC_CREDENTIALS_DIR (paths.env;
# flake.nix paths.credentialsDir), read only as a fallback and by --purge-icloud.
#
# No flake output can carry these files, so a rebuilt Mac came up without them (#202).
# The rows are this Mac's own declaration (sc.credentials, rendered to
# /etc/system-config/credential-table and read by
# scripts/lib/credential-files.sh): a credential this Mac is declared not to
# hold never lands on it and is never captured from it. Each is ONE secret, CRED_<NAME>_B64, the base64 of the file's
# exact bytes (2026-10-26). Until then the copy was a plain 0600 file in the
# iCloud Credentials folder, which is only safe with Advanced Data Protection
# on, and the owner keeps it off because icloudpd needs iCloud's web access. So:
#   restore   takes the secret when it is set; only when secrets.env.age holds
#             no such secret does it fall back to the iCloud copy, with ONE
#             warning line naming --capture. While secrets.env.age cannot be
#             read at all, nothing is restored (a stale iCloud copy written
#             now would block the newer secret for good: a live file is never
#             overwritten) and the next run tries again.
#   --capture is owner-run: the live files that differ from their secret go
#             into secrets.env.age through `secrets-edit --set-stdin-lines`,
#             one re-encryption, values on stdin only; then the owner commits
#             the file. Nothing automatic can: the switch's self-sync needs a
#             clean tree, so the weekly resilience-backup runs --check instead
#             and `pending` names the drift.
#   --check   compares the three sides by sha256, never fetches an evicted
#             iCloud file, never decrypts with a key iCloud has not delivered,
#             and prints states only; exit 1 while a credential is missing.
#   --purge-icloud moves an iCloud copy to the Trash only when secrets.env.age
#             is committed AND pushed as it is on disk, and its secret decodes
#             to the same bytes; it names every copy it moves or keeps.
# A live file is never overwritten, and a name is restored at most once per
# host: STATE lists every name this Mac has held, so a credential deleted on
# purpose stays deleted. An evicted iCloud source is requested with a bounded
# wait (CRED_SYNC_WAIT; activation passes 0) and never read. Contents never
# reach output, a log or argv: values move through shell variables, printf
# (a builtin) and pipes, and temporary copies live in a private 0700
# directory that is overwritten and removed on exit.
#
# Callers: home activation (credentialsFromICloud), resilience-backup
# (--check, weekly), pending (--check), erase-readiness (--check), and by hand.

set -uo pipefail
# /usr/bin first: BSD stat, base64, ditto and mktemp semantics. The Nix
# profiles go at the END, for age only (secrets_load), which activation's
# store-only PATH would not otherwise reach.
export PATH="/usr/bin:/bin:/usr/sbin:$PATH:/run/current-system/sw/bin:/nix/var/nix/profiles/system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:$HOME/.nix-profile/bin"

_SELF_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
_LIBDIR="$_SELF_DIR/lib"
# The test suite may have defined cloud_fetch_bytes and a stubbed
# has_local_bytes already; sourcing fs.sh again would replace the stub.
if ! declare -F cloud_fetch_bytes >/dev/null; then
  # shellcheck source=lib/fs.sh
  . "$_LIBDIR/fs.sh"
fi
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/credential-files.sh
. "$_LIBDIR/credential-files.sh"

# The environment wins over paths.env: the suites hand the folder in.
_env_src=${SC_CREDENTIALS_DIR:-}
sc_load_paths
SC_CREDENTIALS_DIR=${_env_src:-${SC_CREDENTIALS_DIR:-}}
unset _env_src
# After paths.env, so its SC_AGE_KEY names the key (AGE_KEY_FILE still wins).
# shellcheck source=lib/secrets.sh
. "$_LIBDIR/secrets.sh"
unset _LIBDIR

# The sibling in the store, else the deployed command.
SECRETS_EDIT="$_SELF_DIR/secrets-edit.sh"
[ -f "$SECRETS_EDIT" ] || SECRETS_EDIT="$(command -v secrets-edit 2>/dev/null || true)"

# CRED_FILES, CRED_DIRS (directories that keep their mode once something
# lives in them) and the TABLEPRO_* names: scripts/lib/credential-files.sh,
# the one table erase-readiness reports from as well.

usage() { echo "usage: sync-credentials [--check|--capture|--purge-icloud|--force <name>] [<icloud-dir>]" >&2; }
MODE=sync FORCE=""
case "${1:-}" in
  --check)        MODE=check;   shift ;;
  --capture)      MODE=capture; shift ;;
  --purge-icloud) MODE=purge;   shift ;;
  --force)   FORCE=${2:-}; [ -n "$FORCE" ] && [ "${FORCE#--}" = "$FORCE" ] || { echo "sync-credentials: --force needs a value" >&2; usage; exit 2; }; shift 2 ;;
  -h|--help) sed -n '5,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  -*)        usage; exit 2 ;;
esac
SRC="${1:-${SC_CREDENTIALS_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/Documents/[90] System/Credentials}}"
WAIT_PER_FILE="${CRED_SYNC_WAIT:-60}"   # seconds to wait for an evicted file
# The age key is iCloud's too: --check never asks for it (pending runs it on
# every switch and must stay network-free), the rest waits as long as for a
# credential.
if [ "$MODE" = check ]; then : "${SECRETS_AGE_KEY_FETCH_TIMEOUT:=0}"
else : "${SECRETS_AGE_KEY_FETCH_TIMEOUT:=$WAIT_PER_FILE}"; fi
STATE="$HOME/.local/state/system-config/credentials/held"
missing=0

# No table, or one the reader refuses: nothing is restored, captured or
# purged, and --check says so in a state of its own, which erase-readiness
# reads as "cannot verify" and pending shows as an item. It is never "nothing
# declared": an empty table is rendered too.
if [ "$CRED_TABLE_STATE" != ok ]; then
  echo "sync-credentials: $CRED_TABLE_WHY -- nothing done (nix-switch renders the table)" >&2
  [ "$MODE" = check ] && echo "  undeclared  $CRED_TABLE_WHY"
  exit 1
fi
# The rows this Mac holds; one it only knows the name of (held=0) is the
# snapshot deny list's business, never restored, checked or captured here.
ROWS=()
for row in ${CRED_FILES[@]+"${CRED_FILES[@]}"}; do
  cred_held "$row" && ROWS+=("$row")
done
TABLEPRO_ON=$CRED_TABLEPRO
TP_SECRET="$(cred_secret_name "$TABLEPRO_ZIP")"
TP_PREV_SECRET="$(cred_secret_name "$TABLEPRO_PREV")"

# STATE is one name per line, DATA: read with grep, never sourced.
held()      { [ -f "$STATE" ] && grep -qxF "$1" "$STATE" 2>/dev/null; }
mark_held() { held "$1" || ( umask 077; mkdir -p "$(dirname "$STATE")" && printf '%s\n' "$1" >> "$STATE" ); }
unhold()    { [ -f "$STATE" ] || return 0; { grep -vxF "$1" "$STATE" || true; } > "$STATE.tmp" && mv -f "$STATE.tmp" "$STATE"; }
join_names() { local IFS=,; printf '%s' "$*" | sed 's/,/, /g'; }

# ── Secrets ─────────────────────────────────────────────────────────────────
# Read once, lazily: a switch on a Mac that holds every credential already
# decrypts nothing. The CRED_* values are assigned, never exported
# (lib/secrets.sh _secrets_unexported).
SECRETS_RC=-1
secrets_ready() {
  if [ "$SECRETS_RC" -eq -1 ]; then
    secrets_load 2>/dev/null
    SECRETS_RC=$?
  fi
  [ "$SECRETS_RC" -eq 0 ]
}
secret_set() { [ -n "${!1-}" ]; }

sha256_stdin() {
  if [ -x /sbin/sha256 ]; then /sbin/sha256 -q; else /usr/bin/shasum -a 256 | awk '{print $1}'; fi
}
file_sha()   { sha256_stdin < "$1"; }
# secret_sha <secret>: the sha256 of the bytes it decodes to; non-zero when it
# is not base64. printf is a builtin, so the value is never an argument.
secret_sha() { printf '%s' "${!1}" | base64 --decode 2>/dev/null | sha256_stdin; }
b64_file()   { base64 < "$1" | tr -d '\n'; }

# A private directory for the few things that must be a file (a zip for
# unzip, a zip from ditto), created on first use, overwritten and removed on
# every exit.
PRIV=""
ensure_priv() {
  [ -n "$PRIV" ] && return 0
  PRIV="$( umask 077; mktemp -d "${TMPDIR:-/tmp}/sync-credentials.XXXXXX" 2>/dev/null )" || { PRIV=""; return 1; }
}
cleanup() {
  [ -n "$PRIV" ] && [ -d "$PRIV" ] || return 0
  find "$PRIV" -type f -exec /bin/rm -P {} + 2>/dev/null
  rm -rf "$PRIV"
}
trap cleanup EXIT

# decode_to <secret> <file>: the secret's bytes into a new private file.
decode_to() {
  ( umask 077; printf '%s' "${!1}" | base64 --decode > "$2" 2>/dev/null ) && [ -s "$2" ]
}

# put <from> <to> <mode>: copy through a private temp file in the destination's
# own directory and rename into place, so a reader never sees a half-written
# credential. The mtime follows the source.
put() {
  local from=$1 to=$2 mode=$3 dir tmp
  dir=$(dirname "$to")
  tmp=$( umask 077; mktemp "$dir/.$(basename "$to").XXXXXX" 2>/dev/null ) || return 1
  if cp "$from" "$tmp" 2>/dev/null && chmod "$mode" "$tmp" && touch -r "$from" "$tmp" 2>/dev/null \
     && mv -f "$tmp" "$to" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# put_secret <secret> <to> <mode>: the same, from the secret's decoded bytes.
put_secret() {
  local name=$1 to=$2 mode=$3 dir tmp
  dir=$(dirname "$to")
  tmp=$( umask 077; mktemp "$dir/.$(basename "$to").XXXXXX" 2>/dev/null ) || return 1
  if printf '%s' "${!name}" | base64 --decode > "$tmp" 2>/dev/null && [ -s "$tmp" ] \
     && chmod "$mode" "$tmp" && mv -f "$tmp" "$to" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# fetch <src> <what>: 0 once the source has local bytes; never reads a stub.
fetch() {
  cloud_fetch_bytes "$1" "$WAIT_PER_FILE" >/dev/null 2>&1 && return 0
  echo "  WARNING: $(basename "$1") is still iCloud-evicted (requested, waited ${WAIT_PER_FILE}s) -- $2 not restored yet (re-run: sync-credentials)"
  missing=$((missing + 1)); return 1
}

# ── Restore ─────────────────────────────────────────────────────────────────
FELL_BACK=()   # restored from the iCloud copy: no secret holds them yet
DEFERRED=()    # not restored: secrets.env.age could not be read

restore_file() {   # restore_file <name> <dest-rel> <mode>
  local name=$1 rel=$2 mode=$3 src="$SRC/$1" live="$HOME/$2" sname
  sname="$(cred_secret_name "$name")"
  if [ -e "$live" ] || [ -L "$live" ]; then mark_held "$name"; return 0; fi
  held "$name" && return 0                # deleted on purpose: --force brings it back
  case "$rel" in */*) if [ -L "$(dirname "$live")" ]; then
    echo "  WARNING: ~/$(dirname "$rel") is a symlink -- ~/$rel not written through it"; return 0; fi ;; esac
  if ! secrets_ready; then DEFERRED+=("$name"); return 0; fi
  if secret_set "$sname"; then
    case "$rel" in */*) ( umask 077; mkdir -p "$(dirname "$live")" ) ;; esac
    if put_secret "$sname" "$live" "$mode"; then
      mark_held "$name"
      echo "  Restored ~/$rel from secrets.env.age"
      case "$name" in *vault-token) echo "    a restored vault token may have expired: if vault answers permission denied, run: vault login" ;; esac
    else
      echo "  WARNING: could not write ~/$rel from $sname (not valid base64, or the write failed)"; missing=$((missing + 1))
    fi
    return 0
  fi
  [ -f "$src" ] || return 0               # in neither: --check and pending say so
  # shellcheck disable=SC2088  # the tilde is display text, not a path
  fetch "$src" "~/$rel" || return 0
  case "$rel" in */*) ( umask 077; mkdir -p "$(dirname "$live")" ) ;; esac
  if put "$src" "$live" "$mode"; then
    mark_held "$name"; FELL_BACK+=("$name")
    echo "  Restored ~/$rel from the iCloud plain-text copy"
    case "$name" in *vault-token) echo "    a restored vault token may have expired: if vault answers permission denied, run: vault login" ;; esac
  else
    echo "  WARNING: could not write ~/$rel"; missing=$((missing + 1))
  fi
}

restore_tablepro() {
  local zsrc="$SRC/$TABLEPRO_ZIP" dest="$HOME/$TABLEPRO_DEST" zip from stage entries stage_root
  if [ -f "$dest/$TABLEPRO_MARKER" ]; then mark_held "$TABLEPRO_NAME"; return 0; fi
  held "$TABLEPRO_NAME" && return 0
  if ! secrets_ready; then DEFERRED+=("$TABLEPRO_NAME"); return 0; fi
  secret_set "$TP_SECRET" || [ -f "$zsrc" ] || return 0
  if ! command -v unzip >/dev/null 2>&1; then
    echo "  WARNING: unzip is not available -- TablePro connections not restored"; missing=$((missing + 1)); return 0
  fi
  if secret_set "$TP_SECRET"; then
    if ! ensure_priv || ! decode_to "$TP_SECRET" "$PRIV/tablepro.zip"; then
      echo "  WARNING: could not decode $TP_SECRET -- TablePro connections not restored"; missing=$((missing + 1)); return 0
    fi
    zip="$PRIV/tablepro.zip"; from="secrets.env.age"
  else
    fetch "$zsrc" "TablePro's connections" || return 0
    zip="$zsrc"; from="the iCloud plain-text copy"
  fi
  mkdir -p "$(dirname "$dest")"
  stage=$( umask 077; mktemp -d "$(dirname "$dest")/.tablepro-restore.XXXXXX" ) || { echo "  WARNING: no staging directory for TablePro"; missing=$((missing + 1)); return 0; }
  # Staged first, so a damaged zip never leaves a half-filled support folder;
  # -x drops the resource-fork litter Finder zips carry.
  if ! ( umask 077; unzip -q -o "$zip" -x '__MACOSX/*' '*/.DS_Store' -d "$stage" ) >/dev/null 2>&1; then
    rm -rf "$stage"; echo "  WARNING: could not unpack the TablePro zip from $from -- TablePro connections not restored"
    missing=$((missing + 1)); return 0
  fi
  # A zip of the folder holds one top-level TablePro/ (what --capture writes);
  # one made from inside it holds the contents. Either way the contents land.
  entries=$(find "$stage" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
  if [ "$entries" = 1 ] && [ -d "$stage/TablePro" ]; then stage_root="$stage/TablePro"; else stage_root="$stage"; fi
  if [ ! -d "$dest" ]; then
    mv "$stage_root" "$dest" 2>/dev/null || { rm -rf "$stage"; echo "  WARNING: could not place TablePro support"; missing=$((missing + 1)); return 0; }
    rm -rf "$stage"
  else
    # The folder exists but holds no connections: fill it, replacing nothing.
    ( cd "$stage_root" && find . -type f ) | while IFS= read -r f; do
      [ -e "$dest/$f" ] && continue
      mkdir -p "$dest/$(dirname "$f")" && cp -p "$stage_root/$f" "$dest/$f"
    done
    rm -rf "$stage"
  fi
  if [ -f "$dest/$TABLEPRO_MARKER" ]; then
    mark_held "$TABLEPRO_NAME"; echo "  Restored TablePro connections from $from"
    [ "$from" = "secrets.env.age" ] || FELL_BACK+=("$TABLEPRO_NAME")
  else echo "  WARNING: the TablePro zip from $from held no $TABLEPRO_MARKER -- TablePro connections not restored"; missing=$((missing + 1)); fi
}

# secrets_pushed: 0 when secrets.env.age as it is on this disk is the blob
# its branch's upstream holds -- committed AND pushed, as far as this clone
# knows (no fetch: --check stays offline). Until then the iCloud copies are
# the only copies of a credential off this Mac, so nothing offers or does a
# purge (PR #230 review, H2). PUSH_WHY says why not; cached.
PUSHED=-1 PUSH_WHY=""
secrets_pushed() {
  local dir rel here up
  if [ "$PUSHED" -eq -1 ]; then
    PUSHED=1
    dir="$(dirname "$SECRETS_ENC")"
    rel="$(git -C "$dir" ls-files --full-name -- "$(basename "$SECRETS_ENC")" 2>/dev/null)"
    if [ -z "$rel" ]; then
      PUSH_WHY="secrets.env.age is not a file git tracks in $dir"
    elif ! up="$(git -C "$dir" rev-parse --verify -q "@{u}:$rel" 2>/dev/null)" || [ -z "$up" ]; then
      PUSH_WHY="the branch in $dir has no upstream holding secrets.env.age"
    elif ! here="$(git -C "$dir" hash-object -- "$SECRETS_ENC" 2>/dev/null)" || [ "$here" != "$up" ]; then
      PUSH_WHY="secrets.env.age is not committed and pushed as it is now (git add secrets.env.age && git commit && git push)"
    else
      PUSHED=0
    fi
  fi
  [ "$PUSHED" -eq 0 ]
}

# ── Check ───────────────────────────────────────────────────────────────────
# One line per finding, `  <state>  <name>...`; `pending` and erase-readiness
# read the first two words. In sync and silent: nothing. The states:
#   missing     no live file; the reason in brackets says what restores it
#   removed     deleted after this Mac held it (not missing)
#   uncaptured  live, and secrets.env.age holds no copy
#   differs     live, and its secret decodes to other bytes
#   plaintext   an iCloud plain-text copy is still there; the line says whether
#               its secret matches (and secrets.env.age is pushed: --purge-icloud moves it to the Trash) or not
#   unknown     secrets.env.age could not be read; the secret side is unknown
# iCloud bytes are read only when already local, and never fetched.

# sec_state <secret>: set, unset, or unknown (secrets.env.age not readable)
sec_state() {
  if [ "$SECRETS_RC" -ne 0 ]; then echo unknown
  elif secret_set "$1"; then echo set
  else echo unset; fi
}

# check_plaintext <icloud-name> <secret> [<secret> ...]: the iCloud copy's line
check_plaintext() {
  local name=$1 f="$SRC/$1" s st any="unset" ic; shift
  [ -f "$f" ] || return 0
  for s in "$@"; do
    st="$(sec_state "$s")"
    [ "$st" = set ] && any="set"
    [ "$st" = unknown ] && any="unknown"
  done
  case "$any" in
    unknown) echo "  plaintext $name: an iCloud copy exists (not compared: secrets.env.age is not readable here)"; return 0 ;;
    unset)   echo "  plaintext $name: the iCloud copy is not in secrets.env.age yet (sync-credentials --capture first)"; return 0 ;;
  esac
  if ! has_local_bytes "$f"; then
    echo "  plaintext $name: the iCloud copy is evicted, not compared (sync-credentials --purge-icloud fetches and compares it once secrets.env.age is pushed)"
    return 0
  fi
  ic="$(file_sha "$f")"
  for s in "$@"; do
    secret_set "$s" || continue
    if [ "$(secret_sha "$s")" = "$ic" ]; then
      if secrets_pushed; then
        echo "  plaintext $name: the iCloud copy matches $s, and secrets.env.age is pushed (sync-credentials --purge-icloud moves it to the Trash)"
      else
        echo "  plaintext $name: the iCloud copy matches $s, but it stays: $PUSH_WHY"
      fi
      return 0
    fi
  done
  echo "  plaintext $name: the iCloud copy differs from secrets.env.age (a purge keeps it; compare, then delete it by hand once the secret is the copy to keep)"
}

check_file() {   # check_file <name> <dest-rel>
  local name=$1 rel=$2 live="$HOME/$2" sname st
  sname="$(cred_secret_name "$name")"
  st="$(sec_state "$sname")"
  if [ ! -e "$live" ] && [ ! -L "$live" ]; then
    if held "$name"; then echo "  removed  $name (~/$rel deleted after this Mac held it; sync-credentials --force $name restores it)"
    else
      missing=$((missing + 1))
      case "$st" in
        set)     echo "  missing  $name -> ~/$rel (in secrets.env.age: run sync-credentials)" ;;
        unknown) echo "  missing  $name -> ~/$rel (secrets.env.age is not readable here: secrets-doctor, then sync-credentials)" ;;
        *) if [ -f "$SRC/$name" ]; then echo "  missing  $name -> ~/$rel (in iCloud only: run sync-credentials, then sync-credentials --capture)"
           else echo "  missing  $name -> ~/$rel (in neither secrets.env.age nor iCloud: recreate it, then sync-credentials --capture)"; fi ;;
      esac
    fi
  elif [ -f "$live" ] && [ ! -L "$live" ]; then
    case "$st" in
      unset) echo "  uncaptured $name: ~/$rel is not in secrets.env.age (sync-credentials --capture, then commit secrets.env.age)" ;;
      set) if [ "$(file_sha "$live")" != "$(secret_sha "$sname")" ]; then
             echo "  differs  $name: ~/$rel differs from secrets.env.age (sync-credentials --capture stores the live one; to take the secret's: mv ~/$rel ~/$rel.old && sync-credentials --force $name)"
           fi ;;
    esac
  fi
  check_plaintext "$name" "$sname"
}

# tp_connections <zip>: connections.json from a stored zip, whichever layout.
tp_connections() {
  unzip -p "$1" "TablePro/$TABLEPRO_MARKER" 2>/dev/null || unzip -p "$1" "$TABLEPRO_MARKER" 2>/dev/null
}

# tp_differs: 0 when the live connections.json differs from the stored zip's.
tp_differs() {
  local marker="$HOME/$TABLEPRO_DEST/$TABLEPRO_MARKER"
  ensure_priv && decode_to "$TP_SECRET" "$PRIV/tp-check.zip" || return 0
  ! tp_connections "$PRIV/tp-check.zip" | cmp -s - "$marker"
}

check_tablepro() {
  local marker="$HOME/$TABLEPRO_DEST/$TABLEPRO_MARKER" st
  st="$(sec_state "$TP_SECRET")"
  if [ ! -f "$marker" ]; then
    if held "$TABLEPRO_NAME"; then echo "  removed  $TABLEPRO_NAME (TablePro's connections deleted after this Mac held them; sync-credentials --force $TABLEPRO_NAME restores them)"
    else
      missing=$((missing + 1))
      case "$st" in
        set)     echo "  missing  $TABLEPRO_NAME -> TablePro connections (in secrets.env.age: run sync-credentials)" ;;
        unknown) echo "  missing  $TABLEPRO_NAME -> TablePro connections (secrets.env.age is not readable here: secrets-doctor, then sync-credentials)" ;;
        *) if [ -f "$SRC/$TABLEPRO_ZIP" ]; then echo "  missing  $TABLEPRO_NAME -> TablePro connections (in iCloud only: run sync-credentials, then sync-credentials --capture)"
           else echo "  missing  $TABLEPRO_NAME -> TablePro connections (in neither secrets.env.age nor iCloud: add them in TablePro, then sync-credentials --capture)"; fi ;;
      esac
    fi
  else
    case "$st" in
      unset) echo "  uncaptured $TABLEPRO_NAME: TablePro's connections are not in secrets.env.age (sync-credentials --capture, then commit secrets.env.age)" ;;
      set) tp_differs && echo "  differs  $TABLEPRO_NAME: TablePro's connections differ from secrets.env.age (sync-credentials --capture stores them)" ;;
    esac
  fi
  check_plaintext "$TABLEPRO_ZIP" "$TP_SECRET"
  check_plaintext "$TABLEPRO_PREV" "$TP_PREV_SECRET" "$TP_SECRET"
}

check_all() {
  local row name rel
  secrets_ready || echo "  unknown  secrets.env.age is not readable here (rc=$SECRETS_RC): the secret side is not compared (secrets-doctor names why)"
  for row in ${ROWS[@]+"${ROWS[@]}"}; do
    IFS='|' read -r name rel _ _ <<<"$row"
    check_file "$name" "$rel"
  done
  [ "$TABLEPRO_ON" -eq 0 ] || check_tablepro
  [ "$missing" -eq 0 ] && echo "  every local-only credential is in place"
  [ "$missing" -eq 0 ]
}

# ── Capture ─────────────────────────────────────────────────────────────────
# The live files whose bytes differ from their secret (or have none), queued
# as KEY=VALUE for ONE secrets-edit run. Values stay in these arrays and
# reach secrets-edit on stdin.
CAP_KEYS=() CAP_VALUES=() CAP_LABELS=()
queue() { CAP_KEYS+=("$1"); CAP_VALUES+=("$2"); }

capture_file() {   # capture_file <name> <dest-rel>
  local name=$1 live="$HOME/$2" sname
  { [ -f "$live" ] && [ ! -L "$live" ]; } || return 0   # a vanished live file never deletes the secret
  sname="$(cred_secret_name "$name")"
  if secret_set "$sname" && [ "$(file_sha "$live")" = "$(secret_sha "$sname")" ]; then return 0; fi
  queue "$sname" "$(b64_file "$live")"
  CAP_LABELS+=("$name")
}

# --keepParent gives the top-level TablePro/ the restore expects, and no
# resource-fork litter. Captured when connections.json differs from the
# stored zip's (the rest of the folder -- query history, WAL files -- changes
# on every use and is not what a restore needs to be current). The value it
# replaces becomes the PREV secret: a fresh TablePro that wrote its own empty
# connections.json before the restore could otherwise replace the only copy
# of the real ones.
capture_tablepro() {
  local dir="$HOME/$TABLEPRO_DEST"
  { [ -f "$dir/$TABLEPRO_MARKER" ] && [ ! -L "$dir" ]; } || return 0
  if secret_set "$TP_SECRET" && ! tp_differs; then return 0; fi
  if ! ensure_priv || ! ditto -c -k --norsrc --noextattr --noacl --keepParent "$dir" "$PRIV/capture.zip" 2>/dev/null; then
    echo "  WARNING: could not zip TablePro's support folder -- not captured"; missing=$((missing + 1)); return 0
  fi
  queue "$TP_SECRET" "$(b64_file "$PRIV/capture.zip")"
  secret_set "$TP_SECRET" && queue "$TP_PREV_SECRET" "${!TP_SECRET}"
  CAP_LABELS+=("$TABLEPRO_NAME")
}

emit_updates() {
  local i
  for i in "${!CAP_KEYS[@]}"; do printf '%s=%s\n' "${CAP_KEYS[$i]}" "${CAP_VALUES[$i]}"; done
}

capture_all() {
  local row name rel out rc
  if ! secrets_ready; then
    echo "sync-credentials: secrets.env.age is not readable here (rc=$SECRETS_RC) -- nothing captured (secrets-doctor names why)" >&2
    return 1
  fi
  for row in ${ROWS[@]+"${ROWS[@]}"}; do
    IFS='|' read -r name rel _ _ <<<"$row"
    capture_file "$name" "$rel"
  done
  [ "$TABLEPRO_ON" -eq 0 ] || capture_tablepro
  if [ "${#CAP_KEYS[@]}" -eq 0 ]; then
    echo "  nothing to capture: secrets.env.age already holds every live credential"
    return $(( missing > 0 ))
  fi
  if [ -z "$SECRETS_EDIT" ]; then
    echo "sync-credentials: secrets-edit not found -- nothing captured" >&2; return 1
  fi
  out="$(emit_updates | bash "$SECRETS_EDIT" --set-stdin-lines 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '%s\n' "$out" | sed 's/^/  secrets-edit: /' >&2
    echo "sync-credentials: secrets-edit failed (rc=$rc) -- nothing captured" >&2
    return 1
  fi
  echo "  Captured into secrets.env.age: $(join_names "${CAP_LABELS[@]}")"
  echo "  Commit and push it, or an erase loses it: cd $(dirname "$SECRETS_ENC") && git add secrets.env.age && git commit -m 'secrets: capture credentials' && git push"
  return $(( missing > 0 ))
}

# ── Purge the iCloud plain-text copies ──────────────────────────────────────
purged=0 kept=0
# purge_one <icloud-name> <secret> [<secret> ...]: move it to the Trash only when one of
# the secrets decodes to exactly its bytes.
TRASH="$HOME/.Trash"
purge_one() {
  local name=$1 f="$SRC/$1" s ic dest any=0; shift
  [ -f "$f" ] || return 0
  for s in "$@"; do secret_set "$s" && any=1; done
  if [ "$any" -eq 0 ]; then
    echo "  kept     $name: no secret holds it yet (sync-credentials --capture first)"; kept=$((kept + 1)); return 0
  fi
  if ! cloud_fetch_bytes "$f" "$WAIT_PER_FILE" >/dev/null 2>&1; then
    echo "  kept     $name: still evicted in iCloud, so not compared (re-run once it has downloaded)"; kept=$((kept + 1)); return 0
  fi
  ic="$(file_sha "$f")"
  for s in "$@"; do
    secret_set "$s" || continue
    if [ -n "$ic" ] && [ "$(secret_sha "$s")" = "$ic" ]; then
      # To the Trash, not rm: out of iCloud, still recoverable here until the
      # Trash is emptied. (iCloud keeps its own Recently Deleted copy for 30
      # days; empty that too to be done with it.)
      dest="$TRASH/$name.purged-$(date +%Y%m%d-%H%M%S)"
      if ( umask 077; mkdir -p "$TRASH" ) && mv "$f" "$dest" 2>/dev/null; then
        echo "  moved    $name from iCloud to the Trash (byte-identical to $s): $dest"; purged=$((purged + 1))
      else echo "  kept     $name: could not move it to the Trash"; kept=$((kept + 1)); fi
      return 0
    fi
  done
  echo "  kept     $name: differs from its secret (sync-credentials --check compares; delete it by hand once the secret is the copy to keep)"
  kept=$((kept + 1))
}

purge_all() {
  local row name
  if ! secrets_ready; then
    echo "sync-credentials: secrets.env.age is not readable here (rc=$SECRETS_RC) -- nothing moved (secrets-doctor names why)" >&2
    return 1
  fi
  [ -d "$SRC" ] || { echo "  no iCloud Credentials folder at $SRC -- nothing to purge"; return 0; }
  if ! secrets_pushed; then
    echo "sync-credentials: not purging: $PUSH_WHY. Until it is pushed, the iCloud copies are the only copies of these credentials off this Mac." >&2
    return 1
  fi
  for row in ${ROWS[@]+"${ROWS[@]}"}; do
    IFS='|' read -r name _ _ _ <<<"$row"
    purge_one "$name" "$(cred_secret_name "$name")"
  done
  if [ "$TABLEPRO_ON" -eq 1 ]; then
    purge_one "$TABLEPRO_ZIP" "$TP_SECRET"
    purge_one "$TABLEPRO_PREV" "$TP_PREV_SECRET" "$TP_SECRET"
  fi
  echo "  purge: $purged moved to the Trash, $kept kept"
}

# ── Force ───────────────────────────────────────────────────────────────────
# force_one: forget that this Mac held <name>, then restore it like any other
# absent credential. A present destination is still never overwritten.
force_one() {
  local row name rel mode
  if ! secrets_ready; then
    echo "sync-credentials: secrets.env.age is not readable here (rc=$SECRETS_RC) -- run secrets-doctor first" >&2; return 1
  fi
  if [ "$FORCE" = "$TABLEPRO_NAME" ]; then
    [ "$TABLEPRO_ON" -eq 1 ] || { echo "sync-credentials: $FORCE is not a credential this Mac holds (sc.credentials)" >&2; return 2; }
    if [ -f "$HOME/$TABLEPRO_DEST/$TABLEPRO_MARKER" ]; then
      echo "  TablePro already has connections -- move ~/$TABLEPRO_DEST aside first to restore the stored copy"; return 1
    fi
    secret_set "$TP_SECRET" || [ -f "$SRC/$TABLEPRO_ZIP" ] \
      || { echo "  $TABLEPRO_NAME is not in secrets.env.age or in $SRC -- nothing to restore"; return 1; }
    unhold "$TABLEPRO_NAME"; restore_tablepro; return 0
  fi
  for row in ${CRED_FILES[@]+"${CRED_FILES[@]}"}; do
    IFS='|' read -r name rel mode _ <<<"$row"
    [ "$name" = "$FORCE" ] || continue
    cred_held "$row" || { echo "sync-credentials: $FORCE is not a credential this Mac holds (sc.credentials)" >&2; return 2; }
    if [ -e "$HOME/$rel" ] || [ -L "$HOME/$rel" ]; then
      echo "  ~/$rel exists -- remove it first to restore the stored copy (a live credential is never overwritten)"; return 1
    fi
    secret_set "$(cred_secret_name "$name")" || [ -f "$SRC/$name" ] \
      || { echo "  $name is not in secrets.env.age or in $SRC -- nothing to restore"; return 1; }
    unhold "$name"; restore_file "$name" "$rel" "$mode"; return 0
  done
  echo "sync-credentials: no credential named '$FORCE'" >&2; return 2
}

restore_notes() {
  [ "${#FELL_BACK[@]}" -eq 0 ] || \
    echo "  WARNING: restored $(join_names "${FELL_BACK[@]}") from the iCloud plain-text copy: secrets.env.age has no CRED_*_B64 for them yet -- run sync-credentials --capture, commit secrets.env.age, then sync-credentials --purge-icloud"
  [ "${#DEFERRED[@]}" -eq 0 ] || \
    echo "  sync-credentials: secrets.env.age is not readable here yet (rc=$SECRETS_RC) -- $(join_names "${DEFERRED[@]}") not restored; the next switch, or sync-credentials, tries again"
  return 0
}

if [ -z "$FORCE" ] && [ "${#ROWS[@]}" -eq 0 ] && [ "$TABLEPRO_ON" -eq 0 ]; then
  [ "$MODE" = check ] && echo "  this Mac holds no local-only credentials (sc.credentials)"
  exit 0
fi

case "$MODE" in
  check)   check_all;   exit $? ;;
  capture) capture_all; exit $? ;;
  purge)   purge_all;   exit $? ;;
esac

if [ -n "$FORCE" ]; then
  force_one; rc=$?
  restore_notes
  [ "$rc" -eq 0 ] || exit "$rc"
  exit $(( missing > 0 ))
fi
for row in ${ROWS[@]+"${ROWS[@]}"}; do
  IFS='|' read -r name rel mode _ <<<"$row"
  restore_file "$name" "$rel" "$mode"
done
[ "$TABLEPRO_ON" -eq 0 ] || restore_tablepro
restore_notes
# ssh-style directories keep their mode every run; a restore from anywhere else
# can leave a looser one.
for row in ${CRED_DIRS[@]+"${CRED_DIRS[@]}"}; do
  IFS='|' read -r rel mode <<<"$row"
  [ -d "$HOME/$rel" ] && [ ! -L "$HOME/$rel" ] && chmod "$mode" "$HOME/$rel" 2>/dev/null
done
exit 0
