#!/usr/bin/env bash
# Offline contract for scripts/switch-drive-jobs.sh, the Drive-bound tail of
# a switch that runs after activation returns (2026-10-07). Every job script
# is a stub that logs its own arguments, process group and start/end times
# into a scratch HOME, so nothing touches a real Drive, hive or Messages.
#
# What it pins, and why each matters:
#   - jobs run in the activation's order whatever order they are queued in
#     (the hive tar must follow the hive, the sidecars the reconcile);
#   - an unqueued job never runs (the backfill's privacy gate lives in Nix,
#     and this script must not add a backfill the switch did not queue);
#   - --detach returns at once and the work happens in another process group;
#   - a failed or killed job is recorded and named by the NEXT --detach;
#   - a second run waits for the first instead of overlapping or skipping;
#   - the hive job waits for claude-hive's own lock (the launchd agent's run);
#   - --dry-run only previews: no lock, no log, no non-dry job.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SDJ="$W/scripts/switch-drive-jobs.sh"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
STUBS="$T/stubs"; mkdir -p "$STUBS"
for s in claude-hive filing-system resilience-backup messages-backup archive-conversation claude-sessions artifacts-reconcile html-sidecars; do
  # STUB_SLEEP_<name> / STUB_RC_<name>, dashes as underscores, steer a stub.
  v="$(printf '%s' "$s" | tr '-' '_')"
  cat >"$STUBS/$s.sh" <<STUB
#!/usr/bin/env bash
sl="\${STUB_SLEEP_$v:-0}"; rc="\${STUB_RC_$v:-0}"
printf '%s start %s pgid=%s args=[%s]\n' "$s" "\$(date +%s)" "\$(ps -o pgid= -p \$\$ | tr -d ' ')" "\$*" >>"\$STUB_CALLS"
sleep "\$sl"
printf '%s end %s\n' "$s" "\$(date +%s)" >>"\$STUB_CALLS"
exit "\$rc"
STUB
done

fresh() {
  rm -rf "${T:?}/home"; mkdir -p "$T/home"
  : >"$T/calls"
}
run() { HOME="$T/home" SDJ_SCRIPTS_DIR="$STUBS" STUB_CALLS="$T/calls" SDJ_POLL=1 bash "$SDJ" "$@"; }
starts() { awk '$2=="start"{print $1}' "$T/calls" | tr '\n' ' ' | sed 's/ $//'; }
# wait_done <secs>: until last-run holds a finished run's summary (it reads
# "running: ..." while a run is in flight)
wait_done() {
  local n=0 f="$T/home/.local/state/system-config/switch-drive-jobs/last-run"
  while { [ ! -s "$f" ] || grep -q ' running: ' "$f"; } && [ "$n" -lt "$1" ]; do
    sleep 1; n=$((n+1))
  done
}

echo "== 1. fixed order, whatever order the queue was built in =="
fresh
run --sidecars --artifacts --archive-backfill --messages --hive-backup --filing --hive \
    --drive-root "$T/My Drive" --filing-root "$T/i Cloud" --filing-root "$T/My Drive" >/dev/null 2>&1
is   "jobs ran in the activation's order" "$(starts)" \
     "claude-hive filing-system filing-system resilience-backup messages-backup claude-sessions archive-conversation claude-sessions artifacts-reconcile html-sidecars"
has  "filing ran once per root, spaces kept" "$(grep '^filing-system start' "$T/calls" | head -1)" "args=[--apply --quiet --root $T/i Cloud]"
has  "hive backup got --hive-only"        "$(cat "$T/calls")" "resilience-backup start"
has  "the backfill is budgeted"           "$(grep '^archive-conversation start' "$T/calls")" "args=[--backfill --budget 300]"
is   "sessions come back before the backfill, go out after it" "$(sed -n 's/^claude-sessions start.*args=/args=/p' "$T/calls" | tr '\n' ' ')" "args=[--restore --auto] args=[--pack] "
has  "the sidecars root keeps its space"  "$(grep '^html-sidecars start' "$T/calls")" "--root $T/My Drive]"
has  "last-run lists every job ok"        "$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")" "html-sidecars ok"

echo "== 2. an unqueued job never runs (the backfill gate is Nix's) =="
fresh
run --hive --artifacts >/dev/null 2>&1
is   "only the two queued jobs ran"       "$(starts)" "claude-hive artifacts-reconcile"

