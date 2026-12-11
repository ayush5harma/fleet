#!/usr/bin/env bash
#
# fleet export against a scratch world: plain month files in <hive>/fleet/, a
# record never written twice, bounded, single-flight, and a refusal when there is
# no hive (or none this process can list). Offline: the other package's commands
# are fixtures (FLEET_FAKE_FINDING_LIST, FLEET_FAKE_RUN_LIST).
#
#   bash test/fleet/export.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'chmod -R u+rwx "$W" 2>/dev/null; kill "${HOLDER:-0}" 2>/dev/null; rm -rf "$W"' EXIT
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="$W/hive" FLEET_NOW=1796040000
unset FLEET_FAKE_FINDING_LIST FLEET_FAKE_RUN_LIST
mkdir -p "$W/hive" "$W/state" "$W/cache"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
lines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
export_run() { python3 "$FLEET" export "$@" > "$W/out" 2> "$W/err"; RC=$?; }
F="$W/hive/fleet"

echo "---- refusals ----"
FLEET_HIVE_DIR="" export_run
is "no hive declared: refused with 3" "$RC" "3"
grep -q "no hive is declared" "$W/err" && ok "the refusal says why" || bad "the refusal says why"
[ ! -e "$W/hive/fleet" ] && ok "nothing was created" || bad "nothing was created"
FLEET_HIVE_DIR="$W/not-mounted" export_run
is "a hive that is not there: refused with 3" "$RC" "3"
[ ! -e "$W/not-mounted" ] && ok "the hive folder itself is never created" || bad "the hive folder itself is never created"
printf "SC_HIVE_DIR='%s'\n" "$W/hive-from-paths" > "$W/paths.env"; mkdir -p "$W/hive-from-paths"
FLEET_HIVE_DIR="" FLEET_FAKE_FINDING_LIST=/nonexistent FLEET_FAKE_RUN_LIST=/nonexistent export_run
is "SC_HIVE_DIR from paths.env is the hive when FLEET_HIVE_DIR is empty" "$RC" "0"
grep -q "hive-from-paths/fleet" "$W/state/export.json" && ok "and it used that one" || bad "and it used that one"
rm -f "$W/state/export.json" "$W/cache/durable-age"
rm -f "$W/paths.env"
if [ "$(id -u)" != 0 ]; then
  mkdir -p "$W/unlistable"; chmod 111 "$W/unlistable"
  FLEET_HIVE_DIR="$W/unlistable" export_run
  chmod 755 "$W/unlistable"
  is "a hive this process cannot list: refused with 3" "$RC" "3"
  grep -q "cannot list the hive" "$W/err" && ok "and says it is the launchd shape" || bad "and says it is the launchd shape"
  [ ! -e "$W/unlistable/fleet" ] && ok "and wrote nothing" || bad "and wrote nothing"
fi
[ ! -e "$W/state/export.json" ] && ok "a refused run leaves no export stamp" || bad "a refused run leaves no export stamp"

echo "---- the first export ----"
cat > "$W/findings.json" <<'EOF'
{"findings": [
  {"id": "f1", "repo": "r", "question": "q1", "result": "one", "at": 1792065600},
  {"id": "f2", "repo": "r", "question": "q2", "result": "two", "at": "2026-11-02T08:00:00Z"},
  {"id": "f3", "repo": "r", "question": "q3", "result": "three", "created_at": 1795161600000}
]}
EOF
cat > "$W/runs.json" <<'EOF'
[{"run": "a", "role": "think", "tool": "claude", "started_at": 1793606400},
 {"run": "b", "role": "implement", "tool": "codex", "started_at": 1795161600}]
