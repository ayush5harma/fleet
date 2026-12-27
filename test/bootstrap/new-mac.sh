#!/usr/bin/env bash
# bootstrap.sh on a Mac its registry does not declare: the chooser route,
# offline. The script runs whole, with a scratch HOME whose ~/.local/bin
# (first on the PATH bootstrap.sh builds) holds stand-ins for scutil, nix and
# sudo: `nix run <fleet>#init` runs this checkout's fleet-init against the
# fixture catalogue of test/fleet-init, and `sudo ... darwin-rebuild switch`
# is only recorded. Nothing is installed, switched or signed into.
#
#   bash test/bootstrap/new-mac.sh
#
# Covers: unattended with BOOTSTRAP_PRESET/_ENABLE/_DISABLE/_SKIP_APPS and no
# terminal; --init; the owner's path untouched for a declared name (the same
# refusal without a terminal as before, choices in the environment or not);
# and the interactive 'new' at the host prompt, through a real pty.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BS="$W/scripts/bootstrap.sh"
CAT="$W/test/fleet-init/catalogue.json"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in output)"; printf '%s\n' "$2" | tail -12 | sed 's/^/        | /' ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 ('$3' is in output)" ;; *) ok "$1" ;; esac; }
. "$W/test/lib/hosts.sh"

# A scratch home per case; NAME is what scutil answers for all three records.
mkhome() {  # mkhome DIR NAME
  local h=$1 bin="$1/.local/bin"
  mkdir -p "$bin"
  printf '[user]\n\tname = Test\n\temail = owner@example.com\n' >"$h/.gitconfig"
  cat >"$bin/scutil" <<EOF
#!/bin/sh
[ "\$1" = --get ] && { echo "$2"; exit 0; }
exit 1
EOF
  # nix: `run <ref>#init -- ARGS` is fleet-init with the fixture; anything
  # else is recorded. sudo: recorded, never run.
  cat >"$bin/nix" <<EOF
#!/bin/bash
printf 'nix %s\n' "\$*" >>"$h/calls"
while [ "\$#" -gt 0 ] && [ "\$1" != run ]; do shift; done
[ "\${1:-}" = run ] || exit 0
ref=\$2; shift 2; [ "\${1:-}" = -- ] && shift
case "\$ref" in
  *#init) exec /bin/bash "$W/scripts/fleet-init.sh" --catalogue "$CAT" --email owner@example.com --name "Test Owner" "\$@" ;;
esac
exit 0
EOF
  cat >"$bin/sudo" <<EOF
#!/bin/sh
printf 'sudo %s\n' "\$*" >>"$h/calls"
EOF
  chmod +x "$bin/scutil" "$bin/nix" "$bin/sudo"
}
# bootstrap.sh with the scratch home and nothing of the account's own. The
# Nix profile script would put the real nix ahead of the stand-in.
bs() {  # bs HOME ARGS...: no terminal on stdin
  local h=$1; shift
  env -i HOME="$h" USER="$(id -un)" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    GIT_CONFIG_GLOBAL="$h/.gitconfig" GIT_CONFIG_NOSYSTEM=1 __ETC_PROFILE_NIX_SOURCED=1 \
    BOOTSTRAP_HANDOVER_WAIT=1 "${ENVS[@]}" /bin/bash "$BS" "$@" </dev/null 2>&1
}

