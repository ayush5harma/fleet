#!/usr/bin/env bash
#
# Offline cases for scripts/claude-session-title.sh: fixture transcripts in a
# scratch directory, a fake `claude` first on PATH that prints a canned title
# (or garbage, or sleeps), a scratch state directory. No network, no login.
#
#   bash test/session-title/title.sh [path-to-bash]
#
# Prints PASS/FAIL per check and exits non-zero on a failure. The script under
# test is run with the given bash (default: bash), so run-all.sh can repeat
# the suite under /bin/bash 3.2 (its detached jobs are started with the same
# bash through $BASH).
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../../scripts/claude-session-title.sh"
SH="${1:-bash}"
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

# The caller's own knobs (a real session runs this suite from inside Claude
# Code) must not leak into the cases.
unset CLAUDE_SESSION_TITLE CLAUDE_SESSION_TITLE_INNER CLAUDE_SESSION_TITLE_MODEL \
  CLAUDE_SESSION_TITLE_STATE CLAUDE_SESSION_TITLE_CLAUDE_BIN CLAUDE_SESSION_TITLE_TIMEOUT \
  CLAUDE_SESSION_LAUNCH_NAME CLAUDE_SESSION_JIRA CLAUDE_SESSION_JIRA_PROJECTS \
  CLAUDE_SESSION_JIRA_DEFAULT_PROJECT CLAUDE_ARCHIVE_SKIP \
  CLAUDE_SESSION_TITLE_HEADLESS CLAUDE_CODE_ENTRYPOINT CLAUDE_SESSION_TITLE_PLACEHOLDER_RE

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
FAKE_LOG="$TMP/fake.log"; FAKE_STDIN="$TMP/fake.stdin"
cat > "$TMP/bin/claude" <<'EOF'
#!/bin/bash
{ echo "OTEL=${OTEL_RESOURCE_ATTRIBUTES-<unset>}"; echo "ARGS: $*"; printf 'ARG[%s]\n' "$@"; echo "PWD: $(pwd)"; echo "INNER=${CLAUDE_SESSION_TITLE_INNER:-} SKIP=${CLAUDE_ARCHIVE_SKIP:-}"; } >> "$FAKE_LOG"
cat > "$FAKE_STDIN"
[ -n "${FAKE_CLAUDE_SLEEP:-}" ] && exec sleep "$FAKE_CLAUDE_SLEEP"
[ -n "${FAKE_CLAUDE_DELAY:-}" ] && sleep "$FAKE_CLAUDE_DELAY"
printf '%s\n' "${FAKE_CLAUDE_OUT-Fake Canned Title}"
EOF
chmod +x "$TMP/bin/claude"
# With no binary configured the script asks claude-tcc which executable a
# launch execs. Stubbed, so the suite never reaches the installed one or the
# real Claude Code: it answers what $TCC_ANSWER holds, else nothing.
export TCC_ANSWER="$TMP/tcc.answer"
cat > "$TMP/bin/claude-tcc" <<'EOF'
#!/bin/sh
cat "$TCC_ANSWER" 2>/dev/null
exit 0
EOF
chmod +x "$TMP/bin/claude-tcc"
STAT_LOG="$TMP/stat.log"
export FAKE_LOG FAKE_STDIN STAT_LOG
# A transcript that is already quiet: the end worker need not wait 2 s.
export CLAUDE_SESSION_TITLE_SETTLE=0

pass=0; fail=0
ok()   { pass=$((pass + 1)); printf 'PASS %s\n' "$1"; }
bad()  { fail=$((fail + 1)); printf 'FAIL %s%s\n' "$1" "${2:+  ($2)}"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$3] got [$2]"; fi; }

# ---- helpers ---------------------------------------------------------------
N=0
all_idle() { ! pgrep -f "claude-session-title.sh (generate|end-worker)" >/dev/null 2>&1; }
new_session() {   # sets SID, STATE, TP; fresh state dir and empty transcript
  wait_for 20 all_idle   # a detached job of the previous case must not leak into this one
  N=$((N + 1)); SID="sess$N"; STATE="$TMP/state$N"; TP="$TMP/$SID.jsonl"
  mkdir -p "$STATE"; : > "$TP"; : > "$FAKE_LOG"; rm -f "$FAKE_STDIN"
  CWD="$TMP"; unset CLAUDE_SESSION_LAUNCH_NAME CLAUDE_SESSION_JIRA CLAUDE_SESSION_JIRA_PROJECTS \
    CLAUDE_SESSION_JIRA_DEFAULT_PROJECT CLAUDE_SESSION_TITLE CLAUDE_SESSION_TITLE_INNER \
    FAKE_CLAUDE_SLEEP FAKE_CLAUDE_OUT FAKE_CLAUDE_DELAY CLAUDE_SESSION_TITLE_HEADLESS CLAUDE_CODE_ENTRYPOINT CLAUDE_SESSION_TITLE_PLACEHOLDER_RE
  export CLAUDE_SESSION_TITLE_EVERY=8
}
user_rec()   { jq -nc --arg t "$1" '{type:"user",message:{role:"user",content:$t}}' >> "$TP"; }
asst_rec()   { jq -nc --arg t "$1" '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:$t}]}}' >> "$TP"; }
title_rec()  { jq -nc --arg t "$1" --arg s "$SID" '{type:"custom-title",customTitle:$t,sessionId:$s}' >> "$TP"; }
titles_in_tp() { grep -c '"type":"custom-title"' "$TP"; }
names_in_tp()  { grep -c '"type":"agent-name"' "$TP"; }

