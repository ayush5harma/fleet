#!/usr/bin/env bash
# The pane states: which Claude Code session in which tmux pane is working,
# needs the owner or has finished.
#
#   1. scripts/tmux-pane-state.sh as a hook, against a stub tmux: each event,
#      outside tmux, a headless session, a tmux that hangs or fails. A hook
#      prints nothing, exits 0 and is never held up;
#   2. its two keys against the stub: M-a's order and wrap, M-s with and
#      without fzf;
#   3. hosts/common/home/tmux-keys.conf and tmux-panes.conf in a throwaway
#      server, drawn through a second one so that borders and the status line
#      can be read off the screen: the states, the amber border, the counts,
#      the tab title and the three keys;
#   4. scripts/claude-statusline.sh: one row in a short pane, the full block
#      in a tall or zoomed one and outside tmux.
#
# Sections 1 and 2 record what a stub tmux was asked. Section 3 runs real
# servers on sockets of their own; no case here reaches the default socket,
# where the owner's sessions are. The script runs under /bin/bash, which on a
# Mac is 3.2. tmux is required: without it this fails, it does not skip.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
IN="tmux-panes-in-$$" OUT="tmux-panes-out-$$"
trap 'tmux -L "$IN" kill-server 2>/dev/null; tmux -L "$OUT" kill-server 2>/dev/null; rm -rf "$T"' EXIT
unset TMUX TMUX_PANE CLAUDE_CODE_ENTRYPOINT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }

SCRIPT="$ROOT/scripts/tmux-pane-state.sh"
SCRIPT_REAL="$SCRIPT"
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
run '{}' needs-you
is "needs-you: sets the pane's state" "$calls" "set-option -p -t %7 @fleet_state needs-you"
is "needs-you: prints nothing and exits 0" "$out/$rc" "/0"
for ev in working 'done'; do
  run '{}' "$ev"
  says "$ev: forgets the main thread's prompts" "$calls" 'set-option -p -F -t %7 @fleet_wait #{s/@main@//:@fleet_wait}'
  says "$ev: sets $ev only when no prompt is left" "$calls" "if-shell -F -t %7 #{==:#{@fleet_wait},} set-option -p -t %7 @fleet_state $ev set-option -p -t %7 @fleet_state needs-you"
  is "$ev: prints nothing and exits 0" "$out/$rc" "/0"
done
run '{}' clear
is "clear: unsets the state and the prompts" "$calls" "set-option -p -u -t %7 @fleet_state ; set-option -p -u -t %7 @fleet_wait"
is "clear: prints nothing and exits 0" "$out/$rc" "/0"
run '{"prompt_id":"p","permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"Bash"}' asking
is "asking: records the main thread and marks the pane, in one call" "$calls" \
  "set-option -p -a -t %7 @fleet_wait @main@ ; set-option -p -t %7 @fleet_state needs-you"
is "asking: prints nothing and exits 0" "$out/$rc" "/0"
run '{"permission_mode":"default","agent_id":"a94956","agent_type":"general-purpose","hook_event_name":"PermissionRequest"}' asking
says "asking from a subagent: records that subagent" "$calls" "@fleet_wait @a94956@ "
run '{"permission_mode":"default","hook_event_name":"PermissionRequest","tool_input":{"agent_id":"a94956"}}' asking
says "asking: a tool argument called agent_id is not the thread" "$calls" "@fleet_wait @main@ "
run '{"permission_mode":"default","agent_id":"x}#{y","hook_event_name":"PermissionRequest"}' asking
says "asking: an id that is no id is not put into a format" "$calls" "@fleet_wait @other@ "
run '{"permission_mode":"bypassPermissions","hook_event_name":"PermissionRequest","tool_name":"Bash"}' asking
is "asking in bypass mode (claude-bypass-allow answers): nothing" "$calls/$out/$rc" "//0"
for tool in AskUserQuestion ExitPlanMode; do
  run "{\"permission_mode\":\"bypassPermissions\",\"hook_event_name\":\"PermissionRequest\",\"tool_name\":\"$tool\"}" asking
  says "... but $tool is on screen in bypass mode too" "$calls" "@fleet_state needs-you"
