#!/usr/bin/env bash
# The Privacy & Security section name a hint prints for the Accessibility
# grant, per macOS version (scripts/lib/privacy-pane.sh). SC_MACOS_VERSION is
# the seam, so both sides of each boundary run on any Mac, offline.
#
#   bash test/claude-tcc/privacy-pane.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$W/scripts/lib/privacy-pane.sh"
TCC="$W/scripts/claude-tcc.sh"
PS="$W/scripts/pending-setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck source=guard.sh
. "$(dirname "${BASH_SOURCE[0]}")/guard.sh"
guard_claude_root "$T/root" "$T/home/.local/share/claude"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }

OLD="Accessibility"
MID="Device Control and Data Access (or System & App Protection Override)"
NEW="System & App Protection Override"

pane() { SC_MACOS_VERSION="$1" /bin/bash -c '. "$1"; sc_override_pane' _ "$LIB"; }
echo "================ the helper, both sides of each boundary ================"
is "macOS 15.7"   "$(pane 15.7)"   "$OLD"
is "macOS 26.6.2" "$(pane 26.6.2)" "$OLD"
is "macOS 27.0"   "$(pane 27.0)"   "$MID"
is "macOS 27.2.1" "$(pane 27.2.1)" "$MID"
is "macOS 27.3"   "$(pane 27.3)"   "$NEW"
is "macOS 27.10"  "$(pane 27.10)"  "$NEW"
is "macOS 28.0"   "$(pane 28.0)"   "$NEW"
is "major-only 27 is the oldest 27 name" "$(pane 27)" "$MID"
is "garbage version answers the oldest name" "$(pane banana)" "$OLD"
is "breadcrumb" "$(SC_MACOS_VERSION=27.3 /bin/bash -c '. "$1"; sc_override_pane_path' _ "$LIB")" \
   "Privacy & Security > $NEW"
# set -u safety: nothing set, the real sw_vers answers something non-empty.
is "unset seam still answers (set -u)" \
   "$(env -u SC_MACOS_VERSION /bin/bash -uc '. "$1"; sc_override_pane' _ "$LIB" | wc -l | tr -d ' ')" "1"

echo "================ claude-tcc carries the name ================"
mkdir -p "$T/root" "$T/home"
DB="$T/TCC.db"
/usr/bin/sqlite3 "$DB" "CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER);"
tcc() { env HOME="$T/home" CLAUDE_TCC_ROOT="$T/root" CLAUDE_TCC_DB="$DB" CLAUDE_TCC_NO_OPEN=1 "$@"; }
por_new="$(tcc SC_MACOS_VERSION=27.3 bash "$TCC" status --porcelain 2>&1)"
por_old="$(tcc SC_MACOS_VERSION=26.4 bash "$TCC" status --porcelain 2>&1)"
has   "27.3 porcelain names the override pane" "$por_new" "Privacy & Security > $NEW"
hasnt "27.3 porcelain no longer names the old group" "$por_new" "Device Control"
has   "26 porcelain names Accessibility" "$por_old" "Privacy & Security > Accessibility"
hasnt "26 porcelain does not name a 27 pane" "$por_old" "$NEW"
g_new="$(tcc SC_MACOS_VERSION=27.3 bash "$TCC" grant </dev/null 2>&1)"
g_old="$(tcc SC_MACOS_VERSION=26.4 bash "$TCC" grant </dev/null 2>&1)"
has "grant step 2 names the 27.3 pane" "$g_new" "2. $NEW"
has "grant step 2 names Accessibility on 26" "$g_old" "2. Accessibility"

echo "================ pending names it for the Mail filing keys ================"
mkdir -p "$T/stub" "$T/home/.cache/system-config"
printf '#!/bin/sh\nexit 0\n' > "$T/stub/claude-tcc"; chmod 755 "$T/stub/claude-tcc"
echo "2026-01-01 00:00:00" > "$T/home/.cache/system-config/mail-quick-actions.accessibility-denied"
pend() { PATH="$T/stub:$PATH" HOME="$T/home" SC_MACOS_VERSION="$1" bash "$PS" 2>&1; }
p_new="$(pend 27.3)"; p_mid="$(pend 27.1)"; p_old="$(pend 26.4)"
has "27.3 hint" "$p_new" "Privacy & Security > $NEW > + > Shift-Cmd-G"
has "27.1 hint" "$p_mid" "Privacy & Security > $MID > + > Shift-Cmd-G"
has "26 hint"   "$p_old" "Privacy & Security > $OLD > + > Shift-Cmd-G"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