EOF
cat > "$W/state/quota-history.jsonl" <<'EOF'
{"at": 1792065600, "tool": "claude", "account": "personal", "windows": {"week": {"used": 10}}}
{"at": 1795161600, "tool": "agy", "account": "secondary", "windows": {"week": {"used": 3}}}
EOF
export FLEET_FAKE_FINDING_LIST="$W/findings.json" FLEET_FAKE_RUN_LIST="$W/runs.json"
export_run
is "exit 0" "$RC" "0"
is "findings split by month: October" "$(lines "$F/findings-2026-10.jsonl")" "1"
is "findings split by month: November (an ISO time and a millisecond time)" "$(lines "$F/findings-2026-11.jsonl")" "2"
is "run records: October is empty, so no file" "$(lines "$F/runs-2026-10.jsonl")" "0"
is "run records: both are November's" "$(lines "$F/runs-2026-11.jsonl")" "2"
is "quota history: October" "$(lines "$F/quota-history-2026-10.jsonl")" "1"
is "quota history: November" "$(lines "$F/quota-history-2026-11.jsonl")" "1"
python3 - "$F" <<'EOF' && ok "every line is one JSON object" || bad "every line is one JSON object"
import glob, json, sys
for path in glob.glob(sys.argv[1] + "/*.jsonl"):
    for line in open(path):
        assert isinstance(json.loads(line), dict), path
EOF
is "only plain .jsonl files in the hive's fleet folder" "$(find "$F" -type f ! -name '*.jsonl' | wc -l | tr -d ' ')" "0"
is "no sqlite or lock file in the hive" "$(find "$W/hive" \( -name '*.db*' -o -name '*.lock' -o -name '.lock' -o -name '*-wal' \) | wc -l | tr -d ' ')" "0"
is "the single-flight lock is gone after the run" "$([ -e "$W/state/export.lock" ] || [ -L "$W/state/export.lock" ] && echo held || echo free)" "free"
[ -f "$W/state/export.json" ] && ok "an export stamp is written" || bad "an export stamp is written"
case "$(cat "$W/cache/durable-age" 2>/dev/null)" in export=1796040000*) ok "the status line's age file holds the export time" ;; *) bad "the status line's age file holds the export time (got: $(cat "$W/cache/durable-age" 2>/dev/null))" ;; esac
snapshot="$(cd "$F" && cat ./*.jsonl | shasum -a 256)"

echo "---- idempotence: the same fixtures again ----"
export_run
is "exit 0" "$RC" "0"
is "nothing new is written" "$(cd "$F" && cat ./*.jsonl | shasum -a 256)" "$snapshot"
grep -q "nothing new" "$W/out" && ok "and it says so" || bad "and it says so"

echo "---- a lost cursor cannot repeat a line ----"
rm -f "$W/state/export-cursor.json"
export_run
is "files are byte-identical after a run with no cursor" "$(cd "$F" && cat ./*.jsonl | shasum -a 256)" "$snapshot"
# The quota file is read from byte 0 again, and the month files' hashes stop the repeats.
is "quota history is not duplicated either" "$(lines "$F/quota-history-2026-10.jsonl")" "1"

echo "---- new records are written once ----"
cat > "$W/findings.json" <<'EOF'
{"findings": [
  {"id": "f1", "repo": "r", "question": "q1", "result": "one", "at": 1792065600},
  {"id": "f2", "repo": "r", "question": "q2", "result": "two", "at": "2026-11-02T08:00:00Z"},
  {"id": "f3", "repo": "r", "question": "q3", "result": "three", "created_at": 1795161600000},
  {"id": "f4", "repo": "r", "question": "q4", "result": "four", "at": 1795161600},
  {"id": "f5", "repo": "r", "question": "q5", "result": "five", "at": 1796083201}
]}
EOF
printf '{"at": 1796040000, "tool": "claude", "account": "personal", "windows": {"week": {"used": 12}}}\n' >> "$W/state/quota-history.jsonl"
export_run
is "the finding at the cursor's own second is new and written once" "$(grep -c '"id":"f4"' "$F/findings-2026-11.jsonl")" "1"
is "a finding in a later month opens that month's file" "$(lines "$F/findings-2026-12.jsonl")" "1"
is "the appended quota line is the only new one" "$(lines "$F/quota-history-2026-11.jsonl")" "2"
is "November findings: three in all" "$(lines "$F/findings-2026-11.jsonl")" "3"
snapshot="$(cd "$F" && cat ./*.jsonl | shasum -a 256)"
export_run
is "and a run after that adds nothing" "$(cd "$F" && cat ./*.jsonl | shasum -a 256)" "$snapshot"
printf '{"at": 1796040000, "note": "half' >> "$W/state/quota-history.jsonl"
export_run
is "a half-written last line of the quota file waits" "$(lines "$F/quota-history-2026-11.jsonl")" "2"
printf -- '-written"}\n' >> "$W/state/quota-history.jsonl"
export_run
is "and is exported once it is complete" "$(lines "$F/quota-history-2026-11.jsonl")" "3"

