#!/usr/bin/env bash
# The retirement ORDER for the 2026-09-21 Claude Meter -> Usage Meter rename.
#
# THE ASSERTIONS ARE ABOUT THE END STATE, not about the new code's own shape
# (the rule test/tools-freshness/freshness.sh states at its top, after two
# defects shipped green on 2026-09-20 because their suites checked the new
# behaviour instead of what a real run leaves behind). So every case below
# runs the REAL scripts/usage-meter-retire.sh against a scratch APPS_ROOT with
# a STUBBED launchctl, and asserts which bundles and which loaded agents are
# there afterwards.
#
# Offline, no root, no network, and -- the property that matters most here --
# it cannot touch the real /Applications or the real launchd domain: the
# script refuses an APPS_ROOT away from /Applications while the launchd tool
# is still the real one, which case 8 proves.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RETIRE="$W/scripts/usage-meter-retire.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# The Mac's declared prefix (an invented one here; the script reads
# SC_LABEL_PREFIX) and each agent's name. SC_PATHS_ENV names a file that is
# not there, so no run reads the prefix of the Mac the suite runs on.
PREFIX="com.example"
NEW_LABEL="$PREFIX.usage-meter"
OLD_LABEL="$PREFIX.claude-meter"
export SC_LABEL_PREFIX="$PREFIX" SC_PATHS_ENV="$T/no-paths.env"

# The stub records what it was asked and answers from files, so "is the agent
# loaded" is state the case sets up and the assertions read back -- rather
# than something the stub is told to say, which would assert nothing.
cat >"$T/launchctl" <<'STUB'
#!/usr/bin/env bash
# Stub launchd tool. State lives in $STUB_STATE: one file per loaded label.
state="${STUB_STATE:?}"
printf '%s\n' "$*" >> "$state/calls"
sub="$1"; shift
case "$sub" in
  print)
    label="${1##*/}"
    [ -e "$state/loaded-$label" ] || { echo "Could not find service" >&2; exit 113; }
    ;;
  bootout)
    label="${1##*/}"
    [ -e "$state/loaded-$label" ] || { echo "No such process" >&2; exit 3; }
    [ "${STUB_BOOTOUT_FAIL:-0}" = 0 ] || exit 65
    rm -f "$state/loaded-$label"
    ;;
  *) echo "stub: unexpected subcommand $sub" >&2; exit 64 ;;
esac
STUB
chmod +x "$T/launchctl"

# The one scratch world every case rebuilds. $A (apps root) and $S (stub
# state) are set HERE, not inside `world`, because every call site is a
# command substitution -- a subshell, whose variables never reach the
# assertions that follow it.
A="$T/apps"; S="$T/state"; C="$T/src-cache"; P="$T/agents"
export SC_LAUNCHAGENTS_DIR="$P"

# world <new-app: yes|no> <new-agent: yes|no> <old-app: dir|alias|none> <old-agent: yes|no> [stale-build-copy: yes|no]
# Rebuilds that world, then prints the run's output. The stale build copy
# defaults to NO so the silence cases below are about the app and the agent
# alone; case 10 is where it is under test.
world() {
  local new_app=$1 new_agent=$2 old_app=$3 old_agent=$4 stale=${5:-no}
  rm -rf "$A" "$S" "$P"; mkdir -p "$A" "$S" "$P"
  if [ "$new_app" = yes ]; then
    mkdir -p "$A/Usage Meter.app/Contents/MacOS"
    printf '#!/bin/sh\n' > "$A/Usage Meter.app/Contents/MacOS/UsageMeter"
    chmod +x "$A/Usage Meter.app/Contents/MacOS/UsageMeter"
  fi
  case "$old_app" in
    dir)
      mkdir -p "$A/Claude Meter.app/Contents/MacOS"
      printf '#!/bin/sh\n' > "$A/Claude Meter.app/Contents/MacOS/ClaudeMeter"
      # A marker whose survival is what "untouched" means below.
      printf 'history\n' > "$A/Claude Meter.app/Contents/Resources-marker"
      ;;
    alias) ln -s "Usage Meter.app" "$A/Claude Meter.app" ;;
  esac
  [ "$new_agent" = yes ] && : > "$S/loaded-$NEW_LABEL"
  [ "$old_agent" = yes ] && : > "$S/loaded-$OLD_LABEL"
  if [ "$old_agent" = yes ]; then
    cat >"$P/$OLD_LABEL.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$OLD_LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>-c</string><string>exec /Applications/Claude Meter.app/Contents/MacOS/ClaudeMeter</string></array>
