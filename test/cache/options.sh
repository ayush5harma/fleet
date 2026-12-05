#!/usr/bin/env bash
# sc.cache renders what the Mac's daemon and the push read, on a declared
# host of the real flake (test/lib/hosts.sh), through test/cache/eval.nix.
# Both states of hosts/common/fleet-cache.nix are proved whichever one the
# tree carries: the placeholder (a cache not created yet) and a real key.
#   * the placeholder adds nothing to /etc/nix/nix.custom.conf (a malformed
#     trusted key breaks every substitution), and push off renders no push
#     file;
#   * the tree's own key, when real, is in nix.custom.conf, and a well-formed
#     key sits beside the settings hosts/common/default.nix writes there;
#   * a malformed key is an evaluation error that names the option;
#   * push.enable renders the env file, the words (the host user's home
#     folder among them, unless the host is a stand-in that names no one)
#     and the packages whose licence forbids redistribution;
#   * the darwin-rebuild app wraps darwin-rebuild with the cache options
#     with a real key and adds nothing with the placeholder, and the first
#     switch's question names the cache, or nothing.
# The state the tree does not carry is proved on a scratch copy of it.
# Only PASS/FAIL lines are printed: an evaluation error could quote a host.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
# shellcheck disable=SC1091
. "$W/test/lib/hosts.sh"

if ! CACHE_TEST_ROOT="$W" CACHE_TEST_HOST="$REG_ANY" nix eval --impure --json --file "$W/test/cache/eval.nix" \
     >"$T/r.json" 2>"$T/err"; then
  bad "test/cache/eval.nix did not evaluate ($(tail -n 1 "$T/err" | sed 's/darwinConfigurations\.[^ ]*/darwinConfigurations.<host>/g' | cut -c1-160))"
  echo "options: $PASS passed, $FAIL failed"; exit 1
fi
j() { jq -r "$1" "$T/r.json"; }
URL="$(nix eval --raw --file "$W/hosts/common/fleet-cache.nix" url)"
KEY="$(nix eval --raw --file "$W/hosts/common/fleet-cache.nix" publicKey)"
KEYED="$(j .keyed)"
echo "(the tree's key: $([ "$KEYED" = true ] && echo real || echo the placeholder))"

echo "================ 1. the placeholder adds nothing ================"
is "no active substituter"                 "$(j .placeholder.active)" 0
is "nix.custom.conf has no extra-substituters" "$(j .placeholder.customHasSubst)" false
is "no push file without push.enable"      "$(j .placeholder.pushEnv)" false
is "nor when a role's default is turned off" "$(j .noPushEnv)" false

echo "================ 2. the tree's own key ================"
if [ "$KEYED" = true ]; then
  is "the fleet cache is the active substituter" "$(j '.asIs.active | join(" ")')" "$URL"
  is "its URL and key are in nix.custom.conf" "$(j .asIs.hasFleetSubst)" true
else
  is "no active substituter"               "$(j '.asIs.active | length')" 0
  is "nix.custom.conf has no extra-substituters" "$(j .asIs.customHasSubst)" false
fi

echo "================ 3. a well-formed key reaches the daemon's config ================"
is "the URL and the key"                   "$(j .filled.hasSubst)" true
is "beside the existing settings"          "$(j .filled.keepsTrustedUsers)" true

echo "================ 4. a malformed key is refused at evaluation ================"
case "$(j '.bad[0] // ""')" in
  "sc.cache.substituters: https://example.invalid has a malfor"*) ok "the assertion names the option and the URL" ;;
  *) bad "no assertion for a malformed key: $(j '.bad')" ;;
esac

echo "================ 5. push.enable renders what cache-push.sh reads ================"
env_text="$(j .push.env)"
case "$env_text" in *"SC_CACHE_PUSH_CACHE='ayush5harma-fleet'"*) ok "the cache name" ;; *) bad "no cache name" ;; esac
case "$env_text" in *"SC_CACHE_CACHIX='/nix/store/"*"-cachix-"*"/bin/cachix'"*) ok "cachix from nixpkgs" ;; *) bad "no cachix path" ;; esac
case "$env_text" in *"SC_CACHE_PUSH_TOKEN_SECRET='CACHIX_AUTH_TOKEN'"*) ok "the token's secret name" ;; *) bad "no token secret name" ;; esac
case "$env_text" in *"SC_CACHE_PUSH_EXCLUDE='^android-sdk-|"*) ok "the name excludes" ;; *) bad "no exclude ERE" ;; esac
case "$env_text" in *"SC_CACHE_PUSH_PUBLIC='1'"*) ok "public by default" ;; *) bad "not marked public" ;; esac
if [ "$(j .push.hostIsStandin)" = true ]; then
  # The published example host: its accounts are at example.com, so it
  # names no one, and its words would only keep terraform local.
  is "a stand-in host gives no home-folder word" "$(j .push.wordsHaveHome)" false
  is "nor its stand-in account"            "$(j .push.wordsHaveAccount)" false