echo "---- bounded: --max ----"
rm -rf "$F" "$W/state/export-cursor.json"
python3 - "$W/findings.json" <<'EOF'
import json, sys
base = 1792065600
json.dump({"findings": [{"id": "n%d" % i, "at": base + i * 60} for i in range(5)]}, open(sys.argv[1], "w"))
EOF
: > "$W/state/quota-history.jsonl"; echo '[]' > "$W/runs.json"
export_run --max 2
is "the first run writes the oldest two" "$(grep -c . "$F/findings-2026-10.jsonl")" "2"
grep -q "wait for the next run" "$W/out" && ok "and says three are waiting" || bad "and says three are waiting"
is "the oldest are the ones written" "$(grep -c '"id":"n0"\|"id":"n1"' "$F/findings-2026-10.jsonl")" "2"
export_run --max 2
export_run --max 2
is "three runs write all five, each once" "$(lines "$F/findings-2026-10.jsonl")" "5"
is "no id twice" "$(grep -o '"id":"n[0-9]"' "$F/findings-2026-10.jsonl" | sort | uniq -d | wc -l | tr -d ' ')" "0"
python3 "$FLEET" export --max 0 >/dev/null 2>&1; is "--max 0 is a usage error" "$?" "2"
python3 "$FLEET" export --bogus >/dev/null 2>&1; is "an unknown flag is a usage error" "$?" "2"

echo "---- a failed append keeps the cursor, and the next run writes it once ----"
rm -rf "$F" "$W/state/export-cursor.json"
mkdir -p "$F/findings-2026-10.jsonl"     # a directory where the month file should be
export_run
is "the failed kind makes the run exit 1" "$RC" "1"
grep -q "FAILED findings" "$W/err" && ok "and names the kind" || bad "and names the kind"
rmdir "$F/findings-2026-10.jsonl"
export_run
is "after the cause is gone the records are written" "$(lines "$F/findings-2026-10.jsonl")" "5"
is "exactly once" "$(grep -o '"id":"n[0-9]"' "$F/findings-2026-10.jsonl" | sort | uniq -d | wc -l | tr -d ' ')" "0"