OUT=""; RC=0
hook() {   # <subcommand> [prompt text] [source]: runs it, sets OUT and RC, checks the invariants
  local sub="$1" prompt="${2-}" src="${3-}" ev=UserPromptSubmit input
  case "$sub" in start) ev=SessionStart ;; end) ev=SessionEnd ;; esac
  input="$(jq -nc --arg s "$SID" --arg t "$TP" --arg c "$CWD" --arg e "$ev" --arg p "$prompt" --arg src "$src" \
    '{session_id:$s,transcript_path:$t,cwd:$c,hook_event_name:$e} + (if $e=="UserPromptSubmit" then {prompt:$p} else {} end) + (if $src != "" then {source:$src} else {} end)')"
  OUT="$(printf '%s' "$input" | CLAUDE_SESSION_TITLE_STATE="$STATE" CLAUDE_SESSION_TITLE_TIMEOUT="${T_TIMEOUT:-20}" \
    PATH="${EXTRA_PATH:+$EXTRA_PATH:}$TMP/bin:$PATH" "$SH" "$SCRIPT" "$sub" 2>"$TMP/stderr")"
  RC=$?
  [ "$RC" -eq 0 ] || bad "exit 0 from $sub" "rc=$RC"
  if [ -n "$OUT" ] && ! printf '%s' "$OUT" | jq -e '.hookSpecificOutput.hookEventName' >/dev/null 2>&1; then
    bad "stdout of $sub is JSON or empty" "$OUT"
  fi
}
field() { jq -r ".hookSpecificOutput.$1 // empty" <<< "$OUT"; }
sget()  { jq -r "$1" "$STATE/$SID.json" 2>/dev/null; }
fake_calls() { grep -c '^ARGS:' "$FAKE_LOG" 2>/dev/null || true; }
wait_for() {   # <seconds> <command...>: poll until it succeeds
  local n=$(( $1 * 10 )); shift
  while [ "$n" -gt 0 ]; do "$@" && return 0; sleep 0.1; n=$((n - 1)); done
  return 1
}
idle() { [ ! -d "$STATE/$SID.gen" ]; }
calls_ge() { [ "$(fake_calls)" -ge "$1" ]; }
settle() { wait_for 10 calls_ge "$1"; wait_for 10 idle; }   # a detached job has run and finished
gen() { CLAUDE_SESSION_TITLE_STATE="$STATE" PATH="$TMP/bin:$PATH" "$SH" "$SCRIPT" generate "$SID" "$TP"; }
worker() { CLAUDE_SESSION_TITLE_STATE="$STATE" PATH="$TMP/bin:$PATH" "$SH" "$SCRIPT" end-worker "$SID" "$TP" "$CWD"; }

# ---- a fresh machine: no state directory yet --------------------------------
new_session
rm -rf "$STATE"                      # every other case creates it first, which hid a crash here
hook prompt "first ever prompt on this machine"
check "no state dir: the hook runs and creates it" "$([ -d "$STATE" ] && echo yes || echo no)" "yes"
check "no state dir: the prompt was counted" "$(sget .count)" "1"
settle 1
check "no state dir: a title job ran" "$(fake_calls)" "1"

# ---- automatic vs chosen ---------------------------------------------------
new_session
export CLAUDE_SESSION_LAUNCH_NAME="repo@main-2"
title_rec "repo@main-2"
user_rec "fix the dock"
hook prompt "fix the dock"; settle 1
check "placeholder name is automatic: a job starts" "$(fake_calls)" "1"
check "placeholder: the title is pending, not yet emitted" "$(sget .pending)" "Fake Canned Title"
hook prompt "and the menu bar too"
check "pending title emitted on the next prompt" "$(field sessionTitle)" "Fake Canned Title"
check "emitted event name" "$(field hookEventName)" "UserPromptSubmit"
title_rec "Fake Canned Title"
hook prompt "one more thing"
check "pending title is emitted once" "$OUT" ""
check "applied title stays automatic" "$(sget .userNamed)" "false"

new_session
export CLAUDE_SESSION_LAUNCH_NAME="repo@main"
title_rec "repo@main"; title_rec "My Own Name"
echo '{"pending":"Auto Title","count":3,"lastTitledAt":3,"applied":["repo@main"]}' > "$STATE/$SID.json"
hook prompt "carry on with the work"
check "a /rename is never overridden" "$OUT" ""
check "the rename is recorded" "$(sget .userNamed)" "true"
hook prompt "still working"; hook start; hook prompt "x"
check "never retitled afterwards" "$OUT" ""
check "no job after a rename" "$(fake_calls)" "0"

# ---- counting --------------------------------------------------------------
new_session
hook prompt "/color red"; hook prompt "/rename foo"; hook prompt "   "
hook prompt "<command-name>/clear</command-name>"; hook prompt "<local-command-stdout>x</local-command-stdout>"
check "slash commands and boilerplate are not counted" "$(sget '.count')" "0"
check "and start no job" "$(fake_calls)" "0"
hook prompt "/Users/me/project is broken, why"
check "a path is a real prompt" "$(sget '.count')" "1"

# ---- refresh ---------------------------------------------------------------
new_session
export CLAUDE_SESSION_TITLE_EVERY=3
user_rec "build the parser"
hook prompt "build the parser"; settle 1
hook prompt "second"; hook prompt "third"; sleep 0.5
check "no job between refreshes" "$(fake_calls)" "1"
hook prompt "fourth"; settle 2
check "refresh after EVERY substantive prompts" "$(fake_calls)" "2"
check "the titled-at count follows" "$(sget .lastTitledAt)" "4"

# ---- generate: seed, flags, validation, watchdog ---------------------------
new_session
user_rec "<system-reminder>ignore me</system-reminder>help me onboard to the devbox"
user_rec "/color blue"
user_rec "now write the handoff notes"
asst_rec "Here are the handoff notes"
gen
check "generate stores a pending title" "$(sget .pending)" "Fake Canned Title"
grep -q -- '--no-session-persistence' "$FAKE_LOG" && grep -q -- '--setting-sources local' "$FAKE_LOG" \
  && grep -q -- '--strict-mcp-config' "$FAKE_LOG" && grep -q -- '--model haiku' "$FAKE_LOG" \
  && ok "inner call flags" || bad "inner call flags" "$(cat "$FAKE_LOG")"
