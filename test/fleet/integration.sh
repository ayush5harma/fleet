#!/usr/bin/env bash
#
# One run through the REAL commands, end to end, with no FLEET_FAKE_* seam.
# Every package was built against stubs of the others; this is the one place
# they meet. The only stubs here are the outside tools (claude, codex, agy,
# agy-profile, fm-task, fm, security): fleet, model-brain, claude-launch,
# claude-task and agent-arm are the shipped scripts, over a scratch home, a
# scratch hive, fixtures in the shape each login's files really have, and a
# clock the test moves (FLEET_NOW).
#
#   bash test/fleet/integration.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
LAUNCH="$REPO/scripts/claude-launch.sh"
TASKSH="$REPO/scripts/claude-task.sh"
ARM="$REPO/scripts/agent-arm.sh"
GEN="$REPO/scripts/generate-mcp-config.sh"
W="$(cd "$(mktemp -d)" && pwd -P)"   # physical: commands that realpath a repo must agree with the test
trap 'rm -rf "$W"' EXIT
# The registry's personal host: mcp-registry.json gates servers to it by name,
# and this suite runs the real registry.
. "$REPO/test/lib/hosts.sh" || { echo "integration: the host registry could not be read (nix and jq are needed)" >&2; exit 1; }
pass=0; fail=0
ok()    { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad()   { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3' in: $2)" ;; *) ok "$1" ;; esac; }

# -- the world ----------------------------------------------------------------
REAL_HOME="$HOME"
H="$W/home"; FX="$W/fx"
HIVE="$W/drive/hive"   # a hive inside a Drive folder, which is what `fleet doctor` looks for
mkdir -p "$H" "$FX" "$W/bin" "$W/config" "$HIVE" "$W/drive/archive" "$W/repo"
for v in $(env | sed -n 's/^\(FLEET_FAKE_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
unset CLAUDE_CONFIG_DIR CLAUDE_SESSION_MODEL CLAUDE_PERSONAL_CONFIG_DIR XDG_CACHE_HOME XDG_STATE_HOME
export HOME="$H" FX
export AGY_STUB="$W/bin/agy"
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_HIVE_DIR="$HIVE" FLEET_PATHS_ENV="$W/paths.env" FLEET_HOST="$REG_PERSONAL"
export FLEET_FM_BIN="$W/bin/fm" FLEET_SECURITY_BIN="$W/bin/security" FLEET_CLAUDE_BIN="$W/bin/claude-usage"
export CLAUDE_TCC_ROOT="$W/no-such-claude-root"   # claude-tcc then answers the stub, never a real bundle
export SC_FLEET_BOUND=10                           # a real route is four short Python starts
printf 'SC_HIVE_DIR=%s\nSC_MY_DRIVE=%s\nSC_ARCHIVE_DIR=%s\nSC_HOST=%s\nSC_ROLE=personal\n' "$HIVE" "$W/drive" "$W/drive/archive" "$REG_PERSONAL" > "$W/paths.env"
T0=1800000000
export FLEET_NOW=$T0
if env | grep -q '^FLEET_FAKE_'; then bad "a FLEET_FAKE_* seam is set"; else ok "no FLEET_FAKE_* variable is set"; fi

# The outside tools. Each records what it was called with under $FX.
cat > "$W/bin/claude" <<'STUB'
#!/bin/sh
[ "$1" = "agents" ] && { printf '[]\n'; exit 0; }
[ "$1" = "--version" ] && { echo "2.1.999 (Claude Code)"; exit 0; }
n=$(( $(cat "$FX/claude.n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FX/claude.n"
{
  printf 'ARGV=%s\n' "$*"
  if [ "${CLAUDE_CONFIG_DIR+set}" = set ]; then printf 'CFG=%s\n' "$CLAUDE_CONFIG_DIR"; else printf 'CFG=UNSET\n'; fi
  printf 'SESSION_MODEL=%s\n' "${CLAUDE_SESSION_MODEL-UNSET}"
  printf 'PWD=%s\n' "$PWD"
} > "$FX/claude.$n.rec"
prev=""
for a in "$@"; do
  [ "$prev" = "--mcp-config" ] && cp "$a" "$FX/claude.$n.mcp" 2>/dev/null
  prev="$a"
done
# Only a print-mode run reads its prompt from stdin; a --bg dispatch must not wait on one.
case " $* " in *" -p "*) cat > "$FX/claude.$n.stdin" 2>/dev/null ;; esac
[ "$1" = "--bg" ] && printf 'started background session abc123def456\n'
spec="$(cat "$FX/claude.$n.spec" 2>/dev/null || echo '0|')"
rc="${spec%%|*}"; err="${spec#*|}"
[ -n "$err" ] && printf '%s\n' "$err" >&2
[ "$rc" = 0 ] && printf 'claude-result\n'
exit "$rc"
STUB
cat > "$W/bin/agy" <<STUB
#!/bin/sh
case "\$1" in
  --version) echo "agy 1.2.99" ;;
  models) echo "Fetching available models..."; cat "$W/agy-models.txt" ;;
  -p) printf 'HOME=%s\n' "\$HOME" >> "$FX/agy.usage-calls"; cat "$W/agy-usage.txt" ;;
  *) printf '%s\n' "\$*" >> "$FX/agy.other-calls" ;;
esac
STUB
# What `fleet quota collect` and `fleet inventory collect` run as claude: the refresh
# (`claude -p "/usage" ...`) records itself and fails, so a reading stays as the
# fixture wrote it, and `--version` answers. The stub above is the launchers' claude.
cat > "$W/bin/claude-usage" <<'STUB'
#!/bin/sh
[ "$1" = "--version" ] && { echo "2.1.999 (Claude Code)"; exit 0; }
printf 'CFG=%s ARGV=%s\n' "${CLAUDE_CONFIG_DIR-UNSET}" "$*" >> "$FX/usage-refresh.calls"
exit 1
STUB
printf '#!/bin/sh\necho "codex-cli 0.9.9"\n' > "$W/bin/codex"
printf '#!/bin/sh\nexit 0\n' > "$W/bin/fm"
printf '#!/bin/sh\nexit 0\n' > "$W/bin/security"
cat > "$W/bin/fm-task" <<'STUB'
#!/bin/sh
cat > "$FX/fm-task.stdin"; printf '%s\n' "$*" > "$FX/fm-task.argv"; echo "fm-result"
STUB
# `check` answers like the real one (a JSON object with --json); `run NAME -- models` and
# `run NAME -- -p /usage` (what the two collectors send) start the stub agy with HOME set
# to the account's declared home; any other `run` is agent-arm's, which reads the task.
cat > "$W/bin/agy-profile" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$FX/agy-profile.log"
case "$1" in
  check)
    [ -e "$FX/agy-check-slow" ] && { printf '{"name":"%s","ok":false,"reason":"timed-out"}\n' "$2"; exit 124; }
    case " $* " in *" --json "*) printf '{"name":"%s","ok":true,"reason":null,"shared_with":null}\n' "$2" ;; esac
    exit 0 ;;
  run)
    n="$2"
    case "$4" in
      models|-p)
        h=$(jq -r --arg n "$n" '[.agy[]? | select(.name == $n)][0].home // empty' "$FLEET_CONFIG_DIR/accounts.json")
        case "$h" in "~/"*) h="$HOME/${h#\~/}" ;; esac
        [ -n "$h" ] && HOME="$h"; export HOME
        shift 3
        exec "$AGY_STUB" "$@" ;;
    esac
    cat > "$FX/agy.stdin"; echo "agy-result"; exit 0 ;;
esac
STUB
# fleet is the real dispatcher; model-brain finds the fleet.py beside itself.
printf '#!/bin/sh\nexec python3 "%s" "$@"\n' "$FLEET" > "$W/bin/fleet"
# The shipped launchers, found by name the way a deployment finds them (`fleet spare
# run` starts `claude-task` from PATH).
printf '#!/bin/sh\nexec bash "%s" "$@"\n' "$TASKSH" > "$W/bin/claude-task"
chmod +x "$W/bin/"*
# The owner's own ~/.local/bin holds a deployed claude, claude-task and agent-arm: none of
# them may be reached from here, so that directory is taken off PATH.
CLEAN_PATH=""
for d in $(printf '%s' "$PATH" | tr ':' ' '); do
  case "$d" in "$REAL_HOME/.local/bin"|"$REAL_HOME/.local/bin/") ;; *) CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$d" ;; esac
