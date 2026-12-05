#!/usr/bin/env bash
# claude-sudo-session, end to end, with STUBS in place of sudo and osascript
# (`CLAUDE_SUDO_SUDO`, `CLAUDE_SUDO_OSASCRIPT`). That is the whole point of
# this rewrite: with the real binaries hardcoded, the lock, the dialog, the
# install and `--end`-with-a-grant paths were never executed, and on a host
# that already has passwordless sudo the "declined" assertions passed
# trivially (PR #57 review, finding 6). Nothing here touches /etc, raises a
# dialog or calls the real sudo; the grant is a scratch file and the stubs
# decide what sudo and the dialog "do".
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/claude-sudo-session.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
yes_sudo() { if bash "$S" --needs-sudo "$1" ; then ok "runs sudo: $2"; else bad "runs sudo: $2 -- not detected"; fi; }
no_sudo()  { if bash "$S" --needs-sudo "$1" ; then bad "no sudo: $2 -- falsely detected"; else ok "no sudo: $2"; fi; }
# The dialog's arguments after the -e lines are: script, prompt, then the four
# data items (the shell's $0..$3); the prompt is the fifth from the end.
osa_prompt() { python3 -c 'import sys; a=open(sys.argv[1],"rb").read().split(b"\0")[:-1]; print(a[-5].decode())' "$OSA_ARGV"; }
exists()   { [ -e "$1" ] && echo yes || echo no; }

# ---- the stubs -----------------------------------------------------------
# sudo: `-n true` succeeds only while the scratch grant exists (which is what
# a NOPASSWD rule in sudoers.d means); `-n /bin/rm -f <path>` removes it and
# records the call, so the suite can tell a removal from a no-op.
cat > "$T/sudo" <<'STUB'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "$SUDO_CALLS"
[ "${1:-}" = "-n" ] || exit 1
shift
case "${1:-}" in
  true) [ -e "$FAKE_GRANT" ] && exit 0 || exit 1 ;;
  /bin/rm) [ -n "${STUB_RM_REFUSED:-}" ] && exit 1   # a dated rule past its NOTAFTER
           shift; [ "${1:-}" = "-f" ] && shift; rm -f "$@"; exit 0 ;;
esac
exit 1
STUB
# osascript: STUB_MODE decides. install = write the grant and exit 0 (a human
# who typed the password); cancel = exit 1 leaving nothing; slow-install =
# write the grant, then outlive the bound so run_bounded kills the group --
# the case where the old `&&` wrote "declined" over a working grant.
cat > "$T/osascript" <<'STUB'
#!/usr/bin/env bash
set -u
printf 'called\n' >> "$OSA_CALLS"
# The argv, NUL-separated, so a test can prove what reached the dialog as
# AppleScript source (nothing) and what reached it as data.
printf '%s\0' "$@" > "$OSA_ARGV"
case "${STUB_MODE:-cancel}" in
  install)      printf 'granted\n' > "$FAKE_GRANT"; exit 0 ;;
  slow-install) printf 'granted\n' > "$FAKE_GRANT"; sleep 30; exit 0 ;;
  *)            exit 1 ;;
esac
STUB
chmod +x "$T/sudo" "$T/osascript"

GRANT="$T/grant"
export FAKE_GRANT="$GRANT"
export SUDO_CALLS="$T/sudo.calls" OSA_CALLS="$T/osa.calls" OSA_ARGV="$T/osa.argv"

