#!/usr/bin/env bash
# `claude-tcc prune` and the `pending` item it belongs to, against a FIXTURE
# TCC database.
#
# The real system database is read-only to everyone and its rows are this
# Mac's actual privacy state, so `CLAUDE_TCC_DB` points at a scratch sqlite
# file shaped like it (the columns these commands read are `service`,
# `client` and `auth_value`). Nothing here runs tccutil, opens a pane (`CLAUDE_TCC_NO_OPEN`)
# or touches the real database -- and the suite asserts the fixture is
# byte-identical afterwards, because "prune changes nothing" is the claim.
#
#   bash test/claude-tcc/prune-and-pending.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TCC="$W/scripts/claude-tcc.sh"
PS="$W/scripts/pending-setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }

export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
mkdir -p "$T/root/versions" "$T/home"
export HOME="$T/home"
# shellcheck source=guard.sh
. "$(dirname "${BASH_SOURCE[0]}")/guard.sh"
guard_claude_root "$T/root" "$HOME/.local/share/claude"
# One path-keyed client that still exists and one that does not: the two
# states the whole reporting split is about. Both paths have to MATCH the
# query `status` runs (`%/.local/share/claude/versions/%` or `/nix/store/%`),
# so the fixture spells the first shape under $T -- a /nix/store path cannot
# be created in a scratch directory, and pointing at a real one would make
# the suite depend on this Mac's store.
VERS="$T/home/.local/share/claude/versions"
mkdir -p "$VERS"
DEAD="$VERS/2.1.261"                      # never created: the row is litter
LIVE="$VERS/9.9.9"                        # exists, but DENIED: it grants nothing
ALLOWED="$VERS/9.9.8"                     # exists and allowed: works until the next update
printf '#!/bin/sh\n' > "$LIVE"; chmod 755 "$LIVE"
printf '#!/bin/sh\n' > "$ALLOWED"; chmod 755 "$ALLOWED"

DB="$T/TCC.db"
/usr/bin/sqlite3 "$DB" <<SQL
CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER);
INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','com.anthropic.claude-code',0,2);
INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','com.apple.Terminal',0,2);
INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','$DEAD',1,0);
INSERT INTO access VALUES ('kTCCServiceAccessibility','$DEAD',1,2);
INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','$LIVE',1,0);
INSERT INTO access VALUES ('kTCCServiceAccessibility','$ALLOWED',1,0);
INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','$ALLOWED',1,2);
SQL
before="$(/usr/bin/shasum -a 256 "$DB" | cut -d' ' -f1)"

tcc() { env CLAUDE_TCC_ROOT="$T/root" CLAUDE_TCC_DB="$DB" CLAUDE_TCC_NO_OPEN=1 bash "$TCC" "$@"; }

echo "================ status tells a DEAD row from a merely doomed one ================"
por="$(tcc status --porcelain)"
printf '%s\n' "$por" | sed 's/^/  /'
# awk on the tab-separated columns, not a regex over the line: the porcelain
# pads every row to five fields, so an anchored `$` would never match.
count() { printf '%s\n' "$por" | /usr/bin/awk -F'\t' -v s="$1" -v c="$2" '$1==s && $2==c' | wc -l | tr -d ' '; }
is "the gone binary is one 'dead' row"  "$(count dead "$DEAD")"   "1"
is "the present one is 'stale'"         "$(count stale "$LIVE")"  "1"
# auth_value travels in the third column (2026-10-07): the most permissive of
# the client's rows, because the pane lists an app once and one allowed
# service is enough for the row to be doing something.
auth() { printf '%s\n' "$por" | /usr/bin/awk -F'\t' -v s="$1" -v c="$2" '$1==s && $2==c { print $3 }'; }
is "a denied stale row carries 0"       "$(auth stale "$LIVE")"    "0"
is "an allowed one carries 2, whichever of its services allows" "$(auth stale "$ALLOWED")" "2"
has "the human form says a denied row grants nothing" "$(tcc status)" "$LIVE (denied: grants nothing)"
# The same client under two services is ONE row: the pane lists an app once,
# and a count of services would overstate what a human has to click.
is "a client appearing twice is reported once" "$(printf '%s\n' "$por" | grep -c "$DEAD")" "1"
hasnt "the '(gone)' marker is gone from the porcelain label" "$por" "(gone)"
has  "the human form still marks it"    "$(tcc status)" "$DEAD (gone)"