echo "== unattended: an undeclared Mac with a preset in the environment =="
H="$T/u1"; mkhome "$H" "Test Mac"
ENVS=(BOOTSTRAP_PRESET=minimal BOOTSTRAP_ENABLE=tailscale BOOTSTRAP_DISABLE=watchIdSudo "BOOTSTRAP_SKIP_APPS=Firefox,Visual Studio Code")
out=$(bs "$H"); rc=$?
[ -z "${VERBOSE:-}" ] || printf '%s\n' "$out" | sed 's/^/        | /'
is "exit 0" "$rc" "0"
says "the chooser route" "$out" "A Mac of your own: Test-Mac"
saysnt "not the owner's hand-over" "$out" "One hand-over"
saysnt "not the account check" "$out" "macOS account short name"
F="$H/Github/my-macs/hosts/Test-Mac/default.nix"
[ -f "$F" ] && ok "flake written at ~/Github/my-macs" || bad "flake written at ~/Github/my-macs"
grep -q 'sc.features.tailscale = true;' "$F" && ok "BOOTSTRAP_ENABLE applied" || bad "BOOTSTRAP_ENABLE applied"
grep -q 'sc.features.watchIdSudo = false;' "$F" && ok "BOOTSTRAP_DISABLE applied" || bad "BOOTSTRAP_DISABLE applied"
grep -q 'sc.features.appInstallers = false;' "$F" && ! grep -q 'sc.features.codexCli' "$F" && ok "the preset applied" || bad "the preset applied"
grep -q 'sc.apps.skip = \[ "Firefox" "Visual Studio Code" "Zoom" \];' "$F" && ok "BOOTSTRAP_SKIP_APPS applied" || bad "BOOTSTRAP_SKIP_APPS applied"
grep -q 'inputs.fleet.url = "github:ayush5harma/fleet";' "$H/Github/my-macs/flake.nix" && ok "the default fleet" || bad "the default fleet"
calls=$(cat "$H/calls" 2>/dev/null)
says "fleet-init through nix run" "$calls" "run github:ayush5harma/fleet#init -- --dir $H/Github/my-macs --host Test-Mac --fleet github:ayush5harma/fleet --yes --preset minimal"
# The user's own flake's darwin-rebuild: fleet at the revision ITS lock pins.
says "the first switch, through sudo, from the user's flake" "$calls" "sudo /"
says "  ... its own darwin-rebuild app" "$calls" "run $H/Github/my-macs#darwin-rebuild -- switch --flake $H/Github/my-macs#Test-Mac"
says "the switch's wall time is printed" "$out" "BOOTSTRAP_FIRST_SWITCH_SECONDS="
# Order: fleet-init, then the lock as the user (never under sudo), then sudo.
first() { grep -n "$1" "$H/calls" | head -1 | cut -d: -f1; }
li=$(first '#init'); ll=$(grep -n '^nix .*flake lock' "$H/calls" | tail -1 | cut -d: -f1); ls_=$(first '^sudo ')
[ -n "$li" ] && [ -n "$ll" ] && [ -n "$ls_" ] && [ "$li" -lt "$ll" ] && [ "$ll" -lt "$ls_" ] \
  && ok "fleet-init, then the lock as the user, then the switch" || bad "fleet-init, then the lock as the user, then the switch ($li $ll $ls_)"
saysnt "the lock never under sudo" "$(grep '^sudo ' "$H/calls")" "flake lock"

echo "== unattended: BOOTSTRAP_FLEET, _FLAKE_DIR and _HOSTNAME =="
H="$T/u2"; mkhome "$H" "Test Mac"
ENVS=(BOOTSTRAP_PRESET=everything BOOTSTRAP_FLEET=path:/tmp/fleet-under-test "BOOTSTRAP_FLAKE_DIR=$H/elsewhere" BOOTSTRAP_HOSTNAME=ci_box)
out=$(bs "$H"); rc=$?
is "exit 0" "$rc" "0"
[ -f "$H/elsewhere/hosts/ci-box/default.nix" ] && ok "dir and sanitised host" || bad "dir and sanitised host"
grep -q 'inputs.fleet.url = "path:/tmp/fleet-under-test";' "$H/elsewhere/flake.nix" && ok "the fleet under test" || bad "the fleet under test"
says "fleet-init came from it" "$(cat "$H/calls")" "run path:/tmp/fleet-under-test#init"
says "the switch is the new flake's" "$(cat "$H/calls")" "run $H/elsewhere#darwin-rebuild -- switch --flake $H/elsewhere#ci-box"

echo "== an unknown feature stops before any switch =="
H="$T/u3"; mkhome "$H" "Test Mac"
ENVS=(BOOTSTRAP_ENABLE=nosuch)
out=$(bs "$H"); rc=$?
is "exit 1" "$rc" "1"
says "fleet-init names it" "$out" "unknown feature(s): nosuch"
says "and nothing was switched" "$out" "nothing has been switched"
saysnt "no sudo" "$(cat "$H/calls")" "sudo"

echo "== --init without a terminal or a choice =="
H="$T/u4"; mkhome "$H" "Test Mac"
ENVS=(BOOTSTRAP_X=1)
out=$(bs "$H" --init); rc=$?
is "exit 1" "$rc" "1"
says "it says how to choose unattended" "$out" "BOOTSTRAP_PRESET=minimal|recommended|everything"
[ -e "$H/calls" ] && bad "nothing ran" || ok "nothing ran"

echo "== the owner's path, unchanged, for a declared name =="
if [ -n "${REG_ANY:-}" ]; then
  H="$T/o1"; mkhome "$H" "$REG_ANY"
  ENVS=(BOOTSTRAP_PRESET=minimal)
  out=$(bs "$H"); rc=$?
  is "with a preset in the environment: exit 1" "$rc" "1"
  is "the same refusal as before" "$out" "bootstrap needs an interactive terminal"
  [ -e "$H/calls" ] && bad "no chooser" || ok "no chooser"
  ENVS=(BOOTSTRAP_X=1)
  out=$(bs "$H"); rc=$?
  is "without: the same refusal" "$out" "bootstrap needs an interactive terminal"
else
  bad "no declared host to test with (test/lib/hosts.sh)"
