#!/usr/bin/env bash
# `pending`'s items for the private networks remote access comes in over: the
# REAL pending-setup.sh with a scratch HOME and paths.env, stub `tailscale` and
# `netbird` clients, and the tailscaled plist pointed at a scratch path. Only
# the items about a network are looked at; no real client is asked.
#
#   bash test/remote-access/pending.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tail -c 400))" ;; esac; }
command -v jq >/dev/null 2>&1 || { printf 'SKIP  jq is not available here\n0 passed, 0 failed\n'; exit 77; }
mkdir -p "$T/home"

# The state files are read by name at run time, so the stubs need no expansion.
cat >"$T/tailscale" <<'STUB'
#!/bin/sh
printf '{"BackendState":"%s","Self":{}}\n' "$(cat "${0%/*}/ts.state")"
STUB
cat >"$T/netbird" <<'STUB'
#!/bin/sh
s="$(cat "${0%/*}/nb.state")"
case "$s" in
  signed-out) echo 'Daemon status: NeedsLogin' ;;
  down) printf 'Management: Disconnected\nPeers count: 0/0 Connected\n' ;;
  *) printf 'Management: Connected\nNetBird IP: 100.80.0.10/16\nPeers count: %s Connected\n' "$s" ;;
esac
STUB
chmod 755 "$T/tailscale" "$T/netbird"
touch "$T/tailscaled.plist"

# pend <networks> [route 0|1] [plist]: the items that name a network client.
# TS and NB swap a client for another path.
pend() {
  printf "SC_HOST='testhost'\nSC_REMOTE_SHELL='%s'\nSC_REMOTE_NETWORKS='%s'\n" "${2:-1}" "$1" >"$T/paths.env"
  env -i HOME="$T/home" USER="$(id -un)" PATH="$PATH" SC_PATHS_ENV="$T/paths.env" \
    TAILSCALE_BIN="${TS:-$T/tailscale}" NETBIRD_BIN="${NB:-$T/netbird}" \
    PENDING_TAILSCALED_PLIST="$T/${3:-absent}.plist" PENDING_TAILSCALE="$T/tailscale" \
    /bin/bash "$W/scripts/pending-setup.sh" 2>&1 | grep -E '● (Tailscale|NetBird)'
}
items() { printf '%s\n' "$1" | grep -c '●'; }

echo NeedsLogin >"$T/ts.state"; echo 0/0 >"$T/nb.state"
has "connected with no devices is named" "$(pend netbird)" "the server offers this Mac no devices"
echo signed-out >"$T/nb.state"
has "signed out" "$(pend netbird)" "NetBird is not signed in"
has "not installed" "$(NB="$T/none" pend netbird)" "client is not installed"
echo 1/3 >"$T/nb.state"
is "working: nothing" "$(pend netbird)" ""
echo down >"$T/nb.state"
is "merely disconnected: nothing" "$(pend netbird)" ""
echo 0/0 >"$T/nb.state"
is "a network not chosen says nothing" "$(pend "")" ""
is "nor does one on a Mac with the route off" "$(pend netbird 0)" ""

has "a chosen tailscale that is signed out" "$(pend tailscale)" "Tailscale is not signed in"
has "or missing" "$(TS="$T/none" pend tailscale)" "not installed here"
echo Running >"$T/ts.state"
is "running: nothing" "$(pend tailscale)" ""

echo "  -- with fleet's own tailscaled: its item alone, not two"
echo NeedsLogin >"$T/ts.state"
out="$(pend tailscale 1 tailscaled)"
is "one item" "$(items "$out")" "1"
has "the existing one" "$out" "Tailscale is not up (NeedsLogin)"
is "both networks: one item each" "$(items "$(pend "tailscale netbird" 1 tailscaled)")" "2"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
