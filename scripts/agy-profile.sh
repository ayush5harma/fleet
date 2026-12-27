#!/usr/bin/env bash
# agy-profile: one agy per Google account (fleet routing, 2026-11-30).
#
#   agy-profile init NAME [--home DIR] [--quiet]   prepare the profile folder
#   agy-profile run NAME -- ARGS...                exec agy as that account; 75, agy not
#                                                  started, when the sign-in probe never answered
#   agy-profile signed-in NAME                     status 0 when signed in
#   agy-profile check NAME [--json]                status 0 only for automatic use, 124 timed out
#   agy-profile pin NAME [ADDRESS]                 record which account NAME is
#   agy-profile doctor [NAME]                      what to read after signing in
#   agy-profile list [--json]                      the declared accounts
#
# WHY A PROFILE IS A HOME FOLDER. agy 1.5.20 has no profile or data-directory
# option. It finds its sign-in through the keychain of the HOME it is started
# with. Started with HOME pointing at another folder it comes up signed out,
# builds its own .gemini there and leaves the real login alone; a sign-in made
# there persists in that home's own keychain (ensure_keychain makes one, and
# says why), or, in a home without a keychain, as
# <home>/.gemini/antigravity-cli/antigravity-oauth-token (a plain 0600 JSON
# file). This script never reads either: the file's existence or the keychain
# item's attributes are the whole signal.
#
# Accounts come from ~/.config/system-config/fleet/accounts.json (rendered by
# hosts/common/home/fleet.nix from sc.agy.accounts). `primary` has home null:
# the real home and the login keychain, used by hand only.
#
# WHAT A PROFILE SHARES. The flake writes a few files under the real ~/.gemini
# (MCP servers, skills, hooks, rules, the merged settings); each is linked into
# the profile so every account sees one configuration. Everything per-login
# stays separate: the token, installation_id, jetski_state.pbtxt, brain,
# conversations, the summaries db, history, cache, log, mcp, and config's
# config.json, projects, plugins and .migrated.
#
# WHO IS SIGNED IN, learned without reading the token and without a model
# call. agy writes the signed-in address to its own CLI log at every start
# ("OAuth: authenticated successfully as <address>", measured 2026-11-30 on the
# real home: one such line in each of nine logs, 5 s for `agy models`).
# `agy models` is a free call that starts agy and so writes that line; `agy -p
# /usage` does not print the address. Every identity read runs `agy models`
# itself, under the profile, and reads only a CLI log that call created: a file
# that was already there (a planted or an old log) or that was born before the
# call started is never read, and only agy's own line shape counts (glog prefix,
# server_oauth.go, the first such line of the file). The call is made only for
# an account that is signed in (its token file exists), because a signed-out agy
# in print mode starts a browser sign-in. An address that another declared
# account expects or has pinned is refused, for check and pin alike: two
# profiles on one Google account would count one quota twice, and the second
# could pass as the first. A process running as the owner can still write a log
# during the few seconds of the call; this closes the cases that needed no race.
# MEASURED 2026-11-30: the newest cli log of the real home (sign-in in the
# keychain) and of a profile (sign-in in its token file) each held exactly one
# such line, so a token-file sign-in is named the same way. If a log ever lacks
# it, check refuses ("identity-unknown") and `agy-profile pin NAME ADDRESS` is
# the way through.
#
# A BY-HAND ACCOUNT'S ADDRESS, learned without starting agy. The owner's rule is
# "all except the primary account, keep that manual", so a by-hand account is
# never started to learn who it is: it has no pin, and `expect` may be null.
# The first real switch (2026-11-30) found the secondary profile signed in to
# the SAME Google account as the real home, and nothing to say so. Its own last
# sign-in line in its newest cli log (`seen_identity`) is the one piece of
# evidence there is, and address_owner uses it to REFUSE: a profile that is
# signed in as a by-hand account's address is identity-shared, and agy is not
# started for it (check looks at the profile's own last line first, then still
# asks agy). It can only refuse, never grant: a log is not proof of who is
# signed in now, so it never makes a profile pass.
#
# HOME FOR COMMANDS agy RUNS. Everything agy starts inherits the profile HOME,
# so git, ssh and keychain-backed tools would not find their settings. How agy
# hands HOME to the commands it runs has NOT been measured, and it must not be
# measured by sending agy a prompt. init therefore does two things, both
# UNVERIFIED until the owner has run `agy-profile doctor` and its one-line
# command inside that agy: it writes a .zshenv in the profile that sets HOME
# back to the real home and sources the real ~/.zshenv (this helps only a
# command run through zsh), and it links .gitconfig, .ssh, .config and
# .local/bin for a child that does not.
set -u

