#!/usr/bin/env bash
# The `pending` items for agent screens: AgenticScreens.app not installed (why),
# its two grants (Screen Recording and Accessibility, read from the system TCC
# database), and the last `agent-screen selftest` verdict. Runs the REAL
# pending-setup.sh against a FIXTURE app bundle, a FIXTURE TCC database and a
# FIXTURE last-result file (PENDING_AGENTIC_SCREENS_APP, PENDING_TCC_DB,
# PENDING_AGENTIC_SCREENS_RESULT) with a scratch HOME, so the answer never
# depends on this Mac's actual privacy state and nothing here reads or writes
# the real TCC database or opens a pane.
#
#   bash test/agentic-screens/pending.sh
# out is read inside the check strings.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PS="$W/scripts/pending-setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

ID=org.example.agentic-screens
APP="$T/AgenticScreens.app"
mkdir -p "$APP/Contents" "$T/home"
/usr/bin/plutil -create xml1 "$APP/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
DB="$T/TCC.db"
RESULT="$T/last-result"
VERDICT="$T/verdict.tsv"

# db [<service> <auth_value>]...: a TCC-shaped access table holding the given
# rows for the app; other rows are there so a query that ignored the service
# or the client would be caught.
db() {
  rm -f "$DB"
  /usr/bin/sqlite3 "$DB" "CREATE TABLE access (service TEXT, client TEXT, auth_value INTEGER);
    INSERT INTO access VALUES ('kTCCServiceListenEvent', '$ID', 2);
    INSERT INTO access VALUES ('kTCCServiceScreenCapture', 'com.apple.Terminal', 2);
    INSERT INTO access VALUES ('kTCCServiceAccessibility', 'com.apple.Terminal', 2);"
  while [ "$#" -ge 2 ]; do
    /usr/bin/sqlite3 "$DB" "INSERT INTO access VALUES ('$1', '$ID', $2);"; shift 2
  done
  return 0
}
SR=kTCCServiceScreenCapture; AX=kTCCServiceAccessibility
# The tailnet check is pointed at a plist that does not exist, so this suite
# never asks this Mac's real tailscaled anything.
pend() {
  HOME="$T/home" PENDING_AGENTIC_SCREENS_APP="$1" PENDING_TCC_DB="$2" PENDING_AGENT_SCREEN_VERDICT="$VERDICT" \
    PENDING_AGENTIC_SCREENS_RESULT="$RESULT" PENDING_TAILSCALED_PLIST="$T/absent.plist" bash "$PS" 2>&1
}
grants_item() { grep -q "AgenticScreens has no .* permission" <<<"$1"; }
printf '1790000000\t0\tok\n' > "$VERDICT"

echo "1. the grants (the app installed)"
db $SR 2 $AX 2
out=$(pend "$APP" "$DB")
check "both granted: no item" '! grants_item "$out"'
db $SR 0 $AX 2
out=$(pend "$APP" "$DB")
check "Screen Recording denied: the item names only it" 'grants_item "$out" && grep -q "no Screen Recording permission" <<<"$out"'
check "... and points at the Screen Recording pane" 'grep -q "Privacy_ScreenCapture" <<<"$out"'
db $SR 2 $AX 0
out=$(pend "$APP" "$DB")
check "Accessibility denied: the item names only it" 'grep -q "no Accessibility permission" <<<"$out"'
db
out=$(pend "$APP" "$DB")
check "never asked (no rows): the item names both" 'grep -q "no Screen Recording and Accessibility permission" <<<"$out"'
check "the item says macOS never asks" 'grep -q "macOS never asks" <<<"$out"'
out=$(pend "$APP" "$T/absent/TCC.db")
check "database unreadable: no item (unknown is not a step)" '! grants_item "$out"'
# A terminal allowed only some folders: the file is there and its mode says
# readable, and the read itself fails. A file that is not a database stands in.
printf 'refused\n' > "$T/refused.db"
out=$(pend "$APP" "$T/refused.db")
check "database there but not answering: no item either" '! grants_item "$out"'