done
export PATH="$W/bin:$CLEAN_PATH"
for t in claude codex agy fm-task agy-profile fleet claude-task; do
  case "$(command -v "$t")" in "$W/bin/$t") ;; *) bad "$t on PATH is $(command -v "$t"), not the stub of this test" ;; esac
done

cat > "$W/agy-models.txt" <<'TXT'
gemini-4-neon-high	Gemini 4 Neon (High)
gemini-4-neon-medium	Gemini 4 Neon (Medium)
gemini-4-neon-low	Gemini 4 Neon (Low)
gemini-4-carbon-high	Gemini 4 Carbon (High)
gemini-4-carbon-medium	Gemini 4 Carbon (Medium)
gemini-4-carbon-low	Gemini 4 Carbon (Low)
gemini-4-argon-high	Gemini 4 Argon (High)
gemini-4-argon-low	Gemini 4 Argon (Low)
claude-opus-5-5-high	Claude Opus 5.5 (High)
gpt-oss-120b-medium	GPT-OSS 120B (Medium)
TXT
mkdir -p "$H/.codex"
cat > "$H/.codex/models_cache.json" <<'JSON'
{"fetched_at":"2026-11-30T00:00:00Z","models":[
 {"slug":"gpt-6-luna","display_name":"GPT-6-Luna","visibility":"list","priority":2,"upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]},
 {"slug":"gpt-5.6-terra","display_name":"GPT-5.6-Terra","visibility":"list","priority":3,"upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"},{"effort":"high"}]}
]}
JSON

# What the flake renders into the config directory (fleet.nix and the wiring notes).
cat > "$W/config/accounts.json" <<'JSON'
{"claude": [{"name": "personal", "config_dir": "~/.claude-personal", "alias": "claude-personal", "automatic": true},
            {"name": "extended", "config_dir": "~/.claude", "alias": "claude-extended", "automatic": true}],
 "agy":    [{"name": "primary", "home": null, "alias": "agy-primary", "automatic": false},
            {"name": "secondary", "home": "~/.agy-profiles/secondary", "alias": "agy-secondary", "automatic": true}],
 "codex":  [{"name": "default", "automatic": true}]}
JSON
cp "$REPO/fleet-policy.json" "$W/config/policy.json"
cp "$REPO/fleet-roles.json" "$W/config/roles.json"
cp "$REPO/fleet-ranking.seed.json" "$W/config/ranking.seed.json"
# The committed registry with the test layer folded in: which ticket keys
# attach the tracker's server is a host's own (a layer's `signals`), so the
# shared file alone reads none.
# shellcheck source=test/lib/mcp-registry.sh
. "$REPO/test/lib/mcp-registry.sh"
layered_registry "$W/config/mcp-registry.json"
# The standing upkeep list, with its repositories pointed at the scratch one.
jq --arg r "$W/repo" '.entries |= map(.repo = $r)' "$REPO/fleet-upkeep.json" > "$W/config/upkeep.json"
mkdir -p "$H/.agy-profiles/secondary/.gemini/antigravity-cli"
: > "$H/.agy-profiles/secondary/.gemini/antigravity-cli/antigravity-oauth-token"

# The MCP catalogs the per-session file is merged from are the REAL generator's,
# for this host, in the scratch home (it reads no secret).
mkdir -p "$H/.claude"; printf '{}\n' > "$H/.claude.json"
SECRETS_ENC="$REPO/secrets.env.age" SC_PATHS_ENV="$W/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 \
  bash "$GEN" "$REG_PERSONAL" personal > "$W/gen.log" 2>&1
[ -f "$H/.config/system-config/mcp/claude/atlassian.json" ] && ok "setup: the generator wrote the MCP catalogs" || { bad "setup: no MCP catalogs"; sed 's/^/    /' "$W/gen.log" | head; }

git -C "$W/repo" init -q 2>/dev/null
git -C "$W/repo" remote add origin https://example.test/acme/login-app.git
gitc() { git -C "$W/repo" -c user.email=t@example.test -c user.name=t -c commit.gpgsign=false "$@"; }
gitc commit -q --allow-empty -m "first"

fl()  { python3 "$FLEET" "$@"; }
# route <args>: OUT is the JSON, RC the status. f <jq filter> reads OUT.
rt()  { OUT="$(fl route "$@" --json 2>"$W/route.err")"; RC=$?; }
f()   { printf '%s' "$OUT" | jq -r "$1"; }
at()  { export FLEET_NOW="$1"; }                       # move the clock
hours() { echo $((T0 + $1 * 3600)); }
# the accounts of `fleet quota show` as "tool/account:state ..." and of `order`
shown() { fl quota show --json | jq -r '[.accounts[] | "\(.tool)/\(.account):\(.state)"] | join(" ")'; }
ordered() { fl quota order --role "$1" ${2:+"$2"} | jq -r '[.accounts[] | "\(.tool)/\(.account)"] | join(" ")'; }

# -- fixtures in the shape each login's files really have -----------------------
# claude_fix <file> <five-hour used> <week used> <hours to the week's reset>
#            <fable share used or -> <extra usage on|off> [age of the reading, seconds]
# The reading is what Claude Code caches in the login's own global config file.
claude_fix() {
  python3 - "$@" <<'PY'
import datetime, json, os, sys
path, five, week, left, fable, extra = sys.argv[1:7]
age = int(sys.argv[7]) if len(sys.argv) > 7 else 120
now = int(os.environ["FLEET_NOW"])
iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000000+00:00")
reset_week = now + int(float(left) * 3600)
limits = [{"kind": "session", "percent": float(five), "scope": None}, {"kind": "weekly_all", "percent": float(week), "scope": None}]
if fable != "-":
    limits.append({"kind": "weekly_scoped", "percent": float(fable), "resets_at": iso(reset_week),
                   "scope": {"model": {"id": None, "display_name": "Fable"}, "surface": None}})
os.makedirs(os.path.dirname(path), exist_ok=True)
try:
    doc = json.load(open(path))   # the file also holds everything else Claude Code keeps in it
except (OSError, ValueError):
    doc = {"numStartups": 7}
doc["cachedUsageUtilization"] = {"fetchedAtMs": (now - age) * 1000, "utilization": {
    "five_hour": {"utilization": float(five), "resets_at": iso(now + 3 * 3600)},
    "seven_day": {"utilization": float(week), "resets_at": iso(reset_week)},
    "extra_usage": {"is_enabled": extra == "on"}, "limits": limits}}
json.dump(doc, open(path, "w"))
PY
}
# The personal login keeps its file inside its folder; the extended login, with
# CLAUDE_CONFIG_DIR unset, keeps it at ~/.claude.json (cmd_quota measured that).
personal() { claude_fix "$H/.claude-personal/.claude.json" "$@"; }
extended() { claude_fix "$H/.claude.json" "$@"; }
mkdir -p "$H/.claude-personal/sessions" "$H/.claude/sessions"
# agy prints what is LEFT. agy_fix <gemini week left %> <hours to its reset>
agy_fix() {
  python3 - "$1" "$2" <<'PY'
import datetime, os, sys
now = int(os.environ["FLEET_NOW"])
iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
left, hours = sys.argv[1], float(sys.argv[2])
rows = [("Gemini Models", "Weekly Limit Remaining", left + "%", iso(now + int(hours * 3600))),
        ("Gemini Models", "Five Hour Limit Remaining", "100%", iso(now + 3 * 3600)),
        ("Claude and GPT models", "Weekly Limit Remaining", "100%", "1970-01-01T00:00:00Z"),
        ("Claude and GPT models", "Five Hour Limit Remaining", "100%", "1970-01-01T00:00:00Z")]
print("\n".join("\t".join(r) for r in rows))
PY
}
# codex_fix <week used> <hours to its reset>: the usage meter's cached reading.
codex_fix() {
  mkdir -p "$H/.cache/usage-meter"
  python3 - "$1" "$2" "$H/.cache/usage-meter/codex-usage.json" <<'PY'
import json, os, sys
now = int(os.environ["FLEET_NOW"])
json.dump({"v": 3, "fetched_at": now - 90, "data": {"plan": "plus", "usage": {"rateLimits": {
    "primary": {"usedPercent": 5, "windowDurationMins": 300, "resetsAt": now + 3 * 3600},
    "secondary": {"usedPercent": float(sys.argv[1]), "windowDurationMins": 10080, "resetsAt": now + int(float(sys.argv[2]) * 3600)}}}}},
    open(sys.argv[3], "w"))
PY
}
# reading <personal week used> <extended week used>: the base reading, collected.
reading() {
  personal 24 "$1" 90 13 off
  extended 10 "$2" 60 - off
  agy_fix 80 100 > "$W/agy-usage.txt"
  codex_fix 60 70
  fl quota collect >/dev/null 2>&1
}
fxreset() { rm -f "$FX"/claude.* "$FX"/fm-task.* "$FX"/agy.stdin "$FX"/agy-profile.log; }
# launch <args>: claude-launch from the scratch repo; the stub claude records the call.
launch() {
  fxreset
  ( cd "$W/repo" && bash "$LAUNCH" "$@" </dev/null >"$W/out" 2>"$W/err" ); LRC=$?
}
lf() { grep "^$1=" "$FX/claude.1.rec" 2>/dev/null | head -1 | cut -d= -f2-; }
# arm <args>: agent-arm from the scratch repo; the task is $TASK on stdin.
BIG="$(head -c 20000 /dev/zero | tr '\0' x)"   # over agy's minimum task size: a small one is never sent there
# SPEC1, SPEC2 make the first and second claude call of the run end as "<status>|<stderr text>".
arm() {
  fxreset
  [ -n "${SPEC1:-}" ] && printf '%s\n' "$SPEC1" > "$FX/claude.1.spec"
  [ -n "${SPEC2:-}" ] && printf '%s\n' "$SPEC2" > "$FX/claude.2.spec"
  ( cd "$W/repo" && printf '%s' "${TASK:-fix the typo in the readme}" | bash "$ARM" "$@" >"$W/out" 2>"$W/err" ); ARC=$?
}
# task <args>: claude-task, which dispatches a background session through the stub claude.
task() {
  fxreset
  ( cd "$W/repo" && bash "$TASKSH" "$@" >"$W/out" 2>"$W/err" </dev/null ); TRC=$?
}