echo
echo "================ prune reports, explains, and CHANGES NOTHING ================"
out="$(tcc prune)"
printf '%s\n' "$out" | sed 's/^/  /'
has "it counts both kinds"            "$out" "(1 gone, 2 present)"
has "it names the gone row"           "$out" "gone     $DEAD"
has "it names the present row"        "$out" "present  $LIVE"
has "it quotes the measured tccutil failure" "$out" "OSStatus error -10814"
has "it says SIP blocks the database"        "$out" "SIP blocks writing TCC.db"
has "it prints the exact click"              "$out" "Privacy & Security > Full Disk Access"
has "and the button"                         "$out" "the '-' button"
is  "it exits 0"                             "$(tcc prune >/dev/null 2>&1; echo $?)" "0"
is  "the fixture database is untouched" "$(/usr/bin/shasum -a 256 "$DB" | cut -d' ' -f1)" "$before"

echo
echo "================ nothing to prune says so, and still exits 0 ================"
EMPTY="$T/empty.db"
/usr/bin/sqlite3 "$EMPTY" "CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER);
INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','com.anthropic.claude-code',0,2);"
out="$(env CLAUDE_TCC_ROOT="$T/root" CLAUDE_TCC_DB="$EMPTY" CLAUDE_TCC_NO_OPEN=1 bash "$TCC" prune)"
has "a clean database says nothing to prune" "$out" "nothing to prune"

echo
echo "================ pending names the dead rows, and only then ================"
# pending reads `claude-tcc status --porcelain` through a bounded capture, so
# a stub on PATH is all it takes to drive the block. The stub is what the
# real command printed above, so the two cannot drift apart silently.
mkdir -p "$T/stub"
mkstub() {   # mkstub <porcelain body> [<fallback line>]
  { printf '#!/bin/sh\nif [ "$1" = fallback ]; then cat <<'"'"'EOF'"'"'\n%s\nEOF\n' "${2:-}"
    printf 'exit 0; fi\n[ "$1" = status ] || exit 0\ncat <<'"'"'EOF'"'"'\n%s\nEOF\n' "$1"; } > "$T/stub/claude-tcc"
  chmod 755 "$T/stub/claude-tcc"
}
pend() { PATH="$T/stub:$PATH" HOME="$T/home" bash "$PS" 2>&1; }

mkstub "$(printf 'stale\t%s\t2\t\t\nunverifiable\tsomething\t\t\t' "$ALLOWED")"
out="$(pend)"
is "no dead row, no item"      "$(printf '%s\n' "$out" | grep -c 'dead privacy row')" "0"
has "an allowed doomed row is still reported" "$out" "keyed to a path the next update replaces"

# A DENIED stale row grants nothing, so the update that retires it costs
# nothing either: on the work Mac (2026-10-07) both stale rows, a store bash
# (Accessibility 0) and a store node (Full Disk Access 0), were denied, and
# the item could only nag.
mkstub "$(printf 'stale\t%s\t0\t\t\nunverifiable\tsomething\t\t\t' "$LIVE")"
out="$(pend)"
is "a denied stale row alone says nothing" \
   "$(printf '%s\n' "$out" | grep -c 'keyed to a path the next update replaces')" "0"
mkstub "$(printf 'stale\t%s\t0\t\t\nstale\t%s\t2\t\t' "$LIVE" "$ALLOWED")"
out="$(pend)"
has   "beside an allowed one, only the allowed one is named" "$out" "button): 9.9.8"
hasnt "... and the denied one is not" "$out" "9.9.9"

mkstub "$(printf 'dead\t%s\t2\t\t\nstale\t%s\t0\t\t' "$DEAD" "$LIVE")"
out="$(pend)"
printf '%s\n' "$out" | grep -i 'privacy row' | sed 's/^/  /'
is  "one dead row is counted once"  "$(printf '%s\n' "$out" | grep -c '1 dead privacy row')" "1"
has "and the action is prune"       "$out" "claude-tcc prune"

mkstub "$(printf 'dead\t%s\t\t\t\ndead\t%s\t\t\t' "$DEAD" "$VERS/2.1.273")"
out="$(pend)"
is  "two dead rows are counted"     "$(printf '%s\n' "$out" | grep -c '2 dead privacy row')" "1"

# A dead /nix/store row is real litter but it is NOT a step a human can
# finish: every nixpkgs bump retires another MCP child and mints one more, so
# counting it would give `pending` a permanent item this flake itself keeps
# feeding (PR review). `claude-tcc prune` still lists them.
mkstub "$(printf 'dead\t/nix/store/9gone-nodejs-slim-24.19.0/bin/node\t\t\t')"
out="$(pend)"
is  "a dead store-path row alone says nothing" \
    "$(printf '%s\n' "$out" | grep -c 'dead privacy row')" "0"
