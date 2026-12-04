#!/usr/bin/env bash
# The selective VPN's daemon (hosts/common/selective-vpn.nix): run as ROOT by
# the launchd daemon "<label prefix>.selective-vpn", which launchd keeps alive
# only while /var/db/selective-vpn/private.key exists.
#
# One run: pick a NordVPN server from Nord's public API (the last good one when
# the API is unreachable), render sing-box's config from the store template
# plus the key and that server, check it, write one /etc/resolver file per
# listed site so only those lookups go to sing-box's DNS listener, then run
# sing-box as a child until it or launchd ends the run. The exit trap stops the
# child and removes the resolver files, so a stopped daemon leaves the Mac's
# DNS exactly as it found it.
#
#   selective-vpn-daemon.sh                run (launchd)
#   selective-vpn-daemon.sh --render OUT   resolve + render + check into OUT,
#                                          nothing else (tests; no root needed)
#
# Environment (the module sets the first five; the rest are test overrides):
#   SVPN_BASE          the secret-free template (a store path)
#   SVPN_COUNTRY       ISO code of the exit ("" = Nord's recommendation)
#   SING_BOX, CURL, JQ the store binaries, by absolute path
#   SVPN_LOG           default /var/log/selective-vpn.log
#   SVPN_STATE_DIR     default /var/db/selective-vpn (private.key, server.json,
#                      config.json)
#   SVPN_RESOLVER_DIR  default /etc/resolver
#   SVPN_API           default https://api.nordvpn.com
#
# Measured facts and design reasons: .claude/rules/selective-vpn.md.

set -uo pipefail

# ROOT HYGIENE (review of PR #21, 2026-09-19). This runs as root, so nothing
# a same-uid user process can write may be executed, sourced or written
# through by it:
#   - no sc_seed_path: it prepends $HOME/.local/bin and ~/.nix-profile/bin,
#     where a planted `date` ran as root at the first log line. The plist's
#     PATH is exactly /usr/bin:/bin:/usr/sbin:/sbin and the store tools come
#     by absolute path (SING_BOX, CURL, JQ);
#   - lib/ only from beside this file's REAL path (the module's own store
#     copy), never the ~/Github clone fallback other scripts carry;
#   - HOME is /var/root (the plist), so curl never reads a user's ~/.curlrc
#     (-q makes sure) and jq never loads a user's ~/.jq, both reproduced;
#   - logs live in /var/log, a root-only directory, and are never chowned:
#     a symlink planted at a user-owned log path turned root's append + chown
#     into a write to /etc/pam.d/sudo.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib"
if [ ! -r "$_LIBDIR/log.sh" ]; then
  echo "selective-vpn-daemon: $_LIBDIR/log.sh missing" >&2
  exit 1
fi
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
unset _LIBDIR

umask 022
LOG="${SVPN_LOG:-/var/log/selective-vpn.log}"
log_init "$LOG"

STATE_DIR="${SVPN_STATE_DIR:-/var/db/selective-vpn}"
RESOLVER_DIR="${SVPN_RESOLVER_DIR:-/etc/resolver}"
API="${SVPN_API:-https://api.nordvpn.com}"
COUNTRY="${SVPN_COUNTRY:-}"
SING_BOX="${SING_BOX:-sing-box}"
CURL="${CURL:-/usr/bin/curl}"
JQ="${JQ:-jq}"
# `command` so an unset JQ (defaulting to the bare name) finds the binary
# instead of recursing into this function (rc 139, delta review 2026-09-19).
jq() { command "$JQ" "$@"; }
DNS_PORT=53535
KEY_FILE="$STATE_DIR/private.key"
SERVER_FILE="$STATE_DIR/server.json"
CONFIG_FILE="$STATE_DIR/config.json"

# The first line of every resolver file this script writes, and the ONLY
# thing that makes a file removable by it: an /etc/resolver entry someone else
# wrote (a VPN client, a hand edit) is never touched. selective-vpn.nix's
# cleanup matches the same line.
MARKER="# selective-vpn: written by selective-vpn-daemon.sh, removed on exit"
# The module's assertion, repeated: a site becomes a path under /etc as root.
SITE_RE='^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$'