REAL_HOME="${AGY_PROFILE_REAL_HOME:-$HOME}"
PATH="$PATH:/run/current-system/sw/bin:/usr/bin:/bin"
AGY_BIN="${AGY_PROFILE_AGY:-agy}"
SECURITY_BIN="${AGY_PROFILE_SECURITY:-/usr/bin/security}"
CONFIG_DIR="${FLEET_CONFIG_DIR:-$REAL_HOME/.config/system-config/fleet}"
STATE_DIR="${FLEET_STATE_DIR:-$REAL_HOME/.local/state/system-config/fleet}"
ACCOUNTS="$CONFIG_DIR/accounts.json"
PIN_DIR="$STATE_DIR/agy-identity"
TOKEN_REL=".gemini/antigravity-cli/antigravity-oauth-token"
KEYCHAIN_REL="Library/Keychains/login.keychain-db"
# Relative to .gemini: the files the flake writes (see the header).
SHARED_GEMINI="config/mcp_config.json config/skills.json config/hooks.json config/rules config/workflows antigravity-cli/settings.json"
# Relative to the home: what a child that does not run through zsh would need.
SHARED_DOT=".gitconfig .ssh .config .local/bin"

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
unset _LIBDIR

say() { printf 'agy-profile: %s\n' "$*"; }
warn() { printf 'agy-profile: %s\n' "$*" >&2; }
die() { warn "$*"; exit 2; }

usage() {
  cat <<'EOF'
usage: agy-profile <command>
  init NAME [--home DIR] [--quiet]   create the profile folder and link the shared files
  run NAME -- ARGS...                start agy as that account (HOME = its folder)
  signed-in NAME                     exit 0 when the account is signed in
  check NAME [--json]                exit 0 only when automatic use is safe
  pin NAME [ADDRESS]                 record which Google account NAME is
  doctor [NAME]                      what to look at after signing an account in
  list [--json]                      the declared accounts
EOF
}

need_jq() { command -v jq >/dev/null 2>&1 || die "jq is not on PATH"; }

valid_name() {
  case "$1" in
    ''|[!a-z]*|*[!a-z0-9-]*) return 1 ;;
  esac
  return 0
}

lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# expand_home: a leading ~/ in a declared path means the REAL home.
expand_home() {
  # shellcheck disable=SC2088  # the literal two characters ~/ are what is matched
  case "$1" in
    "~") printf '%s' "$REAL_HOME" ;;
    "~/"*) printf '%s/%s' "$REAL_HOME" "${1#"~/"}" ;;
    *) printf '%s' "$1" ;;
  esac
}

mtime() { /usr/bin/stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null || echo 0; }
mode_of() { /usr/bin/stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1" 2>/dev/null; }

# mask: the first two characters and the domain, ay***@gmail.com.
mask() {
  case "$1" in
    *@*) printf '%s***@%s' "$(printf '%s' "${1%%@*}" | cut -c1-2)" "${1#*@}" ;;
    *) printf '(none)' ;;
  esac
}

# load_account NAME: sets A_HOME (empty for the real home), A_AUTO (1/0),
# A_EXPECT, A_ALIAS and PHOME (the folder agy runs with). Status 1 when the
# account is not declared. jq's join keeps empty fields, which read's tab
# handling would collapse.
load_account() {
  local row
  A_HOME=""; A_AUTO=0; A_EXPECT=""; A_ALIAS=""; PHOME=""
  [ -r "$ACCOUNTS" ] || return 1
  need_jq
  row=$(jq -r --arg n "$1" '[.agy[]? | select(.name == $n)][0]
    | if . == null then empty
      else [(.home // ""), (if .automatic == true then "1" else "0" end), (.expect // ""), (.alias // ("agy-" + .name))] | join("|") end' \
    "$ACCOUNTS" 2>/dev/null)
  [ -n "$row" ] || return 1
  IFS='|' read -r A_HOME A_AUTO A_EXPECT A_ALIAS <<EOF
$row
EOF
  [ -n "$A_HOME" ] && A_HOME=$(expand_home "$A_HOME")
  PHOME="${A_HOME:-$REAL_HOME}"
  return 0
}

# resolve_path: the physical path of $1 even when its tail does not exist yet,
# found by resolving the nearest existing ancestor.
resolve_path() {
  local p="$1" tail="" d
  while [ ! -e "$p" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
    tail="/$(basename "$p")$tail"
    p=$(dirname "$p")
  done
  d=$(cd -P "$p" 2>/dev/null && pwd -P) || d="$p"
  printf '%s%s' "${d%/}" "$tail"
}

# in_cloud: status 0 when the path, as written or as it resolves, sits in a
# Google Drive or iCloud folder. A profile holds a sign-in and sqlite files,
# and neither may sync.
in_cloud() {
  local p
  for p in "$1" "$(resolve_path "$1")"; do
    case "$p" in
      */Library/CloudStorage|*/Library/CloudStorage/*|*"/Library/Mobile Documents"|*"/Library/Mobile Documents/"*) return 0 ;;
      *com~apple~CloudDocs|*com~apple~CloudDocs/*|*"/My Drive"|*"/My Drive/"*|*/GoogleDrive-*) return 0 ;;
    esac
  done
  return 1
}

# is_signed_in: uses PHOME and A_HOME from load_account. A profile is signed in
# when its token file exists (size only, never read); the real home when the
# login keychain item does (attributes only: no -w, no -g, so no secret and no
# consent prompt).
is_signed_in() {
  local rc=0
  if [ -z "$A_HOME" ]; then
    # run_bounded passes the command's own status through (44 for no item),
    # and callers test for plain success; 124 (the bound) is kept so that
    # check can say the probe never answered.
    run_bounded "${AGY_PROFILE_PROBE_BOUND:-10}" "$SECURITY_BIN" find-generic-password -s gemini -a antigravity </dev/null || rc=$?
  else
    [ -s "$A_HOME/$TOKEN_REL" ] && return 0
    # With a keychain of its own (ensure_keychain) agy keeps the token there
    # and may never write the file: the same attributes-only question, asked
    # of that home's keychain.
    [ -f "$A_HOME/$KEYCHAIN_REL" ] || return 1
    run_bounded "${AGY_PROFILE_PROBE_BOUND:-10}" env HOME="$A_HOME" "$SECURITY_BIN" find-generic-password -s gemini -a antigravity </dev/null || rc=$?
  fi
  case "$rc" in 0|124) return "$rc" ;; *) return 1 ;; esac
}