mkstub "$(printf 'dead\t%s\t\t\t\ndead\t/nix/store/9gone-nodejs-slim-24.19.0/bin/node\t\t\t' "$DEAD")"
out="$(pend)"
is  "and it is not counted beside a version row" \
    "$(printf '%s\n' "$out" | grep -c '1 dead privacy row')" "1"

# `pending` must be silent on a healthy Mac and must always exit 0, whatever
# the rest of this machine's state says.
mkstub "$(printf 'unverifiable\tsomething\t\t\t')"
out="$(pend)"
is  "a clean report says nothing about privacy rows" \
    "$(printf '%s\n' "$out" | grep -c -i 'privacy row')" "0"
PATH="$T/stub:$PATH" HOME="$T/home" bash "$PS" >/dev/null 2>&1
is  "pending still exits 0"         "$?" "0"

# Launches that fall back say so only on a stderr the launchers drop.
out="$(pend)"
is  "launches that work raise no item" \
    "$(printf '%s\n' "$out" | grep -c 'its own bundle')" "0"
mkstub "$(printf 'unverifiable\tsomething\t\t\t')" "$(printf '9.9.9\t2026-01-02 03:04\tcodesign gave no answer')"
out="$(pend)"
has "a fallback names the version"  "$out" "Claude Code 9.9.9 does not run from its own bundle"
has "...since when"                 "$out" "since 2026-01-02 03:04"
has "...why"                        "$out" "codesign gave no answer"
has "...and how to look or give up" "$out" "rm ~/.config/system-config/claude-bundles"

# The same through the real `claude-tcc fallback`: a note left in the bundles
# directory is news only while the owner has opted in.
mkdir -p "$T/off/root/versions" "$T/off/root/bundles" "$T/off/config/system-config" "$T/off/bin"
printf '#!/bin/sh\nexit 0\n' > "$T/off/root/versions/9.9.9"; chmod 755 "$T/off/root/versions/9.9.9"
ln -sf "$T/off/root/versions/9.9.9" "$T/off/bin/claude"
printf 'codesign gave no answer\n' > "$T/off/root/bundles/9.9.9.fallback"
printf '#!/bin/sh\n[ "$1" = fallback ] || exit 0\nexec env PATH="%s:/usr/bin:/bin" CLAUDE_TCC_ROOT="%s" XDG_CONFIG_HOME="%s" bash "%s" fallback\n' \
  "$T/off/bin" "$T/off/root" "$T/off/config" "$TCC" > "$T/stub/claude-tcc"
chmod 755 "$T/stub/claude-tcc"
bundle_items() { pend | grep -c 'its own bundle'; }
is "not opted in: pending is quiet"  "$(bundle_items)" "0"
: > "$T/off/config/system-config/claude-bundles"
is "opted in: the item"              "$(bundle_items)" "1"
: > "$T/off/config/system-config/no-claude-bundles"
is "opted out again: quiet"          "$(bundle_items)" "0"

echo
echo "================ Sending keystrokes is prompt-only; pending names the real client ================"
# Nothing in this flake posts events: the grant is raised by Claude Code's own
# computer use, and `claude-tcc grant` cannot pre-add it, so an item for a row
# that was never asked could never be cleared by its own remedy (2026-10-07).
GRANTS="$T/grants.db"
/usr/bin/sqlite3 "$GRANTS" <<SQL
CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER);
INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','com.anthropic.claude-code',0,2);
INSERT INTO access VALUES ('kTCCServiceAccessibility','com.anthropic.claude-code',0,2);
INSERT INTO access VALUES ('kTCCServiceScreenCapture','com.anthropic.claude-code',0,2);
INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','com.apple.Terminal',0,2);
INSERT INTO access VALUES ('kTCCServiceAccessibility','com.apple.Terminal',0,2);
INSERT INTO access VALUES ('kTCCServiceScreenCapture','com.apple.Terminal',0,2);
INSERT INTO access VALUES ('kTCCServicePostEvent','com.apple.Terminal',0,0);
SQL
por="$(env CLAUDE_TCC_ROOT="$T/root" CLAUDE_TCC_DB="$GRANTS" CLAUDE_TCC_NO_OPEN=1 bash "$TCC" status --porcelain)"
row() { printf '%s\n' "$por" | /usr/bin/awk -F'\t' -v l="$1" -v w="$2" '$2==l && $3==w { print $1 }'; }
is "never asked for the headless bundle: 'unasked', not 'missing'" \
   "$(row 'Sending keystrokes and clicks' 'Claude Code')" "unasked"
