#!/usr/bin/env bash
# claude-team: one interactive Claude Code session with agent teams ON.
#
# Agent teams (a lead session plus teammates that share a task list and
# message each other) stay OFF in the settings floor on purpose: while
# CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS is set, a subagent the lead names on
# its own launches as a teammate, so teams form in sessions that never asked
# for one, and each teammate is a whole session (the docs measure plan-mode
# teams at roughly seven times a single session). This launcher scopes the
# flag to one session, which is the shape the rule in
# ~/.claude/rules/model-routing.md prescribes: competing hypotheses, a
# review from several lenses at once, a change whose layers can be owned
# separately. Everything else is a subagent or a background session.
#
# Usage: claude-team [-t] [claude arguments...]
#   -t  split panes: one tmux pane per teammate. Run it INSIDE a tmux session
#       (tmux new -s claude); Claude Code's split-pane teammate mode knows tmux,
#       not a terminal's own splits, so outside tmux the flag falls back to the
#       in-process panel with a note.
#
# Teammate models: name them in the prompt ("Spawn three teammates using
# Sonnet ..."); an unnamed teammate runs on the settings floor's subagent
# default (Sonnet). The panel keys are printed on start.
set -euo pipefail

mode="in-process"
if [ "${1:-}" = "-t" ]; then
  shift
  if [ -n "${TMUX:-}" ]; then mode="tmux"; else echo "claude-team: -t needs to run inside tmux (tmux new -s claude); using the in-process panel" >&2; fi
fi

# Anthropic's ClaudeCode.app rather than the version-named binary, so this
# session's privacy grants are keyed to a bundle id that survives every update
# (2026-09-20; `sc_claude_bin` in scripts/lib/claude-bin.sh carries the whole
# reason and every fallback). A teammate session is INTERACTIVE, which is the
# shape that put rows named "2.1.261" and "2.1.273" in the Full Disk Access
# pane -- and it does not inherit the terminal's grants when it is reached over
# mosh from the phone, where the responsible process is not the terminal at
# all.
CLAUDE_BIN="claude"
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# Set here, not only by the library: without it a value left in the
# environment by a parent would be run in front of Claude Code below.
SC_CLAUDE_DISCLAIM=""
if [ -r "$_LIBDIR/claude-bin.sh" ]; then
  # shellcheck source=lib/claude-bin.sh
  . "$_LIBDIR/claude-bin.sh"
  CLAUDE_BIN="$(sc_claude_bin)"
  # A teammate session in a tmux pane answers to "Claude Code", not to the
  # tmux binary in the store (sc_claude_disclaim says why).
  sc_claude_disclaim "$CLAUDE_BIN"
fi
unset _LIBDIR
# Gated on the RESOLVED binary rather than on a bare `claude`: with the bundle
# present but ~/.local/bin off PATH, the old `command -v claude` test refused a
# session the new mechanism could have started (PR #64 review).
case "$CLAUDE_BIN" in
  */*) [ -x "$CLAUDE_BIN" ] || { echo "claude-team: $CLAUDE_BIN is not executable" >&2; exit 1; } ;;
  *)   command -v claude >/dev/null 2>&1 || { echo "claude-team: claude not on PATH" >&2; exit 1; } ;;
esac

cat >&2 <<'EOM'
agent teams: ON for this session only.
  panel   up/down selects a teammate, Enter opens it (type to message it, Esc back), x stops it, Ctrl+T toggles the shared task list
  ask     "Spawn 3 teammates using Sonnet, one per hypothesis: ...; have them try to disprove each other, then report consensus"
  end     "ask every teammate to shut down" (the team's directories are removed when the session exits)
EOM
# The session's own model, for claude-delegation-guard's gate (2026-09-21, PR
# #61 review). Exported UNCONDITIONALLY, empty when this launcher cannot tell:
# the variable is inherited, and a stale one from the shell that ran this
# would gate the new session as whatever the old one was. Empty means "not
# known here", and the gate then reads the live model the status line records.
team_model=""
_expect=0
for a in "$@"; do
  if [ "$_expect" -eq 1 ]; then team_model="$a"; _expect=0; continue; fi
  case "$a" in -m|--model) _expect=1 ;; --model=*) team_model="${a#--model=}" ;; esac
done
export CLAUDE_SESSION_MODEL="$team_model"
CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 exec ${SC_CLAUDE_DISCLAIM:+"$SC_CLAUDE_DISCLAIM"} "$CLAUDE_BIN" --teammate-mode "$mode" "$@"