fi

echo "== an undeclared name, no choice, no terminal: as before =="
H="$T/o2"; mkhome "$H" "Test Mac"
ENVS=(BOOTSTRAP_X=1)
out=$(bs "$H"); rc=$?
is "exit 1" "$rc" "1"
is "the same refusal" "$out" "bootstrap needs an interactive terminal"

echo "== interactive: 'new' at the host prompt, then fleet-init's menu =="
H="$T/i1"; mkhome "$H" "Test Mac"
# A real pty: bootstrap refuses without one. The answers: 'new' at the host
# prompt, then fleet-init's (an empty preset start of `recommended`, toggle
# tailscale on, "yes" to its caution, Return to write).
cat >"$T/pty.py" <<'PY'
import os, pty, signal, sys, time, select
home, bs, last = sys.argv[1], sys.argv[2], sys.argv[3]
env = {"HOME": home, "USER": os.environ.get("USER", ""), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
       "GIT_CONFIG_GLOBAL": home + "/.gitconfig", "GIT_CONFIG_NOSYSTEM": "1",
       "__ETC_PROFILE_NIX_SOURCED": "1", "BOOTSTRAP_HANDOVER_WAIT": "1", "BOOTSTRAP_UNATTENDED": "1"}
pid, fd = pty.fork()
if pid == 0:
    # A suite run in the background inherits SIGINT ignored, and a program born
    # ignoring it never sees the Ctrl-C below (hung a run, 2026-12-27).
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    os.execve("/bin/bash", ["/bin/bash", bs], env)
out = b""
def read_some():
    global out
    r, _, _ = select.select([fd], [], [], 0.5)
    if not r: return True
    try: d = os.read(fd, 65536)
    except OSError: return False
    if not d: return False
    out += d
    return True
def wait_count(token, n, limit=60):
    end = time.time() + limit
    while out.count(token) < n and time.time() < end:
        if not read_some(): break
    return out.count(token) >= n
# (prompt, how many times it must have appeared, the answer)
for token, n, answer in [(b"Host name:", 1, "new"), (b"Return to write", 1, "7"), (b"Type yes", 1, "yes"), (b"Return to write", 2, "")]:
    if not wait_count(token, n): break
    os.write(fd, (answer + "\n").encode())
# The pause before the first switch: Return goes on, Ctrl-C stops there.
if wait_count(b"Return to make the first switch", 1):
    os.write(fd, b"\x03" if last == "stop" else b"\n")
end = time.time() + 60
while time.time() < end and read_some():
    pass
# Never wait for a bootstrap that did not stop: say so instead.
end = time.time() + 5
done, status = os.waitpid(pid, os.WNOHANG)
while not done and time.time() < end:
    time.sleep(0.1); done, status = os.waitpid(pid, os.WNOHANG)
if not done:
    os.kill(pid, signal.SIGKILL); os.waitpid(pid, 0)
    print("bootstrap was still running and had to be killed"); sys.exit(0 if last == "stop" else 1)
sys.stdout.write(out.decode("utf-8", "replace"))
sys.exit(os.waitstatus_to_exitcode(status))
PY
out=$(/usr/bin/python3 -I "$T/pty.py" "$H" "$BS" go); rc=$?
is "exit 0" "$rc" "0"
says "the prompt offers a Mac of one's own" "$out" "type 'new' to make this a Mac of your own"
says "then the chooser route" "$out" "A Mac of your own: Test-Mac"
says "fleet-init's menu" "$out" "fleet-init: what Test-Mac gets"
saysnt "not the account check" "$out" "macOS account short name"
F="$H/Github/my-macs/hosts/Test-Mac/default.nix"
grep -q 'sc.features.tailscale = true;' "$F" 2>/dev/null && ok "the toggle written" || bad "the toggle written"
grep -q 'sc.features.codexCli = true;' "$F" 2>/dev/null && ok "recommended as the start" || bad "recommended as the start"
says "it waits before the first switch" "$out" "labelPrefix is meant to be kept for good"
says "then the switch" "$(cat "$H/calls" 2>/dev/null)" "switch --flake $H/Github/my-macs#Test-Mac"

echo "== interactive: Ctrl-C at that pause =="
H="$T/i2"; mkhome "$H" "Test Mac"
out=$(/usr/bin/python3 -I "$T/pty.py" "$H" "$BS" stop); rc=$?
[ "$rc" -ne 0 ] && ok "not a success" || bad "not a success (exit 0)"
[ -f "$H/Github/my-macs/owner.nix" ] && ok "the settings are written, to be corrected" || bad "the settings are written"
saysnt "nothing is switched" "$(cat "$H/calls" 2>/dev/null)" "darwin-rebuild"

echo
echo "bootstrap new-mac: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
