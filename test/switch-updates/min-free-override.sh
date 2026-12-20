#!/usr/bin/env bash
# nix-switch passes `min-free = 0` to the daemon through NIX_CONFIG only while
# the daemon does not carry it itself. A user who is not a trusted Nix user
# (the default since 2026-12-12, sc.features.nixTrustedUser) has such a client
# setting ignored with a warning on every nix call, so on a Mac whose daemon
# already has the setting the override must not be sent at all.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
ok() { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# The block as the script has it: from the seam's line to its closing `fi`.
awk '/^if ! grep -qx .min-free = 0. /{p=1} p{print} p&&/^fi$/{exit}' "$NS" >"$T/block.sh"
[ -s "$T/block.sh" ] && grep -q 'export NIX_CONFIG' "$T/block.sh" && ok "lifted the override block" || bad "could not lift the override block from nix-switch.sh"

got() { # got <daemon conf file> [NIX_CONFIG the caller already had]
  env -u NIX_CONFIG ${2:+NIX_CONFIG="$2"} NIX_SWITCH_DAEMON_CONF="$1" bash -c ". '$T/block.sh'; printf '%s' \"\${NIX_CONFIG-<unset>}\""
}
printf 'max-jobs = 4\nmin-free = 0\nfallback = true\n' >"$T/has"
printf 'max-jobs = 4\nmin-free = 10737418240\n' >"$T/old"
printf '# min-free = 0\nextra-min-free = 0\n' >"$T/lookalike"

[ "$(got "$T/has")" = "<unset>" ] && ok "the daemon has min-free = 0: nothing is sent" || bad "the override is sent although the daemon has the setting: $(got "$T/has")"
[ "$(got "$T/has" 'connect-timeout = 5')" = "connect-timeout = 5" ] && ok "and a NIX_CONFIG the caller set is left as it was" || bad "the caller's NIX_CONFIG was changed: $(got "$T/has" 'connect-timeout = 5')"
[ "$(got "$T/old")" = "min-free = 0" ] && ok "an older daemon setting: the override is sent" || bad "no override for a daemon still on the old setting: $(got "$T/old")"
[ "$(got "$T/none")" = "min-free = 0" ] && ok "no daemon file (a first switch): the override is sent" || bad "no override without a daemon file: $(got "$T/none")"
[ "$(got "$T/lookalike")" = "min-free = 0" ] && ok "a commented or longer-named line is not the setting" || bad "a look-alike line was read as the setting"
[ "$(got "$T/old" 'connect-timeout = 5')" = "connect-timeout = 5
min-free = 0" ] && ok "the override is appended to the caller's NIX_CONFIG, not put in its place" || bad "the caller's NIX_CONFIG was lost: $(got "$T/old" 'connect-timeout = 5')"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