echo "=== a Mac whose collector has never run ==="
is "no reading file exists yet" "$(ls "$W/cache/quota.json" 2>/dev/null)" ""
launch --login auto -p hello
is "claude --login auto still starts Claude" "$LRC" "0"
is "...on the first declared login (the personal one)" "$(lf CFG)" "$H/.claude-personal"
has "...and says why: no reading exists yet" "$(cat "$W/err")" "no quota reading exists yet"
has "...with the model the router chose for a thinking session" "$(lf ARGV)" "--model fable --effort high"
launch --login extended -p hello
is "a named login starts with no reading too" "$LRC:$(lf CFG)" "0:UNSET"
task -r "$W/repo" "do the thing"
is "claude-task, delegated, with no reading: refused with status 3" "$TRC" "3"
has "...naming the command that reads the quota" "$(cat "$W/err")" "fleet quota collect"
task --over -r "$W/repo" "do the thing"
is "claude-task --over goes ahead: the person insisted" "$TRC" "0"
arm auto implement
is "agent-arm auto, with no reading: refused with status 4" "$ARC" "4"
has "...and the reason is the router's" "$(cat "$W/err")" "fleet quota collect"
is "...and no tool ran" "$(ls "$FX"/claude.*.rec 2>/dev/null | wc -l | tr -d ' ')" "0"
rt --role implement --delegated
is "fleet route, delegated, with no reading: status 3" "$RC" "3"

echo "=== the first collect: quota, inventory, ranking ==="
reading 24 62
fl quota collect >"$W/collect.out" 2>&1
has "quota collect reports every declared login" "$(cat "$W/collect.out")" "claude/personal: read"
is "all five declared logins have a record" "$(jq '.accounts | length' "$W/cache/quota.json")" "5"
is "the extended login was read from ~/.claude.json, the personal one from its own folder" \
  "$(jq -r '[.accounts[] | select(.tool == "claude") | .windows.week.used] | map(floor | tostring) | join(",")' "$W/cache/quota.json")" "24,62"
is "only the automatic secondary agy account was read, through agy-profile, under its profile home; the by-hand primary (real home) never was" \
  "$(sort -u "$FX/agy.usage-calls" | tr '\n' ' ')" "HOME=$H/.agy-profiles/secondary "
# The status line draws a word per login from this file without asking `fleet quota show`.
is "quota.json carries the state the status line reads" "$(jq -r '[.accounts[] | select(.tool == "claude") | .state] | join(" ")' "$W/cache/quota.json")" "catch-up on-pace"
is "quota show: the states at the pinned clock" "$(shown)" "claude/personal:catch-up claude/extended:on-pace agy/primary:blind agy/secondary:catch-up codex/default:on-pace"
is "quota show --json: the personal week's line is 40 at 90 hours to the reset" "$(fl quota show --json | jq -r '.accounts[0].line | floor')" "40"
is "quota order, delegated: the declared-automatic accounts, best first" "$(ordered implement --delegated)" "claude/personal agy/secondary claude/extended codex/default"
is "an agy account declared not automatic is never in the order" "$(fl quota order --role implement --delegated | jq -r '[.accounts[].account] | index("primary")')" "null"

fl inventory collect >"$W/inv.out" 2>&1; is "inventory collect succeeds" "$?" "0"
is "the inventory lists the four Claude aliases, from the roles file" "$(fl inventory show --json | jq -r '[.tools.claude.models[].id] | join(",")')" "fable,opus,sonnet,haiku"
is "...agy's models, from agy models" "$(fl inventory show --json | jq -r '.tools.agy.models | length')" "10"
is "...and never under the by-hand primary: no agy-profile call names it" "$(grep -c 'primary' "$FX/agy-profile.log")" "0"
is "...and agy models ran once, under the secondary's HOME" "$(grep -c '^run secondary -- models$' "$FX/agy-profile.log")" "1"
is "...Codex's, from its catalog" "$(fl inventory show --json | jq -r '[.tools.codex.models[].id] | join(",")')" "gpt-6-luna,gpt-5.6-terra"
is "...and the on-device model is there" "$(fl inventory show --json | jq -r '.tools.fm.available')" "true"
is "rank show: the best implement candidate is Claude's" "$(fl rank show --json --role implement | jq -r '.roles.implement.candidates[0].tool')" "claude"
is "...with the source of the score and its date" "$(fl rank show --json --role implement | jq -r '.roles.implement.candidates[0] | .source + " " + .date')" "Terminal-Bench 4.1 2026-11-30"
is "model-brain resolves Codex's tiers through fleet rank, from this inventory" "$(bash "$REPO/scripts/model-brain.sh" get codex tier.implement)" "$(fl rank show --json --role implement --tool codex | jq -r '[.roles.implement.candidates[] | select(.eligible and .ranked)][0] // .roles.implement.candidates[0] | .model')"
is "model-brain's agy tier is an id agy listed" "$(grep -c "^$(bash "$REPO/scripts/model-brain.sh" get agy tier.review)	" "$W/agy-models.txt")" "1"

echo "=== memory, profile and the per-session MCP file ==="
KEY="$(printf '%s' "$W/repo" | sed 's/[^A-Za-z0-9]/-/g')"
printf 'The login screen crashes when a background refresh leaves a nil session token.\n' \
  | fl memory add --project "$KEY" --name login-screen-crash --type project \
      --description "login screen crash: nil session token after a background refresh" >"$W/mem.out" 2>&1
is "fleet memory add writes one fact into the hive" "$?" "0"
is "...and one index line" "$(cat "$HIVE/memory/$KEY/MEMORY.md")" "- [login-screen-crash](login-screen-crash.md) - login screen crash: nil session token after a background refresh"
printf 'PROJ42X-4821: the login screen crashes with a nil session token\n' > "$W/task.txt"
PROFILE="$(fl profile --repo "$W/repo" --task-file "$W/task.txt" --json)"
is "fleet profile picks the server a Jira key names" "$(printf '%s' "$PROFILE" | jq -c '.mcp')" '["atlassian"]'
is "...and says which signal fired" "$(printf '%s' "$PROFILE" | jq -r '.matched[0].signal')" 'pattern:\bPROJ42X-\d+\b'
has "...and the memory line the ledger's index holds for this task" "$(printf '%s' "$PROFILE" | jq -r '.memory[0]')" "login-screen-crash"
is "a task about nothing in particular gets no server and no memory" "$(printf 'rename a variable\n' > "$W/t2.txt"; fl profile --repo "$W/repo" --task-file "$W/t2.txt" --json | jq -c '[.mcp, .memory]')" '[[],[]]'
fl mcp-config --client claude --servers atlassian --out "$W/session-mcp.json"
is "mcp-config merges the real generator's catalog entry under Claude's name" "$(jq -r '.mcpServers | keys | join(",")' "$W/session-mcp.json")" "atlassian-mcp-server"
is "...as a private file" "$(/usr/bin/stat -f '%Lp' "$W/session-mcp.json")" "600"
is "mcp-config for Codex: one override per server this host knows, on for the chosen one" "$(fl mcp-config --client codex --servers atlassian | grep -c '^mcp_servers.atlassian.enabled=true$')" "1"
fl mcp-config --client claude --servers nosuch --out "$W/none.json" 2>/dev/null; is "an unknown server is status 2 and writes nothing" "$?$(ls "$W/none.json" 2>/dev/null)" "2"