echo "---- an online-only month file the cloud will not serve (2026-12-10: EDEADLK, no path) ----"
# A Drive-backed month file that is online-only and will not hydrate answers a
# read with EDEADLK (errno 11 on macOS) and a message with no path in it. The
# module asks for the bytes with a one-byte read in a subprocess and retries; if
# the file stays unreadable the kind is SKIPPED (cursor untouched, the next run
# repeats it), never FAILED. FLEET_FAKE_READ_FAULT=<n>|always makes the first n
# (or every) read of an existing month file raise EDEADLK, because a scratch
# file cannot be made online-only (FLEET_FAKE_READ_FAULT_ONLY=tail|hashes limits
# it to one of the two reads); FLEET_EXPORT_RETRY_DELAY=0 drops the backoff.
export FLEET_EXPORT_RETRY_DELAY=0
rm -rf "$F" "$W/state/export-cursor.json"; : > "$W/state/quota-history.jsonl"
export FLEET_FAKE_FINDING_LIST="$W/findings.json" FLEET_FAKE_RUN_LIST="$W/absent.json"
echo '{"findings": [{"id": "d1", "at": 1792065600}]}' > "$W/findings.json"
export_run
is "the month file is there to be read back" "$(lines "$F/findings-2026-10.jsonl")" "1"
echo '{"findings": [{"id": "d1", "at": 1792065600}, {"id": "d2", "at": 1792065700}]}' > "$W/findings.json"
FLEET_FAKE_READ_FAULT=1 export_run
is "EDEADLK once, then readable: exit 0" "$RC" "0"
is "and the new record was exported" "$(lines "$F/findings-2026-10.jsonl")" "2"
grep -q "FAILED" "$W/err" && bad "and no FAILED line" || ok "and no FAILED line"
echo '{"findings": [{"id": "d1", "at": 1792065600}, {"id": "d2", "at": 1792065700}, {"id": "d3", "at": 1792065800}]}' > "$W/findings.json"
FLEET_FAKE_READ_FAULT=3 export_run
is "EDEADLK on three reads, the fourth works (three retries): exported" "$(lines "$F/findings-2026-10.jsonl")" "3"
echo '{"findings": [{"id": "d1", "at": 1792065600}, {"id": "d2", "at": 1792065700}, {"id": "d3", "at": 1792065800}, {"id": "d4", "at": 1792065900}]}' > "$W/findings.json"
cursor_before="$(cat "$W/state/export-cursor.json")"; lines_before="$(lines "$F/findings-2026-10.jsonl")"
FLEET_FAKE_READ_FAULT=always export_run
is "EDEADLK for ever: exit 0, as for any skipped kind" "$RC" "0"
grep -q "skipped findings: .*findings-2026-10.jsonl" "$W/out" && ok "the message names the path" || bad "the message names the path (got: $(cat "$W/out"))"
grep -q "FAILED" "$W/err" && bad "it is not FAILED" || ok "it is not FAILED"
is "the cursor is unchanged" "$(cat "$W/state/export-cursor.json")" "$cursor_before"
is "nothing was written to the month file" "$(lines "$F/findings-2026-10.jsonl")" "$lines_before"
export_run
is "the next run, once the file is readable, writes the record" "$(grep -c '"id":"d4"' "$F/findings-2026-10.jsonl")" "1"
is "exactly once" "$(lines "$F/findings-2026-10.jsonl")" "4"
# The tail-byte read (append_lines) is guarded too: a run whose hash read-back
# works but whose tail read fails first.
echo '{"findings": [{"id": "d1", "at": 1792065600}, {"id": "d2", "at": 1792065700}, {"id": "d3", "at": 1792065800}, {"id": "d4", "at": 1792065900}, {"id": "d5", "at": 1792066000}]}' > "$W/findings.json"
FLEET_FAKE_READ_FAULT=always FLEET_FAKE_READ_FAULT_ONLY=tail export_run
is "a tail-byte read that never works skips the kind too" "$(grep -c '"id":"d5"' "$F/findings-2026-10.jsonl")" "0"
grep -q "skipped findings" "$W/out" && ok "and says so" || bad "and says so"
FLEET_FAKE_READ_FAULT=1 FLEET_FAKE_READ_FAULT_ONLY=tail export_run
is "a tail-byte read that works on the retry exports" "$(grep -c '"id":"d5"' "$F/findings-2026-10.jsonl")" "1"
# The one-byte probe is what bounds the read: the unbounded read runs again only
# right after a probe came back. A probe that keeps failing (FLEET_EXPORT_HEAD is
# the seam) means the reader is not called again: one EDEADLK is injected and
# would be followed by a good read if the reader were retried, yet nothing is
# written and the cursor stays.
echo '{"findings": [{"id": "d1", "at": 1792065600}, {"id": "d7", "at": 1792066200}]}' > "$W/findings.json"
cursor_before="$(cat "$W/state/export-cursor.json")"; lines_before="$(lines "$F/findings-2026-10.jsonl")"
FLEET_FAKE_READ_FAULT=1 FLEET_FAKE_READ_FAULT_ONLY=hashes FLEET_EXPORT_HEAD=/usr/bin/false export_run
is "a probe that keeps failing: exit 0, the kind skipped" "$RC" "0"
grep -q "skipped findings: .*findings-2026-10.jsonl" "$W/out" && ok "and the message names the path" || bad "and the message names the path (got: $(cat "$W/out"))"
is "the reader was not called again (the record is not written)" "$(grep -c '"id":"d7"' "$F/findings-2026-10.jsonl")" "0"
is "the cursor is unchanged" "$(cat "$W/state/export-cursor.json")" "$cursor_before"
is "and the month file too" "$(lines "$F/findings-2026-10.jsonl")" "$lines_before"
FLEET_FAKE_READ_FAULT=1 FLEET_FAKE_READ_FAULT_ONLY=hashes export_run
is "with a probe that works, the same single fault is retried and exported" "$(grep -c '"id":"d7"' "$F/findings-2026-10.jsonl")" "1"
# Any other OSError keeps today's behaviour: the kind FAILED.
echo '{"findings": [{"id": "d1", "at": 1792065600}, {"id": "d6", "at": 1792066300}]}' > "$W/findings.json"
rm -rf "$F/findings-2026-10.jsonl"; mkdir "$F/findings-2026-10.jsonl"
export_run
is "an OSError that is not EDEADLK still fails the kind" "$RC" "1"
rmdir "$F/findings-2026-10.jsonl"
unset FLEET_EXPORT_RETRY_DELAY

