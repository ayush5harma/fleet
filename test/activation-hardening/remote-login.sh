#!/usr/bin/env bash
# sc.features.remoteShell turned OFF must not leave Apple's sshd running
# without the key-only drop-in the toggle rendered (password login on every
# network). The two functions of scripts/lib/activation-root.sh that decide it
# run here against a stand-in launchctl with a state of its own (a file says
# whether sshd is loaded), a stand-in systemsetup and a scratch root state
# directory: nothing asks or changes this Mac's Remote Login.
#
#   bash test/activation-hardening/remote-login.sh
# The ACT_* assignments are read by the sourced library; out by the check strings.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ROOTLIB="$W/scripts/lib/activation-root.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; SKIPPED=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

RS="$T/rootstate"; MARK="$RS/remote-login.managed"; LOADED="$T/sshd.loaded"
mkdir -p "$RS" "$T/stub"
# launchctl: `print` answers from $LOADED; `bootout` unloads unless
# $T/bootout-refused exists; everything is logged.
cat > "$T/stub/launchctl" <<EOF
#!/bin/sh
echo "\$*" >> "$T/launchctl.calls"
case "\$1" in
  print)   [ -e "$LOADED" ] ;;
  bootout) [ -e "$T/bootout-refused" ] && exit 1; rm -f "$LOADED" ;;
  *)       exit 0 ;;
esac
EOF
# systemsetup: turns it off only when $T/systemsetup-works exists.
cat > "$T/stub/systemsetup" <<EOF
#!/bin/sh
echo "\$*" >> "$T/systemsetup.calls"
[ -e "$T/systemsetup-works" ] && rm -f "$LOADED"
exit 0
EOF
chmod +x "$T/stub/launchctl" "$T/stub/systemsetup"