echo "=== route: interactive and delegated ==="
rt --role think --interactive --repo "$W/repo" --task-file "$W/task.txt"
is "interactive: Claude's best thinker on the login furthest behind its line" "$(f '.tool + " " + .account + " " + .model + " " + .effort')" "claude personal fable high"
is "...in the state the quota table gives it" "$(f '.state')" "catch-up"
is "...with the MCP servers the profile chose" "$(f '.mcp | join(",")')" "atlassian"
is "...the login's folder" "$(f '.config_dir')" "$H/.claude-personal"
is "...every fallback is Claude too" "$(f '[.fallbacks[].tool] | unique | join(",")')" "claude"
rt --role implement --delegated
is "delegated: the first login of the quota order, the cheapest model near the best" "$(f '.tool + " " + .account + " " + .model + " " + .effort')" "claude personal sonnet high"
is "...with fallbacks from other tools (Codex's models are under the implement floor)" "$(f '[.fallbacks[].tool] | unique | join(",")')" "agy,claude"
is "...never the agy account declared not automatic" "$(f '[.account, .fallbacks[].account] | index("primary")')" "null"
rt --role trivial
is "trivial: the on-device model first, no login spent" "$(f '.tool + " " + .model')" "fm system"

echo "=== agent-arm --list names what the router picks ==="
# Measured 2026-12-27: --list read model-brain.json and said review=opus while
# `fleet route --role review --delegated` picked fable. A listing that answers
# for itself drifts, so every cell is compared with the router's own answer.
LIST="$(cd "$W/repo" && bash "$ARM" --list 2>"$W/list.err")"
for tool in claude codex agy; do
  want=""
  for role in explore implement review trivial; do
    routed="$(fl route --role "$role" --delegated --repo "$W/repo" --prefer-tool "$tool" --json 2>/dev/null)"; src=$?
    case "$src" in
      0) m="$(printf '%s' "$routed" | jq -r --arg t "$tool" '[., (.fallbacks[]?)] | map(select(.tool == $t)) | .[0].model // "none"')" ;;
      3) m=hold ;;
      *) m="(route failed: $src)" ;;
    esac
    want="$want${want:+ }$role=$m"
  done
  is "--list, $tool: the router's model for every role" "$(printf '%s\n' "$LIST" | grep "^$tool" | cut -f3-)" "$want"
done
is "...and the review model is not the declared alias" "$(printf '%s\n' "$LIST" | grep -c '^claude.*review=fable')" "1"

echo "=== claude-launch: auto and each named login ==="
launch --login auto "PROJ42X-4821: the login screen crashes with a nil session token"
is "auto: starts Claude" "$LRC" "0"
is "auto: on the personal login (CLAUDE_CONFIG_DIR set to its folder)" "$(lf CFG)" "$H/.claude-personal"
has "auto: the model and effort of the router's answer" "$(lf ARGV)" "--model fable --effort high"
has "auto: the session carries only the router's MCP file" "$(lf ARGV)" "--strict-mcp-config"
is "auto: and that file holds the Jira server and nothing else" "$(jq -r '.mcpServers | keys | join(",")' "$FX/claude.1.mcp")" "atlassian-mcp-server"
has "auto: the prompt reaches Claude untouched, after the flags" "$(lf ARGV)" "PROJ42X-4821: the login screen crashes with a nil session token"
is "auto: the delegation guard is NOT told the router's alias (the status line's live id decides)" "$(lf SESSION_MODEL)" ""
has "auto: one line says which login and why" "$(cat "$W/err")" "personal login (catch-up)"
launch --login auto -p "rename a variable"
is "auto, a task that needs no server: strict and empty" "$(jq -c '.mcpServers' "$FX/claude.1.mcp")" "{}"
launch --login personal -p hello
is "personal: the variable set to ~/.claude-personal" "$LRC:$(lf CFG)" "0:$H/.claude-personal"
launch --login extended -p hello
is "extended: the variable UNSET, never ~/.claude" "$LRC:$(lf CFG)" "0:UNSET"
has "extended: the router still chose the model for it" "$(lf ARGV)" "--model fable"
launch --login extended --model sonnet -p hello
has "a model the caller named is kept" "$(lf ARGV)" "--model sonnet"
hasnt "...and the router's model and effort are not added to it" "$(lf ARGV)" "--effort"

echo "=== agent-arm: a routed run, its record, and the ranking that reads it ==="
arm auto implement
is "agent-arm auto implement succeeds and relays the result" "$ARC:$(cat "$W/out")" "0:claude-result"
is "...on the login the router chose (personal)" "$(lf CFG)" "$H/.claude-personal"
is "...lean: the router's model and effort, strict MCP, no prompts" "$(lf ARGV | sed 's#--mcp-config .*#--mcp-config FILE#')" \
  "-p --model sonnet --effort high --permission-mode auto --permission-prompts none --strict-mcp-config --mcp-config FILE"
is "...with the role's fixed preamble first and the task last" "$(head -1 "$FX/claude.1.stdin"):$(tail -1 "$FX/claude.1.stdin")" "$(head -1 "$REPO/scripts/lib/fleet-role-prompts/implement.md"):fix the typo in the readme"
RUNS="$(fl run list --json)"
is "fleet run list shows the run" "$(printf '%s' "$RUNS" | jq -r '.runs | length')" "1"
is "...with role, tool, account, model, effort and a clean exit" "$(printf '%s' "$RUNS" | jq -r '.runs[0] | [.role, .tool, .account, .model, .effort, .exit] | join(" ")')" "implement claude personal sonnet high 0"
is "...no servers, because the task named none" "$(printf '%s' "$RUNS" | jq -c '.runs[0].servers')" "[]"
arm fm summarise
is "agent-arm fm runs fm-task with the subcommand and the task alone, as before fleet" "$ARC:$(cat "$FX/fm-task.argv"):$(cat "$FX/fm-task.stdin")" "0:summarise:fix the typo in the readme"
is "...and the on-device run is recorded too, against no account" "$(fl run list --json | jq -r '.runs[-1] | [.role, .tool, .account, .model] | join(" ")')" "trivial fm none system"
for _ in 1 2 3; do
  fl run record --role implement --tool claude --account personal --model sonnet --effort high --duration 40 --exit 1 --checks fail >/dev/null
done
is "rank refresh reads those run records and demotes the model that keeps failing" "$(fl rank refresh)" "fleet: ranking rebuilt from the seed dated 2026-11-30 and 5 run records; 1 demotions"
is "...rank show says so for that role" "$(fl rank show --json --role implement | jq -c '.roles.implement.candidates[] | select(.family == "sonnet") | .demoted | [.runs, .failed, .penalty]')" "[3,3,15]"
rt --role implement --delegated
is "...and the route stops choosing it: the next cheapest model near the best" "$(f '.model')" "opus"
python3 -c "import sqlite3; c = sqlite3.connect('$W/state/ledger.db'); c.execute(\"DELETE FROM runs WHERE checks = 'fail'\"); c.commit()"
fl rank refresh >/dev/null
rt --role implement --delegated
is "with those records gone the model is back" "$(f '.model')" "sonnet"

