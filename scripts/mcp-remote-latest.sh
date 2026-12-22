#!/usr/bin/env bash
# Moves the mcp-remote version every generated MCP config names to npm's
# newest release (2026-12-02, the owner's rule that everything installed here
# follows its latest; a browser consent after a move is accepted).
#
#   mcp-remote-latest.sh [hostname]     (without one the generator resolves it)
#
# Called from tools-update.sh, so on every plain switch. It asks the registry
# for the newest version (one bounded `npm view`), writes it to
# ~/.cache/system-config/mcp-remote-version and, when that changed what the
# configs would name, runs the generator for this host. The readers
# (generate-mcp-config.sh, pending-setup.sh, fleetlib/mcp_registry.py) take the
# cached version only when it is a plain x.y.z at or above the floor, which is
# the version on the generator's own `MCP_REMOTE="mcp-remote@..."` line: an
# answer that is garbled, a pre-release or older than the floor changes
# nothing, the chrome-ua-update.sh rule.
#
# Why a cache and not `mcp-remote@latest` in the configs: with a tag npx asks
# the registry at every server start, a start without the network fails, and a
# release in the middle of the day would change the proxy under running
# clients. Resolved here, the version moves only when a switch runs, and the
# generated files stay exact.
#
# Sign-ins survive a move since 0.2: mcp-remote keeps them in one folder per
# storage layout (`mcp-remote-v1`, measured on 0.17.2 on 2026-12-02 with a
# scratch MCP_REMOTE_CONFIG_DIR and a stubbed `open`), not one per version as
# 0.1.x did. Leaving 0.1.37 therefore costs one consent and later moves none.
#
# Never fatal, exit 0 always: no npm, no answer or a rejected one keeps the
# current version and says so in one line.
#
# Seams for test/mcp/mcp-remote-latest.sh (HOME is the other): MR_NPM,
# MR_GENERATOR, MR_TIMEOUT (15 s).

set -uo pipefail

host="${1:-}"

_SCRIPTDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
# shellcheck disable=SC1091
. "$_SCRIPTDIR/lib/proc.sh"

# The deployed generator, the one `mcp-refresh` runs, when there is one: after
# a switch it is the copy activation just ran, whichever checkout this script
# was started from.
GENERATOR="${MR_GENERATOR:-$HOME/.local/bin/generate-mcp-config}"
[ -r "$GENERATOR" ] || GENERATOR="$_SCRIPTDIR/generate-mcp-config.sh"
NPM="${MR_NPM:-npm}"
CACHE_DIR="$HOME/.cache/system-config"
CACHE="$CACHE_DIR/mcp-remote-version"

say() { printf '  %s\n' "$*"; }
# mcp-remote left where it was: WARNING is what puts the line in nix-switch's
# summary (2026-12-22).
warn() { say "WARNING: $*"; }
is_version() { printf '%s' "$1" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; }
# at_least <a> <b>: a >= b by sort -V (both plain x.y.z, checked by the caller).
at_least() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }

floor="$(sed -n 's/^MCP_REMOTE="mcp-remote@\(.*\)"$/\1/p' "$GENERATOR" 2>/dev/null | head -n 1)"
is_version "$floor" || { warn "mcp-remote: no version on the generator's MCP_REMOTE line -- left alone"; exit 0; }

# What the configs name today: the cached version when a reader would take it.
current="$floor"
seen="$(head -n 1 "$CACHE" 2>/dev/null || true)"
if is_version "$seen" && at_least "$seen" "$floor"; then current="$seen"; fi

command -v "$NPM" >/dev/null 2>&1 || { warn "mcp-remote $current: npm is not installed, so the newest release was not asked for"; exit 0; }
mkdir -p "$CACHE_DIR" || { warn "mcp-remote $current: cannot create $CACHE_DIR"; exit 0; }

latest=""
if bounded_capture "${MR_TIMEOUT:-15}" 0.2 "$CACHE.tmp" "$NPM" view mcp-remote version; then
  latest="$(grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' "$CACHE.tmp" 2>/dev/null | head -n 1)"
fi
rm -f "$CACHE.tmp"

if [ -z "$latest" ]; then
  # Under tools-update this joins its one "not updated" line.
  if [ -n "${TU_BEHIND_FILE:-}" ]; then
    echo mcp-remote >>"$TU_BEHIND_FILE"
    say "mcp-remote $current: the registry gave no version, so it stays"
  else
    warn "mcp-remote $current: the registry gave no version, so it stays"
  fi
  exit 0
fi
if ! at_least "$latest" "$floor"; then
  warn "mcp-remote $current: the registry named $latest, older than the floor $floor -- ignored"
  exit 0
fi
if [ "$latest" = "$current" ]; then
  # A cache that was missing or unusable is written even without a move, so
  # the readers and this script agree on one file.
  [ "$seen" = "$latest" ] || { printf '%s\n' "$latest" >"$CACHE.new" && mv -f "$CACHE.new" "$CACHE"; }
  say "mcp-remote $current already current"
  exit 0
fi

printf '%s\n' "$latest" >"$CACHE.new" && mv -f "$CACHE.new" "$CACHE" \
  || { warn "mcp-remote $current: could not write $CACHE"; exit 0; }
if bash "$GENERATOR" ${host:+"$host"} >"$CACHE_DIR/mcp-remote-latest.log" 2>&1; then
  say "mcp-remote $current -> $latest; the MCP configs were regenerated (a first start may ask for a browser consent; \`pending\` names it)"
else
  warn "mcp-remote $current -> $latest recorded, but regenerating the MCP configs failed (log: $CACHE_DIR/mcp-remote-latest.log); mcp-refresh retries"
fi
exit 0
