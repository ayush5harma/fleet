#!/usr/bin/env bash
#
# claude-launch --login against stub `claude` and `fleet` programs. The stubs
# record what they were called with, so every assertion is about what the
# launcher actually passed or withheld. Offline: nothing touches the owner's
# home, login, quota or real Claude Code.
#
#   bash test/fleet/launch.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAUNCH="$REPO/scripts/claude-launch.sh"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3' in: $2)" ;; *) ok "$1" ;; esac; }

mkdir -p "$W/bin" "$W/home" "$W/proj" "$W/fx"
export HOME="$W/home"
unset XDG_CACHE_HOME XDG_STATE_HOME CLAUDE_CONFIG_DIR CLAUDE_SESSION_MODEL CLAUDE_PERSONAL_CONFIG_DIR
# claude-tcc with no root answers the binary PATH resolves to: the stub.
export CLAUDE_TCC_ROOT="$W/no-such-claude-root"
export FX="$W/fx" SC_FLEET_BOUND=1 REAL_FLEET="$REPO/scripts/fleet.py"
# The pause flag is fleet's own file in its state directory, which the
# launchers test without starting fleet (2026-12-05); $FX/paused is that file.
export FLEET_STATE_DIR="$FX"

# claude: records its arguments and the two variables a login decides.
cat > "$W/bin/claude" <<'STUB'
#!/bin/sh
[ "$1" = "agents" ] && { printf '[]\n'; exit 0; }
[ "$1" = "--bg" ] && printf 'started background session abc123def456\n'
{
  printf 'ARGV=%s\n' "$*"
  if [ "${CLAUDE_CONFIG_DIR+set}" = set ]; then printf 'CFG=%s\n' "$CLAUDE_CONFIG_DIR"; else printf 'CFG=UNSET\n'; fi
  printf 'SESSION_MODEL=%s\n' "${CLAUDE_SESSION_MODEL-UNSET}"
  printf 'OVER=%s\n' "${SC_FLEET_OVER-UNSET}"
} > "$FX/claude.rec"
STUB
printf '#!/bin/sh\nexit 0\n' > "$W/bin/agent-worktree-lifecycle"
# fleet: every call is logged; the answer to each command is a fixture file.
cat > "$W/bin/fleet" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$FX/fleet.log"
cmd="$1"; shift
case "$cmd" in
  pause)
    [ -e "$FX/paused" ] && exit 0
    exit 1 ;;
  route)
    acct=""
    prev=""
    for a in "$@"; do
      [ "$prev" = "--account" ] && acct="$a"
      [ "$prev" = "--task-file" ] && cp "$a" "$FX/task.copy" 2>/dev/null
      [ "$prev" = "--transcript" ] && printf '%s\n' "$a" > "$FX/transcript.arg"
      prev="$a"
    done
    [ -e "$FX/route.sleep" ] && sleep "$(cat "$FX/route.sleep")"
    # With route.realprofile the MCP half of the answer is the real `fleet
    # profile`, as the router asks it, so the reasons that command gives for an
    # open list reach the launcher through the code that produces them.
    if [ -e "$FX/route.realprofile" ]; then
      rrepo=""; rtask=""; prev=""
      for a in "$@"; do
        [ "$prev" = "--repo" ] && rrepo="$a"
        [ "$prev" = "--task-file" ] && rtask="$a"
        prev="$a"
      done
      prof="$(python3 "$REAL_FLEET" profile --repo "$rrepo" ${rtask:+--task-file "$rtask"} --json 2>/dev/null)"
      jq -c --argjson p "${prof:-null}" '.mcp = ($p.mcp // []) | if ($p.open | type) == "string" then .mcp_open = $p.open else . end' "$FX/route.json"
      exit 0
    fi
    if [ -n "$acct" ] && [ -e "$FX/route.$acct.json" ]; then
      cat "$FX/route.$acct.json"; exit "$(cat "$FX/route.$acct.rc" 2>/dev/null || echo 0)"
    fi
    # a named account is echoed back, as the real router would
    if [ -e "$FX/route.json" ]; then
      if [ -n "$acct" ]; then jq -c --arg a "$acct" 'if .account then .account = $a else . end' "$FX/route.json" 2>/dev/null || cat "$FX/route.json"
      else cat "$FX/route.json"; fi
    fi
    exit "$(cat "$FX/route.rc" 2>/dev/null || echo 0)" ;;
  mcp-config)
    [ -e "$FX/mcp.fail" ] && exit 1
    servers=""; out=""; agents=""; prev=""
    for a in "$@"; do
      [ "$prev" = "--servers" ] && servers="$a"
      [ "$prev" = "--out" ] && out="$a"
      [ "$prev" = "--agents-out" ] && agents="$a"
      prev="$a"
    done
    [ -n "$out" ] && printf '{"mcpServers":{"%s":{}}}\n' "$servers" > "$out"
    # cut short after the session file, before the delegates
    [ -e "$FX/mcp.partial" ] && exit 137
    # the delegate subagents: a fixture, or none
    if [ -n "$agents" ]; then cat "$FX/agents.json" 2>/dev/null > "$agents" || printf '{}\n' > "$agents"; fi
    exit 0 ;;
  quota)
    [ -e "$FX/quota.json" ] && cat "$FX/quota.json" || printf '{"accounts":[]}\n'
    exit 0 ;;
  spare)
    prev=""
    for a in "$@"; do
      [ "$prev" = "--prompt-file" ] && cp "$a" "$FX/spare.prompt"
      prev="$a"
    done
    [ "$(cat "$FX/spare.rc" 2>/dev/null || echo 0)" -eq 0 ] && printf '{"id": 7, "status": "queued"}\n'
    exit "$(cat "$FX/spare.rc" 2>/dev/null || echo 0)" ;;
  *) exit 0 ;;
esac
STUB
# claude-resume-compact: `pick` answers the transcript a resume will load from
# a fixture, and logs what it was asked and where.
cat > "$W/bin/claude-resume-compact" <<'STUB'
#!/bin/sh
[ "$1" = pick ] || exit 1
printf 'pick %s in %s\n' "${2-}" "$PWD" >> "$FX/pick.log"
# the real script, for the cases that prove the wiring and its folder rule
[ -e "$FX/pick.real" ] && exec /bin/bash "$(cat "$FX/pick.real")" "$@"
[ -e "$FX/pick.sleep" ] && sleep "$(cat "$FX/pick.sleep")"
[ -e "$FX/transcript.path" ] || exit 1
cat "$FX/transcript.path"
STUB
chmod +x "$W/bin/claude" "$W/bin/agent-worktree-lifecycle" "$W/bin/fleet" "$W/bin/claude-resume-compact"
# The caller's PATH without any directory that holds a real `fleet`. "No
# fleet" below means the stub moved away; once the flake had installed fleet
# (first switch, 2026-11-30) the launcher found the real one further down the
# PATH and filed the task: want 1, got 0, on two checks.
BASEPATH=""
_oldifs="$IFS"; IFS=:
for _d in $PATH; do
  [ -n "$_d" ] && [ ! -x "$_d/fleet" ] && BASEPATH="${BASEPATH:+$BASEPATH:}$_d"
