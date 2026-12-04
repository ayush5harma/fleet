#!/usr/bin/env bash
# Claude Code logins kept in secrets.env.age as SNAPSHOTS of the Keychain
# item each identity signs in with (2026-10-26). Shared by claude-auth
# (--capture writes them, --restore imports one), restore-secrets (writes
# this host's two to disk on every switch), claude-launch (imports one for a
# logged-out identity), bootstrap and pending, so all of them agree on every
# name, path and Keychain service. Definitions only; sourcing it runs nothing.
#
# A secret is CLAUDE_TOKEN_<HOSTKEY>_CLAUDE or _CLAUDE_EXTENDED, one line of
# base64 of the JSON object
#   {"service": <Keychain service>, "account": <Keychain account>,
#    "secret": <the item's password data, verbatim>,
#    "oauthAccount": <the identity profile's .oauthAccount, or null>}
# WHAT THESE ARE NOT:
#   - not live: a snapshot of the login when it was captured. Claude Code
#     refreshes its tokens, and once it has, the snapshot's refresh token may
#     be refused, so re-run `claude-auth --capture` right before erasing a
#     Mac. A stale snapshot costs one interactive /login, nothing else.
#   - not for two machines at once: whichever copy refreshes first
#     invalidates the other, so a snapshot is restored only on its own host.
#   - not cryptographically separated: both Macs decrypt the same
#     secrets.env.age with the same age identity and can read every
#     snapshot. The separation is the name, and that restore-secrets writes
#     only this host's two to disk.
#
# The identities are the two aliases in hosts/common/home/shell.nix:
#   claude           CLAUDE_CONFIG_DIR=~/.claude-personal (personal account),
#                    profile ~/.claude-personal/.claude.json
#   claude-extended  CLAUDE_CONFIG_DIR unset, ~/.claude (work account),
#                    profile ~/.claude.json
# shellcheck disable=SC2034  # read by the scripts that source this file
CLAUDE_AUTH_IDENTITIES=(claude claude-extended)

# claude_auth_hostkey <host>: the host as it appears in a secret's name,
# uppercased with every non-alphanumeric character as `_`
# (a host named my-mac-2 reads MY_MAC_2).
claude_auth_hostkey() {
  printf '%s' "$1" | LC_ALL=C tr '[:lower:]' '[:upper:]' | LC_ALL=C tr -c 'A-Z0-9' '_'
}

# claude_auth_secret <hostkey> <identity>: the secret's name. These exact
# names were given to the owner on 2026-10-26; do not rename them.
claude_auth_secret() {
  case "$2" in
    claude)          printf 'CLAUDE_TOKEN_%s_CLAUDE' "$1" ;;
    claude-extended) printf 'CLAUDE_TOKEN_%s_CLAUDE_EXTENDED' "$1" ;;
    *) return 1 ;;
  esac
}

# claude_auth_dir / claude_auth_file <identity>: where restore-secrets puts
# this host's decoded snapshots (directory 0700, files 0600).
claude_auth_dir()  { printf '%s' "${CLAUDE_AUTH_DIR:-$HOME/.local/state/system-config/claude-auth}"; }
claude_auth_file() { printf '%s/%s.json' "$(claude_auth_dir)" "$1"; }

claude_personal_dir() { local d="${CLAUDE_PERSONAL_CONFIG_DIR:-$HOME/.claude-personal}"; printf '%s' "${d%/}"; }

# claude_identity_of <CLAUDE_CONFIG_DIR value>: unset or ~/.claude is
# claude-extended, ~/.claude-personal is claude, and any other directory (a
# test profile, a scratch config) is neither, so nothing is done for it.
claude_identity_of() {
  local d="${1%/}"
  if [ -z "$d" ] || [ "$d" = "$HOME/.claude" ]; then echo claude-extended
  elif [ "$d" = "$(claude_personal_dir)" ]; then echo claude
  else return 1; fi
}