# ensure_keychain HOME: give a profile home a keychain of its own, make it that
# home's default and unlock it. WHY (measured 2026-12-01 on the personal Mac): macOS
# finds the default keychain through the HOME a process is started with
# (`HOME=<profile> security default-keychain` answers "A default keychain could
# not be found"), and agy saves a refreshed token to the keychain first. With
# none, macOS showed the owner "Keychain Not Found ... to store antigravity" at
# every save, not once at sign-in as this file used to say: about hourly per
# account while the quota job started agy every ten minutes, with agy's log
# reading "Keyring SaveToken timed out after 5s ... using file-based token
# storage for writes". Measured in a scratch home the same day: with a keychain
# there an item saves with no dialog, the real home's default keychain and
# search list are unchanged, and the item is absent from the login keychain.
# The password is empty on purpose: this keychain replaces a plain 0600 file in
# a 0700 folder, and an empty password is what lets it be unlocked with nobody
# present (a locked one would ask the owner for a password instead). Never
# called for the real home, and never fatal: without it agy still works, with
# the dialog.
ensure_keychain() {
  local h="$1" k
  [ -n "$h" ] && [ "$h" != "$REAL_HOME" ] && [ -d "$h" ] || return 0
  k="$h/$KEYCHAIN_REL"
  if [ ! -f "$k" ]; then
    ( umask 077; mkdir -p "${k%/*}" ) 2>/dev/null || return 0
    run_bounded 10 env HOME="$h" "$SECURITY_BIN" create-keychain -p "" "$k" </dev/null >/dev/null 2>&1 || return 0
    # No arguments after the path: no lock on sleep and no lock after a timeout.
    run_bounded 10 env HOME="$h" "$SECURITY_BIN" set-keychain-settings "$k" </dev/null >/dev/null 2>&1
  fi
  [ -f "$k" ] || return 0
  # The default is a preference of that HOME, separate from the file, so it is
  # set at every start (the same value each time) instead of being trusted.
  run_bounded 10 env HOME="$h" "$SECURITY_BIN" list-keychains -d user -s "$k" </dev/null >/dev/null 2>&1
  run_bounded 10 env HOME="$h" "$SECURITY_BIN" default-keychain -d user -s "$k" </dev/null >/dev/null 2>&1
  run_bounded 10 env HOME="$h" "$SECURITY_BIN" unlock-keychain -p "" "$k" </dev/null >/dev/null 2>&1
  return 0
}

# --- identity ---------------------------------------------------------------

ID_ADDR=""

birth() { /usr/bin/stat -f %B "$1" 2>/dev/null || stat -c %W "$1" 2>/dev/null || echo 0; }

# agy's own identity line (glog prefix, server_oauth.go, the phrase and an
# address); a tool's output that merely carries the phrase mid-line does not match.
OAUTH_RE='^I[0-9]{4} .*server_oauth\.go:[0-9]+\] OAuth: authenticated successfully as [A-Za-z0-9._%+-]+@[A-Za-z0-9.-]*[A-Za-z]'

# log_names DIR: the CLI log names in DIR, space-separated, with a space at each end.
log_names() {
  local f out=" "
  for f in "$1"/cli-*.log; do
    [ -e "$f" ] && out="$out${f##*/} "
  done
  printf '%s' "$out"
}

