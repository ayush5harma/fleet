#!/usr/bin/env bash
# Logi Options+ orphans (2026-12-01 review). Removing the manifest entry makes
# install-apps trash the app, but measured on the personal Mac the per-user agent, two
# plists and the support folder stay. scripts/retire-logi-root.sh (root) and
# the Logi block of scripts/retire-removed-tools.sh (user) remove them, and only
# when the app is absent. SC_LOGI_ROOT is the one seam: a prefix for every
# /Applications and /Library path, used only here.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ROOTSH="$W/scripts/retire-logi-root.sh"
RETIRE="$W/scripts/retire-removed-tools.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# The script reads this Mac's label prefix; an invented one, and a paths.env
# that is not there, keep the suite off the prefix of the Mac it runs on.
export SC_LABEL_PREFIX="com.example" SC_PATHS_ENV="$T/no-paths.env"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
gone()  { if [ ! -e "$2" ] && [ ! -L "$2" ]; then ok "$1"; else bad "$1 (still there: $2)"; fi; }
there() { if [ -e "$2" ]; then ok "$1"; else bad "$1 (missing: $2)"; fi; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

cat >"$T/launchctl" <<'STUB'
#!/usr/bin/env bash
state="${STUB_STATE:?}"
printf '%s\n' "$*" >> "$state/launchctl.calls"
sub="$1"; shift
label="${1##*/}"
case "$sub" in
  print)   [ -e "$state/loaded-$label" ] || exit 113 ;;
  bootout) [ -e "$state/loaded-$label" ] || exit 3; rm -f "$state/loaded-$label" ;;
  *) exit 64 ;;
esac
STUB
cat >"$T/tccutil" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_STATE:?}/tccutil.calls"
STUB
chmod +x "$T/launchctl" "$T/tccutil"

LS="Library/Application Support/Logitech.localized"
# A Mac with the Logi Options+ orphans and the other Logitech product.
populate() { # $1 = case, $2 = 1 when the app is still installed
  R="$T/root$1"; H="$T/home$1"; S="$T/state$1"
  rm -rf "$R" "$H" "$S"; mkdir -p "$H" "$S" "$R/Applications" "$R/Library/LaunchAgents" "$R/Library/LaunchDaemons" \
    "$R/$LS/LogiOptionsPlus/logioptionsplus_agent.app" "$R/$LS/LogiRightSightForWebcams" "$R/Library/Application Support/Logi"
  [ "${2:-0}" = 1 ] && mkdir -p "$R/Applications/logioptionsplus.app"
  : >"$R/Library/LaunchAgents/com.logi.optionsplus.plist"
  : >"$R/Library/LaunchDaemons/com.logi.optionsplus.updater.plist"
  : >"$R/Library/LaunchAgents/com.logitech.LogiRightSight.Agent.plist"
  : >"$R/$LS/LogiRightSightForWebcams/keep"
  : >"$R/Library/Application Support/Logi/keep"
  touch "$S/loaded-com.logi.optionsplus.updater" "$S/loaded-com.logi.cp-dev-mgr" "$S/loaded-com.logitech.LogiRightSight.Agent"
}
runroot() { SC_LOGI_ROOT="$T/root$1" SC_LAUNCHCTL="$T/launchctl" STUB_STATE="$T/state$1" bash "$ROOTSH" 2>&1; }
runuser() { HOME="$T/home$1" SC_LOGI_ROOT="$T/root$1" SC_LAUNCHCTL="$T/launchctl" SC_TCCUTIL="$T/tccutil" STUB_STATE="$T/state$1" bash "$RETIRE" 2>&1; }

echo "================ 1. app gone, orphans left: root step ================"
populate 1
runroot 1 >/dev/null; R="$T/root1"
gone "the per-user launch agent plist" "$R/Library/LaunchAgents/com.logi.optionsplus.plist"
gone "the root updater plist" "$R/Library/LaunchDaemons/com.logi.optionsplus.updater.plist"
gone "the support folder" "$R/$LS/LogiOptionsPlus"
there "RightSight folder stays" "$R/$LS/LogiRightSightForWebcams/keep"
there "RightSight agent plist stays" "$R/Library/LaunchAgents/com.logitech.LogiRightSight.Agent.plist"
there "/Library/Application Support/Logi stays" "$R/Library/Application Support/Logi/keep"
is "the updater daemon was booted out of the system domain" "$(grep -c '^bootout system/com.logi.optionsplus.updater' "$T/state1/launchctl.calls")" "1"
is "nothing else was booted out" "$(grep -c '^bootout' "$T/state1/launchctl.calls")" "1"
runroot 1 >"$T/second" ; is "a second run is silent" "$(cat "$T/second")" ""

echo "================ 2. the app is still installed: nothing moves ================"
populate 2 1
runroot 2 >/dev/null
there "support folder stays" "$T/root2/$LS/LogiOptionsPlus"
there "updater plist stays" "$T/root2/Library/LaunchDaemons/com.logi.optionsplus.updater.plist"
is "no launchctl call" "$([ -e "$T/state2/launchctl.calls" ] && echo called || echo none)" "none"
runuser 2 >/dev/null
is "user step: agent stays loaded" "$([ -e "$T/state2/loaded-com.logi.cp-dev-mgr" ] && echo loaded || echo gone)" "loaded"
is "user step: no tccutil call" "$([ -e "$T/state2/tccutil.calls" ] && echo called || echo none)" "none"

echo "================ 3. a Mac that never had it ================"
mkdir -p "$T/root3" "$T/home3" "$T/state3"
is "root step says nothing" "$(runroot 3)" ""
is "user step says nothing" "$(runuser 3)" ""
is "user step calls no tccutil" "$([ -e "$T/state3/tccutil.calls" ] && echo called || echo none)" "none"

echo "================ 4. app gone: user step ================"
populate 4
runuser 4 >/dev/null
is "the agent was booted out" "$([ -e "$T/state4/loaded-com.logi.cp-dev-mgr" ] && echo loaded || echo gone)" "gone"
is "RightSight agent not touched" "$([ -e "$T/state4/loaded-com.logitech.LogiRightSight.Agent" ] && echo loaded || echo gone)" "loaded"
is "Accessibility and ListenEvent grants reset" "$(cat "$T/state4/tccutil.calls")" "reset Accessibility com.logi.cp-dev-mgr
reset ListenEvent com.logi.cp-dev-mgr"
runuser 4 >"$T/second"; is "a second user run is silent" "$(cat "$T/second")" ""
is "and asks tccutil nothing more" "$(wc -l <"$T/state4/tccutil.calls" | tr -d ' ')" "2"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
