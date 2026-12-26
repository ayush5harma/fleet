#!/usr/bin/env bash
# Shared helpers for reading secrets.env.age.
# Source via:  . "$(dirname "$0")/lib/secrets.sh"
#
# Convention:
#   secrets.env.age — age-encrypted, lives next to flake.nix. The repo's
#                     working copy is the checkout (SC_SYSTEM_REPO) on BOTH hosts
#                     (canonical remote: the private GitHub repo, 2026-08-22).
#                     The retired cloud copies (<cloud>/Configuration/
#                     system-config) stopped being probed on 2026-09-19: a
#                     stale copy there would decrypt last month's secrets.
#   age-key.txt     — age identity key, ALWAYS in iCloud (synced, outside the
#                     repo, NEVER in git). Deliberate: the key lives in a
#                     DIFFERENT service (iCloud) from the ciphertext (local
#                     clone + GitHub) — that separation is the second security
#                     boundary. Do not commit it anywhere.
#                     It moved from the iCloud ROOT into the numbered tree's
#                     machine-owned area, Documents/[90] System, on 2026-09-19
#                     (iCloud Drive's root is what an iPhone's Files app
#                     shows, so the numbered tree has to be the first thing
#                     there). Resolution below is new path, then the RETIRED
#                     root path as a transition fallback: the owner's layout migration
#                     performs the move at each Mac's own switch, and until
#                     that switch has run — and for anything still holding the
#                     old path — the key must keep resolving.

# These are intentionally not `readonly` so callers can override via env.
_sec_root_given="${ICLOUD_ROOT:-}"
: "${ICLOUD_ROOT:=$HOME/Library/Mobile Documents/com~apple~CloudDocs}"
# SC_AGE_KEY from the environment or paths.env, then the default place, then
# the retired root one. Only a file that EXISTS wins a probe; with none present
# the declared path is named, so an error message and secrets-init point at
# where the key belongs rather than at the retired spot. paths.env is read here
# because most callers source this before loading it: with a `cloud.system` of
# the owner's own, restore-secrets looked at the default place alone, reported
# the key missing and skipped every restore with exit 0 (review, 2026-12-26).
# A caller that names an iCloud root of its own means that one, so paths.env
# is not asked then.
if [ -z "${AGE_KEY_FILE:-}" ]; then
  _sec_key="${SC_AGE_KEY:-}"
  if [ -z "$_sec_key" ] && [ -z "$_sec_root_given" ] && [ -r "${SC_PATHS_ENV:-/etc/system-config/paths.env}" ]; then
    _sec_key="$(sed -n "s/^SC_AGE_KEY='\(.*\)'\$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" | head -1)"
  fi
  for _sec_k in "$_sec_key" \
                "$ICLOUD_ROOT/Documents/[90] System/age-key.txt" \
                "$ICLOUD_ROOT/age-key.txt"; do
    if [ -n "$_sec_k" ] && [ -f "$_sec_k" ]; then AGE_KEY_FILE="$_sec_k"; break; fi
  done
  : "${AGE_KEY_FILE:=${_sec_key:-$ICLOUD_ROOT/Documents/[90] System/age-key.txt}}"
  unset _sec_k _sec_key