# log_identity DIR SINCE BEFORE: sets ID_ADDR from a CLI log in DIR
# that is not in BEFORE (the names there before the call) and was born at or
# after SINCE (epoch seconds), a regular file and not a link. Only agy's own
# line is extracted, the first of the file: it is written at start, before
# anything a tool or a web page could put in a log. Nothing else of a log is
# ever printed.
log_identity() {
  local d="$1" since="$2" before="$3" f a
  ID_ADDR=""
  [ -d "$d" ] || return 1
  for f in "$d"/cli-*.log; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    case "$before" in *" ${f##*/} "*) continue ;; esac
    [ "$(birth "$f")" -ge "$since" ] || continue
    a=$(grep -a -o -E "$OAUTH_RE" "$f" 2>/dev/null | head -1)
    if [ -n "$a" ]; then
      ID_ADDR=$(lower "${a##* as }")
      return 0
    fi
  done
  return 1
}

# seen_identity HOME: sets ID_ADDR from the newest CLI log under HOME that holds
# agy's own OAuth line (a regular file, not a link; newest by birth time, mtime
# where the birth time is unknown), and from the LAST such line of that file,
# because a session can sign out and in again and the last line is the sign-in
# in force. It never starts agy and prints nothing of any log. It is evidence of
# the account's last sign-in, not proof of who is signed in now; address_owner
# uses it only to refuse. Status 1, ID_ADDR empty, when no log names anyone.
seen_identity() {
  local d="$1/.gemini/antigravity-cli/log" f t a rows=""
  ID_ADDR=""
  [ -d "$d" ] || return 1
  for f in "$d"/cli-*.log; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    t=$(birth "$f")
    [ "${t:-0}" -gt 0 ] 2>/dev/null || t=$(mtime "$f")
    rows="$rows$t $f
"
  done
  [ -n "$rows" ] || return 1
  # Newest first, so a long history costs one search of the newest log that has a line.
  while read -r t f; do
    a=$(grep -a -o -E "$OAUTH_RE" "$f" 2>/dev/null | tail -1)
    if [ -n "$a" ]; then
      ID_ADDR=$(lower "${a##* as }")
      return 0
    fi
  done <<ROWS
$(printf '%s' "$rows" | sort -rn)
ROWS
  return 1
}

# learn_identity HOME: run `agy models` under HOME (bounded; no model call;
# callers have already established that the account is signed in), then read
# the address from the log that run wrote. Status 0 with ID_ADDR set; 124 when
# agy was stopped at the bound before it wrote one; else 1.
learn_identity() {
  local d="$1/.gemini/antigravity-cli/log" before since rc=0
  before=$(log_names "$d")
  since=$(date +%s)
  ensure_keychain "$1"
  run_bounded "${AGY_PROFILE_BOUND:-30}" env HOME="$1" "$AGY_BIN" models </dev/null || rc=$?
  log_identity "$d" "$since" "$before" && [ -n "$ID_ADDR" ] && return 0
  [ "$rc" -eq 124 ] && return 124
  return 1
}

read_pin() { [ -r "$PIN_DIR/$1" ] && head -1 "$PIN_DIR/$1" | tr -d '[:space:]'; }

write_pin() {
  local tmp
  ( umask 077
    mkdir -p "$PIN_DIR" && chmod 700 "$PIN_DIR" 2>/dev/null
    tmp=$(mktemp "$PIN_DIR/.pin.XXXXXX") || exit 1
    printf '%s\n' "$2" > "$tmp" && mv -f "$tmp" "$PIN_DIR/$1" )
}

