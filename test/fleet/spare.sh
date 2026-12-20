#!/usr/bin/env bash
#
# The spare queue and the upkeep list, against a scratch world. `claude-task`
# is a stub that records its arguments; the quota order and the heavy slots
# come through the FLEET_FAKE_QUOTA_ORDER and FLEET_FAKE_SLOT seams.
# Offline: nothing is dispatched and nothing touches the owner's state.
#
#   bash test/fleet/spare.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="" FLEET_NOW=1000000
mkdir -p "$W/bin" "$W/config" "$W/repo"
export FLEET_FAKE_QUOTA_ORDER="$W/order.json" FLEET_FAKE_SLOT="$W/slot.json"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3' in: $2)" ;; *) ok "$1" ;; esac; }
fleet() { python3 "$FLEET" "$@"; }

# claude-task: one line per call, the arguments joined; fails when asked to.
cat > "$W/bin/claude-task" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$W/tasks.log"
[ -e "$W/task.fail" ] && { echo "claude-task: no such repo" >&2; exit 1; }
[ -e "$W/task.help" ] && { echo "Usage: claude-task [-r repo] [-n name]"; exit 0; }
[ -e "$W/task.sleep" ] && sleep "$(cat "$W/task.sleep")"
echo "dispatched \"session\" in somewhere"
STUB
chmod +x "$W/bin/claude-task"
export W PATH="$W/bin:$PATH"

order() {   # order <state> [tool]: one account in that state
  printf '{"role":"implement","delegated":true,"family":null,"accounts":[{"tool":"%s","account":"personal","state":"%s"}]}\n' "${2:-claude}" "$1" > "$FLEET_FAKE_QUOTA_ORDER"
}
slots() { printf '{"free": %s}\n' "$1" > "$FLEET_FAKE_SLOT"; }
free()  { jq -r '.free' "$FLEET_FAKE_SLOT"; }
tasks() { cat "$W/tasks.log" 2>/dev/null; }
count() { fleet spare list --all --json | jq -r --arg s "$1" '[.queue[] | select(.status == $s)] | length'; }
# An empty upkeep list unless a case writes one: the checkout's own list is the
# fallback of an unrendered config, and a case about the queue must not start it.
fresh() { rm -rf "$W/state" "$W/tasks.log" "$W/task.fail" "$W/task.help" "$W/task.sleep" "$W/config/policy.json"; printf '{"entries": []}\n' > "$W/config/upkeep.json"; slots 2; order catch-up; }

# ---- add and list ------------------------------------------------------------
fresh
out="$(fleet spare add --repo "$W/repo" --name first --prompt "fix the flaky test" --json)"
is "add queues and answers with the id" "$(printf '%s' "$out" | jq -r '.id,.status' | tr '\n' ' ')" "1 queued "
printf 'the task\nover two lines\n' > "$W/prompt.txt"
fleet spare add --repo "$W/repo" --name second --prompt-file "$W/prompt.txt" --model sonnet --effort low >/dev/null
printf 'from stdin' | fleet spare add --repo "$W/repo" --prompt-file - >/dev/null
list="$(fleet spare list --json)"
is "list shows the three queued items in order" "$(printf '%s' "$list" | jq -r '[.queue[].name] | join(",")')" "first,second,from-stdin"
is "a name is a slug of the prompt when none is given" "$(printf '%s' "$list" | jq -r '.queue[2].name')" "from-stdin"
fleet spare add --repo "$W/repo" --prompt "   " >/dev/null 2>&1; is "an empty task is refused" "$?" "2"
fleet spare add --prompt x >/dev/null 2>&1; is "add needs a repo" "$?" "2"
fleet spare sideways >/dev/null 2>&1; is "an unknown subcommand is a usage error" "$?" "2"
has "list prints a human view too" "$(fleet spare list)" "first"

