#!/usr/bin/env bash
#
# The offline suites for the identity apps (sc.features.identities,
# docs/permissions.md): small apps this Mac builds and signs for itself, each
# the parent of a tool, so that macOS privacy lists tmux, Claude Code sessions
# in a pane and the scheduled jobs under a name that stays.
#
#   bash test/identities/run-all.sh
#
#   helper.sh   helpers/identity-host.c, built with the system compiler and
#               run: the program's status, the signals it passes, --detach
#   install.sh  scripts/identity-install.sh with stub signing tools: what is
#               copied and signed, what is left alone, never ad hoc
#   wiring.sh   the tmux server's start, a Claude Code session in a pane and a
#               scheduled job, each with the app and without it
#   privacy.sh  `privacy status`, `grant`, `clean` and `pending` against a
#               fixture privacy database
#
# Scratch directories, stub tools and a fixture database only: no real privacy
# database or grant, keychain, launchd, tmux socket or /Applications. What no
# suite can hold, that macOS names the app for what the hosted tool reads, was
# measured with tccd's log (the header of helpers/identity-host.c).
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0; skipped=0
for s in helper.sh install.sh wiring.sh privacy.sh; do
  out="$(bash "$s" 2>&1)"; st=$?
  if [ "$st" -eq 0 ]; then
    printf 'PASS  %s  (%s)\n' "$s" "$(printf '%s\n' "$out" | tail -n 1)"
  elif [ "$st" -eq 77 ]; then
    skipped=1; printf 'SKIP  %s  (%s)\n' "$s" "$(printf '%s\n' "$out" | tail -n 1)"
  else
    rc=1; printf 'FAIL  %s\n' "$s"; printf '%s\n' "$out" | sed 's/^/      /'
  fi
done
# A skipped file proved nothing: the caller is told, as CI treats 77.
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
