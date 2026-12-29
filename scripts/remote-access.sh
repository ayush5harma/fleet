#!/usr/bin/env bash
# remote-access: the phone's terminal route into this Mac, in one command --
# what can carry a session, what the app needs to add this Mac, which phone
# keys are enrolled, and every tmux session.
#
# WHY ONE COMMAND (2026-12-28). The route is several parts that each fail
# quietly: a private network (hosts/common/remote-shell.nix admits logins from
# it only), sshd, a key in ~/.ssh/authorized_keys and the tmux server. And an
# app on the phone talks to this Mac through this command alone, so it never
# hardcodes a path, a tmux format or a network client. `sessions --json` and
# the `pair` URL are therefore a CONTRACT (docs/remote-access.md): add fields,
# never rename or retype one without raising `version`.
#
# It changes nothing but the phone's own public key files (add-key,
# remove-key), its own answers to sudo requests (approvals respond) and, run
# as root, the keys that may approve them (approver add and remove): no network
# is brought up, sshd is not touched, and `attach` starts only the tmux server
# a terminal at the Mac would start.
#
# `approvals` and `approver` are the user's side of sc.features.phoneApproval
# (docs/phone-approval.md): a sudo waits in helpers/pam_fleet_approve.m, the
# phone reads the request here and signs it, and the module checks the
# signature. Nothing here can approve anything by itself.
#
# The variables TMUX_BIN, TAILSCALE_BIN, NETBIRD_BIN, NC_BIN, PBPASTE_BIN,
# QRENCODE_BIN, TMUX_GUI_SERVER_BIN, SYNC_SSH_KEYS_BIN, STAT_BIN,
# REMOTE_ACCESS_HOSTKEY_DIR, PHONE_APPROVE_ROOT, PHONE_APPROVE_SUDO_LOCAL,
# LOG_BIN, ID_BIN, PS_BIN, LSOF_BIN, AWK_BIN, JQ_BIN and CODESIGN_BIN name other tools and files, for the tests. None of them
# reaches the module, whose paths are built in.
set -uo pipefail

usage() {
  cat <<'USAGE'
Usage: remote-access <command>

  status                        what can carry a session now (exit 0), or not (exit 1)
  doctor                        status, with the fix for each failure
  sessions [--json]             every tmux session, window and pane
  pair                          what the app needs to add this Mac: a URL, and a QR
                                code when qrencode is installed
  add-key [NAME] [--clipboard]  enrol one ssh PUBLIC key, read from stdin or the
                                clipboard
  keys                          the enrolled phone keys
  remove-key NAME|SHA256:...    withdraw one, and check that it is gone
  attach TARGET                 attach to a tmux session, window or pane

  approvals watch [--json] [--key=SHA256:...]
                                (the app) every sudo waiting for an approval, as
                                it arrives; exit 3 approval is off, 4 another
                                device listens, 5 the key is not enrolled
  approvals respond             (the app) one signed answer, read from stdin
  approvals list                the requests waiting now
  approvals log                 the last approvals and refusals
  approvals listening           exit 0 when a phone is listening for this user
  approver add NAME [--clipboard]
                                enrol the phone's approval key (at the Mac, with
                                sudo, through fleet-approver: see below);
                                asks for the end of its fingerprint, off the phone;
                                not under tmux or screen
  approver list [--json]        the enrolled approval keys
  approver remove NAME          withdraw one (at the Mac, with sudo, the same way)

With sudo, the approver commands run only from root's copy:
  /usr/bin/sudo /run/current-system/sw/bin/fleet-approver add|list|remove ...
USAGE
}
usage_error() { printf 'remote-access: %s\n' "$1" >&2; usage >&2; exit 2; }
die() { printf 'remote-access: %s\n' "$1" >&2; exit "${2:-1}"; }
# A new key's name becomes a file name in a synced folder. remove-key takes any
# name `keys` lists, a conflict copy such as "phone 2" included.
valid_name() {
  case "$1" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;; esac
  [ "${#1}" -le 64 ]
}
# An approver's name, as the module reads it: [a-z0-9][a-z0-9-]{0,40}. In the C
# locale, or a range takes capitals too.
approver_name() {
  local LC_ALL=C
  case "$1" in ''|-*|*[!a-z0-9-]*) return 1 ;; esac
  [ "${#1}" -le 41 ]
}

# Arguments first, before anything is read: --help only prints help, and an
# unknown word exits 2.
cmd="${1:-}"
[ $# -gt 0 ] && shift
shown="$cmd"
case "$cmd" in
  -h|--help) usage; exit 0 ;;
  status|doctor|sessions|pair|add-key|keys|remove-key|attach) ;;
  approvals|approver)
    verb="${1:-}"
    [ $# -gt 0 ] && shift
    case "$cmd $verb" in
      'approvals watch'|'approvals respond'|'approvals list'|'approvals log'|'approvals listening'|\
      'approver add'|'approver list'|'approver remove') shown="$cmd $verb" cmd="$cmd-$verb" ;;
      *' -h'|*' --help') usage; exit 0 ;;
      *' ') usage_error "$cmd needs a subcommand" ;;
      *) usage_error "unknown command: $cmd $verb" ;;
    esac ;;
  '') usage_error "a command is needed" ;;
  *) usage_error "unknown command: $cmd" ;;
esac
json=0 clipboard=0 operand="" noopts=0 key="" keyed=0
for a in "$@"; do
  [ "$noopts" = 0 ] || { [ -z "$operand" ] || usage_error "unexpected argument: $a"; operand="$a"; continue; }
  case "$a" in
    --) [ "$cmd" = remove-key ] || usage_error "unknown option for $shown: $a"; noopts=1 ;;
    -h|--help) usage; exit 0 ;;
    --json) case "$cmd" in sessions|approvals-watch|approver-list) json=1 ;; *) usage_error "unknown option for $shown: $a" ;; esac ;;
    --key=*) case "$cmd" in approvals-watch) key="${a#--key=}" keyed=1 ;; *) usage_error "unknown option for $shown: $a" ;; esac ;;
    --clipboard) case "$cmd" in add-key|approver-add) clipboard=1 ;; *) usage_error "unknown option for $shown: $a" ;; esac ;;
    -*) usage_error "unknown option for $shown: $a" ;;
    *) case "$cmd" in
         add-key|remove-key|attach|approver-add|approver-remove) [ -z "$operand" ] || usage_error "unexpected argument: $a"; operand="$a" ;;
         *) usage_error "unexpected argument: $a" ;;
       esac ;;
  esac
done
fp_shape='^SHA256:[A-Za-z0-9+/]{43}$'
[ "$keyed" = 0 ] || [[ "$key" =~ $fp_shape ]] || usage_error "not a SHA256: fingerprint: $key"
case "$cmd" in
  attach) [ -n "$operand" ] || usage_error "attach needs a TARGET" ;;
  remove-key) [ -n "$operand" ] || usage_error "remove-key needs a NAME" ;;
  approver-add|approver-remove)
    [ -n "$operand" ] || usage_error "$shown needs a NAME"
    approver_name "$operand" || usage_error "not an approver name (a-z, 0-9 and '-', up to 41, not starting with '-'): $operand" ;;
