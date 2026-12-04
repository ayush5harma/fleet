#!/usr/bin/env bash
#
# scripts/uv-tools-reclaim-root.sh: the switch's root step that removes the
# bytecode caches a `sudo` run of a uv tool left owned by root (2026-12-01: 51
# root-owned __pycache__ entries on the personal Mac blocked every pymobiledevice3
# reinstall for nine days, because the user-side repair in tools-update asks
# `sudo -n` and a switch authenticated through the dialog has no sudo ticket).
#
# A test cannot create a file another user owns, so the script's seam is
# used: with UV_RECLAIM_TEST_GROUP set, "another user's" means "of that
# group", and the fixtures mark entries with chgrp to a second group this
# user is in. Section 9 runs the real predicate by naming a user who owns
# nothing here. The deletions are real; everything lives in a scratch
# directory and nothing touches ~/.local/share/uv.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
REPO="$PWD"
RR="$REPO/scripts/uv-tools-reclaim-root.sh"

SCR="$(mktemp -d "${TMPDIR:-/tmp}/uv-reclaim-root.XXXXXX")"
[ -n "$SCR" ] && [ -d "$SCR" ] || exit 1
trap 'rm -rf "$SCR"' EXIT
ME="$(/usr/bin/id -un)"

fails=0; passes=0
ok()   { passes=$((passes + 1)); printf '  ok    %s\n' "$1"; }
fail() { fails=$((fails + 1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; }
gone()  { [ ! -e "$2" ] && [ ! -L "$2" ] && ok "$1" || fail "$1 (still there: $2)"; }
there() { { [ -e "$2" ] || [ -L "$2" ]; } && ok "$1" || fail "$1 (missing: $2)"; }

# A group this user is in that is not the one new files get.
MINE="$(/usr/bin/stat -f %Sg "$SCR")"
G=""
for g in $(/usr/bin/id -Gn); do
  [ "$g" = "$MINE" ] && continue
  if : > "$SCR/probe" && /usr/bin/chgrp "$g" "$SCR/probe" 2>/dev/null; then G="$g"; break; fi
done
rm -f "$SCR/probe"
if [ -z "$G" ]; then
  echo "  FAIL  this user is in no second group, so no fixture can be marked"
  echo; echo "0 passed, 1 failed"; exit 1
fi

H="$SCR/home"; T="$H/.local/share/uv/tools"
SP="$T/pymobiledevice3/lib/python3.13/site-packages"
mkenv() {
  rm -rf "$H" "$SCR/outside" "$SCR/outside.d" "$SCR/elsewhere"
  mkdir -p "$SP/uvicorn/__pycache__" "$SP/my pkg/__pycache__"
  : > "$SP/uvicorn/main.py"
  : > "$SP/uvicorn/__pycache__/main.cpython-313.pyc"
  : > "$SP/uvicorn/__pycache__/main.cpython-313.pyc.4502345"
  : > "$SP/my pkg/__pycache__/a b.cpython-313.pyc"
}
mark() { /usr/bin/chgrp -h "$G" "$@"; }   # "root wrote this"
markcaches() {
  mark "$SP/uvicorn/__pycache__" "$SP/uvicorn/__pycache__/main.cpython-313.pyc" \
       "$SP/uvicorn/__pycache__/main.cpython-313.pyc.4502345" \
       "$SP/my pkg/__pycache__" "$SP/my pkg/__pycache__/a b.cpython-313.pyc"
}
# run [user]: the step as activation calls it (user, then home), with the seam.
run() { UV_RECLAIM_TEST_GROUP="$G" /bin/bash "$RR" "${1:-$ME}" "$H"; }

echo "1. a tree with nothing of another user's: silent, nothing removed"
mkenv
out="$(run 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "silent, exit 0" || fail "rc=$rc out=$out"
there "the user's own cache stays" "$SP/uvicorn/__pycache__/main.cpython-313.pyc"

echo "2. the caches another user wrote are removed, nothing else"
mkenv; markcaches
out="$(run 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && ok "exit 0" || fail "rc=$rc" "$out"
gone "the cache directory" "$SP/uvicorn/__pycache__"
gone "a name with spaces" "$SP/my pkg/__pycache__"
there "the source beside it" "$SP/uvicorn/main.py"
there "the package directory" "$SP/my pkg"
printf '%s' "$out" | grep -q "removed 5 bytecode cache entries" && ok "one line says how many (5)" || fail "no line" "$out"
printf '%s' "$out" | grep -q WARNING && fail "no warning on a clean repair" "$out" || ok "no warning"
out="$(run 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "a second run is silent" || fail "rc=$rc out=$out"

echo "3. what is not a cache is left, named, and the step is recorded"
mkenv; markcaches
: > "$T/pymobiledevice3/uv-receipt.toml"; mark "$T/pymobiledevice3/uv-receipt.toml"
out="$(run 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && ok "exit 1, so act_run records it for pending" || fail "rc=$rc"
there "the file stays" "$T/pymobiledevice3/uv-receipt.toml"
gone "the caches still went in the same run" "$SP/uvicorn/__pycache__"
printf '%s' "$out" | grep -q "WARNING: 1 entries .*uv-receipt.toml" && ok "a WARNING counts and names it" || fail "no warning" "$out"
printf '%s' "$out" | grep -q "sudo chown -R $ME '$T'" && ok "with what to run after a look" || fail "no command" "$out"

echo "4. a hard link costs a name, never the file behind it"
mkenv; printf 'keep\n' > "$SCR/outside"
ln "$SCR/outside" "$SP/uvicorn/linked.pyc"; mark "$SP/uvicorn/linked.pyc"
out="$(run 2>&1)"
gone "the name in the tree" "$SP/uvicorn/linked.pyc"
[ "$(cat "$SCR/outside" 2>/dev/null)" = keep ] && ok "the file outside is whole" || fail "the file outside changed"

echo "5. links are never followed out of the tree"
mkenv; mkdir -p "$SCR/outside.d/__pycache__"; : > "$SCR/outside.d/__pycache__/y.pyc"
mark "$SCR/outside.d/__pycache__" "$SCR/outside.d/__pycache__/y.pyc"
ln -s "$SCR/outside.d" "$SP/linkpkg"
ln -s "$SCR/outside.d" "$SP/uvicorn/__pycache__/odd.pyc"; mark "$SP/uvicorn/__pycache__/odd.pyc"
markcaches
out="$(run 2>&1)"
there "a cache behind a linked package directory" "$SCR/outside.d/__pycache__/y.pyc"
gone "a link that carries a cache name goes, the link only" "$SP/uvicorn/__pycache__"
there "its target stays" "$SCR/outside.d"

echo "6. a link anywhere in the path: nothing is walked"
mkenv; markcaches
mv "$H/.local" "$SCR/elsewhere"; ln -s "$SCR/elsewhere" "$H/.local"
out="$(run 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "the home's .local is a link: silent, exit 0" || fail "rc=$rc out=$out"
there "and nothing behind it was removed" "$SCR/elsewhere/share/uv/tools/pymobiledevice3/lib/python3.13/site-packages/uvicorn/__pycache__"
rm -f "$H/.local"; mv "$SCR/elsewhere" "$H/.local"
mv "$T" "$SCR/elsewhere"; ln -s "$SCR/elsewhere" "$T"
out="$(run 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "the tool directory is a link: silent, exit 0" || fail "rc=$rc out=$out"
there "and nothing behind it was removed" "$SCR/elsewhere/pymobiledevice3/lib/python3.13/site-packages/uvicorn/__pycache__"

echo "7. arguments that are not a user and a home do nothing"
mkenv; markcaches
for case_ in "|$H" "root|$H" "a b|$H" "$ME|relative/home" "$ME|"; do
  u="${case_%%|*}"; h="${case_#*|}"
  out="$(UV_RECLAIM_TEST_GROUP="$G" /bin/bash "$RR" "$u" "$h" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] && [ -d "$SP/uvicorn/__pycache__" ] \
    && ok "user '$u' home '${h#"$SCR"/}': exit 0, nothing removed" || fail "user '$u' home '$h': rc=$rc out=$out"
done
out="$(UV_RECLAIM_TEST_GROUP="$G" /bin/bash "$RR" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "no arguments: exit 0" || fail "rc=$rc out=$out"

echo "8. no tool directory is not an error"
rm -rf "$H"; mkdir -p "$H"
out="$(run 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "silent, exit 0" || fail "rc=$rc out=$out"

echo "9. the real test, ownership: for a user who owns nothing here every entry is another's"
mkenv
out="$(/bin/bash "$RR" nobody "$H" 2>&1)"; rc=$?
gone "the caches go" "$SP/uvicorn/__pycache__"
there "the sources stay" "$SP/uvicorn/main.py"
[ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "WARNING" && ok "and what is left is reported, exit 1" || fail "rc=$rc" "$out"
mkenv
out="$(/bin/bash "$RR" "$ME" "$H" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && [ -d "$SP/uvicorn/__pycache__" ] && ok "for the owner nothing is another's: silent, caches kept" || fail "rc=$rc out=$out"

echo "10. the script and its wiring"
grep -q -- '-exec\|/chown\|^ *chown' <(grep -v '^#' "$RR") && fail "the step runs a command on a path it found (the race the review refused)" || ok "no chown and no -exec: removal is find's own -delete"
grep -q 'actRun "uv-tools-reclaim"' "$REPO/hosts/common/activation.nix" && ok "the root block of activation runs it" || fail "not in hosts/common/activation.nix"
grep -q "^uv-tools-reclaim	optional	" "$REPO/scripts/lib/activation-steps.tsv" && ok "an optional step in the table" || fail "not in activation-steps.tsv"
TU="$REPO/scripts/tools-update.sh"
ln_exp="$(grep -n '^  export UV_COMPILE_BYTECODE=1' "$TU" | head -1 | cut -d: -f1)"
ln_first="$(grep -n 'uv tool \(install\|upgrade\) ' "$TU" | grep -v '^[0-9]*:#' | head -1 | cut -d: -f1)"
ln_last="$(grep -n 'uv tool \(install\|upgrade\) ' "$TU" | grep -v '^[0-9]*:#' | tail -1 | cut -d: -f1)"
ln_unset="$(grep -n '^unset UV_COMPILE_BYTECODE' "$TU" | head -1 | cut -d: -f1)"
[ -n "$ln_exp" ] && [ -n "$ln_first" ] && [ "$ln_exp" -lt "$ln_first" ] \
  && ok "tools-update compiles bytecode for every uv tool it installs or upgrades" \
  || fail "UV_COMPILE_BYTECODE=1 is not exported before the first uv tool install or upgrade (export at ${ln_exp:-none}, first uv at ${ln_first:-none})"
[ -n "$ln_unset" ] && [ -n "$ln_last" ] && [ "$ln_unset" -gt "$ln_last" ] \
  && ok "and stops there, so the side-project builds further down are not changed" \
  || fail "UV_COMPILE_BYTECODE is not unset after the last uv tool command (unset at ${ln_unset:-none}, last uv at ${ln_last:-none})"

echo
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
