#!/usr/bin/env bash
# scripts/model-brain.sh against stubbed providers: the best available brain
# wins, an unavailable or retired candidate is skipped, the cache is honoured
# (and re-resolves when the ranking or the catalog changes), and an unreadable
# catalog or a silent probe keeps the owner's first candidate.
#
#   bash test/model-brain/resolver.sh
#
# Most of it runs against test/model-brain/legacy-ranking.json, the ranking as
# it stood before the fleet work: every id literal, so the probe, catalog and
# log logic is checked against names this file can predict. The shipped
# model-brain.json names no codex or agy model and holds aliases for Claude;
# the last sections here run it against a real `fleet` and a scratch inventory.
#
# Offline and side-effect-free: HOME, the cache, both Claude config dirs, the
# Codex catalog and the agy log directory all live under mktemp -d, and the
# Claude binary is a stub named by absolute path (MODEL_BRAIN_CLAUDE_BIN), so
# the real `claude` is never reached. Nothing here runs codex or agy at all:
# the resolver never does either.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MB="$W/scripts/model-brain.sh"
LEGACY="$W/test/model-brain/legacy-ranking.json"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { [ "$1" = "$2" ] && ok "$3" || bad "$3 (got: $1, want: $2)"; }

mkdir -p "$T/bin" "$T/home" "$T/cfgA" "$T/cfgB" "$T/agylog"
# The stub answers like Claude Code 2.1.283: an id in STUB_OK answers as
# itself; any other id answers on the fallback model with exit 0 (the silent
# fallback that makes exit status worthless) and the CLI's
# "[claude-code:unrecognized_model]" on stderr, unless it is in STUB_BUSY
# (answered on the fallback with no marker: an overloaded model); a config dir
# in STUB_SILENT, or an id in STUB_TIMEOUT, answers nothing at all. Every call
# is logged with the flags that matter.
cat > "$T/bin/claude" <<'STUB'
#!/usr/bin/env bash
model=""; mcp=""; flags=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --model) model="$2"; shift ;;
    --mcp-config) mcp="$2"; shift ;;
    --strict-mcp-config|--safe-mode|--no-session-persistence|-p) flags="$flags $1" ;;
  esac
  shift
done
printf '%s|%s|%s|%s\n' "$CLAUDE_CONFIG_DIR" "$model" "$flags" "$(cat "$mcp" 2>/dev/null | tr -d ' \n')" >> "$STUB_LOG"
sleep "${STUB_SLEEP:-0}"
case " ${STUB_SILENT:-} " in *" ${CLAUDE_CONFIG_DIR:-} "*) exit 1 ;; esac
case " ${STUB_TIMEOUT:-} " in *" $model "*) exit 1 ;; esac
# STUB_ALIAS="opus=claude-opus-5-5": an alias in STUB_OK answers as the id it
# resolves to, with the [1m] suffix the status line shows.
id="$model"
for kv in ${STUB_ALIAS:-}; do [ "${kv%%=*}" = "$model" ] && id="${kv#*=}[1m]"; done
case " ${STUB_OK:-} " in
  *" $model "*) printf '{"type":"result","is_error":false,"result":"OK","modelUsage":{"%s":{}}}\n' "$id" ;;
  *) printf '{"type":"result","is_error":false,"result":"OK","modelUsage":{"claude-opus-4-8":{}}}\n'
     case " ${STUB_BUSY:-} " in *" $model "*) ;; *) printf '[claude-code:unrecognized_model] {"model":"%s"}\n' "$model" >&2 ;; esac ;;
esac
STUB
chmod +x "$T/bin/claude"
export STUB_LOG="$T/claude.calls"

run() { # run <args...>: the resolver in the scratch world, stdout only
  local extra=()
  extra+=("MODEL_BRAIN_FILE=${RANKING:-$LEGACY}")
  [ -z "${NOW:-}" ] || extra+=("MODEL_BRAIN_NOW=$NOW")
  env HOME="$T/home" MODEL_BRAIN_CACHE_DIR="$T/cache" MODEL_BRAIN_CLAUDE_BIN="$T/bin/claude" \
    MODEL_BRAIN_CLAUDE_CONFIG_DIRS="$T/cfgA
$T/cfgB" \
    MODEL_BRAIN_CODEX_CATALOG="$T/catalog.json" MODEL_BRAIN_AGY_LOG_DIR="$T/agylog" \
    MODEL_BRAIN_AGY_SETTINGS="$T/agy-settings.json" \
    ${extra[@]+"${extra[@]}"} bash "$MB" "$@" </dev/null 2>"$T/err"
}
cat > "$T/base.toml" <<'TOML'
# fills every @model-brain:<key>@ below
model = "@model-brain:brain@"
model_reasoning_effort = "@model-brain:effort@"
[agents]
default_subagent_model = "@model-brain:subagent@"
default_subagent_reasoning_effort = "@model-brain:subagent.effort@"
TOML
calls() { [ -f "$STUB_LOG" ] && wc -l < "$STUB_LOG" | tr -d ' ' || echo 0; }
reset() { rm -rf "$T/cache"; : > "$STUB_LOG"; }