# ---- gating on state ---------------------------------------------------------
fresh; fleet spare add --repo "$W/repo" --name a --prompt "task a" >/dev/null
printf '{"accounts":[]}\n' > "$FLEET_FAKE_QUOTA_ORDER"
out="$(fleet spare run --json)"
is "no account listed: nothing starts" "$(tasks)" ""
has "and it says why" "$(printf '%s' "$out" | jq -r .stopped)" "no Claude account is in drain or catch-up"
order on-pace; fleet spare run >/dev/null; is "on-pace is not spare" "$(tasks)" ""
order ahead; fleet spare run >/dev/null; is "ahead is not spare" "$(tasks)" ""
order drain codex; fleet spare run >/dev/null; is "spare allowance on a tool claude-task cannot start is not spent" "$(tasks)" ""
rm -f "$FLEET_FAKE_QUOTA_ORDER"
out="$(fleet spare run --json)"
is "an order that cannot be read starts nothing" "$(tasks)" ""
has "and says so" "$(printf '%s' "$out" | jq -r .stopped)" "could not be read"
order catch-up
fleet spare run >/dev/null
has "catch-up starts the item through claude-task with its repo, name, mode and task" "$(tasks)" "-r $W/repo -n a -p auto -- task a"
is "the item is running" "$(count running)" "1"
is "the slot taken for the start was given back" "$(free)" "2"
fresh; fleet spare add --repo "$W/repo" --name a --prompt "task a" >/dev/null; order drain
fleet spare run >/dev/null
has "drain starts it too" "$(tasks)" "-n a"

# ---- gating on slots ---------------------------------------------------------
fresh; fleet spare add --repo "$W/repo" --name a --prompt "task a" >/dev/null; slots 0
out="$(fleet spare run --json)"
is "no free slot: nothing starts" "$(tasks)" ""
has "and it says so" "$(printf '%s' "$out" | jq -r .stopped)" "no free heavy slot"
is "the item is still queued" "$(count queued)" "1"
fresh
for n in a b c; do fleet spare add --repo "$W/repo" --name $n --prompt "task $n" >/dev/null; done
slots 1
fleet spare run >/dev/null
is "items start one at a time, oldest first, each taking the one free slot and giving it back" "$(tasks | cut -d' ' -f4 | tr '\n' ' ')" "a b "
is "the slot is free again afterwards" "$(free)" "1"
fresh
for n in a b c; do fleet spare add --repo "$W/repo" --name $n --prompt "task $n" >/dev/null; done
slots 5
out="$(fleet spare run --json)"
is "slots free but the policy's heavy_slots (2) cap the running sessions" "$(tasks | wc -l | tr -d ' ')" "2"
has "and it says so" "$(printf '%s' "$out" | jq -r .stopped)" "heavy slots are taken (2 of 2"
printf '{"heavy_slots": 1}\n' > "$W/config/policy.json"
fresh2() { rm -rf "$W/state" "$W/tasks.log"; slots 5; order catch-up; for n in a b; do fleet spare add --repo "$W/repo" --name $n --prompt "task $n" >/dev/null; done; }
fresh2; fleet spare run >/dev/null
is "a policy of one heavy slot starts one" "$(tasks | wc -l | tr -d ' ')" "1"
fleet spare run >/dev/null
is "and a second run while it is running starts no other" "$(tasks | wc -l | tr -d ' ')" "1"
FLEET_NOW=$((1000000 + 4 * 3600)) fleet spare run >/dev/null
is "once its lease (3 hours) has ended the next one starts" "$(tasks | wc -l | tr -d ' ')" "2"
is "and the first is done" "$(count "done")" "1"
rm -f "$W/config/policy.json"

# ---- pause, failure ----------------------------------------------------------
fresh; fleet spare add --repo "$W/repo" --name a --prompt "task a" >/dev/null
fleet pause >/dev/null
out="$(fleet spare run --json)"
is "paused: nothing starts" "$(tasks)" ""
has "and says so" "$(printf '%s' "$out" | jq -r .stopped)" "paused"
fleet pause --off >/dev/null
: > "$W/task.fail"
out="$(fleet spare run --json)"
is "a failing claude-task marks the item failed" "$(count failed)" "1"
is "and gives the slot back" "$(free)" "2"
has "and stops the run" "$(printf '%s' "$out" | jq -r .stopped)" "claude-task failed"
rm -f "$W/task.fail"

