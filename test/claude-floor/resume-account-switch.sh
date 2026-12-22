#!/usr/bin/env bash
# The resume-from-summary pass when the session began on the OTHER login.
#
# Since Claude Code 2.1.341 a headless `claude -p --resume <id>` on a login
# other than the one the session began on exits 1 before it sends anything
# ("This session was started with another account ..."). Both logins of this
# fleet read one projects folder, so every resume that moves to the other
# login meets it. The stand-in `claude` below answers with that refusal's
# text as it was read off 2.1.353 on 2026-12-21, with invented names.
#
# What is checked:
#   1. claude-resume-compact precompact reports the refusal as status 3 with
#      one line of its own, and keeps status 1 for any other failure
#   2. it does not pass --allow-account-switch by itself; it does with
#      CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH=1, and the pass then succeeds
#   3. on a terminal, claude-launch says there was no summary pass, does not
#      call it a failed compaction, and still resumes the session
#
#   bash test/claude-floor/resume-account-switch.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RC="$REPO/scripts/claude-resume-compact.sh"
LAUNCH="$REPO/scripts/claude-launch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }

# Nothing of the session that runs this suite may reach the scripts.
unset CLAUDE_CONFIG_DIR CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH CLAUDE_RESUME_COMPACT_MODEL \
      CLAUDE_SESSION_MODEL SC_FLEET_OVER SC_CLAUDE_BIN

ID="deadbeef-0000-0000-0000-000000000000"
mkdir -p "$T/home/.claude/sessions" "$T/bin" "$T/proj" "$T/tmp"
TR="$T/proj/$ID.jsonl"
printf '{"type":"user"}\n' > "$TR"

# The stand-in Claude Code. MODE decides the headless answer; an interactive
# launch (no -p) only records that it happened.
cat > "$T/bin/claude" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_DIR/argv.log"
case " $* " in *" -p "*) ;; *) exit 0 ;; esac
case " $* " in *" --allow-account-switch "*) echo "compacted"; exit 0 ;; esac
case "$(cat "$STUB_DIR/mode")" in
  refuse) echo "Failed to resume session: This session was started with another account, and this run would send its history using staff@corp.example (Example Team), whose organization's admins may be able to read it." >&2; exit 1 ;;
  broken) echo "API Error: 529 overloaded" >&2; exit 1 ;;
  three)  echo "something else went wrong" >&2; exit 3 ;;
  quoted) echo "The summary mentions: This session was started with another account" ; exit 1 ;;
  *)      echo "compacted"; exit 0 ;;
esac
STUB
chmod +x "$T/bin/claude"

pre() {  # pre <mode> [VAR=value...]: one precompact; RC_ST and RC_ERR
  printf '%s' "$1" > "$T/mode"; shift
  : > "$T/argv.log"
  RC_ERR="$(env HOME="$T/home" TMPDIR="$T/tmp" STUB_DIR="$T" SC_CLAUDE_BIN="$T/bin/claude" "$@" \
            bash "$RC" precompact "$TR" 2>&1 >/dev/null)"
  RC_ST=$?
}

echo "1. the refusal is its own status"
pre refuse
is    "another login's session: status 3" "$RC_ST" "3"
has   "... with one line that says which case it is" "$RC_ERR" "began on the other Claude login"
has   "... and names the way to allow it" "$RC_ERR" "CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH=1"
hasnt "... without repeating the account Claude Code named" "$RC_ERR" "corp.example"
has   "Claude Code's own words are kept in the log" "$(cat "$T/home/.cache/system-config/claude-resume-compact.log")" "This session was started with another account"
is    "nothing is left in the temporary folder" "$(find "$T/tmp" -type f | wc -l | tr -d ' ')" "0"
pre broken
is    "any other failure stays status 1" "$RC_ST" "1"
hasnt "... and is not described as the other login's" "$RC_ERR" "other Claude login"
pre three
is    "Claude Code's own status 3 is an ordinary failure, not the refusal" "$RC_ST" "1"
pre quoted
is    "the phrase without Claude Code's own opening is not the refusal" "$RC_ST" "1"
pre refuse
pre broken
hasnt "an earlier run's refusal in the log is not read as this run's" "$RC_ERR" "other Claude login"
pre fine
is    "a pass that works is status 0" "$RC_ST" "0"

echo "2. the pass never overrides the refusal by itself"
pre refuse
hasnt "no --allow-account-switch unless asked" "$(cat "$T/argv.log")" "--allow-account-switch"
has   "the headless call is still strict about MCP" "$(cat "$T/argv.log")" "--strict-mcp-config --mcp-config"
pre refuse CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH=1
has   "CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH=1 adds the flag" "$(cat "$T/argv.log")" "-p --resume $ID --allow-account-switch"
is    "... and the pass then succeeds" "$RC_ST" "0"
pre refuse CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH=yes
hasnt "only the value 1 turns it on" "$(cat "$T/argv.log")" "--allow-account-switch"

echo "3. claude-launch on a terminal"
# pick and measure are answered by a stand-in (the transcript is one line);
# precompact is the real script, so the status it reports is the real one.
cat > "$T/bin/claude-resume-compact" <<STUB
#!/bin/sh
case "\$1" in
  pick)    printf '%s\n' "$TR" ;;
  measure) echo "tokens=250000 idle_min=95 name=probe threshold_tokens=100000 threshold_min=1" ;;
  *)       exec /bin/bash "$RC" "\$@" ;;
esac
STUB
chmod +x "$T/bin/claude-resume-compact"
# The caller's PATH without a real fleet, launcher or Claude Code in it: the
# launcher must not ask this Mac's router or start this Mac's program.
BASEPATH=""
_oldifs="$IFS"; IFS=:
for _d in $PATH; do
  [ -n "$_d" ] && [ ! -x "$_d/fleet" ] && [ ! -x "$_d/claude" ] && BASEPATH="${BASEPATH:+$BASEPATH:}$_d"
done
IFS="$_oldifs"
cat > "$T/run-launch.sh" <<RUN
#!/bin/bash
cd "$T/proj" || exit 1
export HOME="$T/home" TMPDIR="$T/tmp" STUB_DIR="$T" SC_CLAUDE_BIN="$T/bin/claude" PATH="$T/bin:$BASEPATH"
export CLAUDE_TCC_INHERIT=1 SC_DISCLAIM_EXEC=
unset TMUX CLAUDE_CONFIG_DIR
exec /bin/bash "$LAUNCH" --login extended -r "$ID" 2>"$T/launch.err"
RUN
chmod +x "$T/run-launch.sh"
launch() { printf '%s' "$1" > "$T/mode"; : > "$T/argv.log"; : > "$T/launch.err"
           /usr/bin/python3 "$REPO/test/claude-tcc/ptyrun.py" "$T/run-launch.sh" >/dev/null 2>&1; }

launch refuse
err="$(tr '\r' '\n' < "$T/launch.err")"
has   "it says there was no summary pass" "$err" "no summary pass for a session of the other login; resuming as-is"
hasnt "it does not call that a failed compaction" "$err" "did not complete"
has   "it passes on the one-line reason" "$err" "began on the other Claude login"
is    "the interactive resume still starts" "$(grep -c -- "-r $ID" "$T/argv.log" | tr -d ' ')" "1"
launch broken
err="$(tr '\r' '\n' < "$T/launch.err")"
has   "a real failure is still reported as one" "$err" "the compaction did not complete; resuming as-is"
launch fine
err="$(tr '\r' '\n' < "$T/launch.err")"
has   "a pass that works is reported as before" "$err" "resuming from the summary"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