# ── claude ───────────────────────────────────────────────────────────────────
reset
export STUB_OK="claude-opus-5-5 claude-fable-5-1 claude-opus-5"
r=$(run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-opus-5-5 "claude: the owner's first candidate wins when it answers"
is "$(jq -c '.claude.fallback' <<< "$r")" '["claude-fable-5-1","claude-opus-5"]' "claude: every other available candidate becomes fallbackModel, in rank order"
is "$(jq -r '.claude.verified' <<< "$r")" true "claude: a probe that named the id counts as verified"
line=$(head -1 "$STUB_LOG")
case "$line" in *"--strict-mcp-config"*"|{\"mcpServers\":{}}") ok "claude: the probe passes --strict-mcp-config with an EMPTY server list" ;;
  *) bad "claude: probe flags were: $line" ;; esac
case "$line" in *"--safe-mode"*"--no-session-persistence"*|*"--no-session-persistence"*"--safe-mode"*) ok "claude: the probe runs with no hooks and writes no transcript" ;;
  *) bad "claude: probe is missing --safe-mode or --no-session-persistence: $line" ;; esac

reset
export STUB_OK="claude-fable-5-1 claude-opus-5"
r=$(run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-fable-5-1 "claude: an id answered on the fallback model is unavailable, the next one wins"
is "$(jq -r '.claude.candidates[0].status' <<< "$r")" unavailable "claude: the silent-fallback answer is recorded as unavailable, not trusted"
is "$(jq -c '.claude.fallback' <<< "$r")" '["claude-opus-5"]' "claude: an unavailable candidate is not offered as a fallback either"

reset
jq '.claude.retired = ["claude-opus-5-5"]' "$LEGACY" > "$T/retired.json"
export STUB_OK="claude-opus-5-5 claude-fable-5-1 claude-opus-5"
r=$(RANKING="$T/retired.json" run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-fable-5-1 "claude: a retired id is skipped even though it would answer"
grep -q '|claude-opus-5-5|' "$STUB_LOG" && bad "claude: a retired id was probed" || ok "claude: a retired id is never probed"

# Cache: the second resolve makes no probe; --refresh does; a ranking edit does.
reset
export STUB_OK="claude-opus-5-5 claude-fable-5-1 claude-opus-5"
run resolve claude >/dev/null; n1=$(calls)
run resolve claude >/dev/null; n2=$(calls)
is "$n2" "$n1" "cache: a fresh answer is reused with no probe"
run --refresh resolve claude >/dev/null; n3=$(calls)
[ "$n3" -gt "$n2" ] && ok "cache: --refresh probes again" || bad "cache: --refresh did not probe ($n2 -> $n3)"
jq '.claude.brain |= reverse' "$LEGACY" > "$T/reordered.json"
r=$(RANKING="$T/reordered.json" run resolve claude); n4=$(calls)
[ "$n4" -gt "$n3" ] && ok "cache: editing the ranking re-resolves at once" || bad "cache: a stale answer survived a ranking edit"
is "$(jq -r '.claude.brain' <<< "$r")" claude-opus-5 "cache: the re-resolve follows the edited order"
n5=$(calls)
NOW=$(( $(date +%s) + 90000 )) run resolve claude >/dev/null; n6=$(calls)
[ "$n6" -gt "$n5" ] && ok "cache: an answer older than 24 h is re-probed" || bad "cache: a day-old answer was reused"

# Identities: a dir that answers nothing is passed over for the next.
reset
export STUB_SILENT="$T/cfgA"
r=$(run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-opus-5-5 "claude: a silent identity is passed over and the next one decides"
is "$(grep -c "^$T/cfgA|" "$STUB_LOG")" 1 "claude: one silent probe ends that identity's turn (no timeout per candidate)"
case "$(jq -r '.claude.evidence' <<< "$r")" in *cfgB*) ok "claude: evidence names the identity that answered" ;; *) bad "claude: evidence does not name cfgB" ;; esac

# The default identity is probed with CLAUDE_CONFIG_DIR UNSET: set even to
# exactly ~/.claude it selects another Keychain item and reads as logged out.
reset; mkdir -p "$T/home/.claude"
env HOME="$T/home" MODEL_BRAIN_CACHE_DIR="$T/cache" MODEL_BRAIN_CLAUDE_BIN="$T/bin/claude" \
  MODEL_BRAIN_CLAUDE_CONFIG_DIRS="$T/home/.claude" CLAUDE_CONFIG_DIR="$T/home/.claude" \
  bash "$MB" resolve claude </dev/null >/dev/null 2>&1
is "$(head -1 "$STUB_LOG" | cut -d'|' -f1)" "" "claude: ~/.claude is probed with CLAUDE_CONFIG_DIR unset"

# Nobody answers: keep the first candidate, say so, cache it for an hour only.
reset
export STUB_SILENT="$T/cfgA $T/cfgB"
r=$(run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-opus-5-5 "claude: with no answer anywhere the owner's first candidate is kept"
is "$(jq -r '.claude.verified' <<< "$r")" false "claude: ...and marked not verified"
is "$(jq -r '.ttl' "$T/cache/claude.json")" 3600 "claude: an unverified answer is cached for an hour, not a day"
unset STUB_SILENT

# A later probe that times out keeps what the earlier ones proved.
reset; export STUB_OK="claude-fable-5-1" STUB_TIMEOUT="claude-opus-5"
r=$(run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-fable-5-1 "claude: a timeout on a later candidate does not undo an earlier 'unavailable'"
is "$(jq -r '.claude.candidates[2].status' <<< "$r")" unknown "claude: ...the timed-out one is unknown"
unset STUB_TIMEOUT

# An overloaded brain answers on the fallback WITHOUT the unrecognized marker.
reset; export STUB_OK="claude-fable-5-1 claude-opus-5" STUB_BUSY="claude-opus-5-5"
r=$(run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-opus-5-5 "claude: an overloaded brain keeps its rank (unknown, not unavailable)"
is "$(jq -r '.claude.candidates[0].status' <<< "$r")" unknown "claude: ...recorded as unknown"
unset STUB_BUSY

# Every candidate proved unavailable: no brain, and the overlay leaves model alone.
reset; export STUB_OK=""
r=$(run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" null "claude: nothing available means no brain, not a refused one"
is "$(run claude-settings)" '{"env":{"CLAUDE_CODE_SUBAGENT_MODEL":"sonnet"}}' "claude-settings: no brain merges no model and no fallbackModel"
export STUB_OK="claude-opus-5-5 claude-fable-5-1 claude-opus-5"

# The cache key holds the identities in probe order (review round 2, L4): an
# answer probed with another identity first is not reused, the same order is.
reset
run resolve claude >/dev/null; n1=$(calls)
env HOME="$T/home" MODEL_BRAIN_CACHE_DIR="$T/cache" MODEL_BRAIN_CLAUDE_BIN="$T/bin/claude" \
  MODEL_BRAIN_CLAUDE_CONFIG_DIRS="$T/cfgB
$T/cfgA" bash "$MB" resolve claude </dev/null >/dev/null 2>&1; n2=$(calls)
[ "$n2" -gt "$n1" ] && ok "cache: an answer probed with another identity first is not reused" || bad "cache: the other identity order reused the answer ($n1 -> $n2)"
head -n "$((n1 + 1))" "$STUB_LOG" | tail -1 | grep -q "^$T/cfgB|" && ok "cache: ...and the re-probe starts with that identity" || bad "cache: the re-probe did not start with cfgB"
run resolve claude >/dev/null; n3=$(calls); run resolve claude >/dev/null
is "$(calls)" "$n3" "cache: the same identity order reuses its answer"

# One probe at a time (review round 2, L4): a resolve that starts while
# another is probing waits for it and answers from what it cached.
reset
STUB_SLEEP=1 run resolve claude > "$T/first.out" & first=$!
n=0; while [ "$n" -lt 50 ] && [ ! -L "$T/cache/claude.probe.lock" ]; do sleep 0.1; n=$((n + 1)); done
[ -L "$T/cache/claude.probe.lock" ] && ok "probe lock: the first resolve holds it" || bad "probe lock: never taken"
second=$(STUB_SLEEP=1 run resolve claude)
wait "$first"
is "$(calls)" 3 "probe lock: the second resolve probed nothing (3 probes, the first run's)"
is "$(jq -c '.claude.brain' <<< "$second")" '"claude-opus-5-5"' "probe lock: the second resolve answers from the first one's cache"
[ ! -e "$T/cache/claude.probe.lock" ] && [ ! -L "$T/cache/claude.probe.lock" ] && ok "probe lock: released afterwards" || bad "probe lock: left behind"
# A lock whose owner is gone is no reason to wait: reclaimed, probed.
reset; mkdir -p "$T/cache"; ln -s 999999 "$T/cache/claude.probe.lock"
s=$SECONDS; run resolve claude >/dev/null; took=$((SECONDS - s))
is "$(calls)" 3 "probe lock: a dead owner's lock is reclaimed and the probe runs"
# (the wait would be the probe loop's worst case, 240 s)
[ "$took" -le 10 ] && ok "probe lock: ...without waiting (${took}s)" || bad "probe lock: waited ${took}s on a dead owner"

# The bound a caller puts around a resolve (switch-warm): a wait for another
# run's probe plus a probe of its own -- 2 x (1 + 3) x 60 s + 30 s.
is "$(MODEL_BRAIN_PROBE_TIMEOUT=60 run claude-bound)" 510 "claude-bound: two identities, three candidates, 60 s a probe"
is "$(MODEL_BRAIN_PROBE_TIMEOUT=10 RANKING="$T/retired.json" run claude-bound)" 110 "claude-bound: follows the probe timeout and the ranking"

# ── codex ────────────────────────────────────────────────────────────────────
catalog() { # catalog <jq filter over the fixture>
  jq "$1" > "$T/catalog.json" <<'JSON'
{"fetched_at":"2026-09-25T23:16:20Z","models":[
 {"slug":"gpt-6-astra","visibility":"list","upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]},
 {"slug":"gpt-6-sol","visibility":"list","upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"}]},
 {"slug":"gpt-5.6-sol","visibility":"list","upgrade":null,"default_reasoning_level":"low","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"}]},
 {"slug":"gpt-5.6-terra","visibility":"list","upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"}]},
 {"slug":"gpt-5.6-luna","visibility":"list","upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"}]}
]}
JSON
}
reset; catalog .
r=$(run resolve codex)
is "$(jq -r '.codex.brain' <<< "$r")" gpt-6-astra "codex: the first listed candidate wins"
is "$(jq -r '.codex.effort' <<< "$r")" medium "codex: the declared effort is kept when the model supports it"
is "$(jq -r '.codex.tiers.review.status' <<< "$r")" available "codex: a tier model is checked against the same catalog"