# address_owner NAME ADDRESS: prints the name of another declared account that
# expects or has pinned ADDRESS and returns 0; returns 1 when none does.
#
# For an account that is NOT automatic, ADDRESS is also compared with its pin
# (even when it declares expect) and with seen_identity of its home. This
# evidence can only refuse, never grant. A by-hand account is never started to
# learn its address (the owner's rule), so it usually has no expect and no pin,
# and its own last sign-in line is the only evidence there is of who it is. It
# is used for refusing a profile that carries the same address, never for
# deciding that a profile is who it should be.
address_owner() {
  local rows n e auto h a
  local ID_ADDR=""   # seen_identity sets it; keep the caller's value
  need_jq
  rows=$(jq -r --arg n "$1" '.agy[]? | select(.name != $n)
    | [.name, (.expect // ""), (if .automatic == true then "1" else "0" end), (.home // "")] | join("|")' "$ACCOUNTS" 2>/dev/null)
  while IFS='|' read -r n e auto h; do
    [ -n "$n" ] || continue
    if [ -n "$e" ]; then a=$(lower "$e"); else a=$(read_pin "$n"); fi
    if [ -n "$a" ] && [ "$a" = "$2" ]; then printf '%s' "$n"; return 0; fi
    [ "$auto" = 1 ] && continue
    a=$(read_pin "$n")
    if [ -n "$a" ] && [ "$a" = "$2" ]; then printf '%s' "$n"; return 0; fi
    if [ -n "$h" ]; then h=$(expand_home "$h"); else h="$REAL_HOME"; fi
    if seen_identity "$h" && [ "$ID_ADDR" = "$2" ]; then printf '%s' "$n"; return 0; fi
  done <<ROWS
$rows
ROWS
  return 1
}

# --- init -------------------------------------------------------------------

DIVERGED=""

# link_to TARGET LINK: make LINK a symlink to TARGET. A missing target is
# skipped (nothing to share yet); a link pointing elsewhere is replaced; an
# empty directory agy made first is replaced; anything else is the profile's
# own file and is left alone and reported.
link_to() {
  local t="$1" l="$2" cur
  [ -e "$t" ] || [ -L "$t" ] || return 0
  if [ -L "$l" ]; then
    cur=$(readlink "$l")
    [ "$cur" = "$t" ] && return 0
    rm -f "$l"
  elif [ -d "$l" ] && rmdir "$l" 2>/dev/null; then
    :
  elif [ -e "$l" ]; then
    DIVERGED="$DIVERGED $l"
    return 0
  fi
  mkdir -p "$(dirname "$l")" && ln -s "$t" "$l"
}

zshenv_text() {
  printf '%s\n' \
    '# Written by agy-profile (scripts/agy-profile.sh); rewritten when it differs.' \
    '# Gives the commands agy runs the real home back. UNVERIFIED: how agy hands HOME' \
    '# to those commands was not measured, and this helps only a command run through' \
    '# zsh. `agy-profile doctor` prints the one-line check to run inside that agy.'
  printf 'HOME=%q; export HOME\n' "$REAL_HOME"
  printf '%s\n' '[ -r "$HOME/.zshenv" ] && . "$HOME/.zshenv"'
}

cmd_init() {
  local name="" override="" quiet=0 home rel f want
  while [ $# -gt 0 ]; do
    case "$1" in
      --home) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "init: --home needs a folder"; override="$2"; shift ;;
      --quiet) quiet=1 ;;
      -*) die "init: unknown option $1" ;;
      *) [ -z "$name" ] && name="$1" || die "init: one name only" ;;
    esac
    shift
  done
  valid_name "$name" || die "init: a lowercase account name is required"
  if [ -n "$override" ]; then
    home=$(expand_home "$override")
  else
    load_account "$name" || die "init: $name is not a declared agy account ($ACCOUNTS)"
    home="$A_HOME"
  fi
  if [ -z "$home" ] || [ "$home" = "$REAL_HOME" ]; then
    [ "$quiet" -eq 1 ] || say "$name uses the real home; nothing to prepare"
    return 0
  fi
  if in_cloud "$home"; then
    warn "init: $home is in a Drive or iCloud folder; a profile holds a sign-in and must stay local"
    return 1
  fi

  ( umask 077
    mkdir -p "$home/.gemini/config" "$home/.gemini/antigravity-cli" || exit 1
    [ "$(mode_of "$home")" = "700" ] || chmod 700 "$home" ) || return 1

  DIVERGED=""
  for rel in $SHARED_GEMINI; do
    link_to "$REAL_HOME/.gemini/$rel" "$home/.gemini/$rel"
  done
  for rel in $SHARED_DOT; do
    link_to "$REAL_HOME/$rel" "$home/$rel"
  done

  f="$home/.zshenv"
  want=$(zshenv_text)
  if [ -e "$f" ] && ! grep -q '^# Written by agy-profile' "$f" 2>/dev/null; then
    DIVERGED="$DIVERGED $f"
  elif [ ! -e "$f" ] || [ "$(cat "$f")" != "$want" ]; then
    ( umask 077
      tmp=$(mktemp "$home/.zshenv.XXXXXX") || exit 1
      printf '%s\n' "$want" > "$tmp" && mv -f "$tmp" "$f" ) || warn "init: could not write $f"
  fi

  if [ -n "$DIVERGED" ]; then
    warn "init $name: left alone because the profile has its own: $DIVERGED"
  fi
  [ "$quiet" -eq 1 ] || say "$name: profile ready at $home"
  return 0
}

# --- run --------------------------------------------------------------------

cmd_run() {
  local name="${1:-}" a
  valid_name "$name" || die "run: a lowercase account name is required"
  shift
  [ "${1:-}" = "--" ] && shift
  load_account "$name" || die "run: $name is not a declared agy account ($ACCOUNTS)"
  ( cmd_init "$name" --quiet ) || exit 1
  # A signed-out agy in print mode starts a browser sign-in nobody is there to
  # finish, so print mode is refused until the account is signed in. A probe
  # that never answered says nothing about that: status 75, agy not started,
  # so a caller can try later or elsewhere. The message is one agent-arm reads,
  # to tell this from a 75 of agy's own.
  local probe=0 print=0
  is_signed_in || probe=$?
  for a in "$@"; do
    case "$a" in -p|-p=*|--print|--print=*|--prompt|--prompt=*) print=1 ;; esac
  done
  if [ "$print" -eq 1 ]; then
    if [ "$probe" -eq 124 ]; then
      warn "run $name: sign-in probe timed out (not a refusal); agy was not started"
      exit 75
    fi
    [ "$probe" -eq 0 ] || { warn "run: $name is signed out; print mode would start a browser sign-in"; exit 3; }
  fi
  case "$probe" in
    0) : ;;
    124) warn "$name: the sign-in probe timed out; agy will ask if it needs a sign-in." ;;
    *) warn "$name is not signed in: agy will start its sign-in." ;;
  esac
  AGY_PROFILE="$name"; AGY_PROFILE_REAL_HOME="$REAL_HOME"
  export AGY_PROFILE AGY_PROFILE_REAL_HOME
  if [ -z "$A_HOME" ]; then
    exec "$AGY_BIN" "$@"
  fi
  ensure_keychain "$A_HOME"
  HOME="$A_HOME"; export HOME
  exec "$AGY_BIN" "$@"
}

