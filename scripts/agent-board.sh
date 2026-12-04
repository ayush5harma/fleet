#!/usr/bin/env bash
# agent-board: every agent running on this Mac, across Claude Code, Codex and
# agy, in one terminal view (2026-09-27): tool, session name and directory,
# model, plan bar and current step, elapsed time, tokens where the tool
# records them, and running subagents indented under their session.
#
#   agent-board                 refresh every 2 s (Ctrl-C to leave)
#   agent-board --once          print once
#   agent-board --interval 5    refresh every 5 s
#   agent-board --json          the rows as JSON (for scripts and tests)
#
# How sessions are found, per tool (scripts/lib/agent-progress.py):
#   Claude  each identity's <config>/sessions/<pid>.json registry (pid,
#           sessionId, cwd, name, status), live pids only, and the session's
#           transcript under <config>/projects/.
#   Codex   `codex` processes and their cwd (lsof), matched to the newest
#           top-level rollout under ~/.codex/sessions with that cwd; a
#           sub-agent is a rollout naming it as parent_thread_id.
#   agy     `agy` processes and their cwd, matched to the summary its status
#           line leaves (agy-statusline); without one, the newest brain/
#           conversation written since the process started.
here="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")")"
command -v python3 >/dev/null 2>&1 || { echo "agent-board: python3 not found" >&2; exit 1; }
exec python3 "$here/lib/agent-progress.py" board "$@"
