#!/usr/bin/env bash
#
# The offline suite for chrome-web-apps.sh's shim handling (2026-11-04).
#
#   bash test/chrome-web-apps/run-all.sh
#
# What it pins: on the work Mac the Chrome Apps folder held 33 shims for five
# apps, 28 of them written by throwaway Chromes run with --user-data-dir under
# /private/tmp, and the rename had made one of THOSE the Looker Dock tile, so
# a click started a second Chrome on an empty profile. Every shim here is a
# fake bundle in a scratch HOME (an Info.plist with the keys the script reads),
# the managed-policy plist is a scratch file, the Trash is a scratch folder and
# the Dock is never restarted (CHROME_WEB_APPS_NO_DOCK). Chrome is never
# launched: every declared tile exists by the end, so the script never reaches
# that branch. Exits non-zero on a failure.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
REPO="$PWD"

SCR="$(mktemp -d "${TMPDIR:-/tmp}/chrome-web-apps.XXXXXX")"
SLEEPER=""
cleanup() { [ -n "$SLEEPER" ] && kill "$SLEEPER" 2>/dev/null; rm -rf "$SCR"; }
trap cleanup EXIT

export HOME="$SCR/home"
APPS="$HOME/Applications/Chrome Apps.localized"
REAL="$SCR/chrome-data"            # stands in for ~/Library/Application Support/Google/Chrome
OTHER="$SCR/other-profile"         # a second profile that still exists
GONE="$SCR/deleted-scratch-chrome" # a scratch profile that no longer exists
mkdir -p "$APPS" "$REAL" "$OTHER" "$SCR/trash"

mkshim() {   # mkshim <name> <app id or full bundle id> <start url> <data dir>
  local b="$APPS/$1.app" id="$2"
  case "$id" in *.*) ;; *) id="com.google.Chrome.app.$id" ;; esac
  mkdir -p "$b/Contents/MacOS"
  /usr/bin/plutil -create xml1 "$b/Contents/Info.plist"
  /usr/bin/plutil -insert CFBundleIdentifier -string "$id" "$b/Contents/Info.plist"
  /usr/bin/plutil -insert CrAppModeShortcutURL -string "$3" "$b/Contents/Info.plist"
  /usr/bin/plutil -insert CrAppModeUserDataDir -string "$4/-/Web Applications/_crx_${2##*.}" "$b/Contents/Info.plist"
}
bid() { /usr/bin/plutil -extract CFBundleIdentifier raw -o - "$APPS/$1.app/Contents/Info.plist" 2>/dev/null; }

# The night's layout, cut down to three declared apps.
mkshim "Operations Dashboard" ikjnei "https://app-in.onepane.example/" "$REAL"
mkshim "Operations Dashboard 2" ikjnei "https://app-in.onepane.example/" "$GONE"
mkshim "app-in.onepane.example" opijph "https://app-in.onepane.example/login?return_to=%2F" "$GONE"
mkshim "Looker" hholak "https://acme.looker.example/login" "$GONE"
mkshim "Log in" hholak "https://acme.looker.example/login" "$GONE"
mkshim "acme.looker.example:dashboards:2642" mpihao "https://acme.looker.example/dashboards/2642" "$REAL"
mkshim "Fastpath" njnlek "https://manage.fastpath.example/home" "$REAL"
mkshim "Fastpath 3" njnlek "https://manage.fastpath.example/home" "$GONE"
mkshim "Second Profile App" zzzzzz "https://example.com/" "$OTHER"
mkshim "Not Chrome" "com.example.notchrome" "https://example.com/" "$GONE"
# A shim of a deleted profile that is RUNNING must not be moved. The stand-in
# is a script, not a copy of /bin/sleep: macOS SIGKILLs a platform binary
# copied out of its signed location at once (measured), which left this
# case passing on nothing.
mkshim "Fastpath 4" njnlek "https://manage.fastpath.example/home" "$GONE"
# Its own sleep is killed with it (the TERM trap), and nothing it runs holds
# the caller's stdout, which had kept a `| tail` waiting the full 300 s.
printf '#!/bin/bash\ntrap '"'"'kill $c; exit 0'"'"' TERM\nsleep 300 & c=$!\nwait\n' > "$APPS/Fastpath 4.app/Contents/MacOS/app_mode_loader"
chmod +x "$APPS/Fastpath 4.app/Contents/MacOS/app_mode_loader"
"$APPS/Fastpath 4.app/Contents/MacOS/app_mode_loader" </dev/null >/dev/null 2>&1 & SLEEPER=$!; disown "$SLEEPER"
sleep 0.3
kill -0 "$SLEEPER" 2>/dev/null || { echo "FAIL: the running stand-in did not start"; exit 1; }

