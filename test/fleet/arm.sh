#!/usr/bin/env bash
#
# agent-arm, routed and fail-open, against stub claude, codex, agy-profile,
# fm-task and fleet programs. Each stub records what it was called with, so
# every assertion is about what agent-arm actually passed. Offline: no model
# is called and nothing touches the owner's home, login or quota.
#
#   bash test/fleet/arm.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ARM="${ARM_UNDER_TEST:-$REPO/scripts/agent-arm.sh}"
PROMPTS="$REPO/scripts/lib/fleet-role-prompts"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3' in: $2)" ;; *) ok "$1" ;; esac; }

mkdir -p "$W/bin" "$W/home" "$W/fx" "$W/proj"
export HOME="$W/home" FX="$W/fx" SC_FLEET_BOUND=1
# Codex's and agy's models are not declared (model-brain.json holds role
# selectors, 2026-11-30): `fleet rank` ranks an inventory, here the fixture
# test/model-brain/ keeps, so the models below are what the shipped selectors
# resolve to and not a literal. model-brain asks the fleet.py beside it, which
# reads these three directories; the `fleet` on PATH is the stub.
mkdir -p "$W/fleet/cache" "$W/fleet/config" "$W/fleet/state"
cp "$REPO/test/model-brain/inventory.json" "$W/fleet/cache/inventory.json"
export FLEET_CACHE_DIR="$W/fleet/cache" FLEET_CONFIG_DIR="$W/fleet/config" FLEET_STATE_DIR="$W/fleet/state"
unset CLAUDE_CONFIG_DIR CLAUDE_PERSONAL_CONFIG_DIR AGENT_ARM_TIME_LIMIT

# One recorder for every delegate: arguments, the two variables a login and
# the archive guard decide, and the prompt, numbered per tool so a second
# attempt does not overwrite the first. A fixture $FX/<tool>.<n> holds
# "<status>|<text on stderr>" for call n; the default is success printing
# "<tool>-result".
for tool in claude codex fm-task agy; do
  cat > "$W/bin/$tool" <<'STUB'
#!/bin/bash
tool="$(basename "$0")"
n=$(( $(cat "$FX/$tool.n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FX/$tool.n"
{
  printf 'ARGV=%s\n' "$*"
  printf 'SELF=%s\n' "$0"
  if [ "${CLAUDE_CONFIG_DIR+set}" = set ]; then printf 'CFG=%s\n' "$CLAUDE_CONFIG_DIR"; else printf 'CFG=UNSET\n'; fi
  printf 'ARCHIVE_SKIP=%s\n' "${CLAUDE_ARCHIVE_SKIP-UNSET}"
} > "$FX/$tool.$n.rec"
for a in "$@"; do
  if [ "$prev" = "--mcp-config" ]; then cp "$a" "$FX/$tool.$n.mcp" 2>/dev/null; fi
  prev="$a"
done
cat > "$FX/$tool.$n.stdin"
[ -e "$FX/$tool.sleep" ] && sleep "$(cat "$FX/$tool.sleep")"
spec="$(cat "$FX/$tool.$n" 2>/dev/null || echo '0|')"
rc="${spec%%|*}"; err="${spec#*|}"
[ -n "$err" ] && printf '%s\n' "$err" >&2
# A fixture $FX/<tool>.big makes the delegate print its limit error first and
# then megabytes on stdout, as a delegate that streamed a long answer would.
[ -e "$FX/$tool.big" ] && { echo "You have hit your limit"; head -c 3000000 /dev/zero | tr '\0' 'x'; echo; }
[ "$rc" = 0 ] && printf '%s-result\n' "$tool"
exit "$rc"
STUB
  chmod +x "$W/bin/$tool"
done
# claude-tcc answers what $FX/tcc.path holds; with nothing there the arm keeps
# the bare name. The stub stands in the way of any real one on PATH.
cat > "$W/bin/claude-tcc" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$FX/tcc.log"
cat "$FX/tcc.path" 2>/dev/null
exit 0
STUB
chmod +x "$W/bin/claude-tcc"
# The executable it names in one section below: the claude recorder elsewhere.
mkdir -p "$W/bundle"; cp "$W/bin/claude" "$W/bundle/claude"
unset SC_CLAUDE_BIN AGENT_ARM_CLAUDE_BIN
cat > "$W/bin/agy-profile" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$FX/agy-profile.log"
case "$1" in
  check) exit "$(cat "$FX/agy-profile.check.rc" 2>/dev/null || echo 0)" ;;
  run)
    cat > "$FX/agy.stdin"
    [ -e "$FX/agy.err" ] && cat "$FX/agy.err" >&2
    [ "$(cat "$FX/agy.rc" 2>/dev/null || echo 0)" = 0 ] && printf 'agy-result\n'
    exit "$(cat "$FX/agy.rc" 2>/dev/null || echo 0)" ;;
esac
STUB
cat > "$W/bin/fleet" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$FX/fleet.log"
cmd="$1"; shift
case "$cmd" in
  pause) [ -e "$FX/paused" ] && exit 0; exit 1 ;;
  route)
    [ -e "$FX/route.sleep" ] && sleep "$(cat "$FX/route.sleep")"
    [ -e "$FX/route.json" ] && cat "$FX/route.json"
    exit "$(cat "$FX/route.rc" 2>/dev/null || echo 0)" ;;
  mcp-config)
    client=""; servers=""; out=""; prev=""
    for a in "$@"; do
      [ "$prev" = "--client" ] && client="$a"
      [ "$prev" = "--servers" ] && servers="$a"
      [ "$prev" = "--out" ] && out="$a"
      prev="$a"
    done
    [ -e "$FX/mcp.fail" ] && exit 1
    if [ "$client" = codex ]; then cat "$FX/codex.overrides" > "$out" 2>/dev/null
    else printf '{"mcpServers":{"%s":{}}}\n' "$servers" > "$out"; fi
    exit 0 ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$W/bin/agy-profile" "$W/bin/fleet"
