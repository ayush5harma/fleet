#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ARM="$ROOT/scripts/agent-arm.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
ok=0; bad=0
pass() { printf 'ok - %s\n' "$1"; ok=$((ok + 1)); }
fail() { printf 'not ok - %s\n' "$1" >&2; bad=$((bad + 1)); }
is() { [ "$1" = "$2" ] && pass "$3" || fail "$3 (got: $1)"; }
stub() {
  local name="$1"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > "$AGENT_ARM_TEST_DIR/%s.argv"\ncat > "$AGENT_ARM_TEST_DIR/%s.stdin"\n' "$name" "$name" > "$T/bin/$name"
  chmod +x "$T/bin/$name"
}
for cli in claude codex agy fm-task; do stub "$cli"; done
# Codex's and agy's models are not declared (model-brain.json holds selectors,
# 2026-11-30): `fleet rank` ranks an inventory, here a fixture, so the tiers
# below are what the shipped selectors resolve to and not a literal.
mkdir -p "$T/fleet/cache"
cp "$ROOT/test/model-brain/inventory.json" "$T/fleet/cache/inventory.json"
export FLEET_CACHE_DIR="$T/fleet/cache" FLEET_CONFIG_DIR="$T/fleet/config" FLEET_STATE_DIR="$T/fleet/state"
# model-brain finds its fleet beside itself, so the fixture above still ranks;
# agent-arm asks the `fleet` on PATH, which is the failing stub below.
# Fleet is not under test here: a `fleet` that fails every call keeps this
# suite on the path agent-arm takes when fleet does not answer, whatever is
# installed on the Mac running it (test/fleet/arm.sh covers the routed path).
printf '#!/bin/sh\nexit 1\n' > "$T/bin/fleet"; chmod +x "$T/bin/fleet"
run() {
  printf '%s' "$3" | PATH="$T/bin:$PATH" AGENT_ARM_TEST_DIR="$T" \
    bash "$ARM" --label "$4" "$1" "$2" >"$T/out" 2>"$T/err"
}

# With no router answering (these stand-ins have none) the Claude delegate
# starts with an empty strict MCP list (2026-12-13): the scratch file's path
# is masked, the flags around it are part of what is asserted.
argv() { sed -E 's# --mcp-config [^ ]*/mcp\.empty$# --mcp-config <empty>#' "$T/claude.argv"; }
run claude explore 'private Claude prompt' 'locate code'
is "$(argv)" '-p --model sonnet --effort low --permission-mode plan --permission-prompts none --strict-mcp-config --mcp-config <empty>' 'Claude explore selects Sonnet in plan mode, with no MCP server it was not given'
is "$(cat "$T/claude.stdin")" 'private Claude prompt' 'Claude receives the prompt only on stdin'
grep -Fq 'provider=claude model=sonnet role=explore task=locate code' "$T/err" && pass 'Claude banner names provider, model, role and task' || fail 'Claude banner is visible'
! grep -Fq 'private Claude prompt' "$T/claude.argv" "$T/err" && pass 'Claude prompt is absent from argv and banner' || fail 'Claude prompt leaked'

run codex implement 'private Codex prompt' 'implement parser'
is "$(cat "$T/codex.argv")" 'exec --model gpt-5.6-terra --sandbox workspace-write --approve-for-me -' 'Codex implement selects the strongest implement model with bounded writes'
is "$(cat "$T/codex.stdin")" 'private Codex prompt' 'Codex receives the prompt only on stdin'
grep -Fq 'provider=codex model=gpt-5.6-terra role=implement' "$T/err" && pass 'Codex banner and invocation agree on the model' || fail 'Codex model is not visible'

# agy never runs "as before": a bare agy is the real home, the primary account,
# which is never used automatically. With fleet not answering (the failing stub
# above) the arm is unavailable; the routed path is test/fleet/arm.sh's.
run agy review 'private agy prompt' 'review diff' && rc=0 || rc=$?
is "$rc" 4 'agy with no routed answer is unavailable (exit 4)'
[ ! -e "$T/agy.argv" ] && pass 'and agy never ran on the real home' || fail 'agy ran bare'
grep -Fq 'needs a routed answer' "$T/err" && pass 'and one line says what it needs' || fail 'agy refusal is unclear'