esac
case "$cmd" in
  add-key)
    if [ -n "$operand" ] && ! valid_name "$operand"; then
      usage_error "not a key name (letters, digits, '.', '_' and '-', up to 64): $operand"
    fi ;;
  remove-key)
    case "$operand" in
      SHA256:*) ;;
      */*|.*) usage_error "not a key name or a SHA256: fingerprint: $operand" ;;
    esac ;;
esac

# As root, `approver` decides who may approve root's commands. It then runs
# only from files that no other account can replace: this script or a lib
# beside it, swapped by any program of the owner's, is what sudo would run
# (2026-12-28). The system profile's copy is built for this (overlays,
# fleet-approver). Checked here, before anything beside this file is read.
APPROVER='/usr/bin/sudo /run/current-system/sw/bin/fleet-approver'
# root_only <path>: root's, as is every folder above it, and none of them one
# that another account can write in without the sticky bit (the store has it).
root_only() {
  local stat=/usr/bin/stat p="$1" facts uid mode
  [ "$EUID" = 0 ] || stat="${STAT_BIN:-$stat}"
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  while :; do
    facts="$("$stat" -f '%u %p' "${p:-/}" 2>/dev/null)" || return 1
    uid="${facts%% *}" mode="${facts#* }"
    [ "$uid" = 0 ] || return 1
    case "$mode" in ''|*[!0-7]*) return 1 ;; esac
    # A link's own mode says nothing: who owns it and its folder does.
    (( (8#$mode & 8#170000) == 8#120000 || !(8#$mode & 8#22) || (8#$mode & 8#1000) )) || return 1
    [ -n "$p" ] || return 0
    p="${p%/*}"
  done
}
seed=1
case "$cmd" in
  approver-*)
    uid=0
    [ "$EUID" = 0 ] || uid="$("${ID_BIN:-/usr/bin/id}" -u)"
    if [ "$uid" = 0 ]; then
      # Real root: nothing the caller set stands in for a tool or a folder.
      if [ "$EUID" = 0 ]; then
        PATH=/usr/bin:/bin:/usr/sbin:/sbin seed=0
        export PATH
        unset ID_BIN STAT_BIN PS_BIN LSOF_BIN AWK_BIN JQ_BIN CODESIGN_BIN PBPASTE_BIN \
          PHONE_APPROVE_ROOT PHONE_APPROVE_SUDO_LOCAL SC_PATHS_ENV SC_SYSTEM_REPO
      fi
      self="$(/usr/bin/readlink -f "${BASH_SOURCE[0]}")" || self=""
      for f in "${BASH_SOURCE[0]}" "$self" "${self%/*}"/lib/*.sh; do
        [ -n "$self" ] && root_only "$f" \
          || die "as root this enrols and removes only from files that root alone can change, and $f is not one. At the Mac: $APPROVER ${shown#approver }${operand:+ $operand}"
      done
    fi ;;
esac

# Resolve scripts/lib/*.sh -- same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# has_local_bytes, cloud_fetch_bytes: the key folder is in iCloud Drive.
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/mesh.sh"

# An `ssh mac remote-access ...` from the app is a non-login shell.
[ "$seed" = 0 ] || sc_seed_path
sc_load_paths
TMUX_BIN="${TMUX_BIN:-tmux}"
SSH_DIR="${SC_SSH_DIR:-}"
NETWORKS=""
for n in ${SC_REMOTE_NETWORKS:-}; do
  case "$n" in tailscale|netbird) NETWORKS="$NETWORKS $n" ;; esac
done
NETWORKS="${NETWORKS# }"
AUTHORIZED="$HOME/.ssh/authorized_keys"
SSH_PORT=22
RSA_MIN=2048
APPROVE_ROOT="${PHONE_APPROVE_ROOT:-/var/db/fleet-approve}"
APPROVE_SUDO_LOCAL="${PHONE_APPROVE_SUDO_LOCAL:-/etc/pam.d/sudo_local}"

TMPFILES="" TTY_SAVED=""
cleanup() {
  local f
  [ -z "$TTY_SAVED" ] || { stty "$TTY_SAVED" 2>/dev/null; TTY_SAVED=""; }
  for f in $TMPFILES; do rm -f "$f"; done
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
# tmpfile <var>: a scratch file, its path in <var>. The local's own name is
# one no caller uses: printf -v would otherwise write here and not to theirs.
tmpfile() {
  local _tf
  _tf="$(mktemp "${TMPDIR:-/tmp}/remote-access.XXXXXX")" || die "cannot make a temporary file"
  TMPFILES="$TMPFILES $_tf"
  printf -v "$1" '%s' "$_tf"
}

# ── Networks ────────────────────────────────────────────────────────────────
load_networks() { local n; for n in $NETWORKS; do mesh_load "$n"; done; }
# networks_json: [{name,state,address,dnsName}], empty strings as null.
networks_json() {
  local n
  for n in $NETWORKS; do
    jq -n --arg name "$n" --arg state "$(mesh_state "$n")" \
      --arg address "$(mesh_address "$n")" --arg dns "$(mesh_name "$n")" \
      'def n: if . == "" then null else . end;
       {name: $name, state: $state, address: ($address | n), dnsName: ($dns | n)}'
  done | jq -s -c .
}

# ── tmux ────────────────────────────────────────────────────────────────────
# tmux_probe: TMUX_UP, TMUX_COUNT and TMUX_HUNG. `ls` never starts a server;
# with one up and no sessions it says so (scripts/tmux-gui-server.sh).
tmux_probe() {
  local out
  tmpfile out
  TMUX_UP=0 TMUX_COUNT=0 TMUX_HUNG=0
  bounded_capture "${MESH_TIMEOUT:-5}" 0.1 "$out" "$TMUX_BIN" ls
  case $? in
    0) TMUX_UP=1; TMUX_COUNT="$(grep -c . "$out")" ;;
    124) TMUX_HUNG=1 ;;
    *) grep -q 'no sessions' "$out" && TMUX_UP=1 ;;
  esac
}

# tmux strips control characters from every free-text field before printing it,
# so no name, title or command can hold a separator. A regex of literal bytes:
# [[:cntrl:]] empties the whole field, its colons ending the modifier (measured
# 2026-12-28, tmux 3.8).
CTRL_RE=$'[\x01-\x1f\x7f]'
# clean <variable>: the tmux format for that variable without them.
clean() { printf '#{s/%s//:%s}' "$CTRL_RE" "$1"; }

# One record per pane, fields split by US and records ended by RS: titles hold
# quotes, backslashes and spaces. `-u`, or tmux writes `_` for the separators
# and for every non-ASCII character when the caller's locale is not UTF-8, as
# over ssh (same measurement). @fleet_state is compared inside tmux and only one
# of its three words comes out, whatever else a pane was given. tmux keeps no
# activity time per pane, so `activity` is the pane's window's.
pane_format() {
  local f="" k state=""
  for k in 'done' needs-you working; do
    state="#{?#{==:#{@fleet_state},$k},$k,$state}"
  done
  for k in '#{session_id}' "$(clean session_name)" '#{session_attached}' '#{window_index}' \
           '#{window_id}' "$(clean window_name)" '#{pane_index}' '#{pane_id}' \
           "$(clean pane_current_command)" '#{window_activity}' '#{pane_width}' '#{pane_height}' \
           "$(clean pane_title)" "$state"; do
    f="$f${f:+$'\x1f'}$k"
  done
  printf '%s\x1e' "$f"
}

# sessions_json: the whole contract. jq builds it, so nothing tmux returns can
# break the JSON. Call it redirected, never in `$(...)`: a subshell would drop
# its scratch files from the list the exit trap removes.
sessions_json() {
  local raw host
  tmpfile raw
  tmux_probe
  # A server that does not answer is not one with no sessions.
  [ "$TMUX_HUNG" = 0 ] || die "the tmux server did not answer"
  if [ "$TMUX_UP" = 1 ] && [ "$TMUX_COUNT" -gt 0 ]; then
    mesh_capture "$raw" "$TMUX_BIN" -u list-panes -a -F "$(pane_format)" \
      || die "tmux did not list its panes"
  fi
  load_networks
  host="$(sc_host)"
  jq -n --rawfile raw "$raw" --arg host "$host" --argjson networks "$(networks_json)" '
    def int: (tonumber? // null);
    # tmux 3.8 keeps every backslash of a title, a name or a command doubled
    # (measured 2026-12-28): halve them, so the string is the one that was set.
    def plain: split("\\\\") | join("\\");
    # A record that is not one costs its own pane, never the listing; none
    # understood at all is an error, not an empty Mac.
    ($raw | split("\u001e\n") | map(select(length > 0) | split("\u001f")
      | select(length == 14)
      | {sid: .[0], sname: (.[1] | plain), attached: (.[2] | int), windex: (.[3] | int), wid: .[4],
         wname: (.[5] | plain), pindex: (.[6] | int), id: .[7], command: (.[8] | plain), activity: (.[9] | int),
         width: (.[10] | int), height: (.[11] | int), title: (.[12] | plain),
         state: (.[13] | if . == "working" or . == "needs-you" or . == "done" then . else null end)}
      | select(.windex != null and .pindex != null))) as $panes
    | if $raw != "" and $panes == [] then error("tmux output not understood") else . end
    | {version: 1, host: $host, networks: $networks,
       sessions: ($panes | group_by(.sid) | map(
         {id: .[0].sid, name: .[0].sname, attached: ((.[0].attached // 0) > 0),
          windows: (group_by(.windex) | map(
            {index: .[0].windex, name: .[0].wname,
             panes: (sort_by(.pindex) | map({id, title, command, state, activity, width, height}))}))})
         | sort_by(.name, .id))}'
}

cmd_sessions() {
  local doc
  command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
  tmpfile doc
  sessions_json >"$doc" || die "could not describe the tmux sessions"
  if [ "$json" = 1 ]; then
    cat "$doc"
    return 0
  fi
  jq -r '
    if .sessions == [] then "No tmux session." else
      .sessions[]
      | "\(.name)  \(.id)\(if .attached then "  attached" else "" end)",
        (.windows[] | "  \(.index): \(.name)",
          (.panes[] | "    \(.id)  \(.command)  \(.title)\(if .state then "  [\(.state)]" else "" end)"))
    end' "$doc"
}

# is_id <target>: a tmux session, window or pane id.
is_id() {
  case "$1" in
    '$'[0-9]*|@[0-9]*|%[0-9]*) case "${1#?}" in *[!0-9]*) return 1 ;; esac ;;
    *) return 1 ;;
  esac
}

# session_id_of <name>: the id of the session with exactly that name. tmux
# itself matches a prefix, so a stale name would open another session.
session_id_of() {
  local out
  tmpfile out
  mesh_capture "$out" "$TMUX_BIN" -u list-sessions -F "#{session_id}"$'\x1f'"$(clean session_name)" || return 1
  # The listed name is compared as tmux prints it, backslashes doubled.
  # "" forces a string comparison: awk would call 1 and 01 the same number.
  SESSION_ID="$(WANT="${1//\\/\\\\}" awk -F '\037' '($2 "") == (ENVIRON["WANT"] "") { print $1; exit }' "$out")"
  [ -n "$SESSION_ID" ]
}

cmd_attach() {
  local gui="${TMUX_GUI_SERVER_BIN:-}" target="$operand"
  if [ -z "$gui" ]; then
    gui="$(command -v tmux-gui-server 2>/dev/null)" || gui="${_LIBDIR%/lib}/tmux-gui-server.sh"
  fi
  # Over ssh with no server, start it in the login session first (Keychain).
  [ -x "$gui" ] && "$gui"
  # attach-session starts a server of its own when there is none: outside the
  # login session, so without the Keychain, and tmux-gui-server would then
  # leave it be. So none is attached to, and -N forbids starting one.
  tmux_probe
  [ "$TMUX_HUNG" = 0 ] || die "the tmux server did not answer"
  [ "$TMUX_UP" = 1 ] || die "no tmux server is running and the login-session one did not start: log in at the Mac, or see remote-access doctor"
  if ! is_id "$operand"; then
    session_id_of "$operand" || die "no session is called $operand (remote-access sessions)"
    target="$SESSION_ID"
  fi
  # A window or pane id names a session too, but attaching by it leaves the
  # session on whatever it showed last.
  case "$target" in
    @*|%*)
      "$TMUX_BIN" select-window -t "$target" 2>/dev/null || die "there is no window or pane $target"
      case "$target" in %*) "$TMUX_BIN" select-pane -t "$target" 2>/dev/null ;; esac ;;
  esac
  cleanup
  exec "$TMUX_BIN" -N -u attach-session -t "$target"
}

# ── Phone keys ──────────────────────────────────────────────────────────────
# have_bytes <file>: it can be read without blocking. An iCloud placeholder is
# asked for first and waited on, bounded (reading one blocks with no bound).
have_bytes() {
  has_local_bytes "$1" || cloud_fetch_bytes "$1" "${REMOTE_ACCESS_FETCH_WAIT:-10}" >&2 || return 1
  [ -r "$1" ]
}
# file_lines <file>: every line that is neither blank nor a comment.
file_lines() { tr -d '\r' <"$1" | grep -v '^[[:space:]]*\(#\|$\)'; }

# key_info <line>: KEY_BITS, KEY_FP and KEY_KIND, or 1 when ssh-keygen rejects it.
key_info() {
  local out
  out="$(printf '%s\n' "$1" | /usr/bin/ssh-keygen -l -E sha256 -f - 2>/dev/null)" || return 1
  read -r KEY_BITS KEY_FP _ <<<"$out"
  KEY_KIND="${out##*\(}"
  KEY_KIND="${KEY_KIND%\)}"
}

# key_type <word>: a type sync-ssh-keys installs.
key_type() {
  case "$1" in
    ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) return 0 ;;
  esac
  return 1
}

# keys_in <file>: "<base64> <fingerprint> <kind> <bits>" for each line the sync
# installs (it takes EVERY line of a file), "- - - -" for one it refuses.
keys_in() {
  local line kind b64 rest
  while IFS= read -r line; do
    read -r kind b64 rest <<<"$line"
    if key_type "$kind" && case "$b64" in ''|*[!A-Za-z0-9+/=]*) false ;; esac && key_info "$kind $b64"; then
      printf '%s %s %s %s\n' "$b64" "$KEY_FP" "$KEY_KIND" "$KEY_BITS"
    else
      printf -- '- - - -\n'
    fi
  done < <(file_lines "$1")
}

private_pasted() {
  die "a PRIVATE key was pasted. Nothing was saved, kept or shown. Treat it as exposed only if it was also typed or pasted somewhere else (a shell prompt, a chat). Clear the clipboard, then copy the PUBLIC half (the .pub line)"
}

# parse_key <text>: exactly one public key on one line, rebuilt from its fields
# into KEY_LINE (with KEY_B64, KEY_COMMENT). The same forms sync-ssh-keys
# installs, so nothing is accepted here that it would then refuse; a line with
# options (command="...") or a certificate is not one of them. The input is
# never echoed: it may be a private key.
parse_key() {
  local lines kind rest
  case "$1" in *"PRIVATE KEY"*) private_pasted ;; esac
  lines="$(printf '%s\n' "$1" | tr -d '\r' | sed '/^[[:space:]]*$/d')"
  [ -n "$lines" ] || die "nothing was read: give one ssh public key"
  [ "$(printf '%s\n' "$lines" | grep -c .)" -eq 1 ] || die "more than one line was read: one public key at a time"
  read -r kind KEY_B64 rest <<<"$lines"
  key_type "$kind" || die "not a public key line: it must be '<type> <base64> [comment]' (options and certificates are refused)"
  case "$KEY_B64" in ''|*[!A-Za-z0-9+/=]*) die "not a public key line: the key is not base64" ;; esac
  KEY_COMMENT="$(printf '%s' "$rest" | LC_ALL=C tr -d '[:cntrl:]')"
  KEY_LINE="$kind $KEY_B64${KEY_COMMENT:+ $KEY_COMMENT}"
  key_info "$KEY_LINE" || die "ssh-keygen does not accept that key (cut off while copying?)"
  if [ "$kind" = ssh-rsa ] && [ "$KEY_BITS" -lt "$RSA_MIN" ]; then
    die "an RSA key of $KEY_BITS bits: under $RSA_MIN is refused. Make an ed25519 key on the phone"
  fi
}

# read_paste: one line from the terminal into PASTED, and whatever else came
# with it consumed and thrown away (PASTE_EXTRA). A private key pasted here by
# mistake is many lines: left unread they run at the owner's shell prompt and
# are written to its history (reproduced in a pty, 2026-12-28). Echo off before
# the prompt, and not canonical mode, where a line ends at 1024 bytes.
read_paste() {
  local junk
  PASTE_EXTRA=0 PASTED=""
  TTY_SAVED="$(stty -g)" || die "cannot set up the terminal"
  stty -echo -icanon min 1 time 0
  printf 'Paste the public key and press Return (it is not shown): ' >&2
  IFS= read -r PASTED
  # A blank line ahead of the text is part of the same paste.
  while [ -z "${PASTED//[[:space:]]/}" ] && IFS= read -r -t 1 PASTED; do :; done
  # Until a second passes with nothing: the rest of a paste arrives at once.
  while IFS= read -r -n 1 -t 1 junk; do
    case "$junk" in ''|[[:space:]]) ;; *) PASTE_EXTRA=1 ;; esac
  done
  stty "$TTY_SAVED"
  TTY_SAVED=""
  printf '\n' >&2
}

# key_names: the names enrolled in the synced folder, one a line.
key_names() {
  local f n
  [ -n "$SSH_DIR" ] || return 0
  for f in "$SSH_DIR"/authorized_keys.d/*.pub; do
    [ -f "$f" ] || continue
    n="${f##*/}"
    printf '%s\n' "${n%.pub}"
  done
}
# authorised <base64>: is that key in the file sshd reads.
authorised() { [ -r "$AUTHORIZED" ] && grep -qF -- " $1" "$AUTHORIZED"; }

