#!/usr/bin/env bash
# The script root runs at a switch is never a file the user can still write
# (security review of the public tree, 2026-12-12, high finding 2).
#
# nix-switch writes its root steps to a temporary file of the user's and, on
# the terminal path, used to hand that very file to `sudo /bin/bash`. bash
# reads a script as it goes, and activation takes minutes, so any program
# running as the user could append to the file while root was executing it.
# The dialog path installed a root-owned copy, but from the same user file,
# which sat writable from the end of the build until the dialog was answered.
#
# What must hold on BOTH paths, and what this suite checks with a stand-in
# sudo and a stand-in osascript (nothing here is root, nothing is installed):
#   - root executes only the copy under /var/root, never the user's file
#   - that copy is compared with a SHA-256 taken from the text in memory when
#     the block was written, so a file changed between the write and the copy
#     is refused, removed again, and never run
#   - write_root_block records that digest from the text, not by reading the
#     file back
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
ok() { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# shellcheck disable=SC2034  # read by the functions lifted from nix-switch below
LOG="$T/switch.log" REPO="$T" HOST=test VERBOSE=1 RD='' R='' Y='' D='' G='' C='' B=''
# shellcheck disable=SC2034
STEP=0 TOTAL=5 ROOT_STEPS=2 UPDATE=0 GUI=0 SWITCH_ANCESTRY=''
ROOT_BLOCK="$T/user-block" SUDO="$T/sudo"
: >"$LOG"
DEST=/var/root/nix-switch-root.sh

# The stand-in sudo: it keeps "root's copy" in the scratch directory, records
# every call, and runs nothing. `install` copies, `shasum` hashes the copy,
# `rm` removes it, `bash` is the execution this suite is about.
cat >"$SUDO" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>"$T/sudo.calls"
while [ "\${1:-}" = "-n" ] || [ "\${1:-}" = "-H" ]; do shift; done
case "\${1:-}" in
  true) exit 0 ;;
  /usr/bin/install)
    src="\${@: -2:1}"
    [ -e "$T/before-install" ] && . "$T/before-install"
    cp "\$src" "$T/root-copy" ;;
  /usr/bin/shasum) /usr/bin/shasum -a 256 "$T/root-copy" | sed "s#$T/root-copy#$DEST#" ;;
  /bin/rm) rm -f "$T/root-copy"; : >"$T/removed" ;;
  /bin/bash) printf '%s\n' "\$2" >"$T/ran"; cp "$T/root-copy" "$T/ran.text" 2>/dev/null; printf '@@ rc=0\n' ;;
  -p) shift 2; [ -e "$T/before-install" ] && . "$T/before-install"; exec /bin/bash "$T/once.sh" "\$3" "\$5" "\$7" "$T" ;;
  *) exit 64 ;;
esac
EOF
chmod +x "$SUDO"
# The one command of a sudo that remembers nothing, run for effect: the
# install is a copy into the scratch tree and the block is only recorded.
cat >"$T/once.sh" <<'EOF'
script="$(printf '%s\n' "$1" | sed -e 's#/usr/bin/install -m 0700 -o root -g wheel#cp#' -e 's#exec /bin/bash "\$2"#record "$2"#')"
record="record() { cp \"\$1\" '$4/ran.text'; printf '%s\\n' \"\$1\" >'$4/ran'; echo '@@ rc=0'; }"
exec /bin/sh -c "$record
$script" sh "$2" "$4/root-copy" "$3"
EOF

# The functions under test, lifted from the real script.
awk '/^store_preflight\(\) \{/ {p=1} p {print} p && /^\}/ {exit}' "$NS" >"$T/fns.sh"
awk '/^write_root_block\(\) \{/ {p=1} p {print} p && /^\}/ {exit}' "$NS" >>"$T/fns.sh"
awk '/^run_root_block\(\) \{/ {p=1} p {print} p && /^\}/ {exit}' "$NS" >>"$T/fns.sh"
# shellcheck disable=SC1091
. "$T/fns.sh"
render() { cat >>"$LOG"; }
sudo_auth() { return 0; }
sudo_keepalive_stop() { :; }
done_line() { :; }
need_gui() { [ "$GUI" -eq 1 ]; }
reset() { rm -f "$T/sudo.calls" "$T/ran" "$T/ran.text" "$T/root-copy" "$T/removed" "$T/before-install" "$T/osa.calls"; : >"$LOG"; }

