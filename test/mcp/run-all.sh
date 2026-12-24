#!/usr/bin/env bash
#
# The offline suites for the 2026-09-20 "authenticate once, never open a tab"
# change: the three OAuth MCP servers moved off mcp-remote onto Claude Code's
# native remote client.
#
#   bash test/mcp/run-all.sh
#
# Both suites are OFFLINE and side-effect-free. generated-config.sh runs the
# real generator against a scratch HOME with SECRETS_ENC pointed at the repo's
# ciphertext, so no real config is touched and no secret is needed;
# headless-scoping.sh only reads the scripts. Nothing here reaches the network,
# Safari, or ~/.mcp-auth, and nothing needs the age key.
#
# Since 2026-12-25 Groww is back on mcp-remote in Claude Code: it accepts no
# return address the native client can use (scripts/generate-mcp-config.sh).
#
#   generated-config.sh    the generated CLAUDE CODE config carries no
#                          mcp-remote for atlassian / indmoney / growwmcp on
#                          either host, registers each as a native remote entry
#                          with no command or args, keeps the finance pair off
#                          the work host -- and keeps the shared mcp-remote
#                          Atlassian entry, which fills the ~/.mcp-auth cache
#   headless-scoping.sh    every headless `claude -p` / `--bg` in scripts/
#                          either passes --strict-mcp-config or is on an allow
#                          list with a written reason
#   off-servers-listed.sh  default-off servers are listed and disabled per
#                          project (generator + claude-launch), and codex
#                          parses its enabled = false tables (2026-09-27)
#   secret-launcher.sh     (2026-11-30) mcp-secret-launcher hands a server its
#                          own secrets in its environment when it starts, and
#                          nothing else, never on a command line
#   grafana-launcher.sh    (2026-11-30) mcp-grafana-launcher sources its helpers
#                          from the script's real path and finds its token
#                          under an agy profile's HOME
#   registry-signals.sh    (2026-11-30) checks/mcp-registry.nix rejects a
#                          malformed purpose, signals, secret profile, token
#                          key or single_sign_in flag
#   google-photos-launcher.sh  (2026-12-01) the launcher for the third-party
#                          Google Photos server: stdio only, account from a
#                          local file, local 0700 session, 20-write budget,
#                          nothing the review ruled out in its environment
#   google-photos-install.sh   its pinned install, against stub tools
#   mcp-remote-latest.sh   (2026-12-02) the newest mcp-remote release is
#                          cached and the configs regenerated; a garbled,
#                          older or missing answer changes nothing, and
#                          the real generator reads that cache
#   google-photos-registry.sh  its registry entry, the generated output and
#                          the denied tools in the settings floor
#   mcp-pins.sh            (2026-12-05, round-3 review H5) the npx/uvx servers
#                          name an exact version, never @latest: resolved at a
#                          switch, recorded per package, floors in
#                          mcp-package-floors.json, the real generator reads them
#   allow-tools.sh         (2026-12-05, round-3 review H5) servers that read
#                          private data or send it out are approved by tool name
#                          (an empty list: none) in Claude, Codex and agy
#
# generated-config.sh also plants a readable secrets file full of credential-
# shaped values and requires that none lands in any generated file, and checks
# the single sign-in entries (plant-secrets.sh holds the sentinels and the scan,
# and test/agentic-clis sources it too).
#
# What is NOT here, because it cannot be offline: that an unauthenticated
# native server opens no browser tab. That was measured by hand on 2026-09-20 --
# `claude -p --strict-mcp-config --mcp-config` naming all three unauthenticated
# servers left Safari at 5 tabs before and 5 after, where a single
# `claude mcp list` against the old mcp-remote config took it from 5 to 7.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call jq, perl and find; seed a PATH with both the Nix profile and
# /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="generated-config.sh headless-scoping.sh off-servers-listed.sh secret-launcher.sh grafana-launcher.sh registry-signals.sh mcp-remote-latest.sh mcp-pins.sh allow-tools.sh google-photos-launcher.sh google-photos-install.sh google-photos-registry.sh"
LOGDIR="$(mktemp -d)"
# Exit 77 = the suite could not run here (a tool it needs is missing): shown as
# SKIPPED, not a failure, and the runner then exits 77 unless something failed.
rc=0 skipped=0

for s in $ASSERTING; do
  printf '=== %-24s ' "$s"
  bash "$s" > "$LOGDIR/$s.out" 2>&1; st=$?
  if [ "$st" -eq 0 ]; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  elif [ "$st" -eq 77 ]; then
    skipped=1; printf 'SKIPPED  (%s)\n' "$(grep -m1 SKIP "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

printf '\nfull output: %s\n' "$LOGDIR"
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
