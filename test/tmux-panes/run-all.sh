#!/usr/bin/env bash
# The pane states: which Claude Code session in which tmux pane is working,
# needs the owner or has finished.
#
#   1. scripts/tmux-pane-state.sh as a hook, against a stub tmux: each event,
#      outside tmux, a headless session, a tmux that hangs or fails. A hook
#      prints nothing, exits 0 and is never held up;
#   2. its two keys against the stub: M-a's order and wrap, M-s with and
#      without fzf.
#
# The stub records what it was asked; no case here reaches a real tmux server,
# the owner's least of all. The script runs under /bin/bash, which on a Mac
# is 3.2.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
unset TMUX TMUX_PANE CLAUDE_CODE_ENTRYPOINT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }

SCRIPT="$ROOT/scripts/tmux-pane-state.sh"
mkdir -p "$T/bin" "$T/home"
cat > "$T/bin/tmux" <<'STUB'
#!/bin/sh
[ "$1" = -u ] && shift
printf '%s\n' "$*" >> "$STUB_LOG"
[ -z "${STUB_SLEEP:-}" ] || exec sleep "$STUB_SLEEP"
case "$1" in list-panes) printf '%b' "${STUB_PANES:-}" ;; esac
exit "${STUB_RC:-0}"
STUB
chmod +x "$T/bin/tmux"
export STUB_LOG="$T/calls"

# run <stdin> <args ...>: the script in a clean environment, inside a pane.
run() {
  local input="$1"; shift
  : > "$T/calls"
  out="$(printf '%s' "$input" | env HOME="$T/home" USER=testuser PATH="$T/bin:/usr/bin:/bin" \
    TMUX="${IN_TMUX-/scratch/sock,1,0}" TMUX_PANE="${IN_PANE-%7}" \
    /bin/bash "$SCRIPT" "$@" 2>&1)"; rc=$?
  calls="$(cat "$T/calls")"
}

echo "================ 1. as a hook ============================================"
/bin/bash -n "$SCRIPT" && ok "parses under /bin/bash" || bad "does not parse under /bin/bash"
for ev in working needs-you 'done'; do
  run '{}' "$ev"
  is "$ev: sets the pane's state" "$calls" "set-option -p -t %7 @fleet_state $ev"
  is "$ev: prints nothing and exits 0" "$out/$rc" "/0"
done
run '{}' clear
is "clear: unsets it" "$calls" "set-option -p -u -t %7 @fleet_state"
is "clear: prints nothing and exits 0" "$out/$rc" "/0"
run '{"hook_event_name":"PostToolUse","tool_name":"Bash"}' resume
says "resume: asks tmux to turn needs-you back into working" "$calls" 'if-shell -F -t %7 #{==:#{@fleet_state},needs-you} set-option -p -t %7 @fleet_state working'
is "resume: prints nothing and exits 0" "$out/$rc" "/0"
run '{"hook_event_name":"PostToolUse","agent_id":"a1","tool_name":"Bash"}' resume
is "resume from a subagent: leaves a waiting prompt marked" "$calls/$out/$rc" "//0"
run '{"tool_response":"a log that says \"agent_id\": 1","tool_name":"Read"}' resume
says "resume: a result that only mentions agent_id still counts" "$calls" "if-shell"

IN_TMUX="" run '{}' working
is "outside tmux: no call, no output, exit 0" "$calls/$out/$rc" "//0"
IN_PANE="" run '{}' working
is "no TMUX_PANE (a background session): the same" "$calls/$out/$rc" "//0"
IN_PANE='%7; rm -rf x' run '{}' working
is "a TMUX_PANE that is no pane id is not used" "$calls/$out/$rc" "//0"
CLAUDE_CODE_ENTRYPOINT=sdk-cli run '{}' 'done'
is "claude -p inside a session: leaves that session's state alone" "$calls/$out/$rc" "//0"
CLAUDE_CODE_ENTRYPOINT=sdk-cli run '{}' clear
is "... its SessionEnd as well" "$calls/$out/$rc" "//0"
CLAUDE_CODE_ENTRYPOINT=cli run '{}' 'done'
says "an interactive session writes" "$calls" "@fleet_state done"

STUB_RC=1 run '{}' working
is "a tmux that fails: silent, exit 0" "$out/$rc" "/0"
started=$SECONDS
STUB_SLEEP=30 run '{}' needs-you
took=$((SECONDS - started))
is "a tmux that hangs: silent, exit 0" "$out/$rc" "/0"
[ "$took" -le 5 ] && ok "... and the hook is not held (${took}s)" || bad "the hook waited ${took}s on a hung tmux"

run '' --help
says "--help prints the use" "$out" "usage: tmux-pane-state"
is "--help exits 0 and calls nothing" "$calls/$rc" "/0"
run '' nonsense
is "an unknown word exits 2 and calls nothing" "$calls/$rc" "/2"

echo "================ 2. the keys ============================================="
list='%1 needs-you\n%2 working\n%3 \n%4 needs-you\n%5 done\n'
STUB_PANES="$list" run '' next /dev/ttys009 %2
says "M-a: the next pane that needs you" "$calls" "switch-client -Z -c /dev/ttys009 -t %4"
STUB_PANES="$list" run '' next /dev/ttys009 %5
says "M-a: wraps to the first" "$calls" "switch-client -Z -c /dev/ttys009 -t %1"
STUB_PANES='%1 working\n%2 needs-you\n' run '' next /dev/ttys009 %2
says "M-a: none but this one says so" "$calls" "display-message -c /dev/ttys009 no other pane needs you"
is "M-a: exits 0 (run-shell shows anything else)" "$rc" "0"

printf '#!/bin/sh\nexit 0\n' > "$T/bin/fzf"; chmod +x "$T/bin/fzf"
run '' pick /dev/ttys009 %2
says "M-s: a popup on the client that asked" "$calls" "display-popup -c /dev/ttys009 -t %2 -E"
says "... that lists the panes" "$calls" "pick-list '/dev/ttys009'"
printf '#!/bin/sh\nhead -2 | tail -1\n' > "$T/bin/fzf"
STUB_PANES='%1\tmain:1.1\tworking\tone\n%4\tmain:1.2\tneeds you\ttwo\n' run '' pick-list /dev/ttys009
says "the picker jumps to the chosen pane" "$calls" "switch-client -Z -c /dev/ttys009 -t %4"
says "... and lists every session's panes" "$calls" "list-panes -a"
printf '#!/bin/sh\nexit 130\n' > "$T/bin/fzf"
STUB_PANES='%1\tmain:1.1\t\tone\n' run '' pick-list /dev/ttys009
case "$calls" in *switch-client*) bad "leaving the picker still switched" ;; *) ok "leaving the picker switches nothing" ;; esac
rm -f "$T/bin/fzf"
# The script adds the Mac's profiles to PATH, where fzf usually is; a copy
# without that line is the Mac that has none.
sed '/^PATH="\$PATH:/d' "$SCRIPT" > "$T/no-profiles.sh"
SCRIPT="$T/no-profiles.sh" run '' pick /dev/ttys009 %2
says "M-s without fzf: tmux's own tree" "$calls" "choose-tree -Zw -t %2"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