reset; catalog 'del(.models[0])'
r=$(run resolve codex)
is "$(jq -r '.codex.brain' <<< "$r")" gpt-6-sol "codex: a candidate missing from the catalog is skipped"

reset; catalog '.models[0].visibility = "hide"'
is "$(run get codex brain)" gpt-6-sol "codex: a hidden model is not a brain"

reset; catalog '.models[0].upgrade = {"model":"gpt-6-sol","retirement_at":"2026-09-01T00:00:00Z"}'
r=$(run resolve codex)
is "$(jq -r '.codex.brain' <<< "$r")" gpt-6-sol "codex: a model past its retirement_at is skipped"
is "$(jq -r '.codex.candidates[0].status' <<< "$r")" retired "codex: ...and recorded as retired"
reset; catalog '.models[0].upgrade = {"model":"gpt-6-sol","retirement_at":"2099-01-01T00:00:00Z"}'
is "$(run get codex brain)" gpt-6-astra "codex: a retirement still in the future does not skip it yet"

reset; catalog '.models[0].supported_reasoning_levels = [{"effort":"low"}] | .models[0].default_reasoning_level = "low"'
is "$(run get codex effort)" low "codex: an unsupported effort falls back to the model's own default"

reset; catalog '.models |= map(.upgrade = {"retirement_at":"2026-01-01T00:00:00Z"})'
r=$(run resolve codex)
is "$(jq -r '.codex.brain' <<< "$r")" null "codex: every candidate retired means no brain"
# No available model still writes the floor, minus the two lead-model keys
# (2026-10-26: refusing cost the personal Mac its whole config.toml, MCP servers and all).
out=$(run codex-toml "$T/base.toml" 2>/dev/null); rc=$?
is "$rc" 0 "codex-toml: no available model still writes the floor"
printf '%s\n' "$out" | grep -qE '^(model|model_reasoning_effort) = ' && bad "codex-toml: a lead-model key was written with no model to fill it" || ok "codex-toml: ...without model or model_reasoning_effort, so codex picks its default"
printf '%s\n' "$out" | grep -qx 'default_subagent_model = "gpt-5.6-terra"' && ok "codex-toml: ...and still fills the subagent tier" || bad "codex-toml: subagent key not filled without a brain"
printf '%s\n' "$out" | grep -v '^#' | grep -q '@model-brain:' && bad "codex-toml: a placeholder survived without a brain" || ok "codex-toml: ...and no placeholder survives"