run fm summarise 'private fm prompt' 'summarise note'
is "$(cat "$T/fm-task.argv")" 'summarise' 'fm uses the constrained wrapper'
is "$(cat "$T/fm-task.stdin")" 'private fm prompt' 'fm-task receives the prompt only on stdin'

# The tier comes from model-brain.json, not from a table in agent-arm.
jq '.claude.tiers.explore.model = "claude-sonnet-9"' "$ROOT/model-brain.json" > "$T/ranking.json"
printf 'x' | PATH="$T/bin:$PATH" AGENT_ARM_TEST_DIR="$T" MODEL_BRAIN_FILE="$T/ranking.json" \
  bash "$ARM" --label ranked claude explore >/dev/null 2>&1
is "$(argv)" '-p --model claude-sonnet-9 --effort low --permission-mode plan --permission-prompts none --strict-mcp-config --mcp-config <empty>' 'the explore tier is read from model-brain.json'

PATH="$T/bin:$PATH" AGENT_ARM_TEST_DIR="$T" bash "$ARM" --list >"$T/list"
grep -q $'codex\tavailable\texplore=gpt-5.6-luna implement=gpt-5.6-terra review=gpt-6-luna trivial=gpt-6-luna' "$T/list" && pass 'list exposes exact available arm routing' || fail 'list omits model routing'

PATH="/usr/bin:/bin" bash "$ARM" --label unavailable codex explore >"$T/missing.out" 2>"$T/missing.err" && rc=0 || rc=$?
is "$rc" 4 'missing personal-only provider has a stable fallback exit code'
grep -Fq 'choose another listed arm' "$T/missing.err" && pass 'missing provider explains the fallback' || fail 'missing provider does not explain fallback'

grep -q $'^claude\t.*review=opus .*(declared: the router did not answer)$' "$T/list" && pass 'with no router the list says these are the declared tiers' || fail 'an unrouted list passes itself off as the route'

# `fleet route` exits 1 both when no login has a model for a role and when it
# failed. The list tells them apart, role by role, and goes on asking.
cp "$T/bin/fleet" "$T/fleet.failing"
cat > "$T/bin/fleet" <<'STUB'
#!/bin/sh
case "$*" in
  *"--role review"*) printf '{"tool":null,"no_candidate":true,"reason":"no candidate for role review"}\n'; exit 1 ;;
  *"--role implement"*) exit 1 ;;
esac
printf '{"tool":"claude","model":"opus","fallbacks":[{"tool":"codex","model":"gpt-x"}]}\n'
STUB
PATH="$T/bin:$PATH" AGENT_ARM_TEST_DIR="$T" bash "$ARM" --list >"$T/list2"
is "$(grep '^claude' "$T/list2" | cut -f3-)" 'explore=opus implement=sonnet review=none trivial=opus (declared, the router did not answer for: implement)' 'no candidate is none, a failure is the declared tier for that role alone'
is "$(grep '^codex' "$T/list2" | cut -f3-)" 'explore=gpt-x implement=gpt-5.6-terra review=none trivial=gpt-x (declared, the router did not answer for: implement)' '...and the next provider is still asked'
cp "$T/fleet.failing" "$T/bin/fleet"

escape_label="title${ESC:-$'\033'}]52;clipboard"
printf 'unused' | PATH="$T/bin:$PATH" bash "$ARM" --label "$escape_label" codex explore >"$T/control.out" 2>"$T/control.err" && rc=0 || rc=$?
is "$rc" 2 'terminal control sequences are rejected in labels'
grep -Fq 'printable ASCII only' "$T/control.err" && pass 'unsafe-label error is explicit' || fail 'unsafe-label error is unclear'

printf '%s checks, %s failures\n' "$ok" "$bad"
[ "$bad" -eq 0 ]