echo "=== the spare queue, on the real quota order and the real slots ==="
fl spare add --repo "$W/repo" --name tidy-readme --prompt "tidy the readme" --json >"$W/spare.add"
is "spare add files an item" "$(jq -r '.status' "$W/spare.add")" "queued"
fl slot acquire --owner busy-1 --pid $$ >/dev/null; fl slot acquire --owner busy-2 --pid $$ >/dev/null
fxreset
SPARE="$(fl spare run --json)"
is "every heavy slot taken by another job: nothing starts" "$(printf '%s' "$SPARE" | jq -r '.started | length')" "0"
is "...and the reason is the slots" "$(printf '%s' "$SPARE" | jq -r '.stopped')" "no free heavy slot"
fl slot release --owner busy-1; fl slot release --owner busy-2
SPARE="$(fl spare run --json)"
is "with a slot free and personal in catch-up, spare run starts the queued item and then the standing upkeep" "$(printf '%s' "$SPARE" | jq -r '[.started[].name] | join(",")')" "tidy-readme,upkeep-repo-map"
is "...up to the heavy-slot cap" "$(printf '%s' "$SPARE" | jq -r '.stopped')" "the heavy slots are taken (2 of 2 running)"
is "...each through claude-task, a background session" "$(grep -c '^ARGV=--bg ' "$FX"/claude.*.rec | awk -F: '{s += $2} END {print s}')" "2"
is "...on the login the router chose for it (personal)" "$(lf CFG)" "$H/.claude-personal"
has "...with the router's model and effort, since the queue named none" "$(lf ARGV)" "--permission-mode auto --model sonnet --effort high"
is "...and the queue shows both running" "$(fl spare list --json | jq -r '[.queue[] | .status] | join(",")')" "running,running"
fl spare run --json | jq -r '.stopped' >"$W/spare2.out"
is "a second run while both run: the cap" "$(cat "$W/spare2.out")" "the heavy slots are taken (2 of 2 running)"

echo "=== findings ==="
printf 'the nil token comes from refreshSession() in AuthStore.swift\n' > "$W/note.md"
fl finding add --repo "$W/repo" --question "why does the login screen crash" --summary "a nil session token after a background refresh" --path "$W/note.md" --json >"$W/finding.out"
is "finding add records one, keyed by this commit" "$(jq -r '.commit' "$W/finding.out")" "$(git -C "$W/repo" rev-parse HEAD)"
is "fleet find answers a similar question with the note's path" "$(fl find "login screen crash" --repo "$W/repo" --json | jq -r '.findings[0].path')" "$W/note.md"
is "...not stale at the commit it was made at" "$(fl find "login screen crash" --repo "$W/repo" --json | jq -r '.findings[0].stale')" "false"
gitc commit -q --allow-empty -m "second"
is "...stale, and still listed, after the repository moved on" "$(fl find "login screen crash" --repo "$W/repo" --json | jq -r '.findings[0].stale')" "true"
is "...and found without naming the repository" "$(fl find "why does the login screen crash" --json | jq -r '.findings | length')" "1"

echo "=== the status line feeds the quota table ==="
STATUS_IN="{\"model\":{\"display_name\":\"Fable\"},\"workspace\":{\"current_dir\":\"$W/repo\"},\"rate_limits\":{\"five_hour\":{\"used_percentage\":30,\"resets_at\":$((T0 + 3 * 3600))},\"seven_day\":{\"used_percentage\":31,\"resets_at\":$(hours 90)}}}"
fl quota collect >/dev/null
statusline() { printf '%s' "$STATUS_IN" | CLAUDE_CONFIG_DIR="$H/.claude-personal" FLEET_BIN="$W/bin/fleet" bash "$REPO/scripts/claude-statusline.sh" >"$W/statusline.out" 2>&1; }
# A refresh reads the one-line state file the previous refresh built in the background (it
# costs a refresh nothing), so the word is on the second draw.
statusline
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -s "$W/cache/statusline-personal.json" ] && [ -s "$W/cache/statusline-state.personal" ] && break; sleep 0.25; done
statusline
has "the status line prints the fleet's word for the login in use, from quota.json" "$(cat "$W/statusline.out")" "fleet"
has "...and the word is the quota table's" "$(cat "$W/statusline.out")" "catch-up"
is "the status line handed its rate limits to fleet quota ingest-statusline" "$(jq -r '.week.used | floor' "$W/cache/statusline-personal.json" 2>/dev/null)" "31"
is "quota show now reads the login from the status line, not the older cache" "$(fl quota show --json | jq -r '.accounts[0] | .source + " " + (.windows.week.used | tostring)')" "statusline 31.0"
is "...and the state follows the new number (31 is no longer far enough behind the line)" "$(shown | cut -d' ' -f1)" "claude/personal:on-pace"
rm -f "$W/cache"/statusline-*; fl quota collect >/dev/null
is "with the status line's files gone the cache's reading is back" "$(shown | cut -d' ' -f1)" "claude/personal:catch-up"

echo "=== export and doctor, on a scratch hive in a scratch Drive ==="
export FLEET_ARCHIVE_BIN="$W/bin/archive-conversation"
printf '#!/bin/sh\necho 0\n' > "$FLEET_ARCHIVE_BIN"; chmod +x "$FLEET_ARCHIVE_BIN"
DOC="$(fl doctor --json)"; DRC=$?
is "doctor before any export: there are findings and runs that exist only on this Mac" "$(printf '%s' "$DOC" | jq -r '.checks[] | select(.id == "fleet-export") | .status')" "gap"
is "...so it exits non-zero" "$DRC" "1"
MONTH="$(date -u -r "$T0" +%Y-%m)"
EXP="$(fl export --json)"; ERC=$?
is "fleet export succeeds" "$ERC:$(printf '%s' "$EXP" | jq -r '.ok')" "0:true"
FINDINGS_N="$(fl finding list --json | jq '.findings | length')"
RUNS_N="$(fl run list --json | jq '.runs | length')"
HIST_N="$(wc -l < "$W/state/quota-history.jsonl" | tr -d ' ')"
is "it writes every finding the ledger lists, once" "$(printf '%s' "$EXP" | jq -r '.written.findings'):$(wc -l < "$HIVE/fleet/findings-$MONTH.jsonl" | tr -d ' ')" "$FINDINGS_N:$FINDINGS_N"
is "...every run record" "$(printf '%s' "$EXP" | jq -r '.written.runs'):$(wc -l < "$HIVE/fleet/runs-$MONTH.jsonl" | tr -d ' ')" "$RUNS_N:$RUNS_N"
# The clock is pinned, so every collect at it writes the same lines; the export writes each distinct line once.
HIST_N="$(sort -u "$W/state/quota-history.jsonl" | wc -l | tr -d ' ')"
is "...every distinct line of the quota history" "$(printf '%s' "$EXP" | jq -r '.written["quota-history"]'):$(wc -l < "$HIVE/fleet/quota-history-$MONTH.jsonl" | tr -d ' ')" "$HIST_N:$HIST_N"
is "...the finding as the ledger's own list prints it" "$(jq -r '.question + " | " + .path' "$HIVE/fleet/findings-$MONTH.jsonl")" "why does the login screen crash | $W/note.md"
is "...the run record with its role and tool" "$(jq -r 'select(.role == "implement") | .role + " " + .tool' "$HIVE/fleet/runs-$MONTH.jsonl")" "implement claude"
fl export >"$W/export2.out"
has "a second export writes nothing new" "$(cat "$W/export2.out")" "nothing new"
is "...and the files did not grow" "$(wc -l < "$HIVE/fleet/findings-$MONTH.jsonl" | tr -d ' ') $(wc -l < "$HIVE/fleet/runs-$MONTH.jsonl" | tr -d ' ')" "$FINDINGS_N $RUNS_N"
fl finding add --repo "$W/repo" --question "where is the session token refreshed" --summary "refreshSession in AuthStore" --path "$W/note.md" >/dev/null
fl run record --role review --tool claude --account extended --model opus --effort high --duration 20 --exit 0 --checks pass >/dev/null
EXP="$(fl export --json)"
is "a finding and a run added at the same pinned second are each exported once, and only those" "$(printf '%s' "$EXP" | jq -c '.written | [.findings, .runs]')" "[1,1]"
is "...the run's check result survives the trip" "$(tail -1 "$HIVE/fleet/runs-$MONTH.jsonl" | jq -r '.checks_passed')" "true"
DOC="$(fl doctor --json)"; DRC=$?
is "doctor after the export: no gap" "$DRC:$(printf '%s' "$DOC" | jq -r '.gaps')" "0:0"
is "...the hive is in Drive and listable" "$(printf '%s' "$DOC" | jq -r '.checks[] | select(.id == "hive") | .status + " " + (.in_drive | tostring)')" "ok true"
is "...the export is fresh" "$(printf '%s' "$DOC" | jq -r '.checks[] | select(.id == "fleet-export") | .status')" "ok"
is "...the agy profile folder is outside every cloud folder" "$(printf '%s' "$DOC" | jq -r '.checks[] | select(.id == "agy-profiles") | .status')" "ok"
: > "$HIVE/fleet/ledger.db-wal"
is "a sqlite file in the hive is a gap" "$(fl doctor --json | jq -r '.checks[] | select(.id == "hive-no-sqlite-lock") | .status')" "gap"
rm -f "$HIVE/fleet/ledger.db-wal"
ln -sfn "$W/drive/archive" "$H/.agy-profiles/leak"
is "an agy sign-in folder that reaches into Drive is a gap" "$(fl doctor --json | jq -r '.checks[] | select(.id == "agy-profiles") | .status')" "gap"
rm -f "$H/.agy-profiles/leak"
is "export with no hive declared refuses with status 3" "$(FLEET_HIVE_DIR='' FLEET_PATHS_ENV=/nonexistent fl export >/dev/null 2>&1; echo $?)" "3"

