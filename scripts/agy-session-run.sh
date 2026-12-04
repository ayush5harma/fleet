#!/usr/bin/env bash
# The agy hook surface has no verified session-end event (reviewed 2026-09-23).
# This wrapper owns the CLI child, so only its successful process exit can close
# a worktree; a crash, interrupt or non-zero result preserves it for recovery.
#
# AGY_PROFILE, set by `agy-session --account NAME`, names the Google account to
# run as: agy then starts through agy-profile, which gives it that account's
# HOME. Unset, it is plain `agy` on the real home, as before.
set -u
dir="$1"
shift
if [ -n "${AGY_PROFILE:-}" ]; then
  _ap="$(command -v agy-profile 2>/dev/null || true)"
  [ -n "$_ap" ] || _ap="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/agy-profile.sh"
  agy_cmd=("$_ap" run "$AGY_PROFILE" --)
else
  agy_cmd=(agy)
fi
if ! command -v agent-worktree-lifecycle >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  exec "${agy_cmd[@]}" "$@"
fi
agent-worktree-lifecycle begin "$dir" >/dev/null 2>&1 || true
session_id="agy-${$}-$(uuidgen 2>/dev/null || date +%s)"
event="$(jq -cn --arg cwd "$dir" --arg session_id "$session_id" '{cwd:$cwd,session_id:$session_id}')"
printf '%s' "$event" | agent-worktree-lifecycle register >/dev/null 2>&1 || true
"${agy_cmd[@]}" "$@"
status=$?
if [ "$status" -eq 0 ]; then
  # 2026-09-23: a real process-exit probe left an orphaned queued event when
  # its terminal process group exited. Keep this wrapper alive until close
  # completes; unlike a native hook, it has no three-second deadline.
  printf '%s' "$event" | jq -c '. + {reason:"other"}' | AGENT_WORKTREE_LIFECYCLE_SYNC=1 agent-worktree-lifecycle close || true
fi
exit "$status"