done
run '{"permission_mode":"default","agent_id":"a94956","hook_event_name":"PostToolBatch","tool_calls":[]}' answered
says "answered: forgets that thread's prompts" "$calls" 'set-option -p -F -t %7 @fleet_wait #{s/@a94956@//:@fleet_wait}'
says "answered: turns needs-you into working when it was the only one" "$calls" "set-option -p -t %7 @fleet_state working"
is "answered: prints nothing and exits 0" "$out/$rc" "/0"
big="$(printf '{"permission_mode":"default","hook_event_name":"PostToolBatch","tool_calls":["%0400000d"]}' 0)"
started=$SECONDS
run "$big" answered
says "answered: a 400 KB batch is still the main thread's" "$calls" '@main@'
[ $((SECONDS - started)) -le 3 ] && ok "... and costs no time ($((SECONDS - started))s)" || bad "a large batch took $((SECONDS - started))s"
run '{"hook_event_name":"Notification","notification_type":"idle_prompt"}' idle
says "idle: asks tmux to turn working, and only working, into needs-you" "$calls" 'if-shell -F -t %7 #{==:#{@fleet_state},working} set-option -p -t %7 @fleet_state needs-you'
is "idle: prints nothing and exits 0" "$out/$rc" "/0"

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

echo "================ 3. drawn by a real tmux ================================="
KEYS="$ROOT/hosts/common/home/tmux-keys.conf"
PANES="$ROOT/hosts/common/home/tmux-panes.conf"
if grep -E '^[[:space:]]*set.*(status|pane-border|set-titles).*#\(' "$PANES" "$KEYS" >/dev/null; then
  bad "a status or border string runs a shell (polling)"
else
  ok "no status or border string runs a shell"
fi
if ! command -v tmux >/dev/null 2>&1; then
  bad "tmux is not installed: this suite needs it"