# claude_profile_json <identity>: the profile whose `.oauthAccount` says the
# identity is logged in -- the test bootstrap and pending use as well.
claude_profile_json() {
  case "$1" in
    claude)          printf '%s/.claude.json' "$(claude_personal_dir)" ;;
    claude-extended) printf '%s/.claude.json' "$HOME" ;;
    *) return 1 ;;
  esac
}

# claude_logged_in <identity>: 0 when its profile holds an oauthAccount. The
# cheap test (one jq, no Keychain): a grep for the key with an object value
# when jq is not on PATH.
claude_logged_in() {
  local f
  f="$(claude_profile_json "$1")" || return 1
  [ -f "$f" ] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -e '.oauthAccount' "$f" >/dev/null 2>&1
  else
    grep -q '"oauthAccount"[[:space:]]*:[[:space:]]*{' "$f" 2>/dev/null
  fi
}

# claude_keychain_service <identity>: the Keychain item Claude Code signs
# that identity in with. The default config dir uses the plain name; any
# other directory adds the first 8 hex digits of the sha256 of its path as
# Claude Code is given it (no trailing slash). Not in any script before
# this one -- mcp-auth-warm.sh only names the two items in a comment -- and
# checked offline on 2026-10-26: sha256("/Users/<user>/.claude-personal")
# begins ad5bb2ac, the suffix that comment records for this Mac's item.
# THE RULE DOES NOT ALWAYS FIND THE LOGIN (measured live the same day): on
# the work Mac that -ad5bb2ac item held only an MCP grant, and the personal
# login is likely in the other recorded item, -19f7dc62, whose derivation is
# unknown. Capture therefore refuses an item without a claudeAiOauth login
# and takes --service <identity>=<item> to name the right one.
claude_keychain_service() {
  local h
  case "$1" in
    claude-extended) printf 'Claude Code-credentials' ;;
    claude)
      if [ -x /sbin/sha256 ]; then h="$(printf '%s' "$(claude_personal_dir)" | /sbin/sha256 -q)"
      else h="$(printf '%s' "$(claude_personal_dir)" | /usr/bin/shasum -a 256 | awk '{print $1}')"; fi
      printf 'Claude Code-credentials-%s' "${h:0:8}" ;;
    *) return 1 ;;
  esac
}

# CLAUDE_AUTH_KEYCHAIN names one keychain file for every `security` call
# (the tests' scratch keychain); unset, `security` uses the search list and
# the default keychain, which is the login keychain.
_claude_kc() { [ -n "${CLAUDE_AUTH_KEYCHAIN:-}" ] && printf '%s' "$CLAUDE_AUTH_KEYCHAIN"; }

# claude_keychain_has <service> <account>: the item exists. Attributes only,
# never the password (no -w, no -g), so it raises no consent prompt.
claude_keychain_has() {
  local kc; kc="$(_claude_kc)"
  security find-generic-password -s "$1" -a "$2" ${kc:+"$kc"} >/dev/null 2>&1
}

# claude_keychain_account <service>: the item's account attribute, read from
# its attributes (no password); empty when there is no such item.
claude_keychain_account() {
  local kc; kc="$(_claude_kc)"
  security find-generic-password -s "$1" ${kc:+"$kc"} </dev/null 2>/dev/null \
    | sed -n 's/^[[:space:]]*"acct"<blob>="\(.*\)"$/\1/p' | head -1
}

# claude_auth_service_ok <identity> <service>: the names a login item may
# have. The work identity's is fixed; the personal one is "-" plus 8 hex,
# but WHICH 8 is not always the hash above: on the work Mac (2026-10-26)
# the -ad5bb2ac item that hash names held only an MCP grant and no login,
# and a second -19f7dc62 item, whose derivation is unknown, is the likely
# home of it. So a capture may be told the service (--service) and the
# snapshot records it; this only bounds the shape before it reaches
# `security` or keychain-put.
claude_auth_service_ok() {
  case "$1" in
    claude-extended) [ "$2" = "Claude Code-credentials" ] ;;
    claude)
      case "$2" in
        "Claude Code-credentials-"[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) return 0 ;;
      esac
      return 1 ;;
    *) return 1 ;;
  esac
}

