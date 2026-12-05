#!/usr/bin/env bash
#
# claude-launch's start-up path (2026-12-05): what a bare `claude` waits for.
#   - the executable's resolution and the worktree enrolment run beside the
#     route, so a slow route, a slow claude-tcc and a slow enrolment cost the
#     slowest of the three, not their sum;
#   - the enrolment still finishes before the session starts, for the -C dir;
#   - a session name is made unique from the identities' registries on disk
#     and the launcher's own records, and `claude agents` is never started.
# Stub claude, claude-tcc, fleet and agent-worktree-lifecycle; a real pty
# (naming only happens with a terminal on stdin). Offline, scratch HOME.
#
#   bash test/fleet/launch-startup.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAUNCH="$REPO/scripts/claude-launch.sh"
PTY="$REPO/test/claude-tcc/ptyrun.py"
W="$(mktemp -d)"
LIVE=""
trap '[ -n "$LIVE" ] && kill $LIVE 2>/dev/null; rm -rf "$W"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3' in: $2)" ;; *) ok "$1" ;; esac; }

mkdir -p "$W/bin" "$W/home" "$W/proj" "$W/other" "$W/fx" "$W/tmp"
export HOME="$W/home" FX="$W/fx" SC_FLEET_BOUND=3 TMPDIR="$W/tmp"
unset XDG_CACHE_HOME XDG_STATE_HOME CLAUDE_CONFIG_DIR CLAUDE_PERSONAL_CONFIG_DIR CLAUDE_SESSION_MODEL

now_ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }

# claude: records its argv and when it started; `agents` is logged so a test can
# say it was never asked.
cat > "$W/bin/claude" <<'STUB'
#!/bin/sh
[ "$1" = "agents" ] && { echo agents >> "$FX/agents.calls"; printf '[]\n'; exit 0; }
printf 'ARGV=%s\nAT=%s\n' "$*" "$(python3 -c 'import time; print(int(time.time() * 1000))')" > "$FX/claude.rec"
STUB
# claude-tcc: `path --refresh` answers the stub claude after $FX/tcc.sleep.
cat > "$W/bin/claude-tcc" <<STUB
#!/bin/sh
[ -e "\$FX/tcc.sleep" ] && sleep "\$(cat "\$FX/tcc.sleep")"
printf '%s\n' "$W/bin/claude"
STUB
# agent-worktree-lifecycle: records the directory and when it finished.
cat > "$W/bin/agent-worktree-lifecycle" <<'STUB'
#!/bin/sh
[ -e "$FX/begin.sleep" ] && sleep "$(cat "$FX/begin.sleep")"
printf 'DIR=%s\nDONE=%s\n' "$2" "$(python3 -c 'import time; print(int(time.time() * 1000))')" > "$FX/begin.rec"
STUB
# fleet: not paused; route answers the personal login after $FX/route.sleep.
cat > "$W/bin/fleet" <<'STUB'
#!/bin/sh
case "$1" in
  pause) exit 1 ;;
  route)
    [ -e "$FX/route.sleep" ] && sleep "$(cat "$FX/route.sleep")"
    printf '{"tool":"claude","account":"personal","state":"on-pace","model":"opus","effort":"high","reason":"r","fallbacks":[]}\n'
    exit 0 ;;
esac
exit 0
STUB
chmod +x "$W/bin/"*
JQDIR="$(dirname "$(command -v jq)")"
export PATH="$W/bin:/usr/bin:/bin:$JQDIR"

launch() {   # launch <dir> <args...>: under a pty, from <dir>
  local dir="$1"; shift
  rm -f "$FX/claude.rec" "$FX/begin.rec"
  START=$(now_ms)
  ( cd "$dir" && python3 "$PTY" bash "$LAUNCH" "$@" ) > "$W/out" 2>&1
}
field() { grep "^$1=" "$2" 2>/dev/null | head -1 | cut -d= -f2-; }

# -- the slow steps overlap ----------------------------------------------------
# One untimed launch first: macOS assesses a freshly written executable on its
# first exec (measured 2026-12-05: a new `sleep 0.6` stub took 918 ms once,
# then 615-620), which would be charged to whichever step ran it.
launch "$W/proj" --login auto --dry-run
for s in claude-tcc agent-worktree-lifecycle; do "$W/bin/$s" warm >/dev/null 2>&1; done
rm -f "$FX/begin.rec" "$FX/claude.rec"
printf '0.6\n' > "$FX/route.sleep"; printf '0.6\n' > "$FX/tcc.sleep"; printf '0.6\n' > "$FX/begin.sleep"
launch "$W/proj" --login auto
took=$(( $(field AT "$FX/claude.rec") - START ))
if [ "$took" -lt 1200 ]; then ok "route, claude-tcc and the enrolment (0.6 s each) overlap: the session started after ${took} ms"
else bad "route, claude-tcc and the enrolment (0.6 s each) do not overlap: ${took} ms (two in series is 1200+, all three 1800+)"; fi
is "the enrolment finished before the session started" \
  "$([ "$(field DONE "$FX/begin.rec")" -le "$(field AT "$FX/claude.rec")" ] && echo yes || echo no)" "yes"