is "denied for Terminal: still 'denied'" \
   "$(row 'Sending keystrokes and clicks' 'Terminal')" "denied"
has "the human status still lists the unasked one" \
    "$(env CLAUDE_TCC_ROOT="$T/root" CLAUDE_TCC_DB="$GRANTS" bash "$TCC" status)" \
    "never asked Sending keystrokes and clicks — Claude Code (prompt-only"

P_UNASKED="$(printf 'unasked\tSending keystrokes and clicks\tClaude Code\tPrivacy_Accessibility\tpane')"
P_DENIED_G="$(printf 'denied\tSending keystrokes and clicks\tTerminal\tPrivacy_Accessibility\tpane')"
P_SR_G="$(printf 'missing\tScreen & System Audio Recording\tTerminal\tPrivacy_ScreenCapture\tpane')"
P_SR_H="$(printf 'missing\tScreen & System Audio Recording\tClaude Code\tPrivacy_ScreenCapture\tpane')"
mkstub "$P_UNASKED"
out="$(pend)"
is  "an unasked Sending keystrokes row makes no item" \
    "$(printf '%s\n' "$out" | grep -c 'lacks a privacy grant')" "0"
mkstub "$P_DENIED_G"
out="$(pend)"
has   "a denied one does, naming the client it belongs to" "$out" "Terminal lacks a privacy grant: Sending keystrokes and clicks (denied"
hasnt "... and not the headless identity" "$out" "headless identity"
mkstub "$(printf '%s\n%s' "$P_SR_G" "$P_SR_H")"
out="$(pend)"
has "two clients missing grants are both named" "$out" "Terminal and Claude Code lack a privacy grant"
# Where sessions inside tmux start in an identity app, claude-tcc's rows name
# the app (test/claude-tcc/disclaim.sh), and so does the item.
mkstub "$(printf 'missing\tFull Disk Access\tClaude Sessions\tPrivacy_AllFiles\tpane\ngranted\tAccessibility\tClaude Code\tPrivacy_Accessibility\tpane')"
out="$(pend)"
has   "the app a session starts in is the one named" "$out" "Claude Sessions lacks a privacy grant: Full Disk Access (missing for Claude Sessions)"
hasnt "... and Anthropic's entry is not asked for" "$out" "Claude Code lack"

out="$(env CLAUDE_TCC_ROOT="$T/root" CLAUDE_TCC_DB="$GRANTS" CLAUDE_TCC_NO_OPEN=1 bash "$TCC" grant </dev/null)"
has "grant says Sending keystrokes is prompt-only too" "$out" "Screen & System Audio Recording and Sending keystrokes and clicks — PROMPT ONLY"
has "... raised by the first computer-use run" "$out" "first computer-use run"

echo
echo "================ auth: one (service, client) for the callers that need it ================"
# bootstrap --status reads a grant claude-tcc does not own
# (AgenticScreens) through this, rather than a fourth copy of the query.
/usr/bin/sqlite3 "$GRANTS" "INSERT INTO access VALUES ('kTCCServiceListenEvent','com.example.probe',0,2);"
auth1() {   # auth1 <service> <client> -> "<printed>:<exit>"
  local v rc
  v="$(env CLAUDE_TCC_DB="${DBX:-$GRANTS}" bash "$TCC" auth "$@" 2>/dev/null)"; rc=$?
  printf '%s:%s' "$v" "$rc"
}
is "an allowed row prints 2"            "$(auth1 kTCCServiceListenEvent com.example.probe)" "2:0"
is "a denied row prints 0"              "$(auth1 kTCCServicePostEvent com.apple.Terminal)" "0:0"
is "no row prints nothing, exit 0"      "$(auth1 kTCCServiceAccessibility com.example.probe)" ":0"
printf 'not a database\n' > "$T/garbage.db"
is "an unreadable database exits 1 (unknown, never 'never asked')" \
   "$(DBX="$T/garbage.db" auth1 kTCCServiceAccessibility com.example.probe)" ":1"
is "a client outside [A-Za-z0-9._-] is refused (exit 2)" \
   "$(auth1 kTCCServiceAccessibility "x' OR '1'='1")" ":2"
is "so is something that is not a TCC service" "$(auth1 Accessibility com.example.probe)" ":2"
is "the fixture is unchanged by all of it" "$(/usr/bin/sqlite3 "$GRANTS" 'SELECT count(*) FROM access;')" "8"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
