#!/usr/bin/env bash
# claude-auth: snapshots of this Mac's two Claude Code logins, kept in
# secrets.env.age, and put back into the Keychain on a Mac that lost them.
#
# Usage: claude-auth --capture [--service <id>=<item>]... owner-run: Keychain + profile -> secrets.env.age
#        claude-auth --restore [--force] [<identity>] logged-out identities: snapshot -> Keychain + profile
#        claude-auth --status                        what each identity has, by name only
# <identity>: claude (personal, ~/.claude-personal) or claude-extended (work, ~/.claude).
#
# The owner asked for the logins already saved in the Keychain to come back
# on a rebuilt Mac (2026-10-26). The item for each identity is the hash rule's
# (scripts/lib/claude-auth.sh) unless --service names another, which is
# tried first; an item holding no claudeAiOauth access and refresh token
# (only MCP grants, as the personal -ad5bb2ac item on the work Mac did) is
# refused and named, never stored. --capture reads, for each of THIS host's
# identities that is logged in, its Keychain item (`security
# find-generic-password -w`; macOS may ask for consent, which is why it is
# owner-run) and its profile's .oauthAccount, and stores the JSON snapshot
# under CLAUDE_TOKEN_<HOST>_CLAUDE / _CLAUDE_EXTENDED with ONE `secrets-edit
# --set-stdin-lines` run. The secret travels in shell variables and pipes:
# never argv, a log, or a file of this script's (secrets-edit keeps its own
# private plaintext copy while it re-encrypts, as for every edit). It prints
# names only. Commit and push secrets.env.age afterwards.
#
# Every switch, restore-secrets writes this host's two snapshots to
# ~/.local/state/system-config/claude-auth/<identity>.json. --restore (also
# run by claude-launch for a logged-out identity, and by bootstrap before it
# offers /login) imports one into the Keychain only for an identity whose
# item is missing AND whose profile has no .oauthAccount, never overwrites
# either, and imports a given snapshot at most once, so a deliberate /logout
# sticks (--force imports it again). The write goes through keychain-put
# (helpers/keychain-put.m: the password on stdin; `security -i` cuts lines
# past about 4 KB) and is read back and compared before it counts. It runs
# here, in the user's session, never from activation.
#
# Snapshots, not live logins: Claude Code refreshes its tokens, after which
# the snapshot's refresh token may be refused. Re-run --capture right before
# erasing a Mac; a stale snapshot costs one interactive /login. Never restore
# one snapshot on two Macs at once: whichever refreshes first invalidates the
# other. Both Macs can decrypt every snapshot (one age identity); the
# separation is per host, by name. scripts/lib/claude-auth.sh has the names.
#
# CLAUDE_AUTH_KEYCHAIN names the keychain file every `security` call uses
# (the tests' scratch keychain).

set -uo pipefail

_SELF_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
_LIBDIR="$_SELF_DIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/claude-auth.sh
. "$_LIBDIR/claude-auth.sh"
sc_seed_path
_env_host="${SC_HOST:-}"
sc_load_paths
SC_HOST="${_env_host:-${SC_HOST:-}}"
unset _env_host
# After paths.env, so its SC_AGE_KEY names the key (AGE_KEY_FILE still wins).
# shellcheck source=lib/secrets.sh
. "$_LIBDIR/secrets.sh"
HOSTKEY="$(claude_auth_hostkey "$(sc_host)")"
SECRETS_EDIT="$_SELF_DIR/secrets-edit.sh"
[ -f "$SECRETS_EDIT" ] || SECRETS_EDIT="$_LIBDIR/../secrets-edit.sh"
[ -f "$SECRETS_EDIT" ] || SECRETS_EDIT="$(command -v secrets-edit 2>/dev/null || true)"
unset _LIBDIR

usage() { sed -n '5,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
FORCE=""

identities() {   # the identities named, else both
  if [ -n "${1:-}" ]; then
    case "$1" in claude|claude-extended) echo "$1" ;; *) echo "claude-auth: no identity named '$1'" >&2; return 2 ;; esac
  else
    printf '%s\n' "${CLAUDE_AUTH_IDENTITIES[@]}"
  fi
}

# snapshot_line <identity> <service> <account>: NAME=<base64 of the JSON>.
# The secret is read into a variable first, so a refused read stops here
# instead of storing half a line; it then reaches jq on stdin, never as an
# argument. The profile is read by jq from its file.
snapshot_line() {
  local ident=$1 svc=$2 acct=$3 name secret profile kc
  name="$(claude_auth_secret "$HOSTKEY" "$ident")"
  kc="$(_claude_kc)"
  secret="$(security find-generic-password -s "$svc" -a "$acct" -w ${kc:+"$kc"} </dev/null 2>/dev/null)" || return 1
  [ -n "$secret" ] || return 1
  # Claude Code keeps JSON there. `security -w` prints HEX instead when the
  # data is not printable, which would be stored as if it were the secret.
  printf '%s' "$secret" | jq -e 'type == "object"' >/dev/null 2>&1 || { secret=""; return 3; }
  # A login, not only MCP grants: an item holding just mcpOAuth restores to
  # "Not logged in" (the personal -ad5bb2ac item on the work Mac, 2026-10-26).
  printf '%s' "$secret" | claude_auth_has_login || { secret=""; return 4; }
  profile="$(claude_profile_json "$ident")"
  printf '%s=' "$name"
  {
    printf '%s' "$secret" | jq -Rs .
    if [ -f "$profile" ]; then jq -c '.oauthAccount // null' "$profile" 2>/dev/null || echo null; else echo null; fi
  } | jq -cs --arg service "$svc" --arg account "$acct" \
        '{service: $service, account: $account, secret: .[0], oauthAccount: .[1]}' \
    | base64 | tr -d '\n'
  printf '\n'
  secret=""
}