is "the enrolment named the session's directory" "$(field DIR "$FX/begin.rec")" "$W/proj"
case "$(field ARGV "$FX/claude.rec")" in
  "-n proj --model opus --effort high /color "*) ok "the route's model and effort, the name and the colour reach claude" ;;
  *) bad "unexpected argv: $(field ARGV "$FX/claude.rec")" ;;
esac
rm -f "$FX/route.sleep" "$FX/tcc.sleep" "$FX/begin.sleep"

# -C: the enrolment is of the -C directory, and still precedes the session.
printf '0.3\n' > "$FX/begin.sleep"
launch "$W/proj" --login auto -C "$W/other"
is "with -C the enrolment names that directory" "$(field DIR "$FX/begin.rec")" "$W/other"
is "...and finished before the session" \
  "$([ "$(field DONE "$FX/begin.rec")" -le "$(field AT "$FX/claude.rec")" ] && echo yes || echo no)" "yes"
rm -f "$FX/begin.sleep"
launch "$W/proj" --login auto -C "$W/no-such-dir"
is "a -C directory that does not exist: no enrolment, no session" "$([ -e "$FX/begin.rec" ] || [ -e "$FX/claude.rec" ] && echo ran || echo none)" "none"

# -- names come from the registries, never from `claude agents` ---------------
rm -f "$FX/agents.calls"
sleep 300 & LIVE="$!"
sleep 300 & LIVE="$LIVE $!"
set -- $LIVE
mkdir -p "$HOME/.claude/sessions" "$HOME/.claude-personal/sessions"
printf '{"pid":%s,"name":"proj","kind":"interactive"}' "$1" > "$HOME/.claude/sessions/$1.json"
printf '{"pid":%s,"name":"proj-2","kind":"interactive"}' "$2" > "$HOME/.claude-personal/sessions/$2.json"
printf '{"pid":999999,"name":"proj-3"}' > "$HOME/.claude/sessions/999999.json"   # a dead pid
printf '{"pid":%s,"na' "$1" > "$HOME/.claude/sessions/$1.json.tmp"                # not a registry file
launch "$W/proj" --login auto
case "$(field ARGV "$FX/claude.rec")" in
  "-n proj-3 "*) ok "a name both identities' live sessions hold is skipped; a dead pid's is free" ;;
  *) bad "unexpected name: $(field ARGV "$FX/claude.rec")" ;;
esac
is "claude agents is never started for the name" "$(cat "$FX/agents.calls" 2>/dev/null)" ""
is "the launcher records the name it gave, under its pid" "$(cat "$HOME/.cache/system-config/claude-launch-names/"* 2>/dev/null | sort | tr '\n' ' ')" "proj-3 "

# A launch whose session has not written its registry entry yet is still seen.
rm -f "$HOME/.cache/system-config/claude-launch-names/"*
printf 'proj-3\n' > "$HOME/.cache/system-config/claude-launch-names/$2"
launch "$W/proj" --login auto
case "$(field ARGV "$FX/claude.rec")" in
  "-n proj-4 "*) ok "a live launch's own record holds its name" ;;
  *) bad "unexpected name: $(field ARGV "$FX/claude.rec")" ;;
esac
printf 'proj-9\n' > "$HOME/.cache/system-config/claude-launch-names/999998"
launch "$W/proj" --login auto
is "a dead launch's record is dropped" "$([ -e "$HOME/.cache/system-config/claude-launch-names/999998" ] && echo kept || echo dropped)" "dropped"

# A torn registry file (a session writing it right now) costs only itself.
printf '{"pid":%s,"name":"pr' "$1" > "$HOME/.claude/sessions/$1.json"
rm -f "$HOME/.cache/system-config/claude-launch-names/"*
launch "$W/proj" --login auto
case "$(field ARGV "$FX/claude.rec")" in
  "-n proj "*) ok "a torn registry file is skipped, the others are still read" ;;
  *) bad "unexpected name with a torn file: $(field ARGV "$FX/claude.rec")" ;;
esac

# --dry-run records nothing.
rm -f "$HOME/.cache/system-config/claude-launch-names/"*
launch "$W/proj" --login auto --dry-run
is "--dry-run records no name" "$(ls "$HOME/.cache/system-config/claude-launch-names" 2>/dev/null | wc -l | tr -d ' ')" "0"
left=0
for d in "$TMPDIR"/claude-launch-prep.*; do [ -d "$d" ] && left=$((left + 1)); done
is "no prep directory is left behind" "$left" "0"

# Under /bin/bash 3.2 too (the launcher is started by whatever bash is first).
if [ -x /bin/bash ]; then
  rm -f "$HOME/.cache/system-config/claude-launch-names/"*
  printf '{"pid":%s,"name":"proj","kind":"interactive"}' "$1" > "$HOME/.claude/sessions/$1.json"
  rm -f "$FX/claude.rec"
  ( cd "$W/proj" && python3 "$PTY" /bin/bash "$LAUNCH" --login auto ) > "$W/out" 2>&1
  case "$(field ARGV "$FX/claude.rec")" in
    "-n proj-3 "*) ok "/bin/bash 3.2: the same name" ;;
    *) bad "/bin/bash 3.2: unexpected name: $(field ARGV "$FX/claude.rec") ($(tail -3 "$W/out"))" ;;
  esac
fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