printf 'Operations Dashboard\thttps://app-in.onepane.example/\nLooker\thttps://acme.looker.example/dashboards/2642\nFastpath\thttps://manage.fastpath.example/home\n' > "$SCR/apps.tsv"
printf 'HighEfficiencyModeEnabled\ttrue\nMemorySaverModeSavings\t1\n' > "$SCR/policy.tsv"
cat > "$SCR/managed.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>HighEfficiencyModeEnabled</key><true/>
  <key>MemorySaverModeSavings</key><integer>1</integer>
  <key>WebAppInstallForceList</key><array>
    <dict><key>custom_name</key><string>Operations Dashboard</string><key>url</key><string>https://app-in.onepane.example/</string></dict>
    <dict><key>custom_name</key><string>Looker</string><key>url</key><string>https://acme.looker.example/dashboards/2642</string></dict>
    <dict><key>custom_name</key><string>Fastpath</string><key>url</key><string>https://manage.fastpath.example/home</string></dict>
  </array>
</dict></plist>
PLIST

run() {   # run <out> [args...]
  local out="$1"; shift
  env CHROME_WEB_APPS_DATA_DIR="$REAL" CHROME_WEB_APPS_TRASH="$SCR/trash" CHROME_WEB_APPS_NO_DOCK=1 \
    CHROME_WEB_APPS_MANAGED_PLIST="$SCR/managed.plist" CHROME_WEB_APPS_POLICY_TSV="$SCR/policy.tsv" \
    CHROME_WEB_APPS_OFFERED="$SCR/offered" \
    CHROME_WEB_APPS_CHROME_APP="$SCR/no-such/Google Chrome.app" \
    CHROME_WEB_APPS_LAUNCH_WAIT=0 CHROME_WEB_APPS_RUNNING_WAIT=0 \
    bash "$REPO/scripts/chrome-web-apps.sh" "$@" > "$out" 2>&1 < /dev/null
}