reset; catalog '.models |= map(.visibility = "hide")'
is "$(run get codex brain)" "" "codex: candidates the catalog hides are never written back"

reset; catalog '.models[0].upgrade = {"retirement_at":"2026-01-01T00:00:00+00:00"} | .models += [{"slug":null}]'
is "$(run get codex brain)" gpt-6-sol "codex: an offset timestamp and a null slug are read, not fatal"

reset; rm -f "$T/catalog.json"
r=$(run resolve codex)
is "$(jq -r '.codex.brain' <<< "$r")" gpt-6-astra "codex: no catalog keeps the owner's first candidate"
is "$(jq -r '.codex.verified' <<< "$r")" false "codex: ...and says it is not verified"
reset; printf 'not json' > "$T/catalog.json"
is "$(run get codex brain)" gpt-6-astra "codex: an unparseable catalog falls back the same way"

reset; catalog .
run resolve codex >/dev/null
catalog 'del(.models[0])'; touch -t 203001010000 "$T/catalog.json"
is "$(run get codex brain)" gpt-6-sol "cache: a new codex catalog re-resolves without waiting a day"

# ── agy ──────────────────────────────────────────────────────────────────────
reset; rm -rf "$T/agylog"; mkdir -p "$T/agylog"
r=$(run resolve agy)
is "$(jq -r '.agy.brain' <<< "$r")" "Gemini 3.1 Pro (High)" "agy: no log keeps the first candidate"
is "$(jq -r '.agy.verified' <<< "$r")" false "agy: ...unverified"

