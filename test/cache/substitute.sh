#!/usr/bin/env bash
# A signed binary cache is substituted from, not built from: the mechanism
# sc.cache relies on, proved without Cachix or the network.
#
# A path this fleet builds and no public cache has (the overlay's
# keychain-put, built here if it is not in the store yet) is copied into a
# local file:// cache signed with a throwaway key (`nix key
# generate-secret`), then realised into an EMPTY scratch store whose only
# substituter is that cache and whose only trusted key is that key, with
# --max-jobs 0: Nix may not build anything, so success means it substituted.
# Then the negatives: the same fetch with another key is refused, and so is
# one with no substituter at all, so the cache and the key are what made it
# work. Nothing touches the real store beyond building that one package.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
# shellcheck disable=SC1091
. "$W/test/lib/hosts.sh"

attr=".#darwinConfigurations.\"$REG_ANY\".pkgs.keychain-put"
drv="$(cd "$W" && nix eval --raw "$attr.drvPath" 2>/dev/null)" || { bad "keychain-put does not evaluate"; exit 1; }
out="$(cd "$W" && nix build --no-link --print-out-paths "$attr" 2>"$T/build.err")" || { bad "keychain-put does not build"; exit 1; }
ok "a fleet-built path: keychain-put (from the overlay)"
if curl -s -o /dev/null -w '%{http_code}' "https://cache.nixos.org/$(basename "$out" | cut -d- -f1).narinfo" 2>/dev/null | grep -qx 404; then
  ok "cache.nixos.org does not have it (what a fleet cache is for)"
fi

nix key generate-secret --key-name test-fleet-1 > "$T/sk"
nix key convert-secret-to-public < "$T/sk" > "$T/pk"
nix key generate-secret --key-name test-other-1 > "$T/sk2"
nix key convert-secret-to-public < "$T/sk2" > "$T/pk2"
nix copy --to "file://$T/cache?secret-key=$T/sk" "$out" 2>"$T/copy.err" || { bad "copy to the local cache"; cat "$T/copy.err"; exit 1; }
[ -n "$(find "$T/cache" -name '*.narinfo' -print -quit)" ] && ok "the local cache holds its narinfo" || bad "no narinfo written"
grep -q "^Sig: test-fleet-1:" "$T/cache/$(basename "$out" | cut -d- -f1).narinfo" && ok "signed by the throwaway key" || bad "not signed"

# The derivation (not its build inputs' outputs) goes into the scratch store,
# so realising it there asks: build, or substitute?
store="$T/store"
nix copy --derivation --to "$store" "$drv" 2>"$T/drvcopy.err" || { bad "copy the .drv to the scratch store"; cat "$T/drvcopy.err"; exit 1; }
fetch() {  # fetch <key file> <substituters>
  nix build --store "$store" --no-link --max-jobs 0 \
    --option substituters "$2" --option trusted-public-keys "$(cat "$1")" \
    --option extra-substituters "" --option extra-trusted-public-keys "" \
    "$drv^*" >"$T/fetch.log" 2>&1
}

if fetch "$T/pk2" "file://$T/cache"; then bad "another key was accepted"
else ok "with another key it is refused (nothing may be built)"; fi
if fetch "$T/pk" ""; then bad "no substituter at all still succeeded"
else ok "with no substituter it is refused too"; fi
if nix path-info --store "$store" "$out" >/dev/null 2>&1; then bad "it is valid before the real fetch"
else ok "the scratch store does not have it yet"; fi

if fetch "$T/pk" "file://$T/cache"; then ok "with the cache and its key: realised under --max-jobs 0, so substituted"
else bad "the signed cache was not substituted from"; tail -5 "$T/fetch.log"; fi
nix path-info --store "$store" "$out" >/dev/null 2>&1 && ok "the scratch store now has it" || bad "not valid in the scratch store"
if grep -q "building '" "$T/fetch.log"; then bad "the log shows a build"; else ok "the log shows no build"; fi
nix path-info --store "$store" --json "$out" 2>/dev/null | grep -q "test-fleet-1:" \
  && ok "its signature in the scratch store is the cache key's" || bad "no test-fleet-1 signature recorded"

echo
echo "substitute: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