grep -q 'INNER=1 SKIP=1' "$FAKE_LOG" && ok "inner call carries both guards" || bad "inner call guards"
grep -q "PWD: .*/inner\$" "$FAKE_LOG" && ok "inner call runs from the dedicated directory" || bad "inner cwd" "$(cat "$FAKE_LOG")"
grep -q 'help me onboard to the devbox' "$FAKE_STDIN" && ! grep -q 'ignore me' "$FAKE_STDIN" && ! grep -q '/color' "$FAKE_STDIN" \
  && grep -q 'handoff notes' "$FAKE_STDIN" && ok "seed: first prompt and last reply, no tags or slash commands" || bad "seed" "$(cat "$FAKE_STDIN")"

for garbage in "Here is a very long sentence that is clearly not a title at all, really" \
               "Sure! Here is a title:" "Error: not logged in" '{"title":"x"}' "Session Renamed To Something"; do
  new_session; user_rec "do a thing"; export FAKE_CLAUDE_OUT="$garbage"; gen
  check "rejects [$garbage]" "$(sget '.pending')" ""
done
new_session; user_rec "do a thing"; export FAKE_CLAUDE_OUT='**"Devbox Onboarding Handoff."**'; gen
check "markdown and quotes are stripped" "$(sget .pending)" "Devbox Onboarding Handoff"
new_session; user_rec "do a thing"; echo '{"pending":"Previous Title","count":1}' > "$STATE/$SID.json"
export FAKE_CLAUDE_OUT="This is far too long to be a sensible session title for anyone, honestly"; gen
check "a rejected result keeps the previous pending title" "$(sget .pending)" "Previous Title"

new_session; user_rec "do a thing"; export FAKE_CLAUDE_SLEEP=31337 CLAUDE_SESSION_TITLE_TIMEOUT=1
start_t=$(date +%s); gen; elapsed=$(( $(date +%s) - start_t ))
unset FAKE_CLAUDE_SLEEP; export CLAUDE_SESSION_TITLE_TIMEOUT=60
[ "$elapsed" -lt 8 ] && ok "watchdog returns after the timeout (${elapsed}s)" || bad "watchdog" "took ${elapsed}s"
check "a hung call leaves no title" "$(sget '.pending')" ""
pgrep -f 'sleep 31337' >/dev/null && bad "watchdog left the hung process running" || ok "watchdog killed the hung process"
check "a timeout releases the job lock" "$([ -d "$STATE/$SID.gen" ] && echo held || echo free)" "free"

# ---- the inner call: no tools, control characters, claude lookup ------------
new_session; user_rec "do a thing"; gen
grep -A1 -x 'ARG\[--tools\]' "$FAKE_LOG" | grep -qx 'ARG\[\]' \
  && ok "inner call passes --tools with an empty list (no tools)" || bad "inner call tools" "$(cat "$FAKE_LOG")"
new_session; user_rec "do a thing"; gen
tools_at="$(grep -n -x 'ARG\[--tools\]' "$FAKE_LOG" | cut -d: -f1)"; next="$(sed -n "$((tools_at + 2))p" "$FAKE_LOG")"
case "$next" in 'ARG[-'*) ok "the variadic --tools is followed by another flag, not a stray value" ;; *) bad "--tools is followed by [$next]" ;; esac

new_session; user_rec "do a thing"; FAKE_CLAUDE_OUT="$(printf '\033[31mRed Title\033[0m')"; export FAKE_CLAUDE_OUT; gen
check "terminal escapes are removed from a title" "$(sget .pending)" "Red Title"
new_session; user_rec "do a thing"; FAKE_CLAUDE_OUT="$(printf 'Bell\aRinging\rTitle')"; export FAKE_CLAUDE_OUT; gen
check "no control character survives in a title" "$(sget .pending | grep -c '[[:cntrl:]]')" "0"
unset FAKE_CLAUDE_OUT

new_session; user_rec "do a thing"
export CLAUDE_SESSION_TITLE_CLAUDE_BIN="$TMP/does/not/exist/claude"
gen
check "a configured binary that is not executable falls back to claude on PATH" "$(sget .pending)" "Fake Canned Title"
unset CLAUDE_SESSION_TITLE_CLAUDE_BIN
new_session; user_rec "do a thing"
export CLAUDE_SESSION_TITLE_CLAUDE_BIN="$TMP/bin/claude"
gen
check "a configured executable binary is the one used" "$(fake_calls)" "1"
unset CLAUDE_SESSION_TITLE_CLAUDE_BIN
# Unconfigured: the executable every launch execs, resolved at run time (it
# changes with each version, so no setting can name it).
mkdir -p "$TMP/bundle"
printf '#!/bin/sh\necho "Bundle Title"\n' > "$TMP/bundle/claude"; chmod +x "$TMP/bundle/claude"
echo "$TMP/bundle/claude" > "$TCC_ANSWER"
new_session; user_rec "do a thing"; gen
check "with none configured, the executable claude-tcc answers is used" "$(sget .pending)" "Bundle Title"
# Deployed, the script is one file with no lib/ beside it: the library comes
# from the checkout paths.env names.
mkdir -p "$TMP/deployed"; cp "$SCRIPT" "$TMP/deployed/claude-session-title"
printf "SC_SYSTEM_REPO='%s'\n" "$(cd "$HERE/../.." && pwd)" > "$TMP/paths.env"
new_session; user_rec "do a thing"
SC_SYSTEM_REPO="" SC_PATHS_ENV="$TMP/paths.env" CLAUDE_SESSION_TITLE_STATE="$STATE" PATH="$TMP/bin:$PATH" \
  "$SH" "$TMP/deployed/claude-session-title" generate "$SID" "$TP"
check "a lone copy of the script finds it through paths.env" "$(sget .pending)" "Bundle Title"
rm -f "$TCC_ANSWER"
# no claude anywhere: PATH holds only the tools the script needs
mkdir -p "$TMP/nobin"
for t in bash sh jq sed grep tr wc head tail cat date mktemp mkdir rmdir rm mv sleep find git kill env pkill basename dirname nohup stat touch ls; do
  p="$(command -v "$t" 2>/dev/null)"; [ -x "$p" ] && ln -sf "$p" "$TMP/nobin/$t"
