#!/usr/bin/env bash
# scripts/lib/mesh.sh against stub `tailscale` and `netbird` clients that print
# the shapes the real ones print (Tailscale 1.102, NetBird 0.86.0, read
# 2026-12-27), with invented names and addresses. Nothing asks the real
# clients: TAILSCALE_BIN and NETBIRD_BIN name the stubs.
#
#   bash test/remote-access/mesh.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
command -v jq >/dev/null 2>&1 || { printf 'SKIP  jq is not available here\n0 passed, 0 failed\n'; exit 77; }

# Each stub answers from $T/<net>.out, counts its calls, and hangs while
# $T/<net>.hang exists, leaving its sleeping child's pid behind.
for n in tailscale netbird; do
  cat >"$T/$n" <<EOF
#!/bin/sh
echo "\$*" >>"$T/$n.calls"
if [ -e "$T/$n.hang" ]; then sleep 30 & echo \$! >"$T/$n.child"; wait; fi
[ -e "$T/$n.err" ] && cat "$T/$n.err" >&2
cat "$T/$n.out" 2>/dev/null
exit \$(cat "$T/$n.rc" 2>/dev/null || echo 0)
EOF
  chmod 755 "$T/$n"
done

# ask <net> <field>: in a fresh shell, so nothing is remembered between cases.
ask() {
  TAILSCALE_BIN="${TS:-$T/tailscale}" NETBIRD_BIN="${NB:-$T/netbird}" MESH_TIMEOUT="${MESH_TIMEOUT:-5}" \
    bash -c '. "$1/scripts/lib/mesh.sh"; "mesh_$3" "$2"' _ "$W" "$1" "$2"
}
all() { printf '%s|%s|%s|%s' "$(ask "$1" state)" "$(ask "$1" address)" "$(ask "$1" name)" "$(ask "$1" peers)"; }
reset() { rm -f "$T"/tailscale.* "$T"/netbird.* "$T"/*.calls 2>/dev/null; }

tsjson() {  # tsjson <BackendState>
  cat >"$T/tailscale.out" <<EOF
{"BackendState":"$1",
 "TailscaleIPs":["100.64.0.10","fd7a:115c:a1e0::a"],
 "Self":{"DNSName":"testhost.example-tailnet.ts.net.","TailscaleIPs":["fd7a:115c:a1e0::a","100.64.0.10"]},
 "Peer":{"a":{"Online":true},"b":{"Online":false},"c":{"Online":true}}}
EOF
}
nb() {  # nb <management> <peers> [signal]
  cat >"$T/netbird.out" <<EOF
OS: darwin/arm64
Daemon version: 0.86.0
CLI version: 0.86.0
Profile: default
Management: $1
Signal: ${3:-Connected}
Relays: 1/2 Available
Nameservers: 0/3 Available
FQDN: testhost.netbird.selfhosted
NetBird IP: 100.80.0.10/16
Interface type: Userspace
Wireguard port: 51820
Quantum resistance: false
Lazy connection: false
Networks: -
Peers count: $2 Connected
EOF
}

echo "=== Tailscale ==="
reset; tsjson Running
is "running: up, IPv4 address, name without its dot, peers online/total" "$(all tailscale)" \
  "up|100.64.0.10|testhost.example-tailnet.ts.net|2/3"
is "asked through status --json" "$(head -n 1 "$T/tailscale.calls")" "status --json"
printf 'Warning: client version differs from tailscaled\n' >"$T/tailscale.err"
is "a warning on stderr does not break the JSON" "$(ask tailscale state)" "up"
reset; tsjson NeedsLogin
is "needs login: signed-out" "$(ask tailscale state)" "signed-out"
is "and no peer count" "$(ask tailscale peers)" ""
reset; tsjson Stopped
is "stopped: down" "$(ask tailscale state)" "down"
reset; printf 'failed to connect to local tailscaled\n' >"$T/tailscale.err"; echo 1 >"$T/tailscale.rc"
is "no daemon to ask: down, and nothing else claimed" "$(all tailscale)" "down|||"

echo "=== NetBird ==="
reset; nb Connected 2/5
is "connected with devices: up" "$(all netbird)" "up|100.80.0.10|testhost.netbird.selfhosted|2/5"
is "asked through status" "$(head -n 1 "$T/netbird.calls")" "status"
reset; nb Connected 0/3
is "devices offered but none connected yet is still up" "$(ask netbird state)" "up"
reset; nb Connected 0/0
is "connected with no devices offered is its own state" "$(ask netbird state)" "no-peers"
is "which still has an address" "$(ask netbird address)" "100.80.0.10"
is "and says so in words" "$(bash -c '. "$1/scripts/lib/mesh.sh"; mesh_state_text no-peers' _ "$W")" \
  "connected, but the server offers this Mac no devices: its access rules decide that"
reset; nb Disconnected 0/0
is "management disconnected: down, not no-peers" "$(ask netbird state)" "down"
reset; nb Connected 1/1
printf 'Peers detail:\n peer.netbird.selfhosted:\n  NetBird IP: 100.80.0.99\n  FQDN: other.netbird.selfhosted\n' >>"$T/netbird.out"
is "a peer's indented address is not this Mac's" "$(ask netbird address)" "100.80.0.10"
for s in NeedsLogin LoginFailed SessionExpired; do
  reset; printf 'Daemon status: %s\n\nRun UP command to log in with SSO (interactive login):\n\n netbird up\n' "$s" >"$T/netbird.out"
  is "$s: signed-out" "$(ask netbird state)" "signed-out"
done
reset; printf 'Daemon status: NeedsLogin\n' >"$T/netbird.err"
is "the same printed on stderr" "$(ask netbird state)" "signed-out"
reset; printf 'Error: failed to connect to daemon error: context deadline exceeded\n' >"$T/netbird.err"; echo 1 >"$T/netbird.rc"
is "no daemon to ask: down" "$(all netbird)" "down|||"

echo "=== a client that is not installed ==="
is "no tailscale binary: absent" "$(TS="$T/none" ask tailscale state)" "absent"
is "no netbird binary: absent, with nothing else" "$(NB="$T/none" all netbird)" "absent|||"
is "an unknown network is refused" "$(ask wireguard state >/dev/null 2>&1; echo $?)" "2"

echo "=== a client that hangs ==="
for n in tailscale netbird; do
  reset; : >"$T/$n.hang"
  start=$SECONDS
  got="$(MESH_TIMEOUT=1 ask "$n" state)"
  took=$((SECONDS - start))
  is "$n: the hang reads as down" "$got" "down"
  [ "$took" -le 10 ] && ok "$n: the caller was not held (${took}s)" || bad "$n: the caller waited ${took}s"
  child="$(cat "$T/$n.child" 2>/dev/null)"
  sleep 0.3
  if [ -n "$child" ] && ! kill -0 "$child" 2>/dev/null; then ok "$n: nothing it started is left running"
  else bad "$n: its child ${child:-?} survived"; fi
done

echo "=== asked once ==="
reset; nb Connected 2/5
NETBIRD_BIN="$T/netbird" bash -c '. "$1/scripts/lib/mesh.sh"; mesh_load netbird
  a="$(mesh_state netbird) $(mesh_address netbird) $(mesh_name netbird) $(mesh_peers netbird)"' _ "$W"
is "four fields, one call" "$(wc -l <"$T/netbird.calls" | tr -d ' ')" "1"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
