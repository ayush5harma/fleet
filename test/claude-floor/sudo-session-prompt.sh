#!/usr/bin/env bash
# claude-sudo-session: the administrator dialog names the command that asked
# (security audit finding 6). Stubs stand in for sudo and osascript, exactly as
# in sudo-session.sh; nothing here raises a dialog or touches /etc.
#
# What is pinned: the triggering command reaches the dialog's PROMPT argument,
# cut to 200 characters with control characters and newlines turned into
# spaces; a command full of quotes, backslashes, `"; do shell script "x` and a
# newline arrives as inert text (the AppleScript source lines and the root
# script are byte-identical to a run with a plain command); and the prompt says
# what approving grants and for how long.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/claude-sudo-session.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

cat > "$T/sudo" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = "-n" ] || exit 1
shift
case "${1:-}" in
  true) [ -e "$FAKE_GRANT" ] && exit 0 || exit 1 ;;
  /bin/rm) shift; [ "${1:-}" = "-f" ] && shift; rm -f "$@"; exit 0 ;;
esac
exit 1
STUB
cat > "$T/osascript" <<'STUB'
#!/usr/bin/env bash
printf '%s\0' "$@" > "$OSA_ARGV"
printf 'granted\n' > "$FAKE_GRANT"
exit 0
STUB
chmod +x "$T/sudo" "$T/osascript"
export FAKE_GRANT="$T/grant" OSA_ARGV="$T/osa.argv"

# fire <command text> [env...]: the hook runs with that exact command text,
# built into the JSON by jq so any byte reaches it unchanged.
fire() {
  local cmd="$1"; shift
  rm -f "$FAKE_GRANT" "$OSA_ARGV"
  jq -n --arg c "$cmd" '{session_id:"sp",tool_name:"Bash",tool_input:{command:$c}}' \
    | env CLAUDE_SUDO_STATE="$T/state.$RANDOM" CLAUDE_SUDO_LOG="$T/log" CLAUDE_SUDO_GRANT="$FAKE_GRANT" \
          CLAUDE_SUDO_TEST=1 CLAUDE_SUDO_SUDO="$T/sudo" CLAUDE_SUDO_OSASCRIPT="$T/osascript" \
          "$@" bash "$S" >/dev/null 2>&1
}
# The dialog's arguments are NUL-separated: -e/line pairs, the script, the
# prompt, then the four data items; the prompt is the fifth from the end.
arg_n() { python3 -I -c 'import sys; a=open(sys.argv[1],"rb").read().split(b"\0")[:-1]; sys.stdout.write(a[int(sys.argv[2])].decode("utf-8","replace"))' "$OSA_ARGV" "$1"; }
prompt() { arg_n -5; }
nargs() { python3 -I -c 'import sys; print(len(open(sys.argv[1],"rb").read().split(b"\0")[:-1]))' "$OSA_ARGV"; }

echo "================ the prompt names the command ================"
fire 'sudo pmset -a disablesleep 1'
p=$(prompt)
case "$p" in *'sudo pmset -a disablesleep 1'*) ok "the triggering command is in the prompt" ;; *) bad "the command is not in the prompt: $p" ;; esac
case "$p" in *"every command"*"every program you run"*"not only Claude"*"for 1 hour"*) ok "it says what approving grants: every command, every program, 1 hour" ;; *) bad "the grant is not spelled out: $p" ;; esac
case "$p" in *"/clear and resume do not end it"*) ok "it keeps the /clear and resume sentence" ;; *) bad "lost the /clear sentence: $p" ;; esac
fire 'sudo id' CLAUDE_SUDO_TTL=600
case "$(prompt)" in *"for 10 minutes"*) ok "a shorter TTL is the duration it states" ;; *) bad "TTL not stated: $(prompt)" ;; esac
baseline_n=$(nargs)

