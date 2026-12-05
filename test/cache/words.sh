#!/usr/bin/env bash
# hosts/common/fleet-cache.nix privateWords: the words that keep a pushed
# path local name real people and Macs, and never a stand-in. A stand-in
# address (a reserved documentation domain: example.com, *.example, *.test,
# *.invalid) names no one, and its local part ("work", "you") or host name
# ("example") is a common word that would keep terraform's binary local:
# the published tree's own CI pushed 11 of its 32 cacheable paths that way
# (2026-12-05). Every value here is invented.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
in_words()  { if grep -qxF "$2" "$T/words"; then ok "$1"; else bad "$1 -- '$2' missing"; fi; }
not_words() { if grep -qxF "$2" "$T/words"; then bad "$1 -- '$2' present"; else ok "$1"; fi; }

cat > "$T/w.nix" <<EOF
let
  fc = import $W/hosts/common/fleet-cache.nix;
  hosts = {
    example = { user = "you"; claudeAccount = "you@example.com"; personalAccount = "you@example.com"; };
    standin2 = { user = "someone"; claudeAccount = "a@corp.example"; personalAccount = "b@mail.test"; };
    kestrelbook = { user = "kestrel"; claudeAccount = "kestrel.r@mailbox.org"; personalAccount = "kestrel.r@mailbox.org"; };
  };
  owner = { workAccount = "work@example.com"; labelPrefix = "com.example.fleet";
            git = { name = "You"; email = "you@example.com"; }; };
  realOwner = { workAccount = "kr@kestrel-works.org"; labelPrefix = "org.kestrel.fleet";
                git = { email = "kestrel.r@mailbox.org"; }; };
in {
  standin = builtins.concatStringsSep "\n" (fc.privateWords { inherit hosts owner; }) + "\n";
  real = builtins.concatStringsSep "\n" (fc.privateWords { inherit hosts; owner = realOwner; }) + "\n";
}
EOF
echo "================ 1. stand-ins name no one ================"
nix eval --raw --file "$T/w.nix" standin > "$T/words" 2>"$T/err" || { bad "eval failed: $(cat "$T/err")"; }
not_words "a stand-in host name is no word"          example
not_words "nor a host whose accounts are all stand-ins" standin2
not_words "nor its user"                             someone
not_words "nor a stand-in address"                   you@example.com
not_words "nor its local part"                       work
not_words "nor a reverse-DNS prefix under example"   com.example.fleet
echo "================ 2. a real host and owner are words ================"
in_words "a real host name"                          kestrelbook
in_words "its user, bare"                            kestrel
in_words "and as a home folder"                      /Users/kestrel
in_words "its account"                               kestrel.r@mailbox.org
in_words "and the account's local part"              kestrel.r
nix eval --raw --file "$T/w.nix" real > "$T/words" 2>"$T/err" || { bad "eval failed: $(cat "$T/err")"; }
in_words "a real work account"                       kr@kestrel-works.org
in_words "a real label prefix"                       org.kestrel.fleet
not_words "a short local part stays out (under 4)"   kr
echo
echo "words: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