reset
cat > "$T/agylog/cli-20260926_041427.log" <<'LOG'
I0926 04:14:52.545261     530 model_resolver.go:116] model alias "gemini-3.1-pro-high" resolved to "Gemini 3.8 Flash (High)"
I0926 04:14:52.545261     530 model_resolver.go:116] model alias "Gemini 3.1 Pro (High)" resolved to "Gemini 3.8 Flash (High)"
LOG
r=$(run resolve agy)
is "$(jq -r '.agy.brain' <<< "$r")" gemini-3.1-pro "agy: a candidate the log shows remapped to another base model is skipped"
is "$(jq -r '.agy.candidates[0].resolved_to' <<< "$r")" "Gemini 3.8 Flash (High)" "agy: ...with what agy actually ran"

reset
cat > "$T/agylog/cli-20260927_090000.log" <<'LOG'
I0927 09:00:00.000000       1 model_resolver.go:116] model alias "Gemini 3.1 Pro (High)" resolved to "Gemini 3.1 Pro (High)"
LOG
r=$(run resolve agy)
is "$(jq -r '.agy.brain' <<< "$r")" "Gemini 3.1 Pro (High)" "agy: a later log line for the same base overrides an earlier remap"
is "$(jq -r '.agy.verified' <<< "$r")" true "agy: a same-base resolution confirms the candidate"

reset
cat > "$T/agylog/cli-20260928_090000.log" <<'LOG'
I0928 model_resolver.go:116] model alias "Gemini 3.1 Pro (High)" resolved to "Gemini 3.8 Flash (High)"
I0928 model_resolver.go:116] model alias "gemini-3.1-pro" resolved to "Gemini 3.8 Flash (Medium)"
I0928 model_resolver.go:116] model alias "gemini-3.8-flash-high" resolved to "Gemini 3.9 Pro (High)"
LOG
is "$(run get agy brain)" "" "agy: every candidate remapped means no brain (settings keep their model)"
rm -f "$T/agylog/cli-20260928_090000.log"

reset; jq '.agy.retired = ["Gemini 3.1 Pro (High)", "gemini-3.1-pro"]' "$LEGACY" > "$T/agyretired.json"
is "$(RANKING="$T/agyretired.json" run get agy brain)" gemini-3.8-flash-high "agy: declared retirements are skipped whatever the log says"