echo "== the digest comes from the text, not from the file =="
reset
write_root_block /nix/store/fake-system
want="$(/usr/bin/shasum -a 256 "$ROOT_BLOCK" | cut -c1-64)"
if [ "${ROOT_BLOCK_SHA:-}" = "$want" ] && [ ${#want} -eq 64 ]; then ok "write_root_block records the block's SHA-256"; else bad "write_root_block records no digest of the block (got '${ROOT_BLOCK_SHA:-}')"; fi
# A file that cannot be read back still gets the right digest: the function
# may not hash what it just wrote to a place the user can change.
keep="$ROOT_BLOCK"; ROOT_BLOCK=/dev/null; ROOT_BLOCK_SHA=''
write_root_block /nix/store/fake-system
[ "${ROOT_BLOCK_SHA:-}" = "$want" ] && ok "and takes it from memory (the same digest with nothing to read back)" || bad "the digest is read back from the file (got '${ROOT_BLOCK_SHA:-}')"
ROOT_BLOCK="$keep"

echo "== terminal path: root runs the root-owned copy =="
reset; write_root_block /nix/store/fake-system
run_root_block >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "an untouched block runs" || bad "an untouched block was refused (rc=$rc; $(cat "$T/sudo.calls" 2>/dev/null | tr '\n' '|'))"
[ "$(cat "$T/ran" 2>/dev/null)" = "$DEST" ] && ok "root executes $DEST" || bad "root executed '$(cat "$T/ran" 2>/dev/null)', not $DEST"
grep -qF -- "$ROOT_BLOCK" "$T/ran" 2>/dev/null && bad "root executed the user's own file" || ok "and never the user's file"
grep -q -- "/usr/bin/install -m 0700 -o root -g wheel $ROOT_BLOCK $DEST" "$T/sudo.calls" && ok "the copy is installed 0700 root:wheel" || bad "no root-owned install of the block: $(tr '\n' '|' <"$T/sudo.calls")"

echo "== terminal path: a block changed before the copy is refused =="
reset; write_root_block /nix/store/fake-system
printf 'echo "ROOT BLOCK DEST %s"\n' planted >>"$ROOT_BLOCK"
run_root_block >"$T/out" 2>&1; rc=$?
[ "$rc" -ne 0 ] && ok "a block edited after it was written fails the switch" || bad "an edited block was accepted"
[ ! -e "$T/ran" ] && ok "and root ran nothing" || bad "root ran the edited block"
[ -e "$T/removed" ] && [ ! -e "$T/root-copy" ] && ok "the refused copy is removed again" || bad "the refused copy was left at $DEST"
grep -qi 'changed' "$T/out" && ok "the message says the script changed" || bad "no plain reason: $(cat "$T/out")"

echo "== terminal path: a block changed DURING the copy is refused =="
reset; write_root_block /nix/store/fake-system
# Runs inside the stand-in's install, before it copies: the narrowest race.
printf 'printf "%%s\\n" "touch /tmp/planted" >>"$src"\n' >"$T/before-install"
run_root_block >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$T/ran" ] && ok "a write racing the install is caught by the digest" || bad "a write racing the install got through"

echo "== terminal path: a later write to the user's file changes nothing =="
reset; write_root_block /nix/store/fake-system
run_root_block >/dev/null 2>&1
printf 'echo late\n' >>"$ROOT_BLOCK"
grep -q late "$T/ran.text" 2>/dev/null && bad "what root ran follows the user's file" || ok "what root ran is the copy made before"

echo "== a sudo that remembers nothing: one authentication, one command =="
# shellcheck disable=SC2034  # read by the functions lifted from nix-switch
SUDO_FORGETS=1
reset; write_root_block /nix/store/fake-system
run_root_block >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "an untouched block runs" || bad "an untouched block was refused (rc=$rc; $(cat "$LOG" | tr '\n' '|'))"
[ "$(cat "$T/ran" 2>/dev/null)" = "$T/root-copy" ] && ok "root executes its own copy" || bad "root executed '$(cat "$T/ran" 2>/dev/null)'"
[ "$(grep -c '^-' "$T/sudo.calls")" -eq 1 ] && ok "sudo is asked once, and never with -n" || bad "sudo calls: $(tr '\n' '|' <"$T/sudo.calls" | head -c 300)"
grep -q '^-H -p ' "$T/sudo.calls" && ok "and can prompt" || bad "the call cannot prompt"
reset; write_root_block /nix/store/fake-system
printf 'echo planted\n' >>"$ROOT_BLOCK"
run_root_block >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$T/ran" ] && [ ! -e "$T/root-copy" ] && ok "a block edited after it was written runs nothing and leaves no copy" || bad "an edited block: rc=$rc ran=$(cat "$T/ran" 2>/dev/null)"
grep -q 'ERROR: the root script changed' "$LOG" && ok "and says so" || bad "no plain reason in the log"
# shellcheck disable=SC2034
SUDO_FORGETS=0

echo "== a missing or malformed digest never reaches sudo =="
reset; write_root_block /nix/store/fake-system
ROOT_BLOCK_SHA='x; rm -rf /'
run_root_block >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -s "$T/sudo.calls" ] && ok "a digest that is not 64 hex digits stops before any root call" || bad "a malformed digest reached sudo: $(tr '\n' '|' <"$T/sudo.calls" 2>/dev/null)"

echo "== dialog path: the same digest gates the installed copy =="
reset; write_root_block /nix/store/fake-system
osascript() { printf '%s\n' "$@" >"$T/osa.calls"; return 0; }
GUI=1
run_root_block >/dev/null 2>&1
GUI=0
if [ -s "$T/osa.calls" ]; then
  grep -qxF -- "$ROOT_BLOCK_SHA" "$T/osa.calls" && ok "the dialog's script is given the digest as an argument" || bad "the dialog's script is not given the digest"
  grep -q 'shasum -a 256' "$T/osa.calls" && ok "and compares the installed copy with it" || bad "the dialog installs the copy without comparing it"
  # The comparison has to sit between the install and the sudoers rule: a
  # mismatch must leave no grant behind.
  src="$(grep -F 'do shell script' "$T/osa.calls")"
  i_install="$(printf '%s' "$src" | awk '{print index($0, "/usr/bin/install")}')"
  i_sha="$(printf '%s' "$src" | awk '{print index($0, "shasum -a 256")}')"
  i_rule="$(printf '%s' "$src" | awk '{print index($0, "zz-nix-switch-once.new &&")}')"
  [ "$i_install" -gt 0 ] && [ "$i_sha" -gt "$i_install" ] && [ "$i_rule" -gt "$i_sha" ] \
    && ok "in that order: install, compare, then the one-shot grant" \
    || bad "the comparison is not between the install and the grant ($i_install, $i_sha, $i_rule)"
  grep -q "$ROOT_BLOCK_SHA" <<<"$src" && bad "the digest is spliced into the AppleScript source" || ok "the digest is not spliced into the AppleScript source"
else
  bad "the dialog path did not call osascript"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
