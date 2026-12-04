#!/usr/bin/env bash
# claude-session: attach to (or create) the `claude` tmux session, so ONE
# command typed in an SSH or mosh client on a phone lands in a Claude Code
# session.
#
# See scripts/codex-session.sh for why this is a script rather than an alias
# and why the command only runs on CREATE (tmux's -A attaches to an existing
# session and ignores the command, which is the "pick up where I left off"
# semantics the phone wants).
#
# THE IDENTITY, which is the one thing this could get wrong. This fleet runs
# two Claude Code identities out of one binary, chosen by CLAUDE_CONFIG_DIR,
# and the `claude` / `claude-extended` SHELL ALIASES are what set it
# (hosts/common/home/shell.nix). A tmux command is not run through an
# interactive shell, so no alias applies here: the identity has to be set
# explicitly, and it is set to the same default the bare `claude` alias uses
# (~/.claude-personal), with --extended for the other one. Anything already in
# the environment wins, so a session started from a shell that had exported it
# keeps that identity.
#
# It execs claude-launch, not `claude`, so a session started from the phone is
# named and coloured by the same rules as one started at the keyboard (see
# scripts/claude-launch.sh).
#
# NOT VERIFIED: how Claude Code's /diff side panel renders inside tmux inside
# mosh. mosh synchronises screen STATE rather than streaming output, and that
# panel is a multi-column redraw; tmux underneath is what makes scrollback work
# at all over mosh, but its fidelity for that specific panel was not tested.
# .claude/rules/remote-shell.md records this as open.
set -uo pipefail

SESSION="claude"
extended=0
remote=0
dir=""

usage() {
  cat <<'USAGE'
usage: claude-session [--extended] [--remote] [dir]

  (no args)    attach to the `claude` tmux session, creating it in $PWD and
               starting Claude Code in it when it does not exist yet
  dir          create the session in <dir> instead (ignored if it exists)
  --extended   use the work identity (no CLAUDE_CONFIG_DIR), as `claude-extended` does
  --remote     say how to continue a Claude Code session from the phone without
               a terminal at all, and exit
USAGE
}

for a in "$@"; do
  case "$a" in
    --extended) extended=1; SESSION="claude-extended" ;;
    --remote) remote=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) printf 'claude-session: unknown option %s\n' "$a" >&2; usage >&2; exit 2 ;;
    *) [ -z "$dir" ] && dir="$a" ;;
  esac
done

# The terminal is the SECOND-best way to reach Claude Code from a phone, and
# saying so here is cheaper than letting someone fight a TUI on a 6-inch
# screen: Remote Control mirrors the same local session into the Claude iOS app
# as chat, with no NetBird, no UDP and no terminal in the way.
if [ "$remote" -eq 1 ]; then
  printf 'Attach to this exact tmux session over SSH or mosh from the phone.\n'
  printf 'Anthropic Remote Control is the separate native route: run `claude-remote` here, then use the Claude iOS app.\n'
  exit 0
fi

if ! command -v claude-launch >/dev/null 2>&1; then
  printf 'claude-session: claude-launch is not on PATH — has this Mac taken a switch yet?\n' >&2
  exit 1
fi

[ -n "$dir" ] || dir="$PWD"
if [ ! -d "$dir" ]; then
  printf 'claude-session: %s is not a directory\n' "$dir" >&2
  exit 1
fi
command -v agent-worktree-lifecycle >/dev/null 2>&1 && agent-worktree-lifecycle begin "$dir" >/dev/null 2>&1 || true

# Start tmux in the login session first when called over ssh (Keychain;
# scripts/tmux-gui-server.sh).
command -v tmux-gui-server >/dev/null 2>&1 && tmux-gui-server
if [ "$extended" -eq 1 ]; then
  exec tmux new-session -A -s "$SESSION" -c "$dir" env -u CLAUDE_CONFIG_DIR \
    claude-launch
fi
exec tmux new-session -A -s "$SESSION" -c "$dir" \
  env CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude-personal}" \
  claude-launch