echo "---- JSON output ----"
printf '{"at": 1796040000, "tool": "agy"}\n' >> "$W/state/quota-history.jsonl"
python3 "$FLEET" export --json > "$W/out" 2>/dev/null
python3 - "$W/out" <<'EOF' && ok "--json prints one object with the counts" || bad "--json prints one object with the counts"
import json, sys
value = json.load(open(sys.argv[1]))
assert value["ok"] is True and value["written"]["quota-history"] == 1 and value["dir"].endswith("/fleet"), value
EOF

echo "---- the other package's command is not there ----"
rm -rf "$F" "$W/state/export-cursor.json"
printf '{"at": 1795161600, "tool": "claude"}\n' > "$W/state/quota-history.jsonl"
export FLEET_FAKE_FINDING_LIST="$W/absent.json" FLEET_FAKE_RUN_LIST="$W/absent.json"
export_run
is "a fixture that is not there is skipped, not an error" "$RC" "0"
grep -q "skipped findings" "$W/out" && ok "and named" || bad "and named"
is "the quota history is still exported" "$(lines "$F/quota-history-2026-11.jsonl")" "1"
# Until the finding and run commands are merged the real dispatcher answers
# "no such command"; once they are, this branch has no way to be reached.
unset FLEET_FAKE_FINDING_LIST FLEET_FAKE_RUN_LIST
if ! python3 "$FLEET" help | grep -q '^  finding '; then
  rm -rf "$F" "$W/state/export-cursor.json"
  export_run
  is "without the finding command installed: skipped, not an error" "$RC" "0"
  grep -q "skipped findings: fleet finding list is not installed" "$W/out" && ok "and says which command" || bad "and says which command"
fi
export FLEET_FAKE_FINDING_LIST="$W/absent.json" FLEET_FAKE_RUN_LIST="$W/absent.json"
rm -rf "$F" "$W/state/export-cursor.json"
printf '{"at": 1795161600, "tool": "claude"}\n' > "$W/state/quota-history.jsonl"
export_run

