#!/usr/bin/env bash
# agent-screen: the fleet's entry point to a virtual screen for one agent run
# (deployed as ~/.local/bin/agent-screen on both Macs). The tool is the owner's
# agentic-screens (the owner's repository, AS_REPO in the installer), built into
# /Applications/AgenticScreens.app by scripts/agentic-screens-install.sh; this
# wrapper only sets the fleet's defaults and execs that repository's own
# agent-screen shim, which keeps the command line, exit codes and stdout
# contract agents and rules already use:
#
#   agent-screen [--session <id>] up <url> | peek [on|off] | down | status |
#                need <what> | wait-owner [timeout_s] | attach | detach |
#                resume | selftest
#
# Two defaults, each overridable by setting the variable (an explicit empty
# value included) before the call:
#
#   AGENTIC_SCREENS_RESPONSIBLE=self
#       The helper process is its own responsible process, so Screen Recording
#       and Accessibility belong to AgenticScreens.app and read the same from
#       Terminal.app and from the headless Claude Code bundle. The tool's
#       default, `caller`, would tie them to whichever terminal ran the
#       command, and the two identities here do not share grants. Stable
#       because the install signs with the local identity.
#   AGENTIC_SCREENS_FALLBACK_FRONT=com.apple.Terminal
#       The app brought back after `detach` when the one recorded at `attach`
#       was Safari. The tool's default is Ghostty, which this fleet no longer
#       installs.
#
# Recordings keep the tool's own default, $SC_ARTIFACTS_DIR/Agent Screen
# Recordings (read from /etc/system-config/paths.env), which is already the
# right folder on both hosts.
#
# Not installed: exit 3, the tool's own "unavailable" code, with the line that
# says how it gets installed. AGENTIC_SCREENS_SHIM names another shim (the
# offline suite's seam).
set -u

[ -n "${AGENTIC_SCREENS_RESPONSIBLE+x}" ] || export AGENTIC_SCREENS_RESPONSIBLE=self
[ -n "${AGENTIC_SCREENS_FALLBACK_FRONT+x}" ] || export AGENTIC_SCREENS_FALLBACK_FRONT=com.apple.Terminal

SHIM="${AGENTIC_SCREENS_SHIM:-$HOME/.local/share/system-config/agentic-screens/agent-screen}"
if [ ! -x "$SHIM" ]; then
  echo "agent-screen: unavailable: AgenticScreens is not installed (tools-update builds it from the repository's newest commit; run tools-update, and \`pending\` says what is blocking it)" >&2
  exit 3
fi
exec "$SHIM" "$@"
