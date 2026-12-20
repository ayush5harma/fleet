#!/usr/bin/env bash
#
# The audio helper's bundle (overlays/default.nix) is named under the declared
# label prefix, the one its launchd agent's label is built from
# (hosts/common/home/services.nix). Until 2026-12-04 the overlay had a prefix
# typed in, so a Mac declared with another one ran an agent under its own
# label and a bundle under somebody else's (issue #365).
#
#   bash test/host-registry/overlay-bundle-id.sh
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
command -v nix >/dev/null 2>&1 || { echo "SKIP no nix"; exit 77; }

echo "== the overlay alone, with an invented prefix"
# Only the one attribute is forced, so a stand-in for nixpkgs that hands
# mkDerivation's argument back is enough: no package set is evaluated.
phase() {
  nix eval --raw --impure --expr "
    ((import $W/overlays/default.nix $1) { } { stdenv.mkDerivation = a: a; }).audio-route.installPhase
  " 2>"$T/nix.err" || { printf 'EVAL-FAILED: '; grep 'error:' "$T/nix.err" | tail -1; }
}
out="$(phase '{ labelPrefix = "org.example.lab"; }')"
expect "the bundle identifier is the prefix and the helper's name" "$out" \
  "<key>CFBundleIdentifier</key><string>org.example.lab.audio-route</string>"
is_one="$(grep -c 'CFBundleIdentifier' <<<"$out")"
[ "$is_one" = 1 ] && pass "... and it is the only identifier in the bundle" || fail "the bundle carries $is_one identifiers"
out="$(phase '{ }')"
expect "an overlay given no prefix does not evaluate" "$out" "EVAL-FAILED"
expect "... for that reason and no other" "$out" "without required argument 'labelPrefix'"
refuse "... so no bundle is ever built under a default" "$out" "CFBundleIdentifier"

echo "== the declared flake"
# The value is the owner's: compared here, never printed.
registry_names
real="$(nix eval --raw "git+file://$W#darwinConfigurations.\"$REG_ANY\".pkgs.audio-route.installPhase" 2>"$T/nix.err")" \
  || { fail "the declared flake's audio helper does not evaluate: $(tail -1 "$T/nix.err" | cut -c1-80)"; finish; }
[ -n "$REG_LABEL_PREFIX" ] || { fail "the helper gave no label prefix"; finish; }
if grep -qF -- "<string>$REG_LABEL_PREFIX.audio-route</string>" <<<"$real"; then
  pass "a declared host's bundle is named under the declared prefix"
else
  fail "a declared host's bundle is not named under the declared prefix"
fi

echo "== every declared host installs the overlay's helpers"
# hosts/common/packages.nix guards keychain-put and disclaim-exec with
# `pkgs ? name` so a slice used without this flake's overlay still evaluates;
# the cost is that a renamed or broken overlay attribute would silently drop
# the helper. Pinned here by package name, per host.
for h in $REG_HOSTS; do
  names="$(nix eval --json "git+file://$W#darwinConfigurations.\"$h\".config.environment.systemPackages" \
    --apply 'ps: map (p: p.pname or p.name or "") ps' 2>"$T/nix.err")" \
    || { fail "a declared host's package list does not evaluate: $(tail -1 "$T/nix.err" | cut -c1-80)"; continue; }
  for p in disclaim-exec keychain-put; do
    if jq -e --arg p "$p" 'index($p) != null' <<<"$names" >/dev/null; then
      pass "a declared host installs $p"
    else
      fail "a declared host does not install $p (a guard in packages.nix dropped it?)"
    fi
  done
done

finish
