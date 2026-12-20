#!/usr/bin/env bash
# Claude Code SessionStart hook (claude-settings.base.json; deployed to
# ~/.local/bin/claude-session-start). Whatever a SessionStart hook prints on
# stdout becomes context for the session, so this prints at most two lines,
# and only when something is worth knowing:
#   - every Claude memory directory on this fleet is a symlink into the
#     host's Drive hive (claude-hive.sh), so with Drive unmounted auto-memory
#     reads come back empty and writes fail: a session would otherwise
#     conclude "nothing is known" and start re-learning;
#   - after a compaction (hook input `source` = "compact"), the newest
#     handoff saved under ~/.claude/plans/handoffs for this project in the
#     last day (the /handoff skill that wrote them was removed 2026-11-30, so
#     only a hand-made one) is named, because that file holds the full context transplant while the
#     compacted summary is a digest of it;
#   - on a resume (`source` = "resume") that reached the model above the
#     resume token threshold without being compacted -- the session picker
#     or /resume, when Claude Code's own "Resume from summary" dialog was
#     declined or not offered -- one line asks the model to suggest /compact
#     once (2026-09-07). claude-launch compacts every -c / -r <session>
#     resume itself and marks that with CLAUDE_RESUME_COMPACTING, so this
#     line never precedes a compaction that is about to happen anyway.
# Silent otherwise. Never fails the session (always exit 0).
input="$(cat 2>/dev/null || true)"
# The checkout, when the lib is not beside the script: the environment, then
# paths.env, never a guess (2026-12-13). With neither, one line on stderr (stdout
# is session context) and the hook still ends 0.
_sc_r="${SC_SYSTEM_REPO:-}"
[ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
for _lib in \
  "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/lib/paths.sh" \
  "${_sc_r:+$_sc_r/scripts/lib/paths.sh}"; do
  # shellcheck disable=SC1090
  [ -n "$_lib" ] && [ -f "$_lib" ] && { . "$_lib"; break; }
done
unset _lib _sc_r
command -v sc_load_paths >/dev/null 2>&1 || { echo "claude-session-start: no scripts/lib beside it and no checkout known (SC_SYSTEM_REPO is not set in the environment or paths.env)" >&2; exit 0; }
sc_load_paths
hive="${CLAUDE_HIVE_DIR:-${SC_HIVE_DIR:-}}"
if [ -n "$hive" ] && [ ! -d "$hive" ]; then
  echo "WARNING: this host's Claude hive is not mounted ($hive). Auto-memory reads will be empty and writes will fail until Google Drive mounts — do not conclude that no memory exists; say so and continue, or ask to mount Drive."
fi
source=""; command -v jq >/dev/null 2>&1 && source="$(printf '%s' "$input" | jq -r '.source // empty' 2>/dev/null)"
if [ "$source" = "compact" ]; then
  project="$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")"
  newest="$(find "$HOME/.claude/plans/handoffs" -maxdepth 1 -name "${project}-*.md" -mtime -1 2>/dev/null | sort | tail -1)"
  [ -n "$newest" ] && echo "Context was just compacted. A full handoff for this project was saved before it: $newest (read it before assuming anything the summary does not say)."
fi
if [ "$source" = "resume" ] && [ -z "${CLAUDE_RESUME_COMPACTING:-}" ] && command -v claude-resume-compact >/dev/null 2>&1; then
  transcript="$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null)"
  if [ -n "$transcript" ] && measure="$(claude-resume-compact measure "$transcript" 2>/dev/null)"; then
    tokens="${measure#tokens=}"; tokens="${tokens%% *}"
    echo "This session resumed with about $((tokens / 1000))k tokens of history and was not compacted (the fleet policy is to resume large sessions from a summary). Unless the user's first message says otherwise, suggest /compact <focus> once, in one line, before continuing."
  fi
fi
exit 0