die() { log "ERROR: $*"; exit 1; }

api_get() {  # api_get <url>: the body on stdout, non-zero on any failure
  # -q FIRST (curl honours it only there): never read a .curlrc.
  "$CURL" -q -fsS --globoff --max-time 15 --retry 2 --retry-delay 2 --retry-connrefused "$1" 2>>"$LOG"
}

# ── Server ───────────────────────────────────────────────────────────────────
# Nord's API is public and unauthenticated. The station IP is the peer address,
# so the tunnel needs no DNS lookup of its own; the public key is the
# wireguard_udp technology's `public_key` metadata entry (measured 2026-09-19:
# in201.nordvpn.com, station 187.13.247.19, a 44-character base64 key).
resolve_server() {
  local url="$API/v1/servers/recommendations?filters[servers_technologies][identifier]=wireguard_udp&limit=1"
  if [ -n "$COUNTRY" ]; then
    local countries id
    countries=$(api_get "$API/v1/servers/countries") || return 1
    id=$(jq -r --arg c "$COUNTRY" '[.[] | select((.code | ascii_upcase) == ($c | ascii_upcase)) | .id][0] // empty' <<<"$countries") || return 1
    if [ -z "$id" ]; then
      log "WARNING: Nord lists no country with code '$COUNTRY'"
      return 1
    fi
    url="$url&filters[country_id]=$id"
  fi
  local body server
  body=$(api_get "$url") || return 1
  server=$(jq -c --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg req "$COUNTRY" '
    .[0] // empty
    | {
        hostname,
        station,
        load,
        country: (.locations[0].country.code // null),
        public_key: ([.technologies[]? | select(.identifier == "wireguard_udp")
                      | .metadata[]? | select(.name == "public_key") | .value][0] // null),
        requested: $req,
        resolved_at: $t
      }' <<<"$body") || return 1
  # Everything the config needs, or this answer is not usable.
  if ! jq -e '(.station | type == "string" and length > 0)
              and (.public_key | type == "string" and length == 44)' >/dev/null 2>&1 <<<"$server"; then
    log "WARNING: Nord's recommendation lacks a station or a wireguard public key"
    return 1
  fi
  ( umask 022; printf '%s\n' "$server" > "$SERVER_FILE.new" ) && mv -f "$SERVER_FILE.new" "$SERVER_FILE"
}

pick_server() {
  if resolve_server; then
    log "server: $(jq -r '"\(.hostname) (\(.station)), \(.country), load \(.load)%"' "$SERVER_FILE")"
  elif [ -s "$SERVER_FILE" ]; then
    # A cached server from another country is not a fallback: after a
    # `country` edit it would silently exit where the user said not to.
    # Refused, and launchd retries until the API answers. With no country
    # requested, any cached server is an earlier recommendation and fine.
    local cached
    cached=$(jq -r '.country // "" | ascii_upcase' "$SERVER_FILE" 2>/dev/null)
    if [ -n "$COUNTRY" ] && [ "$cached" != "$(printf '%s' "$COUNTRY" | tr '[:lower:]' '[:upper:]')" ]; then
      die "Nord's API is unreachable and the last server is in '${cached:-unknown}', not the requested '$COUNTRY' (launchd retries)"
    fi
    log "WARNING: Nord's API is unreachable, reusing the last server: $(jq -r '"\(.hostname) (\(.station)), \(.country), resolved \(.resolved_at)"' "$SERVER_FILE")"
  else
    die "Nord's API is unreachable and no earlier server is known (launchd retries)"
  fi
}

# ── Config ───────────────────────────────────────────────────────────────────
render() {  # render <out>
  local out="$1"
  [ -r "${SVPN_BASE:-}" ] || die "SVPN_BASE is unset or unreadable (${SVPN_BASE:-unset})"
  # A WireGuard key is 32 bytes = 44 base64 characters. Checked here, not left
  # to sing-box: an empty file renders to a config sing-box rejects with
  # "missing private key", which names neither the file nor the fix.
  local keyok
  keyok=$(tr -d '\n' < "$KEY_FILE" | grep -Ec '^[A-Za-z0-9+/]{43}=$')
  [ "$keyok" = 1 ] || die "$KEY_FILE does not hold a WireGuard key (selective-vpn key && nix-switch)"
  # The key goes into jq from its file (--rawfile), never through argv: the
  # command line of every process is readable by every user through ps.
  ( umask 077
    jq --rawfile key "$KEY_FILE" --slurpfile srv "$SERVER_FILE" '
      .endpoints |= map(
        if .tag == "nord" then
          .private_key = ($key | rtrimstr("\n"))
          | .peers[0].address = $srv[0].station
          | .peers[0].public_key = $srv[0].public_key
        else . end)' "$SVPN_BASE" > "$out.new"
  ) || { rm -f "$out.new"; die "could not render $out"; }
  mv -f "$out.new" "$out"
  chmod 600 "$out"
  local err
  if ! err=$("$SING_BOX" check --disable-color -c "$out" 2>&1); then
    die "sing-box check rejected $out: $err"
  fi
}

# ── Resolver files ───────────────────────────────────────────────────────────
write_resolvers() {
  mkdir -p "$RESOLVER_DIR"
  local site f
  while IFS= read -r site; do
    [ -n "$site" ] || continue
    if ! [[ "$site" =~ $SITE_RE ]]; then
      log "WARNING: refusing resolver file for '$site' (not a domain name)"
      continue
    fi
    f="$RESOLVER_DIR/$site"
    if [ -e "$f" ] && [ "$(head -n 1 "$f" 2>/dev/null)" != "$MARKER" ]; then
      log "WARNING: $f exists and is not ours; leaving it (that site's lookups keep their current resolver)"
      continue
    fi
    printf '%s\nnameserver 127.0.0.1\nport %s\n' "$MARKER" "$DNS_PORT" > "$f.new" \
      && chmod 644 "$f.new" && mv -f "$f.new" "$f"
  done < <(jq -r '[.route.rules[] | .domain_suffix? // empty | .[]] | unique | .[]' "$SVPN_BASE")
}

remove_resolvers() {
  local f
  for f in "$RESOLVER_DIR"/*; do
    [ -f "$f" ] || continue
    [ "$(head -n 1 "$f" 2>/dev/null)" = "$MARKER" ] && rm -f "$f"
  done
}

# ── Main ─────────────────────────────────────────────────────────────────────
if [ "${1:-}" = "--render" ]; then
  [ -n "${2:-}" ] || { echo "usage: $0 --render OUT" >&2; exit 2; }
  [ -r "$KEY_FILE" ] || { echo "no key at $KEY_FILE" >&2; exit 1; }
  mkdir -p "$STATE_DIR"
  pick_server
  render "$2"
  log "rendered $2 (--render)"
  exit 0
fi

if [ ! -r "$KEY_FILE" ]; then
  log "no key at $KEY_FILE: nothing to run (selective-vpn key && nix-switch)"
  exit 0
fi

# Files a previous run could not remove (SIGKILL, a panic, power loss) would
# otherwise point the listed sites at a listener that is not up yet, and stay
# for good if this run dies before its trap is set.
remove_resolvers

pick_server
render "$CONFIG_FILE"

child=""
cleaned=0
cleanup() {
  [ "$cleaned" = 1 ] && return
  cleaned=1
  if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then
    kill -TERM "$child" 2>/dev/null
    wait "$child" 2>/dev/null
  fi
  remove_resolvers
  log "stopped; resolver files removed"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP

write_resolvers
log "starting sing-box ($(jq -r '[.route.rules[] | .domain_suffix? // empty | .[]] | unique | length' "$SVPN_BASE") sites, $(jq -r '[.route.rules[] | .process_path_regex? // empty | .[]] | unique | length' "$SVPN_BASE") app patterns)"
"$SING_BOX" run --disable-color -c "$CONFIG_FILE" 2>>"$LOG" &
child=$!
wait "$child"
rc=$?
log "sing-box exited ($rc)"
exit "$rc"
