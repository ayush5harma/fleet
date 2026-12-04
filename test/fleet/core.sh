#!/usr/bin/env bash
#
# The fleet dispatcher and its shared library, against a scratch world.
# Offline: no network, no login, nothing under the owner's home.
#
#   bash test/fleet/core.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR=""
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
py()  { PYTHONPATH="$REPO/scripts/lib" python3 -c "$1"; }

out="$(python3 "$FLEET" help)"; is "help exits 0" "$?" "0"
case "$out" in *pause*) ok "help lists the pause command" ;; *) bad "help lists the pause command" ;; esac

python3 "$FLEET" no-such-command >/dev/null 2>&1; is "an unknown command is a usage error" "$?" "2"

python3 "$FLEET" pause --check; is "not paused at the start" "$?" "1"
python3 "$FLEET" pause >/dev/null; is "pause succeeds" "$?" "0"
python3 "$FLEET" pause --check; is "paused after pause" "$?" "0"
[ -f "$W/state/paused" ] && ok "the flag is in the state directory" || bad "the flag is in the state directory"
python3 "$FLEET" pause --off >/dev/null; python3 "$FLEET" pause --check; is "resumed after --off" "$?" "1"
python3 "$FLEET" pause --off >/dev/null; is "resuming twice is not an error" "$?" "0"
python3 "$FLEET" pause extra >/dev/null 2>&1; is "an unknown argument is a usage error" "$?" "2"

is "the default hold is the owner's 80" "$(py 'from fleetlib import common; print(common.policy()["hold_percent"])')" "80"
is "the default drain is the owner's 12 hours" "$(py 'from fleetlib import common; print(common.policy()["drain_hours"])')" "12"
mkdir -p "$W/config"; printf '{"hold_percent": 70}\n' > "$W/config/policy.json"
is "a rendered policy overrides a default" "$(py 'from fleetlib import common; print(common.policy()["hold_percent"])')" "70"
is "and leaves the other defaults" "$(py 'from fleetlib import common; print(common.policy()["drain_hours"])')" "12"
printf 'not json\n' > "$W/config/policy.json"
is "a broken policy file falls back to the defaults" "$(py 'from fleetlib import common; print(common.policy()["hold_percent"])')" "80"

is "no accounts file gives empty lists" "$(py 'from fleetlib import common; print(sorted(common.accounts().items()))')" "[('agy', []), ('claude', []), ('codex', [])]"

printf "# a comment\nSC_ROLE='personal'\nexport SC_HIVE_DIR=\"/x/[01] Personal/[10] Claude Hive\"\nSC_PLAIN=value\n" > "$W/paths.env"
is "paths.env: single quotes" "$(py 'from fleetlib import common; print(common.paths_env()["SC_ROLE"])')" "personal"
is "paths.env: export and double quotes" "$(py 'from fleetlib import common; print(common.paths_env()["SC_HIVE_DIR"])')" "/x/[01] Personal/[10] Claude Hive"
is "paths.env: bare value" "$(py 'from fleetlib import common; print(common.paths_env()["SC_PLAIN"])')" "value"
is "the hive comes from paths.env when not overridden" "$(FLEET_HIVE_DIR='' py 'from fleetlib import common; print(common.export_dir())')" "/x/[01] Personal/[10] Claude Hive/fleet"
is "no paths file means no hive" "$(FLEET_PATHS_ENV="$W/absent" FLEET_HIVE_DIR='' py 'from fleetlib import common; print(common.hive_dir())')" "None"

is "the clock can be pinned" "$(FLEET_NOW=1000 py 'from fleetlib import common; print(int(common.now()))')" "1000"

is "a module's migrations apply once, in order" "$(py '
from fleetlib import common
c = common.db()
m = [(1, ["CREATE TABLE t (a INTEGER)"]), (2, ["ALTER TABLE t ADD COLUMN b INTEGER"])]
print(common.ensure_schema(c, "demo", m), common.ensure_schema(c, "demo", m), [r[1] for r in c.execute("PRAGMA table_info(t)")])
')" "2 2 ['a', 'b']"
is "the ledger uses WAL" "$(py 'from fleetlib import common; print(common.db().execute("PRAGMA journal_mode").fetchone()[0])')" "wal"

py 'from fleetlib import common; common.atomic_write_json("'"$W"'/out/x.json", {"b": 1, "a": 2})'
is "atomic write creates the directory and sorts keys" "$(tr -d ' \n' < "$W/out/x.json")" '{"a":2,"b":1}'
is "and the file is private" "$(stat -f '%Lp' "$W/out/x.json" 2>/dev/null || stat -c '%a' "$W/out/x.json")" "600"

is "run reports a missing program as 127" "$(py 'from fleetlib import common; print(common.run(["/no/such/program"])[0])')" "127"
is "run reports a timeout as 124" "$(py 'from fleetlib import common; print(common.run(["sleep", "5"], timeout=1)[0])')" "124"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