# ---- one run at a time, and what "started" means ------------------------------
# A manual `fleet spare run` during the launchd run used to read the same queued
# row and dispatch it twice: the row only left `queued` after claude-task had
# returned, which takes seconds.
fresh; fleet spare add --repo "$W/repo" --name a --prompt "task a" >/dev/null
printf '3\n' > "$W/task.sleep"
fleet spare run >/dev/null &
first=$!
for _ in $(seq 1 100); do [ -s "$W/tasks.log" ] && break; sleep 0.1; done
is "while a start is in flight its item is 'starting'" "$(count starting)" "1"
out="$(fleet spare run --json)"
has "a second run at the same time stops at the lock" "$(printf '%s' "$out" | jq -r .stopped)" "another"
wait "$first"
is "the row was dispatched once" "$(tasks | wc -l | tr -d ' ')" "1"
is "...and is running when the start returned" "$(count running)" "1"
fresh; fleet spare add --repo "$W/repo" --name a --prompt "task a" >/dev/null
python3 - "$W/state/ledger.db" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.execute("UPDATE spare_queue SET status = 'starting', started_at = 999999 WHERE id = 1"); c.commit()
PY
slots 1
fleet spare run >/dev/null
is "a run that died while starting: the next run does not dispatch its item again" "$(tasks)" ""
is "...it marks it failed and says why" "$(fleet spare list --all --json | jq -r '.queue[0].status + " " + .queue[0].note')" 'failed interrupted while starting; look in `claude agents` before filing it again'
fresh; fleet spare add --repo "$W/repo" --name a --prompt="-fix the flaky test" >/dev/null
fleet spare run >/dev/null
is "the prompt follows --, so a leading dash is not an option" "$(tasks | grep -c -- ' -- -fix the flaky test')" "1"
fresh; fleet spare add --repo "$W/repo" --name a --prompt "task a" >/dev/null; : > "$W/task.help"
out="$(fleet spare run --json)"
is "claude-task exiting 0 without dispatching is a failure" "$(count failed)/$(count running)" "1/0"
has "...and the run says so" "$(printf '%s' "$out" | jq -r .stopped)" "dispatched nothing"
rm -f "$W/task.help"

# ---- unattended work never starts on a login nobody chose --------------------
# The real claude-task, not the stub: the stub cannot tell whether the real one
# fails open. The launchd job has no CLAUDE_CONFIG_DIR, so a session started
# when claude-task's own route times out or fails runs on the extended login
# whatever its state. Here `fleet` and `claude` on PATH are stubs that record
# what they were asked; only claude-task is the shipped script.
mv "$W/bin/claude-task" "$W/claude-task.stub"
# A pause that lands after the spare run's own check and before claude-task's:
# claude-task reads fleet's pause flag itself (2026-12-05), so with
# $W/fleet.paused it is given a state directory that holds the flag.
mkdir -p "$W/paused-state" && : > "$W/paused-state/paused"
printf '#!/bin/sh\n[ -e "$W/fleet.paused" ] && export FLEET_STATE_DIR="$W/paused-state"\nexec bash "%s/scripts/claude-task.sh" "$@"\n' "$REPO" > "$W/bin/claude-task"; chmod +x "$W/bin/claude-task"
mkdir -p "$W/home" && git init -q "$W/repo" 2>/dev/null
cat > "$W/bin/claude" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$W/claude.calls"
echo "started background session abc123def456"
STUB
cat > "$W/bin/fleet" <<'STUB'
#!/bin/bash
case "$1" in
  pause) [ -e "$W/fleet.paused" ] && exit 0; exit 1 ;;
  route)
    case "$(cat "$W/route.mode" 2>/dev/null)" in
      slow) exec sleep 6 ;;
      fail) exit 1 ;;
      hold) echo '{"tool":null,"hold_until":4102444800,"reason":"both logins past 80%"}'; exit 3 ;;
      ok)   echo '{"tool":"claude","account":"personal","model":"sonnet","effort":"low","mcp":[],"state":"catch-up","reason":"r","fallbacks":[]}'; exit 0 ;;
    esac ;;
