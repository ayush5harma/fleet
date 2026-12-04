#!/usr/bin/env bash
# Launcher for the third-party Google Photos MCP server (benjamin-di/
# google-photos-mcp, MIT), the entry `google-photos` in mcp-registry.json.
#
#   mcp-google-photos-launcher --transport stdio
#
# The server was accepted by a security review only under conditions, and this
# script is where the ones that live at start time are enforced rather than
# hoped for:
#
#   - stdio only. Any other argument is refused, and the server is started with
#     an allow-listed environment (env -i plus six names), so no ambient
#     PHOTOS_PUBLIC_URL, PHOTOS_LOGIN_*, PHOTOS_CONNECTIONS_* or MCP_BEARER_TOKEN
#     can switch on the HTTP, sign-in-link or bearer paths.
#   - the Google account is not in the repo. It is read from a one-line file the
#     owner creates, and the launch stops with a message when it is missing,
#     empty, malformed, a link, or readable by anyone else. The address is never
#     printed.
#   - the session snapshot and the state live under ~/.local/state, mode 0700,
#     and are refused when they resolve into Google Drive or iCloud: a cookie
#     jar in a synced folder is a copy of a Google login in someone else's
#     storage. A symlink anywhere in the path is followed before the test.
#   - at most 20 write operations a day (PHOTOS_DAILY_WRITE_BUDGET, the review's
#     number; the server's own default is 500). A larger value in the
#     environment is refused rather than clamped, so the mistake is visible.
#
# Files (all under the real home; the account file is the owner's to create):
#   ~/.config/system-config/google-photos-mcp/account      the Google address, one line, 0600
#   ~/.local/state/google-photos-mcp/session/cookies.txt   Netscape cookie export, 0600
#   ~/.local/state/google-photos-mcp/session/meta.json     the snapshot's commit point
#   ~/.local/share/google-photos-mcp/current/.venv/bin/google-photos-mcp
#                                                          installed by scripts/google-photos-mcp-install.sh
#
# A server that merely spawns shows as "Connected" in every client with a dead
# session behind it (the Grafana launcher's lesson), so a missing snapshot ends
# the launch here with one line on stderr and status 1.

set -uo pipefail

die() { printf 'mcp-google-photos-launcher: %s\n' "$1" >&2; exit 1; }

[ "$#" -eq 2 ] && [ "$1" = "--transport" ] && [ "$2" = "stdio" ] \
  || { printf 'usage: mcp-google-photos-launcher --transport stdio (stdio is the only transport allowed)\n' >&2; exit 2; }

[ -n "${HOME:-}" ] || die "HOME is not set"

ACCOUNT_FILE="$HOME/.config/system-config/google-photos-mcp/account"
STATE_ROOT="$HOME/.local/state/google-photos-mcp"
BIN="$HOME/.local/share/google-photos-mcp/current/.venv/bin/google-photos-mcp"

# /usr/bin/stat by absolute path: a Nix coreutils stat earlier on PATH reads -f
# as "filesystem status" (.claude/rules/claude-code.md, activation PATH).
mode_of() { /usr/bin/stat -f '%Lp' "$1" 2>/dev/null; }

# The physical path of one that may not exist yet: the nearest existing
# ancestor is resolved with cd -P (every symlink followed) and the missing tail
# appended, so the cloud test below runs BEFORE anything is created there.
real_path() {
  local p="$1" tail="" base
  while [ ! -e "$p" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
    base="${p##*/}"; tail="/$base$tail"; p="${p%/*}"; [ -n "$p" ] || p="/"
  done
  printf '%s%s' "$(cd -P "$p" 2>/dev/null && pwd -P)" "$tail"
}

in_cloud() {
  case "$1" in
    */CloudStorage/*|*/CloudStorage|*"/Mobile Documents/"*|*"/Mobile Documents"|*"/My Drive/"*|*"/My Drive") return 0 ;;
  esac
  return 1
}

