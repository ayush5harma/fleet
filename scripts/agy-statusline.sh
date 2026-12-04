#!/usr/bin/env bash
# agy's status line: model, plan bar and elapsed time (2026-09-27). Wired by
# agy-settings.base.json (`statusLine.command`), which generate-mcp-config.sh
# merges into ~/.gemini/antigravity-cli/settings.json; deployed to
# ~/.local/bin/agy-statusline by hosts/common/home/scripts.nix.
#
# agy 1.2.11 pipes its state JSON on stdin on every state change (help text:
# "/statusline <command>  Configure a custom shell command to render the
# statusline"; payload type names in the binary: StatusLineData with model,
# context_window, workspace, conversation_id, conversation_title,
# transcript_path, subagents, cost, quota, plan_tier). The line is:
#
#   <agy-usage-statusline's line> · ▓▓░░░ 2/5 <step> · 4m12s
#   ↳ <model> · <subagent>: <task>        (one per running subagent)
#
# The first part is still Usage Meter's own agy-usage-statusline when it is
# installed, because that command is also the bridge that caches agy's quota
# for the meter (hosts/common/home/services.nix): replacing it outright would
# have silently emptied the meter's agy row. Without it, the model name leads.
# The plan is agy's planning-mode task.md in the conversation's brain
# directory, read by scripts/lib/agent-progress.py.
#
# AGENT_PROGRESS_CAPTURE=1 in agy's environment saves the last payload to
# ~/.cache/system-config/agent-progress/agy-payload.json (0600), for checking
# the field names above against a live run.
payload=$(cat)
here="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")")"
AP="$here/lib/agent-progress.py"

usage="${AGY_USAGE_STATUSLINE:-$HOME/.local/bin/agy-usage-statusline}"
# A profile (scripts/agy-profile.sh) starts agy with another HOME. The meter's
# quota bridge belongs to the real login only: fed a profile's payload it would
# cache that account's quota in place of the primary's, so a profile's line is
# the model-led one. When the real home is still reachable the bridge is found
# there for the primary. AGY_PROFILE is exported by `agy-profile run`.
if [ -n "${AGY_PROFILE:-}" ] && [ "$AGY_PROFILE" != primary ]; then
  usage=""
elif [ -n "${AGY_PROFILE_REAL_HOME:-}" ] && [ ! -x "$usage" ]; then
  usage="$AGY_PROFILE_REAL_HOME/.local/bin/agy-usage-statusline"
fi
base=""
[ -n "$usage" ] && [ -x "$usage" ] && base=$(printf '%s' "$payload" | "$usage" 2>/dev/null | head -1)

extra=""
if [ -f "$AP" ] && command -v python3 >/dev/null 2>&1; then
  if [ -n "$base" ]; then
    extra=$(printf '%s' "$payload" | python3 "$AP" agy-lines 2>/dev/null)
  else
    extra=$(printf '%s' "$payload" | python3 "$AP" agy-lines --with-model 2>/dev/null)
  fi
fi

first="${extra%%$'\n'*}"
rest=""
[ "$first" != "$extra" ] && rest="${extra#*$'\n'}"
if [ -n "$base" ] && [ -n "$first" ]; then
  printf '%s \033[2m\302\267\033[0m %s\n' "$base" "$first"
elif [ -n "$base" ]; then
  printf '%s\n' "$base"
elif [ -n "$first" ]; then
  printf '%s\n' "$first"
else
  printf 'agy\n'
fi
[ -n "$rest" ] && printf '%s\n' "$rest"
exit 0
