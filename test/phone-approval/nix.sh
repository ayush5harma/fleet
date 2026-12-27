#!/usr/bin/env bash
# What sc.features.phoneApproval makes a switch write, by evaluating the real
# flake (nothing is built or switched): the PAM line and its place, the state
# directory and its modes, paths.env, sshd's keepalive, and nothing at all
# where it is off. No shipped role turns it on. Needs nix and jq.
#
#   bash test/phone-approval/nix.sh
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
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck source=test/lib/hosts.sh
. "$W/test/lib/hosts.sh" || { printf 'SKIP  the host registry cannot be read here\n0 passed, 0 failed\n'; exit 77; }
if ! FLAKE="git+file://$W" HOST="$REG_ANY" nix eval --impure --json --file "$W/test/phone-approval/nix.nix" >"$T/v.json" 2>"$T/err"; then
  printf '  FAIL  evaluation: %s\n0 passed, 1 failed\n' "$(grep -E 'error' "$T/err" | tail -3)"; exit 1
fi
v() { jq -r "$1" "$T/v.json"; }
modules() { v ".$1.sudoLocal" | awk 'NF { n = $3; sub(/.*\//, "", n); printf "%s:%s ", $2, n }'; }

echo "================ sudo's stack"
is "off: as it was" "$(modules off)" "optional:pam_reattach.so sufficient:pam_watchid_local.so sufficient:pam_tid.so "
is "on: after reattach, before the Watch and Touch ID" "$(modules on)" \
  "optional:pam_reattach.so sufficient:pam_fleet_approve.so sufficient:pam_watchid_local.so sufficient:pam_tid.so "
is "on without the Watch" "$(modules noWatch)" "optional:pam_reattach.so sufficient:pam_fleet_approve.so sufficient:pam_tid.so "
has "its timeout and the name the phone paired with" "$(v .on.sudoLocal)" "pam_fleet_approve.so timeout=60 host=$REG_ANY"
has "a module path in the store, which the activation guard load-tests" "$(v .on.sudoLocal)" "/nix/store/"

echo "================ the state directory"
act="$(v .on.activation)"
has "modes: root and the keys" "$act" "chmod 0755 /var/db/fleet-approve /var/db/fleet-approve/approvers /var/db/fleet-approve/requests"
has "responses: written by all, listed by none" "$act" "chmod 1733 /var/db/fleet-approve/responses"
has "listeners: sticky" "$act" "chmod 1777 /var/db/fleet-approve/listeners"
has "root:wheel" "$act" "chown root:wheel /var/db/fleet-approve "
lacks "off: activation does not mention it" "$(v .off.activation)" "fleet-approve"

echo "================ paths.env and sshd"
has "paths.env says it is on" "$(v .on.paths)" "SC_PHONE_APPROVAL='1'"
lacks "off: no line" "$(v .off.paths)" "PHONE_APPROVAL"
lacks "  and not in the list of what is off either" "$(v .off.paths)" "phoneApproval"
has "a dead phone's session is closed" "$(v .on.sshd)" "ClientAliveInterval 15"
has "  after three unanswered" "$(v .on.sshd)" "ClientAliveCountMax 3"
lacks "off: sshd is not touched" "$(v .off.sshd)" "ClientAlive"

echo "================ what it needs"
is "nothing refused when on" "$(v '.on.refused | length')" "0"
has "without sudoTouchId" "$(v '.noTouch.refused | join(" ")')" "sc.features.sudoTouchId, which it needs"
has "without remoteShell" "$(v '.noRemote.refused | join(" ")')" "sc.features.remoteShell, which it needs"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