else
  export LC_CTYPE=en_US.UTF-8
  mkdir -p "$T/home/.local/bin"
  cp "$SCRIPT_REAL" "$T/home/.local/bin/tmux-pane-state"
  chmod +x "$T/home/.local/bin/tmux-pane-state"
  # What shell.nix sets above the two files, as far as these cases depend on it.
  { printf 'set -g base-index 1\nsetw -g pane-base-index 1\nset -g status-interval 0\n'
    cat "$KEYS" "$PANES"; } > "$T/tmux.conf"
  in_()  { tmux -u -L "$IN" "$@"; }
  out_() { tmux -u -L "$OUT" "$@"; }
  HOME="$T/home" in_ -f "$T/tmux.conf" new-session -d -s main -x 150 -y 30 'sleep 300' 2>"$T/conf.err"
  is "the two files load without a complaint" "$(cat "$T/conf.err"; in_ show-messages 2>/dev/null | grep -i -E 'error|unknown|invalid' )" ""
  in_ split-window -h -d -t main 'sleep 300'
  in_ split-window -v -d -t main:1.1 'sleep 300'
  in_ split-window -v -d -t main:1.2 'sleep 300'
  # In the order the server lists them, which is by position.
  P1="$(in_ display-message -p -t main:1.1 '#{pane_id}')"
  P2="$(in_ display-message -p -t main:1.2 '#{pane_id}')"
  P3="$(in_ display-message -p -t main:1.3 '#{pane_id}')"
  P4="$(in_ display-message -p -t main:1.4 '#{pane_id}')"
  in_ select-pane -t "$P1" -T "✳ device-fleet"
  in_ select-pane -t "$P2" -T "⠐ parser"
  in_ select-pane -t "$P3" -T "✳ docs #[fg=red]x"
  in_ select-pane -t "$P4" -T "plain shell"
  in_ select-pane -t "$P1"
  # A terminal with 256 colours for the inner client, whatever tmux defaults to.
  printf 'set -g default-terminal screen-256color\n' > "$T/outer.conf"
  out_ -f "$T/outer.conf" new-session -d -s o -x 150 -y 31 "env -u TMUX tmux -u -L $IN attach-session -t main"
  out_ set-option -g status off

  screen()  { out_ capture-pane -p -t o; }
  colours() { out_ capture-pane -p -e -t o; }
  wait_for() {  # wait_for <command> <text>: up to three seconds
    local n=0
    while [ "$n" -lt 30 ]; do
      case "$($1)" in *"$2"*) return 0 ;; esac
      sleep 0.1; n=$((n + 1))
    done
    return 1
  }
  sock="$(in_ display-message -p '#{socket_path}')"
  hook() {  # hook <pane> <word> [stdin]: the script as Claude Code calls it
    printf '%s' "${3:-{\}}" | TMUX="$sock,1,0" TMUX_PANE="$1" CLAUDE_CODE_ENTRYPOINT=cli /bin/bash "$SCRIPT_REAL" "$2"
  }
  wait_for screen "device-fleet" || bad "the nested client never drew"
  says "no state: the number and the title without the marker, no word" "$(screen)" " 1 device-fleet ─"
  case "$(screen | tail -1)" in *working*|*"needs you"*|*done*) bad "no state: the status line counts something" ;; *) ok "no state: no counts in the status line" ;; esac

  hook "$P1" working; hook "$P2" needs-you; hook "$P3" 'done'
  wait_for screen "needs you" || true
  shot="$(screen)"
  says "working on the border" "$shot" " 1 device-fleet working "
  says "needs you on the border, the spinner stripped" "$shot" " 2 parser needs you "
  says "done on the border, a style in the title left as text" "$shot" " 3 docs #[fg=red]x done "
  says "a pane with no state says nothing" "$shot" " 4 plain shell ─"
  says "the status line: session, host, then the counts and the time" "$(screen | tail -1)" "1 needs you, 1 working, 1 done  "
  case "$(screen | tail -1)" in "main@"*) ok "... with session@host on the left" ;; *) bad "status left: $(screen | tail -1)" ;; esac
  # Pane 2 is below pane 1: the line above it is its own, and it is not active.
  says "the waiting pane's border is amber" "$(colours | grep 'parser')" '38;5;214m'
  case "$(colours | grep 'plain shell')" in *"38;5;214m─"*" 4 plain"*) bad "a pane with no state has an amber border" ;; *) ok "a pane with no state has its own border colour" ;; esac
  wait_for "out_ display-message -p -t o #{pane_title}" "main · device-fleet" \
    && ok "the tab title is the session and the active pane's title" \
    || bad "the tab title: $(out_ display-message -p -t o '#{pane_title}')"

  # A phone-sized client: the time alone, so that the window list stays.
  out_ resize-window -t o -x 48
  n=0; while [ "$n" -lt 30 ] && [ "$(in_ list-clients -F '#{client_width}')" != 48 ]; do sleep 0.1; n=$((n + 1)); done
  sleep 0.5
  narrow="$(screen | tail -1)"
  case "$narrow" in *"needs you"*|*working*) bad "a narrow client still gets the counts: $narrow" ;; *) ok "a narrow client gets no counts" ;; esac
  printf '%s' "$narrow" | grep -q -E '  [0-9]{2}:[0-9]{2} *$' && ! printf '%s' "$narrow" | grep -q -E '(Mon|Tue|Wed|Thu|Fri|Sat|Sun) ' \
    && ok "... and the time without the date" || bad "narrow status: $narrow"
  says "... with the window list in view" "$narrow" " 1:"
  out_ resize-window -t o -x 150
  wait_for screen "needs you, " && ok "the counts come back when it widens" || bad "after widening: $(screen | tail -1)"

  state() { in_ show-options -pqv -t "$1" @fleet_state; }
  asked() {  # asked <pane> [agent id]: a permission prompt opens
    hook "$1" asking "{\"permission_mode\":\"default\",${2:+\"agent_id\":\"$2\",}\"hook_event_name\":\"PermissionRequest\"}"
  }
  batch() {  # batch <pane> [agent id]: that thread's tool calls have all run
    hook "$1" answered "{\"permission_mode\":\"default\",${2:+\"agent_id\":\"$2\",}\"hook_event_name\":\"PostToolBatch\"}"
  }
  batch "$P3"
  is "a finished batch leaves a finished pane alone" "$(state "$P3")" "done"
  batch "$P2"
  is "... and a pane that needs you for something never asked" "$(state "$P2")" "needs-you"
  asked "$P2"
  is "a prompt opens: needs-you" "$(state "$P2")" "needs-you"
  batch "$P2" a1
  is "a subagent's batch does not clear the main thread's prompt" "$(state "$P2")" "needs-you"
  batch "$P2"
  is "the main thread's batch does: the call was answered and ran" "$(state "$P2")" "working"
  asked "$P2" a1
  batch "$P2"
  is "the main thread's batch does not clear a subagent's prompt" "$(state "$P2")" "needs-you"
  hook "$P2" 'done'
  is "Stop with a background subagent still asking: needs-you, not done" "$(state "$P2")" "needs-you"
  hook "$P2" working
  is "a prompt submitted then (a task notice): the same" "$(state "$P2")" "needs-you"
  asked "$P2" a2
  batch "$P2" a1
  is "one of two subagents answered: the other still asks" "$(state "$P2")" "needs-you"
  batch "$P2" a2
  is "both answered: working" "$(state "$P2")" "working"
  asked "$P2"; asked "$P2"; batch "$P2"
  is "two prompts of one batch are both forgotten by it" "$(state "$P2")" "working"
  asked "$P2"; hook "$P2" 'done'
  is "Stop forgets the main thread's prompt" "$(state "$P2")" "done"
  asked "$P2" a1; hook "$P2" clear; hook "$P2" working
  is "clear forgets every prompt" "$(state "$P2")" "working"
  hook "$P2" needs-you

  # The idle notice, a minute after a turn: a finished pane and a pane with no
  # state keep what they have; one still marked working needed its owner.
  hook "$P3" idle
  is "idle leaves a finished pane done" "$(in_ show-options -pqv -t "$P3" @fleet_state)" "done"
  hook "$P4" idle
  is "idle leaves a pane with no state alone" "$(in_ show-options -pqv -t "$P4" @fleet_state)" ""
  hook "$P2" idle
  is "idle turns a pane stuck on working into needs-you" "$(in_ show-options -pqv -t "$P2" @fleet_state)" "needs-you"
  hook "$P2" clear
  is "clear removes the state" "$(in_ show-options -pqv -t "$P2" @fleet_state)" ""
  in_ kill-pane -t "$P3"
  wait_for screen "1 working  " && ok "a killed pane leaves the counts at once" || bad "counts after a kill: $(screen | tail -1)"

  # The keys, typed into the client. M-a from pane 1 to the pane that waits.
  hook "$P4" needs-you
  out_ send-keys -t o M-a
  n=0; while [ "$n" -lt 30 ] && [ "$(in_ display-message -p -t main '#{pane_id}')" != "$P4" ]; do sleep 0.1; n=$((n + 1)); done
  is "M-a lands on the pane that needs you" "$(in_ display-message -p -t main '#{pane_id}')" "$P4"
  in_ resize-pane -t "$P1" -x 20
  out_ send-keys -t o M-=
  sleep 0.5
  w1="$(in_ display-message -p -t "$P1" '#{pane_width}')"
  [ "$w1" -gt 50 ] && ok "M-= tiles the panes again" || bad "M-= left pane 1 $w1 wide"
  if tmux -L "$IN" run-shell 'command -v fzf || test -x /run/current-system/sw/bin/fzf || test -x "/etc/profiles/per-user/$USER/bin/fzf"' >/dev/null 2>&1; then
    out_ send-keys -t o M-s
    wait_for screen "pane>" && ok "M-s opens the picker" || bad "M-s: no picker: $(screen)"
    says "... listing panes with state and title" "$(screen)" "needs you"
    out_ send-keys -t o -l 'device'
    wait_for screen "1/" || true
    out_ send-keys -t o Enter
    n=0; while [ "$n" -lt 30 ] && [ "$(in_ display-message -p -t main '#{pane_id}')" != "$P1" ]; do sleep 0.1; n=$((n + 1)); done
    is "... type to filter, Enter jumps there" "$(in_ display-message -p -t main '#{pane_id}')" "$P1"
  else
    out_ send-keys -t o M-s
    wait_for screen "(0)" && ok "M-s without fzf opens tmux's tree" || bad "M-s without fzf: $(screen)"
  fi
  listing="$(in_ list-keys -T root)"
  case "$listing" in *" M-t "*) bad "M-t is bound: Claude Code uses it for thinking" ;; *) ok "M-t is left to Claude Code" ;; esac