# run <function>: prints the function's output, then "rc=<status>".
run() {
  ( set -eu -o pipefail
    ACT_ROOT_STATE="$RS" ACT_ROOT_STATE_OK="${STATE_OK:-1}" \
      ACT_LAUNCHCTL="$T/stub/launchctl" ACT_SYSTEMSETUP="$T/stub/systemsetup" \
      ACT_PREV_SYSTEM="$T/prev"
    # shellcheck disable=SC1090
    . "$ROOTLIB"
    rc=0; "$1" || rc=$?
    echo "rc=$rc" ) 2>&1
}
NOTED="$RS/remote-login.noted"; DROPIN="$T/prev/etc/ssh/sshd_config.d/100-system-config.conf"
reset() { rm -f "$MARK" "$NOTED" "$LOADED" "$T"/*.calls "$T/bootout-refused" "$T/systemsetup-works"; rm -rf "$T/prev"; }
prev_dropin() { mkdir -p "$(dirname "$DROPIN")"; : > "$DROPIN"; }
called() { grep -q "$2" "$T/$1.calls" 2>/dev/null; }

echo "1. the toggle on leaves a mark"
reset
out=$(run act_remote_login_mark)
check "the mark is written" '[ -e "$MARK" ] && grep -q "rc=0" <<<"$out"'
reset
out=$(STATE_OK=0 run act_remote_login_mark)
check "no usable state directory: no mark, no failure" '[ ! -e "$MARK" ] && grep -q "rc=0" <<<"$out"'

echo "2. the toggle off, on a Mac that was never marked"
reset; : > "$LOADED"
out=$(run act_remote_login_release)
check "Remote Login the owner turned on by hand is left on" '[ -e "$LOADED" ]'
check "... launchd is only asked whether it is loaded" '! grep -qv "^print system/com.openssh.sshd$" "$T/launchctl.calls"'
check "... and the switch does not fail" 'grep -q "rc=0" <<<"$out"'

echo "3. the toggle off, on a marked Mac"
reset; : > "$MARK"; : > "$LOADED"
out=$(run act_remote_login_release)
check "Remote Login is turned off" '[ ! -e "$LOADED" ]'
check "... through launchd: unloaded and recorded disabled" 'called launchctl "^bootout system/com.openssh.sshd" && called launchctl "^disable system/com.openssh.sshd"'
check "... the switch says so" 'grep -q "Remote Login (SSH) turned off" <<<"$out" && grep -q "rc=0" <<<"$out"'
check "... and the mark is gone" '[ ! -e "$MARK" ]'
: > "$LOADED"
out=$(run act_remote_login_release)
check "turned back on by hand afterwards: the next switch leaves it alone" '[ -e "$LOADED" ] && [ "$out" = "rc=0" ]'

reset; : > "$MARK"
out=$(run act_remote_login_release)
check "marked but already off: nothing to do, the mark goes" '[ ! -e "$MARK" ] && [ "$out" = "rc=0" ] && ! called launchctl "^bootout"'

echo "4. launchd refuses"
reset; : > "$MARK"; : > "$LOADED"; : > "$T/bootout-refused"; : > "$T/systemsetup-works"
out=$(run act_remote_login_release)
check "systemsetup is the fallback and turns it off" '[ ! -e "$LOADED" ] && called systemsetup "setremotelogin off" && [ ! -e "$MARK" ]'
reset; : > "$MARK"; : > "$LOADED"; : > "$T/bootout-refused"
out=$(run act_remote_login_release)
check "neither works: a WARNING that names password login" 'grep -q "WARNING: Remote Login (SSH) is still ON" <<<"$out" && grep -q "password logins" <<<"$out"'
check "... the step fails" 'grep -q "rc=1" <<<"$out"'
check "... and the mark stays, so the next switch warns again" '[ -e "$MARK" ]'
out=$(run act_remote_login_release)
check "the next switch does warn again" 'grep -q "still ON" <<<"$out"'

echo "4b. no mark, but the generation being replaced carried the key-only drop-in"
reset; : > "$LOADED"; prev_dropin
out=$(run act_remote_login_release)
check "Remote Login is turned off" '[ ! -e "$LOADED" ] && called launchctl "bootout system/com.openssh.sshd"'
check "and it says so" 'grep -q "Remote Login (SSH) turned off" <<<"$out" && grep -q "rc=0" <<<"$out"'
reset; : > "$LOADED"; prev_dropin; : > "$T/bootout-refused"
out=$(run act_remote_login_release)
check "launchd refuses: it warns and fails" 'grep -q "WARNING: Remote Login (SSH) is still ON" <<<"$out" && grep -q "rc=1" <<<"$out"'
check "and leaves a mark, because the next switch has no drop-in to go by" '[ -e "$MARK" ]'
reset; : > "$LOADED"; prev_dropin
out=$(STATE_OK=0 run act_remote_login_release)
check "no usable state directory: the drop-in is enough to act" '[ ! -e "$LOADED" ] && grep -q "rc=0" <<<"$out"'

echo "4c. neither mark nor drop-in, Remote Login on: told once, never touched"
reset; : > "$LOADED"
out=$(run act_remote_login_release)
check "it is left on" '[ -e "$LOADED" ] && ! called launchctl bootout && ! called systemsetup setremotelogin'
check "it says who is managing it" 'grep -q "NOTE: Remote Login (SSH) is on and sc.features.remoteShell is off" <<<"$out" && grep -q "rc=0" <<<"$out"'
out=$(run act_remote_login_release)
check "the second switch says nothing" '! grep -q "NOTE:" <<<"$out" && [ -e "$LOADED" ]'
reset
out=$(run act_remote_login_release)
check "Remote Login off: nothing to say" '! grep -q "NOTE:" <<<"$out" && grep -q "rc=0" <<<"$out"'
reset; : > "$LOADED"; : > "$MARK"
out=$(run act_remote_login_release); : > "$LOADED"
out=$(run act_remote_login_release)
check "turned off here, then on again by hand: left on, no note" '[ -e "$LOADED" ] && ! grep -q "NOTE:" <<<"$out"'

echo "5. the evaluated activation script, the toggle forced each way"
# Against the EVALUATED configuration, so a refactor that keeps the functions
# and loses the wiring fails here. A git flake sees tracked files only. The
# subcommand is built, as in test/archive-backfill/activation-gate.sh.
NIX_SUB=ev
ERR="$T/nix.err"
# shellcheck disable=SC1091
if ! command -v nix >/dev/null 2>&1 || ! . "$W/test/lib/hosts.sh"; then
  echo "  SKIP  nix or the host registry is not available: the wiring is not checked"; SKIPPED=1
else
  # eval_host <true|false> <attribute expression over the config c>
  eval_host() {
    ( cd "$W" && nix "${NIX_SUB}al" --raw ".#darwinConfigurations.$REG_ANY" --apply "
      c: let c2 = (c.extendModules { modules = [ ({ lib, ... }: { sc.features.remoteShell = lib.mkForce $1; }) ]; }).config; in $2" 2>"$ERR" )
  }
  DROPIN='if c2.environment.etc ? "ssh/sshd_config.d/100-system-config.conf" then "yes" else "no"'
  on_text=$(eval_host true 'c2.system.activationScripts.postActivation.text')
  if [ -z "$on_text" ]; then
    bad "could not evaluate .#darwinConfigurations.$REG_ANY: $(tail -2 "$ERR" | tr '\n' ' ')"
  else
    off_text=$(eval_host false 'c2.system.activationScripts.postActivation.text')
    check "on: the key-only drop-in is rendered" '[ "$(eval_host true "$DROPIN")" = yes ]'
    check "on: the switch leaves the mark and does not release" 'grep -q "^ *act_remote_login_mark$" <<<"$on_text" && ! grep -q "act_remote_login_release" <<<"$on_text"'
    check "off: the drop-in is gone" '[ "$(eval_host false "$DROPIN")" = no ]'
    check "off: the switch releases and does not mark or turn Remote Login on" 'grep -q "act_remote_login_release" <<<"$off_text" && ! grep -q "act_remote_login_mark" <<<"$off_text" && ! grep -q "launchctl enable system/com.openssh.sshd" <<<"$off_text"'
    # The release reads the root state directory act_root_env sets up earlier
    # in the same script: it must come after it.
    env_line=$(grep -n "act_root_env " <<<"$off_text" | head -1 | cut -d: -f1)
    rel_line=$(grep -n "act_remote_login_release" <<<"$off_text" | head -1 | cut -d: -f1)
    check "off: the release runs after the root state directory is set up" '[ -n "$env_line" ] && [ -n "$rel_line" ] && [ "$rel_line" -gt "$env_line" ]'
  fi
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
# The evaluated wiring is half of what this suite asserts: skipped, it exits 77 (a failure still wins).
[ "$FAIL" = 0 ] || exit 1
[ "$SKIPPED" = 0 ] || exit 77