# A label agy accepts or remaps with no alias line: what it ran decides.
reset; rm -f "$T"/agylog/*.log
printf '{"model":"Gemini 3.1 Pro (High)"}\n' > "$T/agy-settings.json"; touch -t 202609280800 "$T/agy-settings.json"
printf 'I0928 model_config_manager.go:327] Propagating selected model override to backend: label="Gemini 3.8 Flash (High)"\n' > "$T/agylog/cli-20260928_090000.log"
touch -t 202609280900 "$T/agylog/cli-20260928_090000.log"
r=$(run resolve agy)
is "$(jq -r '.agy.brain' <<< "$r")" gemini-3.1-pro "agy: a configured label that ran as another model is skipped"
reset
printf 'I0928 model_config_manager.go:327] Propagating selected model override to backend: label="Gemini 3.1 Pro (High)"\n' > "$T/agylog/cli-20260928_090000.log"
touch -t 202609280900 "$T/agylog/cli-20260928_090000.log"
r=$(run resolve agy)
is "$(jq -r '.agy.candidates[0].status' <<< "$r")" available "agy: a configured label that ran as itself is confirmed"
reset; touch -t 202609281000 "$T/agy-settings.json"
is "$(run get agy brain)" "Gemini 3.1 Pro (High)" "agy: a log older than the settings says nothing about the current model"
rm -f "$T/agy-settings.json" "$T"/agylog/*.log

# ── consumers ────────────────────────────────────────────────────────────────
reset; export STUB_OK="claude-opus-5-5 claude-fable-5-1 claude-opus-5"
o=$(run claude-settings)
is "$o" '{"model":"claude-opus-5-5","fallbackModel":["claude-fable-5-1","claude-opus-5"],"env":{"CLAUDE_CODE_SUBAGENT_MODEL":"sonnet"}}' "claude-settings: the overlay carries model, fallbackModel and the subagent default"

reset; catalog 'del(.models[0])'
out=$(run codex-toml "$T/base.toml")
printf '%s\n' "$out" | grep -qx 'model = "gpt-6-sol"' && ok "codex-toml: the resolved brain fills the model key" || bad "codex-toml: model key not filled"
printf '%s\n' "$out" | grep -qx 'default_subagent_model = "gpt-5.6-terra"' && ok "codex-toml: the subagent tier fills default_subagent_model" || bad "codex-toml: subagent key not filled"
printf '%s\n' "$out" | grep -v '^#' | grep -q '@model-brain:' && bad "codex-toml: a placeholder survived" || ok "codex-toml: no placeholder survives"

is "$(run get claude tier.review)" opus "get: a tier is read from the ranking"
is "$(run get agy tier.implement.effort)" medium "get: a tier's effort is read from the ranking"
n0=$(calls); run get claude tier.explore >/dev/null
is "$(calls)" "$n0" "get: reading a tier never probes"

jq '.codex.brain[0].model = "gpt\"; rm -rf ~"' "$LEGACY" > "$T/unsafe.json"
RANKING="$T/unsafe.json" run get codex brain >/dev/null && bad "an unsafe id in the ranking was accepted" || ok "an id that could escape TOML or sed is refused"


# ── the shipped file: aliases for Claude, selectors for Codex and agy ───────
SHIPPED="$W/model-brain.json"
is "$(jq -r '[.claude.brain[].model, .claude.tiers[].model] | map(test("^[a-z]+$")) | all' "$SHIPPED")" true "shipped: every Claude entry is a family alias"
is "$(jq -r '[(.codex, .agy) | .. | objects | select(has("model"))] | length' "$SHIPPED")" 0 "shipped: no codex or agy model is named"
is "$(jq -r '[(.codex, .agy) | .retired[]] | length' "$SHIPPED")" 0 "shipped: nothing is declared retired by id"

reset; export STUB_ALIAS="opus=claude-opus-5-5 fable=claude-fable-5-2" STUB_OK="opus fable"
r=$(RANKING="$SHIPPED" run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-opus-5-5 "alias: the brain is the id the alias answered with"
is "$(jq -c '.claude.fallback' <<< "$r")" '["claude-fable-5-2"]' "alias: the other alias's id is the fallback"
is "$(jq -r '.claude.candidates[0].alias' <<< "$r")" opus "alias: the alias the id came from is recorded"
is "$(jq -r '.claude.verified' <<< "$r")" true "alias: a probe that named a claude-opus id counts as verified"
is "$(RANKING="$SHIPPED" run claude-settings)" '{"model":"claude-opus-5-5","fallbackModel":["claude-fable-5-2"],"env":{"CLAUDE_CODE_SUBAGENT_MODEL":"sonnet"}}' "alias: the overlay carries ids, so the delegation guard can tell the brain from a delegate"
reset; export STUB_OK="fable"
r=$(RANKING="$SHIPPED" run resolve claude)
is "$(jq -r '.claude.brain' <<< "$r")" claude-fable-5-2 "alias: an alias the CLI does not know is unavailable, the next one wins"
reset; export STUB_SILENT="$T/cfgA $T/cfgB"
is "$(RANKING="$SHIPPED" run get claude brain)" opus "alias: with no answer anywhere the first alias is kept, unverified"
unset STUB_SILENT STUB_ALIAS; export STUB_OK="claude-opus-5-5 claude-fable-5-1 claude-opus-5"

# A real `fleet` over a scratch inventory: what `fleet rank` says becomes the
# codex and agy brain and tiers. The agy models are the shape `agy models`
# prints; the codex catalog is the shape codex writes.
F="$T/fleet"; mkdir -p "$F/cache" "$F/config" "$F/state" "$F/codexhome" "$F/bin"
cat > "$F/bin/agy" <<'STUB'
#!/bin/sh
case "$1" in
  --version) echo "agy 1.2.99" ;;
  models) printf 'Fetching available models...\n'
          for m in neon carbon argon; do for e in low medium high; do printf 'gemini-4-%s-%s\tGemini 4 %s (%s)\n' "$m" "$e" "$m" "$e"; done; done
          printf 'gemini-3.8-flash-high\tGemini 3.8 Flash (High)\n' ;;
esac
STUB
printf '#!/bin/sh\necho stub\n' > "$F/bin/codex"; printf '#!/bin/sh\necho stub\n' > "$F/bin/claude"
chmod +x "$F/bin/"*
cat > "$F/codexhome/models_cache.json" <<'JSON'
{"fetched_at":"2026-11-30T00:00:00Z","models":[
 {"slug":"gpt-6-luna","visibility":"list","priority":2,"upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]},
 {"slug":"gpt-5.6-terra","visibility":"list","priority":3,"upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]},
 {"slug":"gpt-5.6-luna","visibility":"list","priority":4,"upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]}
]}
JSON
# the variables that point `fleet` at the scratch world
FLEET_ENV=("FLEET_CACHE_DIR=$F/cache" "FLEET_CONFIG_DIR=$F/config" "FLEET_STATE_DIR=$F/state"
  "FLEET_AGY_BIN=$F/bin/agy" "FLEET_CODEX_BIN=$F/bin/codex" "FLEET_CLAUDE_BIN=$F/bin/claude"
  "FLEET_FM_BIN=$F/bin/none" "CODEX_HOME=$F/codexhome"
  # `fleet inventory collect` runs agy models only for a signed-in login: say it is
  # signed in (the probe is a keychain lookup, and HOME here is a scratch folder).
  "FLEET_SECURITY_BIN=/usr/bin/true")
env HOME="$T/home" "${FLEET_ENV[@]}" python3 "$W/scripts/fleet.py" inventory collect >/dev/null 2>&1
runf() { # run <args>: model-brain with the shipped file and the real fleet
  reset
  env HOME="$T/home" "${FLEET_ENV[@]}" MODEL_BRAIN_FLEET="${FLEET_CMD:-$W/scripts/fleet.py}" MODEL_BRAIN_FILE="${RANKING:-$SHIPPED}" \
    MODEL_BRAIN_CACHE_DIR="$T/cache" MODEL_BRAIN_CODEX_CATALOG="$F/codexhome/models_cache.json" \
    MODEL_BRAIN_AGY_LOG_DIR="$T/agylog" MODEL_BRAIN_AGY_SETTINGS="$T/agy-settings.json" \
    MODEL_BRAIN_CLAUDE_BIN="$T/bin/claude" bash "$MB" "$@" </dev/null 2>"$T/err"
}
is "$(runf get agy brain)" gemini-4-neon-high "agy: the brain is the best think model in the inventory, at its effort"
is "$(runf get agy fallback | head -1)" gemini-4-carbon-high "agy: the next ranked model is the fallback"
is "$(runf get agy tier.explore)" gemini-4-argon-low "agy: explore is the cheapest ranked model above the floor, at low effort"
is "$(runf get agy tier.implement)" gemini-4-carbon-medium "agy: a selector's effort picks that effort's id"
is "$(runf get agy tier.implement.effort)" medium "agy: ...and is the tier's effort"
is "$(runf get agy tier.review)" gemini-4-neon-high "agy: review is the strongest model by the review score"
is "$(runf get codex brain)" gpt-6-luna "codex: the brain is the best think model the catalog lists"
is "$(runf get codex effort)" medium "codex: the selector's effort is kept"
is "$(runf get codex tier.explore)" gpt-5.6-luna "codex: explore is the cheapest model, even below the floor"
is "$(runf get codex tier.subagent)" gpt-5.6-terra "codex: the subagent tier is the strongest implement model"
out=$(runf codex-toml "$T/base.toml")
printf '%s\n' "$out" | grep -qx 'model = "gpt-6-luna"' && ok "codex-toml: the brain fills the model key" || bad "codex-toml: model key not filled from fleet"
printf '%s\n' "$out" | grep -qx 'default_subagent_model = "gpt-5.6-terra"' && ok "codex-toml: the subagent tier fills its key" || bad "codex-toml: subagent key not filled from fleet"

# A rename in the inventory: the ids follow, nothing else notices.
jq 'if .tools.agy.models then .tools.agy.models |= map(.id |= sub("gemini-4-neon"; "gemini-5-neon") | .family |= sub("gemini-4-neon"; "gemini-5-neon")) else . end' \
  "$F/cache/inventory.json" > "$T/inv.json" && mv "$T/inv.json" "$F/cache/inventory.json"
is "$(runf get agy tier.explore)" gemini-4-argon-low "inventory rename: a tier the rename did not touch is unchanged"
is "$(runf get agy brain)" gemini-4-carbon-high "inventory rename: the renamed model is unranked, so the best ranked one is the brain"
env HOME="$T/home" "${FLEET_ENV[@]}" python3 "$W/scripts/fleet.py" inventory collect >/dev/null 2>&1

# Fleet cannot answer: no brain and no tiers, never a made-up one.
FLEET_CMD=/no/such/fleet
is "$(runf get agy brain)" "" "no fleet: agy has no brain, so its settings keep their model"
is "$(runf get agy tier.explore)" "" "no fleet: a tier with no model is empty"
out=$(runf codex-toml "$T/base.toml" 2>/dev/null); rc=$?
is "$rc" 0 "no fleet: codex-toml still writes the floor"
printf '%s\n' "$out" | grep -qE '^(model|model_reasoning_effort|default_subagent_model|default_subagent_reasoning_effort) = ' && bad "no fleet: a model key was written" || ok "no fleet: ...with no model key at all"
printf '%s\n' "$out" | grep -v '^#' | grep -q '@model-brain:' && bad "no fleet: a placeholder survived" || ok "no fleet: ...and no placeholder survives"
# A pin in the file is what remains, and is used as written.
jq '.agy.brain = [{"model": "pinned-model-high"}] + .agy.brain | .agy.tiers.trivial = {"model": "pinned-low", "effort": "low"}' "$SHIPPED" > "$T/pinned.json"
is "$(RANKING="$T/pinned.json" runf get agy brain)" pinned-model-high "pin: a literal entry is the brain when fleet cannot answer"
is "$(RANKING="$T/pinned.json" runf get agy tier.trivial)" pinned-low "pin: a literal tier is used as written"
FLEET_CMD=""

# A codex agent file takes the role's tier; with no tier the file's own model stays.
cat > "$T/agent.toml" <<'TOML'
name = "fleet-explorer"
model = "literal-model"
model_reasoning_effort = "low"
sandbox_mode = "read-only"
TOML
out=$(runf codex-agent "$T/agent.toml" explore)
printf '%s\n' "$out" | grep -qx 'model = "gpt-5.6-luna"' && ok "codex-agent: the role's tier replaces the model line" || bad "codex-agent: model line not replaced"
printf '%s\n' "$out" | grep -qx 'sandbox_mode = "read-only"' && ok "codex-agent: every other line is kept" || bad "codex-agent: another line changed"
FLEET_CMD=/no/such/fleet
is "$(runf codex-agent "$T/agent.toml" explore | grep '^model = ')" 'model = "literal-model"' "codex-agent: with no tier the file's own model is the fallback"
FLEET_CMD=""

# `show` names a session default and the unrouted tiers. It is not the model a
# routed run takes (measured 2026-12-27: it named opus while the router picked
# fable), so it has to say where that answer comes from.
out=$(runf show)
printf '%s\n' "$out" | grep -q 'fleet route' && ok "show: says a routed run's model comes from fleet route" || bad "show: does not say the router decides routed work"
printf '%s\n' "$out" | grep -qE '^[[:space:]]+tiers when unrouted: ' && ok "show: its tiers are named as the unrouted ones" || bad "show: its tiers read as the live ones"

printf '%s checks, %s failures\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