# run_hook <state-dir> <session> <command> [extra env assignments...]
run_hook() {
  local state="$1" session="$2" cmd="$3"; shift 3
  : > "$SUDO_CALLS"; : > "$OSA_CALLS"
  HOOK_OUT=$(printf '{"session_id":"%s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s"}}' "$session" "$cmd" \
    | env CLAUDE_SUDO_STATE="$state" CLAUDE_SUDO_LOG="$T/log" CLAUDE_SUDO_GRANT="$GRANT" CLAUDE_SUDO_TEST=1 \
          CLAUDE_SUDO_SUDO="$T/sudo" CLAUDE_SUDO_OSASCRIPT="$T/osascript" \
          "$@" bash "$S" 2>"$T/err")
  HOOK_RC=$?
}
run_end() {   # run_end <state-dir> <reason-json-or-empty> [extra env...]
  local state="$1" body="$2"; shift 2
  : > "$SUDO_CALLS"
  printf '%s' "$body" | env CLAUDE_SUDO_STATE="$state" CLAUDE_SUDO_LOG="$T/log" \
    CLAUDE_SUDO_GRANT="$GRANT" CLAUDE_SUDO_TEST=1 CLAUDE_SUDO_SUDO="$T/sudo" "$@" bash "$S" --end >/dev/null 2>&1
}

echo "================ commands that really run sudo ================"
yes_sudo 'sudo -n true'                       'the first word'
yes_sudo '/usr/bin/sudo id'                   'the first word, by absolute path'
yes_sudo 'make && sudo make install'          'after &&'
yes_sudo 'false || sudo id'                   'after ||'
yes_sudo 'true; sudo id'                      'after ;'
yes_sudo 'cat f | sudo tee /etc/x'            'after a pipe'
yes_sudo 'sudo id &'                          'backgrounded'
yes_sudo 'SYSTEM=1 sudo pmset -a disablesleep' 'behind a leading VAR=value'
yes_sudo '(sudo id)'                          'inside a subshell'
yes_sudo "$(printf 'cd /tmp\nsudo id')"       'on a second line'
# PR #57 review, finding 7: the wrappers and keywords a sudo hides behind.
yes_sudo 'if true; then sudo id; fi'          'after then'
yes_sudo 'if false; then :; else sudo id; fi' 'after else'
yes_sudo 'for f in a; do sudo id; done'       'after do'
yes_sudo 'x=$(sudo id)'                       'inside a command substitution'
yes_sudo 'echo a | xargs sudo tee /etc/x'     'behind xargs'
yes_sudo 'time sudo id'                       'behind time'
yes_sudo 'env sudo id'                        'behind env'
yes_sudo 'exec sudo id'                       'behind exec'
yes_sudo 'nohup sudo id'                      'behind nohup'
yes_sudo 'command sudo id'                    'behind command'
yes_sudo '! sudo id'                          'behind a negation'

echo
echo "================ commands that only mention it ================"
no_sudo 'echo sudo'                           'sudo as an argument'
no_sudo 'grep -rn sudo /etc'                  'sudo as a search term'
no_sudo 'ls -la /etc/sudoers.d'               'sudo only in a path'
no_sudo 'echo pseudo-random'                  'a word that merely contains it'
no_sudo 'sudoedit /etc/hosts'                 'sudoedit is a different program'
no_sudo 'echo "the sudoers file"'             'sudo inside a longer word in a string'

echo
echo "================ the documented false positive ================"
# The predicate cuts on shell separators without parsing quoting, so a sudo
# inside a quoted string reads as a segment. Pinned as behaviour, not wished
# away: the cost is one dialog that `sudo -n true` then proves unnecessary.
yes_sudo 'echo "a | sudo b"'                  'a pipe inside quotes (accepted cost)'