cmd_add_key() {
  local input="" dir f name other b64 tmp n line fp kind
  [ -n "$SSH_DIR" ] || die "paths.env names no SSH folder (SC_SSH_DIR): run nix-switch once"
  [ -d "$SSH_DIR" ] || die "the SSH folder is not there: $SSH_DIR (sign in to iCloud Drive, or make it with mkdir -p)"
  if [ "$clipboard" = 1 ]; then
    input="$("${PBPASTE_BIN:-/usr/bin/pbpaste}")" || die "could not read the clipboard"
  elif [ -t 0 ]; then
    read_paste
    input="$PASTED"
    case "$input" in *"PRIVATE KEY"*) private_pasted ;; esac
    [ "$PASTE_EXTRA" = 0 ] || die "more than one line was read: one public key at a time"
  else
    input="$(head -c 65536)"
  fi
  parse_key "$input"
  line="$KEY_LINE" fp="$KEY_FP" kind="$KEY_KIND"
  dir="$SSH_DIR/authorized_keys.d"
  while IFS= read -r other; do
    have_bytes "$dir/$other.pub" || continue
    while read -r b64 _; do
      if [ "$b64" = "$KEY_B64" ]; then
        printf 'Already enrolled as %s  %s  (%s)\n' "$other" "$fp" "$kind"
        return 0
      fi
    done < <(keys_in "$dir/$other.pub")
  done < <(key_names)
  name="$operand"
  if [ -n "$name" ]; then
    [ ! -e "$dir/$name.pub" ] || die "there is already a different key called $name: remove-key $name first, or pick another name"
  else
    name="$(printf '%s' "$KEY_COMMENT" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-' | sed 's/^[^A-Za-z0-9]*//; s/-*$//' | cut -c 1-60)"
    [ -n "$name" ] || name=phone
    f="$name" n=1
    while [ -e "$dir/$f.pub" ]; do n=$((n + 1)); f="$name-$n"; done
    name="$f"
  fi
  mkdir -p "$dir" || die "cannot make $dir"
  # Written whole, then renamed: a sync running now never reads half a key.
  tmp="$(mktemp "$dir/.add-key.XXXXXX")" || die "cannot write in $dir"
  TMPFILES="$TMPFILES $tmp"
  printf '%s\n' "$line" >"$tmp" && chmod 644 "$tmp" && mv -n "$tmp" "$dir/$name.pub" \
    || die "could not save the key in $dir"
  printf 'Enrolled %s  %s  (%s)\n' "$name" "$fp" "$kind"
  printf '  saved as %s\n' "$dir/$name.pub"
  if sc_feature_off sshKeySync; then
    printf '  NOT ACCEPTED YET: sc.features.sshKeySync is off here, so no switch builds ~/.ssh/authorized_keys\n'
    printf '  from that folder. `sync-ssh-keys` does (it also restores the other keys there into ~/.ssh),\n'
    printf '  or add the line to ~/.ssh/authorized_keys yourself.\n'
  else
    printf '  next: sync-ssh-keys   (or the next nix-switch) puts it in ~/.ssh/authorized_keys\n'
  fi
}