export PATH="$W/bin:$PATH"
ARMSH=bash   # the shell agent-arm runs under; the suite runs under both

reset() { rm -rf "$FX"; mkdir -p "$FX"; }
# route <json...>: the router's answer, a status 0 object
route() { printf '%s\n' "$1" > "$FX/route.json"; }
arm() {   # arm <args...>; the task is $TASK on stdin
  rm -f "$FX"/*.rec "$FX"/*.stdin "$FX"/*.mcp "$FX/fleet.log" "$FX"/*.n "$FX/agy-profile.log" "$FX/agy.stdin"
  ( cd "$W/proj" && printf '%s' "${TASK:-the task text}" | "$ARMSH" "$ARM" "$@" >"$W/out" 2>"$W/err" ); RC=$?
}
rec()   { cat "$FX/$1.rec" 2>/dev/null; }
field() { grep "^$2=" "$FX/$1.rec" 2>/dev/null | head -1 | cut -d= -f2-; }
flog()  { cat "$FX/fleet.log" 2>/dev/null; }
CLAUDE_ANSWER='{"tool":"claude","account":"personal","model":"sonnet","effort":"low","mcp":["atlassian"],"state":"catch-up","fallbacks":[{"tool":"claude","account":"extended","model":"sonnet","effort":"low","mcp":[]},{"tool":"codex","account":"default","model":"gpt-x","mcp":["safari"]}]}'

body() {
# ---- a named Claude arm, routed ---------------------------------------------
reset; route "$CLAUDE_ANSWER"
arm claude explore
is "claude explore: succeeds and relays the result" "$RC:$(cat "$W/out")" "0:claude-result"
has "the router is asked for the role, delegated, preferring claude, in this repo, with the task" "$(flog)" "route --role explore --delegated --repo $W/proj --task-file"
has "the preference is the named tool" "$(flog)" "--prefer-tool claude"
is "claude runs lean: -p, the answer's model and effort, strict MCP with the session file" "$(field claude.1 ARGV | sed 's#--mcp-config .*#--mcp-config FILE#')" \
  "-p --model sonnet --effort low --permission-mode plan --permission-prompts none --strict-mcp-config --mcp-config FILE"
is "the archive is skipped" "$(field claude.1 ARCHIVE_SKIP)" "1"
is "the login from the answer: personal is the variable set" "$(field claude.1 CFG)" "$W/home/.claude-personal"
has "the session file is fleet mcp-config's" "$(cat "$FX/claude.1.mcp")" "atlassian"
has "built through fleet mcp-config for claude" "$(flog)" "mcp-config --client claude --servers atlassian --out"
has "the run is recorded with role, tool, account, model, effort, servers, duration, status" "$(flog)" "run record --role explore --tool claude --account personal --model sonnet --effort low --servers atlassian --duration "
has "and its exit status" "$(flog)" "--exit 0"
hasnt "no limit is noted for a success" "$(flog)" "note-limit"

# the prompt: the role's fixed preamble, then the task
pre="$(cat "$PROMPTS/explore.md")"
got="$(cat "$FX/claude.1.stdin")"
is "the prompt starts with the explore preamble, byte for byte" "${got:0:${#pre}}" "$pre"
is "and ends with the task" "$(tail -1 "$FX/claude.1.stdin")" "the task text"
has "the preamble asks for a short result and paths, never a transcript" "$pre" "Never return a transcript"
TASK="a different task" arm claude explore
is "two calls of one role start with identical text" "$(head -n "$(wc -l < "$PROMPTS/explore.md")" "$FX/claude.1.stdin" | md5)" "$(head -n "$(wc -l < "$PROMPTS/explore.md")" "$PROMPTS/explore.md" | md5)"
for r in implement review trivial; do
  [ -s "$PROMPTS/$r.md" ] && ok "a preamble exists for $r" || bad "a preamble exists for $r"
  has "the $r preamble says no transcript" "$(cat "$PROMPTS/$r.md")" "transcript"
done
route "$CLAUDE_ANSWER"; arm claude implement
has "implement runs in auto mode" "$(field claude.1 ARGV)" "--permission-mode auto"
is "implement's prompt starts with the implement preamble" "$(head -1 "$FX/claude.1.stdin")" "$(head -1 "$PROMPTS/implement.md")"

# the extended login unsets the variable
route '{"tool":"claude","account":"extended","model":"opus","effort":"high","mcp":[],"fallbacks":[]}'
( export CLAUDE_CONFIG_DIR="$W/home/.claude-personal"; arm claude review; is "the extended login leaves CLAUDE_CONFIG_DIR unset" "$(field claude.1 CFG)" "UNSET" )
is "an empty server list is an empty session file" "$(tr -d ' \n' < "$FX/claude.1.mcp")" '{"mcpServers":{}}'
hasnt "and fleet mcp-config is not asked for nothing" "$(flog)" "mcp-config"
route '{"tool":"claude","account":"personal","model":"sonnet","fallbacks":[]}'; arm claude explore
is "no mcp key: still strict, with an empty file" "$(tr -d ' \n' < "$FX/claude.1.mcp")" '{"mcpServers":{}}'
route "$CLAUDE_ANSWER"; : > "$FX/mcp.fail"; arm claude explore
is "fleet mcp-config failing: still strict, with an empty file" "$(tr -d ' \n' < "$FX/claude.1.mcp")" '{"mcpServers":{}}'

# ---- the implementer's family goes to the router ----------------------------
# `auto review` could pick the implementer's own vendor because nothing said who
# implemented.
reset; route "$CLAUDE_ANSWER"
arm --implementer-family claude auto review
has "--implementer-family reaches fleet route" "$(flog)" "route --role review --delegated --repo $W/proj --task-file"
has "...with the family named" "$(flog)" "--implementer-family claude"
arm --label tidy --implementer-family opus claude review
has "with a label before it, in either order" "$(flog)" "--implementer-family opus"
has "...the label still reaches the banner" "$(cat "$W/err")" "task=tidy"
arm --implementer-family gemini --label tidy codex review
has "...and the other order" "$(flog)" "--implementer-family gemini"
arm auto review
hasnt "without the flag the router is not told a family" "$(flog)" "--implementer-family"
arm --implementer-family auto review
is "a family with no arm after it is a usage error" "$RC" "2"
arm --implementer-family "$(printf 'a\nb')" auto review
is "a family that is not one line is refused" "$RC" "2"

# ---- Codex: the override per server ----------------------------------------
reset
route '{"tool":"codex","account":"default","model":"gpt-x","effort":"high","mcp":["safari","atlassian"],"fallbacks":[]}'
printf 'mcp_servers.safari.enabled=true\nmcp_servers.atlassian.enabled=true\nmcp_servers.groww.enabled=false\n' > "$FX/codex.overrides"
arm codex implement
is "codex implement: exec, one -c per server, the answer's model and effort, the sandbox" "$(field codex.1 ARGV)" \
  "exec -c mcp_servers.safari.enabled=true -c mcp_servers.atlassian.enabled=true -c mcp_servers.groww.enabled=false --model gpt-x --effort high --sandbox workspace-write --approve-for-me -"
has "built through fleet mcp-config for codex" "$(flog)" "mcp-config --client codex --servers safari,atlassian --out"
is "codex takes the preamble and the task on stdin" "$(tail -1 "$FX/codex.1.stdin")" "the task text"
has "the codex run is recorded" "$(flog)" "run record --role implement --tool codex --account default --model gpt-x"
has "...with the effort it ran at" "$(flog)" "--model gpt-x --effort high --servers"
# Measured 2026-12-27: a task routed at low ran at the config's medium, because
# the arm blanked the effort before starting Codex.
route '{"tool":"codex","account":"default","model":"gpt-x","effort":"low","fallbacks":[]}'
arm codex explore
is "the routed effort reaches codex in a read-only role too" "$(field codex.1 ARGV)" "exec --model gpt-x --effort low --sandbox read-only --skip-git-repo-check -"
printf -- '-c mcp_servers.a.enabled=false\n' > "$FX/codex.overrides"
route '{"tool":"codex","account":"default","model":"gpt-x","mcp":[],"fallbacks":[]}'
arm codex explore
is "an override line that already carries -c is not doubled" "$(field codex.1 ARGV)" "exec -c mcp_servers.a.enabled=false --model gpt-x --sandbox read-only --skip-git-repo-check -"
printf '["mcp_servers.j.enabled=true"]\n' > "$FX/codex.overrides"
arm codex review
has "a JSON list of overrides is read too" "$(field codex.1 ARGV)" "-c mcp_servers.j.enabled=true"
route '{"tool":"codex","account":"default","model":"gpt-x","fallbacks":[]}'
arm codex review
is "no mcp key: codex keeps its own servers, no -c" "$(field codex.1 ARGV)" "exec --model gpt-x --sandbox read-only --skip-git-repo-check -"

# ---- agy: only a named account that passes agy-profile check --------------
reset
route '{"tool":"agy","account":"secondary","model":"gemini-x","effort":"high","fallbacks":[{"tool":"claude","account":"personal","model":"sonnet","effort":"low"}]}'
arm agy review
is "agy review is checked first" "$(sed -n 1p "$FX/agy-profile.log")" "check secondary"
has "and run under the profile with the flags it used before" "$(sed -n 2p "$FX/agy-profile.log")" \
  "run secondary -- --input-format=stream-json --output-format=stream-json --print= --print-timeout=900s --sandbox --mode=plan --model=gemini-x --effort=high"
is "agy gets the task as JSON on stdin" "$(jq -r '.message.content' < "$FX/agy.stdin" | tail -1)" "the task text"
has "the agy run is recorded" "$(flog)" "run record --role review --tool agy --account secondary --model gemini-x"
reset
route '{"tool":"agy","account":"secondary","model":"gemini-x","fallbacks":[{"tool":"claude","account":"personal","model":"sonnet","effort":"low"}]}'
printf '1\n' > "$FX/agy-profile.check.rc"
arm auto review
has "auto: a failed check uses the next fallback" "$(cat "$W/err")" "did not pass agy-profile check"
is "auto: the fallback ran" "$(field claude.1 CFG)" "$W/home/.claude-personal"
is "auto: and agy never ran" "$(cat "$FX/agy.stdin" 2>/dev/null)" ""
arm agy review
is "a named agy with a failed check and no agy fallback: exit 4" "$RC" "4"
printf '124\n' > "$FX/agy-profile.check.rc"
arm auto review
has "a check that does not answer is said as a timeout" "$(cat "$W/err")" "did not answer in time (timed out, not a refusal)"
hasnt "...not as a failed check" "$(cat "$W/err")" "did not pass"
is "...agy is still not started without an answer" "$(cat "$FX/agy.stdin" 2>/dev/null)" ""
is "...and the next candidate runs" "$(field claude.1 CFG)" "$W/home/.claude-personal"
# The check passed, then the sign-in probe inside `run` did not answer: agy was
# never started, so this is a skipped candidate, not the run's result.
reset; route '{"tool":"agy","account":"secondary","model":"gemini-x","fallbacks":[{"tool":"claude","account":"personal","model":"sonnet"}]}'
printf '75\n' > "$FX/agy.rc"; printf 'agy-profile: run secondary: sign-in probe timed out (not a refusal); agy was not started\n' > "$FX/agy.err"
arm auto review
is "a probe that times out inside run goes on to the next candidate" "$RC:$(field claude.1 CFG)" "0:$W/home/.claude-personal"
has "...saying so" "$(cat "$W/err")" "sign-in probe for account secondary timed out; trying the next candidate"
is "...and the run that never started is not recorded" "$(flog | grep -c -- '--tool agy')" "0"
arm agy review
is "with no other candidate it exits 4" "$RC" "4"
# agy's own status 75, without that line, is a run that happened: never repeated.
printf 'something of agy own\n' > "$FX/agy.err"
arm auto review
is "a status 75 from agy itself is the run's result, not retried" "$RC:$(rec claude.1)" "75:"
mv "$W/bin/agy-profile" "$W/agy-profile.away"
reset; route '{"tool":"agy","account":"secondary","model":"gemini-x","fallbacks":[{"tool":"claude","account":"personal","model":"sonnet"}]}'
arm auto review
has "no agy-profile script: refused, next fallback used" "$(cat "$W/err")" "did not pass agy-profile check"
is "no agy-profile script: the fallback ran" "$(field claude.1 CFG)" "$W/home/.claude-personal"
mv "$W/agy-profile.away" "$W/bin/agy-profile"
reset; route '{"tool":"agy","account":null,"model":"gemini-x","fallbacks":[{"tool":"claude","account":"personal","model":"sonnet"}]}'
arm auto review
has "no account named for agy: refused" "$(cat "$W/err")" "named no agy account"

# ---- auto and the named tool's own candidates -------------------------------
reset
route '{"tool":"fm","account":null,"model":"system","fallbacks":[{"tool":"codex","account":"default","model":"gpt-x","mcp":[]},{"tool":"claude","account":"personal","model":"sonnet"}]}'
printf '' > "$FX/codex.overrides"
arm auto trivial
is "auto never routes to fm: the first runnable candidate" "$(field codex.1 ARGV | cut -d' ' -f1-2)" "exec --model"
hasnt "auto asks without a tool preference" "$(flog)" "--prefer-tool"
route "$CLAUDE_ANSWER"
arm codex explore
has "a named tool keeps to its own candidates (codex, though claude was first)" "$(field codex.1 ARGV)" "gpt-x"
is "and claude did not run" "$(rec claude.1)" ""
route '{"tool":"claude","account":"personal","model":"sonnet","fallbacks":[]}'
arm codex explore
is "a named tool with no candidate: exit 4" "$RC" "4"
has "and says so" "$(cat "$W/err")" "the router offers nothing on codex for this work"
printf '%s\n' '{"tool":null,"hold_until":4102444800,"reason":"both logins past 80%"}' > "$FX/route.json"; printf '3\n' > "$FX/route.rc"
arm auto explore
is "the router holding everything: exit 4" "$RC" "4"
has "with its reason" "$(cat "$W/err")" "both logins past 80%"
is "and nothing ran" "$(rec claude.1)$(rec codex.1)" ""

# ---- fm: as today, and recorded ---------------------------------------------
reset; route "$CLAUDE_ANSWER"
arm fm summarise
is "fm runs fm-task <subcommand> as today" "$(field fm-task.1 ARGV)" "summarise"
is "fm-task gets the task alone on stdin" "$(cat "$FX/fm-task.1.stdin")" "the task text"
is "fm is never routed" "$(flog | grep -c '^route')" "0"
has "but the run is recorded" "$(flog)" "run record --role trivial --tool fm --account none --model system"
printf '6|fm refused\n' > "$FX/fm-task.1"
arm fm title
is "fm-task's exit status passes through" "$RC" "6"

# ---- a limit error: note it, try the first fallback once -------------------
reset; route "$CLAUDE_ANSWER"
printf '1|You have hit your limit - resets 3pm\n' > "$FX/claude.1"
arm claude explore
is "limit on the first account: the run goes on and succeeds" "$RC:$(cat "$W/out")" "0:claude-result"
has "the limit is noted for that tool and account" "$(flog)" "quota note-limit --tool claude --account personal"
is "the first fallback ran (claude, extended: the variable unset)" "$(field claude.2 CFG)" "UNSET"
is "a named tool's fallback stays on that tool" "$(rec codex.1)" ""
is "both runs are recorded" "$(flog | grep -c '^run record')" "2"
has "the first with its failure status" "$(flog)" "--account personal --model sonnet --effort low --servers atlassian --duration"
hasnt "only the result of the second reaches stdout" "$(cat "$W/out")" "hit your limit"
reset; route "$CLAUDE_ANSWER"
printf '1|You have hit your limit\n' > "$FX/claude.1"; printf '1|You have hit your limit\n' > "$FX/claude.2"
arm auto explore
is "two limits in a row: one retry only, then the failure" "$RC" "1"
is "and exactly two runs" "$(flog | grep -c '^run record')" "2"
reset; route "$CLAUDE_ANSWER"
printf '1|boom, something else broke\n' > "$FX/claude.1"
arm claude explore
is "a failure that is not a limit is not retried" "$RC" "1"
hasnt "and notes no limit" "$(flog)" "note-limit"
is "one run" "$(flog | grep -c '^run record')" "1"
reset; route '{"tool":"claude","account":"personal","model":"sonnet","fallbacks":[]}'
printf '1|HTTP 429 too many requests\n' > "$FX/claude.1"
arm claude explore
is "a limit with no fallback: the failure and the note" "$RC:$(flog | grep -c note-limit)" "1:1"
# Under pipefail `cat out err | grep -q` is killed by SIGPIPE (141) once grep
# has matched and cat still has megabytes to write, and the limit goes unnoticed.
reset; route '{"tool":"claude","account":"personal","model":"sonnet","fallbacks":[]}'
printf '1|\n' > "$FX/claude.1"; : > "$FX/claude.big"
arm claude explore
is "a limit error ahead of megabytes of output is still seen" "$RC:$(flog | grep -c note-limit)" "1:1"
reset; route "$CLAUDE_ANSWER"
printf '1|Quota exhausted for this account\n' > "$FX/codex.1"
printf '0|\n' > "$FX/claude.1"
route '{"tool":"codex","account":"default","model":"gpt-x","mcp":[],"fallbacks":[{"tool":"claude","account":"personal","model":"sonnet"}]}'
arm auto explore
is "auto: the first fallback may be another tool" "$RC:$(cat "$W/out")" "0:claude-result"
has "auto: the limit is noted against the tool that hit it" "$(flog)" "quota note-limit --tool codex --account default"

# ---- servers withheld from an unattended run are said once ---------------------
reset; route '{"tool":"claude","account":"personal","model":"sonnet","effort":"low","mcp":["github"],"withheld":[{"server":"atlassian","reason":"its sign-in grant file is missing"},{"server":"groww","reason":"needs a person to sign in"}],"fallbacks":[]}'
arm claude explore
is "the servers the router withheld are named with their reasons, in one line" "$(grep -c 'MCP servers withheld' "$W/err")" "1"
has "...atlassian and why" "$(cat "$W/err")" "atlassian (its sign-in grant file is missing)"
has "...and the second server on the same line" "$(grep 'MCP servers withheld' "$W/err")" "groww (needs a person to sign in)"
is "...the run itself is unaffected" "$RC:$(cat "$W/out")" "0:claude-result"
reset; route '{"tool":"claude","account":"personal","model":"sonnet","effort":"low","mcp":[],"withheld":[],"fallbacks":[]}'
arm claude explore
hasnt "nothing withheld: no line" "$(cat "$W/err")" "withheld"
reset; route "$CLAUDE_ANSWER"
arm claude explore
hasnt "an answer with no withheld key: no line" "$(cat "$W/err")" "withheld"

# ---- a limit is noted against the share the model draws on -------------------
reset; route '{"tool":"claude","account":"personal","model":"fable","family":"fable","effort":"high","fallbacks":[]}'
printf '1|You have hit your limit\n' > "$FX/claude.1"
arm claude explore
has "a delegate's limit on the top model is noted for that family" "$(flog)" "quota note-limit --tool claude --account personal --family fable"
reset; route '{"tool":"agy","account":"secondary","model":"gemini-x","family":"gemini","fallbacks":[]}'
printf '1\n' > "$FX/agy.rc"; printf 'RESOURCE_EXHAUSTED\n' > "$FX/agy.err"
arm agy review
has "...and an agy limit for its group" "$(flog)" "quota note-limit --tool agy --account secondary --family gemini"
reset; route '{"tool":"codex","account":"default","model":"gpt-x","family":null,"fallbacks":[]}'
printf '1|HTTP 429 too many requests\n' > "$FX/codex.1"
arm codex explore
has "a tool with no share is noted for the login" "$(flog)" "quota note-limit --tool codex --account default"
hasnt "...with no --family" "$(flog)" "--family"

# ---- the time limit ---------------------------------------------------------
reset; route "$CLAUDE_ANSWER"; printf '31.37\n' > "$FX/claude.sleep"
start=$(date +%s)
AGENT_ARM_TIME_LIMIT=1 arm claude explore
took=$(( $(date +%s) - start ))
is "a run past its limit ends with status 124" "$RC" "124"
[ "$took" -le 6 ] && ok "and does not wait for the delegate (${took}s)" || bad "limit took ${took}s"
has "the limit is said on stderr" "$(cat "$W/err")" "limit for explore"
has "the run is recorded with the exit status" "$(flog)" "--exit 124"
hasnt "a timeout is not a quota limit" "$(flog)" "note-limit"
[ -z "$(pgrep -f "sleep 31.37" 2>/dev/null | head -1)" ] && ok "and the delegate's own process tree is gone" || { bad "a sleeper outlived the limit"; pkill -f "sleep 31.37"; }
rm -f "$FX/claude.sleep"
is "the default limits are per role: explore 600" "$(bash -c '. /dev/stdin; time_limit explore' <<< "$(sed -n '/^time_limit()/,/^}/p' "$ARM")")" "600"
is "implement 1800" "$(bash -c '. /dev/stdin; time_limit implement' <<< "$(sed -n '/^time_limit()/,/^}/p' "$ARM")")" "1800"

# ---- fail open, four ways ---------------------------------------------------
# The fallback now passes an empty strict MCP list (2026-12-13): the arguments
# are today's plus --strict-mcp-config and a per-run file, whose path varies.
today_claude='-p --model sonnet --effort low --permission-mode plan --permission-prompts none --strict-mcp-config'
fb_argv() { field "$1" ARGV | sed 's/ --mcp-config .*$//'; }
reset; route "$CLAUDE_ANSWER"
mv "$W/bin/fleet" "$W/fleet.away"
arm claude explore
is "no fleet: claude runs exactly as before (arguments)" "$(fb_argv claude.1)" "$today_claude"
is "no fleet: the task alone on stdin, no preamble" "$(cat "$FX/claude.1.stdin")" "the task text"
is "no fleet: no archive guard, no login change" "$(field claude.1 ARCHIVE_SKIP)/$(field claude.1 CFG)" "UNSET/UNSET"
arm auto explore
is "no fleet: auto is the claude arm of the role" "$(fb_argv claude.1)" "$today_claude"
has "no fleet: and says so" "$(cat "$W/err")" "auto runs the claude arm"
is "no fleet: claude gets an empty strict MCP list, not every default server" "$(cat "$FX/claude.1.mcp")" '{"mcpServers":{}}'
has "no fleet: and the file is named after --mcp-config" "$(field claude.1 ARGV)" "--strict-mcp-config --mcp-config "
# The fallback is bounded by the role's limit, like the routed run.
printf '31.41\n' > "$FX/claude.sleep"
start=$(date +%s); AGENT_ARM_TIME_LIMIT=1 arm claude explore; took=$(( $(date +%s) - start ))
is "no fleet: a claude run past the limit ends with status 124" "$RC" "124"
[ "$took" -le 6 ] && ok "no fleet: and does not wait for the delegate (${took}s)" || bad "no fleet: limit took ${took}s"
has "no fleet: the limit is said on stderr" "$(cat "$W/err")" "limit for explore"
[ -z "$(pgrep -f "sleep 31.41" 2>/dev/null | head -1)" ] && ok "no fleet: and the delegate's process tree is gone" || { bad "no fleet: a sleeper outlived the limit"; pkill -f "sleep 31.41"; }
rm -f "$FX/claude.sleep"
printf '31.42\n' > "$FX/codex.sleep"
start=$(date +%s); AGENT_ARM_TIME_LIMIT=1 arm codex explore; took=$(( $(date +%s) - start ))
is "no fleet: a codex run past the limit ends with status 124" "$RC" "124"
[ "$took" -le 6 ] && ok "no fleet: and codex is not waited for either (${took}s)" || bad "no fleet: codex limit took ${took}s"
[ -z "$(pgrep -f "sleep 31.42" 2>/dev/null | head -1)" ] || { bad "no fleet: a codex sleeper outlived the limit"; pkill -f "sleep 31.42"; }
rm -f "$FX/codex.sleep"
arm claude explore
is "no fleet: a normal run still returns the delegate's answer and status" "$RC:$(cat "$W/out")" "0:claude-result"
mv "$W/fleet.away" "$W/bin/fleet"
: > "$FLEET_STATE_DIR/paused"; arm claude explore
is "paused: as before" "$(fb_argv claude.1)" "$today_claude"
is "paused: the router is not asked" "$(flog | grep -c '^route')" "0"
rm -f "$FLEET_STATE_DIR/paused"
printf '7\n' > "$FX/route.sleep"
start=$(date +%s); arm claude explore; took=$(( $(date +%s) - start ))
is "slow: as before" "$(fb_argv claude.1)" "$today_claude"
is "slow: and the task still reaches claude" "$(cat "$FX/claude.1.stdin")" "the task text"
[ "$took" -le 5 ] && ok "slow: bounded (${took}s)" || bad "slow: took ${took}s"
rm -f "$FX/route.sleep"
printf '1\n' > "$FX/route.rc"; arm claude explore
is "status 1: as before" "$(fb_argv claude.1)" "$today_claude"
is "status 1: the task alone on stdin" "$(cat "$FX/claude.1.stdin")" "the task text"
rm -f "$FX/route.rc"
printf 'not json\n' > "$FX/route.json"; arm codex review
is "not JSON: as before (codex)" "$(field codex.1 ARGV)" "exec --model gpt-6-luna --sandbox read-only --skip-git-repo-check -"
# agy is the one tool that does not fail open to "as before": bare `agy` is the
# real home, the primary account, which the owner said is never used automatically.
agy_never_bare() {   # agy_never_bare <what happened to fleet>
  is "agy, $1: exit 4" "$RC" "4"
  has "agy, $1: one line says what it needs" "$(cat "$W/err")" "needs a routed answer"
  is "agy, $1: neither agy nor agy-profile ran" "$(cat "$FX/agy.stdin" 2>/dev/null)$(rec agy.1)$(cat "$FX/agy-profile.log" 2>/dev/null)" ""
}
arm agy review; agy_never_bare "the router gave not JSON"
printf '1\n' > "$FX/route.rc"; printf '{}\n' > "$FX/route.json"; arm agy implement; agy_never_bare "status 1"
rm -f "$FX/route.rc"
: > "$FLEET_STATE_DIR/paused"; arm agy review; agy_never_bare "fleet paused"
rm -f "$FLEET_STATE_DIR/paused"
printf '7\n' > "$FX/route.sleep"; printf '{}\n' > "$FX/route.json"; arm agy review; agy_never_bare "fleet slow"
rm -f "$FX/route.sleep"
mv "$W/bin/fleet" "$W/fleet.away"; arm agy review; agy_never_bare "fleet missing"
mv "$W/fleet.away" "$W/bin/fleet"
printf 'not json\n' > "$FX/route.json"

# ---- no model resolved: a tool is never started with an empty one -----------
# Codex's and agy's models come from `fleet rank` over the inventory. With fleet
# not answering for the route AND no inventory (a fresh Mac before its first
# `fleet inventory collect`), model-brain has nothing for them.
mv "$W/fleet/cache/inventory.json" "$W/fleet/inventory.away"
printf 'not json\n' > "$FX/route.json"
for pair in "codex review" "codex implement"; do
  # shellcheck disable=SC2086  # the pair is two words on purpose
  arm $pair
  is "$pair, nothing resolved: status 4, the provider is unavailable" "$RC" "4"
  # The routed path says once that fleet gave no usable answer; the refusal is one more line.
  is "$pair, nothing resolved: one line of refusal" "$(grep -v 'fleet gave no usable answer' "$W/err" | wc -l | tr -d ' ')" "1"
  has "$pair, nothing resolved: it names the provider and the way out" "$(cat "$W/err")" "has no model for"
  has "$pair, nothing resolved: ...and what to run" "$(cat "$W/err")" "fleet inventory collect"
  is "$pair, nothing resolved: the tool never ran" "$(rec "${pair%% *}.1")$(cat "$FX/agy.stdin" 2>/dev/null)" ""
done
arm claude explore
is "claude's tiers are declared aliases, so it still runs with no inventory" "$(fb_argv claude.1)" "$today_claude"
# The same with the inventory there and the ranking command itself failing.
mv "$W/fleet/inventory.away" "$W/fleet/cache/inventory.json"
( export MODEL_BRAIN_FLEET=/usr/bin/false; arm codex review
  is "fleet rank failing, no pin: status 4" "$RC" "4"
  is "fleet rank failing, no pin: codex never ran" "$(rec codex.1)" "" )
# A model-brain that cannot run at all is also an answer of nothing, not a silent exit.
( export MODEL_BRAIN_FILE="$W/no-such-ranking.json"; arm codex review
  is "an unreadable ranking: still a stated refusal, never a silent one" "$RC:$(grep -c 'has no model for' "$W/err")" "4:1" )
# ...and with fleet answering the route, a candidate that carries no model takes the declared tier.
route '{"tool":"codex","account":"default","model":"","fallbacks":[]}'
arm codex review
is "routed with an empty model: the tier fills it" "$(field codex.1 ARGV | cut -d' ' -f1-3)" "exec --model gpt-6-luna"
mv "$W/fleet/cache/inventory.json" "$W/fleet/inventory.away"
arm codex review
is "routed with an empty model and no tier: refused, not run" "$RC$(rec codex.1)" "4"
mv "$W/fleet/inventory.away" "$W/fleet/cache/inventory.json"

# ---- usage ------------------------------------------------------------------
arm sideways explore
is "an unknown tool is a usage error" "$RC" "2"
arm claude think
is "an unknown role is a usage error" "$RC" "2"
arm auto summarise
is "auto takes the four roles, not fm's" "$RC" "2"

# ---- a Claude delegate runs what every other launch runs --------------------
reset; route "$CLAUDE_ANSWER"; echo "$W/bundle/claude" > "$FX/tcc.path"
arm claude explore
is "routed: the executable claude-tcc answers is what runs" "$(field claude.1 SELF)" "$W/bundle/claude"
is "asked once, for the launch path" "$(cat "$FX/tcc.log" 2>/dev/null)" "path --refresh"
is "and it takes the task on stdin" "$(tail -1 "$FX/claude.1.stdin")" "the task text"
reset; printf 'not json\n' > "$FX/route.json"; echo "$W/bundle/claude" > "$FX/tcc.path"
arm claude explore
is "unrouted: the same executable" "$(field claude.1 SELF)" "$W/bundle/claude"
is "with the task" "$(tail -1 "$FX/claude.1.stdin")" "the task text"
reset; route '{"tool":"codex","account":"default","model":"gpt-x","fallbacks":[]}'; echo "$W/bundle/claude" > "$FX/tcc.path"
arm codex review
is "another tool's arm asks claude-tcc nothing" "$(cat "$FX/tcc.log" 2>/dev/null)" ""
reset; arm --list
is "nor does --list" "$(cat "$FX/tcc.log" 2>/dev/null)" ""
reset; route "$CLAUDE_ANSWER"; echo "$W/bundle/claude" > "$FX/tcc.path"
( export AGENT_ARM_CLAUDE_BIN="$W/bin/claude"; arm claude explore
  is "a declared AGENT_ARM_CLAUDE_BIN wins" "$(field claude.1 SELF)" "$W/bin/claude" )
}
for ARMSH in bash /bin/bash; do
  echo "=== agent-arm under $ARMSH ==="
  body
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
