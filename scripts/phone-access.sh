#!/usr/bin/env bash
# phone-access: the phone's terminal route into this Mac, in one command --
# what can carry a session, what the app needs to add this Mac, which phone
# keys are enrolled, and every tmux session.
#
# WHY ONE COMMAND (2026-12-28). The route is several parts that each fail
# quietly: a private network (hosts/common/remote-shell.nix admits logins from
# it only), sshd, a key in ~/.ssh/authorized_keys and the tmux server. And an
# app on the phone talks to this Mac through this command alone, so it never
# hardcodes a path, a tmux format or a network client. `sessions --json` and
# the `pair` URL are therefore a CONTRACT (docs/phone-access.md): add fields,
# never rename or retype one without raising `version`.
#
# It changes nothing but the phone's own public key files (add-key,
# remove-key): no network is brought up, sshd is not touched, and `attach`
# starts only the tmux server a terminal at the Mac would start.
#
# The variables TMUX_BIN, TAILSCALE_BIN, NETBIRD_BIN, NC_BIN, PBPASTE_BIN,
# QRENCODE_BIN, TMUX_GUI_SERVER_BIN and PHONE_ACCESS_HOSTKEY_DIR name other
# tools and files, for the tests.
set -uo pipefail

usage() {
  cat <<'USAGE'
Usage: phone-access <command>

  status                        what can carry a session now (exit 0), or not (exit 1)
  doctor                        status, with the fix for each failure
  sessions [--json]             every tmux session, window and pane
  pair                          what the app needs to add this Mac: a URL, and a QR
                                code when qrencode is installed
  add-key [NAME] [--clipboard]  enrol one ssh PUBLIC key, read from stdin or the
                                clipboard
  keys                          the enrolled phone keys
  remove-key NAME               withdraw one
  attach TARGET                 attach to a tmux session, window or pane
USAGE
}
usage_error() { printf 'phone-access: %s\n' "$1" >&2; usage >&2; exit 2; }
die() { printf 'phone-access: %s\n' "$1" >&2; exit 1; }
# A key's name becomes a file name in a synced folder.
valid_name() {
  case "$1" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;; esac
  [ "${#1}" -le 64 ]
}

# Arguments first, before anything is read: --help only prints help, and an
# unknown word exits 2.
cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
  -h|--help) usage; exit 0 ;;
  status|doctor|sessions|pair|add-key|keys|remove-key|attach) ;;
  '') usage_error "a command is needed" ;;
  *) usage_error "unknown command: $cmd" ;;
esac
json=0 clipboard=0 operand=""
for a in "$@"; do
  case "$a" in
    -h|--help) usage; exit 0 ;;
    --json) [ "$cmd" = sessions ] || usage_error "unknown option for $cmd: $a"; json=1 ;;
    --clipboard) [ "$cmd" = add-key ] || usage_error "unknown option for $cmd: $a"; clipboard=1 ;;
    -*) usage_error "unknown option for $cmd: $a" ;;
    *) case "$cmd" in
         add-key|remove-key|attach) [ -z "$operand" ] || usage_error "unexpected argument: $a"; operand="$a" ;;
         *) usage_error "unexpected argument: $a" ;;
       esac ;;
  esac
done
case "$cmd" in
  attach) [ -n "$operand" ] || usage_error "attach needs a TARGET" ;;
  remove-key) [ -n "$operand" ] || usage_error "remove-key needs a NAME" ;;
esac
case "$cmd" in
  add-key|remove-key)
    if [ -n "$operand" ] && ! valid_name "$operand"; then
      usage_error "not a key name (letters, digits, '.', '_' and '-', up to 64): $operand"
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

# An `ssh mac phone-access ...` from the app is a non-login shell.
sc_seed_path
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