cmd_keys() {
  local name file lines total b64 fp kind bits note found=0
  while IFS= read -r name; do
    found=1
    file="$SSH_DIR/authorized_keys.d/$name.pub"
    if ! have_bytes "$file"; then
      printf '%s  (cannot be read: still in the cloud?)\n' "$name"
      continue
    fi
    lines="$(keys_in "$file")"
    [ -n "$lines" ] || { printf '%s  (holds no key)\n' "$name"; continue; }
    total="$(printf '%s\n' "$lines" | grep -vc '^-')"
    while read -r b64 fp kind bits; do
      if [ "$b64" = - ]; then
        printf '%s  (a line that is not a plain key line: the sync will not install it)\n' "$name"
        continue
      fi
      note=""
      authorised "$b64" || note="  not in ~/.ssh/authorized_keys yet: sync-ssh-keys"
      [ "$kind" = RSA ] && [ "$bits" -lt "$RSA_MIN" ] && note="$note  RSA under $RSA_MIN bits: replace it"
      [ "$total" -gt 1 ] && note="$note  (this file holds $total keys)"
      printf '%s  %s  (%s)%s\n' "$name" "$fp" "$kind" "$note"
    done <<<"$lines"
  done < <(key_names)
  [ "$found" = 1 ] || printf 'No phone key is enrolled. Copy the public key on the phone, then: remote-access add-key --clipboard\n'
}

# live_has <base64> <fingerprint>: is that key in what sshd reads here: 0 yes,
# 1 no, 2 it cannot be told.
live_has() {
  local f
  for f in "$AUTHORIZED" "${AUTHORIZED}2"; do
    [ -e "$f" ] || continue
    [ -r "$f" ] || return 2
    grep -qF -- "$1" < <(grep -v '^[[:space:]]*#' "$f") && return 0
    grep -qF -- " $2 " < <(/usr/bin/ssh-keygen -l -E sha256 -f "$f" 2>/dev/null) && return 0
  done
  return 1
}

# other_holder <base64>: the files outside the phone folder that would put the
# key back: the fleet's own keys, and this Mac's local ones.
other_holder() {
  local f
  for f in "$SSH_DIR"/*.pub "$HOME"/.ssh/authorized_keys.d/*.pub; do
    [ -f "$f" ] && have_bytes "$f" && grep -qF -- "$1" "$f" && printf '%s\n' "$f"
  done
}

# Every file in the folder that holds the key goes, not only the one named: a
# conflict copy ("phone 2.pub") would keep a lost phone's key accepted. And it
# is called removed only once it is seen to be gone from authorized_keys.
cmd_remove_key() {
  local dir file="" want="" targets="" unread="" name f b64 fp rest pat tmp holder sync failed=0 changed=0 state
  [ -n "$SSH_DIR" ] && [ -d "$SSH_DIR" ] || die "the SSH folder is not there (SC_SSH_DIR): nothing was removed"
  dir="$SSH_DIR/authorized_keys.d"
  case "$operand" in
    SHA256:*) want="$operand" ;;
    *) file="$dir/$operand.pub"
       [ -f "$file" ] || die "no enrolled key is called $operand (remote-access keys)"
       have_bytes "$file" || die "cannot read $operand.pub (still in the cloud?), so its key cannot be checked: nothing was removed and it may still be accepted. Try again once it has downloaded"
       while read -r b64 fp _; do
         [ "$b64" = - ] || targets="$targets$b64 $fp"$'\n'
       done < <(keys_in "$file") ;;
  esac
  # A fingerprint may be found in the folder, elsewhere, or only still in
  # authorized_keys, from an earlier removal that no sync followed.
  if [ -n "$want" ]; then
    for f in "$dir"/*.pub "$SSH_DIR"/*.pub "$HOME"/.ssh/authorized_keys.d/*.pub "$AUTHORIZED"; do
      [ -f "$f" ] && have_bytes "$f" || continue
      while read -r b64 fp _; do
        [ "$fp" = "$want" ] && [ -z "$targets" ] && targets="$b64 $fp"$'\n'
      done < <(keys_in "$f")
    done
  fi
  for f in "$dir"/*.pub "$SSH_DIR"/*.pub "$HOME"/.ssh/authorized_keys.d/*.pub; do
    [ -f "$f" ] || continue
    have_bytes "$f" || unread="$unread ${f##*/}"
  done
  if [ -z "$targets" ]; then
    [ -z "$unread" ] || die "cannot read$unread (still in the cloud?): nothing was removed, and that key may still be accepted"
    if [ -n "$want" ]; then
      # A line added by hand with options is still a key sshd accepts.
      grep -qF -- " $want " < <(/usr/bin/ssh-keygen -l -E sha256 -f "$AUTHORIZED" 2>/dev/null) \
        && die "STILL ACCEPTED on this Mac: $want is in ~/.ssh/authorized_keys on a line that is not a plain key line. Delete that line"
      # A whole fingerprint that is nowhere is the check passing: what a
      # second run after a sync has to be able to say.
      if [[ "$want" =~ ^SHA256:[A-Za-z0-9+/]{43}$ ]]; then
        printf 'Not accepted on this Mac: no file here holds %s, and ~/.ssh/authorized_keys does not list it.\n' "$want"
        return 0
      fi
      die "not a fingerprint as remote-access keys prints it: $want"
    fi
    die "$operand.pub holds no plain key line, so there is nothing to check: delete the file yourself"
  fi

  tmpfile pat
  printf '%s' "$targets" | awk '{ print $1 }' >"$pat"
  if [ -n "$file" ]; then
    rm -f "$file" || die "could not remove $file"
    printf 'deleted %s\n' "${file##*/}"
    changed=1
  fi
  while IFS= read -r name; do
    f="$dir/$name.pub"
    have_bytes "$f" && grep -qFf "$pat" "$f" || continue
    if rest="$(grep -vFf "$pat" "$f")" && printf '%s\n' "$rest" | grep -qv '^[[:space:]]*\(#\|$\)'; then
      tmp="$(mktemp "$dir/.remove-key.XXXXXX")" || die "cannot write in $dir"
      TMPFILES="$TMPFILES $tmp"
      printf '%s\n' "$rest" >"$tmp" && chmod 644 "$tmp" && mv "$tmp" "$f" || die "could not rewrite $f"
      printf 'rewrote %s, keeping its other keys\n' "$name.pub"
    else
      rm -f "$f" || die "could not remove $f"
      printf 'deleted %s\n' "$name.pub"
    fi
    changed=1
  done < <(key_names)

  if ! sc_feature_off sshKeySync; then
    # Installed, the sync is `sync-ssh-keys` beside this command and there is
    # no `.sh` (2026-12-28: a removed key stayed in authorized_keys, because
    # only the checkout's file name was tried).
    sync="${SYNC_SSH_KEYS_BIN:-}"
    [ -n "$sync" ] || for sync in "${_LIBDIR%/lib}/sync-ssh-keys.sh" "${_LIBDIR%/lib}/sync-ssh-keys" "$HOME/.local/bin/sync-ssh-keys"; do
      [ -f "$sync" ] && break
    done
    /bin/bash "$sync" "$SSH_DIR" || printf 'sync-ssh-keys failed\n' >&2
  fi

  if [ -n "$unread" ]; then
    printf 'CANNOT TELL: could not read%s (still in the cloud?). It may hold the same key, which\n' "$unread"
    printf '  would then be accepted again. Run this again once it has downloaded.\n'
    failed=1
  fi
  while read -r b64 fp; do
    [ -n "$b64" ] || continue
    holder="$(other_holder "$b64")"
    live_has "$b64" "$fp"
    state=$?
    if [ "$state" = 0 ]; then
      printf 'STILL ACCEPTED on this Mac: %s is in ~/.ssh/authorized_keys.\n' "$fp"
      if [ -n "$holder" ]; then
        printf '  Still in %s: delete it there, then run sync-ssh-keys.\n' "${holder//$'\n'/ and }"
      elif sc_feature_off sshKeySync; then
        printf '  sc.features.sshKeySync is off here: run sync-ssh-keys, or delete its line.\n'
      else
        printf '  The sync did not rewrite the file (it never writes an empty one, nor through a\n'
        printf '  symlink): delete its line from ~/.ssh/authorized_keys.\n'
      fi
      printf '  Then check: remote-access remove-key %s\n' "$fp"
      failed=1
    elif [ "$state" = 2 ]; then
      printf 'CANNOT TELL whether %s is still accepted: ~/.ssh/authorized_keys cannot be read.\n' "$fp"
      failed=1
    elif [ -n "$holder" ]; then
      printf 'NOT WITHDRAWN: %s still holds %s, so a sync would accept it again.\n' "${holder//$'\n'/ and }" "$fp"
      failed=1
    elif [ -z "$unread" ]; then
      printf 'Removed %s: not accepted on this Mac.\n' "$fp"
    fi
  done <<<"$targets"
  [ "$changed" = 0 ] || printf 'Other Macs that use this folder accept it until their next key sync: run sync-ssh-keys there (or nix-switch).\n'
  return "$failed"
}