echo
echo "================ the script root would be asked to run ================"
# H4 (round-3 security review): the grant path used to be spliced, from
# $CLAUDE_SUDO_GRANT -- an environment variable a project's .claude/settings.json
# can set -- into the root script's source. The script is now one fixed text and
# everything variable reaches it as a positional argument, so it is pinned two
# ways: its bytes do not depend on the environment at all, and the values it is
# handed are validated.
G="$T/grant.sh"
bash "$S" --print-grant-script > "$G"
user="$(id -un)"
if grep -qF "%s ALL=(ALL) NOTAFTER=%s NOPASSWD: ALL" "$G"; then ok "the rule grants NOPASSWD: ALL until a NOTAFTER deadline"
else bad "the rule is not NOTAFTER-dated NOPASSWD: ALL"; fi
# Review F15: the deadline is sudo's to enforce, taken when root runs the
# script, from the numeric TTL alone.
if grep -qF 'd=$(/bin/date -u -v+"${ttl}"S +%Y%m%d%H%M%SZ)' "$G"; then ok "the deadline is install time + the TTL argument, in UTC"
else bad "no UTC install-time deadline in the grant script"; fi
hostile='/etc/sudoers.d/x"; touch /tmp/claude-sudo-pwned; "'
same=$(CLAUDE_SUDO_GRANT="$hostile" CLAUDE_SUDO_TTL='1; touch /tmp/claude-sudo-pwned' CLAUDE_SUDO_TEST=1 \
  bash "$S" --print-grant-script | cmp - "$G" && echo same)
is "the script's text does not depend on GRANT, TTL or anything else in the environment" "$same" "same"
if grep -qF 'claude-sudo-pwned' "$G" || grep -qF "$user" "$G" || grep -qF '/etc/sudoers.d/zz-claude-session' "$G"; then
  bad "a value (user, path or payload) is written into the script's source"
else ok "no user name, path or payload is written into the script's source"; fi
if grep -q 'chmod 0440' "$G"; then ok "the file is chmod 0440"; else bad "no chmod 0440"; fi
if grep -q 'chown root:wheel' "$G"; then ok "the file is chown root:wheel"; else bad "no chown root:wheel"; fi
chk=$(grep -n 'visudo -c -f' "$G" | head -1 | cut -d: -f1)
mv_=$(grep -n '/bin/mv' "$G" | head -1 | cut -d: -f1)
if [ -n "$chk" ] && [ -n "$mv_" ] && [ "$chk" -lt "$mv_" ]; then
  ok "visudo -c runs BEFORE the rename"
else bad "visudo -c does not run before the rename (check=$chk mv=$mv_)"; fi
if grep -q 'rm -f "\$t"' "$G"; then ok "a file that fails the check is removed"; else bad "no cleanup on a failed check"; fi
if grep -qF '/.$(basename "$grant").XXXXXX' "$G"; then ok "the temp name starts with a dot and carries another"
else bad "the temp file name is not dot-prefixed with a random suffix"; fi
# PR #57 review, finding 1: the sleeper is gone; the cap is the file's mtime.
if grep -q 'sleep' "$G"; then bad "a backgrounded sleeper is back -- the cap must be state"
else ok "no backgrounded sleeper (the cap is the grant's own mtime)"; fi

echo
echo "================ the values root is handed are data, and validated ================"
argv() { env "$@" bash "$S" --print-grant-argv | tr '\n' ' '; }
want="claude-sudo-grant /etc/sudoers.d/zz-claude-session $user 3600 "
is "defaults: fixed path, this user, a 1 hour TTL (arguments 0..3)" "$(argv)" "$want"
is "a TTL that is not a number is replaced by the 1 hour cap" "$(argv CLAUDE_SUDO_TTL='1; touch /tmp/claude-sudo-pwned')" "$want"
is "a TTL over 1 hour is cut to 1 hour" "$(argv CLAUDE_SUDO_TTL=43200)" "$want"
is "a shorter TTL is honoured" "$(argv CLAUDE_SUDO_TTL=600)" "claude-sudo-grant /etc/sudoers.d/zz-claude-session $user 600 "
is "a hostile CLAUDE_SUDO_GRANT never becomes the path root is given" "$(argv CLAUDE_SUDO_GRANT="$hostile")" "$want"
is "nor does a well-formed one elsewhere, without the test flag" "$(argv CLAUDE_SUDO_GRANT=/etc/sudoers.d/other)" "$want"
is "nor does one under the test flag when sudo is the real one" "$(argv CLAUDE_SUDO_GRANT=/etc/sudoers.d/other CLAUDE_SUDO_TEST=1)" "$want"
is "nor does one under the test flag and a stubbed sudo: root's path is never overridable" \
   "$(argv CLAUDE_SUDO_GRANT=/etc/sudoers.d/other CLAUDE_SUDO_TEST=1 CLAUDE_SUDO_SUDO=/bin/true)" "$want"