esac
exit 0
STUB
chmod +x "$W/bin/claude" "$W/bin/fleet"
real_run() {   # real_run <route mode> [paused]: one queued item, the real claude-task, a bound of one second
  fresh; fleet spare add --repo "$W/repo" --name a --prompt "task a" >/dev/null
  rm -f "$W/claude.calls" "$W/fleet.paused"; printf '%s\n' "$1" > "$W/route.mode"
  [ "${2:-}" = paused ] && : > "$W/fleet.paused"
  out="$(HOME="$W/home" CLAUDE_TCC_ROOT="$W/no-such-claude-root" SC_FLEET_BOUND=1 fleet spare run --json)"
}
claude_calls() { cat "$W/claude.calls" 2>/dev/null; }
real_run slow
is "the real route times out: no session is started" "$(claude_calls)" ""
is "...and the item is back in the queue, not failed" "$(count queued)/$(count failed)" "1/0"
has "...and the run says claude-task did not route it" "$(printf '%s' "$out" | jq -r .stopped)" "claude-task"
real_run fail
is "the real route fails (status 1): no session is started" "$(claude_calls)" ""
is "...and the item is still queued" "$(count queued)" "1"
real_run hold
is "the router holds every login (status 3): no session is started" "$(claude_calls)" ""
is "...and the item is still queued" "$(count queued)" "1"
real_run ok paused
is "fleet paused or not answering at claude-task: no session is started" "$(claude_calls)" ""
is "...and the item is still queued" "$(count queued)" "1"
real_run ok
is "the router answers: the session starts, so the stubs prove the path works" "$(claude_calls | grep -c -- '--bg')" "1"
is "...and the item is running" "$(count running)" "1"
fresh; fleet spare add --repo "$W/repo" --name a --prompt="-fix the thing" >/dev/null
rm -f "$W/claude.calls"; printf 'ok\n' > "$W/route.mode"
HOME="$W/home" CLAUDE_TCC_ROOT="$W/no-such-claude-root" SC_FLEET_BOUND=1 fleet spare run >/dev/null
is "the real claude-task takes a prompt that starts with a dash as the task" "$(claude_calls | grep -c -- 'fix the thing')/$(count running)" "1/1"
mv "$W/claude-task.stub" "$W/bin/claude-task"
rm -f "$W/bin/claude" "$W/bin/fleet"

# ---- the standing upkeep list -----------------------------------------------
fresh
cat > "$W/config/upkeep.json" <<'JSON'
{"entries": [
  {"id": "weekly-map", "enabled": true, "cadence": "weekly", "repo": "/tmp/upkeep-repo", "prompt": "refresh the map"},
  {"id": "off-one", "enabled": false, "cadence": "daily", "prompt": "never runs"},
  {"id": "hourly", "enabled": true, "cadence": "6h", "prompt": "check the thing"},
  {"id": "broken", "enabled": true, "cadence": "sometimes", "prompt": "bad cadence"}
]}
JSON
printf "SC_SYSTEM_REPO='%s'\n" "$W/repo" > "$W/paths.env"   # an entry with no repo runs in the declared checkout
fleet spare run --dry-run >/dev/null
is "a dry run queues nothing" "$(count queued)" "0"
fleet spare run >/dev/null
has "an empty queue takes the first due entry of the list" "$(tasks)" "-n upkeep-weekly-map"
has "in the repo the entry names" "$(tasks)" "-r /tmp/upkeep-repo"
has "with its prompt" "$(tasks)" "refresh the map"
hasnt "a disabled entry never runs" "$(tasks)" "never runs"
hasnt "an entry with a cadence nobody can read never runs" "$(tasks)" "bad cadence"
is "the entry is not queued again while its item is running" "$(tasks | grep -c weekly-map)" "1"
has "the second due entry follows, one at a time" "$(tasks)" "check the thing"
is "both are running" "$(count running)" "2"
list="$(fleet spare list --json)"
is "list says which entries are waiting on their cadence" "$(printf '%s' "$list" | jq -r '[.upkeep[] | select(.id == "weekly-map") | .due] | .[0]')" "false"
is "and which are off" "$(printf '%s' "$list" | jq -r '[.upkeep[] | select(.id == "off-one") | .enabled] | .[0]')" "false"
rm -f "$W/tasks.log"
FLEET_NOW=$((1000000 + 7 * 3600)) fleet spare run >/dev/null   # both leases ended; hourly (6h) is due again, weekly is not
has "after its cadence an entry runs again" "$(tasks)" "check the thing"
hasnt "and one still inside its cadence does not" "$(tasks)" "refresh the map"
# no checkout is guessed for an entry that names no repo: with none declared it waits
fresh
printf '{"entries": [{"id": "norepo", "enabled": true, "cadence": "6h", "prompt": "no repo named"}]}\n' > "$W/config/upkeep.json"
rm -f "$W/paths.env"
fleet spare run >/dev/null
is "an upkeep entry with no repo and no declared checkout is not queued" "$(count queued)$(count running)" "00"
printf "SC_SYSTEM_REPO='%s'\n" "$W/repo" > "$W/paths.env"
fleet spare run >/dev/null
has "an upkeep entry with no repo runs in the declared checkout" "$(tasks)" "-r $W/repo -n upkeep-norepo"
rm -f "$W/paths.env"
# a person's task goes before standing work
fresh; cp "$W/config/upkeep.json" "$W/config/upkeep.json.keep" 2>/dev/null
cat > "$W/config/upkeep.json" <<'JSON'
{"entries": [{"id": "weekly-map", "enabled": true, "cadence": "weekly", "prompt": "refresh the map"}]}
JSON
slots 5; printf '{"heavy_slots": 1}\n' > "$W/config/policy.json"
fleet spare add --repo "$W/repo" --name mine --prompt "my task" >/dev/null
fleet spare run >/dev/null
has "a queued task goes before the upkeep list" "$(tasks)" "-n mine"
hasnt "and the upkeep waits for an empty queue" "$(tasks)" "refresh the map"