echo
echo "================ a hostile command arrives as inert text ================"
# Captured from a plain run: the AppleScript lines (-e values) and the root
# script. A hostile command must leave every one of them byte-identical, so it
# can only have gone into the prompt argument.
fire 'sudo id'
python3 -I -c 'import sys; a=open(sys.argv[1],"rb").read().split(b"\0")[:-1]; sys.stdout.buffer.write(b"\0".join(a[:-5]+a[-4:]))' "$OSA_ARGV" > "$T/fixed.plain"
hostile=$'sudo echo \'q\' "dq" \\back\\slash `id` $(id) "; do shell script "x" with administrator privileges --\nsecond\tline\r\033[31mred'
fire "$hostile"
python3 -I -c 'import sys; a=open(sys.argv[1],"rb").read().split(b"\0")[:-1]; sys.stdout.buffer.write(b"\0".join(a[:-5]+a[-4:]))' "$OSA_ARGV" > "$T/fixed.hostile"
if cmp -s "$T/fixed.plain" "$T/fixed.hostile"; then ok "AppleScript source, root script and data arguments are byte-identical to a plain run"
else bad "a hostile command changed something other than the prompt"; fi
is "the dialog gets the same number of arguments" "$(nargs)" "$baseline_n"
p=$(prompt)
case "$p" in *'"; do shell script "x"'*) ok "the injection text is shown, verbatim, as text" ;; *) bad "the injection text is not shown: $p" ;; esac
case "$p" in *'\back\slash'*) ok "backslashes survive" ;; *) bad "backslashes lost: $p" ;; esac
case "$p" in *"'q'"*) ok "single quotes survive" ;; *) bad "single quotes lost" ;; esac
# The only newlines are the two the hook itself puts between the command line
# and the grant text; nothing from the command adds one.
is "exactly the hook's own two newlines" "$(printf '%s' "$p" | tr -cd '\n' | wc -c | tr -d ' ')" "2"
case "$p" in *$'\r'*|*$'\t'*|*$'\033'*) bad "control characters are replaced by spaces" ;; *) ok "control characters are replaced by spaces" ;; esac
case "$p" in *"x\" with administrator privileges -- second line"*) ok "the newline became a space, the text is otherwise unchanged" ;; *) bad "newline handling: $p" ;; esac
# Unicode that is valid UTF-8 and no control character: line and paragraph
# separators (U+2028, U+2029), NEL (U+0085), a right-to-left override (U+202E).
# A first version let them through to the dialog.
uni=$(printf 'sudo echo a\342\200\250b\342\200\251c\302\205d\342\200\256e')
fire "$uni"
p=$(prompt)
if printf '%s' "$p" | LC_ALL=C grep -q "$(printf '[\200-\377]')"; then bad "bytes outside ASCII reach the dialog"; else ok "nothing outside printable ASCII reaches the dialog"; fi
case "$p" in *"sudo echo a b c d e"*) ok "each of them became one space" ;; *) bad "separator handling: $p" ;; esac
is "still exactly the hook's own two newlines" "$(printf '%s' "$p" | tr -cd '\n' | wc -c | tr -d ' ')" "2"
# The sentinel a real injection would have run: nothing wrote it.
[ ! -e /tmp/claude-sudo-prompt-pwned ] && ok "nothing was executed" || bad "something ran"

echo
echo "================ a long command is truncated ================"
long=$(printf 'sudo echo %05000d' 0)
fire "$long"
p=$(prompt)
want_zeros=$(printf '%0200d' 0 | cut -c1-100)
case "$p" in *"$want_zeros"*) ok "the start of the command is shown" ;; *) bad "the command's start is missing" ;; esac
# The prompt holds the grant text plus at most 200 characters of command (and
# a marker): measured against the same prompt for a one-character command.
fire 'sudo x'
short=$(prompt | wc -c | tr -d ' ')
fire "$long"
longlen=$(prompt | wc -c | tr -d ' ')
extra=$((longlen - short))
if [ "$extra" -le 215 ] && [ "$extra" -ge 150 ]; then ok "5000 characters in, about 200 shown ($extra more than a 1-character command)"
else bad "truncation is off: the prompt grew by $extra bytes"; fi
case "$(prompt)" in *"..."*|*"…"*) ok "the cut is marked" ;; *) bad "no mark that the command was cut" ;; esac

echo
echo "================ an empty-looking or sudo-less command raises nothing ================"
fire 'echo hello'
[ ! -e "$OSA_ARGV" ] && ok "no dialog for a command that does not run sudo" || bad "a dialog was raised for echo"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