fi
unset _sec_root_given
# The clone is the one place it lives; before the clone exists (a fresh Mac)
# error messages still name where it should be. The clone is where paths.env
# declares it (SC_SYSTEM_REPO, the owner file's repoDir), read here because
# most callers source this before loading paths.env: a flake made from
# template/starter/ is cloned elsewhere, and the fixed path sent its
# restore-secrets to a directory that does not exist (2026-12-04).
if [ -z "${SECRETS_ENC:-}" ]; then
  _sec_repo="${SC_SYSTEM_REPO:-}"
  if [ -z "$_sec_repo" ] && [ -r "${SC_PATHS_ENV:-/etc/system-config/paths.env}" ]; then
    _sec_repo="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'\$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" | head -1)"
  fi
  if [ -z "$_sec_repo" ]; then
    # Sourced from a checkout (not the read-only store copy): two levels up holds flake.nix.
    _sec_repo="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/../.." 2>/dev/null && pwd)" || _sec_repo=""
    case "$_sec_repo" in /nix/store/*) _sec_repo="" ;; esac
    [ -f "$_sec_repo/flake.nix" ] || _sec_repo=""
  fi
  SECRETS_ENC="${_sec_repo:-(SC_SYSTEM_REPO is not set)}/secrets.env.age"
  unset _sec_repo
fi

# Print a one-line status to stderr and return non-zero if either file is missing.
# Callers decide whether that's fatal or a soft warning.
secrets_check_files() {
  if [ ! -f "$AGE_KEY_FILE" ]; then
    printf 'secrets: age key missing at %s\n' "$AGE_KEY_FILE" >&2
    return 1
  fi
  if [ ! -f "$SECRETS_ENC" ]; then
    printf 'secrets: encrypted file missing at %s\n' "$SECRETS_ENC" >&2
    return 2
  fi
  return 0
}

# Source secrets into the calling shell. Variables are exported.
# Returns 0 on success, non-zero if files missing or decryption failed.
#
# Plaintext lives only in a local shell variable for the lifetime of this
# function — never written to disk. Earlier versions used `. <(age ...)` (process
# substitution), which silently failed under nix-darwin's `sudo -H -u` activation
# context (rc=0 but no variables set, likely a /dev/fd handoff issue across the
# sudo boundary). We now read the capture line-by-line instead.
#
# IMPORTANT: this parser NEVER evals the decrypted text. The secrets file is
# data, not code — a value like `FOO=$(rm -rf x)` or a backtick is stored and
# exported literally, it does not execute. This function runs as root from
# activation and from the AWS/GUI credential helper, so executing the file would
# be a root-level code-execution sink keyed on a single hand-edit. Values are
# stored literally (dotenv style); see scripts/secrets-init.sh.
secrets_load() {
  secrets_check_files || return $?
  if ! command -v age >/dev/null 2>&1; then
    printf 'secrets: age binary not in PATH (PATH=%s)\n' "$PATH" >&2
    return 3
  fi
  # The identity lives in iCloud, and a READ of an iCloud file that has no
  # local bytes blocks until the download finishes -- which can be never while
  # the container is (re)syncing. Measured 2026-09-20 in the fresh-Mac proof:
  # the guest's iCloud container emptied itself mid-run and `age --decrypt`
  # sat inside restore-secrets for 5 minutes, holding the whole switch; the
  # same read held secrets-doctor for 14. So the key is checked for local
  # bytes first (the dataless test every cloud reader here uses) and the
  # decrypt itself is bounded. What this covers: an evicted key (no local
  # bytes) and any read a signal can still interrupt. What it measurably does
  # NOT cover: the state that guest was in -- `brctl status` reported
  # `client:idle server:full-sync` while a healthy Mac reports `caught-up`,
  # the key still had local bytes by stat, and the read blocked
  # uninterruptibly (SIGALRM never delivered, SIGKILL neither). A pre-check of
  # the container's state is the only defence for that one; it is not built.
  #
  # An evicted key is REQUESTED from iCloud and waited for, bounded, rather
  # than only skipped (2026-10-16: the skip left every MCP config generated
  # with PLACEHOLDER values on a Mac where Optimize Mac Storage had evicted the
  # 189-byte key, switch after switch). cloud_fetch_bytes polls metadata only,
  # so nothing reads the stub. 60 s: the file is tiny, and a key that has not
  # come in a minute means iCloud is not delivering, which a retry next run
  # handles better than a longer hold on this one.
  #
  # A timeout of 0 checks the bytes and does NOT ask: that is the
  # preActivation gate, which runs from root's switch context, where the
  # request cannot reach the user's iCloud services (review round 2: refused
  # in about 1 s, or hung for 16 s on every switch while the key stayed
  # evicted), and the readers later in the same switch ask anyway.
  # shellcheck source=fs.sh
  declare -F cloud_fetch_bytes >/dev/null || . "${BASH_SOURCE[0]%/*}/fs.sh"
  local _fetch="${SECRETS_AGE_KEY_FETCH_TIMEOUT:-60}"
  if { [ "$_fetch" = 0 ] && ! has_local_bytes "$AGE_KEY_FILE"; } \
     || { [ "$_fetch" != 0 ] && ! cloud_fetch_bytes "$AGE_KEY_FILE" "$_fetch"; }; then
    printf 'secrets: the age key has no local bytes (iCloud has not delivered it); a read would block, so this run skips and the next one asks again\n' >&2
    return 6
  fi
  # The encrypted file too: it is in iCloud as well when the settings are
  # (owner.nix cloud.config, 2026-12-26). In a git checkout it always has its
  # bytes and this asks nothing.
  if { [ "$_fetch" = 0 ] && ! has_local_bytes "$SECRETS_ENC"; } \
     || { [ "$_fetch" != 0 ] && ! cloud_fetch_bytes "$SECRETS_ENC" "$_fetch"; }; then
    printf 'secrets: the encrypted file has no local bytes (iCloud has not delivered it); a read would block, so this run skips and the next one asks again\n' >&2
    return 6
  fi
  # age's stderr goes to a temp file because the plaintext already holds the
  # one command substitution; it carries age's error text, never plaintext.
  local _secrets_plaintext _secrets_err="" _errf _rc=0
  _errf=$(mktemp "${TMPDIR:-/tmp}/secrets-age.XXXXXX" 2>/dev/null) || _errf=/dev/null
  _secrets_plaintext=$(/usr/bin/perl -e 'alarm 30; exec @ARGV' age --decrypt --identity "$AGE_KEY_FILE" "$SECRETS_ENC" 2>"$_errf") || _rc=$?
  if [ "$_errf" != /dev/null ]; then
    _secrets_err=$(cat "$_errf" 2>/dev/null)
    rm -f "$_errf"
  fi
  if [ "$_rc" -eq 142 ]; then
    printf 'secrets: decrypt timed out after 30 s (the key or the ciphertext did not read; a cloud stub?)\n' >&2
    return 7
  elif [ "$_rc" -ne 0 ]; then
    _secrets_age_failure "$_secrets_err"
    return $?
  fi
  if [ -z "$_secrets_plaintext" ]; then
    printf 'secrets: decrypted to empty content (corrupted?)\n' >&2
    return 5
  fi

  # Parse KEY=VALUE lines. Blank lines and #-comments are skipped; an optional
  # `export ` prefix is tolerated; one matching pair of surrounding quotes is
  # stripped so values needing leading/trailing whitespace can be quoted. The
  # value is otherwise taken verbatim — no shell expansion, no backslash codec.
  # Iterate with parameter expansion, NOT `done <<< "$_secrets_plaintext"`:
  # bash backs a here-string with a REAL temp file in $TMPDIR (verified on both
  # the nix bash 5.3 and /bin/bash 3.2 here — the fd is a regular file, not a
  # pipe), so the here-string form put the ENTIRE decrypted secret set on disk
  # for the life of the loop, breaking the "never a temp file" invariant this
  # library promises (and that mcp-grafana-launcher.sh slices fields the same
  # way to preserve). Process substitution is no alternative — it silently
  # fails under nix-darwin's `sudo -u` activation context (see header).
  #
  # Lines are split off with IFS word splitting, one pass over the text, and
  # never with "${_rest#*$'\n'}" or "${_rest%%$'\n'*}": bash tests a pattern
  # at every offset and measures the rest of the string at each, so both
  # forms cost the square of a line's length (measured 2026-10-26 on bash
  # 5.3: a 107 KB value took 8.8 s with the first, a 2 MB one 37 s with the
  # second). Values that big are real since whole credential files travel
  # here as base64 (CRED_*_B64, scripts/sync-credentials.sh). Splitting on
  # newline alone drops blank lines, which the loop skips anyway, and keeps
  # every other byte; globbing is off for the split, so a value holding `*`
  # stays literal, and the caller's -f setting is put back.
  local _line _key _val _glob_was_off=0 IFS=$'\n'
  local -a _lines
  case $- in *f*) _glob_was_off=1 ;; esac
  set -f
  # shellcheck disable=SC2206  # the split IS the point; globbing is off
  _lines=( $_secrets_plaintext )
  [ "$_glob_was_off" -eq 1 ] || set +f
  for _line in ${_lines[@]+"${_lines[@]}"}; do
    # trim leading whitespace
    _line="${_line#"${_line%%[![:space:]]*}"}"
    [ -z "$_line" ] && continue
    case "$_line" in
      '#'*)      continue ;;
      export\ *) _line="${_line#export }" ;;
    esac
    case "$_line" in
      [A-Za-z_]*=*) ;;
      *) continue ;;
    esac
    _key="${_line%%=*}"
    case "$_key" in *[!A-Za-z0-9_]*) continue ;; esac
    _val="${_line#*=}"
    case "$_val" in
      \"*\") _val="${_val#\"}"; _val="${_val%\"}" ;;
      \'*\') _val="${_val#\'}"; _val="${_val%\'}" ;;
    esac
    if _secrets_unexported "$_key"; then
      # Assigned in this shell only: see _secrets_unexported.
      printf -v "$_key" '%s' "$_val"
      # shellcheck disable=SC2163  # the name in _key, not _key itself
      export -n "$_key" 2>/dev/null
    else
      export "$_key=$_val"
    fi
  done
  return 0
}

# _secrets_unexported <name>: names that secrets_load assigns but does NOT
# export (2026-10-26). A CRED_<file>_B64 value is a whole credential file,
# TablePro's support zip among them (about 1 MB of base64): in the
# environment it would ride along into every process a reader starts, and
# macOS counts the environment against ARG_MAX (1 MiB), so one exec after
# secrets_load would fail with "Argument list too long". A CLAUDE_TOKEN_*
# value is a login, which no child of generate-mcp-config or
# aws-credential-process has any business inheriting. The readers that want
# them (sync-credentials, restore-secrets) read them in the shell that
# called secrets_load, which a plain assignment is enough for.
_secrets_unexported() {
  case "$1" in
    CRED_*_B64|CLAUDE_TOKEN_*) return 0 ;;
  esac
  return 1
}

# _secrets_age_failure <age stderr>: why a decrypt failed. age 1.3.2 exits 1
# for every failure (measured: wrong key, missing, unreadable, truncated or
# empty key, truncated ciphertext), so its message and the key's state NOW
# tell them apart. Only age's own "no identity matched" is a wrong key
# (review round 2, M1): a key that vanished or was evicted during the read is
# iCloud not delivering, and one that cannot be opened is a permission or
# privacy denial; neither says anything about the key itself.
_secrets_age_failure() {
  case "$1" in
    *"no identity matched any of the recipients"*)
      printf 'secrets: decryption failed: the age key here does not match the file\n' >&2
      return 4 ;;
  esac
  if [ ! -f "$AGE_KEY_FILE" ] || ! has_local_bytes "$AGE_KEY_FILE"; then
    printf 'secrets: the age key went away during the read (iCloud took it back); the next run asks again\n' >&2
    return 6
  fi
  # An open with no read: the bytes are local (checked above), so this cannot
  # block, and unlike `[ -r ]` it also sees a TCC denial (EPERM).
  if ! { : < "$AGE_KEY_FILE"; } 2>/dev/null; then
    printf 'secrets: the age key is here but cannot be opened (its permissions, or a privacy denial)\n' >&2
    return 8
  fi
  printf 'secrets: age could not use the key or the file (a damaged or empty key, or a damaged secrets.env.age)\n' >&2
  return 9
}

# ── The outcome of the last read, for `pending` ─────────────────────────────
# secrets_load's status splits in two, and the activation readers act on the
# split (review L7):
#   unavailable  1 key missing, 2 ciphertext missing, 6 iCloud has not
#                delivered the key (or took it back during the read), 7 the
#                read timed out, 8 the key is here but cannot be opened:
#                nothing is known to be wrong with the key or the file, and
#                the next run tries again
#   failed       3 no age binary, 4 the key does not match the file, 5 it
#                decrypted to nothing, 9 age could not parse the key or the
#                file: a defect a human has to look at
# SECRETS_STATUS_FILE holds `<kind> rc=<n>` after a failed read and is removed
# by a successful one. It never holds a secret.
: "${SECRETS_STATUS_FILE:=$HOME/.cache/system-config/secrets.status}"

secrets_failure_kind() {  # secrets_failure_kind <rc>
  case "$1" in 1|2|6|7|8) echo unavailable ;; *) echo failed ;; esac
}

# `none`: the repository has no secrets.env.age, so there was nothing to read
# (restore-secrets). Not a failure; `pending` says how to start one.
secrets_record_none() {
  mkdir -p "$(dirname "$SECRETS_STATUS_FILE")" 2>/dev/null || return 0
  printf 'none\n' > "$SECRETS_STATUS_FILE.tmp.$$" 2>/dev/null \
    && mv -f "$SECRETS_STATUS_FILE.tmp.$$" "$SECRETS_STATUS_FILE" 2>/dev/null \
    || rm -f "$SECRETS_STATUS_FILE.tmp.$$" 2>/dev/null
  return 0
}

secrets_record() {  # secrets_record <rc>: write or clear SECRETS_STATUS_FILE
  if [ "$1" -eq 0 ]; then
    rm -f "$SECRETS_STATUS_FILE" 2>/dev/null
    return 0
  fi
  mkdir -p "$(dirname "$SECRETS_STATUS_FILE")" 2>/dev/null || return 0
  printf '%s rc=%s\n' "$(secrets_failure_kind "$1")" "$1" > "$SECRETS_STATUS_FILE.tmp.$$" 2>/dev/null \
    && mv -f "$SECRETS_STATUS_FILE.tmp.$$" "$SECRETS_STATUS_FILE" 2>/dev/null \
    || rm -f "$SECRETS_STATUS_FILE.tmp.$$" 2>/dev/null
  return 0
}

# Print value of a single secret to stdout, empty string if missing/unset.
# Usage: secrets_get GH_TOKEN
secrets_get() {
  local name="$1"
  secrets_load || return $?
  printf '%s' "${!name-}"
}
