#!/usr/bin/env bash
# tmux-pane-state: what each tmux pane's Claude Code session is doing, kept as
# the pane's user option @fleet_state (working, needs-you, done, or unset).
# hosts/common/home/tmux-panes.conf draws it on the pane's border and counts it
# in the status line; deployed to ~/.local/bin by hosts/common/home/scripts.nix.
# Event-driven on purpose: the hooks in claude-settings.base.json call this, so
# nothing polls.
#
#   tmux-pane-state working|needs-you|done|clear   a Claude Code hook
#   tmux-pane-state resume                         PostToolUse: needs-you only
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
usage() {
  echo "usage: tmux-pane-state working|needs-you|done|clear|resume|idle | next <client> <pane> | pick <client> <pane>"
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
  # is an error on Claude Code's side.
  [ -t 0 ] || input=$(cat)
  [ -n "${TMUX:-}" ] || return 0
  [ "${CLAUDE_CODE_ENTRYPOINT:-cli}" = cli ] || return 0
  local pane="${TMUX_PANE:-}"
  case "$pane" in %*) pane="${pane#%}" ;; *) return 0 ;; esac
  case "$pane" in ''|*[!0-9]*) return 0 ;; esac
  pane="%$pane"
  command -v tmux >/dev/null || return 0
  case "$1" in
    clear) bounded set-option -p -u -t "$pane" @fleet_state ;;
    resume)
      # A subagent finishing a tool says nothing about a prompt that the
      # owner still has to answer. Its input carries agent_id; a quoted
      # "agent_id": inside a string value would be escaped and not match.
      case "$input" in *'"agent_id":'*) return 0 ;; esac
      bounded if-shell -F -t "$pane" '#{==:#{@fleet_state},needs-you}' \
        "set-option -p -t $pane @fleet_state working" ;;
    idle)
      # Claude Code's notice that it has waited a minute for input. After a
      # turn that ended it says nothing new, and marking it turned every
      # finished pane amber a minute later (seen 2026-12-28), so `done` and
      # no state are left alone. A pane still marked working is one whose
      # turn ended without Stop (an API error): that one does need its owner.
      bounded if-shell -F -t "$pane" '#{==:#{@fleet_state},working}' \
        "set-option -p -t $pane @fleet_state needs-you" ;;
    *) bounded set-option -p -t "$pane" @fleet_state "$1" ;;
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
  working|needs-you|done|clear|resume|idle) hook "$1" ;;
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
