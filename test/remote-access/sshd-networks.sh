#!/usr/bin/env bash
# sc.remoteShell.networks / .allowFrom: what sshd is told, and what sshd then
# does with it.
#
#   bash test/remote-access/sshd-networks.sh
#
#   1. by EVALUATING the real flake (nothing is built or switched): the drop-in
#      and paths.env for each setting, and the two assertions;
#   2. with a scratch sshd on loopback, as this user, on a high port, with
#      scratch keys: the rendered AllowUsers line admits a source inside the
#      ranges and refuses one outside them.
# Needs nix and jq; skips (and says so) without them.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tail -c 300))" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }
if ! command -v nix >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  printf 'SKIP  nix or jq is not available here\n0 passed, 0 failed\n'; exit 77
fi
T="$(mktemp -d)"
SSHD_PID=""
# shellcheck disable=SC2064
trap '[ -z "$SSHD_PID" ] || kill "$SSHD_PID" 2>/dev/null; rm -rf "$T"' EXIT
# shellcheck source=test/lib/hosts.sh
. "$W/test/lib/hosts.sh" || { echo "SKIP the host registry cannot be read here"; exit 77; }

if ! FLAKE="git+file://$W" HOST="$REG_ANY" nix eval --impure --json --file "$W/test/remote-access/sshd-networks.nix" >"$T/v.json" 2>"$T/err"; then
  printf '  FAIL  evaluation: %s\n' "$(grep -E 'error' "$T/err" | tail -3)"; exit 1
fi
v() { jq -r "$1" "$T/v.json"; }
allow() { v ".$1.sshd" | grep '^AllowUsers '; }
u="$REG_USER"

echo "================ 1. what the switch would write"
# The limit is opt-in: the tailscale toggle alone must not narrow who logs in.
is "with tailscale on and nothing chosen, there is no network" "$(v '.withTailscale.networks|length')" "0"
is "and AllowUsers is the account alone" "$(allow withTailscale)" "AllowUsers $u"
is "with tailscale off, the default is no network" "$(v '.withoutTailscale.networks|length')" "0"
is "the toggle changes nothing sshd reads" "$(v '.withTailscale.sshd == .withoutTailscale.sshd')" "true"
is "networks set empty gives the same text as not setting it" "$(v '.emptied.sshd == .withTailscale.sshd')" "true"
lacks "which carries no address pattern anywhere" "$(v .emptied.sshd)" "@"
lacks "and paths.env gains no line" "$(v .withTailscale.paths)" "SC_REMOTE_NETWORKS"
is "tailscale chosen: its ranges and loopback only" "$(allow tailscale)" \
  "AllowUsers $u@100.64.0.0/10 $u@fd7a:115c:a1e0::/48 $u@127.0.0.0/8 $u@::1/128"
is "both networks share one range, named once, then the extra ones" "$(allow both)" \
  "AllowUsers $u@100.64.0.0/10 $u@fd7a:115c:a1e0::/48 $u@192.0.2.0/24 $u@2001:db8::/32 $u@127.0.0.0/8 $u@::1/128"
is "netbird alone brings no Tailscale IPv6 range" "$(allow netbird)" \
  "AllowUsers $u@100.64.0.0/10 $u@127.0.0.0/8 $u@::1/128"
is "still one AllowUsers line" "$(v .both.sshd | grep -c '^AllowUsers ')" "1"
has "the other hardening stays" "$(v .both.sshd)" "PasswordAuthentication no"
has "paths.env names the networks" "$(v .both.paths)" "SC_REMOTE_NETWORKS='tailscale netbird'"
has "and the extra ranges" "$(v .both.paths)" "SC_REMOTE_ALLOW_FROM='192.0.2.0/24 2001:db8::/32'"
is "extra ranges with no network leave sshd as it was" "$(allow rangesOnly)" "AllowUsers $u"
has "and say they do nothing" "$(v '.rangesOnly.warnings|join(" ")')" "does nothing"
is "with the route off there is no drop-in" "$(v .routeOff.sshd)" "null"
lacks "and no SC_REMOTE_NETWORKS" "$(v .routeOff.paths)" "SC_REMOTE_NETWORKS"
is "ranges sshd accepts are not refused" "$(v '.goodRanges.refused|join(" | ")')" ""
has "an unknown network is refused by name" "$(v '.badNetwork.refused|join(" ")')" "wireguard is not a network fleet knows"
refused="$(v '.badRanges.refused|join(" ")')"
is "one message covers the bad ranges" "$(v '.badRanges.refused|length')" "1"
for r in "192.0.2.1/24" "192.0.2.0," "10.0.0.0/33" "1.2.3/8" "01.2.3.0/24" "256.0.0.0/8" "fd00::1/48" "gg::/32" "1::2::/64" "2001:db8::/129" "home.example/24" "192.0.2.0/24 10.0.0.0/8"; do
  has "refused: ${r%,}" "$refused" "$r"