# The earlier spare run left two sessions "running"; the walk below needs the queue free.
python3 -c "import sqlite3; c = sqlite3.connect('$W/state/ledger.db'); c.execute(\"UPDATE spare_queue SET status = 'done'\"); c.commit()"

echo "=== policy: one login at 80% far from its reset, so new work goes to the other ==="
personal 24 82 90 13 off; extended 10 62 60 - off; fl quota collect >/dev/null
is "personal is on hold (82% used, 90 hours from the reset); nothing else moved" "$(shown)" "claude/personal:hold claude/extended:on-pace agy/primary:blind agy/secondary:catch-up codex/default:on-pace"
is "the order leaves the held login out" "$(ordered implement --delegated)" "agy/secondary claude/extended codex/default"
rt --role think --interactive --repo "$W/repo"
is "an interactive session goes to the other login" "$(f '.account + " " + .model')" "extended fable"
launch --login auto -p hello
is "claude --login auto starts on it, with the variable unset" "$LRC:$(lf CFG)" "0:UNSET"
launch --login personal -p hello
is "claude-personal, named, is refused: it is on hold" "$LRC" "3"
has "...and the message names the other login and --over" "$(cat "$W/err")" "the extended login is available (claude-extended), or pass --over"
is "...and Claude did not start" "$(lf CFG)" ""
launch --login personal --over -p hello
is "--over starts it anyway, on its own login" "$LRC:$(lf CFG)" "0:$H/.claude-personal"
has "...and the line says the hold was passed" "$(cat "$W/err")" "hold passed with --over"
task -r "$W/repo" "do the thing"
is "claude-task dispatches to the login that is not held" "$TRC:$(lf CFG)" "0:UNSET"
has "...with the router's model" "$(lf ARGV)" "--model sonnet --effort high"
rt --role implement --delegated
is "delegated work goes to the first of the order, an agy account, at its best effort" "$(f '.tool + " " + .account + " " + .model')" "agy secondary gemini-4-carbon-high"
TASK="$BIG" arm auto implement
is "agent-arm auto runs a large task there, through the profile that checked out" "$ARC:$(sed -n 1p "$FX/agy-profile.log")" "0:check secondary"
has "...with today's agy flags and the router's model and effort" "$(sed -n 2p "$FX/agy-profile.log")" "run secondary -- --input-format=stream-json --output-format=stream-json --print= --print-timeout=1800s --sandbox --mode=accept-edits --model=gemini-4-carbon-high --effort=high"
is "...and the task reaches agy as JSON on stdin, after the role's preamble" "$(jq -r '.message.content' "$FX/agy.stdin" | tail -1 | wc -c | tr -d ' ')" "20001"
arm auto implement
is "a small task is not worth agy's fixed overhead: it runs on the other Claude login" "$ARC:$(lf CFG)" "0:UNSET"
rt --role implement --delegated --account primary
is "the agy account declared not automatic is never offered, even when asked for by name" "$RC" "3"
has "...and the reason says why" "$(f '.reason')" "agy primary refused (not-automatic)"

echo "=== policy: both Claude logins on hold ==="
extended 10 85 60 - off; fl quota collect >/dev/null
is "both are on hold" "$(shown | cut -d' ' -f1-2)" "claude/personal:hold claude/extended:hold"
is "delegated work still has somewhere to go: agy (Codex's models are under the implement floor)" "$(ordered implement --delegated)" "agy/secondary codex/default"
rt --role implement --delegated
is "the router sends it to agy" "$(f '.tool + " " + .account')" "agy secondary"
launch --login auto -p hello
is "an interactive launch asks for --over" "$LRC" "3"
has "...saying every login is on hold" "$(cat "$W/err")" "every login is on hold"
has "...and how to go on" "$(cat "$W/err")" "pass --over to start anyway"
is "...and Claude did not start" "$(lf CFG)" ""
launch --login auto --over -p hello
is "--over starts it, on the first declared login" "$LRC:$(lf CFG)" "0:$H/.claude-personal"
task -r "$W/repo" "do the thing"
is "claude-task will not dispatch a Claude session with every Claude login held" "$TRC" "3"
task -r "$W/repo" "$BIG"
is "...nor when the router has other work for it: it sent a large task to agy" "$TRC" "3"
has "...and says what the router offered instead" "$(cat "$W/err")" "the router offered: agy secondary"
arm claude implement
is "a Claude arm named by the caller is not quietly another tool: exit 4" "$ARC" "4"
rt --role trivial
is "work that needs no quota is not stopped by any hold" "$(f '.tool')" "fm"
TASK="$BIG" arm auto implement
is "agent-arm auto goes to agy" "$ARC:$(sed -n 1p "$FX/agy-profile.log")" "0:check secondary"
arm auto implement
is "...and a small task has nowhere to go: exit 4, the reason is the router's" "$ARC" "4"

echo "=== policy: a login inside its last 12 hours is the first choice, on the strongest model ==="
personal 24 90 8 13 off; extended 10 62 60 - off; fl quota collect >/dev/null
is "personal at 90% with 8 hours left is draining, not on hold" "$(shown | cut -d' ' -f1)" "claude/personal:drain"
is "...and first in the order" "$(ordered implement --delegated | cut -d' ' -f1)" "claude/personal"
rt --role implement --delegated
is "delegated: the strongest implement model, not the cheapest near the best" "$(f '.account + " " + .model + " " + .state')" "personal fable drain"
has "...and the reason says it is a drain" "$(f '.reason')" "drain"
launch --login auto -p hello
is "an interactive session starts on it" "$LRC:$(lf CFG)" "0:$H/.claude-personal"
has "...in the drain state" "$(cat "$W/err")" "personal login (drain)"
fl spare add --repo "$W/repo" --name drain-job --prompt "use the allowance that is about to expire" >/dev/null
fxreset
SPARE="$(fl spare run --json)"
is "the spare queue starts work on it" "$(printf '%s' "$SPARE" | jq -r '.started[0].name')" "drain-job"
has "...through claude-task on the draining login, on the strongest model" "$(lf CFG) $(lf ARGV)" "$H/.claude-personal --bg --name drain-job --permission-mode auto --model fable"
python3 -c "import sqlite3; c = sqlite3.connect('$W/state/ledger.db'); c.execute(\"UPDATE spare_queue SET status = 'done'\"); c.commit()"

echo "=== policy: the top model's own weekly share at 80% while the login is at 50% ==="
personal 24 50 90 82 off; extended 10 62 60 - off; fl quota collect >/dev/null
is "personal is on pace overall" "$(shown | cut -d' ' -f1)" "claude/personal:on-pace"
is "...but its Fable share is on hold" "$(fl quota show --json | jq -r '.accounts[0].families.fable.state')" "hold"
rt --role think --interactive --repo "$W/repo"
is "an interactive session goes to the login whose Fable share is open" "$(f '.account + " " + .model')" "extended fable"
rt --role implement --delegated --prefer-tool claude
is "delegated work on the held login skips only that model" "$(f '[.account, .model] | join(" ")')" "extended sonnet"
extended 10 62 60 85 off; fl quota collect >/dev/null
is "with both Fable shares at their hold, neither login is on hold" "$(shown | cut -d' ' -f1-2)" "claude/personal:on-pace claude/extended:on-pace"
rt --role think --interactive --repo "$W/repo"
is "an interactive session is not stopped: the next model on the first login" "$(f '.account + " " + .model + " " + .state')" "personal opus on-pace"
launch --login auto -p hello
is "claude --login auto starts on it, on the next model" "$LRC:$(lf CFG):$(lf ARGV | grep -o -- '--model [a-z]*')" "0:$H/.claude-personal:--model opus"
rt --role think --delegated --prefer-tool claude
is "delegated thinking work does the same" "$(f '.model')" "opus"

