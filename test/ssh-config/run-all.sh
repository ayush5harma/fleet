#!/usr/bin/env bash
# The order of the Host blocks in the rendered ~/.ssh/config, on every
# declared host, by EVALUATING the flake.
#
#   bash test/ssh-config/run-all.sh
#
# WHY. ssh takes the first value it meets for each option, so the order of
# the blocks is behaviour. They come from more than one module (the shared
# defaults in hosts/common/home/ssh.nix, a host's own from its host layer),
# and what orders them is home-manager, not the order anyone wrote them in:
# sorted by name in byte order, "*" last. This pins that rule, so a
# home-manager that orders them differently, or a block given a DAG edge by
# mistake, shows here and not as a login that goes through the wrong proxy.
# Needs nix; skips (and says so) without it.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
NIX="$(command -v nix 2>/dev/null || true)"; [ -n "$NIX" ] || NIX=/nix/var/nix/profiles/default/bin/nix
if [ ! -x "$NIX" ] || ! git -C "$W" rev-parse --git-dir >/dev/null 2>&1; then
  printf 'SKIP  nix or a git checkout is not available here\n0 passed, 0 failed\n'; exit 77
fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
hosts="$("$NIX" eval --raw --file "$W/hosts/registry.nix" --apply 'r: builtins.concatStringsSep " " (builtins.attrNames r)' 2>/dev/null)" \
  || { printf 'FAIL  the host registry did not evaluate\n0 passed, 1 failed\n'; exit 1; }
i=0
for h in $hosts; do
  i=$((i+1)); echo "================ host $i ================"
  u="$("$NIX" eval --raw --file "$W/hosts/registry.nix" --apply "r: r.\"$h\".user" 2>/dev/null)"
  if ! (cd "$W" && "$NIX" eval --raw ".#darwinConfigurations.\"$h\".config.home-manager.users.$u.home.file.\".ssh/config\".text") > "$T/config" 2> "$T/err"; then
    bad "the ssh config did not evaluate: $(grep -v '^warning' "$T/err" | head -c 300)"; continue
  fi
  sed -n 's/^Host //p' "$T/config" > "$T/got"
  n="$(wc -l < "$T/got" | tr -d ' ')"
  [ "$n" -ge 1 ] && ok "it has Host blocks ($n)" || bad "no Host block was rendered"
  [ "$(tail -n 1 "$T/got")" = "*" ] && ok 'the defaults for every host ("*") come last' || bad "the last block is '$(tail -n 1 "$T/got")', not \"*\""
  [ "$(grep -cx '\*' "$T/got")" = 1 ] && ok '... and once' || bad '"*" is rendered more than once, or not at all'
  { grep -vx '\*' "$T/got" | LC_ALL=C sort; echo '*'; } > "$T/want"
  if cmp -s "$T/got" "$T/want"; then ok "the other blocks are in byte order of their names"
  else bad "the blocks are not in byte order: got [$(paste -sd'|' "$T/got")], want [$(paste -sd'|' "$T/want")]"; fi
  [ -z "$(sort "$T/got" | uniq -d)" ] && ok "no pattern is rendered twice" || bad "a pattern is rendered twice: $(sort "$T/got" | uniq -d | paste -sd'|' -)"
done
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
