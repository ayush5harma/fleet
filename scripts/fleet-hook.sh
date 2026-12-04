#!/bin/bash
# fleet-hook: the entry the tool hooks call (Claude Code PreToolUse on Bash and
# SessionStart; Codex and agy hooks where they have them).
#
#   fleet-hook pre-bash       refuse ONCE a command that starts what a live setup provides
#   fleet-hook session-start  print what other sessions, setups and claims are doing in this repo
#
# It runs before every shell command of every session, so the common path must
# cost almost nothing: it decides in shell, with builtins only, whether Python
# is needed at all. pre-bash starts Python only when the ledger exists AND the
# payload contains one of the starter strings below; session-start only when the
# ledger exists. The starter list is the substring list in
# scripts/lib/fleetlib/cmd_hook.py (STARTERS), which then checks properly that a
# starter begins a command and that a live setup matches it; this match is
# deliberately coarse (it also sees the payload's other fields), so a false
# positive costs one Python start. A starter typed with unusual spacing gets
# past it, which fails open.
#
# Measured 2026-11-30 on the personal Mac (macOS 27, /bin/bash 3.2.57, 200 runs of a
# non-matching Bash payload through `/bin/bash fleet-hook.sh pre-bash`):
# 3.40 ms per call, of which 3.07 ms is /bin/bash starting and exiting with
# nothing to do (200 runs of `/bin/bash -c true`), so the hook adds about
# 0.3 ms; with no ledger it is 3.30 ms; a matching command, which starts
# Python and the ledger, costs 68.9 ms. test/fleet/hook.sh proves the
# non-matching path never starts python3.
#
# Fail open: any problem exits 0, so a broken ledger never blocks a command.
# Only a deliberate refusal (status 2 from `fleet hook`) is passed on, and
# `fleet pause` turns the hook off like every other part of fleet.
# Valid under /bin/bash 3.2: no associative arrays, no ${var,,}, no mapfile.

event="${1:-}"
state="${FLEET_STATE_DIR:-$HOME/.local/state/system-config/fleet}"

[ -t 0 ] && exit 0
IFS= read -r -d '' payload || true

[ -f "$state/ledger.db" ] || exit 0
[ -f "$state/paused" ] && exit 0

case "$event" in
  pre-bash)
    # "pnpm run dev" contains "npm run dev" as a substring, which shellcheck sees as
    # shadowing; the list is kept identical to STARTERS on purpose.
    # shellcheck disable=SC2221,SC2222
    case "$payload" in
      *"npm run dev"*|*"npm start"*|*"pnpm dev"*|*"pnpm run dev"*|*"pnpm start"*|*"yarn dev"*|*"yarn start"*|\
      *"bun run dev"*|*"bun dev"*|*"next dev"*|*"xcrun simctl boot"*|*"docker compose up"*|*"docker-compose up"*) ;;
      *) exit 0 ;;
    esac
    ;;
  session-start) ;;
  *) exit 0 ;;
esac

if [ -n "${FLEET_BIN:-}" ]; then
  fleet_bin="$FLEET_BIN"
elif command -v fleet >/dev/null 2>&1; then
  fleet_bin=fleet
else
  fleet_bin="${BASH_SOURCE[0]%/*}/fleet.py"
fi

case "$fleet_bin" in
  *.py) printf '%s' "$payload" | python3 "$fleet_bin" hook "$event" ;;
  *) printf '%s' "$payload" | "$fleet_bin" hook "$event" ;;
esac
status=$?
[ "$status" -eq 2 ] && exit 2
exit 0
