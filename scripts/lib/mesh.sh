#!/usr/bin/env bash
# What the private-network clients say about this Mac. Source via:
#   . "$LIBDIR/mesh.sh"
#
#   mesh_state <net>     up, down, signed-out, absent, or no-peers
#   mesh_address <net>   this Mac's IPv4 address on it, or nothing
#   mesh_name <net>      this Mac's name on it, or nothing
#   mesh_peers <net>     "reachable/total", or nothing when the client does not say
#   mesh_state_text <state>   the state in plain words
#   mesh_capture <file> <command...>   stdout of a command, bounded in time
#
# <net> is `tailscale` or `netbird`. Everything here only ASKS the local client:
# fleet never brings a network up or down and never signs one in.
#
# `no-peers` is NetBird's own case (measured 2026-12-27, NetBird 0.86.0): the
# client is connected to its server, `Peers count: 0/0`, and no other device can
# reach this Mac, because the server's access rules offer it none. It reads as
# connected, so it has a name of its own instead of passing for `up`.
#
# Each client is asked once per process and bounded by MESH_TIMEOUT seconds
# (default 5): both talk to a daemon over a socket, and a wedged daemon must
# not hang `pending` in the middle of a switch. A caller that reads more than
# one field calls mesh_load first, in its own shell: the answer is remembered
# in variables, which a `$(...)` inherits but cannot hand back.
# TAILSCALE_BIN and NETBIRD_BIN name another client, for tests.

if ! declare -F bounded_capture >/dev/null; then
  # shellcheck source=proc.sh
  . "${BASH_SOURCE[0]%/*}/proc.sh"
fi

# mesh_bin <net>: the client to ask. The fallbacks are where each is installed
# when PATH does not say: the system profile for fleet's tailscaled, and
# /usr/local/bin for NetBird's own package.
mesh_bin() {
  local over fallback p
  case "$1" in
    tailscale) over="${TAILSCALE_BIN:-}"; fallback=/run/current-system/sw/bin/tailscale ;;
    netbird) over="${NETBIRD_BIN:-}"; fallback=/usr/local/bin/netbird ;;
    *) return 2 ;;
  esac
  if [ -n "$over" ]; then
    [ -x "$over" ] || return 1
    printf '%s\n' "$over"; return 0
  fi
  p="$(command -v "$1" 2>/dev/null)" || p="$fallback"
  [ -x "$p" ] || return 1
  printf '%s\n' "$p"
}

# mesh_capture <outfile> <cmd...>: stdout into <outfile>, stderr dropped (a
# client's warning there would break its JSON), 124 when it had to be killed.
mesh_capture() {
  local out="$1"; shift
  # shellcheck disable=SC2016  # "$@" belongs to the inner shell
  bounded_capture "${MESH_TIMEOUT:-5}" 0.1 "$out" /bin/sh -c 'exec "$@" 2>/dev/null' sh "$@"
}

# `tailscale status --json` is local. BackendState is the client's own word for
# where it is; a daemon that is not running answers with no JSON at all.
_mesh_load_tailscale() {
  local bin="$1" out="$2" backend="" addr="" name="" peers="" state
  mesh_capture "$out" "$bin" status --json
  if [ $? -ne 124 ]; then
    { IFS= read -r backend; IFS= read -r addr; IFS= read -r name; IFS= read -r peers; } < <(
      jq -r '(.BackendState // ""),
        ([(.Self.TailscaleIPs // .TailscaleIPs // [])[] | select(contains(":") | not)] | first // ""),
        ((.Self.DNSName // "") | rtrimstr(".")),
        "\([(.Peer // {})[] | select(.Online == true)] | length)/\((.Peer // {}) | length)"' "$out" 2>/dev/null)
  fi
  case "$backend" in
    Running) state=up ;;
    NeedsLogin|NeedsMachineAuth) state=signed-out; peers="" ;;
    *) state=down; peers="" ;;
  esac
  _MESH_tailscale_state="$state"; _MESH_tailscale_address="$addr"
  _MESH_tailscale_name="$name"; _MESH_tailscale_peers="$peers"
}

# `netbird status`, the text a person reads: the lines are matched at the start
# of the line, so a peer's indented "NetBird IP:" in a detailed listing is never
# taken for this Mac's. Its stderr is kept, since the CLI prints some of this
# there.
_mesh_load_netbird() {
  local bin="$1" out="$2" addr="" name="" peers="" state=down
  bounded_capture "${MESH_TIMEOUT:-5}" 0.1 "$out" "$bin" status
  if [ $? -ne 124 ]; then
    if grep -qE '^Daemon status: (NeedsLogin|LoginFailed|SessionExpired)' "$out"; then
      state=signed-out
    elif grep -qE '^(Management|Daemon status): Connected' "$out"; then
      state=up
    fi
    addr="$(sed -n 's|^NetBird IP: \([0-9][0-9.]*\).*|\1|p' "$out" | head -n 1)"
    name="$(sed -n 's/^FQDN: //p' "$out" | head -n 1)"
    case "$name" in N/A) name="" ;; esac
    peers="$(sed -n 's|^Peers count: \([0-9][0-9]*/[0-9][0-9]*\) Connected.*|\1|p' "$out" | head -n 1)"
  fi
  if [ "$state" != up ]; then peers=""; elif [ "$peers" = 0/0 ]; then state=no-peers; fi
  _MESH_netbird_state="$state"; _MESH_netbird_address="$addr"
  _MESH_netbird_name="$name"; _MESH_netbird_peers="$peers"
}

# mesh_load <net>: ask once; 2 for a network nobody knows.
mesh_load() {
  local v bin out
  case "$1" in tailscale|netbird) ;; *) return 2 ;; esac
  v="_MESH_${1}_state"
  [ -n "${!v:-}" ] && return 0
  if ! bin="$(mesh_bin "$1")"; then
    printf -v "$v" '%s' absent
    return 0
  fi
  if ! out="$(mktemp "${TMPDIR:-/tmp}/mesh.XXXXXX")"; then
    printf -v "$v" '%s' down
    return 0
  fi
  "_mesh_load_$1" "$bin" "$out"
  rm -f "$out"
}

_mesh_field() {
  local v="_MESH_${1}_$2"
  mesh_load "$1" || return 2
  printf '%s\n' "${!v:-}"
}
mesh_state()   { _mesh_field "$1" state; }
mesh_address() { _mesh_field "$1" address; }
mesh_name()    { _mesh_field "$1" name; }
mesh_peers()   { _mesh_field "$1" peers; }

mesh_state_text() {
  case "$1" in
    up) echo "up" ;;
    down) echo "not connected" ;;
    signed-out) echo "not signed in" ;;
    absent) echo "client not installed" ;;
    no-peers) echo "connected, but the server offers this Mac no devices: its access rules decide that" ;;
    *) echo "$1" ;;
  esac
}