echo "== 3. --detach returns at once; the work happens elsewhere =="
fresh
t0="$(date +%s)"
out="$(STUB_SLEEP_claude_hive=3 run --detach --hive --messages 2>&1)"
dt=$(( $(date +%s) - t0 ))
if [ "$dt" -le 1 ]; then ok "returned in ${dt} s while the hive job sleeps 3 s"; else bad "returned in ${dt} s"; fi
has  "it says what continues"             "$out" "continuing in the background"
is   "... unindented, so it is shown"     "$(printf '%s' "$out" | cut -c1-18)" "switch-drive-jobs:"
has  "... and names the jobs"             "$out" "claude-hive messages-backup"
wait_done 20
is   "both jobs ran after it returned"    "$(starts)" "claude-hive messages-backup"
mypg="$(ps -o pgid= -p $$ | tr -d ' ')"
jobpg="$(sed -n 's/^claude-hive start [0-9]* pgid=\([0-9]*\).*/\1/p' "$T/calls")"
if [ -n "$jobpg" ] && [ "$jobpg" != "$mypg" ]; then ok "the job ran outside the caller's process group"; else bad "job pgid '$jobpg' vs caller '$mypg'"; fi
has  "the run is in its log"              "$(cat "$T/home/.cache/system-config/switch-drive-jobs.log")" "<-- messages-backup ok"

echo "== 4. a failure is recorded and named by the next switch =="
fresh
STUB_RC_artifacts_reconcile=3 run --artifacts --sidecars --drive-root "$T/D" >/dev/null 2>&1
lr="$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")"
has  "last-run names the failure"         "$lr" "artifacts-reconcile FAILED (exit 3)"
has  "... and the job after it still ran" "$lr" "html-sidecars ok"
out="$(run --detach 2>&1)"
has  "the next --detach says so"          "$out" "previous background Drive run needs a look"
is   "... on a line nix-switch shows (WARNING: first)" "$(printf '%s' "$out" | head -1 | cut -c1-8)" "WARNING:"
hasnt "an empty queue starts nothing"     "$out" "continuing in the background"

echo "== 5. a job past its bound is killed and reported =="
fresh
STUB_SLEEP_messages_backup=6 SDJ_BOUND=1 run --messages >/dev/null 2>&1
has  "the bound fired, reported as FAILED" "$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")" "messages-backup FAILED (still running after 1 s, killed)"
hasnt "the job never reached its end"     "$(cat "$T/calls")" "messages-backup end"

echo "== 6. a second run waits for the first instead of overlapping =="
fresh
STUB_SLEEP_claude_hive=3 run --detach --hive >/dev/null 2>&1
sleep 1
run --detach --artifacts >/dev/null 2>&1
n=0; while [ "$(grep -c ' end ' "$T/calls")" -lt 2 ] && [ "$n" -lt 20 ]; do sleep 1; n=$((n+1)); done
is   "both ran, the first one first"      "$(starts)" "claude-hive artifacts-reconcile"
h_end="$(sed -n 's/^claude-hive end \([0-9]*\)/\1/p' "$T/calls")"
a_start="$(sed -n 's/^artifacts-reconcile start \([0-9]*\).*/\1/p' "$T/calls")"
if [ -n "$h_end" ] && [ -n "$a_start" ] && [ "$a_start" -ge "$h_end" ]; then ok "the second started after the first ended"; else bad "overlap: hive end '$h_end', artifacts start '$a_start'"; fi
has  "it said it waited"                  "$(cat "$T/home/.cache/system-config/switch-drive-jobs.log")" "waiting for it"

echo "== 7. the hive job waits for claude-hive's own lock (the agent's run) =="
fresh
mkdir -p "$T/home/.cache/system-config"
sleep 3 & holder=$!
ln -s "$holder" "$T/home/.cache/system-config/claude-hive.lock"
run --hive >/dev/null 2>&1 &
runner=$!
wait "$holder"; freed="$(date +%s)"
rm -f "$T/home/.cache/system-config/claude-hive.lock"
wait "$runner"
h_start="$(sed -n 's/^claude-hive start \([0-9]*\).*/\1/p' "$T/calls")"
if [ -n "$h_start" ] && [ "$h_start" -ge "$((freed - 1))" ]; then ok "claude-hive started only once the agent's lock was free"; else bad "started at '$h_start', lock freed at $freed"; fi

echo "== 8. --dry-run previews only =="
fresh
out="$(run --dry-run --detach --hive --filing --filing-root "$T/D" --hive-backup --archive-backfill --sidecars --drive-root "$T/D" 2>&1)"
is   "only the dry modes were invoked"    "$(starts)" "claude-hive filing-system archive-conversation html-sidecars"
hasnt "filing got no --apply"             "$(grep '^filing-system start' "$T/calls")" "--apply"
has  "hive got --dry-run"                 "$(grep '^claude-hive start' "$T/calls")" "args=[--dry-run]"
has  "backfill got --dry-run"             "$(grep '^archive-conversation start' "$T/calls")" "args=[--backfill --dry-run]"
hasnt "sidecars got no --apply"           "$(grep '^html-sidecars start' "$T/calls")" "--apply"
has  "the tar is only named"              "$out" "would run (background): resilience-backup --hive-only"
if [ ! -e "$T/home/.cache/system-config/switch-drive-jobs.log" ] && [ ! -e "$T/home/.cache/system-config/switch-drive-jobs.lock" ]; then
  ok "no log and no lock were written"; else bad "a dry run wrote state"; fi

