#!/usr/bin/env bash
#
# fleet baseline against a scratch Claude config folder. Offline: nothing under
# the owner's home is read, and no hook that could raise a dialog is run.
#
#   bash test/fleet/baseline.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="" FLEET_NOW=1790000000
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

C="$W/claude"; export FLEET_CLAUDE_DIR="$C"
PROJ="$W/work/proj"; mkdir -p "$PROJ"
SLUG="$(python3 -c 'import os,re,sys; print(re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(sys.argv[1])))' "$PROJ")"
mkdir -p "$C/rules/nested" "$C/skills/plain" "$C/skills/plug/skills/x" "$C/skills/plug/skills/y" \
         "$C/skills/plug/commands" "$C/skills/plug/agents" "$C/agents" "$C/projects/$SLUG/memory" "$W/bin" "$W/marks"
bytes() { head -c "$1" /dev/zero | tr '\0' 'a'; }
{ bytes 1000; } > "$C/rules/a.md"
{ bytes 400; } > "$C/rules/nested/b.md"
{ printf -- '---\npaths:\n  - "**/*.py"\n---\n'; bytes 500; } > "$C/rules/scoped.md"
bytes 700 > "$C/CLAUDE.md"
bytes 3000 > "$C/projects/$SLUG/memory/MEMORY.md"
touch "$C/skills/plain/SKILL.md" "$C/skills/plug/skills/x/SKILL.md" "$C/skills/plug/skills/y/SKILL.md" \
      "$C/skills/plug/commands/c.md" "$C/skills/plug/agents/a1.md" "$C/skills/plug/agents/a2.md" "$C/agents/u.md"

# Stub hooks. Two are on the harmless list by name and sleep a known time; the
# rest must never run, and each leaves a marker if it does.
mkdir -p "$W/bin"
printf '#!/bin/bash\ncat >/dev/null\nsleep 0.06\n' > "$W/bin/claude-guard"
printf '#!/bin/bash\ncat >/dev/null\nsleep 0.03\n' > "$W/bin/claude-delegation-guard"
for n in claude-sudo-session some-other-hook async-hook; do
  printf '#!/bin/bash\ntouch "%s/%s.ran"\n' "$W/marks" "$n" > "$W/bin/$n"