# ── Pairing ─────────────────────────────────────────────────────────────────
uri() { jq -rn --arg v "$1" '$v | @uri'; }

cmd_pair() {
  local url n address dns state reachable=0 keys=0 f pub qr
  command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
  [ -n "$NETWORKS" ] || die "no private network is chosen for this Mac (sc.remoteShell.networks); remote-access doctor"
  load_networks
  url="fleet-remote://pair?v=1&host=$(uri "$(sc_host)")&user=$(uri "$(id -un)")&port=$SSH_PORT"
  for n in $NETWORKS; do
    address="$(mesh_address "$n")" dns="$(mesh_name "$n")" state="$(mesh_state "$n")"
    [ -n "$address" ] && url="$url&$n.address=$(uri "$address")"
    [ -n "$dns" ] && url="$url&$n.dnsName=$(uri "$dns")"
    [ -n "$address$dns" ] && reachable=1
    [ "$state" = up ] || printf 'note: %s: %s\n' "$n" "$(mesh_state_text "$state")" >&2
  done
  [ "$reachable" = 1 ] || die "no chosen network gives this Mac an address yet; remote-access doctor"
  # The PUBLIC host key files: the app pins these, so the first connection is
  # not taken on trust.
  for f in ed25519 ecdsa rsa; do
    pub="${REMOTE_ACCESS_HOSTKEY_DIR:-/etc/ssh}/ssh_host_${f}_key.pub"
    [ -r "$pub" ] && key_info "$(head -n 1 "$pub")" || continue
    url="$url&hostkey=$(uri "$KEY_FP")"
    keys=$((keys + 1))
  done
  [ "$keys" -gt 0 ] || die "this Mac has no ssh host key yet: turn Remote Login on, run 'ssh localhost' once, then pair again"
  printf 'Add this Mac in the app with:\n\n%s\n\n' "$url"
  qr="${QRENCODE_BIN:-$(command -v qrencode 2>/dev/null)}"
  if [ -n "$qr" ] && [ -x "$qr" ]; then
    printf '%s' "$url" | "$qr" -t ANSIUTF8 || printf '(the QR code could not be drawn; use the URL)\n'
  fi
  printf 'It holds no secret. The phone'\''s own public key is enrolled separately: remote-access add-key\n'
}