# --- signed-in, check, pin --------------------------------------------------

# keychain [NAME]: make sure the named profile (or every profile) has its
# keychain, without starting agy. For a switch and for a hand repair.
cmd_keychain() {
  local names n
  if [ $# -ge 1 ]; then names="$1"; else names=$(jq -r '.agy[]? | select(.home != null) | .name' "$ACCOUNTS" 2>/dev/null); fi
  for n in $names; do
    load_account "$n" || die "keychain: no agy account named $n"
    [ -n "$A_HOME" ] || { warn "keychain: $n uses the real home and the login keychain; nothing to do"; continue; }
    [ -d "$A_HOME" ] || { warn "keychain: $n has no home yet (agy-profile init $n)"; continue; }
    ensure_keychain "$A_HOME"
    if [ -f "$A_HOME/$KEYCHAIN_REL" ]; then printf '%s: keychain ready\n' "$n"; else warn "keychain: could not make one for $n"; fi
  done
}

cmd_signed_in() {
  valid_name "${1:-}" || die "signed-in: a lowercase account name is required"
  load_account "$1" || return 1
  is_signed_in
}

# A bound of its own that runs out is not a refusal (2026-12-27: a check took
# 71 s under load): the reason is "timed-out" and the status 124, so a caller
# keeps what it knows and tries later.
cmd_check() {
  local name="" json=0 reason="" id="" pin src="none" other="" rc=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --json) json=1 ;;
      -*) die "check: unknown option $1" ;;
      *) [ -z "$name" ] && name="$1" || die "check: one name only" ;;
    esac
    shift
  done
  valid_name "$name" || die "check: a lowercase account name is required"
  if ! load_account "$name"; then reason="undeclared"
  elif [ "$A_AUTO" != 1 ]; then reason="not-automatic"
  elif is_signed_in; rc=$?; [ "$rc" -ne 0 ]; then
    reason="signed-out"; [ "$rc" -eq 124 ] && reason="timed-out"
  # The profile's own last sign-in line first: an address a by-hand account (or
  # another profile) owns is refused without starting agy at all. Anything else
  # continues as before, and the fresh log from `agy models` still decides.
  elif seen_identity "$PHOME" && other=$(address_owner "$name" "$ID_ADDR"); then reason="identity-shared"
  elif learn_identity "$PHOME"; rc=$?; [ "$rc" -ne 0 ]; then
    reason="identity-unknown"; [ "$rc" -eq 124 ] && reason="timed-out"
  else
    id="$ID_ADDR"
    if [ -n "$A_EXPECT" ]; then
      src=expect
      [ "$id" = "$(lower "$A_EXPECT")" ] || reason="identity-mismatch"
    else
      pin=$(read_pin "$name")
      if [ -z "$pin" ]; then
        # Not pinned yet: the first address seen is taken only when no other
        # declared account already has it.
        if other=$(address_owner "$name" "$id"); then reason="identity-shared"
        else write_pin "$name" "$id" && src="pinned-now" || reason="identity-unpinnable"; fi
      elif [ "$pin" != "$id" ]; then
        src=pinned; reason="identity-mismatch"
      else
        src=pinned
      fi
    fi
    if [ -z "$reason" ] && other=$(address_owner "$name" "$id"); then reason="identity-shared"; fi
  fi
  if [ "$json" -eq 1 ]; then
    # shared_with is the other account's name; set only for identity-shared.
    [ "$reason" = "identity-shared" ] || other=""
    jq -n --arg name "$name" --arg reason "$reason" --arg id "$(mask "$id")" --arg src "$src" --arg other "$other" \
      '{name: $name, ok: ($reason == ""), reason: (if $reason == "" then null else $reason end), identity: $id, identity_source: $src,
        shared_with: (if $other == "" then null else $other end)}'
  elif [ -n "$reason" ]; then
    [ "$reason" = "identity-shared" ] || other=""
    if [ "$reason" = "timed-out" ]; then warn "check $name: timed out (not a refusal)"
    else warn "check $name: refused ($reason)${other:+ with $other}"; fi
  fi
  [ "$reason" != "timed-out" ] || return 124
  [ -z "$reason" ]
}

