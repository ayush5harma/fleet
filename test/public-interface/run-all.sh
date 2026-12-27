#!/usr/bin/env bash
# fleet as another flake uses it (lib.mkFleet, darwinModules, homeModules),
# by EVALUATING it: nothing is built or switched.
#
#   bash test/public-interface/run-all.sh
#
#   1. every slice evaluates on its own beside `sc` and `mcp-registry`, which
#      is what the starter's comments promise (five did not until 2026-12-27);
#   2. a value a host sets wins over fleet's, instead of stopping the
#      evaluation with "conflicting definition values";
#   3. a shipped role is refused until the host accepts it, and only the
#      shipped roles carry the maintainer's Android pins;
#   4. no alias hides a command of Nix;
#   5. mkFleet's arguments, and the mistakes it names.
# Needs nix and jq; skips (and says so) without them.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in '$(printf '%s' "$2" | tail -c 300)')" ;; esac; }
if ! command -v nix >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  printf 'SKIP  nix or jq is not available here\n0 passed, 0 failed\n'; exit 77
fi
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sliced/testhost" "$T/stray/my-mac"
cat >"$T/sliced/testhost/default.nix" <<'NIX'
{ inputs, slices, username, userHome, hostname, ... }: {
  imports = map (n: inputs.self.darwinModules.${n}) ([ "sc" "mcp-registry" ] ++ slices.system);
  system.stateVersion = 5;
  system.primaryUser = username;
  networking.hostName = hostname;
  users.users.${username}.home = userHome;
  nix.enable = false;
}
NIX
cat >"$T/sliced/testhost/home.nix" <<'NIX'
{ inputs, slices, ... }: {
  imports = map (n: inputs.self.homeModules.${n}) slices.homes;
  home.stateVersion = "24.05";
}
NIX
echo '{ }' >"$T/stray/my-mac/default.nix"
mkdir -p "$T/shared/my-mac"; cp -R "$T/sliced/testhost" "$T/shared/"

# part NAME: cases.nix's JSON for one part; on an error, its last line.
part() {
  FLAKE="git+file://$W" SCRATCH="$T" PART="$1" nix eval --impure --json --file "$W/test/public-interface/cases.nix" 2>"$T/$1.err" \
    || grep -E '^ *error:' "$T/$1.err" | tail -1
}
# Independent evaluations; two at a time, because each holds a nixpkgs.
P="overrides theirDefaults aliases shipped android specialArgs specialArgsTaken nixpkgsConfig badEntry stray"
part slices >"$T/slices.out" & slices=$!
for p in $P; do part "$p" >"$T/$p.out"; done
wait "$slices"
got() { cat "$T/$1.out"; }

echo "== every slice on its own =="
if jq -e . "$T/slices.out" >/dev/null 2>&1; then
  while IFS=$'\t' read -r what unmet; do
    is "$what" "$unmet" "[]"
  done < <(jq -r '(.system | to_entries[] | ["darwinModules." + .key, (.value | tojson)]),
      (.home | to_entries[] | ["homeModules." + .key, (.value | tojson)]),
      ["the starter'"'"'s example list with its own home.nix", (.template | tojson)],
      ["home services with downloadsSweep", (.sweep | tojson)],
      ["a shipped role over two slices", (.role | tojson)] | @tsv' "$T/slices.out")
else
  # A missing attribute stops the whole evaluation, so ask for each by name.
  bad "the slices evaluate: $(got slices)"
  for k in system home; do
    for n in $(nix eval --json "git+file://$W#$([ "$k" = system ] && echo darwinModules || echo homeModules)" --apply builtins.attrNames 2>/dev/null | jq -r '.[] | select(. != "default")'); do
      o="$(part "slices.$k.$n")"; [ "$o" = "[]" ] || printf '        %s.%s: %s\n' "$k" "$n" "$o"
    done
  done
  for n in template sweep role; do o="$(part "slices.$n")"; [ "$o" = "[]" ] || printf '        %s: %s\n' "$n" "$o"; done
fi

echo "== a host's own value wins =="
is "twenty settings fleet makes too" "$(got overrides)" '[6,"Asia/Tokyo","hx",true,true,8,9,false,false,5,false,false,true,"25.05","--reverse",true,"other@example.com","less",false,"ls"]'
is "and its mkDefault is no conflict: fleet's value stands" "$(got theirDefaults)" '[true,false]'

echo "== the shipped roles =="
for r in personal work; do
  has "$r is refused, and the message says what it turns on" "$(jq -r ".$r.refused[]" "$T/shipped.out" 2>&1)" "Remote Login"
  has "... and how to accept it" "$(jq -r ".$r.refused[]" "$T/shipped.out" 2>&1)" "sc.acceptShippedRole = true"
  is "$r builds once accepted" "$(jq -c ".$r.accepted" "$T/shipped.out" 2>&1)" "[]"
done
is "the Android pins are the shipped roles' alone" "$(got android)" '{"mac":[],"personal":["21.4.7075529"]}'

echo "== aliases =="
hidden="$(jq -r '.[]' "$T/aliases.out" 2>/dev/null | grep -x -E 'nix|nix-(build|shell|env|store|channel|collect-garbage|copy-closure|daemon|hash|instantiate|prefetch-url)' | tr '\n' ' ')"
is "none hides a command of Nix" "$hidden" ""
is "and there are some to look at" "$(jq 'length > 10' "$T/aliases.out" 2>&1)" "true"
is "no installer alias where appInstallers is off" "$(jq -c '[.[] | select(. == "install-apps" or . == "update-apps" or . == "xcode-signin")]' "$T/aliases.out" 2>&1)" "[]"

echo "== mkFleet's arguments =="
is "specialArgs reach a host's module" "$(got specialArgs)" '"yours"'
has "a name fleet passes itself is refused" "$(got specialArgsTaken)" "specialArgs cannot carry inputs"
is "nixpkgsConfig reaches nixpkgs" "$(got nixpkgsConfig)" '["example-1.0"]'
has "a registry entry that is no set is named" "$(got badEntry)" "testhost is a string"
has "a Mac renamed without its folder is told" "$(jq -r '.renamed[]' "$T/stray.out" 2>&1)" "rename it to hosts/testhost/"
is "a folder that others import is not remarked on" "$(jq -c .shared "$T/stray.out" 2>&1)" "[]"

echo
echo "public-interface: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