# ── Sudo approvals ──────────────────────────────────────────────────────────
approve_on() {
  [ "${SC_PHONE_APPROVAL:-0}" = 1 ] \
    || die "phone approval is not on for this Mac: sc.features.phoneApproval = true; then nix-switch" 3
  [ -d "$APPROVE_ROOT/requests" ] || die "$APPROVE_ROOT is not there: run nix-switch"
}
# approvers: the enrolled names, one a line.
approvers() {
  local f
  for f in "$APPROVE_ROOT"/approvers/*.pub; do
    [ -f "$f" ] || continue
    f="${f##*/}"
    printf '%s\n' "${f%.pub}"
  done
}
# own_requests: the files of this user's requests.
own_requests() {
  local f
  for f in "$APPROVE_ROOT"/requests/*.req; do
    [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ] && printf '%s\n' "$f"
  done
}

# Exit 0 only when a sudo started now would reach the phone: the module is in
# sudo's stack, a key is enrolled and a watcher holds the lock. The Claude
# hook asks this before it skips its own dialog (scripts/claude-sudo-session.sh).
cmd_approvals_listening() {
  grep -q '^[[:space:]]*auth[[:space:]].*pam_fleet_approve\.so' "$APPROVE_SUDO_LOCAL" 2>/dev/null || return 1
  [ -n "$(approvers)" ] || return 1
  /usr/bin/perl "$_LIBDIR/phone-approve.pl" listening "$APPROVE_ROOT" >/dev/null 2>&1 || return 1
}

cmd_approvals_watch() {
  local names
  approve_on
  # A device that says which key it signs with is told when this Mac does not
  # have it, before it takes the one place to listen.
  if [ "$keyed" = 1 ]; then
    if names="$(enrolled_as "$key")"; then
      [ -n "$names" ] || die "that key is not enrolled for approval on this Mac: at the Mac, $APPROVER add NAME" 5
    else
      [ -n "$names" ] || die "cannot tell whether that key is enrolled: an approver cannot be read"
    fi
  fi
  cleanup
  # tmux for the pane of whoever is asking, the one `sessions` lists.
  TMUX_BIN="$TMUX_BIN" exec /usr/bin/perl "$_LIBDIR/phone-approve.pl" watch "$APPROVE_ROOT"
}

# One response line: its shape and the request it answers are checked here,
# the signature only by the module. Written whole, then renamed into place.
cmd_approvals_respond() {
  local line="" doc id decision req expires dir tmp
  command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
  approve_on
  # One line, not to end of file: the app may leave the channel open.
  IFS= read -r -n 4097 -t 30 line || [ -n "$line" ] || die "nothing was read: give one response line"
  [ "${#line}" -le 4095 ] || die "longer than a response can be"
  doc="$(printf '%s' "$line" | jq -c -s '
    if length == 1 and (.[0] | type) == "object" then .[0] else empty end
    | select((keys_unsorted - ["v", "id", "decision", "key", "sig"]) == [] and .v == 1
        and (.id | type == "string" and test("^[0-9a-f]{32}$"))
        and (.decision == "deny" or (.decision == "approve"
             and (.key | type == "string" and test("^SHA256:[A-Za-z0-9+/]{43}$"))
             and (.sig | type == "string" and test("^[A-Za-z0-9+/]{16,200}={0,2}$")))))
    | {v: 1, id, decision} + (if .decision == "approve" then {key, sig} else {} end)' 2>/dev/null)"
  [ -n "$doc" ] || die "not a response: see docs/phone-approval.md"
  id="$(printf '%s' "$doc" | jq -r .id)"
  decision="$(printf '%s' "$doc" | jq -r .decision)"
  req="$APPROVE_ROOT/requests/$id.req"
  [ -f "$req" ] && [ ! -L "$req" ] && [ -O "$req" ] || die "no request with that id is waiting for you"
  expires="$(jq -r '.expires' "$req" 2>/dev/null)"
  case "$expires" in ''|*[!0-9]*) die "that request cannot be read" ;; esac
  [ "$(date +%s)" -le "$expires" ] || die "that request has expired"
  dir="$APPROVE_ROOT/responses"
  tmp="$(mktemp "$dir/.rsp.XXXXXX")" || die "cannot write in $dir"
  TMPFILES="$TMPFILES $tmp"
  printf '%s\n' "$doc" >"$tmp" && mv -f "$tmp" "$dir/$id.rsp" || die "could not save the response in $dir"
  printf 'Answered %s: %s\n' "$id" "$decision"
}

cmd_approvals_list() {
  local f now out found=0
  command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
  approve_on
  now="$(date +%s)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    # Whatever a request holds, nothing of it moves or hides text here.
    if ! out="$(jq -r --argjson now "$now" '
      def safe: tostring | gsub("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}\\x{034F}\\x{115F}\\x{1160}\\x{17B4}\\x{17B5}\\x{180B}-\\x{180F}\\x{2060}-\\x{206F}\\x{2800}\\x{3164}\\x{FE00}-\\x{FE0F}\\x{FFA0}\\x{FFF0}-\\x{FFF8}\\x{E0000}-\\x{E0FFF}]"; "?");
      select(.expires >= $now)
      | "\(.id | safe)  \(.expires - $now)s left  pane \(.pane | safe)  in \(.cwd | safe)\n  \(.argv | map(safe) | join(" "))\(if .truncated then " [cut]" else "" end)\((.env // {}) | to_entries | map("\n  \(.key | safe)=\(.value | safe)") | join(""))"' "$f" 2>/dev/null)"; then
      out="A request cannot be read: $f"
    fi
    [ -z "$out" ] || { printf '%s\n' "$out"; found=1; }
  done < <(own_requests)
  [ "$found" = 1 ] || printf 'No request is waiting.\n'
}

# The module logs to syslog; macOS keeps that in the unified log, which an
# administrator may read.
cmd_approvals_log() {
  local raw lines
  tmpfile raw
  "${LOG_BIN:-/usr/bin/log}" show --last 24h --style compact \
    --predicate 'processImagePath == "/usr/bin/sudo" AND eventMessage BEGINSWITH "fleet-approve:"' >"$raw" 2>/dev/null \
    || die "the system log cannot be read by this account (log show needs an administrator)"
  lines="$(grep 'fleet-approve: id=' "$raw")" || [ "$?" = 1 ] || die "the system log could not be searched"
  lines="$(printf '%s\n' "$lines" | tail -n 50)"
  if [ -n "$lines" ]; then
    printf '%s\n' "$lines"
  else
    printf 'No approval or refusal in the last 24 hours.\n'
  fi
}

# Enrolling decides who may approve root's commands, so it is root's act. The
# tools it runs then come from the system only, not from the caller's PATH.
need_root() {
  [ "$("${ID_BIN:-/usr/bin/id}" -u)" = 0 ] \
    || die "$shown must run as root. At the Mac: $APPROVER ${shown#approver } $operand${1:-}"
  [ "$EUID" != 0 ] || { PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH; }
  [ -d "$APPROVE_ROOT/approvers" ] \
    || die "$APPROVE_ROOT is not there: sc.features.phoneApproval = true; then nix-switch"
}

# How much of the fingerprint the owner types off the phone. 12 base64
# characters are 70 bits: a key made to end like another cannot be searched
# for, as one of 36 bits (six characters) could be in minutes.
FP_TYPED=12

# enrolled_as <fingerprint>: the names of the approvers that hold that key.
# Fails when one of them cannot be read: that is not a key that differs.
enrolled_as() {
  local name unread=0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if ! key_info "$(head -n 1 "$APPROVE_ROOT/approvers/$name.pub" 2>/dev/null)"; then
      unread=1
    elif [ "$KEY_FP" = "$1" ]; then
      printf '%s\n' "$name"
    fi
  done < <(approvers)
  return "$unread"
}

# The terminal applications enrolment accepts, and the one place that says so:
# the program that holds the window, at this path, and what its signature must
# say. /System cannot be written; /Applications can, by an administrator, so
# those are checked. WezTerm and kitty are left out on purpose: they take typed
# text from other programs of yours (`wezterm cli send-text`, kitty's remote
# control).
TERMINAL_APPS='/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal|
/Applications/iTerm.app/Contents/MacOS/iTerm2|anchor apple generic and identifier "com.googlecode.iterm2"
/Applications/Ghostty.app/Contents/MacOS/ghostty|anchor apple generic and identifier "com.mitchellh.ghostty"'

# code_fact <field> <codesign args...>: one line of what codesign says.
code_fact() {
  local field="$1" out
  shift
  out="$("${CODESIGN_BIN:-/usr/bin/codesign}" -d --verbose=3 "$@" 2>&1)" || return 1
  out="$(printf '%s\n' "$out" | sed -n "s/^$field=//p")"
  [ -n "$out" ] && printf '%s\n' "$out"
}

# known_terminal <pid>: the program that process runs is one of TERMINAL_APPS.
# The path comes from codesign, which asks the kernel: ps shows argv[0], so a
# tmux server started as `login` passed a check of names (2026-12-28). For an
# application outside /System the file must also be signed as listed and be the
# code that is running, not one put at the path since.
known_terminal() {
  local exe hash path wanted arch
  exe="$(code_fact Executable "+$1")" || return 1
  while IFS='|' read -r path wanted; do
    [ "$exe" = "$path" ] || continue
    [ -n "$wanted" ] || return 0
    "${CODESIGN_BIN:-/usr/bin/codesign}" --verify "-R=$wanted" "$path" >/dev/null 2>&1 || return 1
    hash="$(code_fact CDHash "+$1")" || return 1
    for arch in arm64e arm64 x86_64; do
      [ "$(code_fact CDHash -a "$arch" "$path")" != "$hash" ] || return 0
    done
    return 1
  done <<<"$TERMINAL_APPS"
  return 1
}

# A program that can type into this terminal can answer for the owner: having
# put its own key in the clipboard, it knows how that key's fingerprint ends.
# Reproduced with `tmux send-keys` and with TIOCSTI from a job on the same
# terminal (2026-12-28). So, for every terminal that this command or an ancestor
# of it has -- two under sudo, which runs a command on a pty of its own
# (use_pty) -- an ancestor holds its other end, nothing else is on it or has it
# open, and no ancestor is tmux or screen, whatever TMUX says. And it is
# allow, not deny: the window itself, the terminal furthest up, must be held by
# a known terminal application (known_terminal above).
#
# THE ONLY PASS IS THE WORD ok. Every step must succeed and say something that
# can be true, and anything else refuses. This guard once let everything through
# because awk would not take a newline in -v and its empty output read as
# nothing found (2026-12-28). lsof's -F fields: p<pid>, f<fd>, r<device>;
# the two ends of pty N are devices 15,N and 16,N (measured, macOS 27.4).
private_terminal() {
  local ps="${PS_BIN:-/bin/ps}" lsof="${LSOF_BIN:-/usr/sbin/lsof}" awk="${AWK_BIN:-/usr/bin/awk}"
  local table held tty ttys pid names=/dev/ptmx verdict shape='^( ttys[0-9]+)+$'
  local holders='^ok( [0-9]+)+$'
  # A process name that is not UTF-8 made awk fail, and nobody could enrol.
  local -x LC_ALL=C
  local blind="cannot tell what else could type into this terminal, so nothing was enrolled. Try again in a new Terminal window"
  tmpfile table
  tmpfile held
  "$ps" -axo pid=,ppid=,tty=,comm= >"$table" && [ -s "$table" ] || die "ps failed: $blind"
  ttys="$("$awk" -v me=$$ '
    !/^ *[0-9]+ +[0-9]+ +[^ ]+/ { bad = 1 }
    { up[$1] = $2; on[$1] = $3 }
    END {
      if (bad) exit 3
      for (p = me; p != 1; p = up[p]) {
        if (!(p in up) || seen[p]++) exit 3
        if (on[p] ~ /^ttys[0-9]+$/ && !got[on[p]]++) list = list " " on[p]
      }
      print list
    }' "$table")" && [[ $ttys =~ $shape ]] || die "this command's terminals cannot be read: $blind"
  for tty in $ttys; do names="$names /dev/$tty"; done
  # One call for all of them: it takes up to 3 s here (measured 2026-12-28).
  "$lsof" -n -w -F pr $names >"$held" 2>/dev/null && [ -s "$held" ] || die "lsof failed: $blind"
  # Again, after lsof: what has gone by now can type nothing more.
  "$ps" -axo pid=,ppid=,tty=,comm= >"$table" && [ -s "$table" ] || die "ps failed: $blind"
  verdict="$("$awk" -v me=$$ -v ttys="$ttys" '
    function called(p,   s) { s = what[p]; sub(/.*\//, "", s); return s }
    function ours(p,   hops) { for (; (p in up) && p != 1 && hops++ < 64; p = up[p]) if (p == me) return 1; return 0 }
    function say(v) { verdict = v; exit }
    FILENAME == ARGV[1] {
      if ($0 !~ /^ *[0-9]+ +[0-9]+ +[^ ]+/ || ($1 in up)) say("unreadable")
      up[$1] = $2; on[$1] = $3
      s = $0; sub(/^ *[0-9]+ +[0-9]+ +[^ ]+ */, "", s); what[$1] = s; next
    }
    /^p[0-9]+$/ { pid = substr($0, 2); next }
    /^f./ { next }
    /^r0x[0-9a-f]+$/ { if (pid == "") say("unreadable"); dev = substr($0, 2); has[dev] = has[dev] " " pid; next }
    { say("unreadable") }
    END {
      if (verdict == "") {
        for (p = me; p != 1 && (p in up) && !anc[p]; p = up[p]) {
          anc[p] = 1
          if (tolower(called(p)) ~ /^-?(tmux|screen)($|[: ])/) verdict = "no: it runs under tmux or screen"
        }
        if (p != 1) verdict = "unreadable"
        anc[1] = 1
      }
      count = split(ttys, t, " ")
      if (verdict == "" && count < 1) verdict = "unreadable"
      for (i = 1; verdict == "" && i <= count; i++) {
        minor = substr(t[i], 5) + 0
        other = sprintf("0x%x", 15 * 16777216 + minor); own = sprintf("0x%x", 16 * 16777216 + minor)
        m = split(has[other], h, " "); found = 0
        for (j = 1; j <= m; j++)
          if (anc[h[j]] || ours(h[j])) found = 1
          else if (h[j] in up) verdict = "no: " called(h[j]) " (" h[j] ") holds the other end of " t[i]
        if (!found && verdict == "") verdict = "no: who holds " t[i] " cannot be seen"
        # The last one is the window.
        if (i == count) {
          for (j = 1; j <= m; j++) if (anc[h[j]] && !listed[h[j]]++) window = window " " h[j]
          if (window == "" && verdict == "") verdict = "no: who holds " t[i] " cannot be seen"
        }
        m = split(has[own], o, " "); found = 0
        for (j = 1; j <= m; j++)
          if (anc[o[j]] || ours(o[j])) found = 1
          else if (o[j] in up) verdict = "no: " called(o[j]) " (" o[j] ") has " t[i] " open"
        if (!found && verdict == "") verdict = "no: who has " t[i] " open cannot be seen"
        for (p in up) if (on[p] == t[i] && !anc[p] && !ours(p)) verdict = "no: " called(p) " (" p ") is on " t[i] " too"
      }
      print (verdict == "" ? "ok" window : verdict)
    }' "$table" "$held")" || die "what is on this terminal cannot be judged: $blind"
  case "$verdict" in
    'ok '*) [[ $verdict =~ $holders ]] || die "what is on this terminal cannot be judged: $blind" ;;
    'no: '*) die "${verdict#no: }: something there could type the answer for you, so nothing was enrolled. Use a new Terminal window with nothing else running in it, outside tmux and screen (a window that opens into tmux: detach it first with the prefix key, then d)" ;;
    *) die "what is on this terminal cannot be judged: $blind" ;;
  esac
  for pid in ${verdict#ok }; do
    known_terminal "$pid" \
      || die "this window is not held by a terminal that is accepted here, so nothing was enrolled. Run approver add from Terminal, outside tmux and screen (not over ssh)"
  done
}

