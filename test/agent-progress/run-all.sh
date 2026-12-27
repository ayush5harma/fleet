#!/usr/bin/env bash
# scripts/lib/agent-progress.py and its three front ends (claude-statusline,
# agy-statusline, agent-board), driven with synthetic JSONL in the shapes the
# tools really write -- Claude Code 2.1.283 transcripts and subagent
# .meta.json files, Codex 0.157.1 rollouts, agy 1.2.11's task.md -- all
# measured on this Mac on 2026-09-27 (see the module docstring).
#
# Offline and side-effect-free: HOME, CODEX_HOME, the progress cache and the
# process list all point into a mktemp world, so no real session, transcript
# or agent CLI is touched, and nothing is launched.
#
#   bash test/agent-progress/run-all.sh
set -u
# The suite imports scripts/lib/agent-progress.py (importlib in the checks
# below, and the front ends do the same); without this each run left an
# untracked scripts/lib/__pycache__/ in the checkout (2026-10-07). Exported so
# every child python3 inherits it.
export PYTHONDONTWRITEBYTECODE=1
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AP="$W/scripts/lib/agent-progress.py"
FX="$W/test/agent-progress/fixtures"
# fxcp <fixture> <dest>: copy a JSONL fixture with its ISO timestamps shifted
# so the newest is two minutes before now. The reader treats an Agent call
# older than 6 h as finished, so fixed 2026-09-27T01:00Z stamps made three
# checks fail once the suite ran after 07:00Z the same day.
fxcp() {
  python3 - "$1" "$2" <<'PY'
import re, sys, datetime as dt
src, dst = sys.argv[1], sys.argv[2]
t = open(src, encoding="utf-8").read()
pat = re.compile(r'"timestamp":\s*"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?)Z"')
stamps = [dt.datetime.fromisoformat(m) for m in pat.findall(t)]
if stamps:
    delta = dt.datetime.utcnow() - dt.timedelta(minutes=2) - max(stamps)
    def sub(m):
        v = dt.datetime.fromisoformat(m.group(1)) + delta
        return '"timestamp":"%s.%03dZ"' % (v.strftime("%Y-%m-%dT%H:%M:%S"), v.microsecond // 1000)
    t = pat.sub(sub, t)
open(dst, "w", encoding="utf-8").write(t)
PY
}
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' present in: $2)" ;; *) ok "$1" ;; esac; }
ms() { perl -MTime::HiRes=time -e 'printf "%.0f", time*1000'; }

export HOME="$T/home" AGENT_PROGRESS_CACHE="$T/cache" NO_COLOR=1
unset CLAUDE_CONFIG_DIR CODEX_HOME CLAUDE_CODE_SUBAGENT_MODEL AGENT_PROGRESS_NOW
mkdir -p "$HOME"
ap() { python3 "$AP" "$@"; }

echo "================ bars, models, durations ================"
out=$(python3 - "$AP" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ap", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print("|".join([m.bar(4, 6), m.bar(0, 3), m.bar(20, 20), m.bar(3, 40), m.bar(1, 1)]))
print("|".join(m.pretty_model(x) for x in ["claude-opus-5-5", "claude-sonnet-5", "claude-fable-5-1[1m]",
      "claude-haiku-4-5-20251001", "claude-sonnet-4-20250514", "sonnet", "gpt-6-astra", ""]))
print("|".join([m.dur(42), m.dur(252), m.dur(7300), m.ktok(12345), m.ktok(2500000)]))
PY
)
bars=$(printf '%s\n' "$out" | sed -n 1p)
is "bar cells follow the plan size, capped at 10" "$bars" "▓▓▓▓░░|░░░|▓▓▓▓▓▓▓▓▓▓|░░░░░░░░░░|▓"
is "model ids read as names" "$(printf '%s\n' "$out" | sed -n 2p)" "Opus 5.5|Sonnet 5|Fable 5.1|Haiku 4.5|Sonnet 4|Sonnet|gpt-6-astra|"
is "durations and token counts" "$(printf '%s\n' "$out" | sed -n 3p)" "42s|4m12s|2h01m|12k|2.5M"

echo
echo "================ Claude: TodoWrite plan and subagents ================"
PROJ="$HOME/.claude/projects/-work-repo"; mkdir -p "$PROJ"
TP="$PROJ/s-todo.jsonl"; fxcp "$FX/claude-todo.jsonl" "$TP"
SUB="$PROJ/s-todo/subagents"; mkdir -p "$SUB"
# a111: running Explore on Sonnet with its own plan; a333: its child;
# a222: finished (ends on end_turn); a444: silent for an hour (stale).
printf '%s\n' '{"agentType":"Explore","description":"find osascript callers","toolUseId":"toolu_A1","spawnDepth":1,"model":"sonnet"}' > "$SUB/agent-a111.meta.json"
cat > "$SUB/agent-a111.jsonl" <<'J'
{"type":"user","message":{"role":"user","content":"Find every osascript caller"},"timestamp":"2026-09-27T01:06:02.000Z"}
{"type":"assistant","message":{"model":"claude-sonnet-5","role":"assistant","content":[{"type":"tool_use","id":"toolu_S1","name":"TodoWrite","input":{"todos":[{"content":"grep scripts","status":"completed","activeForm":"Grepping scripts"},{"content":"list callers","status":"in_progress","activeForm":"Listing callers"},{"content":"report","status":"pending","activeForm":"Reporting"}]}}],"stop_reason":"tool_use","usage":{"input_tokens":1,"output_tokens":1}},"timestamp":"2026-09-27T01:06:30.000Z"}
{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_S1","type":"tool_result","content":"ok"}]},"timestamp":"2026-09-27T01:06:31.000Z"}
J
printf '%s\n' '{"agentType":"Explore","description":"sub-probe","toolUseId":"toolu_N1","parentAgentId":"a111","spawnDepth":2,"model":"haiku"}' > "$SUB/agent-a333.meta.json"
printf '%s\n' '{"type":"assistant","message":{"model":"claude-haiku-4-5","role":"assistant","content":[{"type":"tool_use","id":"toolu_X","name":"Read","input":{}}],"stop_reason":"tool_use"}}' > "$SUB/agent-a333.jsonl"
printf '%s\n' '{"agentType":"reviewer","description":"review the diff","toolUseId":"toolu_A2","spawnDepth":1,"model":"opus"}' > "$SUB/agent-a222.meta.json"
printf '%s\n' '{"type":"assistant","message":{"model":"claude-opus-5-5","role":"assistant","content":[{"type":"text","text":"LGTM"}],"stop_reason":"end_turn"}}' > "$SUB/agent-a222.jsonl"
printf '%s\n' '{"agentType":"Plan","description":"old stale one","toolUseId":"toolu_OLD","spawnDepth":1}' > "$SUB/agent-a444.meta.json"
printf '%s\n' '{"type":"assistant","message":{"model":"claude-opus-5-5","role":"assistant","content":[],"stop_reason":null}}' > "$SUB/agent-a444.jsonl"
touch -t "$(date -v-1H +%Y%m%d%H%M.%S)" "$SUB/agent-a444.jsonl"

out=$(CLAUDE_CODE_SUBAGENT_MODEL=sonnet ap claude-lines --transcript "$TP")
line1=$(printf '%s\n' "$out" | sed -n 1p)
is "the plan row: bar, count and the in-progress step's activeForm" "$line1" "▓▓░░░░ 2/6 Implementing the parser"
has "a running subagent shows its REAL model, type and description" "$out" "↳ Sonnet 5 · Explore: find osascript callers"
has "and its own plan bar" "$out" "▓░░ 1/3 Listing callers"
has "a nested subagent is indented under its parent" "$out" "  ↳ Haiku 4.5 · Explore: sub-probe"
hasnt "a finished subagent (end_turn) is not shown" "$out" "review the diff"
hasnt "a subagent silent past the stale window is not shown" "$out" "old stale one"
has "an Agent call with no result and no meta falls back to the default subagent model" "$out" "↳ Sonnet · general-purpose: foreground probe"
is "the child follows its parent" "$(printf '%s\n' "$out" | grep -n 'sub-probe' | cut -d: -f1)" "$(( $(printf '%s\n' "$out" | grep -n 'osascript' | cut -d: -f1) + 1 ))"

echo
echo "================ Claude: subagent liveness edge cases ================"
LP="$PROJ/s-live.jsonl"; LSUB="$PROJ/s-live/subagents"; mkdir -p "$LSUB"
nowz=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
# b1: launched in the background, never notified, silent for an hour (a long
# build): a positive signal outranks silence.
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_L1","name":"Agent","input":{"description":"long nix build","subagent_type":"general-purpose","prompt":"x"}}]},"timestamp":"%s"}\n' "$nowz" > "$LP"
printf '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_L1","type":"tool_result","content":[{"type":"text","text":"Async agent launched successfully.\\nagentId: b1 (internal)"}]}]},"timestamp":"%s"}\n' "$nowz" >> "$LP"
printf '%s\n' '{"agentType":"general-purpose","description":"long nix build","toolUseId":"toolu_L1","spawnDepth":1}' > "$LSUB/agent-b1.meta.json"
printf '%s\n' '{"type":"assistant","message":{"model":"claude-sonnet-5","role":"assistant","content":[{"type":"tool_use","id":"toolu_B","name":"Bash","input":{}}],"stop_reason":"tool_use"}}' > "$LSUB/agent-b1.jsonl"
touch -t "$(date -v-1H +%Y%m%d%H%M.%S)" "$LSUB/agent-b1.jsonl"
# b2 (depth 1) spawned b3 (depth 2); b3's completion is in b2's transcript.
printf '%s\n' '{"agentType":"worktree-implementer","description":"parent agent","toolUseId":"toolu_L2","spawnDepth":1}' > "$LSUB/agent-b2.meta.json"
printf '{"type":"user","message":{"role":"user","content":"<task-notification>\\n<task-id>b3</task-id>\\n<status>completed</status>\\n</task-notification>"},"timestamp":"%s"}\n' "$(date -u -v+1M +%Y-%m-%dT%H:%M:%S.000Z)" > "$LSUB/agent-b2.jsonl"
printf '%s\n' '{"agentType":"Explore","description":"nested done","toolUseId":"toolu_L3","parentAgentId":"b2","spawnDepth":2}' > "$LSUB/agent-b3.meta.json"
printf '%s\n' '{"type":"assistant","message":{"model":"claude-haiku-4-5","role":"assistant","content":[{"type":"tool_use","id":"toolu_Y","name":"Read","input":{}}],"stop_reason":"tool_use"}}' > "$LSUB/agent-b3.jsonl"
# b4: its final report is one line longer than the first tail window.
printf '%s\n' '{"agentType":"reviewer","description":"long final report","toolUseId":"toolu_L4","spawnDepth":1}' > "$LSUB/agent-b4.meta.json"
python3 -c 'import json; print(json.dumps({"type":"assistant","message":{"model":"claude-opus-5-5","role":"assistant","content":[{"type":"text","text":"r"*40000}],"stop_reason":"end_turn"}}, separators=(",", ":")))' > "$LSUB/agent-b4.jsonl"
out=$(ap claude-lines --transcript "$LP")
has "a launched, un-notified agent silent for an hour still shows" "$out" "long nix build"
hasnt "a nested agent notified in its parent's transcript is gone" "$out" "nested done"
hasnt "a final report longer than the tail window still reads as finished" "$out" "long final report"

echo
echo "================ Claude: incremental cache ================"
ls "$AGENT_PROGRESS_CACHE/claude/"*s-todo.jsonl.json >/dev/null 2>&1 && ok "the reduced state is cached" || bad "no cache file for the transcript"
is "cache files are private" "$(/usr/bin/stat -f %Lp "$(ls "$AGENT_PROGRESS_CACHE"/claude/*s-todo.jsonl.json | head -1)")" "600"
# A completion notification appended after the cached offset retires a111.
# Stamped now: a notification always follows the subagent's last write.
nowiso() { date -u -v"${1:-+0S}" +%Y-%m-%dT%H:%M:%S.000Z; }
printf '{"type":"user","message":{"role":"user","content":"<task-notification>\\n<task-id>a111</task-id>\\n<tool-use-id>toolu_A1</tool-use-id>\\n<status>completed</status>\\n<summary>Agent finished</summary>\\n</task-notification>"},"timestamp":"%s"}\n' "$(nowiso)" >> "$TP"
out=$(ap claude-lines --transcript "$TP")
hasnt "an appended notification retires the agent" "$out" "osascript"
has "the plan survives the incremental read" "$out" "2/6 Implementing the parser"
has "its child, still running, is re-rooted rather than dropped" "$out" "↳ Haiku 4.5 · Explore: sub-probe"
# SendMessage resumes a finished agent into the SAME transcript: a write
# after the notification means it is running again.
touch -t "$(date -v+1M +%Y%m%d%H%M.%S)" "$SUB/agent-a111.jsonl"
has "an agent written to after its notification shows again (resumed)" "$(ap claude-lines --transcript "$TP")" "osascript"
touch -t "$(date -v-2M +%Y%m%d%H%M.%S)" "$SUB/agent-a111.jsonl"
# One malformed line must not wedge the cache: a TodoWrite whose input is a
# list, then a good one after it.
printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_BAD","name":"TodoWrite","input":[1,2]}]},"timestamp":"2026-09-27T01:09:30.000Z"}' >> "$TP"
printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_T3","name":"TodoWrite","input":{"todos":[{"content":"a","status":"completed"},{"content":"b","status":"completed"},{"content":"c","status":"in_progress","activeForm":"Doing c"},{"content":"d","status":"pending"}]}}]},"timestamp":"2026-09-27T01:09:40.000Z"}' >> "$TP"
has "a malformed line is skipped and the next plan is read" "$(ap claude-lines --transcript "$TP")" "▓▓░░ 2/4 Doing c"
has "and the refresh after it still works" "$(ap claude-lines --transcript "$TP")" "2/4 Doing c"
# A cache written by an older reducer (a key missing) is rebuilt, not fed.
cf=$(ls "$AGENT_PROGRESS_CACHE"/claude/*s-todo.jsonl.json | head -1)
jq -c 'del(.s.done_tu)' "$cf" > "$cf.x" && mv "$cf.x" "$cf"
has "a cache missing a reducer key is rebuilt" "$(ap claude-lines --transcript "$TP")" "2/4 Doing c"
# A half-written last line is left for the next refresh, not parsed early.
printf '%s' '{"type":"assistant","message":{"model":"claude-opus-5-5","role":"assistant","content":[{"type":"tool_use","id":"toolu_T9","name":"TodoWrite","input":{"todos":[{"content":"a","status":"completed"}' >> "$TP"
has "a partial line is not consumed" "$(ap claude-lines --transcript "$TP")" "2/4"
printf '%s\n' ']}}]},"timestamp":"2026-09-27T01:10:00.000Z"}' >> "$TP"
# 1790471400 is the line's own timestamp, 2026-09-27T01:10:00Z.
has "and is read once it is complete" "$(AGENT_PROGRESS_NOW=1790471460 ap claude-lines --transcript "$TP")" "▓ 1/1 done"
# A finished plan older than the hide window is history.
hasnt "a plan finished long ago is hidden" "$(AGENT_PROGRESS_NOW=1790475000 ap claude-lines --transcript "$TP")" "1/1"
# A replaced (shorter) file is scanned from the start again.
fxcp "$FX/claude-tasks.jsonl" "$TP"
has "a rewritten transcript is rescanned, not appended to" "$(ap claude-lines --transcript "$TP")" "1/3"

echo
echo "================ Claude: task tools (TaskCreate/TaskUpdate) ================"
TP2="$PROJ/s-tasks.jsonl"; fxcp "$FX/claude-tasks.jsonl" "$TP2"
out=$(ap claude-lines --transcript "$TP2")
is "created ids come from the tool_result, deleted tasks drop out" "$out" "▓░░ 1/3 Writing fixtures"
js=$(ap json claude "$TP2")
is "json: done/total" "$(printf '%s' "$js" | jq -r '"\(.plan.done)/\(.plan.total)"')" "1/3"
is "json: session model" "$(printf '%s' "$js" | jq -r .model)" "claude-fable-5-1"

echo
echo "================ Claude: the status line rows ================"
# Run from a tmux pane, the status line would ask that server for the pane's
# size and print its short form.
unset TMUX TMUX_PANE
SL="$W/scripts/claude-statusline.sh"
export SC_DELEGATION_DIR="$T/deleg"
pl=$(jq -cn --arg tp "$PROJ/s-todo2.jsonl" --arg d "$T" '{session_id:"sl1",transcript_path:$tp,model:{id:"claude-opus-5-5",display_name:"Opus 5.5"},workspace:{current_dir:$d},context_window:{used_percentage:10,context_window_size:1000000}}')
fxcp "$FX/claude-todo.jsonl" "$PROJ/s-todo2.jsonl"
out=$(printf '%s' "$pl" | bash "$SL" | sed $'s/\033\\[[0-9;]*m//g')
# Six: the two it always had, the plan, and the three Agent calls this
# transcript launched with no subagents/ directory and no completion yet.
is "the plan and subagent rows follow the two it always had" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "6"
has "the launched agents are rows too" "$(printf '%s\n' "$out" | sed -n 4,6p)" "↳ Sonnet · Explore: find osascript callers"
has "the first row is unchanged" "$(printf '%s\n' "$out" | sed -n 1p)" "Opus 5.5"
has "the second row still carries the context bar" "$(printf '%s\n' "$out" | sed -n 2p)" "10% of 1000k"
is "the third row is the plan bar" "$(printf '%s\n' "$out" | sed -n 3p)" "▓▓░░░░ 2/6 Implementing the parser"
pl0=$(jq -cn --arg d "$T" '{session_id:"sl2",model:{display_name:"Opus 5.5"},workspace:{current_dir:$d}}')
is "no transcript_path: the two rows it always had" "$(printf '%s' "$pl0" | bash "$SL" | wc -l | tr -d ' ')" "2"

echo "================ Claude: subagentStatusLine rows ================"
nowms=$(( $(date +%s) * 1000 - 65000 ))
rows=$(jq -cn --arg tp "$PROJ/s-sub.jsonl" --argjson st "$nowms" '{transcript_path:$tp,columns:120,tasks:[{id:"a111",type:"Explore",name:"Explore",description:"find osascript callers",model:"claude-sonnet-5",effort:"medium",startTime:$st,tokenCount:12345},{id:"zzz",type:"Plan",description:"no transcript",model:"claude-opus-5-5"}]}' \
  | { mkdir -p "$PROJ/s-sub/subagents"; cp "$SUB/agent-a111.jsonl" "$PROJ/s-sub/subagents/"; ap claude-subagent-rows; })
r1=$(printf '%s\n' "$rows" | jq -r 'select(.id=="a111") | .content')
has "a row carries the model and effort" "$r1" "Sonnet 5 medium · Explore: find osascript callers"
has "and the subagent's own plan" "$r1" "▓░░ 1/3 Listing callers"
has "and elapsed and tokens" "$r1" "1m05s · 12k tok"
has "a subagent with no transcript still gets its model" "$(printf '%s\n' "$rows" | jq -r 'select(.id=="zzz") | .content')" "Opus 5.5 · Plan: no transcript"
rows=$(printf '%s' '{"columns":"wide","tasks":[{"id":"odd","model":"claude-opus-5-5","tokenCount":"12k"},{"id":"fine","model":"claude-sonnet-5","type":"Explore"}]}' | ap claude-subagent-rows)
is "one odd field costs only its own row" "$(printf '%s\n' "$rows" | jq -r .id | tr '\n' ' ')" "fine "
is "a payload that is not an object prints nothing" "$(printf '[1]' | ap claude-subagent-rows)" ""

echo
echo "================ Codex: rollout plan, model, tokens, sub-agents ================"
CH="$HOME/.codex"; D="$CH/sessions/$(date +%Y/%m/%d)"; mkdir -p "$D"
cp "$FX/codex-rollout.jsonl" "$D/rollout-2026-09-27T01-00-00-0000parent.jsonl"
cp "$FX/codex-child.jsonl" "$D/rollout-2026-09-27T01-05-02-0000child.jsonl"
printf '%s\n' '{"id":"0000parent","thread_name":"Port the parser","updated_at":"2026-09-27T01:00:09Z"}' > "$CH/session_index.jsonl"
js=$(ap json codex "$D/rollout-2026-09-27T01-00-00-0000parent.jsonl")
is "the latest update_plan wins" "$(printf '%s' "$js" | jq -r '"\(.plan.done)/\(.plan.total) \(.plan.current)"')" "1/3 Write the parser"
is "model and effort from turn_context" "$(printf '%s' "$js" | jq -r '"\(.model) \(.effort)"')" "gpt-6-astra high"
is "tokens from token_count" "$(printf '%s' "$js" | jq -r .tokens)" "50900"
is "a turn in flight is running" "$(printf '%s' "$js" | jq -r .running)" "true"
printf '%s\n' '{"timestamp":"2026-09-27T01:06:00.000Z","type":"response_item","payload":{"type":"function_call","name":"update_plan","arguments":{"plan":[{"step":"Read the rollout format","status":"completed"},{"step":"Write the parser","status":"completed"},{"step":"Test it","status":"in_progress"}]}}}' > "$T/codex-objargs.jsonl"
is "update_plan arguments given as an object, not a string, still read" "$(ap json codex "$T/codex-objargs.jsonl" | jq -r '"\(.plan.done)/\(.plan.total)"')" "2/3"
is "a child names its parent" "$(ap json codex "$D/rollout-2026-09-27T01-05-02-0000child.jsonl" | jq -r .parent)" "0000parent"

echo
echo "================ agy: task.md, payload, status line ================"
CONV="c0nv-1"; BR="$HOME/.gemini/antigravity-cli/brain/$CONV"; mkdir -p "$BR/.system_generated/logs"
cp "$FX/agy-task.md" "$BR/task.md"; : > "$BR/.system_generated/logs/transcript.jsonl"
is "task.md: [x] done, [/] current" "$(ap json agy "$BR" | jq -r '"\(.plan.done)/\(.plan.total) \(.plan.current)"')" "2/5 Render the bar"
payload=$(jq -cn --arg tp "$BR/.system_generated/logs/transcript.jsonl" --arg c "$CONV" \
  '{model:{display_name:"Gemini 3.1 Pro (High)"},conversation_id:$c,conversation_title:"Wire agy",transcript_path:$tp,workspace:{current_dir:"/work/agy"},context_window:{used_percentage:12},cost:{total_duration_ms:252000},subagents:[{name:"researcher",model:"Gemini 3.8 Flash",status:"running",description:"scan docs"},{name:"old",status:"completed"}]}')
out=$(printf '%s' "$payload" | ap agy-lines --with-model)
is "model, bar and elapsed on one line" "$(printf '%s\n' "$out" | sed -n 1p)" "Gemini 3.1 Pro (High) · ▓▓░░░ 2/5 Render the bar · 4m12s"
has "running subagents from the payload" "$out" "↳ Gemini 3.8 Flash · researcher: scan docs"
hasnt "a completed subagent is not listed" "$out" "old"
is "the board summary is left for agent-board" "$(jq -r '"\(.model)|\(.cwd)|\(.title)"' "$AGENT_PROGRESS_CACHE/agy/$CONV.json")" "Gemini 3.1 Pro (High)|/work/agy|Wire agy"
hasnt "the summary never carries quota or email" "$(cat "$AGENT_PROGRESS_CACHE/agy/$CONV.json")" "quota"
# The wrapper keeps Usage Meter's line first (it is also the quota bridge).
mkdir -p "$T/bin"; printf '#!/bin/sh\ncat >/dev/null; echo "Gemini 3.1 Pro (High) · ctx 12%%"\n' > "$T/bin/usage"; chmod +x "$T/bin/usage"
out=$(printf '%s' "$payload" | AGY_USAGE_STATUSLINE="$T/bin/usage" bash "$W/scripts/agy-statusline.sh" | sed $'s/\033\\[[0-9;]*m//g')
is "agy-statusline: usage meter's line, then the bar" "$(printf '%s\n' "$out" | sed -n 1p)" "Gemini 3.1 Pro (High) · ctx 12% · ▓▓░░░ 2/5 Render the bar · 4m12s"
out=$(printf '%s' "$payload" | AGY_USAGE_STATUSLINE="$T/bin/none" bash "$W/scripts/agy-statusline.sh" | sed $'s/\033\\[[0-9;]*m//g' | sed -n 1p)
is "agy-statusline without usage meter leads with the model" "$out" "Gemini 3.1 Pro (High) · ▓▓░░░ 2/5 Render the bar · 4m12s"
is "garbage on stdin still prints a line" "$(printf 'nope' | AGY_USAGE_STATUSLINE="$T/bin/none" bash "$W/scripts/agy-statusline.sh" | sed $'s/\033\\[[0-9;]*m//g')" "agy"
# The payload shape measured live on 2026-09-27 (agy 1.2.11): transcript_path
# under ~/.gemini/antigravity/brain/<id>/ -- a directory that does not exist --
# while the conversation and its task.md live under antigravity-cli/brain/<id>/.
CONV2="c0nv-live"; BR2="$HOME/.gemini/antigravity-cli/brain/$CONV2"; mkdir -p "$BR2"; cp "$FX/agy-task.md" "$BR2/task.md"
payload_live=$(jq -cn --arg tp "$HOME/.gemini/antigravity/brain/$CONV2/.system_generated/logs/transcript.jsonl" --arg c "$CONV2" \
  '{model:{display_name:"Gemini 3.1 Pro (High)"},conversation_id:$c,session_id:$c,transcript_path:$tp}')
has "a transcript_path that does not exist falls back to the conversation id" \
  "$(printf '%s' "$payload_live" | ap agy-lines | sed $'s/\033\\[[0-9;]*m//g')" "2/5 Render the bar"
printf -- '- [/] Count the files in `scripts/`\n- [ ] Report\n' > "$BR2/task.md"
has "a step containing a code span keeps its closing backtick" \
  "$(printf '%s' "$payload_live" | ap agy-lines | sed $'s/\033\\[[0-9;]*m//g')" 'Count the files in `scripts/`'
# The board shows the newest agy conversation: drop this one again so the
# board checks below see only "Wire agy".
rm -rf "$BR2" "$AGENT_PROGRESS_CACHE/agy/$CONV2.json"

echo
echo "================ agent-board ================"
mkdir -p "$HOME/.claude/sessions"
fxcp "$FX/claude-todo.jsonl" "$TP"
jq -cn --argjson pid $$ --argjson st "$(( ($(date +%s) - 600) * 1000 ))" '{pid:$pid,sessionId:"s-todo",cwd:"/work/repo",startedAt:$st,name:"repo@main",status:"busy"}' > "$HOME/.claude/sessions/$$.json"
printf '%s\n' '{"pid":999999,"sessionId":"dead","cwd":"/gone","name":"dead@main"}' > "$HOME/.claude/sessions/999999.json"
printf '[{"pid":101,"name":"codex","kind":"cli","age":1200,"cwd":"/work/repo"},{"pid":102,"name":"agy","kind":"cli","age":300,"cwd":"/work/agy"}]\n' > "$T/procs.json"
out=$(AGENT_PROGRESS_PROCS="$T/procs.json" bash "$W/scripts/agent-board.sh" --once --plain)
has "a live Claude session is listed" "$out" "CLAUDE repo@main"
has "with its model, status and elapsed" "$out" "Opus 5.5 · busy · 10m0"
has "and its context" "$out" "s · ctx 5k"
has "its plan" "$out" "▓▓░░░░ 2/6 Implementing the parser"
has "its running subagents, indented" "$out" "       ↳ Sonnet 5 · Explore: find osascript callers"
hasnt "a dead pid's session is not listed" "$out" "dead@main"
has "a Codex session by its thread name" "$out" "CODEX  Port the parser"
has "with model, effort and context of window" "$out" "gpt-6-astra high · working"
has "its update_plan bar" "$out" "▓░░ 1/3 Write the parser"
has "and its sub-agent" "$out" "↳ gpt-6-luna · fleet-explorer: Locke /root/scan"
has "an agy session from its status-line summary" "$out" "AGY    Wire agy"
has "with its task.md bar" "$out" "▓▓░░░ 2/5 Render the bar"
is "--json is valid JSON with three rows" "$(AGENT_PROGRESS_PROCS="$T/procs.json" bash "$W/scripts/agent-board.sh" --json | jq length)" "3"
hasnt "a CLI whose thread is listed gets no second row" "$out" "pid 101"
# Only the app-server daemon running (the desktop app or a TUI client talks
# to it): its threads still show; a fresh thread with no turn yet shows the
# config.toml model; a CLI in a cwd with no thread gets a placeholder.
printf 'model = "gpt-6-astra"\n[agents]\nmodel = "not-this"\n' > "$CH/config.toml"
head -1 "$FX/codex-rollout.jsonl" | sed 's/0000parent/0000fresh/g; s#/work/repo#/work/fresh#g' > "$D/rollout-2026-09-27T01-30-00-0000fresh.jsonl"
printf '[{"pid":201,"name":"codex","kind":"daemon","age":900},{"pid":202,"name":"codex","kind":"cli","age":30,"cwd":"/work/elsewhere"}]\n' > "$T/daemon.json"
out=$(AGENT_PROGRESS_PROCS="$T/daemon.json" bash "$W/scripts/agent-board.sh" --once --plain)
has "a daemon-hosted thread is listed" "$out" "CODEX  Port the parser"
has "a thread with no turn yet shows the configured model" "$out" "gpt-6-astra · idle"
has "a CLI with no thread yet gets a placeholder" "$out" "CODEX  pid 202"
printf '[]\n' > "$T/none.json"
rm -f "$HOME/.claude/sessions/$$.json"
has "nothing running says so" "$(AGENT_PROGRESS_PROCS="$T/none.json" bash "$W/scripts/agent-board.sh" --once --plain)" "no Claude, Codex or agy session is running"

echo
echo "================ performance: a 10 MB transcript ================"
BIG="$PROJ/s-big.jsonl"
python3 - "$BIG" <<'PY'
import json, sys
filler_text = "x" * 1800
with open(sys.argv[1], "w") as f:
    f.write(json.dumps({"type": "assistant", "message": {"model": "claude-opus-5-5", "role": "assistant", "content": [{"type": "tool_use", "id": "toolu_BIG", "name": "TodoWrite", "input": {"todos": [{"content": "a", "status": "completed", "activeForm": "A"}, {"content": "b", "status": "in_progress", "activeForm": "Doing b"}, {"content": "c", "status": "pending", "activeForm": "C"}]}}], "usage": {"input_tokens": 1}}, "timestamp": "2026-09-27T01:00:00.000Z"}) + "\n")
    i = 0
    while f.tell() < 10 * 1024 * 1024:
        i += 1
        f.write(json.dumps({"type": "assistant", "message": {"model": "claude-opus-5-5", "role": "assistant", "content": [{"type": "tool_use", "id": "toolu_%d" % i, "name": "Bash", "input": {"command": "ls"}}], "usage": {"input_tokens": 5, "cache_read_input_tokens": 1000 + i}}, "timestamp": "2026-09-27T01:00:01.000Z"}) + "\n")
        f.write(json.dumps({"type": "user", "message": {"role": "user", "content": [{"tool_use_id": "toolu_%d" % i, "type": "tool_result", "content": filler_text}]}, "timestamp": "2026-09-27T01:00:02.000Z"}) + "\n")
PY
is "the synthetic transcript is at least 10 MB" "$([ "$(/usr/bin/stat -f %z "$BIG")" -ge 10485760 ] && echo yes)" "yes"
rm -rf "$AGENT_PROGRESS_CACHE/claude"
a=$(ms); out=$(ap claude-lines --transcript "$BIG"); b=$(ms); cold=$((b - a))
is "the big transcript's plan is found" "$out" "▓░░ 1/3 Doing b"
a=$(ms); ap claude-lines --transcript "$BIG" >/dev/null; b=$(ms); warm=$((b - a))
printf '        cold %d ms, warm %d ms (python3 start included)\n' "$cold" "$warm"
[ "$cold" -lt "${AGENT_PROGRESS_COLD_MS:-150}" ] && ok "cold scan under ${AGENT_PROGRESS_COLD_MS:-150} ms" || bad "cold scan took $cold ms"
[ "$warm" -lt "${AGENT_PROGRESS_WARM_MS:-80}" ] && ok "warm refresh under ${AGENT_PROGRESS_WARM_MS:-80} ms" || bad "warm refresh took $warm ms"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