fi

echo "================ 4. the status line in a small pane ======================="
SL="$ROOT/scripts/claude-statusline.sh"
mkdir -p "$T/sl/bin" "$T/sl/home" "$T/sl/deleg"
cat > "$T/sl/bin/tmux" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LOG"
[ -z "${STUB_SLEEP:-}" ] || exec sleep "$STUB_SLEEP"
printf '%s\n' "${STUB_GEOMETRY:-}"
STUB
chmod +x "$T/sl/bin/tmux"
printf '%s\n' \
  '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"TodoWrite","input":{"todos":[{"content":"Read the code","status":"completed","activeForm":"Reading the code"},{"content":"Write the test","status":"in_progress","activeForm":"Writing the test"}]}}]}}' \
  > "$T/sl/transcript.jsonl"
payload="$(printf '{"session_id":"panes","transcript_path":"%s","model":{"display_name":"Opus 5.5"},"effort":{"level":"high"},"workspace":{"current_dir":"%s"},"context_window":{"used_percentage":42,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":31},"seven_day":{"used_percentage":55}}}' "$T/sl/transcript.jsonl" "$T/sl")"
# The status line reads this Mac's paths.env for the hive; here it is a scratch
# one whose hive is a folder that exists.
mkdir -p "$T/sl/hive"
printf 'SC_HIVE_DIR="%s"\n' "$T/sl/hive" > "$T/sl/paths.env"
# sl <geometry: height width panes zoomed active> -> the rows, colours removed.
# /bin/bash, which on a Mac is 3.2.
sl() {
  : > "$T/calls"
  printf '%s' "$payload" | env HOME="$T/sl/home" PATH="$T/sl/bin:$PATH" STUB_GEOMETRY="$1" \
    TMUX="${IN_TMUX-/scratch/sock,1,0}" TMUX_PANE=%3 CLAUDE_CONFIG_DIR="$T/sl/cfg" \
    SC_DELEGATION_DIR="$T/sl/deleg" FLEET_CACHE_DIR="$T/sl/cache" FLEET_BIN=true \
    SC_PATHS_ENV="${PATHS_FILE:-$T/sl/paths.env}" CLAUDE_HIVE_DIR="" \
    SC_STATUSLINE_FULL="${FULL:-}" DELEGATE_BUDGET_BYTES=4096 \
    /bin/bash "$SL" | sed $'s/\033\\[[0-9;]*m//g'
}
rows() { printf '%s\n' "$1" | wc -l | tr -d ' '; }
if ! command -v jq >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  echo "  SKIP  jq and python3 are needed to run the status line"
else
  full="$(IN_TMUX='' sl '20 100 4 0 1')"
  is "outside tmux: no tmux call" "$(cat "$T/calls")" ""
  [ "$(rows "$full")" -ge 3 ] && ok "... and the full block" || bad "outside tmux: $full"
  out="$(sl '35 156 4 0 1')"
  is "a 2x2 pane of 35 rows: one row" "$(rows "$out")" "1"
  is "... model, effort, context, the step, then the windows where they fit" "$out" \
    "Opus 5.5 high | 42% | ▓░ 1/2 Writing the test | 5h 31% 7d 55%"
  is "... from one tmux query" "$(wc -l < "$T/calls" | tr -d ' ')" "1"
  is "a narrow pane leaves the windows out" "$(sl '35 60 4 0 1')" "Opus 5.5 high | 42% | ▓░ 1/2 Writing the test"
  is "under 30 rows even alone" "$(rows "$(sl '24 100 1 0 1')")" "1"
  is "one pane of 33 rows keeps the full block" "$(sl '33 120 1 0 1')" "$full"
  is "a tall pane of a split window keeps it" "$(sl '40 156 4 0 1')" "$full"
  is "the zoomed pane keeps it" "$(sl '35 313 4 1 1')" "$full"
  is "... its hidden neighbours do not" "$(rows "$(sl '35 156 4 1 0')")" "1"
  is "no answer from tmux: the full block" "$(sl '')" "$full"
  is "SC_STATUSLINE_FULL=1 keeps the full block in a small pane" "$(FULL=1 sl '24 48 4 0 1')" "$full"
  started=$SECONDS
  out="$(STUB_SLEEP=30 sl '35 156 4 0 1')"
  is "a tmux that hangs: the full block" "$out" "$full"
  [ $((SECONDS - started)) -le 5 ] && ok "... within seconds ($((SECONDS - started))s)" || bad "the status line waited $((SECONDS - started))s"
  printf 'SC_HIVE_DIR="%s"\n' "$T/sl/nowhere" > "$T/sl/gone.env"
  says "a missing hive is said in the one row" "$(PATHS_FILE="$T/sl/gone.env" sl '35 156 4 0 1')" "42% | hive offline |"

  # A window or the direct figure at its warning colour is something to act
  # on: it is shown whatever the width, before the plan step, which Claude
  # Code would cut off first.
  calm="$payload"
  payload="${calm/\"used_percentage\":31/\"used_percentage\":96}"
  is "a 5h window at 96% stays at 48 columns" "$(sl '24 48 4 0 1')" \
    "Opus 5.5 high | 42% | 5h 96% | ▓░ 1/2 Writing the test"
  is "... before the step when the pane is wide" "$(sl '35 156 4 0 1')" \
    "Opus 5.5 high | 42% | 5h 96% | ▓░ 1/2 Writing the test | 7d 55%"
  is "... on a row of its own where the first has no room for it" "$(sl '24 26 4 0 1')" \
    "Opus 5.5 high | 42% | ▓░ 1/2 Writing the test
5h 96%"
  payload="${calm/\"used_percentage\":55/\"used_percentage\":60}"
  says "a 7d window turned yellow stays too" "$(sl '24 48 4 0 1')" "42% | 7d 60% |"
  payload="$calm"
  printf 'x\tBash\t3072\n' > "$T/sl/deleg/panes.tsv"
  says "direct bytes at their warning stay" "$(sl '24 48 4 0 1')" "42% | direct 3K |"
  printf 'x\tBash\t1024\n' > "$T/sl/deleg/panes.tsv"
  case "$(sl '35 156 4 0 1')" in *direct*) bad "a calm direct figure takes room in a small pane" ;; *) ok "a calm direct figure is left out" ;; esac
  rm -f "$T/sl/deleg/panes.tsv"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