done
new_session; user_rec "do a thing"
CLAUDE_SESSION_TITLE_CLAUDE_BIN="$TMP/does/not/exist/claude" CLAUDE_SESSION_TITLE_STATE="$STATE" PATH="$TMP/nobin" \
  "$SH" "$SCRIPT" generate "$SID" "$TP" > "$TMP/nobin.out" 2> "$TMP/nobin.err"; rc=$?
check "no claude at all: exit 0" "$rc" "0"
check "no claude at all: nothing on stdout" "$(cat "$TMP/nobin.out")" ""
check "no claude at all: nothing on stderr" "$(cat "$TMP/nobin.err")" ""
check "no claude at all: no title" "$(sget .pending)" ""

# ---- locks -----------------------------------------------------------------
new_session
mkdir "$STATE/$SID.lock"                                   # a live holder: fresh mtime
export CLAUDE_SESSION_TITLE_LOCK_WAIT=1
hook prompt "hello while somebody else holds the lock"
unset CLAUDE_SESSION_TITLE_LOCK_WAIT
check "a live holder's lock is not taken over" "$([ -d "$STATE/$SID.lock" ] && echo kept || echo gone)" "kept"
check "and the hook still ran (never fails, never blocks for ever)" "$(sget .count)" "1"
new_session
mkdir "$STATE/$SID.lock"; touch -t 202001010000 "$STATE/$SID.lock"   # a dead holder
export CLAUDE_SESSION_TITLE_LOCK_WAIT=1
hook prompt "hello after a crash"
unset CLAUDE_SESSION_TITLE_LOCK_WAIT
check "a stale lock is taken over and released" "$([ -d "$STATE/$SID.lock" ] && echo kept || echo gone)" "gone"
check "and the hook ran" "$(sget .count)" "1"

# ---- telemetry: the inner call is tagged, not hidden ---------------------------
# Harness settings set OTEL_* for the whole org; the inner titling call would
# otherwise look like one more Haiku session in its adoption telemetry.
new_session; user_rec "do a thing"; unset OTEL_RESOURCE_ATTRIBUTES; gen
check "OTEL_RESOURCE_ATTRIBUTES unset: the inner call gets only the tag" \
  "$(grep '^OTEL=' "$FAKE_LOG")" "OTEL=claude_session_title.inner=true"
new_session; user_rec "do a thing"
OTEL_RESOURCE_ATTRIBUTES="service.name=harness,team=aa" gen
check "pre-set: existing attributes are kept and the tag appended with a comma" \
  "$(grep '^OTEL=' "$FAKE_LOG")" "OTEL=service.name=harness,team=aa,claude_session_title.inner=true"
check "the caller's own variable is untouched" "${OTEL_RESOURCE_ATTRIBUTES:-<unset>}" "<unset>"
new_session; user_rec "do a thing"; OTEL_RESOURCE_ATTRIBUTES="" gen
check "set but empty: no stray leading comma" "$(grep '^OTEL=' "$FAKE_LOG")" "OTEL=claude_session_title.inner=true"

# ---- stat differs between GNU (Linux devboxes) and BSD (macOS) ---------------
# GNU stat takes `-c %Y`; there `-f %m` is "filesystem status", which prints
# several lines for the operand and fails. BSD stat takes `-f %m` and rejects
# `-c`. Fakes first on PATH behave like each, so both flavours are exercised
# on whatever machine runs the suite.
mkdir -p "$TMP/stat-gnu" "$TMP/stat-bsd"
cat > "$TMP/stat-gnu/stat" <<'EOF'
#!/bin/bash
echo "$*" >> "$STAT_LOG"
if [ "$1" = -c ] && [ "$2" = %Y ]; then exec /usr/bin/perl -e 'my @s = stat($ARGV[0]) or exit 1; print "$s[9]\n"' "$3"; fi
printf 'File: "%s"\n    ID: 0 Namelen: 255 Type: fake\nBlock size: 4096\n' "$*"; exit 1
EOF
cat > "$TMP/stat-bsd/stat" <<'EOF'
#!/bin/bash
echo "$*" >> "$STAT_LOG"
if [ "$1" = -f ] && [ "$2" = %m ]; then exec /usr/bin/perl -e 'my @s = stat($ARGV[0]) or exit 1; print "$s[9]\n"' "$3"; fi
echo "stat: illegal option -- ${1#-}" >&2; exit 1
EOF
chmod +x "$TMP/stat-gnu/stat" "$TMP/stat-bsd/stat"
for flavour in gnu bsd; do
  EXTRA_PATH="$TMP/stat-$flavour"; : > "$STAT_LOG"
  new_session
  mkdir "$STATE/$SID.lock"                                   # fresh: a live holder
  export CLAUDE_SESSION_TITLE_LOCK_WAIT=1
  hook prompt "hello while somebody else holds the lock"
  check "stat($flavour): a fresh lock is not taken over" "$([ -d "$STATE/$SID.lock" ] && echo kept || echo gone)" "kept"
  new_session
  mkdir "$STATE/$SID.lock"; touch -t 202001010000 "$STATE/$SID.lock"   # stale
  hook prompt "hello after a crash"
  check "stat($flavour): a stale lock is detected and released" "$([ -d "$STATE/$SID.lock" ] && echo kept || echo gone)" "gone"
  check "stat($flavour): and the hook ran" "$(sget .count)" "1"
  check "stat($flavour): no arithmetic error in the log" "$(grep -c 'syntax error\|operand expected' "$STATE/claude-session-title.log" 2>/dev/null)" "0"
  unset CLAUDE_SESSION_TITLE_LOCK_WAIT
  # The script must use the stat on PATH (never a hard-coded /usr/bin/stat,
  # which is GNU on Linux and BSD on macOS) and only the form that flavour has.
  check "stat($flavour): the stat on PATH was used" "$([ -s "$STAT_LOG" ] && echo yes || echo no)" "yes"
  case "$flavour" in
    gnu) check "stat($flavour): never called with the BSD -f form" "$(grep -c '^-f ' "$STAT_LOG")" "0" ;;
    bsd) check "stat($flavour): the BSD form is the one used on the lock" "$(grep -c '^-f %m .*\.lock' "$STAT_LOG" | awk '{print ($1 > 0) ? "yes" : "no"}')" "yes" ;;
  esac
  # the job lock uses the same reader
  new_session; mkdir "$STATE/$SID.gen"
  hook prompt "a title is due"; sleep 1
  check "stat($flavour): a fresh job lock still counts as running" "$(fake_calls)" "0"
  rmdir "$STATE/$SID.gen" 2>/dev/null