fails=0; passes=0
ok()   { passes=$((passes + 1)); printf '  ok    %s\n' "$1"; }
fail() { fails=$((fails + 1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && sed 's/^/        /' "$2"; }
gone()    { [ ! -e "$APPS/$1.app" ]; }
present() { [ -d "$APPS/$1.app" ]; }

echo "1. --check sees the Looker tile opening a deleted profile"
run "$SCR/o0" --check "$SCR/apps.tsv"; rc=$?
[ "$rc" -eq 1 ] && grep -q "another Chrome profile, not yours: Looker" "$SCR/o0" \
  && ok "--check exits 1 and names Looker" || fail "--check missed it (rc $rc)" "$SCR/o0"

echo "2. the switch's run"
run "$SCR/o1" "$SCR/apps.tsv" /nonexistent.mobileconfig; rc=$?
[ "$rc" -eq 0 ] && ok "exits 0" || fail "exited $rc" "$SCR/o1"
for s in "Operations Dashboard 2" "app-in.onepane.example" "Log in" "Fastpath 3"; do
  gone "$s" && ok "\"$s\" (deleted profile) moved away" || fail "\"$s\" still there" "$SCR/o1"
done
[ "$(bid Looker)" = "com.google.Chrome.app.mpihao" ] && ok "Looker is now this profile's dashboard app" \
  || fail "Looker is $(bid Looker)" "$SCR/o1"
gone "acme.looker.example:dashboards:2642" && ok "the dashboard shim was renamed, not copied" || fail "the dashboard shim is still there"
[ "$(bid "Operations Dashboard")" = "com.google.Chrome.app.ikjnei" ] && present Fastpath && ok "the tiles that were right are untouched" || fail "a correct tile changed"
present "Second Profile App" && ok "a shim of a profile that still exists is left" || fail "a live profile's shim was moved"
present "Not Chrome" && ok "a bundle that is not a Chrome shim is left" || fail "a non-Chrome bundle was moved"
present "Fastpath 4" && ok "a running shim of a deleted profile is left" || fail "a running shim was moved"
n=$(find "$SCR/trash" -maxdepth 1 -name '*.app' | wc -l | tr -d ' ')
[ "$n" -eq 5 ] && ok "five bundles in the Trash (Looker's old tile among them), none deleted" || fail "$n bundles in the Trash" "$SCR/o1"
grep -q 'renamed Chrome.s "acme.looker.example:dashboards:2642.app" to "Looker.app"' "$SCR/o1" \
  && ok "the run says what it renamed" || fail "no rename line" "$SCR/o1"

echo "3. the next run has nothing to do"
kill "$SLEEPER" 2>/dev/null; while kill -0 "$SLEEPER" 2>/dev/null; do sleep 0.1; done; SLEEPER=""
run "$SCR/o2" "$SCR/apps.tsv" /nonexistent.mobileconfig
gone "Fastpath 4" && ok "the shim that was running goes once it stops" || fail "the stopped shim stayed" "$SCR/o2"
run "$SCR/o3" "$SCR/apps.tsv" /nonexistent.mobileconfig
[ ! -s "$SCR/o3" ] && ok "a run with nothing to do prints nothing" || fail "it printed" "$SCR/o3"
run "$SCR/o4" --check "$SCR/apps.tsv"; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$SCR/o4" ] && ok "--check is silent and exits 0" || fail "--check rc $rc" "$SCR/o4"

echo "4. a profile without Memory Saver is reported, and cleanup still runs"
/usr/bin/plutil -remove MemorySaverModeSavings "$SCR/managed.plist"
run "$SCR/o5" --check "$SCR/apps.tsv"; rc=$?
[ "$rc" -eq 1 ] && grep -q "lacks the declared Chrome policy MemorySaverModeSavings" "$SCR/o5" \
  && ok "--check names the missing policy" || fail "--check rc $rc" "$SCR/o5"
# The review's HIGH finding: this gap used to exit before any pruning.
mkshim "Entry 9" okbcod "https://entry.corp.example/" "$GONE"
run "$SCR/o5b" "$SCR/apps.tsv" /nonexistent.mobileconfig
gone "Entry 9" && ok "a policy-only gap does not stop the cleanup" || fail "the orphan survived a policy-only gap" "$SCR/o5b"
grep -q "the web apps are unaffected" "$SCR/o5b" && ! grep -q "builds none of its web apps" "$SCR/o5b" \
  && ok "and it is reported as a policy gap, not missing apps" || fail "wrong wording" "$SCR/o5b"

echo "5. an exact start-URL match wins over a same-host shim"
rm -rf "$APPS/Looker.app"
mkshim "Log in again" aaaaaa "https://acme.looker.example/login" "$REAL"
mkshim "Dash" bbbbbb "https://acme.looker.example/dashboards/2642" "$REAL"
/usr/bin/plutil -insert MemorySaverModeSavings -integer 1 "$SCR/managed.plist"
run "$SCR/o6" "$SCR/apps.tsv" /nonexistent.mobileconfig
[ "$(bid Looker)" = "com.google.Chrome.app.bbbbbb" ] && ok "Looker took the exact-URL shim" || fail "Looker is $(bid Looker)" "$SCR/o6"
present "Log in again" && ok "the same-host login shim is left alone" || fail "the login shim moved"

echo "6. a live second profile's shim is never adopted"
rm -rf "$APPS/Fastpath.app"
mkshim "Fastpath A Other" ccccccc "https://manage.fastpath.example/home" "$OTHER"   # sorts first
mkshim "Fastpath Mine" dddddd "https://manage.fastpath.example/home" "$REAL"
run "$SCR/o7" "$SCR/apps.tsv" /nonexistent.mobileconfig
[ "$(bid Fastpath)" = "com.google.Chrome.app.dddddd" ] && ok "Fastpath took this profile's shim" || fail "Fastpath is $(bid Fastpath)" "$SCR/o7"
present "Fastpath A Other" && ok "the other profile's shim stays where it was" || fail "the other profile's shim moved"

echo "7. a data directory in an unknown shape is never taken for a deleted one"
mkshim "Odd Layout" eeeeee "https://example.org/" "$GONE"
/usr/bin/plutil -replace CrAppModeUserDataDir -string "$GONE/Profile 3" "$APPS/Odd Layout.app/Contents/Info.plist"
run "$SCR/o8" "$SCR/apps.tsv" /nonexistent.mobileconfig
present "Odd Layout" && ok "a shim without the /-/Web Applications/ marker stays" || fail "an unknown-shape shim was moved" "$SCR/o8"

echo "8. a foreign tile is one line, with its profile, and no false promise"
mkshim "Foreign Tmp" ffffff "https://manage.fastpath.example/home" "$OTHER"
rm -rf "$APPS/Fastpath.app"; mv "$APPS/Foreign Tmp.app" "$APPS/Fastpath.app"
run "$SCR/o9" --check "$SCR/apps.tsv"; rc=$?
[ "$rc" -eq 1 ] && [ "$(wc -l < "$SCR/o9" | tr -d ' ')" = 1 ] && grep -q "Fastpath ($OTHER)" "$SCR/o9" \
  && ! grep -q "next nix-switch replaces" "$SCR/o9" && ok "--check names the tile and its profile on one line" || fail "--check output" "$SCR/o9"
run "$SCR/o10" "$SCR/apps.tsv" /nonexistent.mobileconfig
[ "$(grep -c 'belongs to another Chrome profile' "$SCR/o10")" -le 1 ] && ok "the switch notes it at most once" || fail "repeated note" "$SCR/o10"

echo "9. an app Chrome installed on its sign-in page is named, on its own line"
# Amplitude's real shim, 2026-11-04: installed signed out, so Chrome kept the
# login page the install landed on as the start URL.
/usr/bin/plutil -replace CrAppModeShortcutURL -string "https://acme.looker.example/Login/acme?next=%2Fdashboards" \
  "$APPS/Looker.app/Contents/Info.plist"
run "$SCR/o11" --check "$SCR/apps.tsv"; rc=$?
[ "$rc" -eq 1 ] && grep -q "sign-in page at every launch (installed while signed out): Looker$" "$SCR/o11" \
  && ok "--check names Looker, case-insensitively" || fail "--check missed it (rc $rc)" "$SCR/o11"
[ "$(wc -l < "$SCR/o11" | tr -d ' ')" = 2 ] && grep -q "Fastpath ($OTHER)" "$SCR/o11" \
  && ok "and still names the foreign tile on a line of its own" || fail "line layout" "$SCR/o11"
! grep -q "Operations Dashboard" "$SCR/o11" && ok "a start URL of / is not a sign-in page" || fail "false positive" "$SCR/o11"
signin_case() {   # signin_case <start url> <yes|no> <label>
  /usr/bin/plutil -replace CrAppModeShortcutURL -string "$1" "$APPS/Looker.app/Contents/Info.plist"
  run "$SCR/o12" --check "$SCR/apps.tsv"
  if grep -q "sign-in page" "$SCR/o12"; then got=yes; else got=no; fi
  [ "$got" = "$2" ] && ok "$3" || fail "$3 ($1: flagged=$got)" "$SCR/o12"
}
signin_case "https://acme.looker.example/authors/2642" no "/authors is not /auth"
signin_case "https://acme.looker.example/home?ref=/login" no "a query naming /login is not a sign-in page"
signin_case "https://acme.looker.example/admin/login-history" no "/login-history is not /login"
signin_case "https://acme.looker.example/settings/auth-tokens" no "/auth-tokens is not /auth"
signin_case "https://acme.looker.example/users/sign_in" yes "/users/sign_in is"
signin_case "https://acme.looker.example/ServiceLogin?continue=x" yes "Google's /ServiceLogin is"
signin_case "https://acme.looker.example/#/login" yes "a hash route to /login is"
signin_case "https://acme.looker.example/login.html" yes "/login.html is"

# Chrome builds a shim whenever it likes; on 2026-12-31 one built half an hour
# after the switch kept the host name Chrome gave it, and its Dock tile was
# "?" until the next switch. --adopt is what the folder's watcher runs.
echo "8. --adopt names a shim Chrome built after the switch, and does nothing else"
rm -rf "$APPS/Operations Dashboard.app" "$SCR/offered"
mkshim "app-in.onepane.example" qqqqqq "https://app-in.onepane.example/" "$REAL"
mkshim "Stale Scratch" rrrrrr "https://example.net/" "$GONE"
mkshim "manage.fastpath.example" ssssss "https://manage.fastpath.example/home" "$OTHER"
trash_before=$(find "$SCR/trash" -maxdepth 1 -name '*.app' | wc -l | tr -d ' ')
run "$SCR/a1" --adopt "$SCR/apps.tsv"; rc=$?
[ "$rc" -eq 0 ] && ok "exits 0" || fail "exited $rc" "$SCR/a1"
[ "$(bid "Operations Dashboard")" = "com.google.Chrome.app.qqqqqq" ] && gone "app-in.onepane.example" \
  && ok "the new shim has its declared name" || fail "not renamed" "$SCR/a1"
grep -q 'renamed Chrome.s "app-in.onepane.example.app" to "Operations Dashboard.app"' "$SCR/a1" \
  && ok "and the run says so" || fail "no rename line" "$SCR/a1"
present "Stale Scratch" && [ "$(find "$SCR/trash" -maxdepth 1 -name '*.app' | wc -l | tr -d ' ')" = "$trash_before" ] \
  && ok "nothing is moved to the Trash (that is the switch's)" || fail "it cleaned up" "$SCR/a1"
present "manage.fastpath.example" && ok "another profile's shim is not taken" || fail "a foreign shim was renamed" "$SCR/a1"
[ ! -e "$SCR/offered" ] && ! grep -qi "profile" "$SCR/a1" \
  && ok "no profile is offered, although the installed policy differs" || fail "it dealt with the policy" "$SCR/a1"
run "$SCR/a2" --adopt "$SCR/apps.tsv"
[ ! -s "$SCR/a2" ] && ok "the next pass prints nothing" || fail "it printed" "$SCR/a2"
run "$SCR/a3" --adopt "$SCR/no-such.tsv"; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$SCR/a3" ] && ok "no list: silent, exit 0" || fail "missing list rc $rc" "$SCR/a3"

echo
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