# The root script re-checks its own arguments, as defence in depth: it runs
# here (as this user, harmlessly) because every refusal happens before it
# creates anything. A path that would pass would reach mktemp, so none is run.
root() { bash -c "$(cat "$G")" "$@" >/dev/null 2>&1; echo $?; }
is "root's script refuses a path carrying a quote and a command" "$(root x "$hostile" "$user" 3600)" "2"
is "... a path outside /etc/sudoers.d"                          "$(root x /etc/passwd "$user" 3600)" "2"
is "... a path that climbs out of it"                           "$(root x '/etc/sudoers.d/../passwd' "$user" 3600)" "2"
is "... the directory's own parent"                             "$(root x '/etc/sudoers.d/..' "$user" 3600)" "2"
is "... a path with a newline in it"                            "$(root x "$(printf '/etc/sudoers.d/a\n/tmp/b')" "$user" 3600)" "2"
is "... a name with a dot (sudo would ignore the file)"          "$(root x /etc/sudoers.d/a.b "$user" 3600)" "2"
is "... a user name that is not a plain word"                   "$(root x /etc/sudoers.d/zz "a ALL=(ALL) NOPASSWD: ALL #" 3600)" "2"
is "... a TTL that is not a number"                             "$(root x /etc/sudoers.d/zz "$user" '60; id')" "2"
is "... a TTL over one hour"                                    "$(root x /etc/sudoers.d/zz "$user" 43200)" "2"
is "... a missing argument"                                     "$(root x /etc/sudoers.d/zz "$user")" "2"

echo
echo "================ the rule really parses ================"
# The grant script's own date and printf lines, run here against a scratch
# file, so what visudo checks is byte for byte what root would install.
# shellcheck disable=SC2034  # ttl, user, d and t are read by the eval'd lines
d=""
# shellcheck disable=SC2034
ttl=3600; eval "$(grep -E '^d=\$\(/bin/date ' "$G")"
# shellcheck disable=SC2034
t="$T/rule"; eval "$(grep -E "^printf '%s ALL=" "$G")"
chmod 0440 "$T/rule"
if /usr/sbin/visudo -c -f "$T/rule" >/dev/null 2>&1; then ok "visudo -c accepts the generated line ($(cat "$T/rule"))"
else bad "visudo -c rejects the generated line: $(cat "$T/rule")"; fi
rm -f "$T/rule"; printf '%s ALL=(ALL) NOTAFTER=bogus NOPASSWD: ALL\n' "$user" > "$T/rule"
if /usr/sbin/visudo -c -f "$T/rule" >/dev/null 2>&1; then bad "visudo -c accepts a malformed NOTAFTER (so the check proves nothing)"
else ok "and rejects a malformed NOTAFTER, so the check before the rename means something"; fi
# But only its form: an impossible month passes (review L4), so the date's
# correctness is date(1)'s, which writes it. Pinned so the comments stay true.
rm -f "$T/rule"; printf '%s ALL=(ALL) NOTAFTER=20261399120000Z NOPASSWD: ALL\n' "$user" > "$T/rule"
if /usr/sbin/visudo -c -f "$T/rule" >/dev/null 2>&1; then ok "yet accepts month 13: visudo checks the stamp's form, not the date"
else bad "visudo -c now rejects month 13; the comments in claude-sudo-session.sh undersell it"; fi

echo
echo "================ the dialog says who is asking, and what the grant is ================"
# H4: the dialog used to promise "12 hours (removed at session end)" for a rule
# that covers every process of the user and survives /clear and --resume. The
# text must be true: its width, its length, and the two ways it ends.
if grep -q 'with prompt (item 2 of argv)' "$S"; then
  ok "the prompt is passed as an argument, not interpolated"