done
EXTRA_PATH=""

# ---- the job lock's stale age follows the inner timeout ---------------------
aged_gen_lock() { mkdir "$STATE/$SID.gen"; touch -t "$(/bin/date -v-"$1"S +%Y%m%d%H%M.%S)" "$STATE/$SID.gen"; }
new_session; aged_gen_lock 150          # default test timeout 20 s: stale after 80 s
hook prompt "a title is due"
wait_for 10 calls_ge 1 && ok "a job lock older than timeout+60 s is stale: a new job starts" || bad "stale job lock blocked a new job"
settle 1
new_session; aged_gen_lock 150
T_TIMEOUT=200 hook prompt "a title is due"; sleep 1
check "a job lock younger than timeout+60 s still counts as running" "$(fake_calls)" "0"
rmdir "$STATE/$SID.gen" 2>/dev/null

# ---- the title job starts after the state is saved and unlocked --------------
# `prompt` used to start the detached `generate` inside the locked section,
# before save_state. A fast job read the previous state, found no prompt and
# quit with "empty seed" (PR #274). Timing alone does not reproduce it, so two
# shims on PATH widen the window: a slow jq holds up the state write, and a
# nohup shim records what the state and its lock looked like at the instant
# the job was started (the job is a background child, so it runs at once).
mkdir -p "$TMP/shim"
REAL_NOHUP="$(command -v nohup)"; REAL_JQ="$(command -v jq)"
cat > "$TMP/shim/jq" <<SHIM
#!/bin/bash
case " \$* " in *" lastPrompt "*) sleep 1.5 ;; esac   # only save_state passes --arg lastPrompt
exec "$REAL_JQ" "\$@"
SHIM
cat > "$TMP/shim/nohup" <<SHIM
#!/bin/bash
case " \$* " in *" generate "*)
  { printf 'count=%s lastPrompt=%s ' "\$("$REAL_JQ" -r '.count' "\$CLAUDE_SESSION_TITLE_STATE"/*.json 2>/dev/null)" "\$("$REAL_JQ" -r '.lastPrompt' "\$CLAUDE_SESSION_TITLE_STATE"/*.json 2>/dev/null)"
    ls -d "\$CLAUDE_SESSION_TITLE_STATE"/*.lock >/dev/null 2>&1 && echo lock=held || echo lock=free; } >> "$TMP/spawn.log" ;;
esac
exec "$REAL_NOHUP" "\$@"
SHIM
chmod +x "$TMP/shim/jq" "$TMP/shim/nohup"
new_session; : > "$TMP/spawn.log"
EXTRA_PATH="$TMP/shim" hook prompt "wire up the exporter"; settle 1
check "the job is started with the state already saved and unlocked" "$(cat "$TMP/spawn.log")" "count=1 lastPrompt=wire up the exporter lock=free"
check "and it finds its seed: a title is pending" "$(sget .pending)" "Fake Canned Title"

# ---- sessions that predate the hooks: the placeholder RE ----------------------
# The launcher exports CLAUDE_SESSION_LAUNCH_NAME only when it assigns a name,
# so a session launched before the hooks existed (or resumed without it) has a
# repo@branch title that is on no applied list and used to be taken for the
# owner's for good (PR #274). The RE under test is the one claude.nix deploys,
# read from the module so the two cannot drift.
FLEET_RE="$(sed -n 's/^ *CLAUDE_SESSION_TITLE_PLACEHOLDER_RE = "\(.*\)";$/\1/p' "$HERE/../../hosts/common/home/claude.nix")"
[ -n "$FLEET_RE" ] && ok "claude.nix declares CLAUDE_SESSION_TITLE_PLACEHOLDER_RE" || bad "claude.nix declares no CLAUDE_SESSION_TITLE_PLACEHOLDER_RE"
new_session; export CLAUDE_SESSION_TITLE_PLACEHOLDER_RE="$FLEET_RE"
title_rec "system-config@main"
hook prompt "tidy up the flake"; settle 1
check "RE: a launcher-form title is automatic, a job starts" "$(fake_calls)" "1"
check "RE: not recorded as the owner's" "$(sget .userNamed)" "false"
for ph in "system-config@main-3" "repo@feat/a-branch" "repo@feat/x/y-12"; do
  new_session; export CLAUDE_SESSION_TITLE_PLACEHOLDER_RE="$FLEET_RE"; title_rec "$ph"
  hook prompt "tidy up the flake"; settle 1
  check "RE: [$ph] is automatic" "$(fake_calls)/$(sget .userNamed)" "1/false"
done
for own in "My Release Notes" "fix-the-dock" "Github" "john@example.com is stuck"; do
  new_session; export CLAUDE_SESSION_TITLE_PLACEHOLDER_RE="$FLEET_RE"; title_rec "$own"
  hook prompt "tidy up the flake"
  check "RE: [$own] is not matched, so it is the owner's" "$(fake_calls)/$(sget .userNamed)" "0/true"
done
new_session; title_rec "system-config@main"      # no RE set: the old behaviour
hook prompt "tidy up the flake"
check "no RE and no launch name: an unknown title is the owner's" "$(sget .userNamed)" "true"

# userNamed is re-derived from the current title, not trusted from the state
# file: a true written by an older build must not stick to an automatic title.
new_session; export CLAUDE_SESSION_TITLE_PLACEHOLDER_RE="$FLEET_RE"; title_rec "system-config@main"
echo '{"userNamed":true,"count":2,"lastTitledAt":-1}' > "$STATE/$SID.json"
hook prompt "tidy up the flake"; settle 1
check "a stored userNamed=true is cleared when the title is automatic by the RE" "$(sget .userNamed)/$(fake_calls)" "false/1"
new_session; export CLAUDE_SESSION_LAUNCH_NAME="repo@main"; title_rec "repo@main"
echo '{"userNamed":true,"count":2,"lastTitledAt":-1}' > "$STATE/$SID.json"
hook prompt "tidy up the flake"; settle 1
check "cleared when the title is the launch name" "$(sget .userNamed)" "false"
new_session; title_rec "Applied Earlier"; printf 'Applied Earlier\n' > "$STATE/applied-titles.txt"
echo '{"userNamed":true,"count":2,"lastTitledAt":-1}' > "$STATE/$SID.json"
hook prompt "tidy up the flake"; settle 1
check "cleared when the title is on the applied list" "$(sget .userNamed)" "false"
new_session; export CLAUDE_SESSION_TITLE_PLACEHOLDER_RE="$FLEET_RE"; title_rec "My Own Name"
echo '{"userNamed":true,"count":2,"lastTitledAt":-1}' > "$STATE/$SID.json"
hook prompt "tidy up the flake"
check "a stored true is kept while the title is still the owner's" "$(sget .userNamed)/$(fake_calls)" "true/0"
title_rec "Another Owner Name"
hook prompt "and again"
check "a different owner title is still the owner's" "$(sget .userNamed)/$(fake_calls)" "true/0"
unset CLAUDE_SESSION_TITLE_PLACEHOLDER_RE

# ---- print mode is not a conversation ---------------------------------------
# Measured 2026-11-16 on 2.1.325 (PR #274): hooks see CLAUDE_CODE_ENTRYPOINT=sdk-cli
# in `claude -p` and cli in the interactive TUI; claude-rs sessions are sdk-ts.
# Every `claude -p` the fleet's scripts run would otherwise cost a Haiku call
# and put a title into a transcript nobody resumes.
new_session; export CLAUDE_CODE_ENTRYPOINT=sdk-cli
user_rec "do a thing"
hook prompt "the archive titler's nested call"; hook start; hook end
wait_for 20 all_idle
check "sdk-cli: nothing printed" "$OUT" ""
[ ! -e "$STATE/$SID.json" ] && ok "sdk-cli: no state written" || bad "sdk-cli wrote state"
check "sdk-cli: no model call and no title" "$(fake_calls)/$(titles_in_tp)" "0/0"
export CLAUDE_SESSION_TITLE_HEADLESS=1
hook prompt "now with the opt-in"; settle 1
check "sdk-cli with CLAUDE_SESSION_TITLE_HEADLESS=1 is titled" "$(sget .count)/$(fake_calls)" "1/1"
for ep in cli sdk-ts ""; do
  new_session; export CLAUDE_CODE_ENTRYPOINT="$ep"; [ -n "$ep" ] || unset CLAUDE_CODE_ENTRYPOINT
  hook prompt "a real conversation"; settle 1
  check "entrypoint [${ep:-unset}] is titled" "$(sget .count)/$(fake_calls)" "1/1"
done
unset CLAUDE_CODE_ENTRYPOINT CLAUDE_SESSION_TITLE_HEADLESS

# ---- recursion guard and the off switch ------------------------------------
new_session
export CLAUDE_SESSION_TITLE_INNER=1
hook prompt "hello there"; hook start; hook end
check "INNER=1 prints nothing" "$OUT" ""
[ ! -e "$STATE/$SID.json" ] && ok "INNER=1 writes no state" || bad "INNER=1 wrote state"
unset CLAUDE_SESSION_TITLE_INNER
export CLAUDE_SESSION_TITLE=off
hook prompt "hello there"; sleep 0.3
check "CLAUDE_SESSION_TITLE=off disables" "$(fake_calls)$OUT" "0"
unset CLAUDE_SESSION_TITLE

# ---- start -----------------------------------------------------------------
new_session
echo '{"pending":"Resumed Topic Title","count":2,"lastTitledAt":2}' > "$STATE/$SID.json"
hook start
check "start emits the pending title" "$(field sessionTitle)" "Resumed Topic Title"
check "start event name" "$(field hookEventName)" "SessionStart"
hook start
check "start emits it once" "$OUT" ""

# ---- /clear, compaction, resume: the name outlives the session id ----------
# Measured 2026-11-16 on 2.1.325 (interactive, tmux): /clear starts a NEW
# session id, fires SessionStart with source "clear", and writes the carried
# name as the first custom-title record of the new transcript. A per-session
# applied list cannot know it, so the host-wide list does.
jira_on() { export CLAUDE_SESSION_JIRA=1 CLAUDE_SESSION_JIRA_DEFAULT_PROJECT=PROJ42X; }
new_sid() { N=$((N + 1)); SID="sess$N"; TP="$TMP/$SID.jsonl"; : > "$TP"; }   # same STATE, as after /clear
new_session
export CLAUDE_SESSION_LAUNCH_NAME="repo@main"; title_rec "repo@main"
user_rec "fix the dock"
hook prompt "fix the dock"; settle 1
hook prompt "second"                       # applies "Fake Canned Title"
check "setup: the title was applied" "$(field sessionTitle)" "Fake Canned Title"
new_sid; title_rec "Fake Canned Title"     # what /clear writes into the new transcript
hook start "" clear
check "/clear: start does not call the carried automatic name the owner's" "$(sget .userNamed)" "false"
check "/clear: start emits nothing for an applied name" "$OUT" ""
hook prompt "now something else entirely"; settle 2
check "/clear: the new session is retitled from its own content" "$(fake_calls)" "2"
check "/clear: the new session still counts as automatic" "$(sget .userNamed)" "false"

new_session
title_rec "Chosen By The Owner"
hook start "" clear
check "/clear after the owner's /rename: the carried name stays theirs" "$(sget .userNamed)" "true"
hook prompt "carry on"
check "/clear after a rename: never retitled" "$(fake_calls)$OUT" "0"

new_session   # resume after the 30-day prune: no state file at all, the host list remembers
mkdir -p "$STATE"; printf 'Some Old Title\n' > "$STATE/applied-titles.txt"
title_rec "Some Old Title"
hook start "" resume
check "resume with no state file: a title the host applied is automatic" "$(sget .userNamed)" "false"

new_session
echo '{"pending":"Resumed After Compact","count":4,"lastTitledAt":2}' > "$STATE/$SID.json"
hook start "" compact
check "compact: a pending title is still applied" "$(field sessionTitle)" "Resumed After Compact"

new_session; jira_on
title_rec "PROJ42X-55 Carried Title"; printf 'PROJ42X-55 Carried Title\n' > "$STATE/applied-titles.txt"
hook start "" clear
check "/clear in Jira mode: the key is recovered from the carried title" "$(sget .jiraKey)/$(sget .jiraSource)" "PROJ42X-55/title"
check "/clear in Jira mode: and the model is told" "$(field additionalContext | grep -c 'PROJ42X-55')" "1"

new_session   # the host-wide list is bounded
i=0; while [ "$i" -lt 2600 ]; do i=$((i + 1)); printf 'Old Title %s\n' "$i"; done > "$STATE/applied-titles.txt"
echo '{"pending":"Newest Title","count":1,"lastTitledAt":1}' > "$STATE/$SID.json"
hook prompt "go on"
lines=$(wc -l < "$STATE/applied-titles.txt" | tr -d ' ')
[ "$lines" -le 2000 ] && ok "the host-wide list is trimmed to 2000 ($lines)" || bad "host list not trimmed" "$lines lines"
check "the newest title is last" "$(tail -n 1 "$STATE/applied-titles.txt")" "Newest Title"
check "and the oldest are the ones dropped" "$(grep -c '^Old Title 1$' "$STATE/applied-titles.txt")" "0"

# ---- end and end-worker ----------------------------------------------------
new_session
user_rec "plan the migration of the job queue"
echo '{"count":1,"lastTitledAt":0}' > "$STATE/$SID.json"
export FAKE_CLAUDE_OUT="Job Queue Migration Plan"
worker
check "end-worker writes exactly one custom-title" "$(titles_in_tp)" "1"
check "end-worker writes exactly one agent-name" "$(names_in_tp)" "1"
check "the record carries the title" "$(grep '"type":"custom-title"' "$TP" | jq -r .customTitle)" "Job Queue Migration Plan"
check "the record is single-line JSON with the session id" "$(grep '"type":"agent-name"' "$TP" | jq -r .sessionId)" "$SID"
worker
check "a second run appends nothing" "$(titles_in_tp)/$(names_in_tp)" "1/1"

check "end-worker records the title as applied (per session)" "$(sget '.applied | index("Job Queue Migration Plan") != null')" "true"
check "and host-wide" "$(grep -cxF 'Job Queue Migration Plan' "$STATE/applied-titles.txt")" "1"
hook prompt "one more question"
check "so the appended title is never mistaken for the owner's" "$(sget .userNamed)" "false"

new_session   # the session came back to life while the model call ran
user_rec "plan the migration of the job queue"
echo '{"count":1,"lastTitledAt":0}' > "$STATE/$SID.json"
export FAKE_CLAUDE_OUT="Late Title" FAKE_CLAUDE_DELAY=2
worker & wp=$!
sleep 1; user_rec "I came back and typed more"
wait "$wp"
unset FAKE_CLAUDE_DELAY
check "live again: nothing is appended" "$(titles_in_tp)/$(names_in_tp)" "0/0"
check "live again: the title is not recorded as applied" "$(sget '.applied | length')" "0"
check "live again: it stays pending for the next start" "$(sget .pending)" "Late Title"
hook start "" resume
check "live again: the resumed session gets it at start" "$(field sessionTitle)" "Late Title"

new_session
user_rec "plan the migration"; title_rec "Chosen By The Owner"
echo '{"count":1,"lastTitledAt":0}' > "$STATE/$SID.json"
worker
check "end-worker after a user rename appends nothing" "$(titles_in_tp)/$(names_in_tp)" "1/0"
check "and calls no model" "$(fake_calls)" "0"

new_session
user_rec "just opened and closed"
worker
check "a session with no prompts is not titled" "$(titles_in_tp)/$(fake_calls)" "0/0"

# the hook itself returns at once and leaves a worker that finishes
new_session
user_rec "plan the migration of the job queue"
echo '{"count":1,"lastTitledAt":0}' > "$STATE/$SID.json"
export FAKE_CLAUDE_OUT="Detached Worker Title" FAKE_CLAUDE_DELAY=3
start_t=$(date +%s); hook end; elapsed=$(( $(date +%s) - start_t ))
[ "$elapsed" -lt 2 ] && ok "end returns without waiting for the model (${elapsed}s)" || bad "end blocked" "took ${elapsed}s"
check "end prints nothing" "$OUT" ""
has_title() { [ "$(titles_in_tp)" -ge 1 ]; }
wait_for 20 has_title && ok "the detached worker appends the title" || bad "worker never appended"
check "exactly one pair" "$(titles_in_tp)/$(names_in_tp)" "1/1"
unset FAKE_CLAUDE_DELAY

new_session
old="$STATE/oldsession.json"; echo '{}' > "$old"; touch -t 202001010000 "$old"
echo '{}' > "$STATE/fresh.json"
hook end
[ ! -e "$old" ] && [ -e "$STATE/fresh.json" ] && ok "end prunes state older than 30 days only" || bad "prune"

# ---- Jira ------------------------------------------------------------------
jira_on() { export CLAUDE_SESSION_JIRA=1 CLAUDE_SESSION_JIRA_DEFAULT_PROJECT=PROJ42X; }

new_session; jira_on; export CLAUDE_SESSION_LAUNCH_NAME="repo@main"; title_rec "repo@main"
hook prompt "please fix PROJ42X-6624 today"
check "key from the prompt" "$(sget .jiraKey)/$(sget .jiraSource)" "PROJ42X-6624/prompt"
check "the key is prefixed to the automatic title at once" "$(field sessionTitle)" "PROJ42X-6624 repo@main"
check "no nudge when a key is known" "$(field additionalContext)" ""
hook start
check "start tells the model its ticket" "$(field additionalContext | grep -c 'PROJ42X-6624')" "1"

new_session; jira_on
git init -q "$TMP/repo$N" && git -C "$TMP/repo$N" checkout -q -b feat/PROJ42X-77-parser
CWD="$TMP/repo$N"; hook prompt "start on the parser"
check "key from the git branch" "$(sget .jiraKey)/$(sget .jiraSource)" "PROJ42X-77/branch"

new_session; jira_on
mkdir -p "$TMP/dir$N/system-config-wt-6061"; CWD="$TMP/dir$N/system-config-wt-6061"
hook prompt "start on this"
check "key from a -wt-NNNN directory" "$(sget .jiraKey)/$(sget .jiraSource)" "PROJ42X-6061/dir"

new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
hook prompt "look into the flaky test"
check "the nudge is emitted on the first prompt with no key" "$(field additionalContext | grep -c 'not linked to a ticket yet')" "1"
hook prompt "and the other one"
check "the nudge is emitted once" "$(field additionalContext)" ""
asst_rec "Linked to PROJ42X-4242"
hook prompt "go on"
check "key from assistant text" "$(sget .jiraKey)/$(sget .jiraSource)" "PROJ42X-4242/assistant"

new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
hook prompt "check UTF-8 handling and the SHA-256 digest"
check "denylisted look-alikes are not keys" "$(sget '.jiraKey')" ""
check "so the nudge still fires" "$(field additionalContext | grep -c 'not linked')" "1"

for lookalike in PHP-8 PYTHON-3 COVID-19 IOS-17 E2E-1 PR-4512 ANDROID-14 NODE-22 GO-1 MACOS-26; do
  new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
  hook prompt "we should look at $lookalike for this"
  check "no allowlist: $lookalike in a prompt is not a key" "$(sget '.jiraKey')" ""
done
new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
asst_rec "I compared this with PR-4512 and the older PHP-8 notes"
hook prompt "carry on"
check "assistant text: a PR number is not adopted" "$(sget '.jiraKey')" ""
check "assistant text: and the title does not carry it" "$(field sessionTitle)" ""
check "assistant text: an unlinked mention is never a fallback key" "$(sget '.jiraSource')" ""
new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
hook prompt "please look at ABC-5"
check "no allowlist: a one-digit number is not enough" "$(sget '.jiraKey')" ""
hook prompt "please look at ABC-55"
check "no allowlist: two digits are" "$(sget '.jiraKey')" "ABC-55"

new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
asst_rec 'Linked to **PROJ42X-77** (the story). Related older work: PROJ42X-12.'
hook prompt "go on"
check "Linked to with markdown emphasis takes the linked key, not a later mention" "$(sget '.jiraKey')" "PROJ42X-77"
new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
asst_rec 'Linked to `PROJ42X-81` and also see PROJ42X-12'
hook prompt "go on"
check "Linked to with code marks" "$(sget '.jiraKey')" "PROJ42X-81"
new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
asst_rec 'Linked to _PROJ42X-90_.'
hook prompt "go on"
check "Linked to with underscores" "$(sget '.jiraKey')" "PROJ42X-90"

new_session; jira_on; export CLAUDE_SESSION_JIRA_PROJECTS="PROJ42X"; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
hook prompt "PHP-80 and PROJ42X-5 and ABC-77"
check "allowlist: only the listed project counts, one digit included" "$(sget '.jiraKey')" "PROJ42X-5"

new_session; jira_on; export CLAUDE_SESSION_JIRA_PROJECTS="PROJ42X, BSTK"; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
hook prompt "see FOO-12 for context"
check "PROJECTS set: other projects are ignored" "$(sget '.jiraKey')" ""
hook prompt "see BSTK-9 for context"
check "PROJECTS set: a listed project counts" "$(sget .jiraKey)" "BSTK-9"

new_session; jira_on; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
asst_rec "No Jira ticket needed for this one"
hook prompt "just a quick question about sed"
check "no nudge once the assistant said no ticket is needed" "$OUT" ""
check "and it is remembered" "$(sget .noTicket)" "true"

new_session; mkdir -p "$TMP/plain$N"; CWD="$TMP/plain$N"
export CLAUDE_SESSION_LAUNCH_NAME="repo@main"; title_rec "repo@main"
hook prompt "fix PROJ42X-6624 today"
check "Jira off: no key recorded" "$(sget '.jiraKey')" ""
check "Jira off: no Jira context or prefix" "$(field additionalContext)$(field sessionTitle)" ""
hook start
check "Jira off: start adds no context" "$(field additionalContext)" ""

new_session; jira_on
user_rec "wire up the exporter"; echo '{"jiraKey":"PROJ42X-1","count":1,"lastTitledAt":0}' > "$STATE/$SID.json"
gen
check "generate prefixes the key in Jira mode" "$(sget .pending)" "PROJ42X-1 Fake Canned Title"
new_session; jira_on; user_rec "wire up the exporter"
echo '{"jiraKey":"PROJ42X-1"}' > "$STATE/$SID.json"; export FAKE_CLAUDE_OUT="PROJ42X-1 Already Has It"; gen
check "and never doubles it" "$(sget .pending)" "PROJ42X-1 Already Has It"

wait_for 20 all_idle
printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
