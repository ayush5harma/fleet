#!/usr/bin/env bash
# scripts/cache-push.sh decides what goes to a cache, proved offline: real
# store paths built here, a file:// upstream, a stub cachix that records its
# arguments, its stdin and whether it saw the token. No network, no real
# cache, no secrets file (SECRETS_ENC and AGE_KEY_FILE point at nothing).
#
# The paths, each a tiny derivation:
#   free      plain content                        -> pushed
#   uses      references `free`                    -> pushed
#   android   named android-sdk-...                -> kept (licence, by name)
#   onandr    references `android`                 -> kept (depends)
#   lic       listed in the exclude-paths file     -> kept (licence, by meta)
#   private   holds /Users/<a scratch user>        -> kept (private word)
#   link      a symlink whose TARGET holds it      -> kept (the NAR has it)
#   onpriv    references `private`                 -> kept (depends)
#   big       the word first, then 8 MB of zeros   -> kept (grep -q stops early;
#             the dump dies of SIGPIPE, which must not read as "no match")
#   upper     the word in other letter case        -> kept (macOS paths ignore case)
#   trivial   allowSubstitutes = false (writeText)  -> kept (no Mac would fetch it)
#   src       builtins.toFile, no derivation       -> kept (a source, not a build)
#   upstream  its narinfo is in the file:// cache  -> not pushed (upstream)
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CP="$W/scripts/cache-push.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()     { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()    { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
has()    { if grep -qxF "$3" "$2"; then ok "$1"; else bad "$1 (missing from $(basename "$2"))"; fi; }
hasnt()  { if grep -qxF "$3" "$2"; then bad "$1 (present in $(basename "$2"))"; else ok "$1"; fi; }

SYS="$(nix eval --impure --raw --expr builtins.currentSystem)"
SALT="$(date +%s)-$$"
cat > "$T/paths.nix" <<EOF
let
  mk = name: script: derivation {
    inherit name; system = "$SYS"; builder = "/bin/sh";
    args = [ "-c" script ]; salt = "$SALT";
  };
  free     = mk "fleet-free" "echo free > \$out";
  uses     = mk "fleet-uses" "echo \${free} > \$out";
  android  = mk "android-sdk-test" "echo sdk > \$out";
  onandr   = mk "fleet-on-android" "echo \${android} > \$out";
  lic      = mk "fleet-unfree" "echo unfree > \$out";
  private  = mk "fleet-private" "echo home=/Users/scratchperson > \$out";
  link     = mk "fleet-link" "/bin/mkdir \$out; /bin/ln -s /Users/scratchperson/x \$out/l";
  onpriv   = mk "fleet-on-private" "echo \${private} > \$out";
  big      = mk "fleet-big" "/bin/mkdir \$out; echo /Users/scratchperson > \$out/a; /bin/dd if=/dev/zero of=\$out/z bs=1048576 count=8 2>/dev/null";
  upper    = mk "fleet-upper" "echo HOME=/USERS/SCRATCHPERSON > \$out";
  trivial  = derivation {
    name = "fleet-trivial"; system = "$SYS"; builder = "/bin/sh";
    args = [ "-c" "echo config > \$out" ]; salt = "$SALT"; allowSubstitutes = false;
  };
  src      = builtins.toFile "fleet-src-$SALT" "a source";
  upstream = mk "fleet-upstream" "echo up > \$out";
  root     = mk "fleet-root" "echo \${uses} \${onandr} \${lic} \${link} \${onpriv} \${big} \${upper} \${trivial} \${src} \${upstream} > \$out";
in { inherit free uses android onandr lic private link onpriv big upper trivial src upstream root; }
EOF
for a in free uses android onandr lic private link onpriv big upper trivial upstream root; do
  p="$(nix build --impure --no-link --print-out-paths --file "$T/paths.nix" "$a" 2>"$T/build.err")" \
    || { echo "could not build $a:"; cat "$T/build.err"; exit 1; }
  printf -v "P_$a" %s "$p"