# candidates <identity>: the items to try, in order -- every --service named
# for it, then the one the hash rule computes. The first that holds a login
# is captured.
SERVICES=()
candidates() {
  local e
  for e in ${SERVICES[@]+"${SERVICES[@]}"}; do
    [ "${e%%=*}" = "$1" ] && printf '%s\n' "${e#*=}"
  done
  claude_keychain_service "$1"; echo
}

capture() {
  local ident svc acct lines="" names=() line rc out why got
  command -v jq >/dev/null 2>&1 || { echo "claude-auth: jq is not on PATH" >&2; return 1; }
  [ -n "$SECRETS_EDIT" ] || { echo "claude-auth: secrets-edit not found" >&2; return 1; }
  for ident in "${CLAUDE_AUTH_IDENTITIES[@]}"; do
    why=""; got=""
    while IFS= read -r svc; do
      [ -n "$svc" ] || continue
      if ! claude_auth_service_ok "$ident" "$svc"; then
        why="$why; '$svc' is not a $ident item name"; continue
      fi
      # One service can hold several items (the work Mac, 2026-10-26: an
      # MCP-only item under "unknown" beside the login under the user's own
      # name, the account Claude Code writes it under), so that one first.
      if claude_keychain_has "$svc" "${CLAUDE_AUTH_USER:-$(id -un)}"; then acct="${CLAUDE_AUTH_USER:-$(id -un)}"
      else acct="$(claude_keychain_account "$svc")"; fi
      if [ -z "$acct" ]; then why="$why; no Keychain item '$svc' (not logged in on this Mac?)"; continue; fi
      if ! claude_auth_valid_account "$acct"; then why="$why; '$svc' has an account that is not a plain user name"; continue; fi
      line="$(snapshot_line "$ident" "$svc" "$acct")"; rc=$?
      case "$rc" in
        0) got="$svc"; break ;;
        3) why="$why; '$svc' does not hold JSON" ;;
        4) why="$why; '$svc' holds no claudeAiOauth login (only MCP grants?)" ;;
        *) why="$why; the Keychain refused the read of '$svc' (answer the consent prompt, or unlock the keychain)" ;;
      esac
    done <<EOF_C
$(candidates "$ident")
EOF_C
    if [ -z "$got" ]; then
      echo "  skipped  $ident: ${why#; }"
      echo "           if its login is in another item: claude-auth --capture --service $ident='Claude Code-credentials-<8 hex>'"
      continue
    fi
    lines="$lines$line"$'\n'
    names+=("$(claude_auth_secret "$HOSTKEY" "$ident") (from '$got')")
  done
  line=""
  if [ "${#names[@]}" -eq 0 ]; then
    echo "claude-auth: nothing captured" >&2; return 1
  fi
  out="$(printf '%s' "$lines" | bash "$SECRETS_EDIT" --set-stdin-lines 2>&1)"; rc=$?
  lines=""
  if [ "$rc" -ne 0 ]; then
    printf '%s\n' "$out" | sed 's/^/  secrets-edit: /' >&2
    echo "claude-auth: secrets-edit failed (rc=$rc) -- nothing captured" >&2
    return 1
  fi
  for line in "${names[@]}"; do echo "  captured $line"; done
  echo "  Commit and push it: cd $(dirname "$SECRETS_ENC") && git add secrets.env.age && git commit -m 'secrets: capture Claude logins' && git push"
  echo "  A snapshot ages as Claude refreshes its tokens: capture again right before erasing this Mac."
}

restore() {
  local ident rc=0 r did=0
  for ident in $(identities "${1:-}") ; do
    claude_auth_restore "$ident" "$FORCE"; r=$?
    [ "$r" -eq 1 ] && rc=1
    [ "$r" -eq 0 ] && did=1
    [ "$r" -eq 4 ] && { echo "  $ident: already restored once from this snapshot, so a /logout since then stands (claude-auth --restore --force $ident to import it again)"; did=1; }
  done
  [ "$did" -eq 1 ] || [ "$rc" -ne 0 ] \
    || echo "  nothing to restore: each identity is logged in, or this Mac holds no snapshot for it (claude-auth --status)"
  return "$rc"
}

status() {
  local ident svc acct
  for ident in "${CLAUDE_AUTH_IDENTITIES[@]}"; do
    svc="$(claude_keychain_service "$ident")"
    acct="$(claude_keychain_account "$svc")"
    printf '  %-16s Keychain item %s, profile %s, snapshot on this Mac %s (%s)\n' "$ident" \
      "$([ -n "$acct" ] && echo present || echo missing)" \
      "$(claude_logged_in "$ident" && echo 'logged in' || echo 'logged out')" \
      "$([ -s "$(claude_auth_file "$ident")" ] && echo present || echo absent)" \
      "$(claude_auth_secret "$HOSTKEY" "$ident")"
  done
}

case "${1:-}" in
  --capture)
    shift
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --service) [ -n "${2:-}" ] || { usage >&2; exit 2; }
                   case "$2" in claude=*|claude-extended=*) SERVICES+=("$2") ;; *) echo "claude-auth: --service takes <identity>=<item>" >&2; exit 2 ;; esac
                   shift 2 ;;
        --service=*) case "${1#--service=}" in claude=*|claude-extended=*) SERVICES+=("${1#--service=}") ;; *) echo "claude-auth: --service takes <identity>=<item>" >&2; exit 2 ;; esac
                     shift ;;
        *) usage >&2; exit 2 ;;
      esac
    done
    capture ;;
  --restore)
    shift
    [ "${1:-}" = --force ] && { FORCE=force; shift; }
    identities "${1:-}" >/dev/null || exit 2
    restore "${1:-}" ;;
  --status)  status ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