echo "---- single-flight ----"
rm -f "$W/state/export.lock"
sleep 60 & HOLDER=$!
ln -s "$HOLDER" "$W/state/export.lock"
printf '{"at": 1795161660, "tool": "claude"}\n' >> "$W/state/quota-history.jsonl"
export_run
is "a live lock: the run skips with 0" "$RC" "0"
grep -q "another export" "$W/err" && ok "and says who holds it" || bad "and says who holds it"
is "and wrote nothing" "$(lines "$F/quota-history-2026-11.jsonl")" "1"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
export_run
is "a dead owner's lock is reclaimed and the run goes ahead" "$(lines "$F/quota-history-2026-11.jsonl")" "2"
grep -q "reclaiming a stale lock" "$W/err" && ok "and says it reclaimed" || bad "and says it reclaimed"

echo "---- a torn last line is not glued to the next record (finding 4) ----"
# A run killed between two writes, or a Drive client that lost the tail of a
# file, leaves a month file whose last byte is not a newline. The next append
# used to continue that line, so two records became one line of invalid JSON
# and the later record was lost to every reader.
unset FLEET_FAKE_SPARE_LIST
export FLEET_FAKE_FINDING_LIST="$W/findings.json" FLEET_FAKE_RUN_LIST="$W/absent.json"
rm -rf "$F" "$W/state/export-cursor.json"; : > "$W/state/quota-history.jsonl"
echo '{"findings": [{"id": "t1", "at": 1792065600}]}' > "$W/findings.json"
export_run
printf '{"id":"torn","at":17920' >> "$F/findings-2026-10.jsonl"
echo '{"findings": [{"id": "t1", "at": 1792065600}, {"id": "t2", "at": 1792065700}]}' > "$W/findings.json"
export_run
is "the run after a torn line exits 0" "$RC" "0"
python3 - "$F/findings-2026-10.jsonl" <<'EOF' && ok "the new record is a whole line of its own" || bad "the new record is a whole line of its own"
import json, sys
good, bad = [], 0
for line in open(sys.argv[1]).read().split("\n"):
    if not line:
        continue
    try:
        good.append(json.loads(line)["id"])
    except ValueError:
        bad += 1
assert good == ["t1", "t2"], good
assert bad == 1, bad
EOF
is "and the file ends with a newline" "$(tail -c1 "$F/findings-2026-10.jsonl" | od -An -c | tr -d ' ')" '\n'
export_run
is "a second run adds nothing" "$(lines "$F/findings-2026-10.jsonl")" "3"

echo "---- a record that commits late is still exported (finding 8) ----"
# Run records carry the ledger's row id, which is assigned in commit order. The
# cursor used to be the newest record TIME exported, so a run that committed
# after its neighbours with an earlier time (two recorders waiting on the
# ledger lock) fell below it and was never written.
export FLEET_FAKE_FINDING_LIST="$W/absent.json" FLEET_FAKE_RUN_LIST="$W/runs.json"
rm -rf "$F" "$W/state/export-cursor.json"
cat > "$W/runs.json" <<'EOF'
{"runs": [{"id": 1, "at": 1795161600, "role": "think", "tool": "claude"},
          {"id": 2, "at": 1795161700, "role": "think", "tool": "claude"}]}
EOF
export_run
is "the first two runs are written" "$(lines "$F/runs-2026-11.jsonl")" "2"
cat > "$W/runs.json" <<'EOF'
{"runs": [{"id": 1, "at": 1795161600, "role": "think", "tool": "claude"},
          {"id": 2, "at": 1795161700, "role": "think", "tool": "claude"},
          {"id": 3, "at": 1795161650, "role": "implement", "tool": "codex"}]}