cmd_pin() {
  local name="${1:-}" addr="${2:-}" other
  valid_name "$name" || die "pin: a lowercase account name is required"
  load_account "$name" || die "pin: $name is not a declared agy account"
  if [ -n "$addr" ]; then
    case "$addr" in
      *[!A-Za-z0-9._%+@-]*|*@*@*|@*|*@) die "pin: that is not an address" ;;
      *@*.*) ;;
      *) die "pin: that is not an address" ;;
    esac
    addr=$(lower "$addr")
  else
    local rc=0
    is_signed_in || rc=$?
    if [ "$rc" -eq 124 ]; then warn "pin: $name: sign-in probe timed out (not a refusal); try again"; exit 75; fi
    [ "$rc" -eq 0 ] || die "pin: $name is signed out"
    learn_identity "$PHOME" || rc=$?
    if [ "$rc" -eq 124 ]; then warn "pin: $name: agy models did not answer in time (not a refusal); try again"; exit 75; fi
    [ "$rc" -eq 0 ] || die "pin: agy's log does not name the account; give the address: agy-profile pin $name ADDRESS"
    addr="$ID_ADDR"
  fi
  if other=$(address_owner "$name" "$addr"); then
    die "pin: that address is already pinned or expected by $other, or is the one it last signed in with; two profiles on one Google account count one quota twice"
  fi
  write_pin "$name" "$addr" || die "pin: could not write the pin"
  [ -z "$A_EXPECT" ] || warn "pin: $name declares expect, so the pin is not used"
  say "$name is pinned to $(mask "$addr")"
}

# --- doctor, list -----------------------------------------------------------

names() { need_jq; jq -r '.agy[]?.name' "$ACCOUNTS" 2>/dev/null; }

check_line() {
  printf '[ "$HOME" = "%s" ] && echo "home: real" || echo "home: PROFILE ($HOME)"; git config --global --list >/dev/null 2>&1 && echo "git: found" || echo "git: NOT found"; [ -d "$HOME/.ssh" ] && echo "ssh: found" || echo "ssh: NOT found"' "$REAL_HOME"
}

doctor_one() {
  local name="$1" bad=0 rel diverged="" pin seen="" exp="" signed="no" pinned_text other="" shared_addr="" cand
  load_account "$name" || { say "$name: not declared"; return 1; }
  printf '%s  (%s, %s)\n' "${A_ALIAS:-agy-$name}" \
    "$([ "$A_AUTO" = 1 ] && echo automatic || echo by hand only)" \
    "$([ -z "$A_HOME" ] && echo "real home" || echo "profile")"
  local probe=0
  is_signed_in || probe=$?
  case "$probe" in
    0) signed=yes ;;
    124) bad=1; signed=unknown ;;
    *) bad=1 ;;
  esac
  printf '  signed in         %s\n' "$signed$([ "$signed" != unknown ] || printf ' (the sign-in probe timed out)')"
  if [ -n "$A_HOME" ]; then
    if in_cloud "$A_HOME"; then
      printf '  profile folder    %s  INSIDE a Drive or iCloud folder: move it\n' "$A_HOME"; bad=1
    else
      printf '  profile folder    %s  (outside Drive and iCloud)\n' "$A_HOME"
    fi
    if [ -d "$A_HOME" ]; then
      for rel in $SHARED_GEMINI; do
        [ -e "$REAL_HOME/.gemini/$rel" ] || [ -L "$REAL_HOME/.gemini/$rel" ] || continue
        [ "$(readlink "$A_HOME/.gemini/$rel" 2>/dev/null)" = "$REAL_HOME/.gemini/$rel" ] || diverged="$diverged $rel"
      done
      if [ -z "$diverged" ]; then printf '  shared files      linked\n'
      else printf '  shared files      NOT linked:%s  (agy-profile init %s)\n' "$diverged" "$name"; bad=1; fi
    else
      printf '  shared files      profile folder not created yet (agy-profile init %s)\n' "$name"; bad=1
    fi
  fi
  if [ "$signed" = yes ]; then
    learn_identity "$PHOME" && seen="$ID_ADDR"
  fi
  pin=$(read_pin "$name")
  [ -n "$A_EXPECT" ] && exp=$(lower "$A_EXPECT")
  printf '  identity in log   %s\n' "$([ -n "$seen" ] && mask "$seen" || echo "not seen yet")"
  if [ -n "$pin" ]; then pinned_text=$(mask "$pin")
  elif [ "$A_AUTO" = 1 ]; then pinned_text="no (the first automatic check pins it, or: agy-profile pin $name)"
  else pinned_text="no (this account takes no automatic work; agy-profile pin $name records it)"; fi
  printf '  pinned            %s\n' "$pinned_text"
  printf '  expect            %s\n' "$([ -n "$exp" ] && mask "$exp" || echo "not declared")"
  if [ -n "$seen" ]; then
    [ -z "$pin" ] || [ "$pin" = "$seen" ] || { printf '  MISMATCH          the log names a different account than the pin\n'; bad=1; }
    [ -z "$exp" ] || [ "$exp" = "$seen" ] || { printf '  MISMATCH          the log names a different account than expect\n'; bad=1; }
  fi
  # An address another account owns (its expect or pin, or a by-hand account's own
  # last sign-in line): this profile is signed in as that account, whatever it
  # is called. Looked for in what agy just said, what this profile's newest log
  # says and its pin, in that order.
  for cand in "$seen" "$(seen_identity "$PHOME" && printf '%s' "$ID_ADDR")" "$pin"; do
    [ -n "$cand" ] || continue
    if other=$(address_owner "$name" "$cand"); then shared_addr="$cand"; break; fi
  done
  if [ -n "$shared_addr" ]; then
    printf '  SHARED            signed in as %s, the same Google account as %s; automatic use is refused until this profile is signed in to its own account\n' \
      "$(mask "$shared_addr")" "$other"
    [ "$A_AUTO" = 1 ] && bad=1
  fi
  printf '  commands see the real home: UNVERIFIED. Run this one line inside that agy\n'
  printf '  (agy has a bash mode, assumed to be a "!" at an empty prompt; else ask it to run the line):\n'
  printf '    %s\n' "$(check_line)"
  printf '  Expected: home: real, git: found, ssh: found.\n'
  DOCTOR_SEEN="$DOCTOR_SEEN $name=$seen"
  return "$bad"
}