done

echo "================ 2. what sshd does with it (scratch sshd, loopback)"
me="$(id -un)"
SSHD=/usr/sbin/sshd
[ -x "$SSHD" ] || { echo "SKIP  no $SSHD"; exit 77; }
ssh-keygen -q -t ed25519 -N '' -f "$T/hostkey" </dev/null
ssh-keygen -q -t ed25519 -N '' -f "$T/client" </dev/null
cp "$T/client.pub" "$T/authorized"; chmod 600 "$T/authorized"

# config <drop-in text>: a config that includes it, with the registry's user
# name replaced by the one running this test.
config() {
  printf '%s\n' "$1" | sed "s/$u@/$me@/g; s/^AllowUsers $u\$/AllowUsers $me/" >"$T/dropin"
  { printf 'Port %s\nListenAddress 127.0.0.1\nListenAddress ::1\n' "$PORT"
    printf 'HostKey %s\nAuthorizedKeysFile %s\nPidFile %s\n' "$T/hostkey" "$T/authorized" "$T/pid"
    printf 'StrictModes no\nUsePAM no\nInclude %s\n' "$T/dropin"
  } >"$T/sshd_config"
}
# login <address>: "in" or "refused".
login() {
  if ssh -F /dev/null -i "$T/client" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -p "$PORT" "$me@$1" true </dev/null >/dev/null 2>&1
  then echo in; else echo refused; fi
}
serve() {   # serve <drop-in text>: (re)start the scratch sshd on a free port
  local _ i
  [ -z "$SSHD_PID" ] || { kill "$SSHD_PID" 2>/dev/null; wait "$SSHD_PID" 2>/dev/null; SSHD_PID=""; }
  for _ in 1 2 3; do
    PORT=$((20000 + RANDOM % 20000))
    config "$1"
    : >"$T/sshd.log"
    "$SSHD" -D -f "$T/sshd_config" -E "$T/sshd.log" & SSHD_PID=$!
    i=0
    while [ "$i" -lt 50 ]; do
      grep -q 'Server listening' "$T/sshd.log" && return 0
      kill -0 "$SSHD_PID" 2>/dev/null || break
      sleep 0.1; i=$((i + 1))
    done
    kill "$SSHD_PID" 2>/dev/null; wait "$SSHD_PID" 2>/dev/null; SSHD_PID=""
  done
  return 1
}

if ! serve "$(v .emptied.sshd)"; then
  printf 'SKIP  a scratch sshd would not start here: %s\n' "$(tail -1 "$T/sshd.log")"
  printf '%d passed, %d failed\n' "$PASS" "$FAIL"
  [ "$FAIL" -eq 0 ] && exit 77; exit 1
fi
is "no network chosen: loopback logs in" "$(login 127.0.0.1)" "in"
serve "$(v .both.sshd)" || bad "sshd refused the drop-in: $(tail -2 "$T/sshd.log")"
is "networks chosen: IPv4 loopback logs in" "$(login 127.0.0.1)" "in"
is "networks chosen: IPv6 loopback logs in" "$(login ::1)" "in"
# The same line without its loopback patterns: 127.0.0.1 is now an address
# outside every range, which is what a LAN peer is to the real one.
serve "$(v .both.sshd | sed "s| $u@127\\.0\\.0\\.0/8||; s| $u@::1/128||")" || bad "sshd refused the drop-in"
is "a source outside every range is refused" "$(login 127.0.0.1)" "refused"
has "and sshd says why" "$(cat "$T/sshd.log")" "not listed in AllowUsers"
is "over IPv6 too" "$(login ::1)" "refused"
# Why the assertion exists: sshd rejects the whole file, so nobody logs in.
kill "$SSHD_PID" 2>/dev/null; wait "$SSHD_PID" 2>/dev/null; SSHD_PID=""
config "AllowUsers $u@127.0.0.0/8 $u@192.0.2.1/24"
out="$("$SSHD" -t -f "$T/sshd_config" 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && ok "a range with host bits set stops sshd reading its configuration" || bad "sshd accepted a range with host bits set"
has "naming the pattern" "$out" "invalid AllowUsers pattern"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