echo "2. the app is not installed"
db
rm -f "$RESULT"
out=$(pend "$T/absent/AgenticScreens.app" "$DB")
check "never built: the item says so and names tools-update" 'grep -q "have not been built on this Mac yet" <<<"$out" && grep -q "tools-update" <<<"$out"'
check "... and no grants item and no selftest item (there is nothing to grant or test)" '! grants_item "$out" && ! grep -q "never been checked" <<<"$out"'
printf '1790000000\tskipped\tno Swift toolchain (install Xcode or the Command Line Tools)\n' > "$RESULT"
out=$(pend "$T/absent/AgenticScreens.app" "$DB")
check "a skipped build: the recorded reason is in the item" 'grep -q "not installed -- the build skipped: no Swift toolchain" <<<"$out"'
printf '1790000000\tfailed\tthe build failed (rc 1)\n' > "$RESULT"
out=$(pend "$T/absent/AgenticScreens.app" "$DB")
check "a failed build: the recorded reason is in the item" 'grep -q "the build failed: the build failed (rc 1)" <<<"$out"'
printf '1790000000\tok\tinstalled 924bb10\n' > "$RESULT"
out=$(pend "$APP" "$DB")
check "installed and ok: no install item" '! grep -q "AgenticScreens.app) are not installed\|AgenticScreens.app) have not been built" <<<"$out"'
db $SR 2 $AX 2
printf '1790000000\tskipped\tno Swift toolchain\n' > "$RESULT"
out=$(pend "$APP" "$DB")
check "a skipped update beside a working install: silent (the old build still works)" '! grep -q "AgenticScreens.app) are not installed\|AgenticScreens.app) have not been built" <<<"$out"'

echo "3. the last agent-screen selftest verdict"
db $SR 2 $AX 2
rm -f "$VERDICT"
out=$(pend "$APP" "$DB")
check "never run: the item names agent-screen selftest" 'grep -q "Agent screens have never been checked" <<<"$out" && grep -q "agent-screen selftest" <<<"$out"'
printf '1790000000\t0\tok\n' > "$VERDICT"
out=$(pend "$APP" "$DB")
check "passed (0): silent" '! grep -q "Agent screens" <<<"$out"'
printf '1790000000\t13\tthe claude-safari bridge did not list the agent tab\n' > "$VERDICT"
out=$(pend "$APP" "$DB")
check "failed (13): the item carries the recorded reason and the fix" \
  'grep -q "last selftest failed (exit 13): the claude-safari bridge did not list the agent tab" <<<"$out" && grep -q "bootstrap.sh --auths" <<<"$out"'
printf '1790000000\t15\tthe picture-in-picture is blank\n' > "$VERDICT"
db $SR 0 $AX 2
out=$(pend "$APP" "$DB")
check "blank PiP (15) with a grant missing: said once, as the grants item" 'grants_item "$out" && ! grep -q "last selftest failed" <<<"$out"'
db $SR 2 $AX 2
out=$(pend "$APP" "$DB")
check "blank PiP (15) though the grants read allowed: the verdict is still reported" 'grep -q "last selftest failed (exit 15)" <<<"$out"'
out=$(pend "$T/absent/AgenticScreens.app" "$DB")
check "app not installed: no selftest item" '! grep -q "last selftest failed\|never been checked" <<<"$out"'

echo "4. the fix names a bootstrap.sh that knows this Mac"
# In a flake of one's own, fleet's copy of bootstrap.sh carries fleet's example
# host: the fix names the generation's rendering (paths.env, SC_BOOTSTRAP), and
# no bootstrap.sh at all where the generation renders none.
mkdir -p "$T/mine"; : > "$T/mine/flake.nix"
pend_own() {
  HOME="$T/home" SC_PATHS_ENV="$T/paths.env" SC_SYSTEM_REPO="$T/mine" PENDING_AGENTIC_SCREENS_APP="$APP" PENDING_TCC_DB="$DB" \
    PENDING_AGENT_SCREEN_VERDICT="$VERDICT" PENDING_AGENTIC_SCREENS_RESULT="$RESULT" PENDING_TAILSCALED_PLIST="$T/absent.plist" bash "$PS" 2>&1
}
db $SR 2 $AX 2
printf '1790000000\t13\tthe bridge did not list the agent tab\n' > "$VERDICT"
printf "SC_SYSTEM_REPO='%s'\nSC_BOOTSTRAP='%s'\n" "$T/mine" "$T/rendered/bootstrap.sh" > "$T/paths.env"
out=$(pend_own)
check "a flake of one's own: the rendering this generation declares" 'grep -q "bash $T/rendered/bootstrap.sh --auths" <<<"$out"'
check "... and not the copy in fleet's tree" '! grep -q "scripts/bootstrap.sh --auths" <<<"$out"'
printf "SC_SYSTEM_REPO='%s'\nSC_BOOTSTRAP=''\n" "$T/mine" > "$T/paths.env"
out=$(pend_own)
check "a generation that renders none: the item stays" 'grep -q "last selftest failed (exit 13)" <<<"$out"'
check "... and its fix names no bootstrap.sh" '! grep -q "bootstrap.sh --auths" <<<"$out"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
