#!/usr/bin/env bash
# A profile home gets a keychain of its own, so agy's token save is silent
# (agy-profile's ensure_keychain says what was measured). This file runs the
# REAL /usr/bin/security, because the point is what macOS does with a changed
# HOME: every call is made under the scratch HOME, and the last section proves
# the owner's own default keychain and search list are what they were. No item
# is ever written to the login keychain and agy is the stub.
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
OWNER_HOME="$HOME"   # before common.sh points HOME at the scratch world
. ./common.sh
[ -x /usr/bin/security ] || { echo "SKIP  no /usr/bin/security"; done_; exit $?; }
REAL_BEFORE_DEFAULT="$(env HOME="$OWNER_HOME" /usr/bin/security default-keychain 2>&1)"
REAL_BEFORE_LIST="$(env HOME="$OWNER_HOME" /usr/bin/security list-keychains -d user 2>&1)"
export AGY_PROFILE_SECURITY=/usr/bin/security
P() { printf '%s/.agy-profiles/%s' "$HOME" "$1"; }
K() { printf '%s/Library/Keychains/login.keychain-db' "$(P "$1")"; }
sec() { local n="$1"; shift; env HOME="$(P "$n")" /usr/bin/security "$@"; }

echo "================ before: a profile home has no default keychain ================"
"$AP" init secondary >/dev/null 2>&1
has "macOS looks the keychain up through HOME" "$(sec secondary default-keychain 2>&1)" "could not be found"

echo "================ run makes one, default and unlocked ================"
: > "$STUB_LOG"; "$AP" run secondary -- --version >/dev/null 2>&1
[ -f "$(K secondary)" ] && ok "the keychain file exists in the profile home" || bad "the keychain file exists in the profile home"
has "it is that home's default" "$(sec secondary default-keychain 2>&1)" "$(K secondary)"
has "and its search list" "$(sec secondary list-keychains -d user 2>&1)" "$(K secondary)"
has "it never locks by itself" "$(sec secondary show-keychain-info "$(K secondary)" 2>&1)" "no-timeout"
is "the keychain folder is private" "$(/usr/bin/stat -f %Lp "$(P secondary)/Library/Keychains")" "700"
has "agy still started, under the profile home" "$(cat "$STUB_LOG")" "HOME=$(P secondary) "
sec secondary add-generic-password -s gemini -a antigravity -w not-a-secret >/dev/null 2>&1
is "an item saves there with no dialog (the call returns)" "$?" "0"

echo "================ the keychain item counts as signed in ================"
rm -f "$(P secondary)/.gemini/antigravity-cli/antigravity-oauth-token"
"$AP" signed-in secondary >/dev/null 2>&1; is "no token file, an item in the profile keychain: signed in" "$?" "0"
sec secondary delete-generic-password -s gemini -a antigravity >/dev/null 2>&1
"$AP" signed-in secondary >/dev/null 2>&1; is "no file and no item: signed out" "$?" "1"

echo "================ a locked keychain is unlocked again, and a second run changes nothing ================"
sec secondary add-generic-password -s fleet-test-marker -a marker -w not-a-secret >/dev/null 2>&1
sec secondary lock-keychain "$(K secondary)"
"$AP" run secondary -- --version >/dev/null 2>&1
sec secondary add-generic-password -s gemini -a antigravity -w not-a-secret >/dev/null 2>&1
is "after a lock (a restart), the next run can save again" "$?" "0"
sec secondary find-generic-password -s fleet-test-marker >/dev/null 2>&1
is "the keychain was kept, not recreated (an earlier item is still there)" "$?" "0"

echo "================ the real home is never touched ================"
: > "$STUB_LOG"; "$AP" run primary -- --version >/dev/null 2>&1
[ ! -e "$HOME/Library/Keychains" ] && ok "the by-hand account's home gets no keychain from this" || bad "the by-hand account's home gets no keychain from this"
is "the owner's default keychain is what it was" "$(env HOME="$OWNER_HOME" /usr/bin/security default-keychain 2>&1)" "$REAL_BEFORE_DEFAULT"
is "the owner's search list is what it was" "$(env HOME="$OWNER_HOME" /usr/bin/security list-keychains -d user 2>&1)" "$REAL_BEFORE_LIST"
env HOME="$OWNER_HOME" /usr/bin/security find-generic-password -s gemini -a antigravity 2>/dev/null | grep -q "not-a-secret"
is "nothing of the test reached the login keychain" "$?" "1"
done_
