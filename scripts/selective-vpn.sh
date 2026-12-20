#!/usr/bin/env bash
# The selective VPN's user command (deployed as ~/.local/bin/selective-vpn on
# hosts with sc.selectiveVpn.enable; hosts/common/selective-vpn.nix).
#
#   selective-vpn [status]   what is declared and what is running, one fact per line
#   selective-vpn key        fetch this account's NordLynx private key with a
#                            NordVPN access token and store it in secrets.env.age
#
# The key step needs a NordVPN access token: Nord Account > NordVPN > Manual
# setup > Generate new token. The token and the key are held in shell
# variables and handed on through stdin only: never argv (every user can read
# a process's arguments through ps), never printed.

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
SCRIPT_DIR="$(dirname "$_LIBDIR")"
unset _LIBDIR

sc_seed_path

# Test overrides; the defaults are the paths the module and the daemon use.
BASE="${SVPN_ETC_BASE:-/etc/selective-vpn/base.json}"
STATE_DIR="${SVPN_STATE_DIR:-/var/db/selective-vpn}"
RESOLVER_DIR="${SVPN_RESOLVER_DIR:-/etc/resolver}"
API="${SVPN_API:-https://api.nordvpn.com}"
# The root daemon's log, in root-only /var/log (0644, readable here).
LOG="${SVPN_LOG:-/var/log/selective-vpn.log}"
MARKER="# selective-vpn: written by selective-vpn-daemon.sh, removed on exit"

cmd_key() {
  local token json key
  if [ ! -t 0 ]; then
    echo "selective-vpn key reads the token from the terminal; run it in one." >&2
    return 2
  fi
  printf 'NordVPN access token (Nord Account > NordVPN > Manual setup; input hidden): ' >&2
  IFS= read -rs token
  printf '\n' >&2
  [ -n "$token" ] || { echo "no token given" >&2; return 2; }
  case "$token" in
    *[!A-Za-z0-9]*) echo "that does not look like a NordVPN access token (letters and digits only)" >&2; return 2 ;;
  esac
  # Basic auth, user "token", password = the access token, handed to curl as a
  # config file on stdin (-K -) so it never appears in argv.
  if ! json=$(printf 'user = "token:%s"\n' "$token" \
      | curl -fsS --max-time 20 --retry 2 -K - "$API/v1/users/services/credentials"); then
    unset token
    echo "Nord's API refused the token or could not be reached (curl said so above)." >&2
    return 1
  fi
  unset token
  key=$(jq -r '.nordlynx_private_key // empty' <<<"$json" 2>/dev/null)
  unset json
  if ! [[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
    unset key
    echo "the answer holds no NordLynx private key (is the subscription active?)" >&2
    return 1
  fi
  local editor
  editor=$(command -v secrets-edit 2>/dev/null || echo "$SCRIPT_DIR/secrets-edit.sh")
  if ! printf '%s\n' "$key" | bash "$editor" --set-stdin NORD_WG_PRIVATE_KEY; then
    unset key
    echo "secrets-edit failed; nothing was stored." >&2
    return 1
  fi
  unset key
  cat <<'EOF'

Stored NORD_WG_PRIVATE_KEY in secrets.env.age. Next:
  1. commit secrets.env.age (in the checkout: git add secrets.env.age && git commit)
  2. nix-switch     (writes the key for the daemon; launchd starts it)
  3. selective-vpn  (should say: daemon running, a server, one resolver file per site)
EOF
}

cmd_status() {
  local running=no
  if [ ! -r "$BASE" ]; then
    echo "selective VPN: off on this Mac (no $BASE; sc.selectiveVpn.enable is false)"
    return 0
  fi
  echo "selective VPN: declared (see sc.selectiveVpn in hosts/<host>/default.nix)"
  jq -r '[.route.rules[] | .process_path_regex? // empty | .[]] | unique
         | if length == 0 then "apps: none" else "apps: \(join("  "))" end' "$BASE"
  jq -r '[.route.rules[] | .domain_suffix? // empty | .[]] | unique
         | if length == 0 then "sites: none" else "sites: \(join(" "))" end' "$BASE"
  # The directory is 0755 and the key file root-only 0600: existence is
  # visible to the user, the contents are not.
  if [ -f "$STATE_DIR/private.key" ]; then
    echo "key: present ($STATE_DIR/private.key)"
  else
    echo "key: MISSING (selective-vpn key && nix-switch)"
  fi
  if pgrep -f "sing-box run.*$STATE_DIR/config.json" >/dev/null 2>&1; then
    running=yes
    echo "daemon: running (sing-box pid $(pgrep -f "sing-box run.*$STATE_DIR/config.json" | head -1))"
  else
    echo "daemon: NOT running"
  fi
  if [ -r "$STATE_DIR/server.json" ]; then
    jq -r '"server: \(.hostname) (\(.station)), country \(.country), load \(.load)%, resolved \(.resolved_at)"' "$STATE_DIR/server.json"
  else
    echo "server: none resolved yet"
  fi
  local f found=""
  for f in "$RESOLVER_DIR"/*; do
    [ -f "$f" ] || continue
    [ "$(head -n 1 "$f" 2>/dev/null)" = "$MARKER" ] && found="$found ${f##*/}"
  done
  if [ -n "$found" ]; then
    echo "resolver files:$found"
  elif [ "$running" = yes ]; then
    echo "resolver files: NONE although the daemon runs (a listed site's lookups are not tunnelled)"
  else
    echo "resolver files: none"
  fi
  if [ -r "$LOG" ]; then
    echo "log ($LOG), last 5 lines:"
    tail -n 5 "$LOG" | sed 's/^/  /'
  else
    echo "log: none yet ($LOG)"
  fi
}

case "${1:-status}" in
  status) cmd_status ;;
  key) cmd_key ;;
  -h|--help|help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "usage: selective-vpn [status|key]" >&2; exit 2 ;;
esac
