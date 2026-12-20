#!/usr/bin/env bash
# nix-switch shows a Cache step only on a Mac whose generation rendered the
# push settings (sc.cache.push.enable) and only on an updating switch, and
# numbers it with the rest. --dry-run stops before the first root call, so
# this changes nothing; SC_CACHE_PUSH_ENV points the switch at a scratch file.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in the plan" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in the plan" ;; *) ok "$1" ;; esac; }
mkdir -p "$T/home"
printf "SC_CACHE_PUSH_CACHE='testcache'\n" > "$T/cache-push.env"
# SC_PATHS_ENV names no file: a Mac's own /etc/system-config/paths.env declares
# its own clone, and nix-switch refuses to plan any other checkout (a scratch
# export of this tree, say) until it has been told --this-checkout (found
# 2026-12-20, running this suite in a public export on a configured Mac).
plan() { (cd "$W" && HOME="$T/home" SC_PATHS_ENV="$T/absent-paths.env" bash "$NS" --dry-run "$@" 2>&1); }

echo "================ 1. push settings rendered: a Cache step before the lock ================"
out="$(SC_CACHE_PUSH_ENV="$T/cache-push.env" plan)"
says   "the Cache step is 9 of 10"     "$out" "[9/10] Cache"
says   "it says what it would do"      "$out" "would push this Mac's new builds no upstream cache has"
says   "the lock is 10 of 10"          "$out" "[10/10] Lock"

echo "================ 2. no push settings: the plan is unchanged ================"
out="$(SC_CACHE_PUSH_ENV="$T/absent.env" plan)"
saysnt "no Cache step"                 "$out" "Cache"
says   "the lock is still 9 of 9"      "$out" "[9/9] Lock"

echo "================ 3. --no-update touches nothing external ================"
out="$(SC_CACHE_PUSH_ENV="$T/cache-push.env" plan --no-update)"
saysnt "no Cache step on --no-update"  "$out" "Cache"

echo
echo "switch-step: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
