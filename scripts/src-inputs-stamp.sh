#!/usr/bin/env bash
# Did any side-project input move since the last successful tools-update?
#
# WHY THIS EXISTS. The apps built outside Nix (the Claude for Safari wrapper,
# Usage Meter, Stay Awake) are built by tools-update.sh, which BOTH callers
# gate behind a 24h stamp -- home-manager's `toolsUpdate` activation entry and
# nix-switch's "External tools" step. That gate is right for the CLI tools it
# was written for (Claude Code, gcloud, aws: upstream releases, worth
# checking daily at most). It is wrong for a flake input: `nix flake update
# claude-for-safari` followed by a switch would leave the OLD app installed for
# up to a day, and the Safari extension and its hub speak one protocol which
# changed at 981b5fa (`/pull` is POST-only) -- the agent's plist follows the
# new store path immediately (home-manager reloads it), so a half-updated pair
# is exactly what the 24h gate would produce: a new hub talking to an old
# extension, which fails as "bridge unreachable" with nothing naming the cause.
#
# So both gates ask this script first, and an input bump always rebuilds the
# apps in the same switch.
#
# The stamp is the SC_SRC_* set ITSELF, not a hash of it: it is three short
# lines, `show` can print exactly which input moved, and a hash would need a
# digest tool that home-manager's store-only activation PATH does not promise.
# Store paths are content-addressed, so the string changing IS the input
# moving -- no timestamps anywhere in this decision (every file in the store
# carries mtime 1; see scripts/lib/src.sh).
#
# Usage:
#   src-inputs-stamp changed   exit 0 when they differ (or no stamp yet), 1 when identical
#   src-inputs-stamp update    record the current set (tools-update.sh, on success only)
#   src-inputs-stamp show      print recorded vs current

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
unset _LIBDIR

sc_load_paths

STAMP="${SC_SRC_INPUTS_STAMP:-$HOME/.cache/system-config/src-inputs.stamp}"

# Every SC_SRC_* the generated paths.env defined, as sorted NAME=VALUE lines.
# Discovered rather than listed, so a sixth side project needs no edit here;
# `compgen -v` (not `env`) because paths.env assigns without exporting.
#
# Two names in that namespace are this mechanism's OWN controls, not inputs,
# and are excluded. Measured while exercising this in a scratch HOME: setting
# them put the scratch paths into the stamp, so a stamp written under a test
# (or by an operator who moved the cache) could never match the one a real
# switch writes -- a permanent "changed", i.e. a rebuild on every switch.
current_set() {
  local n
  for n in $(compgen -v | grep '^SC_SRC_' | LC_ALL=C sort); do
    case "$n" in
      # This mechanism's own controls...
      SC_SRC_CACHE|SC_SRC_INPUTS_STAMP) continue ;;
      # ...and sc_src_workdir's result globals, which a caller that sourced
      # lib/src.sh before calling this has in scope. They name a working copy,
      # not an input, so letting them in would make the stamp depend on which
      # side project happened to be processed last.
      SC_SRC_DIR|SC_SRC_FRESH|SC_SRC_LAST_ORIGIN) continue ;;
    esac
    printf '%s=%s\n' "$n" "${!n}"
  done
}

case "${1:-}" in
  changed)
    # No stamp at all is "changed": a fresh Mac, or the first switch after this
    # mechanism landed, must build the apps rather than assume they are current.
    [ -f "$STAMP" ] || exit 0
    [ "$(current_set)" != "$(cat "$STAMP" 2>/dev/null)" ]
    ;;
  update)
    mkdir -p "$(dirname "$STAMP")" || exit 1
    current_set >"$STAMP"
    ;;
  show)
    echo "stamp: $STAMP"
    echo "--- recorded"
    cat "$STAMP" 2>/dev/null || echo "(none)"
    echo "--- current"
    current_set
    ;;
  *)
    echo "usage: $(basename "$0") changed|update|show" >&2
    exit 64
    ;;
esac