done
P_src="$(nix eval --impure --raw --file "$T/paths.nix" src)"
# shellcheck disable=SC2154 # P_* are assigned through printf -v above
{
  # The upstream: a file:// binary cache holding just `upstream`.
  mkdir -p "$T/up"
  nix copy --to "file://$T/up" "$P_upstream" 2>/dev/null
  printf '%s\n' "$P_lic" > "$T/exclude-paths"
  printf '%s\n' "" "/Users/scratchperson" > "$T/words"   # a blank line must not match everything

  # The stub records its arguments, its stdin, and whether the token reached it.
  cat > "$T/cachix" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" > "$STUB_DIR/args"
cat > "$STUB_DIR/stdin"
[ -n "${CACHIX_AUTH_TOKEN:-}" ] && echo yes > "$STUB_DIR/token" || echo no > "$STUB_DIR/token"
exit "${STUB_RC:-0}"
EOF
  chmod +x "$T/cachix"
  export STUB_DIR="$T" SECRETS_ENC="$T/none.age" AGE_KEY_FILE="$T/none.txt" SC_CACHE_PUSH_LOG="$T/push.log"
  common=(--env /nonexistent --cache testcache --cachix "$T/cachix" --upstreams "file://$T/up"
          --target-url "file://$T/nothing" --exclude '^android-sdk-' --exclude-paths "$T/exclude-paths"
          --words "$T/words" --timeout 60 --list "$T/list")

  echo "================ 1. a public cache gets only what is free and names no one ================"
  out="$(CACHIX_AUTH_TOKEN=tok-not-real bash "$CP" "${common[@]}" "$P_root" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] && ok "exit 0" || bad "exit $rc: $out"
  has   "free is pushed"                 "$T/list"  "$P_free"
  has   "a path using free is pushed"    "$T/list"  "$P_uses"
  hasnt "android-sdk-* is kept local"    "$T/list"  "$P_android"
  hasnt "its dependent is kept local"    "$T/list"  "$P_onandr"
  hasnt "an unredistributable path is kept local" "$T/list" "$P_lic"
  hasnt "a path naming a home folder is kept local" "$T/list" "$P_private"
  hasnt "a symlink target naming one too" "$T/list" "$P_link"
  hasnt "a path depending on it is kept local" "$T/list" "$P_onpriv"
  hasnt "a large path with the word early is kept local" "$T/list" "$P_big"
  hasnt "the word in other letter case is kept local" "$T/list" "$P_upper"
  hasnt "a never-substituted output is kept local" "$T/list" "$P_trivial"
  hasnt "a source no derivation builds is kept local" "$T/list" "$P_src"
  hasnt "what the upstream has is not pushed" "$T/list" "$P_upstream"
  hasnt "the root (depends on all) is kept local" "$T/list" "$P_root"
  says  "summary names the count"        "$out" "cache: pushed 2 paths ("
  says  "and the cache"                  "$out" "MB) to testcache"
  says  "and what stayed local"          "$out" "kept local: 2 not redistributable, 4 private, 2 never substituted, 3 depending on those"
  [ "$(cat "$T/args")" = "push testcache" ] && ok "cachix got 'push testcache' and nothing else" || bad "cachix args: $(cat "$T/args")"
  cmp -s <(sort "$T/stdin") <(sort "$T/list") && ok "cachix read the list on stdin" || bad "stdin differs from the list"
  [ "$(cat "$T/token")" = yes ] && ok "the token reached cachix's environment" || bad "no token in cachix's environment"
  if grep -q tok-not-real "$T/args" "$T/push.log" 2>/dev/null || case "$out" in *tok-not-real*) true ;; *) false ;; esac; then
    bad "the token appears in args, log or output"; else ok "the token is in no argument, log or output"; fi

  echo "================ 2. no token: nothing pushed, still exit 0 ================"
  rm -f "$T/args"
  out="$(env -u CACHIX_AUTH_TOKEN bash "$CP" "${common[@]}" "$P_root" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] && ok "exit 0" || bad "exit $rc"
  says "it says why"                     "$out" "no CACHIX_AUTH_TOKEN in secrets.env.age -- 2 paths"
  [ -e "$T/args" ] && bad "cachix ran without a token" || ok "cachix never ran"

  echo "================ 3. --dry-run reads no token and pushes nothing ================"
  out="$(CACHIX_AUTH_TOKEN=tok-not-real bash "$CP" "${common[@]}" --dry-run "$P_root" 2>&1)"
  says "it says what it would push"      "$out" "cache: would push 2 paths ("
  [ -e "$T/args" ] && bad "cachix ran on a dry run" || ok "cachix never ran"

  echo "================ 4. a failed push is exit 1, a switch warning ================"
  out="$(STUB_RC=3 CACHIX_AUTH_TOKEN=tok-not-real bash "$CP" "${common[@]}" "$P_root" 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] && ok "exit 1" || bad "exit $rc"
  says "it says it failed"               "$out" "push to testcache failed (exit 3)"

  echo "================ 5. a private cache gets every path no upstream has ================"
  out="$(CACHIX_AUTH_TOKEN=tok-not-real bash "$CP" "${common[@]}" --public 0 "$P_root" 2>&1)"
  has   "android-sdk-* goes to a private cache" "$T/list" "$P_android"
  has   "so does the private path"       "$T/list"  "$P_private"
  hasnt "upstream still is not pushed"   "$T/list"  "$P_upstream"

  echo "================ 6. the target cache counts as an upstream ================"
  mkdir -p "$T/target"; nix copy --to "file://$T/target" "$P_free" 2>/dev/null
  out="$(CACHIX_AUTH_TOKEN=tok-not-real bash "$CP" "${common[@]}" --target-url "file://$T/target" "$P_root" 2>&1)"
  hasnt "free is already in the target"  "$T/list"  "$P_free"
  has   "uses still goes"                "$T/list"  "$P_uses"

  echo "================ 7. no settings, no push ================"
  out="$(bash "$CP" --env /nonexistent "$P_root" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] && says "push off" "$out" "cache: push off" || bad "exit $rc"
}
echo
echo "push-filter: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