echo "== 10. while running, last-run says so; a killed runner says it was killed =="
fresh
# Started directly, not through run(): $! must be the runner itself.
HOME="$T/home" SDJ_SCRIPTS_DIR="$STUBS" STUB_CALLS="$T/calls" SDJ_POLL=1 STUB_SLEEP_messages_backup=20 \
  bash "$SDJ" --messages >/dev/null 2>&1 &
runner=$!
n=0; while ! grep -q '^messages-backup start' "$T/calls" 2>/dev/null && [ "$n" -lt 10 ]; do sleep 1; n=$((n+1)); done
has  "mid-run, last-run reads running ... FAILED if this persists" \
     "$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")" "running: messages-backup FAILED if this persists"
jobpg="$(sed -n 's/^messages-backup start [0-9]* pgid=\([0-9]*\).*/\1/p' "$T/calls")"
kill -TERM "$runner"; wait "$runner" 2>/dev/null
sleep 2
has  "after SIGTERM, last-run names the interruption" \
     "$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")" "interrupted by SIGTERM during messages-backup FAILED"
if [ -n "$jobpg" ] && ! /bin/ps -o pid= -g "$jobpg" 2>/dev/null | grep -q '[0-9]'; then
  ok "the job's process group went down with the runner"
else
  bad "the job's process group ($jobpg) outlived the runner"
fi
if [ ! -L "$T/home/.cache/system-config/switch-drive-jobs.lock" ]; then ok "the lock was released"; else bad "the lock was left behind"; fi

echo "== 11. fleet-durable: fleet export, then fleet doctor, after the hive tar =="
# The job runs ~/.local/bin/fleet (the wrapper home-manager links), so the stub
# lives in the scratch HOME. STUB_RC_fleet_export / _doctor steer its two calls.
fleet_stub() {
  mkdir -p "$T/home/.local/bin"
  cat >"$T/home/.local/bin/fleet" <<'STUB'
#!/usr/bin/env bash
rc="STUB_RC_fleet_$1"
printf 'fleet start %s pgid= args=[%s]\n' "$(date +%s)" "$*" >>"$STUB_CALLS"
exit "${!rc:-0}"
STUB
  chmod +x "$T/home/.local/bin/fleet"
}
fresh; fleet_stub
run --messages --fleet-durable --hive-backup >/dev/null 2>&1
is   "it runs after the hive tar and before Messages"  "$(starts)" "resilience-backup fleet fleet messages-backup"
is   "export first, then doctor"          "$(grep '^fleet start' "$T/calls" | sed 's/.*args=\[\(.*\)\]/\1/' | tr '\n' ' ')" "export doctor "
has  "last-run lists it ok"               "$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")" "fleet-durable ok"
fresh; fleet_stub
STUB_RC_fleet_doctor=1 run --fleet-durable >/dev/null 2>&1
lr="$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")"
has  "a doctor that finds gaps is not a failed job (pending names the gaps)" "$lr" "fleet-durable ok"
has  "but the log says so"                "$(cat "$T/home/.cache/system-config/switch-drive-jobs.log")" "fleet doctor found gaps (exit 1)"
fresh; fleet_stub
STUB_RC_fleet_export=1 run --fleet-durable >/dev/null 2>&1
has  "a failed export fails the job"      "$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")" "fleet-durable FAILED (exit 1)"
is   "... and the doctor still ran"       "$(starts)" "fleet fleet"
fresh; fleet_stub
STUB_RC_fleet_export=3 run --fleet-durable >/dev/null 2>&1
has  "exit 3 (the hive cannot be listed here) is quiet, not a failure" "$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")" "fleet-durable ok"
fresh
run --fleet-durable >/dev/null 2>&1
has  "no fleet installed fails the job, naming it" "$(cat "$T/home/.local/state/system-config/switch-drive-jobs/last-run")" "fleet-durable FAILED (exit 1)"
fresh; fleet_stub
out="$(run --dry-run --detach --fleet-durable 2>&1)"
has  "a dry run only names it"            "$out" "would run (background): fleet export; fleet doctor"
is   "... and runs nothing"               "$(starts)" ""

echo "== 9. an unknown argument is refused =="
rc="$(run --bogus >/dev/null 2>&1; echo $?)"
is   "exit 2"                              "$rc" "2"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