done
IFS="$_oldifs"; unset _d _oldifs
export PATH="$W/bin:$BASEPATH"

answer() {   # answer <account> <state> <model> <effort> <mcp json or none>
  local mcp=""
  [ "$5" != none ] && mcp=", \"mcp\": $5"
  printf '{"tool":"claude","account":"%s","state":"%s","model":"%s","effort":"%s","reason":"on its line"%s,"fallbacks":[]}\n' \
    "$1" "$2" "$3" "$4" "$mcp" > "$FX/route.json"
  rm -f "$FX/route.rc" "$FX/route.sleep" "$FX/paused" "$FX"/route.*.json "$FX/mcp.fail" "$FX/mcp.partial"
}
reset() { rm -f "$FX"/* 2>/dev/null; rm -rf "$W/home/.cache" "$W/home/.local"; }
# the transcript the stub picker answers with: a file, because the launcher
# passes on only a transcript that exists
transcript_at() { : > "$W/fx/t.jsonl"; printf '%s\n' "$W/fx/t.jsonl" > "$FX/transcript.path"; }
# run the launcher from the project directory; $LSH picks the bash it runs under.
LSH=bash
launch() {
  rm -f "$FX/claude.rec" "$FX/fleet.log" "$FX/task.copy" "$FX/transcript.arg" "$FX/pick.log"
  ( cd "$W/proj" && "$LSH" "$LAUNCH" "$@" </dev/null >"$W/out" 2>"$W/err" ); RC=$?
}
rec() { cat "$FX/claude.rec" 2>/dev/null; }
field() { grep "^$1=" "$FX/claude.rec" 2>/dev/null | head -1 | cut -d= -f2-; }
flog() { cat "$FX/fleet.log" 2>/dev/null; }

for LSH in bash /bin/bash; do
echo "=== launcher under $LSH ==="
reset

# ---- no --login: nothing changes, fleet is never asked --------------------
launch -p hello
is "no --login: claude gets its arguments untouched" "$(field ARGV)" "-p hello"
is "no --login: fleet is never called" "$(flog)" ""
is "no --login: the caller's CLAUDE_CONFIG_DIR is left as it was (unset)" "$(field CFG)" "UNSET"
( export CLAUDE_CONFIG_DIR=/somewhere/else; launch -p hello; is "no --login: a set CLAUDE_CONFIG_DIR is kept" "$(field CFG)" "/somewhere/else" )

# ---- every login mapping ---------------------------------------------------
reset; answer personal on-pace sonnet medium none
launch --login personal -p hello
is "personal sets CLAUDE_CONFIG_DIR to ~/.claude-personal" "$(field CFG)" "$W/home/.claude-personal"
hasnt "--login never reaches claude" "$(field ARGV)" "--login"
reset; answer extended on-pace sonnet medium none
( export CLAUDE_CONFIG_DIR="$W/home/.claude-personal"; launch --login extended -p hello; is "extended leaves CLAUDE_CONFIG_DIR unset in claude's environment" "$(field CFG)" "UNSET" )
launch --login=extended -p hello
is "--login=extended is the same" "$(field CFG)" "UNSET"

reset; answer personal catch-up sonnet medium none
launch --login auto -p hello
is "auto, router says personal: ~/.claude-personal" "$(field CFG)" "$W/home/.claude-personal"
has "auto asks for the think role, interactive, in this repo" "$(flog)" "route --role think --interactive --prefer-tool claude --repo $W/proj"
has "and wants JSON" "$(flog)" "--json"
has "and says which login it chose, once, on stderr" "$(cat "$W/err")" "personal login (catch-up): on its line"
reset; answer extended drain opus high none
( export CLAUDE_CONFIG_DIR="$W/home/.claude-personal"; launch --login auto -p hello; is "auto, router says extended: the variable is UNSET" "$(field CFG)" "UNSET" )
reset; printf '{"tool":"claude","account":"extended","state":"drain","model":"opus","effort":"high","fallbacks":[{"tool":"claude","account":"personal","model":"sonnet"}]}\n' > "$FX/route.json"
launch --login auto -p hello
is "auto takes the answer's own login, not a fallback's" "$(field CFG)" "UNSET"
reset; printf '{"tool":"codex","account":"default","model":"x","fallbacks":[{"tool":"claude","account":"personal","model":"sonnet","effort":"low"}]}\n' > "$FX/route.json"
launch --login auto -p hello
is "auto skips a non-Claude answer for the first Claude fallback" "$(field CFG)" "$W/home/.claude-personal"

# ---- the task file ---------------------------------------------------------
reset; answer personal on-pace sonnet medium none
launch --login auto "refactor the login form"
has "the prompt reaches the router as --task-file" "$(flog)" "--task-file"
is "and the file held the prompt" "$(cat "$FX/task.copy" 2>/dev/null)" "refactor the login form"
is "the prompt is still the last argument for claude" "$(field ARGV | awk '{print $NF}')" "form"
has "and complete" "$(field ARGV)" "refactor the login form"
launch --login auto
hasnt "no prompt, no --task-file" "$(flog)" "--task-file"

# ---- the caller's own choices win -----------------------------------------
reset; answer personal on-pace sonnet medium none
launch --login auto -p hello
has "model and effort from the answer when the caller named none" "$(field ARGV)" "--model sonnet --effort medium"
# The router's model is an ALIAS (sonnet, opus, fable). The guard compares
# CLAUDE_SESSION_MODEL with the brain's full id, so exporting the alias made the
# top-model session look like a delegate and ungated it, whatever it ran on. A
# routed model is left for the status line's live id to say.
is "a router-chosen model is not exported as the guard's variable" "$(field SESSION_MODEL)" ""
mkdir -p "$W/home/.claude" "$W/home/.claude-personal"
printf '{"model":"claude-opus-5-5"}\n' > "$W/home/.claude/settings.json"; cp "$W/home/.claude/settings.json" "$W/home/.claude-personal/settings.json"
launch --login auto -p hello
is "...nor is settings.json's model put in its place (the session runs the routed one)" "$(field SESSION_MODEL)" ""
launch --login auto --model opus -p hello
is "the caller's own --model is still the guard's variable" "$(field SESSION_MODEL)" "opus"
mv "$W/bin/fleet" "$W/fleet.away"
launch --login auto -p hello
is "no router answer: settings.json's model is what Claude Code starts on, so it is exported" "$(field SESSION_MODEL)" "claude-opus-5-5"
mv "$W/fleet.away" "$W/bin/fleet"
rm -f "$W/home/.claude/settings.json" "$W/home/.claude-personal/settings.json"
launch --login auto --model opus -p hello
is "--model: the caller's wins, one --model only" "$(field ARGV | grep -o -- '--model' | wc -l | tr -d ' ')" "1"
has "--model: and it is theirs" "$(field ARGV)" "--model opus"
hasnt "--model: no router effort either" "$(field ARGV)" "--effort"
launch --login auto -m haiku -p hello
has "-m: the caller's model stays" "$(field ARGV)" "-m haiku"
hasnt "-m: nothing from the router" "$(field ARGV)" "sonnet"
launch --login auto --effort max -p hello
has "--effort: the caller's stays" "$(field ARGV)" "--effort max"
hasnt "--effort: no router model" "$(field ARGV)" "--model"
( export CLAUDE_SESSION_MODEL=mine; launch --login auto -p hello; hasnt "CLAUDE_SESSION_MODEL set: no router model" "$(field ARGV)" "--model" )

# ---- the strict MCP file ---------------------------------------------------
reset; answer personal on-pace sonnet medium '["atlassian","safari"]'
launch --login auto -p hello
has "a produced list builds the session file with fleet mcp-config" "$(flog)" "mcp-config --client claude --servers atlassian,safari --out"
has "and launches with --mcp-config <file> --strict-mcp-config" "$(field ARGV)" "--mcp-config $W/home/.cache/system-config/claude-launch-mcp/"
has "--strict-mcp-config follows the file, before the prompt" "$(field ARGV)" "--strict-mcp-config -p hello"
f="$(field ARGV | sed -n 's/.*--mcp-config \([^ ]*\) .*/\1/p')"
has "the file is the one fleet wrote" "$(cat "$f" 2>/dev/null)" "atlassian,safari"
reset; answer personal on-pace sonnet medium '[]'
launch --login auto -p hello
has "an empty list means no servers" "$(field ARGV)" "--strict-mcp-config"
f="$(field ARGV | sed -n 's/.*--mcp-config \([^ ]*\) .*/\1/p')"
is "the empty session file has no servers" "$(tr -d ' \n' < "$f" 2>/dev/null)" '{"mcpServers":{}}'
hasnt "and the empty file does not wait on fleet mcp-config" "$(flog)" "--out"
: > "$FX/mcp.fail"; launch --login auto -p hello
has "so an empty list is strict even when fleet mcp-config fails" "$(field ARGV)" "--strict-mcp-config -p hello"
rm -f "$FX/mcp.fail"
reset; answer personal on-pace sonnet medium none
launch --login auto -p hello
hasnt "no mcp key: no --mcp-config" "$(field ARGV)" "--mcp-config"
hasnt "no mcp key: no strict flag" "$(field ARGV)" "--strict-mcp-config"
reset; answer personal on-pace sonnet medium '["atlassian"]'
launch --login auto --mcp-config /my/own.json -p hello
is "the caller's own --mcp-config: only theirs" "$(field ARGV | grep -o -- '--mcp-config' | wc -l | tr -d ' ')" "1"
hasnt "and fleet mcp-config is not called" "$(flog)" "mcp-config"
reset; answer personal on-pace sonnet medium '["atlassian"]'; : > "$FX/mcp.fail"
launch --login auto -p hello
hasnt "fleet mcp-config failing: no strict flag (the old off-list path stands)" "$(field ARGV)" "--strict-mcp-config"
# a stale file of a dead pid is swept
mkdir -p "$W/home/.cache/system-config/claude-launch-mcp"; : > "$W/home/.cache/system-config/claude-launch-mcp/999999.json"
reset2() { :; }
answer personal on-pace sonnet medium '[]'
mkdir -p "$W/home/.cache/system-config/claude-launch-mcp"; : > "$W/home/.cache/system-config/claude-launch-mcp/999999.json"
launch --login auto -p hello
[ ! -e "$W/home/.cache/system-config/claude-launch-mcp/999999.json" ] && ok "a dead pid's session file is swept" || bad "a dead pid's session file is swept"

# ---- nothing read is not nothing needed (issue #378) ------------------------
# The router's list is the answer to a task. A launch with no prompt and no
# transcript gave it none, so its list, empty or not, is not applied and the
# session starts with the declared defaults.
reset; answer personal on-pace sonnet medium '[]'
launch --login auto
is "no prompt: the session still starts" "$RC" "0"
hasnt "no prompt: an empty list is not applied" "$(field ARGV)" "--strict-mcp-config"
hasnt "no prompt: no session file is built" "$(field ARGV)" "--mcp-config"
reset; answer personal on-pace sonnet medium '["atlassian"]'
launch --login auto
hasnt "no prompt: a list from the repo alone is not applied either" "$(field ARGV)" "--strict-mcp-config"
hasnt "no prompt: fleet mcp-config is not asked" "$(flog)" "mcp-config"

# ---- a resume: the transcript is the task ----------------------------------
reset; answer personal on-pace sonnet medium '["safari"]'; transcript_at
launch --login auto -c
has "resume -c: the router is given the transcript the resume will load" "$(flog)" "--transcript $W/fx/t.jsonl"
has "resume -c: it is --continue's pick, looked up in the session's directory" "$(cat "$FX/pick.log")" "pick  in $W/proj"
has "resume -c: and the list it answers is applied" "$(field ARGV)" "--strict-mcp-config -c"
has "resume -c: with the servers the transcript calls for" "$(flog)" "--servers safari --out"
reset; answer personal on-pace sonnet medium '[]'; transcript_at
launch --login auto -r 0a1b2c3d-0000-4000-8000-000000000001
has "resume -r <id>: that session's transcript is looked up" "$(cat "$FX/pick.log")" "pick 0a1b2c3d-0000-4000-8000-000000000001 in"
has "resume -r <id>: a transcript that calls for nothing is a real answer" "$(field ARGV)" "--strict-mcp-config -r"
mkdir -p "$W/elsewhere"
launch --login auto -C "$W/elsewhere" -c
has "resume with -C: the transcript is looked up in that directory" "$(cat "$FX/pick.log")" "in $W/elsewhere"
launch --login auto --resume
hasnt "resume, the picker: the session is not known yet, so nothing is looked up" "$(cat "$FX/pick.log" 2>/dev/null)" "pick"
hasnt "resume, the picker: and no list is applied" "$(field ARGV)" "--strict-mcp-config"
reset; answer personal on-pace sonnet medium '[]'
launch --login auto -c
hasnt "resume with no transcript to be found: no list is applied" "$(field ARGV)" "--strict-mcp-config"
hasnt "resume with no transcript to be found: the router is not told of one" "$(flog)" "--transcript"
# A transcript the router could not read, or a session that called a server
# the registry does not list, comes back marked: enforcing that list would
# take away what the session had, so it is not enforced.
reset; answer personal on-pace sonnet medium '["atlassian"]'; transcript_at
jq -c '.mcp_open = "the session called servers this registry does not list: connector"' "$FX/route.json" > "$FX/route.tmp" && mv "$FX/route.tmp" "$FX/route.json"
launch --login auto -c
has "resume the router marks open: it was asked with the transcript" "$(flog)" "--transcript $W/fx/t.jsonl"
hasnt "resume the router marks open: no list is enforced" "$(field ARGV)" "--strict-mcp-config"
hasnt "resume the router marks open: and no session file is built" "$(flog)" "mcp-config"
# A Mac the flake generated no Claude MCP catalog for: the router says open
# (cmd_profile.open_reason), whatever the prompt, and the launch is a plain one.
# The servers there are the person's own (`claude mcp add`); a strict list, even
# the empty one, would hide them, and a delegate cannot carry a server from a
# catalog that is not there.
nocat="no generated MCP catalog on this Mac: the servers here are the person's own, which a strict list would hide"
for list in '[]' '["atlassian"]'; do
  reset; answer personal on-pace sonnet medium "$list"; printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"
  jq -c --arg r "$nocat" '.mcp_open = $r' "$FX/route.json" > "$FX/route.tmp" && mv "$FX/route.tmp" "$FX/route.json"
  launch --login auto -p hello
  hasnt "no catalog, list $list, a prompt: no --mcp-config" "$(field ARGV)" "--mcp-config"
  hasnt "no catalog, list $list, a prompt: no --strict-mcp-config" "$(field ARGV)" "--strict-mcp-config"
  hasnt "no catalog, list $list, a prompt: no --agents" "$(field ARGV)" "--agents"
  hasnt "no catalog, list $list, a prompt: fleet mcp-config is not asked, for the file or the delegates" "$(flog)" "mcp-config"
  is "no catalog, list $list: no session file" "$(ls "$W/home/.cache/system-config/claude-launch-mcp/"*.json 2>/dev/null | wc -l | tr -d ' ')" "0"
  is "no catalog, list $list: a plain launch, the router's login and model kept" "$(field ARGV)" "--model sonnet --effort medium -p hello"
done
# The same through the real `fleet profile`: the reason is produced by the code
# that decides it (a fixture catalog folder decides whether this Mac has one).
export FLEET_CONFIG_DIR="$W/pconf" FLEET_CACHE_DIR="$W/pcache" FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="" FLEET_FAKE_MEMORY_INDEX="$W/none.json" FLEET_HOST=testhost
mkdir -p "$W/pconf" "$W/pcache" "$W/pcat/claude"
cat > "$W/pconf/mcp-registry.json" <<'JSON'
{"policy": {"approval": "approve"}, "servers": [
 {"id": "docs", "kind": "stdio", "command": "x", "purpose": "docs",
  "signals": {"keywords": ["wiki"], "patterns": [], "repos": []}}]}
JSON
printf '{"mcpServers":{}}\n' > "$W/pcat/claude/docs.json"
for prompt in "rename a variable" "read the wiki"; do
  reset; answer personal on-pace sonnet medium none; : > "$FX/route.realprofile"
  printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"
  FLEET_MCP_CATALOG_DIR="$W/no-catalogs" launch --login auto "$prompt"
  hasnt "real profile, no catalog, '$prompt': no --mcp-config" "$(field ARGV)" "--mcp-config"
  hasnt "real profile, no catalog, '$prompt': no --strict-mcp-config" "$(field ARGV)" "--strict-mcp-config"
  hasnt "real profile, no catalog, '$prompt': no --agents" "$(field ARGV)" "--agents"
  hasnt "real profile, no catalog, '$prompt': fleet mcp-config is not asked" "$(flog)" "mcp-config"
done
reset; answer personal on-pace sonnet medium none; : > "$FX/route.realprofile"; printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"
FLEET_MCP_CATALOG_DIR="$W/pcat" launch --login auto "rename a variable"
has "real profile, a catalog: an empty list is still the strict empty file" "$(field ARGV)" "--mcp-config $W/home/.cache/system-config/claude-launch-mcp/"
has "real profile, a catalog: with the strict flag" "$(field ARGV)" "--strict-mcp-config"
has "real profile, a catalog: and the delegates" "$(field ARGV)" "--agents"
reset; answer personal on-pace sonnet medium none; : > "$FX/route.realprofile"
FLEET_MCP_CATALOG_DIR="$W/pcat" launch --login auto "read the wiki"
has "real profile, a catalog, a prompt that matches: the list is built" "$(flog)" "mcp-config --client claude --servers docs --out"
unset FLEET_CONFIG_DIR FLEET_CACHE_DIR FLEET_PATHS_ENV FLEET_HIVE_DIR FLEET_FAKE_MEMORY_INDEX FLEET_HOST
# The other spellings of a resume.
reset; answer personal on-pace sonnet medium '["safari"]'; transcript_at
launch --login auto --resume=0a1b2c3d-0000-4000-8000-000000000002
has "resume --resume=<id>: that session is looked up" "$(cat "$FX/pick.log")" "pick 0a1b2c3d-0000-4000-8000-000000000002 in"
has "resume --resume=<id>: and its list applied" "$(field ARGV)" "--strict-mcp-config --resume=0a1b2c3d"
launch --login auto -r my-session
has "resume -r <name>: the name is what is looked up" "$(cat "$FX/pick.log")" "pick my-session in"
# The lookup is bounded like every fleet call: by name it greps every
# transcript of the directory. Cut short, the router is given no transcript.
reset; answer personal on-pace sonnet medium '[]'; transcript_at; printf '3\n' > "$FX/pick.sleep"
launch --login auto -r my-session
is "a lookup past its bound: the session still starts" "$RC" "0"
hasnt "a lookup past its bound: the router is told of no transcript" "$(flog)" "--transcript"
hasnt "a lookup past its bound: so no list is enforced" "$(field ARGV)" "--strict-mcp-config"
# The real picker, in a directory whose name has an underscore, a dot and a
# space: Claude Code keeps its transcripts under the name with each turned
# into a hyphen.
reset; answer personal on-pace sonnet medium '["safari"]'; printf '%s\n' "$REPO/scripts/claude-resume-compact.sh" > "$FX/pick.real"
odd="$W/odd_dir v1.2"; mkdir -p "$odd"
okey="$W/home/.claude/projects/$(printf '%s' "$odd" | sed 's#[^A-Za-z0-9]#-#g')"; mkdir -p "$okey"
printf '{}\n' > "$okey/0a1b2c3d-0000-4000-8000-000000000003.jsonl"
# both logins keep their transcripts in one folder (the personal one's is a
# link), which is what lets a resume that keeps the personal login find it
mkdir -p "$W/home/.claude-personal"; ln -sfn "$W/home/.claude/projects" "$W/home/.claude-personal/projects"
launch --login auto -C "$odd" -c
has "the real picker: -c finds the transcript of a directory with _ . and a space" "$(flog)" "--transcript $okey/0a1b2c3d-0000-4000-8000-000000000003.jsonl"
launch --login auto -C "$odd" -r 0a1b2c3d-0000-4000-8000-000000000003
has "the real picker: -r <id> finds it too, on the login the directory kept" "$(flog)" "/projects/${okey##*/}/0a1b2c3d-0000-4000-8000-000000000003.jsonl"
launch --login auto -C "$odd" -r 0a1b2c3d-0000-4000-8000-00000000dead
hasnt "the real picker: a session that does not exist is no transcript" "$(flog)" "--transcript"
rm -f "$FX/pick.real"
reset; answer personal on-pace sonnet medium '[]'; transcript_at
launch --login auto -c "and now the tickets"
has "resume with a prompt: the router reads both" "$(flog)" "--task-file"
has "resume with a prompt: the transcript too" "$(flog)" "--transcript $W/fx/t.jsonl"

# ---- the delegates: a server left out is still one subagent away -----------
reset; answer personal on-pace sonnet medium '["atlassian"]'; printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"
launch --login auto -p hello
has "the delegates are asked for with the session file, in one call" "$(flog)" "--servers atlassian --out $W/home/.cache/system-config/claude-launch-mcp/"
has "and for the servers left out" "$(flog)" "--agents-out"
has "they reach claude as --agents, ahead of the strict file" "$(field ARGV)" '--agents {"browser":{"description":"d"}} --mcp-config'
has "and the strict flag still precedes the prompt" "$(field ARGV)" "--strict-mcp-config -p hello"
reset; answer personal on-pace sonnet medium '[]'; printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"
launch --login auto -p hello
has "an empty list: the delegates are all there is" "$(field ARGV)" '--agents {"browser":{"description":"d"}} --mcp-config'
has "an empty list: asked for nothing but them" "$(flog)" "mcp-config --client claude --servers  --agents-out"
reset; answer personal on-pace sonnet medium '["atlassian"]'
launch --login auto -p hello
hasnt "no server declares an agent: no --agents" "$(field ARGV)" "--agents"
reset; answer personal on-pace sonnet medium '["atlassian"]'; printf 'not json\n' > "$FX/agents.json"
launch --login auto -p hello
hasnt "a delegates file that is not an object is not passed on" "$(field ARGV)" "--agents"
has "and the session still starts strict" "$(field ARGV)" "--strict-mcp-config -p hello"
reset; answer personal on-pace sonnet medium '["atlassian"]'; printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"
launch --login auto --agents '{"mine":{"description":"m","prompt":"p"}}' -p hello
is "the caller's own --agents: only theirs" "$(field ARGV | grep -o -- '--agents' | wc -l | tr -d ' ')" "1"
hasnt "and the delegates are not asked for" "$(flog)" "--agents-out"
has "while the session file is still built" "$(field ARGV)" "--strict-mcp-config --agents"
reset; answer personal on-pace sonnet medium '["atlassian"]'; printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"
launch --login auto --agents='{"mine":{"description":"m","prompt":"p"}}' -p hello
hasnt "the caller's own --agents=VALUE: the delegates are not asked for either" "$(flog)" "--agents-out"
has "and theirs is passed through as written" "$(field ARGV)" '--agents={"mine":{"description":"m","prompt":"p"}} -p hello'
reset; answer personal on-pace sonnet medium none; printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"
launch --login auto -p hello
hasnt "no list applied: no delegates either, the session has every server" "$(field ARGV)" "--agents"
# The session file is written before the delegates are worked out, so a call
# cut short between the two costs the delegates and nothing else.
reset; answer personal on-pace sonnet medium '["atlassian"]'; printf '%s\n' '{"browser":{"description":"d"}}' > "$FX/agents.json"; : > "$FX/mcp.partial"
launch --login auto -p hello
has "a call cut short after the session file: the list is still enforced" "$(field ARGV)" "--strict-mcp-config -p hello"
hasnt "a call cut short after the session file: without delegates" "$(field ARGV)" "--agents"
rm -f "$FX/mcp.partial"

# ---- fail open, four ways --------------------------------------------------
reset; answer personal on-pace sonnet medium '["atlassian"]'
mv "$W/bin/fleet" "$W/fleet.away"
launch --login auto -p hello
is "no fleet: claude's arguments are the caller's" "$(field ARGV)" "-p hello"
is "no fleet: auto is the personal login claude always meant" "$(field CFG)" "$W/home/.claude-personal"
has "no fleet: one line on stderr" "$(cat "$W/err")" "starting as before"
launch --login extended -p hello
is "no fleet: a named login still maps" "$(field CFG)" "UNSET"
mv "$W/fleet.away" "$W/bin/fleet"

: > "$FX/paused"
launch --login auto -p hello
is "paused: claude's arguments are the caller's" "$(field ARGV)" "-p hello"
is "paused: personal" "$(field CFG)" "$W/home/.claude-personal"
hasnt "paused: the router is never asked" "$(flog)" "route"
rm -f "$FX/paused"
: > "$FX/fleet.log"
launch --login auto -p hello
hasnt "not paused: the pause flag is read without starting fleet" "$(flog)" "pause"
has "not paused: the router is asked" "$(flog)" "route"

printf '7\n' > "$FX/route.sleep"
start=$(date +%s)
launch --login auto -p hello
took=$(( $(date +%s) - start ))
is "slow: claude's arguments are the caller's" "$(field ARGV)" "-p hello"
[ "$took" -le 4 ] && ok "slow: the launch waited about the bound, not for the answer (${took}s)" || bad "slow: launch took ${took}s"
rm -f "$FX/route.sleep"

printf '1\n' > "$FX/route.rc"
launch --login auto -p hello
is "status 1: claude's arguments are the caller's" "$(field ARGV)" "-p hello"
is "status 1: personal" "$(field CFG)" "$W/home/.claude-personal"
printf '2\n' > "$FX/route.rc"
launch --login auto -p hello
is "status 2 (a command not there yet): carries on" "$(field ARGV)" "-p hello"
rm -f "$FX/route.rc"
printf 'not json\n' > "$FX/route.json"
launch --login auto -p hello
is "output that is not JSON: carries on" "$(field ARGV)" "-p hello"
( export CLAUDE_CONFIG_DIR=/caller/dir; launch --login auto -p hello; is "fail open leaves a caller's CLAUDE_CONFIG_DIR alone" "$(field CFG)" "/caller/dir" )

# ---- a named login on hold -------------------------------------------------
reset
answer extended on-pace sonnet medium none
printf '%s\n' '{"tool":null,"hold_until":4102444800,"reason":"personal is at 83% with 4 days left"}' > "$FX/route.personal.json"
printf '3\n' > "$FX/route.personal.rc"
launch --login personal "do a thing"
is "hold: the launch stops with status 3" "$RC" "3"
is "hold: claude is never started" "$(rec)" ""
has "hold: the reason is printed" "$(cat "$W/err")" "personal is at 83% with 4 days left"
has "hold: and the login that is available" "$(cat "$W/err")" "extended login is available (claude-extended)"
has "hold: and how to go on anyway" "$(cat "$W/err")" "--over"
has "hold: the router was asked about that login by name" "$(flog)" "--account personal"
printf '{"tool":"claude","account":"personal","model":"sonnet","effort":"low","state":"hold","fallbacks":[]}\n' > "$FX/route.personal.json"; printf '0\n' > "$FX/route.personal.rc"
launch --login personal --over "do a thing"
is "--over: the launch goes ahead" "$RC" "0"
is "--over: on the named login" "$(field CFG)" "$W/home/.claude-personal"
hasnt "--over: the flag is the launcher's, not claude's" "$(field ARGV)" "--over"
has "--over: and the router heard it" "$(flog)" "--over"
is "--over: the session carries the marker the hold hook lets through" "$(field OVER)" "1"
launch --login personal "do a thing"
is "no --over: no marker" "$(field OVER)" "UNSET"
( export SC_FLEET_OVER=1; launch --login personal "do a thing"; is "a marker inherited from a session started with --over does not reach the next one" "$(field OVER)" "UNSET" )
printf '{"tool":null,"reason":"x"}\n' > "$FX/route.personal.json"; printf '3\n' > "$FX/route.personal.rc"
launch --login personal --over "do a thing"
is "--over when the router still says no: the person insisted" "$(field CFG)" "$W/home/.claude-personal"
# auto, everything on hold
reset; printf '%s\n' '{"tool":null,"hold_until":4102444800,"reason":"both logins past 80%"}' > "$FX/route.json"; printf '3\n' > "$FX/route.rc"
launch --login auto "do a thing"
is "auto with everything on hold: stops" "$RC" "3"
has "auto with everything on hold: says why" "$(cat "$W/err")" "both logins past 80%"

# ---- a resume keeps its login unless that login is out ---------------------
reset; answer extended on-pace sonnet medium none
launch --login extended -p first
answer personal on-pace sonnet medium none
launch --login auto -c
is "resume: the login the directory last ran on is kept" "$(field CFG)" "UNSET"
has "resume: the router was asked about that login" "$(flog)" "--account extended"
printf '{"tool":"claude","account":"extended","state":"out","model":"opus","fallbacks":[]}\n' > "$FX/route.extended.json"
launch --login auto -c
is "resume: out moves it to what the router picks" "$(field CFG)" "$W/home/.claude-personal"
rm -f "$FX/route.extended.json"
# The record the launcher keeps per directory, written by hand: a held login
# cannot be recorded through `--login extended`, which stops on the hold.
record() { mkdir -p "$W/home/.local/state/system-config/claude-launch-logins"; printf '%s\n' "$1" > "$W/home/.local/state/system-config/claude-launch-logins/$(printf '%s' "$W/proj" | cksum | cut -d' ' -f1)"; }
held() { printf '{"tool":null,"reason":"extended is held"}\n' > "$FX/route.extended.json"; printf '3\n' > "$FX/route.extended.rc"; }
record extended
held
launch --login auto -c
is "resume: on hold is not out, it still resumes" "$RC" "0"
# 2026-12-01: a held account stops being used, so a resume moves to the other
# login when one can take work (both logins read the same transcripts).
is "resume on hold: moves to the other login" "$(field CFG)" "$W/home/.claude-personal"
has "resume on hold: one line names both logins and the way to stay" "$(cat "$W/err")" "extended login is on hold (extended is held); resuming on the personal login instead (--over keeps it on extended)"
is "resume on hold: that note is the only login line" "$(grep -c 'login' "$W/err")" "1"
is "resume on hold: the record moves, the next resume does not go back" "$(cat "$W/home/.local/state/system-config/claude-launch-logins/"* 2>/dev/null)" "personal"
: > "$FX/paused"
launch --login auto -c
is "resume after the move, fleet paused: stays on the new login" "$(field CFG)" "$W/home/.claude-personal"
rm -f "$FX/paused"
record extended
launch --login auto --over -c
is "resume on hold with --over: stays on the held login" "$(field CFG)" "UNSET"
hasnt "resume on hold with --over: no move is announced" "$(cat "$W/err")" "instead"
record extended
launch --login extended -c
is "resume on hold with --login extended: asks for --over, never moves" "$RC" "3"
is "resume on hold with --login extended: claude is not started" "$(field CFG)" ""
# every Claude login held or out: today's behaviour, on the kept login
record extended
printf '{"tool":null,"reason":"both held"}\n' > "$FX/route.json"; printf '3\n' > "$FX/route.rc"
rm -f "$FX/route.extended.json" "$FX/route.extended.rc"
launch --login auto -c
is "resume, every login on hold: stays on the kept login" "$(field CFG)" "UNSET"
has "resume, every login on hold: says it resumes there anyway" "$(cat "$W/err")" "resuming on it anyway"
is "resume, every login on hold: the owner chose it, so the hold hook lets it through" "$(field OVER)" "1"
# the other login's answer itself says hold: not a place to move to
record extended
held
rm -f "$FX/route.rc"
printf '{"tool":"claude","account":"personal","state":"hold","model":"sonnet","effort":"low","fallbacks":[]}\n' > "$FX/route.json"
launch --login auto -c
is "resume, the other login is on hold too: stays" "$(field CFG)" "UNSET"
answer personal on-pace sonnet medium none
# the router's status 3 does not say hold from out: the quota table does
printf '%s\n' '{"accounts":[{"tool":"claude","account":"extended","state":"out"},{"tool":"claude","account":"personal","state":"on-pace"}]}' > "$FX/quota.json"
launch --login extended -p again
answer personal on-pace sonnet medium none
printf '{"tool":null,"reason":"every candidate is on hold or out: claude extended out"}\n' > "$FX/route.extended.json"; printf '3\n' > "$FX/route.extended.rc"
launch --login auto -c
is "resume: a status 3 whose quota row says out moves to the router's pick" "$(field CFG)" "$W/home/.claude-personal"
has "resume: having asked the quota table" "$(flog)" "quota show"
rm -f "$FX/route.extended.json" "$FX/route.extended.rc"
launch --login extended -p again       # record extended again
printf '{"tool":null,"reason":"every candidate is on hold or out: claude extended hold"}\n' > "$FX/route.extended.json"; printf '3\n' > "$FX/route.extended.rc"
printf '%s\n' '{"accounts":[{"tool":"claude","account":"extended","state":"hold"}]}' > "$FX/quota.json"
launch --login auto -c
is "resume: a status 3 whose quota row says hold moves to the other login" "$(field CFG)" "$W/home/.claude-personal"
rm -f "$FX/quota.json" "$FX/route.extended.json" "$FX/route.extended.rc"
# fleet not answering: the record is read before anyone asks fleet, so a resume
# is not moved to the personal login that `auto` means with no answer
reset; answer extended on-pace sonnet medium none
launch --login extended -p first
: > "$FX/paused"
launch --login auto -c
is "resume, fleet paused: the recorded login is kept" "$(field CFG)" "UNSET"
hasnt "resume, fleet paused: the router is not asked" "$(flog)" "route"
rm -f "$FX/paused"
mv "$W/bin/fleet" "$W/fleet.away"
launch --login auto -c
is "resume, fleet missing: the recorded login is kept" "$(field CFG)" "UNSET"
mv "$W/fleet.away" "$W/bin/fleet"
printf '7\n' > "$FX/route.sleep"
launch --login auto -c
is "resume, fleet slow: the recorded login is kept" "$(field CFG)" "UNSET"
rm -f "$FX/route.sleep"
printf '1\n' > "$FX/route.rc"
launch --login auto -r some-session
is "resume of a named session, router status 1: the recorded login is kept" "$(field CFG)" "UNSET"
rm -f "$FX/route.rc"
: > "$FX/paused"
launch --login auto -p fresh
is "no resume, fleet paused: auto is the personal login, as before" "$(field CFG)" "$W/home/.claude-personal"
rm -f "$FX/paused"
launch --login personal -p first
: > "$FX/paused"
launch --login extended -c
is "a named login still wins over the record" "$(field CFG)" "UNSET"
rm -f "$FX/paused"
# no record for this directory: a plain pick
reset; answer personal on-pace sonnet medium none
launch --login auto -r some-session
is "resume with no record: the router's pick" "$(field CFG)" "$W/home/.claude-personal"
hasnt "resume with no record: no --account" "$(flog)" "--account"

# ---- other shapes ----------------------------------------------------------
reset; answer extended on-pace sonnet medium none
launch --login auto doctor
is "a subcommand: no routing" "$(flog)" ""
is "a subcommand under auto: personal, as before" "$(field CFG)" "$W/home/.claude-personal"
launch --login extended doctor
is "a named login on a subcommand still maps" "$(field CFG)" "UNSET"
launch --login sideways -p x
is "an unknown login value is a usage error" "$RC" "2"
launch --login
is "--login with no value is a usage error" "$RC" "2"
reset; answer personal on-pace sonnet medium none
mkdir -p "$W/other"
launch -C "$W/other" --login auto -p hello
is "-C and --login together: both stripped, the prompt survives" "$(field ARGV | sed 's/--model sonnet --effort medium //')" "-p hello"
has "-C: the router is asked about that directory" "$(flog)" "--repo $W/other"
launch --append-system-prompt --login -p hello
is "--login as another option's value is not the launcher's flag" "$(field ARGV)" "--append-system-prompt --login -p hello"
is "and so asks nothing" "$(flog)" ""
launch --login auto --dry-run -p hello
has "dry run says the login and the variable" "$(cat "$W/out")" "personal login (CLAUDE_CONFIG_DIR=$W/home/.claude-personal)"
reset; answer extended on-pace sonnet medium none
launch --login auto --dry-run -p hello
has "dry run says the variable is unset for extended" "$(cat "$W/out")" "extended login (CLAUDE_CONFIG_DIR unset)"

# The naming path needs a tty. The router's flags must sit between the name and
# the /color message. A launch that is named has no prompt, so it carries no
# strict file (issue #378); where one is carried, the strict flag follows it
# (the strict MCP file group above).
reset; answer extended on-pace sonnet medium '["atlassian"]'
rm -f "$FX/claude.rec" "$FX/fleet.log"
( cd "$W/proj" && /usr/bin/python3 "$REPO/test/claude-tcc/ptyrun.py" "$LSH" "$LAUNCH" --login auto >/dev/null 2>&1 )
is "on a tty: the session is named, then the router's flags" "$(field ARGV | cut -d' ' -f1-4)" "-n proj --model sonnet"
has "on a tty: the /color message follows the router's flags" "$(field ARGV)" "--effort medium /color "
hasnt "on a tty with no prompt: the router read nothing, so its list is not applied" "$(field ARGV)" "--strict-mcp-config"
is "on a tty: extended still unsets the variable" "$(field CFG)" "UNSET"
done

# ============================== claude-task ==============================
TASK="$REPO/scripts/claude-task.sh"
mkdir -p "$W/repo" && git -C "$W/repo" init -q 2>/dev/null
RREPO="$(cd "$W/repo" && pwd -P)"   # git reports the physical path
dispatch() {
  rm -f "$FX/claude.rec" "$FX/fleet.log" "$FX/task.copy" "$FX/spare.prompt"
  ( cd "$W/repo" && "$LSH" "$TASK" "$@" </dev/null >"$W/out" 2>"$W/err" ); RC=$?
}
for LSH in bash /bin/bash; do
echo "=== claude-task under $LSH ==="
reset
answer personal catch-up sonnet medium none
dispatch -r "$W/repo" "fix the flaky test"
is "dispatches" "$RC" "0"
has "the router is asked for the implement role, delegated, preferring Claude" "$(flog)" "route --role implement --delegated --prefer-tool claude --repo $RREPO --task-file"
is "the task file held the task" "$(cat "$FX/task.copy")" "fix the flaky test"
has "the router's model and effort apply when the caller gave none" "$(field ARGV)" "--model sonnet --effort medium"
is "and its login: personal" "$(field CFG)" "$W/home/.claude-personal"
has "the prompt and the flags are the ones it had" "$(field ARGV)" "--bg --name fix-the-flaky-test --permission-mode auto"
has "the summary names the login" "$(cat "$W/out")" "login: personal"
is "the guard's variable is the dispatched model" "$(field SESSION_MODEL)" "sonnet"

answer extended drain opus high none
( export CLAUDE_CONFIG_DIR="$W/home/.claude-personal"; dispatch -r "$W/repo" "task"; is "extended: the variable is unset for the dispatch" "$(field CFG)" "UNSET" )

answer personal on-pace sonnet medium none
dispatch -r "$W/repo" -m haiku "task"
has "-m: the caller's model" "$(field ARGV)" "--model haiku"
hasnt "-m: no router effort" "$(field ARGV)" "--effort"
is "-m: the login is still the router's" "$(field CFG)" "$W/home/.claude-personal"
dispatch -r "$W/repo" -e low "task"
has "-e: the model stays the default" "$(field ARGV)" "--model opus"
has "-e: and the effort is theirs" "$(field ARGV)" "--effort low"

# fail open, four ways: the dispatch is what it was
reset; answer personal on-pace sonnet medium none
mv "$W/bin/fleet" "$W/fleet.away"
dispatch -r "$W/repo" "task"
has "no fleet: opus, no effort, as before" "$(field ARGV)" "--permission-mode auto --model opus"
hasnt "no fleet: no effort flag" "$(field ARGV)" "--effort"
is "no fleet: the caller's login (none set)" "$(field CFG)" "UNSET"
mv "$W/fleet.away" "$W/bin/fleet"
: > "$FX/paused"; dispatch -r "$W/repo" "task"
has "paused: opus as before" "$(field ARGV)" "--model opus"
rm -f "$FX/paused"
printf '7\n' > "$FX/route.sleep"; dispatch -r "$W/repo" "task"
has "slow: opus as before" "$(field ARGV)" "--model opus"
rm -f "$FX/route.sleep"
printf '1\n' > "$FX/route.rc"; dispatch -r "$W/repo" "task"
has "status 1: opus as before" "$(field ARGV)" "--model opus"
rm -f "$FX/route.rc"

# everything on hold
printf '%s\n' '{"tool":null,"hold_until":4102444800,"reason":"both logins past 80%"}' > "$FX/route.json"; printf '3\n' > "$FX/route.rc"
dispatch -r "$W/repo" "task"
is "hold: nothing is dispatched" "$RC" "3"
is "hold: claude is not started" "$(rec)" ""
has "hold: the reason is printed" "$(cat "$W/err")" "both logins past 80%"
dispatch --over -r "$W/repo" "task"
has "--over reaches the router" "$(flog)" "--over"
is "--over when the router still says no (out, or no reading): the person insisted, dispatched" "$RC" "0"
has "...and the line says the router still held every login" "$(cat "$W/err")" "dispatching anyway"
# Status 0 with work for another tool and no Claude candidate: every Claude login is held.
reset; printf '%s\n' '{"tool":"agy","account":"secondary","model":"gemini-x","effort":"high","mcp":[],"state":"catch-up","reason":"r","fallbacks":[{"tool":"codex","account":"default","model":"gpt-x"}]}' > "$FX/route.json"
dispatch -r "$W/repo" "task"
is "an answer with no Claude login in it is a hold, not a dispatch on whatever login the shell has" "$RC" "3"
is "...nothing started" "$(rec)" ""
has "...and it says what the router offered instead" "$(cat "$W/err")" "the router offered: agy secondary"
dispatch --over -r "$W/repo" "task"
is "...--over dispatches anyway" "$RC" "0"

# the spare queue
reset; answer personal on-pace sonnet medium none
dispatch --when-spare -r "$W/repo" "review the week"
is "--when-spare files and succeeds" "$RC" "0"
is "--when-spare dispatches nothing" "$(rec)" ""
has "--when-spare calls fleet spare add with the repo, name and prompt file" "$(flog)" "spare add --repo $RREPO --name review-the-week --mode auto --prompt-file"
is "the queue got the task text" "$(cat "$FX/spare.prompt")" "review the week"
hasnt "no model is filed unless the caller gave one" "$(flog)" "--model"
dispatch --when-spare -m sonnet -e low -r "$W/repo" "review the week"
has "a given model is filed" "$(flog)" "--model sonnet"
has "a given effort is filed" "$(flog)" "--effort low"
mv "$W/bin/fleet" "$W/fleet.away"
dispatch --when-spare -r "$W/repo" "review the week"
is "--when-spare with no fleet: refuses" "$RC" "1"
is "and does not dispatch instead" "$(rec)" ""
mv "$W/fleet.away" "$W/bin/fleet"
printf '1\n' > "$FX/spare.rc"; dispatch --when-spare -r "$W/repo" "review the week"
is "--when-spare when fleet cannot file: nothing dispatched, status 1" "$RC$(rec)" "1"
rm -f "$FX/spare.rc"
dispatch -r "$W/repo" "do --when-spare as a word of the task"
has "a --when-spare inside the task text is just text" "$(rec)" "--when-spare as a word of the task"
dispatch -r "$W/repo" --bogus "task"
is "an unknown option is a usage error, not help with status 0" "$RC" "2"
is "...and nothing started" "$(rec)" ""
reset; answer personal on-pace sonnet medium none
dispatch -r "$W/repo" -- --over "do the thing"
has "after --, a word that is a launcher flag is task text" "$(rec)" "--over do the thing"
dispatch -r "$W/repo" -- "-fix the dash"
has "after --, a task that starts with a dash is the task" "$(rec)" "-fix the dash"
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