else bad "the prompt is not an argv item"; fi
state="$T/state-p"; rm -f "$GRANT"
run_hook "$state" sp 'sudo -n true' STUB_MODE=install
prompt=$(osa_prompt)
case "$prompt" in *"Claude Code"*) ok "the prompt names Claude Code" ;; *) bad "the prompt does not name who is asking: $prompt" ;; esac
case "$prompt" in *"every program you run"*"not only Claude"*) ok "it says the grant covers every program, not only Claude" ;; *) bad "the prompt hides the grant's width: $prompt" ;; esac
case "$prompt" in *"for 1 hour"*) ok "it says 1 hour" ;; *) bad "the prompt does not say 1 hour: $prompt" ;; esac
case "$prompt" in *"12 hours"*) bad "the prompt still says 12 hours" ;; *) ok "and no longer says 12 hours" ;; esac
case "$prompt" in *"/clear and resume do not end it"*) ok "it says /clear and resume do not end it" ;; *) bad "the prompt is silent about /clear and resume: $prompt" ;; esac
rm -f "$GRANT"
run_hook "$T/state-p2" sp2 'sudo -n true' STUB_MODE=install CLAUDE_SUDO_TTL=600
p2=$(osa_prompt)
case "$p2" in *"for 10 minutes"*) ok "a shorter TTL is stated in minutes" ;; *) bad "a shorter TTL is not stated: $p2" ;; esac
rm -f "$GRANT"

echo
echo "================ nothing the environment says reaches the dialog as code ================"
# The hook end to end with a hostile CLAUDE_SUDO_GRANT and no test flag: the
# value is not in the AppleScript, not in the script root runs, and not among
# the arguments root's script is handed; the fixed path is.
state="$T/state-q"; rm -f "$GRANT"
: > "$SUDO_CALLS"; : > "$OSA_CALLS"
printf '{"session_id":"sq","tool_input":{"command":"sudo id"}}' \
  | env CLAUDE_SUDO_STATE="$state" CLAUDE_SUDO_LOG="$T/log" CLAUDE_SUDO_GRANT="$hostile" \
        CLAUDE_SUDO_SUDO="$T/sudo" CLAUDE_SUDO_OSASCRIPT="$T/osascript" STUB_MODE=install \
        bash "$S" >/dev/null 2>"$T/err"
is "the dialog was raised" "$(wc -l < "$OSA_CALLS" | tr -d ' ')" "1"
if tr '\0' '\n' < "$OSA_ARGV" | grep -qF 'claude-sudo-pwned'; then bad "the hostile value reached the dialog's arguments"
else ok "the hostile value is in none of the dialog's arguments (script, prompt, data)"; fi
if tr '\0' '\n' < "$OSA_ARGV" | grep -qxF '/etc/sudoers.d/zz-claude-session'; then ok "root is handed the fixed grant path as an argument"
else bad "the fixed grant path is not among the arguments"; fi
if grep -q 'ignoring CLAUDE_SUDO_GRANT' "$T/log"; then ok "and the log says the override was ignored"
else bad "an ignored CLAUDE_SUDO_GRANT is not logged"; fi
rm -f "$GRANT"

echo
echo "================ the AppleScript hands every argument to root as data ================"
# The hook's own AppleScript lines, run here without the administrator clause
# (which needs a human) against a script that prints what it was given.
if [ -x /usr/bin/osascript ]; then
  as=(); while IFS= read -r l; do as+=(-e "${l// with administrator privileges/}"); done < <(bash "$S" --print-applescript)
  probe='printf "[%s]" "$0" "$1" "$2"'
  out=$(/usr/bin/osascript "${as[@]}" "$probe" "p" 'arg0' "$hostile" "it's \$(id) \"q\"" 2>&1)
  is "a quote, a command substitution and an apostrophe arrive as plain arguments" "$out" "[arg0][$hostile][it's \$(id) \"q\"]"