# confirm_fingerprint <fingerprint>: the owner types its end as the PHONE shows
# it, at the terminal and nowhere else. It is not printed here, so it cannot be
# copied from the screen. That catches a key put in the clipboard or the pipe in
# place of the phone's, as long as private_terminal holds: what can type here
# knows its own key's end.
confirm_fingerprint() {
  local typed="" shape='^SHA256:[A-Za-z0-9+/]{43}$'
  # Against an empty one, typing nothing would match.
  [[ $1 =~ $shape ]] || die "the key's fingerprint cannot be read: nothing was enrolled"
  { : </dev/tty; } 2>/dev/null || die "approver add needs a terminal: it asks you to type the end of the fingerprint the phone shows"
  private_terminal
  # What was typed, or pushed into the terminal, before the question is no answer.
  /usr/bin/perl -MPOSIX -e 'exit(defined tcflush(0, TCIFLUSH) ? 0 : 1)' </dev/tty \
    || die "cannot empty the terminal's input: nothing was enrolled"
  printf 'The key that was read has the fingerprint\n  %s............\nIts last %d characters are left out. Type them as the PHONE shows them: ' \
    "${1%????????????}" "$FP_TYPED" >/dev/tty
  IFS= read -r typed </dev/tty || die "nothing was typed: nothing was enrolled"
  [ "$typed" = "${1: -$FP_TYPED}" ] \
    || die "that is not how this key's fingerprint ends, so nothing was enrolled. If the start above is not the phone's either, something gave this command another key than the phone's: find out what before trying again"
}

cmd_approver_add() {
  local input="" dir tmp fp held
  need_root " --clipboard"
  dir="$APPROVE_ROOT/approvers"
  [ ! -e "$dir/$operand.pub" ] || die "there is already an approver called $operand: approver remove $operand first"
  if [ "$clipboard" = 1 ]; then
    input="$("${PBPASTE_BIN:-/usr/bin/pbpaste}")" || die "could not read the clipboard"
  elif [ -t 0 ]; then
    read_paste
    input="$PASTED"
    case "$input" in *"PRIVATE KEY"*) private_pasted ;; esac
    [ "$PASTE_EXTRA" = 0 ] || die "more than one line was read: one public key at a time"
  else
    input="$(head -c 65536)"
  fi
  parse_key "$input"
  # ssh-keygen has checked that the point is on the curve.
  case "$KEY_LINE" in
    'ecdsa-sha2-nistp256 '*) ;;
    *) die "not an approval key: it must be an ecdsa-sha2-nistp256 line, the one the app shows for approvals" ;;
  esac
  tmp="$(mktemp "$dir/.add.XXXXXX")" || die "cannot write in $dir"
  TMPFILES="$TMPFILES $tmp"
  # The module reads at most 1024 bytes, so a long comment is cut.
  printf '%s\n' "ecdsa-sha2-nistp256 $KEY_B64${KEY_COMMENT:+ ${KEY_COMMENT:0:200}}" >"$tmp" \
    && chmod 644 "$tmp" && { [ "$EUID" != 0 ] || chown 0:0 "$tmp"; } \
    || die "could not save the key in $dir"
  # From here on the key is the one in root's own file, under a name the module
  # does not read: what is checked is what gets the name.
  parse_key "$(head -n 1 "$tmp")"
  fp="$KEY_FP"
  local unread=0
  held="$(enrolled_as "$fp")" || unread=1
  [ -z "$held" ] || die "that key is already enrolled as ${held//$'\n'/ and }: nothing was added"
  [ "$unread" = 0 ] || die "cannot read every enrolled key, so cannot tell whether this one is among them: nothing was added (remote-access approver list shows which)"
  confirm_fingerprint "$fp"
  # mv -n leaves an existing name alone and still exits 0.
  mv -n "$tmp" "$dir/$operand.pub" && [ ! -e "$tmp" ] || die "could not save the key in $dir: nothing was enrolled"
  # Said from the file sudo will read, not from what was checked on the way.
  key_info "$(head -n 1 "$dir/$operand.pub")" && fp="$KEY_FP" \
    || die "enrolled $operand, but cannot read it back: run $APPROVER remove $operand"
  printf 'Enrolled %s  %s\nThis phone can now approve sudo on this Mac.\n' "$operand" "$fp"
  printf 'Compare ALL of it with the phone. Read it in a root shell of another window, since what can type here can draw here:\n  /usr/bin/ssh-keygen -lf %s\n' "$dir/$operand.pub"
  printf 'If any of it differs, run:\n  %s remove %s\n' "$APPROVER" "$operand"
}