else
  is "the words hold the host user's home folder" "$(j .push.wordsHaveHome)" true
  is "and the host's account"              "$(j .push.wordsHaveAccount)" true
fi
android="$(j .push.androidInstalled)"
if [ "$android" = true ]; then
  if j '.push.unredistributable[]' | grep -q -- '-androidsdk$'; then ok "the installed Android SDK is listed by its licence"
  else bad "the Android SDK is installed but not listed as unredistributable"; fi
else
  ok "this host installs no Android SDK (nothing to list)"
fi

echo "================ 6. the darwin-rebuild app and the first switch, both states ================"
# A scratch copy of the tree (the two secret-bearing files left out) in the
# state the tree does not carry: the placeholder if its key is real, else a
# well-formed stand-in key.
C="$T/copy"; mkdir -p "$C"
(cd "$W" && git ls-files -z -- . ':!secrets.env.age' ':!app-sources.custom.json' | xargs -0 tar -cf - 2>/dev/null) | tar -xf - -C "$C"
if [ "$KEYED" = true ]; then
  sed -i '' -E 's#^([[:space:]]*publicKey = "[^"]*-1:)[^"]*"#\1PLACEHOLDER"#' "$C/hosts/common/fleet-cache.nix"
  KEYED_DIR="$W" PLACE_DIR="$C" K="$KEY"
else
  K="ayush5harma-fleet.cachix.org-1:AbCdEfGhIjKlMnOpQrStUvWxYz0123456789AbCdEfG="
  sed -i '' -E "s#^([[:space:]]*publicKey = \")[^\"]*\"#\\1$K\"#" "$C/hosts/common/fleet-cache.nix"
  KEYED_DIR="$C" PLACE_DIR="$W"
fi
(cd "$C" && git init -q && git add -A) >/dev/null 2>&1
copy_key="$(nix eval --raw --file "$C/hosts/common/fleet-cache.nix" publicKey 2>/dev/null)"
[ "$copy_key" != "$KEY" ] && ok "the scratch copy carries the other state" || bad "the scratch copy's key did not change"

program() { (cd "$1" && nix build --no-link --print-out-paths .#apps.aarch64-darwin.darwin-rebuild.program 2>/dev/null); }
question() {
  (cd "$1" && nix eval --raw ".#darwinConfigurations.\"$REG_ANY\".config.sc.cache.active" \
    --apply 'l: builtins.concatStringsSep " " (map (s: s.url) l) + "\n" + builtins.concatStringsSep " " (map (s: s.publicKey) l)' 2>/dev/null)
}

wrapper="$(program "$KEYED_DIR")"
if [ -n "$wrapper" ] && grep -qF -- "--option extra-substituters $URL --option extra-trusted-public-keys $K" "$wrapper"; then
  ok "with a real key the app wraps darwin-rebuild with the cache options"
else
  bad "the wrapper does not name the cache (program: ${wrapper:-none})"
fi
grep -q 'exec /nix/store/.*-darwin-rebuild/bin/darwin-rebuild "\$@"' "${wrapper:-/dev/null}" \
  && ok "and passes the caller's arguments first" || bad "the wrapper does not exec darwin-rebuild with \$@"
# The plain program is a path inside the darwin-rebuild package, which
# `nix build` cannot take as an installable; its value is enough.
plain="$(cd "$PLACE_DIR" && nix eval --raw .#apps.aarch64-darwin.darwin-rebuild.program 2>/dev/null)"
case "$plain" in */bin/darwin-rebuild) ok "with the placeholder it is plain darwin-rebuild" ;; *) bad "unexpected program with the placeholder: ${plain:-none}" ;; esac

# The question nix-switch asks on a Mac's first switch (its "fleet cache"
# block): line 1 the URLs, line 2 the keys.
first="$(question "$KEYED_DIR")"
is "the first switch's question names the cache URL" "$(printf '%s\n' "$first" | sed -n 1p)" "$URL"
is "and its key"                           "$(printf '%s\n' "$first" | sed -n 2p)" "$K"
first="$(question "$PLACE_DIR")"
[ -z "$(printf '%s\n' "$first" | tr -d '[:space:]')" ] && ok "with the placeholder it names nothing (the fetch is skipped)" || bad "placeholder answer not empty"

echo
echo "options: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
