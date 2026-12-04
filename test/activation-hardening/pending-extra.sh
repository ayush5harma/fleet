#!/usr/bin/env bash
# `pending`'s extra-check directory: a module links an executable into it and
# `pending` turns each `<title><TAB><command>` line it prints into an item.
# The REAL pending-setup.sh runs against a scratch HOME and a scratch
# paths.env; the checks are stand-ins written here.
#   - the item shows, with its command
#   - a check that prints nothing, exits non-zero, prints half a line or
#     hangs past its bound adds nothing and breaks nothing
#   - no directory, or an empty one, is silent
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in the output" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in the output" ;; *) ok "$1" ;; esac; }

H="$T/home"; mkdir -p "$H"
printf "SC_HOST='testhost'\n" > "$T/paths.env"
X="$T/pending.d"; mkdir -p "$X"
pend() { HOME="$H" SC_PATHS_ENV="$T/paths.env" PENDING_EXTRA_DIR="${1:-$X}" bash "$W/scripts/pending-setup.sh" 2>&1; }
# What the machine itself reports, so the tests count only what the extra
# checks add (a Mac that has other things to say still passes).
count() { printf '%s\n' "$1" | sed -n 's/^.*[^0-9]\([0-9][0-9]*\) thing(s) need you.*$/\1/p' | head -1 | sed 's/^$/0/'; }
BASE="$(count "$(pend "$T/nowhere")")"; BASE="${BASE:-0}"
check() {  # check <name> <body...>
  local n="$1"; shift
  printf '#!/bin/bash\n%s\n' "$*" > "$X/$n"; chmod +x "$X/$n"
}

echo "================ 1. an item shows ================"
check one 'printf "Something extra needs you\topen the thing\n"'
out="$(pend)"
says "the title" "$out" "Something extra needs you"
says "the command" "$out" '$ open the thing'
[ "$(count "$out")" = "$((BASE + 1))" ] && ok "it is counted once" || bad "count is '$(count "$out")', want $((BASE + 1))"

echo "================ 2. a bad check adds nothing ================"
check two 'exit 0'
check three 'printf "Title only, no command\n"; exit 0'
check four 'printf "Failed run\tcmd\n"; exit 3'
check five 'sleep 30'
chmod -x "$X/two"; : > "$X/notexec"
start=$SECONDS; out="$(pend)"; took=$((SECONDS - start))
says "the good item is still there" "$out" "Something extra needs you"
saysnt "a line without a command is dropped" "$out" "Title only"
saysnt "a failing check's output is dropped" "$out" "Failed run"
saysnt "a check without the execute bit is not run" "$out" "notexec"
[ "$took" -lt 25 ] && ok "a hanging check is cut at its bound (${took}s)" || bad "a hanging check held pending for ${took}s"
[ "$(count "$out")" = "$((BASE + 1))" ] && ok "still exactly one added item" || bad "count is '$(count "$out")', want $((BASE + 1))"

echo "================ 3. nothing there, nothing said ================"
mkdir -p "$T/empty"
[ "$(count "$(pend "$T/empty")")" = "$BASE" ] && ok "an empty directory adds nothing" || bad "an empty directory changed the count"
[ "$(count "$(pend "$T/nowhere")")" = "$BASE" ] && ok "no such directory adds nothing" || bad "a missing directory changed the count"

echo
echo "pending-extra: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