done
chmod +x "$W/bin"/*
cat > "$C/settings.json" <<JSON
{ "hooks": {
    "PreToolUse": [
      { "matcher": "Write|Edit", "hooks": [ { "type": "command", "command": "$W/bin/claude-guard" } ] },
      { "matcher": "Bash", "hooks": [ { "type": "command", "command": "$W/bin/claude-sudo-session" } ] },
      { "matcher": "Read|Grep|Glob|Bash", "hooks": [ { "type": "command", "command": "$W/bin/claude-delegation-guard --gate" },
                                                      { "type": "command", "command": "$W/bin/some-other-hook" } ] }
    ],
    "PostToolUse": [
      { "matcher": "*", "hooks": [ { "type": "command", "command": "$W/bin/async-hook", "async": true } ] }
    ] } }
JSON
printf '#!/bin/bash\necho "9.9.9 (Claude Code)"\n' > "$W/bin/claude-fake"; chmod +x "$W/bin/claude-fake"
export FLEET_BASELINE_CLAUDE_BIN="$W/bin/claude-fake"

python3 "$FLEET" baseline --json --runs 3 --project "$PROJ" > "$W/out.json"; is "the run succeeds" "$?" "0"
j() { jq -r "$1" "$W/out.json"; }

is "rules that load every session are summed, nested ones included" "$(j '.fixed_context.rules.bytes')" "1400"
is "a path-scoped rule is counted apart, not in the fixed sum" "$(j '.fixed_context.rules.scoped_bytes')" "$(wc -c < "$C/rules/scoped.md" | tr -d ' ')"
is "the global CLAUDE.md is counted" "$(j '.fixed_context.claude_md_bytes')" "700"
is "the project's memory index is counted" "$(j '.fixed_context.memory_index_bytes')" "3000"
is "the total is rules + CLAUDE.md + memory index" "$(j '.fixed_context.total_bytes')" "5100"
is "the rules folder was listed" "$(j '.fixed_context.rules.listed')" "true"

is "plain and plugin skills are counted" "$(j '[.installed.skills_plain, .installed.skills_plugin] | join(",")')" "1,2"
is "plugin commands are counted apart" "$(j '.installed.plugin_commands')" "1"
is "agent types are user plus plugin" "$(j '.installed.agent_types')" "3"

d="$(j '.hooks.per_call_ms.Edit')"
if awk -v d="$d" 'BEGIN { exit !(d >= 55 && d < 400) }'; then ok "the Edit call waits for the guard (measured $d ms, slept 60)"; else bad "the Edit call waits for the guard (got $d ms)"; fi
d="$(j '.hooks.per_call_ms.Bash')"
if awk -v d="$d" 'BEGIN { exit !(d >= 25 && d < 400) }'; then ok "the Bash call waits for the gate (measured $d ms, slept 30)"; else bad "the Bash call waits for the gate (got $d ms)"; fi
is "a hook that could raise a dialog is listed as unmeasured" "$(j '.hooks.unmeasured | map(select(test("claude-sudo-session"))) | length')" "1"
is "an unknown hook is listed as unmeasured too" "$(j '.hooks.unmeasured | map(select(test("some-other-hook"))) | length')" "1"
is "an async hook is not counted as blocking" "$(j '[.hooks.blocking_hooks, .hooks.async_hooks] | join(",")')" "4,1"
ran="$(ls "$W/marks" | tr '\n' ' ')"
is "no hook off the harmless list was ever executed" "$ran" ""

is "claude --version is timed and its version recorded" "$(j '.claude_start.version')" "9.9.9 (Claude Code)"
if awk -v d="$(j '.claude_start.median_ms')" 'BEGIN { exit !(d > 0 && d < 5000) }'; then ok "claude --version time is a number"; else bad "claude --version time is a number"; fi
[ -f "$W/cache/baseline-$(date -r 1790000000 +%Y-%m-%d).json" ] && ok "cache/baseline-<date>.json is written" || bad "cache/baseline-<date>.json is written"

text="$(python3 "$FLEET" baseline --runs 1 --project "$PROJ")"
case "$text" in *"fixed context"*"installed"*"blocking hooks"*"claude --version"*) ok "the text form names all five numbers" ;; *) bad "the text form names all five numbers" ;; esac

# A rules folder that can be traversed but not listed, the way the Drive-backed
# one is for agent processes: the fixed list of deployed names is read by path.
mkdir -p "$W/c2/rules"; printf '' > "$W/c2/CLAUDE.md"
bytes 2000 > "$W/c2/rules/global-memory.md"
bytes 300 > "$W/c2/rules/model-routing.md"
bytes 900 > "$W/c2/rules/not-a-known-name.md"
chmod 0100 "$W/c2/rules"
FLEET_CLAUDE_DIR="$W/c2" python3 "$FLEET" baseline --json --runs 1 --project "$PROJ" > "$W/out2.json"
is "an unlistable rules folder does not fail the run" "$?" "0"
is "it says the folder was not listed" "$(jq -r '.fixed_context.rules.listed' "$W/out2.json")" "false"
is "and counts the known names it can stat by path" "$(jq -r '.fixed_context.rules.bytes' "$W/out2.json")" "2300"
chmod 0700 "$W/c2/rules"

# No claude on PATH, no settings file, no folders at all: still a result.
FLEET_CLAUDE_DIR="$W/empty" FLEET_BASELINE_CLAUDE_BIN="" PATH="/usr/bin:/bin" python3 "$FLEET" baseline --json --runs 1 --project "$PROJ" > "$W/out3.json"
is "an empty world is a result, not an error" "$?" "0"
is "with zero fixed context" "$(jq -r '.fixed_context.total_bytes' "$W/out3.json")" "0"

python3 "$FLEET" baseline --runs 0 >/dev/null 2>&1; is "--runs 0 is a usage error" "$?" "2"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