TMPFILES=""
cleanup() { local f; for f in $TMPFILES; do rm -f "$f"; done; }
trap cleanup EXIT
# tmpfile <var>: a scratch file, its path in <var>. The local's own name is
# one no caller uses: printf -v would otherwise write here and not to theirs.
tmpfile() {
  local _tf
  _tf="$(mktemp "${TMPDIR:-/tmp}/phone-access.XXXXXX")" || die "cannot make a temporary file"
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
    # A record that is not one costs its own pane, never the listing; none
    # understood at all is an error, not an empty Mac.
    ($raw | split("\u001e\n") | map(select(length > 0) | split("\u001f")
      | select(length == 14)
      | {sid: .[0], sname: .[1], attached: (.[2] | int), windex: (.[3] | int), wid: .[4],
         wname: .[5], pindex: (.[6] | int), id: .[7], command: .[8], activity: (.[9] | int),
         width: (.[10] | int), height: (.[11] | int), title: .[12],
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
  # "" forces a string comparison: awk would call 1 and 01 the same number.
  SESSION_ID="$(WANT="$1" awk -F '\037' '($2 "") == (ENVIRON["WANT"] "") { print $1; exit }' "$out")"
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
  [ "$TMUX_UP" = 1 ] || die "no tmux server is running and the login-session one did not start: log in at the Mac, or see phone-access doctor"
  if ! is_id "$operand"; then
    session_id_of "$operand" || die "no session is called $operand (phone-access sessions)"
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
# read_pub <file>: its first key line, fetched from iCloud first when this Mac
# holds only the placeholder (reading one blocks with no bound).
read_pub() {
  if ! has_local_bytes "$1"; then
    cloud_fetch_bytes "$1" "${PHONE_ACCESS_FETCH_WAIT:-10}" >&2 || return 1
  fi
  grep -v '^[[:space:]]*\(#\|$\)' "$1" | head -n 1 | tr -d '\r'
}

# key_info <line>: KEY_FP and KEY_KIND, or 1 when ssh-keygen rejects the line.
key_info() {
  local f out
  tmpfile f
  printf '%s\n' "$1" >"$f"
  out="$(/usr/bin/ssh-keygen -l -E sha256 -f "$f" 2>/dev/null)" || return 1
  KEY_FP="$(printf '%s\n' "$out" | awk '{ print $2 }')"
  KEY_KIND="$(printf '%s\n' "$out" | sed -n 's/.*(\([A-Za-z0-9-]*\))$/\1/p')"
}

# parse_key <text>: exactly one public key on one line, rebuilt from its fields
# into KEY_LINE (with KEY_B64, KEY_COMMENT). The same forms sync-ssh-keys
# installs, so nothing is accepted here that it would then refuse; a line with
# options (command="...") or a certificate is not one of them. The input is
# never echoed: it may be a private key.
parse_key() {
  local lines kind rest
  case "$1" in
    *"PRIVATE KEY"*) die "that is a PRIVATE key. It never leaves the device that made it: give the PUBLIC half (the .pub line)" ;;
  esac
  lines="$(printf '%s\n' "$1" | tr -d '\r' | sed '/^[[:space:]]*$/d')"
  [ -n "$lines" ] || die "nothing was read: give one ssh public key"
  [ "$(printf '%s\n' "$lines" | grep -c .)" -eq 1 ] || die "more than one line was read: one public key at a time"
  read -r kind KEY_B64 rest <<<"$lines"
  case "$kind" in
    ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) ;;
    *) die "not a public key line: it must be '<type> <base64> [comment]' (options and certificates are refused)" ;;
  esac
  case "$KEY_B64" in ''|*[!A-Za-z0-9+/=]*) die "not a public key line: the key is not base64" ;; esac
  KEY_COMMENT="$(printf '%s' "$rest" | LC_ALL=C tr -d '[:cntrl:]')"
  KEY_LINE="$kind $KEY_B64${KEY_COMMENT:+ $KEY_COMMENT}"
  key_info "$KEY_LINE" || die "ssh-keygen does not accept that key (cut off while copying?)"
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
  local input="" dir f name other b64 tmp n
  [ -n "$SSH_DIR" ] || die "paths.env names no SSH folder (SC_SSH_DIR): run nix-switch once"
  [ -d "$SSH_DIR" ] || die "the SSH folder is not there: $SSH_DIR (sign in to iCloud Drive, or make it with mkdir -p)"
  if [ "$clipboard" = 1 ]; then
    input="$("${PBPASTE_BIN:-/usr/bin/pbpaste}")" || die "could not read the clipboard"
  elif [ -t 0 ]; then
    printf 'Paste the public key and press Return: ' >&2
    IFS= read -r input
  else
    input="$(head -c 65536)"
  fi
  parse_key "$input"
  dir="$SSH_DIR/authorized_keys.d"
  while IFS= read -r other; do
    read -r _ b64 _ <<<"$(read_pub "$dir/$other.pub")"
    if [ "$b64" = "$KEY_B64" ]; then
      printf 'Already enrolled as %s  %s  (%s)\n' "$other" "$KEY_FP" "$KEY_KIND"
      return 0
    fi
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
  printf '%s\n' "$KEY_LINE" >"$tmp" && chmod 644 "$tmp" && mv -n "$tmp" "$dir/$name.pub" \
    || die "could not save the key in $dir"
  printf 'Enrolled %s  %s  (%s)\n' "$name" "$KEY_FP" "$KEY_KIND"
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
  local name line b64 found=0
  while IFS= read -r name; do
    found=1
    line="$(read_pub "$SSH_DIR/authorized_keys.d/$name.pub")"
    if [ -z "$line" ] || ! key_info "$line"; then
      printf '%s  (cannot be read as a public key)\n' "$name"
      continue
    fi
    read -r _ b64 _ <<<"$line"
    if authorised "$b64"; then
      printf '%s  %s  (%s)\n' "$name" "$KEY_FP" "$KEY_KIND"
    else
      printf '%s  %s  (%s)  not in ~/.ssh/authorized_keys yet: sync-ssh-keys\n' "$name" "$KEY_FP" "$KEY_KIND"
    fi
  done < <(key_names)
  [ "$found" = 1 ] || printf 'No phone key is enrolled. Copy the public key on the phone, then: phone-access add-key --clipboard\n'
}