# claude_auth_has_login: stdin is the item's password data; 0 when it holds
# a Claude login (claudeAiOauth with an accessToken and a refreshToken), not
# only MCP grants. Read by jq from the pipe; nothing is printed.
claude_auth_has_login() {
  jq -e '(.claudeAiOauth.accessToken | type == "string" and length > 0)
         and (.claudeAiOauth.refreshToken | type == "string" and length > 0)' >/dev/null 2>&1
}

# claude_auth_valid_account <account>: macOS short-name characters only. The
# account comes from a snapshot, i.e. from secrets.env.age, and goes into
# `security` and keychain-put arguments; nothing outside this set does.
claude_auth_valid_account() {
  case "$1" in ''|*[!A-Za-z0-9._@-]*) return 1 ;; esac
  return 0
}

_claude_sha256() {  # stdin -> hex digest
  if [ -x /sbin/sha256 ]; then /sbin/sha256 -q; else /usr/bin/shasum -a 256 | awk '{print $1}'; fi
}

# claude_auth_restored_once <identity>: 0 when this host's current snapshot
# for it has already been imported once (its sha256 is the recorded one).
claude_auth_restored_once() {
  local file mark
  file="$(claude_auth_file "$1")" || return 1
  mark="$(claude_auth_dir)/$1.restored"
  [ -s "$file" ] && [ -f "$mark" ] && [ "$(cat "$mark" 2>/dev/null)" = "$(_claude_sha256 < "$file")" ]
}