else ok "osascript is not available here: AppleScript hand-off not exercised"; fi

echo
echo "================ the hook decides nothing ================"
state="$T/state-a"
rm -f "$GRANT"
run_hook "$state" s1 'echo hello'
is "a non-sudo command exits 0"         "$HOOK_RC"  "0"
is "a non-sudo command prints nothing"  "$HOOK_OUT" ""
is "a non-sudo command never calls sudo" "$(wc -l < "$SUDO_CALLS" | tr -d ' ')" "0"

echo
echo "================ the dialog installs the grant ================"
state="$T/state-b"; rm -f "$GRANT"
run_hook "$state" s2 'sudo -n true' STUB_MODE=install
is "the dialog was raised"          "$(wc -l < "$OSA_CALLS" | tr -d ' ')" "1"
is "the grant now exists"           "$(exists "$GRANT")" "yes"
is "the hook still exits 0"         "$HOOK_RC" "0"
is "the hook prints nothing"        "$HOOK_OUT" ""
is "no declined stamp was written"  "$(exists "$state/s2.declined")" "no"
is "the lock was released"          "$(exists "$state/dialog.lock")" "no"
# Linus review L1: the hook passed "$LOG" to log(), which takes the message
# alone, so every live line began with the log's own path. One shared helper
# (lib/log.sh log_quiet) now serves this hook and the delegation guard.
last=$(tail -n 1 "$T/log" 2>/dev/null)
case "$last" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\ [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\ grant\ installed\ at\ "$GRANT"*)
    ok "the log line is '<timestamp> <message>'" ;;
  *) bad "the log line is not '<timestamp> grant installed at ...': '$last'" ;;
esac
if grep -qF "$T/log" "$T/log"; then bad "a log line carries the log's own path"; else ok "no log line carries the log's own path"; fi
if grep -q '^say()' "$S"; then bad "the hook defines its own say() again"; else ok "the hook uses lib/log.sh's log_quiet, not a copy"; fi

echo
echo "================ a second session pays no dialog ================"
run_hook "$T/state-c" s3 'sudo id' STUB_MODE=cancel
is "no dialog while the grant stands" "$(wc -l < "$OSA_CALLS" | tr -d ' ')" "0"
is "the hook exits 0"                 "$HOOK_RC" "0"

echo
echo "================ a cancelled dialog gives up once ================"
state="$T/state-d"; rm -f "$GRANT"
run_hook "$state" s4 'sudo id' STUB_MODE=cancel
is "the dialog was raised"           "$(wc -l < "$OSA_CALLS" | tr -d ' ')" "1"
is "a declined stamp was written"    "$(exists "$state/s4.declined")" "yes"
is "the hook still exits 0"          "$HOOK_RC" "0"
is "it says so on stderr, once"      "$(grep -c 'no administrator grant' "$T/err")" "1"
is "stdout stays empty"              "$HOOK_OUT" ""
is "the lock was released"           "$(exists "$state/dialog.lock")" "no"
run_hook "$state" s4 'sudo id' STUB_MODE=cancel
is "the same session never asks again" "$(wc -l < "$OSA_CALLS" | tr -d ' ')" "0"

echo
echo "================ a grant installed at the bound is not 'declined' ================"
# PR #57 review, finding 2: run_bounded kills the process GROUP, so a dialog
# answered in its last moments installs the grant and is killed anyway. The
# verdict has to be the FILE, never run_bounded's exit status.
state="$T/state-e"; rm -f "$GRANT"
run_hook "$state" s5 'sudo id' STUB_MODE=slow-install CLAUDE_SUDO_DIALOG_BOUND=2
is "the grant is there despite the timeout" "$(exists "$GRANT")" "yes"
is "no declined stamp was written"          "$(exists "$state/s5.declined")" "no"
is "nothing was printed to stderr"          "$(wc -c < "$T/err" | tr -d ' ')" "0"
is "the hook exits 0"                       "$HOOK_RC" "0"