# others_left: does any *.pub remain for sync-ssh-keys to compose from.
others_left() {
  local f
  for f in "$SSH_DIR"/*.pub "$SSH_DIR"/authorized_keys.d/*.pub "$HOME"/.ssh/authorized_keys.d/*.pub; do
    [ -f "$f" ] && return 0
  done
  return 1
}

cmd_remove_key() {
  local file line b64=""
  file="$SSH_DIR/authorized_keys.d/$operand.pub"
  [ -n "$SSH_DIR" ] && [ -f "$file" ] || die "no enrolled key is called $operand (phone-access keys)"
  line="$(read_pub "$file")"
  read -r _ b64 _ <<<"$line"
  rm -f "$file" || die "could not remove $file"
  printf 'Removed %s\n' "$operand"
  [ -n "$b64" ] && authorised "$b64" || return 0
  if others_left; then
    printf '  STILL ACCEPTED until ~/.ssh/authorized_keys is rebuilt: run sync-ssh-keys\n'
  else
    # sync-ssh-keys never replaces authorized_keys with an empty one, so the
    # last key is not withdrawn by rebuilding.
    printf '  STILL ACCEPTED: it is the last key, and sync-ssh-keys never writes an empty\n'
    printf '  authorized_keys. Delete its line from ~/.ssh/authorized_keys yourself.\n'
  fi
}

# ── Pairing ─────────────────────────────────────────────────────────────────
uri() { jq -rn --arg v "$1" '$v | @uri'; }

cmd_pair() {
  local url n address dns state reachable=0 keys=0 f pub qr
  command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
  [ -n "$NETWORKS" ] || die "no private network is chosen for this Mac (sc.remoteShell.networks); phone-access doctor"
  load_networks
  url="fleet-remote://pair?v=1&host=$(uri "$(sc_host)")&user=$(uri "$(id -un)")&port=$SSH_PORT"
  for n in $NETWORKS; do
    address="$(mesh_address "$n")" dns="$(mesh_name "$n")" state="$(mesh_state "$n")"
    [ -n "$address" ] && url="$url&$n.address=$(uri "$address")"
    [ -n "$dns" ] && url="$url&$n.dnsName=$(uri "$dns")"
    [ -n "$address$dns" ] && reachable=1
    [ "$state" = up ] || printf 'note: %s: %s\n' "$n" "$(mesh_state_text "$state")" >&2
  done
  [ "$reachable" = 1 ] || die "no chosen network gives this Mac an address yet; phone-access doctor"
  # The PUBLIC host key files: the app pins these, so the first connection is
  # not taken on trust.
  for f in ed25519 ecdsa rsa; do
    pub="${PHONE_ACCESS_HOSTKEY_DIR:-/etc/ssh}/ssh_host_${f}_key.pub"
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
  printf 'It holds no secret. The phone'\''s own public key is enrolled separately: phone-access add-key\n'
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
    read -r _ b64 _ <<<"$(read_pub "$SSH_DIR/authorized_keys.d/$k.pub")"
    [ -n "$b64" ] && authorised "$b64" || waiting=$((waiting + 1))
  done < <(key_names)
  if [ "$enrolled" = 0 ]; then
    line "phone key" "none enrolled"
    fix "copy the public key on the phone, then: phone-access add-key --clipboard"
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
    fix "phone-access attach starts it; at the Mac, open a terminal and run: tm"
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
esac
