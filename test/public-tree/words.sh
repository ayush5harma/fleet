#!/usr/bin/env bash
# scripts/lib/public-tree-words-for.nix: the one definition of "what names a
# person or a Mac" (2026-12-13). The public-tree check and the cache push
# filter (hosts/common/fleet-cache.nix privateWords) read it, so the two lists
# cannot drift: this suite compares them on the same invented input. Every
# value here is invented.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
in_words()  { if grep -qxF "$2" "$T/words"; then ok "$1"; else bad "$1 -- '$2' missing"; fi; }
not_words() { if grep -qxF "$2" "$T/words"; then bad "$1 -- '$2' present"; else ok "$1"; fi; }
if ! command -v nix >/dev/null 2>&1; then echo "  SKIP  no nix to evaluate with"; exit 77; fi

cat > "$T/w.nix" <<NIX
let
  wf = import $W/scripts/lib/public-tree-words-for.nix;
  fc = import $W/hosts/common/fleet-cache.nix;
  hosts = {
    example = { user = "you"; claudeAccount = "you@example.com"; personalAccount = "you@example.com"; };
    kestrelbook = { user = "kestrel"; claudeAccount = "kestrel.r@mailbox.org"; personalAccount = ""; };
    shorty = { user = "kim"; claudeAccount = "kim@mailbox.org"; personalAccount = "kim@mailbox.org"; };
  };
  owner = { workAccount = "kr@kestrel-works.org"; labelPrefix = "org.kestrel.fleet";
            git = { name = "Kestrel"; email = "kestrel.r@mailbox.org"; }; };
  standin = { workAccount = "work@example.com"; labelPrefix = "com.example.fleet"; git.email = "you@example.com"; };
  lines = l: builtins.concatStringsSep "\n" l + "\n";
in {
  real = lines (wf { inherit hosts owner; });
  kept = lines (wf { inherit hosts; owner = standin; });
  skipped = lines (wf { inherit hosts; owner = standin; skipStandins = true; });
  cache = lines (fc.privateWords { inherit hosts owner; });
  cacheStandin = lines (fc.privateWords { inherit hosts; owner = standin; });
  realSkip = lines (wf { inherit hosts owner; skipStandins = true; });
}
NIX
ev() { nix eval --raw --file "$T/w.nix" "$1" > "$T/$1" 2>"$T/err" || { bad "eval $1 failed: $(head -2 "$T/err")"; : > "$T/$1"; }; }
for a in real kept skipped cache cacheStandin realSkip; do ev "$a"; done

echo "================ 1. what a word is"
cp "$T/real" "$T/words"
in_words  "a host name"                     kestrelbook
in_words  "its user and its home folder"    /Users/kestrel
in_words  "a short user's home folder (the bare name is under 4)" /Users/kim
not_words "the short bare user"             kim
in_words  "an account and its local part"   kestrel.r@mailbox.org
in_words  "the work account"                kr@kestrel-works.org
in_words  "the label prefix"                org.kestrel.fleet
in_words  "the git email"                   kestrel.r@mailbox.org
not_words "the git name is no word"         Kestrel
not_words "an account left out is no word"  ""
echo "================ 2. stand-ins: kept for the check, skipped for the cache"
cp "$T/kept" "$T/words"
in_words  "the check keeps a stand-in host" example
in_words  "and a stand-in address"          you@example.com
cp "$T/skipped" "$T/words"
not_words "skipStandins drops the stand-in host"    example
not_words "and its address"                 you@example.com
not_words "and a label prefix under example" com.example.fleet
echo "================ 3. the cache reads the same list"
if [ "$(sort -u "$T/cache")" = "$(sort -u "$T/realSkip")" ]; then ok "fleet-cache privateWords equals the shared list for a real owner"
else bad "fleet-cache privateWords differs from the shared list: $(diff <(sort -u "$T/cache") <(sort -u "$T/realSkip") | head -6 | tr '\n' ' ')"; fi
if [ "$(sort -u "$T/cacheStandin")" = "$(sort -u "$T/skipped")" ]; then ok "and for a stand-in owner"
else bad "fleet-cache privateWords differs for a stand-in owner"; fi
echo
echo "words: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
