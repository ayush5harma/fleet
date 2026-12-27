#!/usr/bin/env bash
# tmux-pane-state: what each tmux pane's Claude Code session is doing, kept as
# the pane's user option @fleet_state (working, needs-you, done, or unset), and
# in @fleet_wait the threads of that session whose permission prompt is open.
# hosts/common/home/tmux-panes.conf draws it on the pane's border and counts it
# in the status line; deployed to ~/.local/bin by hosts/common/home/scripts.nix.
# Event-driven on purpose: the hooks in claude-settings.base.json call this, so
# nothing polls.
#
#   tmux-pane-state working|needs-you|done|clear   a Claude Code hook
#   tmux-pane-state asking                         PermissionRequest
#   tmux-pane-state answered                       PostToolBatch, SubagentStop
#   tmux-pane-state idle                           the idle notice: working only
#   tmux-pane-state next <client> <pane>           M-a, the next pane that needs you
#   tmux-pane-state pick <client> <pane>           M-s, the session picker
#
# A HOOK MUST NEVER BE HELD UP OR BROKEN BY THIS. The hook forms print nothing
# (some events read stdout as instructions), exit 0 whatever happened, and give
# the one tmux call they make a second before it is killed.
#
# WHICH SESSIONS MAY WRITE (measured on Claude Code 2.1.358, 2026-12-28, hooks
# that dumped their environment, against a stand-in API):
#   - a session in a pane hands its hooks TMUX and TMUX_PANE, with
#     CLAUDE_CODE_ENTRYPOINT=cli;
#   - `claude -p` started by such a session (agent-arm, a script) inherits
#     TMUX_PANE and sets CLAUDE_CODE_ENTRYPOINT=sdk-cli. Its Stop and
#     SessionEnd would overwrite the state of the session that started it, so
#     only `cli` (or no value) writes;
#   - a background session (`claude --bg`), even one started from a pane, hands
#     its hooks no TMUX_PANE: it marks nothing.
#
# WHEN AN OPEN PROMPT IS OVER (measured the same way, 2.1.358, 2026-12-28). The
# rule is that a pane never says working while a prompt is open.
#   - PermissionRequest carries tool_name and tool_input but NO tool_use_id;
#     from a subagent it also carries agent_id. It fires when the prompt opens,
#     for AskUserQuestion too.
#   - PostToolUse and PostToolUseFailure carry tool_use_id and agent_id, but a
#     sibling call of the same thread runs and fires PostToolUse while the
#     prompt is still on screen (two Reads: 60 ms after PermissionRequest), and
#     its tool_input can differ from the request's (AskUserQuestion adds the
#     answers). So neither says which prompt was answered.
#   - PostToolBatch fires once every call of one turn of one thread has
#     resolved, failed ones included, and carries agent_id for a subagent: no
#     prompt of that thread can be open then. It is what turns the pane back to
#     working, so it stays amber until the whole batch has run.
#   - a subagent runs in the background: the main thread's Stop fired 60 ms
#     after the subagent's PermissionRequest, with the prompt open. Stop and
#     UserPromptSubmit therefore forget the main thread's prompts only.
#   - StopFailure fires for a turn an API error ended.
#   - refusing the main thread's prompt (No, or Esc) fires Interrupt and no
#     PostToolBatch; Esc on a subagent's prompt fires that subagent's
#     PostToolBatch and no Interrupt.
#   - in bypass mode PermissionRequest still fires for AskUserQuestion, and the
#     question stays on screen after claude-bypass-allow has said allow.
usage() {
  echo "usage: tmux-pane-state working|needs-you|done|clear|asking|answered|idle | next <client> <pane> | pick <client> <pane>"
}

# The tmux server's own PATH is what `run-shell` and a popup get, and a server
# that launchd started need not have the profiles on it (fzf is in the
# per-user one). Appended, so a caller's PATH still wins.
PATH="$PATH:/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-}/bin:${HOME:-}/.nix-profile/bin"
# A server with no locale makes a client print every non-ASCII character of a
# pane title as `_`.
[ -n "${LC_ALL:-}${LC_CTYPE:-}${LANG:-}" ] || export LC_CTYPE=UTF-8

# One tmux call, killed after a second. macOS older than 27 has no `timeout`,
# hence the watchdog. Its own output goes nowhere, so that the sleep it leaves
# behind holds no pipe of the hook's open.
bounded() {
  tmux "$@" </dev/null >/dev/null 2>&1 &
  local call=$!
  ( sleep 1; kill -9 "$call" ) </dev/null >/dev/null 2>&1 &
  local watch=$!
  wait "$call" 2>/dev/null
  kill "$watch" 2>/dev/null
}