cmd_approver_list() {
  local name found=0 file
  if [ "$json" = 1 ]; then
    local jq="${JQ_BIN:-jq}" entries
    command -v "$jq" >/dev/null 2>&1 || die "jq is not on PATH"
    tmpfile entries
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      file="$APPROVE_ROOT/approvers/$name.pub"
      KEY_FP=""
      key_info "$(head -n 1 "$file" 2>/dev/null)" || KEY_FP=""
      "$jq" -nc --arg name "$name" --arg fp "$KEY_FP" --argjson added "$(/usr/bin/stat -f %m "$file" 2>/dev/null || echo 0)" \
        '{name: $name, fingerprint: (if $fp == "" then null else $fp end), added: $added}' >>"$entries" \
        || die "cannot list the approver $name, so no list is given"
    done < <(approvers)
    "$jq" -sc . "$entries" || die "cannot list the approvers"
    return
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    found=1
    if key_info "$(head -n 1 "$APPROVE_ROOT/approvers/$name.pub" 2>/dev/null)"; then
      printf '%s  %s\n' "$name" "$KEY_FP"
    else
      printf '%s  (not a key: remove it)\n' "$name"
    fi
  done < <(approvers)
  [ "$found" = 1 ] || printf 'No approver is enrolled. At the Mac: %s add NAME --clipboard\n' "$APPROVER"
}

cmd_approver_remove() {
  local file fp="" held="" unread=0
  need_root
  file="$APPROVE_ROOT/approvers/$operand.pub"
  [ -e "$file" ] || die "no approver is called $operand (remote-access approver list)"
  ! key_info "$(head -n 1 "$file" 2>/dev/null)" || fp="$KEY_FP"
  rm -f "$file" && [ ! -e "$file" ] || die "could not remove $file: it can still approve"
  held="$(enrolled_as "$fp")" || unread=1
  [ -z "$held" ] || die "removed $operand, but NOT WITHDRAWN: the same key is still enrolled as ${held//$'\n'/ and }, so that phone can still approve sudo. Remove that too"
  [ -n "$fp" ] && [ "$unread" = 0 ] || die "removed $operand, but cannot tell whether its key is still enrolled under another name: compare what is left in $APPROVE_ROOT/approvers (ssh-keygen -lf on each)"
  printf 'Removed %s: it can no longer approve sudo on this Mac.\n' "$operand"
}

# ── status and doctor ───────────────────────────────────────────────────────
line() { printf '%-10s %s\n' "$1" "$2"; }
fix()  { [ "$cmd" = doctor ] && printf '%-10s fix: %s\n' "" "$1"; return 0; }

network_fix() {  # network_fix <net> <state>
  case "$1:$2" in
    tailscale:absent) fix "sc.features.tailscale = true; in this host's default.nix, then nix-switch" ;;
    tailscale:signed-out|tailscale:down) fix "sudo tailscale up --accept-dns=false" ;;
    netbird:absent) fix "install your organisation's NetBird client; fleet does not install or set it up for this" ;;
    netbird:signed-out) fix "netbird up, and sign in with your organisation's login" ;;
    netbird:down) fix "netbird up" ;;
    netbird:no-peers) fix "ask whoever runs the NetBird server to let your phone reach this Mac (its access rules)" ;;
  esac
}

cmd_status() {
  local n state address name peers text up=0 sshd=0 banner names enrolled=0 waiting=0 k b64 joined=""
  [ "${SC_REMOTE_SHELL:-0}" = 1 ] || {
    line route "Remote Login is not declared for this Mac (sc.features.remoteShell is off)"
    fix "sc.features.remoteShell = true; in this host's default.nix, then nix-switch"
  }
  if [ -z "$NETWORKS" ]; then
    line network "none chosen: sshd admits logins from any address; set sc.remoteShell.networks to limit it"
    fix "sc.remoteShell.networks = [ \"tailscale\" ]; or [ \"netbird\" ]; in this host's default.nix, then nix-switch"
  fi
  load_networks
  for n in $NETWORKS; do
    state="$(mesh_state "$n")" address="$(mesh_address "$n")" name="$(mesh_name "$n")" peers="$(mesh_peers "$n")"
    text="$(mesh_state_text "$state")"
    if [ -n "$address" ]; then
      # After a sentence, a bare address reads as part of it.
      [ "$state" = up ] && text="$text, $address" || text="$text; this Mac is $address"
      text="$text${name:+ ($name)}"
    fi
    [ "$state" = up ] && [ -n "$peers" ] && text="$text, ${peers%/*} of ${peers#*/} other devices connected"
    line "$n" "$text"
    if [ "$state" = up ]; then up=1; else network_fix "$n" "$state"; fi
  done

  # The banner, not the port: launchd holds the socket, so the port opens even
  # when sshd dies on a configuration it cannot read.
  banner="$(printf '' | "${NC_BIN:-/usr/bin/nc}" -G 1 -w 1 127.0.0.1 "$SSH_PORT" 2>/dev/null | head -n 1)"
  case "$banner" in
    SSH-*) sshd=1; line sshd "answering on this Mac, port $SSH_PORT" ;;
    *) line sshd "not answering on port $SSH_PORT"
       fix "grant-fda && nix-switch, or System Settings > General > Sharing > Remote Login" ;;
  esac

  while IFS= read -r k; do
    enrolled=$((enrolled + 1))
    joined="$joined${joined:+, }$k"
    if ! have_bytes "$SSH_DIR/authorized_keys.d/$k.pub"; then
      waiting=$((waiting + 1))
      continue
    fi
    while read -r b64 _; do
      [ "$b64" = - ] || authorised "$b64" || waiting=$((waiting + 1))
    done < <(keys_in "$SSH_DIR/authorized_keys.d/$k.pub")
  done < <(key_names)
  if [ "$enrolled" = 0 ]; then
    line "phone key" "none enrolled"
    fix "copy the public key on the phone, then: remote-access add-key --clipboard"
  elif [ "$waiting" -gt 0 ]; then
    line "phone key" "$joined; $waiting not in ~/.ssh/authorized_keys yet"
    fix "sync-ssh-keys"
  else
    line "phone key" "$joined"
  fi

  tmux_probe
  if [ "$TMUX_UP" = 1 ]; then
    names=sessions; [ "$TMUX_COUNT" = 1 ] && names=session
    line tmux "server up, $TMUX_COUNT $names"
  elif [ "$TMUX_HUNG" = 1 ]; then
    line tmux "server not answering"
    fix "close what hangs it, or at the Mac: tmux kill-server (ends every session)"
  else
    line tmux "server not running"
    fix "remote-access attach starts it; at the Mac, open a terminal and run: tm"
  fi

  if [ "${SC_PHONE_APPROVAL:-0}" = 1 ]; then
    k="$(approvers)"
    if [ -n "$k" ]; then
      line approval "sudo can be approved by: ${k//$'\n'/, }"
    else
      line approval "on, but no approver is enrolled, so no phone can approve sudo"
      fix "at the Mac: $APPROVER add NAME --clipboard"
    fi
  fi

  [ "$up" = 1 ] && [ "$sshd" = 1 ]
}

case "$cmd" in
  status|doctor) cmd_status ;;
  sessions) cmd_sessions ;;
  pair) cmd_pair ;;
  add-key) cmd_add_key ;;
  keys) cmd_keys ;;
  remove-key) cmd_remove_key ;;
  attach) cmd_attach ;;
  approvals-watch) cmd_approvals_watch ;;
  approvals-respond) cmd_approvals_respond ;;
  approvals-list) cmd_approvals_list ;;
  approvals-log) cmd_approvals_log ;;
  approvals-listening) cmd_approvals_listening ;;
  approver-add) cmd_approver_add ;;
  approver-list) cmd_approver_list ;;
  approver-remove) cmd_approver_remove ;;
esac