echo "=== policy: one of agy's two weekly groups at its hold ==="
reading 24 62
rt --role implement --delegated --prefer-tool agy
is "(control) with both agy groups open, Gemini is what agy is asked for" "$(f '.tool + " " + (.model | startswith("gemini") | tostring)')" "agy true"
agy_fix 15 100 > "$W/agy-usage.txt"; fl quota collect >/dev/null
is "the Gemini group is on hold while the group of other vendors' models is not" "$(fl quota show --json | jq -r '.accounts[] | select(.account == "secondary") | [.families.gemini.state, .families["third-party"].state] | join(" ")')" "hold on-pace"
rt --role implement --delegated --prefer-tool agy
is "no Gemini model is offered on that account: the work goes where its group is open" "$(f '[.model, .fallbacks[].model] | map(select(startswith("gemini"))) | length')" "0"
agy_fix 80 100 > "$W/agy-usage.txt"

echo "=== policy: a limit error, a fallback and a cooldown ==="
reading 24 62
SPEC1='1|You have hit your limit - resets 3pm' arm auto implement
is "the first login hits its limit and the run goes on to the next candidate" "$ARC:$(cat "$W/out")" "0:claude-result"
has "...saying so" "$(cat "$W/err")" "claude hit a limit; trying the next candidate once"
is "...which is the other login (the variable unset)" "$(grep '^CFG=' "$FX/claude.2.rec")" "CFG=UNSET"
is "...the limit is noted against the share the model draws on (the router named sonnet), on the login that hit it" "$(jq -r '.["claude/personal:sonnet"] | .minutes' "$W/state/quota-cooldowns.json") $(jq -r 'has("claude/personal")' "$W/state/quota-cooldowns.json")" "15 false"
is "...the login itself is not out: its reading says 24% and its other models still take work" "$(shown | cut -d' ' -f1)" "claude/personal:catch-up"
is "...but its sonnet share is" "$(fl quota show --json | jq -r '.accounts[0].families.sonnet.state')" "out"
is "...so the login stays in the order" "$(ordered implement --delegated | grep -c 'claude/personal')" "1"
is "both attempts are recorded, the failed one with its status" "$(fl run list --json | jq -r '[.runs[-2:][] | "\(.account):\(.exit)"] | join(" ")')" "personal:1 extended:0"
rt --role implement --delegated
is "new work goes to that login on another model, not the one whose share hit its limit" "$(f '.account + " " + (.model == "sonnet" | tostring)')" "personal false"
fl quota note-limit --tool claude --account personal --family sonnet >/dev/null
is "a second limit error on that share while it runs doubles the wait" "$(jq -r '.["claude/personal:sonnet"] | .minutes' "$W/state/quota-cooldowns.json")" "30"
at $((T0 + 40 * 60)); reading 24 62
is "after the cooldown, with a reading taken since showing no window at its limit, the login is back" "$(shown | cut -d' ' -f1)" "claude/personal:catch-up"
is "...and the cooldown is forgotten" "$(jq -r 'has("claude/personal:sonnet")' "$W/state/quota-cooldowns.json")" "false"
at $T0

echo "=== policy: paid extra usage enabled on a login ==="
personal 24 24 90 13 on; extended 10 62 60 - off; fl quota collect >/dev/null
is "quota show names the refusal" "$(fl quota show --json | jq -r '.accounts[0].refusal')" "extra-usage"
is "the order leaves the login out, whatever its pace" "$(ordered implement --delegated | grep -c 'claude/personal')" "0"
rt --role implement --delegated
is "delegated work is never routed to it" "$(f '[.account, .fallbacks[].account] | index("personal")')" "null"
launch --login auto -p hello
is "claude --login auto starts on the other login" "$LRC:$(lf CFG)" "0:UNSET"
launch --login personal -p hello
is "a person who names the login still gets it" "$LRC:$(lf CFG)" "0:$H/.claude-personal"
task -r "$W/repo" "do the thing"
is "claude-task dispatches on the other login" "$TRC:$(lf CFG)" "0:UNSET"
fl spare add --repo "$W/repo" --name extra-usage-job --prompt "a job that must not spend credits" >/dev/null
SPARE="$(fl spare run --json)"
is "the spare queue starts nothing: the one login in catch-up is the one with extra usage" "$(printf '%s' "$SPARE" | jq -r '.started | length'):$(printf '%s' "$SPARE" | jq -r '.stopped')" "0:no Claude account is in drain or catch-up"
python3 -c "import sqlite3; c = sqlite3.connect('$W/state/ledger.db'); c.execute(\"UPDATE spare_queue SET status = 'done'\"); c.commit()"

echo "=== policy: a reading too old to trust, from a login used since ==="
personal 24 24 90 13 off 7200
python3 -c "import os; t = $T0 - 1800; os.utime('$H/.claude-personal/sessions', (t, t))"
extended 10 62 60 - off; fl quota collect >/dev/null
is "personal's reading is two hours old and a session ran after it: blind" "$(shown | cut -d' ' -f1)" "claude/personal:blind"
launch --login auto -p hello
is "an interactive launch goes to the login that can be judged" "$LRC:$(lf CFG)" "0:UNSET"
launch --login personal -p hello
is "a named blind login still starts" "$LRC:$(lf CFG)" "0:$H/.claude-personal"
has "...and says its reading is stale" "$(cat "$W/err")" "its quota reading is stale"
rt --role implement --delegated
is "delegated work is not sent to it" "$(f '[.account, .fallbacks[].account] | index("personal")')" "null"
python3 -c "import os; os.utime('$H/.claude-personal/sessions', ($T0 - 9000, $T0 - 9000))"
fl quota collect >/dev/null
is "the same reading with no session since: still on its line for a person" "$(shown | cut -d' ' -f1)" "claude/personal:catch-up"
launch --login auto -p hello
is "...so an interactive launch uses it" "$LRC:$(lf CFG)" "0:$H/.claude-personal"
rt --role implement --delegated
is "...but delegated work is not sent to it: the login may have been used on the other Mac or the phone" "$(f '[.account, .fallbacks[].account] | index("personal")')" "null"
is "...and the collect tried to refresh it through the login, with CLAUDE_CONFIG_DIR set" "$([ "$(grep -c "CFG=$H/.claude-personal ARGV=-p /usage" "$FX/usage-refresh.calls")" -ge 1 ] && echo yes || echo no)" "yes"

echo "=== fleet pause: every launcher bypasses fleet ==="
reading 24 62
fl pause >/dev/null
is "fleet pause --check exits 0 while paused" "$(fl pause --check; echo $?)" "0"
launch --login auto -p hello
is "claude --login auto starts as it did before fleet: the personal login" "$LRC:$(lf CFG)" "0:$H/.claude-personal"
has "...with one line saying fleet was bypassed" "$(cat "$W/err")" "fleet is not answering (missing, paused or slow); starting as before"
hasnt "...no model, no router MCP file" "$(lf ARGV)" "--strict-mcp-config"
launch --login extended -p hello
is "a named login is still mapped" "$LRC:$(lf CFG)" "0:UNSET"
task -r "$W/repo" "do the thing"
has "claude-task dispatches as before, on opus" "$(lf ARGV)" "--permission-mode auto --model opus"
arm auto implement
# plus the empty strict MCP list the paused path passes since 2026-12-13
is "agent-arm auto is the claude arm of the role, as before" "$ARC:$(lf ARGV | sed 's/ --mcp-config .*$//')" "0:-p --model sonnet --effort high --permission-mode auto --permission-prompts none --strict-mcp-config"
has "...and says so" "$(cat "$W/err")" "fleet is not answering; auto runs the claude arm"
is "the spare queue does not run" "$(fl spare run --json | jq -r '.stopped')" "fleet is paused"
fl pause --off >/dev/null
is "fleet pause --off resumes" "$(fl pause --check; echo $?)" "1"
launch --login auto -p hello
has "and the next launch is routed again" "$(lf ARGV)" "--model fable"