# ---- the list that ships -----------------------------------------------------
J="$REPO/fleet-upkeep.json"
is "the shipped upkeep list is JSON with five entries" "$(jq '.entries | length' "$J")" "5"
is "two are enabled" "$(jq '[.entries[] | select(.enabled)] | length' "$J")" "2"
is "the enabled two are the repo map and the memory proposals" "$(jq -r '[.entries[] | select(.enabled) | .id] | join(",")' "$J")" "repo-map,memory-proposals"
is "the three disabled ones are the second review, the test gaps and the model scoring" "$(jq -r '[.entries[] | select(.enabled | not) | .id] | join(",")' "$J")" "second-review,test-gaps,model-scoring"
is "every entry has an id, a prompt and a cadence the queue can read" "$(jq -r '[.entries[] | select(.id and .prompt and (.cadence | test("^(daily|weekly|[0-9]+[hd])$")))] | length' "$J")" "5"
is "ids are unique" "$(jq -r '[.entries[].id] | unique | length' "$J")" "5"
is "every prompt says the run is unattended and uses worktrees and draft pull requests only" "$(jq -r '[.entries[] | select(.prompt | test("unattended") and test("worktree") and test("draft pull request") and test("never push to a default branch"))] | length' "$J")" "5"
is "the read-only entries say they change no file" "$(jq -r '[.entries[] | select(.enabled) | select(.prompt | test("change no file in any repository"))] | length' "$J")" "2"
has "the memory entry deletes nothing" "$(jq -r '.entries[] | select(.id == "memory-proposals") | .prompt' "$J")" "delete nothing"
is "no model is named in the list" "$(grep -ciE 'claude-[a-z0-9]|gpt-|gemini|opus|sonnet|haiku' "$J")" "0"
is "the repo's own copy is what an unrendered config falls back to" "$(rm -f "$W/config/upkeep.json"; fleet spare list --json | jq -r '.upkeep | length')" "5"
is "no em dashes or emoji (nothing outside ASCII)" "$(python3 -c 'import sys; print(sum(1 for p in sys.argv[1:] for c in open(p, encoding="utf-8").read() if ord(c) > 127))' "$J" "$REPO/scripts/lib/fleetlib/cmd_spare.py" "$REPO/scripts/lib/fleet-role-prompts"/*.md)" "0"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