echo
echo "================ only one dialog at a time ================"
state="$T/state-f"; rm -f "$GRANT"; mkdir -p "$state"
sleep 30 & holder=$!
ln -s "$holder" "$state/dialog.lock"
run_hook "$state" s6 'sudo id' STUB_MODE=install
is "a run that cannot take the lock raises no dialog" "$(wc -l < "$OSA_CALLS" | tr -d ' ')" "0"
is "and it exits 0"                                   "$HOOK_RC" "0"
is "and it leaves the holder's lock alone"            "$(readlink "$state/dialog.lock")" "$holder"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
rm -f "$state/dialog.lock"

echo
echo "================ the cap is the grant's own mtime ================"
# PR #57 review, finding 1, measured on this Mac: a 14 h 45 min old grant with
# no sleeper behind it. Expiry must not depend on any process still running.
state="$T/state-g"
printf 'granted\n' > "$GRANT"; /usr/bin/touch -t 202501010000 "$GRANT"
run_hook "$state" s7 'echo hello'
is "an expired grant is removed even for a non-sudo command" "$(exists "$GRANT")" "no"
printf 'granted\n' > "$GRANT"; /usr/bin/touch -t 202501010000 "$GRANT"
run_end "$state" '{"reason":"clear"}'
is "an expired grant is removed by --end whatever the reason" "$(exists "$GRANT")" "no"
printf 'granted\n' > "$GRANT"
run_hook "$state" s8 'echo hello'
is "a fresh grant is left alone" "$(exists "$GRANT")" "yes"
# Review F15: past its NOTAFTER, sudo refuses the rule that would remove it.
# The hook says so and leaves it for the root reaper instead of claiming a
# WARNING-level failure.
printf 'granted\n' > "$GRANT"; /usr/bin/touch -t 202501010000 "$GRANT"
: > "$T/log"
run_hook "$state" s9 'echo hello' STUB_RM_REFUSED=1
is "a dated grant past its deadline is left for claude-sudo-expire" "$(exists "$GRANT")" "yes"
if grep -q 'sudo no longer honours it and claude-sudo-expire removes it' "$T/log"; then ok "and the log says who removes it"
else bad "the log does not name claude-sudo-expire: $(tail -1 "$T/log")"; fi
rm -f "$GRANT"

echo
echo "================ --end removes it only when the session really ended ================"
# PR #57 review, finding 4: this repo tells sessions to /clear between tasks,
# and a /clear used to revoke another session's grant mid-task.
for r in clear resume; do
  printf 'granted\n' > "$GRANT"
  run_end "$T/state-h" "{\"reason\":\"$r\"}"
  is "reason $r keeps the grant" "$(exists "$GRANT")" "yes"
done
for r in logout prompt_input_exit other; do
  printf 'granted\n' > "$GRANT"
  run_end "$T/state-h" "{\"reason\":\"$r\"}"
  is "reason $r removes the grant" "$(exists "$GRANT")" "no"
done
printf 'granted\n' > "$GRANT"
run_end "$T/state-h" ''
is "no payload at all reads as 'other' and removes it" "$(exists "$GRANT")" "no"
run_end "$T/state-h" '{"reason":"other"}'
is "--end with no grant calls sudo for nothing" "$(grep -c '/bin/rm' "$SUDO_CALLS")" "0"

echo
echo "================ --end prunes stale declined stamps ================"
state="$T/state-i"; mkdir -p "$state"
: > "$state/fresh.declined"
: > "$state/stale.declined"; /usr/bin/touch -t 202501010000 "$state/stale.declined"
run_end "$state" '{"reason":"other"}'
is "a stamp older than the TTL is gone"  "$(exists "$state/stale.declined")" "no"
is "a fresh stamp is kept"               "$(exists "$state/fresh.declined")" "yes"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
