#!/usr/bin/env bash
# Root half of retiring Logi Options+: what trashing /Applications/logioptionsplus.app
# leaves in root-owned places. Measured on the personal Mac 2026-12-01 after the manifest
# entry was removed: /Library/LaunchAgents/com.logi.optionsplus.plist,
# /Library/LaunchDaemons/com.logi.optionsplus.updater.plist (a root updater that
# keeps running) and /Library/Application Support/Logitech.localized/LogiOptionsPlus.
# The per-user agent and its privacy grants are the user half, in
# retire-removed-tools.sh.
#
# Runs as one activation step after install-apps (which trashes the app), only
# when the app is absent, so a hand-installed Logi is never broken. Idempotent
# and silent when there is nothing to do; never fails its caller.
#
# NEVER touched: Logitech.localized/LogiRightSightForWebcams, the label
# com.logitech.LogiRightSight.Agent and /Library/Application Support/Logi, a
# different product the owner keeps. Every path is literal, no glob.
#
# SC_LOGI_ROOT is a prefix for every path, set only by test/retire-removed/logi.sh
# (empty in production); SC_LAUNCHCTL is the launchd stand-in.
set -uo pipefail

R="${SC_LOGI_ROOT:-}"
LAUNCHCTL="${SC_LAUNCHCTL:-/bin/launchctl}"

[ -e "$R/Applications/logioptionsplus.app" ] && exit 0

say() { printf '  %s\n' "$*"; }

# launchctl is used for real only without the test prefix (same rule as
# retire-removed-tools.sh: a scratch tree must not reach the real launchd).
if [ -z "$R" ] || [ -n "${SC_LAUNCHCTL:-}" ]; then
  if "$LAUNCHCTL" print system/com.logi.optionsplus.updater >/dev/null 2>&1; then
    if "$LAUNCHCTL" bootout system/com.logi.optionsplus.updater >/dev/null 2>&1; then
      say "stopped the com.logi.optionsplus.updater daemon"
    else
      say "could not boot out com.logi.optionsplus.updater (gone after a restart)"
    fi
  fi
fi

for f in \
  "$R/Library/LaunchAgents/com.logi.optionsplus.plist" \
  "$R/Library/LaunchDaemons/com.logi.optionsplus.updater.plist"; do
  if [ -e "$f" ] || [ -L "$f" ]; then
    if rm -f "$f"; then say "removed ${f#"$R"}"; else say "could not remove $f"; fi
  fi
done

d="$R/Library/Application Support/Logitech.localized/LogiOptionsPlus"
if [ -e "$d" ] || [ -L "$d" ]; then
  if rm -rf "$d"; then say "removed ${d#"$R"}"; else say "could not remove $d"; fi
fi
exit 0