cmd_doctor() {
  local rc=0 n a b dup=""
  DOCTOR_SEEN=""
  [ -r "$ACCOUNTS" ] || die "doctor: $ACCOUNTS is missing (the flake renders it)"
  if [ $# -gt 0 ]; then
    valid_name "$1" || die "doctor: a lowercase account name is required"
    doctor_one "$1" || rc=1
    return "$rc"
  fi
  for n in $(names); do
    doctor_one "$n" || rc=1
    echo
  done
  # Two accounts signed in as one Google account would count one quota twice.
  for a in $DOCTOR_SEEN; do
    for b in $DOCTOR_SEEN; do
      [ "${a%%=*}" \< "${b%%=*}" ] || continue
      [ -n "${a#*=}" ] && [ "${a#*=}" = "${b#*=}" ] && dup="$dup ${a%%=*}+${b%%=*}"
    done
  done
  [ -z "$dup" ] || { say "WARNING: signed in as the same Google account:$dup"; rc=1; }
  return "$rc"
}

cmd_list() {
  local json=0 n rows="" signed pinned rc
  [ "${1:-}" = "--json" ] && json=1
  [ -r "$ACCOUNTS" ] || die "list: $ACCOUNTS is missing (the flake renders it)"
  for n in $(names); do
    load_account "$n" || continue
    # null and "no-answer" for a probe that never answered: neither yes nor no.
    rc=0; is_signed_in || rc=$?
    case "$rc" in 0) signed=true ;; 124) signed=null ;; *) signed=false ;; esac
    pinned=$(read_pin "$n")
    if [ "$json" -eq 1 ]; then
      rows="$rows$(jq -cn --arg name "$n" --arg alias "${A_ALIAS:-agy-$n}" --arg home "$A_HOME" \
        --argjson auto "$([ "$A_AUTO" = 1 ] && echo true || echo false)" --argjson signed "$signed" \
        --argjson expect "$([ -n "$A_EXPECT" ] && echo true || echo false)" --arg pin "$(mask "$pinned")" \
        '{name: $name, alias: $alias, home: (if $home == "" then null else $home end), automatic: $auto,
          signed_in: $signed, expect_declared: $expect, pinned_identity: (if $pin == "(none)" then null else $pin end)}')
"
    else
      printf '%-14s %-9s %-10s %s\n' "${A_ALIAS:-agy-$n}" "$([ "$A_AUTO" = 1 ] && echo automatic || echo by-hand)" \
        "$(case "$signed" in true) echo signed-in ;; null) echo no-answer ;; *) echo signed-out ;; esac)" "${A_HOME:-real home}"
    fi
  done
  if [ "$json" -eq 1 ]; then
    printf '%s' "$rows" | jq -s '{agy: .}'
  fi
  return 0
}

cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
  init) cmd_init "$@" ;;
  run) cmd_run "$@" ;;
  signed-in) cmd_signed_in "$@" ;;
  keychain) cmd_keychain "$@" ;;
  check) cmd_check "$@" ;;
  pin) cmd_pin "$@" ;;
  doctor) cmd_doctor "$@" ;;
  list) cmd_list "$@" ;;
  -h|--help|help|"") usage; [ -n "$cmd" ] || exit 2 ;;
  *) warn "unknown command $cmd"; usage >&2; exit 2 ;;
esac