# ── the account ──────────────────────────────────────────────────────────────
[ -L "$ACCOUNT_FILE" ] && die "$ACCOUNT_FILE is a symbolic link; it must be a plain file"
[ -f "$ACCOUNT_FILE" ] || die "no account file. Write the one Google address this server may serve into $ACCOUNT_FILE (one line, then chmod 600 it); the server stays off until then"
case "$(mode_of "$ACCOUNT_FILE")" in
  600|400) ;;
  *) die "$ACCOUNT_FILE must not be readable by anyone else (chmod 600 it)" ;;
esac
EMAIL=""
IFS= read -r EMAIL < "$ACCOUNT_FILE" || true
EMAIL="${EMAIL//[[:space:]]/}"
[ -n "$EMAIL" ] || die "$ACCOUNT_FILE is empty; write the Google address on its first line"
case "$EMAIL" in
  *@*@*|@*|*@) die "the first line of $ACCOUNT_FILE is not an email address" ;;
  *@*) ;;
  *) die "the first line of $ACCOUNT_FILE is not an email address" ;;
esac

# ── local, private session and state ─────────────────────────────────────────
for dir in "$STATE_ROOT" "$STATE_ROOT/session" "$STATE_ROOT/state"; do
  real="$(real_path "$dir")"
  in_cloud "$real" && die "$dir resolves into a synced cloud folder; the session and state must stay on this Mac"
  mkdir -p "$dir" || die "cannot create $dir"
  chmod 700 "$dir" || die "cannot set $dir to mode 700"
  real="$(cd -P "$dir" 2>/dev/null && pwd -P)"
  in_cloud "$real" && die "$dir resolves into a synced cloud folder; the session and state must stay on this Mac"
  [ "$(mode_of "$dir")" = "700" ] || die "$dir is not mode 700"
done
SESSION="$STATE_ROOT/session"
STATE="$STATE_ROOT/state"

# The directory checks above do not cover the files: a symlinked cookies.txt or
# meta.json could point into a synced folder (or at someone else's file) and
# still pass -f and the mode test, which both follow the link.
for f in cookies.txt meta.json; do
  [ ! -L "$SESSION/$f" ] || die "$SESSION/$f is a symlink; the session snapshot must be real files kept on this Mac"
done

[ -f "$SESSION/cookies.txt" ] && [ -f "$SESSION/meta.json" ] \
  || die "no session snapshot in $SESSION. Export the cookies of a dedicated browser profile signed in to that one account as cookies.txt (Netscape format) and write meta.json beside it; the server stays off until then"
case "$(mode_of "$SESSION/cookies.txt")" in
  600|400) ;;
  *) die "$SESSION/cookies.txt holds a Google login and must not be readable by anyone else (chmod 600 it)" ;;
esac

[ -x "$BIN" ] || die "the server is not installed ($BIN missing); tools-update installs it on this Mac"

# ── the write budget ─────────────────────────────────────────────────────────
BUDGET="${PHOTOS_DAILY_WRITE_BUDGET:-20}"
case "$BUDGET" in
  ''|*[!0-9]*) die "PHOTOS_DAILY_WRITE_BUDGET must be a whole number" ;;
esac
[ "$BUDGET" -le 20 ] || die "PHOTOS_DAILY_WRITE_BUDGET is $BUDGET; the review allows at most 20 writes a day"

# env -i: only these names reach the server. The HTTP, sign-in-link and bearer
# settings the review ruled out are absent because nothing carries them in, not
# because something unset them.
exec env -i \
  HOME="$HOME" \
  PATH="/usr/bin:/bin" \
  LANG="${LANG:-en_US.UTF-8}" \
  TMPDIR="${TMPDIR:-/tmp}" \
  GOOGLE_PHOTOS_EXPECTED_EMAIL="$EMAIL" \
  PHOTOS_SESSION_DIR="$SESSION" \
  PHOTOS_STATE_DIR="$STATE" \
  PHOTOS_DAILY_WRITE_BUDGET="$BUDGET" \
  "$BIN" --transport stdio
