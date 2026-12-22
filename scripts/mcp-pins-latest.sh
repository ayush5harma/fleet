#!/usr/bin/env bash
# Moves the version of every npx/uvx-started MCP package the generated configs
# name to its registry's newest release (round-3 security review H5; the same
# rule as mcp-remote-latest.sh, for the packages in mcp-package-floors.json).
#
#   mcp-pins-latest.sh [hostname]     (without one the generator resolves it)
#
# Called from tools-update.sh, so on every plain switch. For each package it
# asks its registry once, bounded, for the newest version (`npm view <pkg>
# version`, or PyPI's JSON API), writes it to
# ~/.cache/system-config/mcp-pin-<package> (scripts/lib/mcp-pins.sh) and, when
# that changed what any config would name, runs the generator once for this
# host. The reader takes the recorded version only when it is a plain x.y.z at
# or above the package's floor, so an answer that is garbled, a pre-release or
# older than the floor changes nothing.
#
# Why a record and not `<package>@latest` in the configs: with a tag the
# registry is asked at EVERY server start, so a malicious publish runs as the
# user at the next session with no switch involved, a start without the
# network fails, and a release in the middle of the day changes a server under
# running clients. Resolved here the version moves only when a switch runs, and
# the generated files name an exact version. The owner's rule is still that
# everything installed here follows its latest: this does follow it, once per
# switch, and leaves a record of what it moved to.
#
# Never fatal, exit 0 always: no npm or curl, no answer or a rejected one keeps
# the current version and says so in one line.
#
# Seams for test/mcp/mcp-pins.sh (HOME is the other): MP_NPM, MP_CURL,
# MP_GENERATOR, MP_FLOORS, MP_TIMEOUT (15 s).

set -uo pipefail

host="${1:-}"

_SCRIPTDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
# shellcheck disable=SC1091
. "$_SCRIPTDIR/lib/proc.sh"
# shellcheck disable=SC1091
. "$_SCRIPTDIR/lib/mcp-pins.sh"

GENERATOR="${MP_GENERATOR:-$HOME/.local/bin/generate-mcp-config}"
[ -r "$GENERATOR" ] || GENERATOR="$_SCRIPTDIR/generate-mcp-config.sh"
FLOORS="${MP_FLOORS:-$_SCRIPTDIR/../mcp-package-floors.json}"
NPM="${MP_NPM:-npm}"
CURL="${MP_CURL:-curl}"
TIMEOUT="${MP_TIMEOUT:-15}"
CACHE_DIR="$HOME/.cache/system-config"

say() { printf '  %s\n' "$*"; }
# A package left where it was: WARNING is what puts the line in nix-switch's
# summary (2026-12-22).
warn() { say "WARNING: $*"; }

[ -r "$FLOORS" ] || { warn "mcp pins: no $FLOORS -- left alone"; exit 0; }
rows="$(jq -r '.packages | to_entries[] | [.key, .value.registry, .value.floor] | @tsv' "$FLOORS" 2>/dev/null)"
[ -n "$rows" ] || { warn "mcp pins: $FLOORS lists no package -- left alone"; exit 0; }
mkdir -p "$CACHE_DIR" || { warn "mcp pins: cannot create $CACHE_DIR"; exit 0; }

# newest <package> <registry>: prints a plain x.y.z, or nothing.
newest() {
  local pkg="$1" reg="$2" tmp="$CACHE_DIR/mcp-pin.tmp.$$"
  # A name goes into a URL path and an argv: the characters npm and PyPI names
  # use, nothing a shell or URL would read as more.
  printf '%s' "$pkg" | grep -Eq '^[A-Za-z0-9@._/-]+$' || return 0
  case "$reg" in
    npm)
      command -v "$NPM" >/dev/null 2>&1 || return 0
      if bounded_capture "$TIMEOUT" 0.2 "$tmp" "$NPM" view "$pkg" version; then
        grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' "$tmp" 2>/dev/null | head -n 1
      fi ;;
    pypi)
      command -v "$CURL" >/dev/null 2>&1 || return 0
      if bounded_capture "$TIMEOUT" 0.2 "$tmp" "$CURL" -fsS --max-time "$TIMEOUT" "https://pypi.org/pypi/$pkg/json"; then
        jq -r '.info.version // empty' "$tmp" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1
      fi ;;
  esac
  rm -f "$tmp"
}

moved=0 unasked=""
while IFS=$'\t' read -r pkg reg floor; do
  mcp_pin_is_version "$floor" || { warn "$pkg: the floor '$floor' is not x.y.z -- skipped"; continue; }
  file="$(mcp_pin_cache_file "$pkg")"
  seen="$(head -n 1 "$file" 2>/dev/null || true)"
  current="$(mcp_pin_exact "$pkg" "$floor")"
  latest="$(newest "$pkg" "$reg")"
  rm -f "$CACHE_DIR/mcp-pin.tmp.$$"
  if [ -z "$latest" ]; then
    say "$pkg $current: the $reg registry gave no usable version, so it stays"
    unasked="${unasked:+$unasked, }$pkg"
    continue
  fi
  if ! mcp_pin_at_least "$latest" "$floor"; then
    warn "$pkg $current: the $reg registry named $latest, older than the floor $floor -- ignored"
    continue
  fi
  if [ "$latest" = "$current" ]; then
    # A record that was missing or unusable is written even without a move, so
    # the reader and this script agree on one file.
    [ "$seen" = "$latest" ] || { printf '%s\n' "$latest" >"$file.new" && mv -f "$file.new" "$file"; }
    say "$pkg $current already current"
    continue
  fi
  if printf '%s\n' "$latest" >"$file.new" && mv -f "$file.new" "$file"; then
    say "$pkg $current -> $latest"
    moved=1
  else
    warn "$pkg $current: could not write $file"
  fi
done <<<"$rows"

# One line for all of them, and under tools-update a name in its one line.
if [ -n "$unasked" ]; then
  if [ -n "${TU_BEHIND_FILE:-}" ]; then
    # The one line may leave this name out to fit the summary, so the log says it.
    echo "  mcp pins: no usable version for $unasked, so they stay"
    echo "mcp pins" >>"$TU_BEHIND_FILE"
  else
    warn "mcp pins: no usable version for $unasked, so they stay"
  fi
fi

if [ "$moved" = 1 ]; then
  if bash "$GENERATOR" ${host:+"$host"} >"$CACHE_DIR/mcp-pins-latest.log" 2>&1; then
    say "the MCP configs were regenerated for the moved package(s)"
  else
    warn "mcp pins: moves recorded, but regenerating the MCP configs failed (log: $CACHE_DIR/mcp-pins-latest.log); mcp-refresh retries"
  fi
fi
exit 0