EOF
export_run
is "a run with a later id and an earlier time is written" "$(grep -c '"id":3' "$F/runs-2026-11.jsonl")" "1"
is "and nothing is written twice" "$(lines "$F/runs-2026-11.jsonl")" "3"
export_run
is "a run after that adds nothing" "$(lines "$F/runs-2026-11.jsonl")" "3"
python3 - "$W/state/export-cursor.json" <<'EOF' && ok "the cursor holds the newest row id" || bad "the cursor holds the newest row id"
import json, sys
assert json.load(open(sys.argv[1]))["runs"]["last_id"] == 3
EOF
# --max cuts by id, so what waits is always above what was written.
rm -rf "$F" "$W/state/export-cursor.json"
cat > "$W/runs.json" <<'EOF'
{"runs": [{"id": 12, "at": 1795161600}, {"id": 10, "at": 1795161900}, {"id": 11, "at": 1795161800}]}
EOF
export_run --max 2
is "--max writes the two lowest ids first" "$(grep -c '"id":10\|"id":11' "$F/runs-2026-11.jsonl")" "2"
export_run --max 2
is "and the one that waited is written next, once" "$(lines "$F/runs-2026-11.jsonl")" "3"

echo "---- queued spare-queue prompts are a fourth kind (finding 7) ----"
export FLEET_FAKE_FINDING_LIST="$W/absent.json" FLEET_FAKE_RUN_LIST="$W/absent.json" FLEET_FAKE_SPARE_LIST="$W/spare.json"
rm -rf "$F" "$W/state/export-cursor.json"
cat > "$W/spare.json" <<'EOF'
{"queue": [{"id": 4, "name": "tidy-docs", "repo": "/r", "status": "queued", "source": "user", "upkeep_id": null,
            "added_at": 1795161600, "started_at": null, "note": null, "prompt": "tidy the docs folder"}],
 "upkeep": [{"id": "repo-map", "enabled": true, "due": true, "cadence": "7d"}]}
EOF
export_run
is "exit 0" "$RC" "0"
is "the queued item is written to its month file" "$(grep -c 'tidy the docs folder' "$F/spare-queue-2026-11.jsonl")" "1"
is "the standing upkeep list (rendered by the flake) is not" "$(grep -c 'repo-map' "$F/spare-queue-2026-11.jsonl")" "0"
python3 "$FLEET" export --json > "$W/out" 2>/dev/null
python3 - "$W/out" <<'EOF' && ok "--json counts the fourth kind" || bad "--json counts the fourth kind"
import json, sys
value = json.load(open(sys.argv[1]))
assert value["written"]["spare-queue"] == 0 and "spare-queue" in value["written"], value
EOF
is "an unchanged queue writes nothing more" "$(lines "$F/spare-queue-2026-11.jsonl")" "1"
sed -i.bak 's/"status": "queued"/"status": "running"/' "$W/spare.json"; rm -f "$W/spare.json.bak"
export_run
is "an item that changed state is a new line, the old one stays" "$(lines "$F/spare-queue-2026-11.jsonl")" "2"
export_run
is "and is written once" "$(lines "$F/spare-queue-2026-11.jsonl")" "2"
# The real `fleet spare list --json` carries no prompt: the export joins it in
# from the ledger, read-only, so the prompt text is what survives an erase.
unset FLEET_FAKE_SPARE_LIST
rm -rf "$F" "$W/state/export-cursor.json"
python3 "$FLEET" spare add --repo "$W" --name keep-me --prompt "write the changelog for the release" >/dev/null 2>&1
export_run
is "without the seam the real command is read" "$RC" "0"
is "and the prompt text from the ledger is in the file" "$(grep -c 'write the changelog for the release' "$F/spare-queue-2026-11.jsonl" 2>/dev/null || true)" "1"
is "the queued item is still in the ledger after the export" "$(python3 "$FLEET" spare list --json | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["queue"]))')" "1"
rm -f "$W/state/ledger.db" "$W/state/ledger.db-wal" "$W/state/ledger.db-shm"
rm -rf "$F" "$W/state/export-cursor.json"
export_run
is "no ledger, no queue: nothing written and no ledger created" "$([ -e "$W/state/ledger.db" ] && echo made || echo none)" "none"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