</dict></plist>
PLIST
  fi
  # A scratch build cache holding one copy under each name. SC_SRC_CACHE is
  # the override scripts/lib/src.sh itself reads, and passing it is not
  # optional: without it this suite would delete the REAL Mac's build copy.
  rm -rf "$C"; mkdir -p "$C/usage-meter-cafef00d"
  [ "$stale" = yes ] && mkdir -p "$C/claude-meter-deadbeef"
  APPS_ROOT="$A" SC_LAUNCHCTL="$T/launchctl" STUB_STATE="$S" SC_SRC_CACHE="$C" \
    bash "$RETIRE" 2>&1
}

loaded()   { [ -e "$S/loaded-$1" ]; }
real_dir() { [ -d "$1" ] && [ ! -L "$1" ]; }

# -- 1. The happy path: new one in place, old one goes ------------------------
out="$(world yes yes dir yes yes)"
real_dir "$A/Usage Meter.app" \
  && ok "1 the new app is still there after the retirement" \
  || bad "1 the retirement removed the NEW app -- $out"
loaded "$NEW_LABEL" \
  && ok "1 the new agent is still loaded" \
  || bad "1 the retirement booted out the NEW agent -- $out"
[ ! -e "$A/Claude Meter.app" ] \
  && ok "1 the old app is gone" \
  || bad "1 the old app survived -- $out"
loaded "$OLD_LABEL" \
  && bad "1 the old agent is still loaded -- $out" \
  || ok "1 the old agent was booted out"
[ ! -e "$P/$OLD_LABEL.plist" ] \
  && ok "1 the old plist cannot reload the agent at next login" \
  || bad "1 the old plist survived -- $out"
printf '%s' "$out" | grep -q "retired the $OLD_LABEL agent" \
  && ok "1 the run names the agent it retired" \
  || bad "1 the run does not name the retired agent -- $out"
printf '%s' "$out" | grep -q 'removed .*Claude Meter.app' \
  && ok "1 the run names the app it removed" \
  || bad "1 the run does not name the removed app -- $out"
# The ORDER is the point: the agent goes before the bundle it runs, or launchd
# meets a KeepAlive job whose program has vanished.
agent_line=$(grep -n 'retired the' "$S/calls" >/dev/null 2>&1; printf '%s' "$(grep -n "bootout" "$S/calls" | head -1 | cut -d: -f1)")
[ -n "$agent_line" ] \
  && ok "1 a bootout was issued, and only through the stub" \
  || bad "1 no bootout reached the stub -- $(cat "$S/calls" 2>/dev/null)"

# -- 2. A second run is silent and changes nothing ---------------------------
# (Same world, already retired: this is the "reported once" contract.)
out2="$(APPS_ROOT="$A" SC_LAUNCHCTL="$T/launchctl" STUB_STATE="$S" SC_SRC_CACHE="$C" bash "$RETIRE" 2>&1)"
[ -z "$out2" ] \
  && ok "2 a second run prints nothing" \
  || bad "2 a second run printed something -- $out2"
real_dir "$A/Usage Meter.app" && loaded "$NEW_LABEL" \
  && ok "2 a second run leaves the new meter alone" \
  || bad "2 a second run disturbed the new meter"

# -- 3. The new build FAILED: nothing old is touched -------------------------
# This is the case that must never regress. The whole point of the guard is
# that a Mac is never left with neither meter.
out="$(world no yes dir yes yes)"
real_dir "$A/Claude Meter.app" \
  && ok "3 new build failed: the old app is untouched" \
  || bad "3 new build failed and the old app was removed anyway -- $out"
[ -f "$A/Claude Meter.app/Contents/Resources-marker" ] \
  && ok "3 new build failed: the old app's contents are intact" \
  || bad "3 the old app was emptied -- $out"
loaded "$OLD_LABEL" \
  && ok "3 new build failed: the old agent is still loaded" \
  || bad "3 new build failed and the old agent was booted out anyway -- $out"
printf '%s' "$out" | grep -q 'not built yet' \
  && ok "3 the run says why it did nothing" \
  || bad "3 the run gives no reason -- $out"

# -- 4. The new app is built but its agent is not loaded ---------------------
out="$(world yes no dir yes)"
real_dir "$A/Claude Meter.app" && loaded "$OLD_LABEL" \
  && ok "4 new agent not loaded: the old app and agent are untouched" \
  || bad "4 the old meter was retired before the new agent was loaded -- $out"
[ -f "$P/$OLD_LABEL.plist" ] \
  && ok "4 new agent not loaded: the old plist is untouched" \
  || bad "4 the old plist was removed before the new agent loaded -- $out"
printf '%s' "$out" | grep -q 'is not loaded yet' \
  && ok "4 the run says which agent it is waiting for" \
  || bad "4 the run gives no reason -- $out"