# claude_auth_restore <identity> [force]: put this host's snapshot back into
# the Keychain for an identity that is logged OUT -- no item for its service
# under ANY account, and no .oauthAccount in its profile -- then set
# .oauthAccount when it is absent. Never overwrites an item or an
# .oauthAccount. Runs in the user's own session (claude-launch, claude-auth
# --restore, bootstrap): activation only writes the snapshot files, because
# it is not reliably inside the user's GUI security session.
#
# AT MOST ONCE PER SNAPSHOT (PR #230 review, M1): after a verified import the
# snapshot's sha256 is recorded in <dir>/<identity>.restored, and a snapshot
# whose sha is recorded is not imported again, so a deliberate /logout (or a
# switch to another account) sticks. A new capture is a new sha, which is
# how a rebuilt Mac still restores by itself; `force` (claude-auth --restore
# --force) skips only this check.
#
# THE WRITE (review, H1): keychain-put (helpers/keychain-put.m) takes the
# password on STDIN. `security -i` cut every line from 4,196 bytes up
# (measured 2026-10-26), and the item is several KB with its MCP grants;
# `security add-generic-password -X` would put it in argv. The import is then
# read back (`security -w`, piped straight into sha256, never printed) and
# compared with the snapshot; on a mismatch the item just made is deleted and
# the restore fails loudly rather than report "restored".
# Returns 0 imported, 1 failed, 2 nothing to do, 4 already restored once
# from this snapshot; one line of output except for 2 and 4.
claude_auth_restore() {
  local ident=$1 force=${2:-} file svc acct profile kc kp sha mark mode tmp rc got expect
  file="$(claude_auth_file "$ident")" || return 1
  [ -s "$file" ] || return 2
  claude_logged_in "$ident" && return 2
  command -v jq >/dev/null 2>&1 || { echo "claude-auth: jq is not on PATH -- the $ident login was not restored"; return 1; }
  sha="$(_claude_sha256 < "$file")"
  mark="$(claude_auth_dir)/$ident.restored"
  [ "$force" != force ] && claude_auth_restored_once "$ident" && return 4
  svc="$(jq -r '.service // empty' "$file" 2>/dev/null)"
  acct="$(jq -r '.account // empty' "$file" 2>/dev/null)"
  if ! claude_auth_service_ok "$ident" "$svc" || ! claude_auth_valid_account "$acct"; then
    echo "claude-auth: the $ident snapshot does not name a $ident Keychain item (or its account is malformed) -- not restored"
    return 1
  fi
  if ! jq -j '.secret // empty' "$file" 2>/dev/null | claude_auth_has_login; then
    echo "claude-auth: the $ident snapshot holds no Claude login (no claudeAiOauth access and refresh token) -- not restored; capture it again (claude-auth --capture --service $ident=<item>)"
    return 1
  fi
  [ -n "$(claude_keychain_account "$svc")" ] && return 2
  # CLAUDE_AUTH_KEYCHAIN_PUT names the helper (the tests' logging stub):
  # every script here seeds PATH with the system profile FIRST, so on a Mac
  # that has switched, a stub earlier on the caller's PATH loses to the
  # installed keychain-put (#235).
  kp="${CLAUDE_AUTH_KEYCHAIN_PUT:-keychain-put}"
  command -v "$kp" >/dev/null 2>&1 \
    || { echo "claude-auth: keychain-put is not installed (nix-switch installs it) -- the $ident login was not restored"; return 1; }
  kc="$(_claude_kc)"
  jq -j '.secret // empty' "$file" 2>/dev/null | "$kp" -s "$svc" -a "$acct" ${kc:+-k "$kc"} 2>/dev/null
  rc=${PIPESTATUS[1]}
  case "$rc" in
    0) ;;
    3) return 2 ;;    # an item appeared meanwhile (a /login won the race): never overwritten
    *) echo "claude-auth: could not write the $ident login into the Keychain (keychain-put exit $rc)"; return 1 ;;
  esac
  # `security -w` prints the password and a newline; compare digests only.
  got="$(security find-generic-password -s "$svc" -a "$acct" -w ${kc:+"$kc"} 2>/dev/null | _claude_sha256)"
  expect="$( { jq -j '.secret' "$file" 2>/dev/null; printf '\n'; } | _claude_sha256)"
  if [ "$got" != "$expect" ]; then
    security delete-generic-password -s "$svc" -a "$acct" ${kc:+"$kc"} >/dev/null 2>&1
    echo "claude-auth: the imported $ident item did not read back as the snapshot; it was removed again -- log in with /login"
    return 1
  fi
  profile="$(claude_profile_json "$ident")"
  if [ "$(jq -c '.oauthAccount // null' "$file" 2>/dev/null)" != null ] \
     && ! { [ -f "$profile" ] && jq -e '.oauthAccount' "$profile" >/dev/null 2>&1; }; then
    # A read-modify-write of a file running sessions also rewrite: acceptable
    # before a launch, and re-checked just before the rename so a login that
    # landed meanwhile is never replaced.
    mode=600
    [ -f "$profile" ] && mode="$(/usr/bin/stat -f '%Lp' "$profile" 2>/dev/null || echo 600)"
    mkdir -p "$(dirname "$profile")"
    tmp=""
    if tmp="$( umask 077; mktemp "$(dirname "$profile")/.claude.json.XXXXXX" 2>/dev/null )" \
       && { if [ -s "$profile" ]; then cat "$profile"; else printf '{}'; fi; } \
          | jq --slurpfile snap "$file" '.oauthAccount = $snap[0].oauthAccount' > "$tmp" 2>/dev/null \
       && chmod "$mode" "$tmp" \
       && ! { [ -f "$profile" ] && jq -e '.oauthAccount' "$profile" >/dev/null 2>&1; } \
       && mv -f "$tmp" "$profile"; then
      :
    else
      [ -n "$tmp" ] && rm -f "$tmp"
      echo "claude-auth: restored the $ident Keychain item, but did not set .oauthAccount in $profile (it changed meanwhile, or the write failed)"
      return 1
    fi
  fi
  ( umask 077; printf '%s\n' "$sha" > "$mark.tmp.$$" && mv -f "$mark.tmp.$$" "$mark" ) 2>/dev/null
  echo "claude-auth: restored the $ident login from this Mac's snapshot (if Claude asks to log in, the snapshot was stale: /login once, then claude-auth --capture)"
  return 0
}