echo "=== MCP servers: an unattended run gets only what works unattended ==="
# The router asks `fleet profile --delegated` on every route that is not interactive. The
# registry marks Atlassian headless; it signs in through mcp-remote, so it is attached only
# while that sign-in's grant file exists. GitHub is not marked headless. The grant path is
# spelled here from the same two facts pending-setup.sh uses (the mcp-remote-v1 folder, the
# md5 of the server URL), not read back from the code under test.
reading 24 62
MCPR_VERSION="$(sed -n 's/^MCP_REMOTE="mcp-remote@\([^"]*\)"$/\1/p' "$GEN" | head -1)"
ATL_URL="$(jq -r '.servers[] | select(.id == "atlassian") | .url' "$REPO/mcp-registry.json")"
GRANT="$H/.mcp-auth/mcp-remote-v1/$(python3 -c 'import hashlib, sys; print(hashlib.md5(sys.argv[1].encode()).hexdigest())' "$ATL_URL")_tokens.json"
is "setup: the pinned mcp-remote version and the server URL were found" "$([ -n "$MCPR_VERSION" ] && [ -n "$ATL_URL" ] && echo yes || echo no)" "yes"
printf 'PROJ42X-4821: the login screen crashes with a nil session token\n' > "$W/task-jira.txt"
printf 'review https://github.com/acme/login-app/pull/12 and fix what it says\n' > "$W/task-gh.txt"
rm -rf "$H/.mcp-auth"

rt --role implement --delegated --prefer-tool claude --repo "$W/repo" --task-file "$W/task-jira.txt"
is "(control) delegated, on the login the router chose" "$RC:$(f '.account')" "0:personal"
is "a ticket key with no sign-in grant on disk: Atlassian is not attached" "$(f '.mcp | length')" "0"
is "...it is withheld, and the reason says the sign-in was never approved" "$(f '[.withheld[] | select(.server == "atlassian") | .reason] | join(" ")' | grep -c 'sign-in has not been approved')" "1"
is "...every fallback withholds it too" "$(f '[.fallbacks[] | .withheld | map(.server) | index("atlassian") != null] | unique | join(",")')" "true"
task_arm() { TASK="$(cat "$1")" arm auto implement; }
task_arm "$W/task-jira.txt"
is "agent-arm with that task still runs" "$ARC" "0"
is "...with an empty server file" "$(jq -c '.mcpServers' "$FX/claude.1.mcp")" "{}"
is "...and one line says which server was held back" "$(grep -c 'agent-arm: MCP servers withheld from this unattended run: atlassian' "$W/err")" "1"
has "...with the reason" "$(grep 'MCP servers withheld' "$W/err")" "an unattended run would open a browser for it"

mkdir -p "$(dirname "$GRANT")"; : > "$GRANT"
rt --role implement --delegated --prefer-tool claude --repo "$W/repo" --task-file "$W/task-jira.txt"
is "an EMPTY grant file is no grant" "$(f '.mcp | length')" "0"
printf '{"tokens":"x"}\n' > "$GRANT"
rt --role implement --delegated --prefer-tool claude --repo "$W/repo" --task-file "$W/task-jira.txt"
is "with the grant file in place the delegated route attaches Atlassian" "$(f '.mcp | join(",")')" "atlassian"
is "...and withholds nothing" "$(f '.withheld | length')" "0"
task_arm "$W/task-jira.txt"
is "agent-arm hands Claude the Atlassian entry" "$ARC:$(jq -r '.mcpServers | keys | join(",")' "$FX/claude.1.mcp")" "0:atlassian-mcp-server"
hasnt "...and prints no withheld line" "$(cat "$W/err")" "withheld"
is "the grant file is left as it was" "$(cat "$GRANT")" '{"tokens":"x"}'

rt --role implement --delegated --prefer-tool claude --repo "$W/repo" --task-file "$W/task-gh.txt"
is "a task naming a GitHub link never gets the GitHub server in a delegated run" "$(f '.mcp | map(ascii_downcase) | index("github")')" "null"
is "...it is withheld because the registry does not mark it headless" "$(f '[.withheld[] | select(.server == "GitHub") | .reason] | join(" ")' | grep -c 'not marked headless')" "1"
task_arm "$W/task-gh.txt"
is "agent-arm for that task runs with no server" "$ARC:$(jq -c '.mcpServers' "$FX/claude.1.mcp")" "0:{}"
is "...and names the GitHub server in the withheld line" "$(grep -c 'MCP servers withheld.*GitHub' "$W/err")" "1"
fl profile --repo "$W/repo" --task-file "$W/task-gh.txt" --delegated --json > "$W/profile-gh.json"
is "fleet profile --delegated is where the decision is made: the same answer" "$(jq -r '[(.mcp | length), (.withheld | map(.server) | join(","))] | join(" ")' "$W/profile-gh.json")" "0 GitHub"
fl profile --repo "$W/repo" --task-file "$W/task-gh.txt" --json > "$W/profile-gh2.json"
is "...and without --delegated it matches GitHub and has no withheld key" "$(jq -r '[(.mcp | join(",")), (has("withheld") | tostring)] | join(" ")' "$W/profile-gh2.json")" "GitHub false"

# The same two tasks with a person at the keyboard: both servers, grant or no grant.
rm -rf "$H/.mcp-auth"
rt --role think --interactive --repo "$W/repo" --task-file "$W/task-jira.txt"
is "interactive, the ticket key and NO grant file: Atlassian is attached (a person can sign in)" "$(f '.mcp | join(",")')" "atlassian"
is "...and nothing is withheld" "$(f '.withheld | length')" "0"
rt --role think --interactive --repo "$W/repo" --task-file "$W/task-gh.txt"
is "interactive, the GitHub link: the GitHub server is attached" "$(f '.mcp | join(",")')" "GitHub"
launch --login auto "$(cat "$W/task-gh.txt")"
is "claude-launch on that task starts Claude" "$LRC" "0"
is "...with the GitHub server in the session's own file" "$(jq -r '.mcpServers | keys | join(",")' "$FX/claude.1.mcp" | grep -c -i 'github')" "1"
launch --login auto "$(cat "$W/task-jira.txt")"
is "claude-launch on the ticket task: the Atlassian server, with no grant on disk" "$(jq -r '.mcpServers | keys | join(",")' "$FX/claude.1.mcp")" "atlassian-mcp-server"
hasnt "...and the launch prints no withheld line" "$(cat "$W/err")" "withheld"
rm -rf "$H/.mcp-auth"

echo "=== the weekly report reads the history the collector wrote ==="
reading 24 62
REPORT="$(fl report weekly)"
has "fleet report weekly names each login's week from quota-history.jsonl" "$REPORT" "claude / personal"
has "...with the used share at its reset, and says a week in progress is not judged" "$REPORT" "week in progress"

echo "=== a login that timed out is left alone by a delegated run too ==="
# The back-off was read by the collector only, so a run routed to that login
# still sat out the whole check bound before it fell through (2026-12-28).
reading 24 62
TASK="$BIG" arm agy explore
is "(control) a delegated run is routed to the agy login and checks it" "$ARC:$(grep -c '^check secondary' "$FX/agy-profile.log")" "0:1"
: > "$FX/agy-check-slow"; fl quota collect >/dev/null 2>&1; rm -f "$FX/agy-check-slow"
TASK="$BIG" arm agy explore
is "backed off: agent-arm makes no call for the login" "$(cat "$FX/agy-profile.log" 2>/dev/null)" ""
is "...and exits 4" "$ARC" "4"
has "...saying it timed out and when it is asked again" "$(cat "$W/err")" "agy secondary: agy-profile check timed out (not a refusal), next check after"
rt --role explore --delegated --repo "$W/repo" --prefer-tool agy
is "the route offers no agy candidate" "$(f '[.tool, .fallbacks[].tool] | map(select(. == "agy")) | length')" "0"
has "...and its reason says why" "$(f .reason)" "agy secondary skipped: agy-profile check timed out"
rt --role explore --delegated --account secondary
is "asked for that login alone, the work is held for later" "$RC" "3"
has "...as a wait, not a refusal" "$(f .reason)" "no login can take the work now: agy secondary backed off (agy-profile check timed out"
fl quota collect --now >/dev/null 2>&1
TASK="$BIG" arm agy explore
is "after quota collect --now the login is routed again" "$ARC" "0"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