hook() {
  exec 2>/dev/null
  local input=""
  # Read to the end even where it is not used: a writer left with a full pipe
  # is an error on Claude Code's side. Only the start is kept: the fields read
  # here come first, a PostToolBatch carries every result of the batch, and
  # bash 3.2 is slow to cut a large string.
  [ -t 0 ] || input=$(head -c 8192; cat >/dev/null)
  [ -n "${TMUX:-}" ] || return 0
  [ "${CLAUDE_CODE_ENTRYPOINT:-cli}" = cli ] || return 0
  local pane="${TMUX_PANE:-}"
  case "$pane" in %*) pane="${pane#%}" ;; *) return 0 ;; esac
  case "$pane" in ''|*[!0-9]*) return 0 ;; esac
  pane="%$pane"
  command -v tmux >/dev/null || return 0

  # Which thread the event is of. The common fields are ahead of
  # hook_event_name; what follows it (a tool's arguments) may use the same
  # names. A quoted copy inside a string value is escaped and does not match.
  local common="${input%%\"hook_event_name\"*}" who=main
  case "$common" in
    *'"agent_id":"'*) who="${common#*\"agent_id\":\"}"; who="${who%%\"*}" ;;
  esac
  # It goes into a tmux format below.
  case "$who" in ''|*[!A-Za-z0-9_-]*) who=other ;; esac
  # @fleet_wait is each waiting thread written @id@, and "it without this
  # thread" is evaluated by the tmux server, so two hooks cannot lose each
  # other's entry.
  local without="#{s/@$who@//:@fleet_wait}"

  case "$1" in
    clear)
      bounded set-option -p -u -t "$pane" @fleet_state ';' set-option -p -u -t "$pane" @fleet_wait ;;
    asking)
      # claude-bypass-allow answers this same event in bypass mode, so no
      # prompt shows and nothing is marked. A question and a plan to approve
      # show all the same; another that did would still be marked by the
      # permission notification, some seconds later.
      case "$common" in
        *'"permission_mode":"bypassPermissions"'*)
          case "$input" in
            *'"tool_name":"AskUserQuestion"'*|*'"tool_name":"ExitPlanMode"'*) ;;
            *) return 0 ;;
          esac ;;
      esac
      bounded set-option -p -a -t "$pane" @fleet_wait "@$who@" ';' \
        set-option -p -t "$pane" @fleet_state needs-you ;;
    answered)
      # working only if this thread was the one thing waited for: a pane that
      # needs its owner for something never recorded here is left alone.
      bounded if-shell -F -t "$pane" \
        "#{&&:#{==:#{@fleet_state},needs-you},#{&&:#{!=:#{@fleet_wait},},#{==:$without,}}}" \
        "set-option -p -t $pane @fleet_state working" ';' \
        set-option -p -F -t "$pane" @fleet_wait "$without" ;;
    working|done)
      # A new prompt or the end of a turn of the main thread. A subagent still
      # asking keeps the pane at needs-you.
      bounded set-option -p -F -t "$pane" @fleet_wait "$without" ';' \
        if-shell -F -t "$pane" '#{==:#{@fleet_wait},}' \
        "set-option -p -t $pane @fleet_state $1" \
        "set-option -p -t $pane @fleet_state needs-you" ;;
    idle)
      # Claude Code's notice that it has waited a minute for input. After a
      # turn that ended it says nothing new, and marking it turned every
      # finished pane amber a minute later (seen 2026-12-28), so `done` and
      # no state are left alone. A pane still marked working is one whose
      # turn ended with no hook saying so: that one does need its owner.
      bounded if-shell -F -t "$pane" '#{==:#{@fleet_state},working}' \
        "set-option -p -t $pane @fleet_state needs-you" ;;
    needs-you) bounded set-option -p -t "$pane" @fleet_state needs-you ;;
  esac
}

# M-a: the first pane after this one that needs the owner, in the order the
# server lists them, wrapping round.
next() {
  local client="$1" current="$2" id state first="" after="" seen=0
  while read -r id state; do
    if [ "$id" = "$current" ]; then seen=1; continue; fi
    [ "$state" = needs-you ] || continue
    [ -n "$first" ] || first="$id"
    if [ "$seen" = 1 ]; then after="$id"; break; fi
  done <<EOF
$(tmux list-panes -a -F '#{pane_id} #{@fleet_state}' 2>/dev/null)
EOF
  if [ -z "${after:-$first}" ]; then
    tmux display-message -c "$client" "no other pane needs you" 2>/dev/null
  else
    tmux switch-client -Z -c "$client" -t "${after:-$first}" 2>/dev/null
  fi
}

# M-s: every pane of every session with its state and title, type to filter.
# Without fzf, tmux's own tree.
pick() {
  local client="$1" current="$2" self
  if ! command -v fzf >/dev/null 2>&1; then
    tmux choose-tree -Zw -t "$current" 2>/dev/null
    return 0
  fi
  self="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/$(basename "${BASH_SOURCE[0]}")"
  tmux display-popup -c "$client" -t "$current" -E -w 90% -h 80% \
    "'$self' pick-list '$client'" 2>/dev/null
}

pick_list() {
  local client="$1" chosen tab
  tab=$(printf '\t')
  chosen=$(tmux -u list-panes -a -F "#{pane_id}${tab}#{p18:#{session_name}:#{window_index}.#{pane_index}}${tab}#{p10:#{?#{==:#{@fleet_state},needs-you},needs you,#{@fleet_state}}}${tab}#{s/^[^ -~] //:pane_title}" 2>/dev/null \
    | fzf --delimiter="$tab" --with-nth=2.. --reverse --prompt='pane> ') || return 0
  [ -z "$chosen" ] || tmux switch-client -Z -c "$client" -t "${chosen%%"$tab"*}" 2>/dev/null
}

case "${1:-}" in
  working|needs-you|done|clear|asking|answered|idle) hook "$1" ;;
  next|pick|pick-list)
    command -v tmux >/dev/null 2>&1 || exit 0
    case "$1" in
      next)      next "${2:-}" "${3:-}" ;;
      pick)      pick "${2:-}" "${3:-}" ;;
      pick-list) pick_list "${2:-}" ;;
    esac ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
# tmux shows a non-zero run-shell job in the pane, and Claude Code shows a
# hook's failure: nothing here is worth either.
exit 0
