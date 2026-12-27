#!/usr/bin/env bash
# Keep the fleet's Chrome user-agent string CURRENT.
#
# WHY THIS EXISTS. flake.nix pins a Chrome major in `safariUserAgent`. Chrome
# ships a new major roughly every 4 weeks, so a pin drifts one release further
# behind every month and fails SILENTLY until a site decides the browser is too
# old and serves "this browser version is no longer supported" (observed
# 2026-08-31 at Chrome/144 against a stable of 153 — nine releases behind).
# A pin that only breaks in someone else's UI is exactly the thing to automate.
#
# WHO CONSUMES THE CACHE. This job only resolves the current stable major and
# writes ~/.cache/system-config/chrome-ua; the consumers pick it up from the
# contexts that can actually apply it, on the next nix-switch:
#   - build-app.sh (the claude-for-safari input) bakes it into the
#     extension's generated ua-chrome.js —
#     the per-site Chrome spoof for the ua-chrome-sites.js hosts, which since
#     the 2026-09-01 inversion is the NORMAL spoof path (Safari's own UA stays
#     honest and CustomUserAgent unset). tools-update runs it 24h-gated.
#   - safari-defaults.sh prefers this cache over the flake pin IF a host opts
#     back into a global spoof (safari.userAgent non-null). That write needs
#     Full Disk Access, which activation has and this launchd agent does not.
# DELIBERATELY NO DIRECT WRITE TO SAFARI'S PREFS: the pre-inversion version of
# this script also applied the UA to CustomUserAgent when it could. Now that
# the default state is "no override", a weekly job re-asserting one would
# silently undo the cleared default — two writers, one key.
#
# The flake pin stays the FLOOR: it is what a machine gets with no network, and
# a resolved major is only accepted when it is >= the pin. A hostile or garbled
# answer therefore cannot downgrade the UA, and the repo stays the source of
# truth for "at least this".

set -uo pipefail

case "${1:-}" in
  ""|--force) ;;
  -h|--help) echo "Usage: chrome-ua-update [--force]    look up the current Chrome version for the Safari user agent, at most once in 20 hours unless --force"; exit 0 ;;
  *) echo "chrome-ua-update: unknown argument: $1 (try --help)" >&2; exit 2 ;;
esac

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
unset _LIBDIR

# launchd hands an agent a minimal PATH; name the tools' real homes so curl,
# defaults and pgrep resolve the same way they do in a shell.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/run/current-system/sw/bin:$HOME/.local/bin:$PATH"

CACHE_DIR="$HOME/.cache/system-config"
CACHE="$CACHE_DIR/chrome-ua"          # full UA string, applied by safari-defaults.sh
STAMP="$CACHE_DIR/chrome-ua.stamp"    # last successful resolve (epoch)
LOG="$CACHE_DIR/chrome-ua-update.log"
API="https://versionhistory.googleapis.com/v1/chrome/platforms/mac/channels/stable/versions"
# Refuse to run more than once a day even if the agent is kicked repeatedly.
MIN_INTERVAL="${MIN_INTERVAL:-72000}"

mkdir -p "$CACHE_DIR"
log_init "$LOG"
log() { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }

FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

# The floor: whatever the flake pinned, passed in by the caller. Without it we
# still work, but we lose the "never downgrade" guarantee, so say so.
FLOOR_UA="${SAFARI_USER_AGENT:-}"
floor_major=0
if [ -n "$FLOOR_UA" ]; then
  floor_major="$(printf '%s' "$FLOOR_UA" | sed -nE 's/.*Chrome\/([0-9]+)\..*/\1/p')"
  [ -n "$floor_major" ] || floor_major=0
fi

if [ "$FORCE" -eq 0 ] && [ -f "$STAMP" ]; then
  last="$(cat "$STAMP" 2>/dev/null || echo 0)"
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  age=$(( $(date +%s) - last ))
  if [ "$age" -lt "$MIN_INTERVAL" ]; then
    log "checked ${age}s ago (< ${MIN_INTERVAL}s) — skipping"
    exit 0
  fi
fi

# ── Resolve the current stable major ────────────────────────────────────────
# Bounded so a hung endpoint can never wedge a scheduled job.
json="$(curl -fsS --max-time 20 "$API" 2>/dev/null)" || {
  log "could not reach the Chrome version API — keeping $( [ -s "$CACHE" ] && echo "cached UA" || echo "the flake pin" )"
  exit 0
}
# Take the highest major present rather than the first element: the API's order
# is not a contract, and "newest" is the only thing we actually mean.
major="$(printf '%s' "$json" \
  | sed -nE 's/.*"version"[[:space:]]*:[[:space:]]*"([0-9]+)\..*/\1/p' \
  | sort -n | tail -1)"

case "$major" in
  ''|*[!0-9]*) log "could not parse a version from the API response — leaving things alone"; exit 0 ;;
esac
# Sanity band. A parse that yields something absurd must not become the UA.
if [ "$major" -lt 100 ] || [ "$major" -gt 999 ]; then
  log "implausible major '$major' — ignoring"; exit 0
fi
if [ "$floor_major" -gt 0 ] && [ "$major" -lt "$floor_major" ]; then
  log "resolved Chrome $major is older than the flake pin $floor_major — ignoring (never downgrade)"
  exit 0
fi

# Chrome's reduced UA zeroes everything after the major, and reports a frozen
# "Mac OS X 10_15_7" regardless of the real macOS version — so only the major
# is ever substituted here. Rebuilding the whole string (rather than editing the
# pin) keeps this the single place the format is expressed.
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${major}.0.0.0 Safari/537.36"

prev="$(cat "$CACHE" 2>/dev/null || true)"
date +%s > "$STAMP"
if [ "$prev" = "$UA" ]; then
  log "Chrome $major — already current"
  exit 0
fi
printf '%s\n' "$UA" > "$CACHE"
log "Chrome $major is current; cached new UA (was: ${prev:-flake pin $floor_major})"
log "consumers pick it up at the next nix-switch (tools-update -> build-app.sh bakes the extension's ua-chrome.js)"
exit 0