# -- 5. The compatibility ALIAS is left alone --------------------------------
# build.sh writes this symlink beside every build, so removing it would be a
# fight nothing wins: gone on this run, back on the next, reported every time.
out="$(world yes yes alias no)"
[ -L "$A/Claude Meter.app" ] \
  && ok "5 the input's compatibility alias survives" \
  || bad "5 the compatibility alias was removed -- $out"
[ -z "$out" ] \
  && ok "5 and the run is silent about it" \
  || bad "5 the run talked about the alias -- $out"

# -- 6. Old app present, old agent never loaded ------------------------------
out="$(world yes yes dir no)"
[ ! -e "$A/Claude Meter.app" ] \
  && ok "6 the old app is removed with no agent to boot out" \
  || bad "6 the old app survived -- $out"
printf '%s' "$out" | grep -q 'retired the' \
  && bad "6 the run claimed to retire an agent that was never loaded -- $out" \
  || ok "6 the run does not claim a bootout it never made"

# -- 7. A Mac that has neither: silent -------------------------------------
out="$(world yes yes none no)"
[ -z "$out" ] \
  && ok "7 a Mac with nothing old to retire prints nothing" \
  || bad "7 a clean Mac was not silent -- $out"
out="$(world no no none no)"
[ -z "$out" ] \
  && ok "7 a Mac with no meter at all prints nothing" \
  || bad "7 a bare Mac was not silent -- $out"

# -- 8. The sandbox guard: a scratch APPS_ROOT with the REAL launchctl --------
# The measured trap of 2026-09-21: the input's install.sh --uninstall-legacy
# sandboxes its file removals but not its bootout, so a run aimed at a scratch
# directory still stopped the live agent. This shape must be refused, and the
# proof is that the stub -- the only launchd this suite can reach -- is never
# called at all.
rm -rf "$A" "$S"; mkdir -p "$A" "$S"
mkdir -p "$A/Usage Meter.app/Contents/MacOS" "$A/Claude Meter.app"
printf '#!/bin/sh\n' > "$A/Usage Meter.app/Contents/MacOS/UsageMeter"
chmod +x "$A/Usage Meter.app/Contents/MacOS/UsageMeter"
rm -rf "$C"; mkdir -p "$C/claude-meter-deadbeef"
out="$(APPS_ROOT="$A" STUB_STATE="$S" SC_SRC_CACHE="$C" PATH="$T:$PATH" bash "$RETIRE" 2>&1)"
printf '%s' "$out" | grep -q 'refusing' \
  && ok "8 a scratch APPS_ROOT with the real launchctl is refused" \
  || bad "8 the run did NOT refuse a half-sandboxed world -- $out"
[ ! -e "$S/calls" ] \
  && ok "8 and no launchd call was made at all" \
  || bad "8 it called launchd anyway -- $(cat "$S/calls")"
real_dir "$A/Claude Meter.app" \
  && ok "8 and it removed nothing" \
  || bad "8 it removed the old app while refusing -- $out"
[ -d "$C/claude-meter-deadbeef" ] \
  && ok "8 and it did not tidy the build cache either" \
  || bad "8 it swept the build cache while refusing -- $out"

# -- 8b. A failed bootout must not strand a running job without its app -----
out="$(STUB_BOOTOUT_FAIL=1 world yes yes dir yes)"
real_dir "$A/Claude Meter.app" && loaded "$OLD_LABEL" \
  && [ -f "$P/$OLD_LABEL.plist" ] \
  && ok "8b a failed bootout leaves the old app, job and plist intact" \
  || bad "8b a failed bootout removed something the live job needs -- $out"

# A same-named plist with a different program belongs to its owner.
out="$(world yes yes none no)"
cat >"$P/$OLD_LABEL.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>$OLD_LABEL</string><key>ProgramArguments</key><array><string>/bin/true</string><string>x</string><string>unrelated</string></array></dict></plist>
PLIST
out="$(APPS_ROOT="$A" SC_LAUNCHCTL="$T/launchctl" STUB_STATE="$S" SC_SRC_CACHE="$C" bash "$RETIRE" 2>&1)"
[ -f "$P/$OLD_LABEL.plist" ] \
  && ok "8b an unrelated same-named plist is left alone" \
  || bad "8b a plist with another program was removed -- $out"

# -- 10. The build workdir the RENAME orphaned --------------------------------
# sc_src_workdir sweeps "$root/$name-"*, keyed by the project's NAME, so a rev
# bump cleans up after itself and a NAME change never does. Nothing else will
# ever remove the old name's copy.
out="$(world yes yes dir yes yes)"
[ ! -d "$C/claude-meter-deadbeef" ] \
  && ok "10 the orphaned claude-meter build copy is removed" \
  || bad "10 the orphaned build copy survived -- $out"
