#!/usr/bin/env bash
#
# `fleet up` with several sessions asking for the same setup at once starts
# exactly one process; every caller exits 0 with the same answer, and none
# prints a traceback (2026-12-13 review: the loser's INSERT raised an uncaught
# IntegrityError and its own server kept running, untracked).
# Offline: a scratch state directory, a real throwaway git repo, `sleep`.
#
#   bash test/fleet/up-race.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="${FLEET_UNDER_TEST:-$REPO/scripts/fleet.py}"
W="$(mktemp -d)"
cleanup() { for p in $(cat "$W"/pids 2>/dev/null); do kill "$p" 2>/dev/null; done; pkill -f "$W/start-marker" 2>/dev/null; rm -rf "$W"; }
trap cleanup EXIT
W="$(cd -P "$W" && pwd)"
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="$W/hive"
unset FLEET_NOW CLAUDE_CONFIG_DIR
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
j()   { python3 -c 'import json, sys
d = json.load(sys.stdin)
print(eval(sys.argv[1]))' "$1" 2>/dev/null; }

R="$W/repo"; mkdir -p "$R"; git -C "$R" init -q 2>/dev/null
cat > "$W/start-marker" <<'SH'
#!/bin/sh
echo "$$" >> "$1"
exec sleep 300
SH
chmod +x "$W/start-marker"

CALLERS=5
for round in 1 2 3; do
  name="race$round"; marker="$W/started.$round"; : > "$marker"
  for i in $(seq "$CALLERS"); do
    ( python3 "$FLEET" up "$name" --repo "$R" --json -- "$W/start-marker" "$marker" >"$W/out.$round.$i" 2>"$W/err.$round.$i"; echo $? > "$W/rc.$round.$i" ) &
  done
  wait
  # the started process writes its marker a moment after `fleet up` returns
  for _ in $(seq 40); do [ -s "$marker" ] && break; sleep 0.05; done
  sleep 0.3   # ...and a second, wrongly started one would have had time to as well
  rcs="$(cat "$W"/rc.$round.* | sort | uniq -c | tr -s ' ' | tr '\n' ';')"
  is "round $round: every caller exits 0" "$rcs" " $CALLERS 0;"
  is "round $round: exactly one process was started" "$(wc -l < "$marker" | tr -d ' ')" "1"
  is "round $round: every caller names the same pid" "$(for i in $(seq "$CALLERS"); do j 'd["pid"]' < "$W/out.$round.$i"; done | sort -u | wc -l | tr -d ' ')" "1"
  is "round $round: exactly one caller started it, the rest reused it" \
     "$(for i in $(seq "$CALLERS"); do j 'd["reused"]' < "$W/out.$round.$i"; done | sort | uniq -c | tr -s ' ' | tr '\n' ';')" " 1 False; $((CALLERS - 1)) True;"
  is "round $round: no traceback anywhere" "$(cat "$W"/err.$round.* | grep -c Traceback)" "0"
  is "round $round: the ledger holds one row" "$(python3 -c '
import sqlite3; print(sqlite3.connect("'"$W"'/state/ledger.db").execute("SELECT COUNT(*) FROM setups WHERE name = ?", ("'"$name"'",)).fetchone()[0])')" "1"
  pid="$(j 'd["pid"]' < "$W/out.$round.1")"; echo "$pid" >> "$W/pids"
  python3 "$FLEET" down "$name" --repo "$R" >/dev/null
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