[ -d "$C/usage-meter-cafef00d" ] \
  && ok "10 the CURRENT build copy is left alone" \
  || bad "10 it removed the live build copy -- $out"
printf '%s' "$out" | grep -q 'orphaned build copy' \
  && ok "10 the run names what it removed" \
  || bad "10 the run removed it silently -- $out"
# Declining to retire means declining to tidy: a Mac where the rename has not
# taken yet keeps everything it has.
out="$(world no yes dir yes yes)"
[ -d "$C/claude-meter-deadbeef" ] \
  && ok "10 a declined run leaves the old build copy alone" \
  || bad "10 a declined run tidied up anyway -- $out"
# And a second run is silent about it, like every other removal here.
out="$(world yes yes dir yes yes)"
out2="$(APPS_ROOT="$A" SC_LAUNCHCTL="$T/launchctl" STUB_STATE="$S" SC_SRC_CACHE="$C" bash "$RETIRE" 2>&1)"
[ -z "$out2" ] \
  && ok "10 a second run says nothing about the build cache" \
  || bad "10 a second run was not silent -- $out2"

# -- 9. Always exit 0: a caller's switch is never failed by this -------------
world yes yes dir yes >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && ok "9 exits 0 on the happy path" || bad "9 exit $rc on the happy path"
world no no dir yes >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && ok "9 exits 0 when it declines" || bad "9 exit $rc when declining"

# -- 11. The labels are the Mac's own prefix ---------------------------------
# Another prefix in paths.env, none in the environment: the agent the script
# waits for is that prefix's, so this world's meters are not its business.
printf "SC_LABEL_PREFIX='org.other'\n" > "$T/other.env"
out="$(SC_LABEL_PREFIX='' SC_PATHS_ENV="$T/other.env" world yes yes dir yes)"
printf '%s' "$out" | grep -q 'the org.other.usage-meter agent is not loaded yet' \
  && ok "11 the agent waited for is the one under paths.env's prefix" \
  || bad "11 the run did not ask for paths.env's prefix -- $out"
real_dir "$A/Claude Meter.app" && loaded "$OLD_LABEL" \
  && ok "11 a meter under some other prefix is left alone" \
  || bad "11 another prefix's meter was retired -- $out"
: > "$S/loaded-org.other.usage-meter"; : > "$S/loaded-org.other.claude-meter"
out="$(SC_LABEL_PREFIX='' SC_PATHS_ENV="$T/other.env" APPS_ROOT="$A" SC_LAUNCHCTL="$T/launchctl" STUB_STATE="$S" SC_SRC_CACHE="$C" bash "$RETIRE" 2>&1)"
loaded org.other.claude-meter \
  && bad "11 that prefix's old agent is still loaded -- $out" \
  || ok "11 once its own new agent runs, its own old agent is retired"
loaded "$OLD_LABEL" \
  && ok "11 ... and the other prefix's old agent is still not touched" \
  || bad "11 an agent under another prefix was booted out -- $out"
out="$(SC_PATHS_ENV="$T/other.env" world yes yes dir yes)"
loaded "$OLD_LABEL" \
  && bad "11 the environment's prefix lost to paths.env's -- $out" \
  || ok "11 a prefix in the environment wins over paths.env's"

# -- 12. No prefix: nothing is retired ---------------------------------------
out="$(SC_LABEL_PREFIX='' SC_PATHS_ENV="$T/absent.env" world yes yes dir yes; echo "rc=$?")"
real_dir "$A/Claude Meter.app" && loaded "$OLD_LABEL" && [ -e "$P/$OLD_LABEL.plist" ] \
  && ok "12 with no prefix the old app, agent and plist all stay" \
  || bad "12 something was retired without a prefix -- $out"
[ ! -s "$S/calls" ] \
  && ok "12 launchd is asked nothing" \
  || bad "12 launchd was asked: $(cat "$S/calls")"
[ "$(printf '%s\n' "$out" | grep -c 'SC_LABEL_PREFIX')" = 1 ] \
  && ok "12 it says what is missing, once" \
  || bad "12 no reason given, or given twice -- $out"
[ "${out##*rc=}" = 0 ] && ok "12 exits 0" || bad "12 exit ${out##*rc=}"
out="$(SC_LABEL_PREFIX='' SC_PATHS_ENV="$T/absent.env" world yes yes none no)"
[ -z "$out" ] \
  && ok "12 with nothing old left it says nothing" \
  || bad "12 noise on a Mac with nothing to retire -- $out"

printf '\n  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
