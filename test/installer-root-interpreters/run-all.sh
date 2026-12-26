#!/usr/bin/env bash
# install-apps.sh runs as root during a switch. It must not hand control to an
# interpreter, or source a library, from a place the user (or an administrator)
# can write (security audit 15, 2026-12-12):
#
#   1. the re-exec under bash 4+ used to try /opt/homebrew/bin/bash, and the
#      library lookup fell back to a clone under $HOME;
#   2. the Parallels bundle rename ran `/usr/bin/python3 -c os.rename`, which
#      on a Mac without the Command Line Tools is a stub that opens an install
#      dialog and otherwise loads the invoking user's site configuration.
#
#   bash test/installer-root-interpreters/run-all.sh
#
# Nothing here is root. INSTALL_APPS_STRICT_PATHS=1 puts the script in the
# mode a root run is in (it can only tighten), and INSTALL_APPS_FS_ROOT, which
# a root run ignores, moves the absolute candidate paths into a scratch tree
# so that "/opt/homebrew/bin/bash" can be a stub this suite can see run or not.
# shellcheck disable=SC2034  # globals read by eval-ed functions
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; SKIPPED=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

# The re-exec only happens under bash 3.2, which macOS ships at /bin/bash.
OLD_BASH=/bin/bash
[ "$("$OLD_BASH" -c 'echo ${BASH_VERSINFO[0]}')" -lt 4 ] || { echo "SKIP: /bin/bash is not 3.2 here"; exit 77; }

echo "== 1. the re-exec under bash 4+"
FS="$T/fs"; mkdir -p "$FS/opt/homebrew/bin" "$FS/run/current-system/sw/bin" "$FS/etc/profiles/per-user/tester/bin"
stub() {  # stub <path>: a "bash 4+" that only says it ran
  printf '#!/bin/sh\necho "RAN %s"\nexit 0\n' "$1" > "$1"; chmod +x "$1"
}
run_head() {  # run_head <env...>: the script's first lines under bash 3.2, nothing else
  env -u INSTALL_APPS_BASH_REEXEC USER=tester INSTALL_APPS_FS_ROOT="$FS" "$@" "$OLD_BASH" "$ROOT/scripts/install-apps.sh" --help 2>&1
}
stub "$FS/opt/homebrew/bin/bash"
out="$(run_head)"
says "control: a user-shell run may still fall back to Homebrew bash" "$out" "RAN $FS/opt/homebrew/bin/bash"
out="$(run_head INSTALL_APPS_STRICT_PATHS=1)"
saysnt "root mode: Homebrew bash is never executed" "$out" "RAN"
says "root mode: one line says why nothing ran" "$out" "install-apps.sh requires bash 4+"
is "root mode: exactly one line" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "1"
stub "$FS/etc/profiles/per-user/tester/bin/bash"
out="$(run_head INSTALL_APPS_STRICT_PATHS=1)"
saysnt "root mode: a per-user profile bash (named by \$USER) is not executed either" "$out" "RAN"
stub "$FS/run/current-system/sw/bin/bash"
out="$(run_head INSTALL_APPS_STRICT_PATHS=1)"
says "root mode: the Nix system bash is used" "$out" "RAN $FS/run/current-system/sw/bin/bash"
rm -f "$FS/run/current-system/sw/bin/bash"
mkdir -p "$FS/nix/var/nix/profiles/default/bin"; stub "$FS/nix/var/nix/profiles/default/bin/bash"
out="$(run_head INSTALL_APPS_STRICT_PATHS=1)"
says "root mode: the default Nix profile's bash is used" "$out" "RAN $FS/nix/var/nix/profiles/default/bin/bash"

echo "== 2. the library lookup"
BASH4=""
for b in /run/current-system/sw/bin/bash /etc/profiles/per-user/"${USER:-$(id -un)}"/bin/bash \
         /nix/var/nix/profiles/default/bin/bash "$(command -v bash)"; do
  [ -x "$b" ] && [ "$("$b" -c 'echo ${BASH_VERSINFO[0]}')" -ge 4 ] && { BASH4="$b"; break; }
done
if [ -z "$BASH4" ]; then
  echo "SKIP: section 2 needs bash 4+"; SKIPPED=1
else
  # The script alone in a directory with no lib/ beside it; a lookalike library
  # in a clone the user declares (SC_SYSTEM_REPO) that records that it was
  # sourced, and another at the path older versions guessed.
  mkdir -p "$T/lone" "$T/home/clone/scripts/lib" "$T/home/Github/system-config/scripts/lib"
  cp "$ROOT/scripts/install-apps.sh" "$T/lone/install-apps.sh"
  printf 'touch "%s"\n' "$T/sourced" > "$T/home/clone/scripts/lib/paths.sh"
  printf 'touch "%s"\n' "$T/guessed" > "$T/home/Github/system-config/scripts/lib/paths.sh"
  rm -f "$T/sourced" "$T/guessed"
  env HOME="$T/home" SC_SYSTEM_REPO="$T/home/clone" SC_PATHS_ENV="$T/none" "$BASH4" "$T/lone/install-apps.sh" --help > "$T/lib.out" 2>&1
  is "control: a user-shell run still falls back to the library of the declared clone" "$(test -e "$T/sourced" && echo sourced)" "sourced"
  rm -f "$T/sourced"
  out="$(env -u SC_SYSTEM_REPO HOME="$T/home" SC_PATHS_ENV="$T/none" "$BASH4" "$T/lone/install-apps.sh" --help 2>&1)"; rc=$?
  is "user shell, no clone declared: the old guessed path under HOME is not sourced" "$(test -e "$T/guessed" && echo sourced || echo not)" "not"
  is "user shell, no clone declared: it stops" "$rc" "1"
  says "user shell, no clone declared: with the one line" "$out" "cannot find scripts/lib"
  out="$(env HOME="$T/home" SC_SYSTEM_REPO="$T/home/clone" SC_PATHS_ENV="$T/none" INSTALL_APPS_STRICT_PATHS=1 "$BASH4" "$T/lone/install-apps.sh" --help 2>&1)"; rc=$?
  is "root mode: a library under HOME is never sourced" "$(test -e "$T/sourced" && echo sourced || echo not)" "not"
  is "root mode: it stops" "$rc" "1"
  says "root mode: with one line naming the missing directory" "$out" "$T/lone/lib is missing"

  # jq loads $HOME/.jq unasked, and activation gives a root run the user's HOME.
  # --help reads no manifest, so the lines before the libraries are run here with
  # one that asks jq a question (security review, 2026-12-26).
  printf 'def keys: ["planted"];\n' > "$T/home/.jq"
  { sed '/^unset _strict _fsroot/q' "$ROOT/scripts/install-apps.sh"; echo "printf '{\"real\":1}' | jq -r 'keys[]'"; } > "$T/lone/ask.sh"
  mkdir -p "$T/lone/lib"
  is "control: a user's own run reads ~/.jq" "$(env HOME="$T/home" "$BASH4" "$T/lone/ask.sh")" "planted"
  is "root mode: ~/.jq is not read" "$(env HOME="$T/home" INSTALL_APPS_STRICT_PATHS=1 "$BASH4" "$T/lone/ask.sh")" "real"
fi

echo "== 3. the bundle rename needs no interpreter of the user's"
fn() { awk -v n="$2" '$0 == n "() {" { p = 1 } p { print } p && $0 == "}" { exit }' "$1"; }
eval "$(fn "$ROOT/scripts/install-apps.sh" exact_rename_app)"
INSTALLER_PREFIX=()
# Run the function with the old interpreter's path denied to the process.
deny_py() {
  /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny process-exec (literal "/usr/bin/python3"))' \
    "$BASH4" -c "$(declare -f exact_rename_app); INSTALLER_PREFIX=(); exact_rename_app \"\$@\"" _ "$@"
}
if [ -z "$BASH4" ] || ! /usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; then
  echo "SKIP: section 3 needs bash 4+ and sandbox-exec"; SKIPPED=1
else
  mkdir -p "$T/r/src/Contents"; : > "$T/r/src/Contents/marker"
  deny_py "$T/r/src" "$T/r/dst"; rc=$?
  is "the rename works with /usr/bin/python3 denied" "$rc $(test -f "$T/r/dst/Contents/marker" && echo moved)" "0 moved"
  # rename(2), not mv: an existing non-empty directory at the target is an
  # error, and the source is never nested inside it.
  mkdir -p "$T/r/src2" "$T/r/taken/inner"; : > "$T/r/taken/inner/keep"
  deny_py "$T/r/src2" "$T/r/taken"; rc=$?
  is "onto a non-empty directory it fails" "$([ "$rc" -ne 0 ] && echo failed)" "failed"
  is "and nests nothing" "$(test -e "$T/r/taken/src2" && echo nested || echo not)" "not"
  is "and leaves the source where it was, still renamable" "$(test -d "$T/r/src2" && deny_py "$T/r/src2" "$T/r/fresh" && test -d "$T/r/fresh" && echo there)" "there"
  # An admin-created EMPTY directory at the target: rename(2) replaces it, mv
  # would put the source inside it.
  mkdir -p "$T/r/src3/Contents" "$T/r/empty"; : > "$T/r/src3/Contents/marker3"
  deny_py "$T/r/src3" "$T/r/empty"; rc=$?
  is "onto an empty directory it replaces it, not nests" "$rc $(test -f "$T/r/empty/Contents/marker3" && echo replaced) $(test -e "$T/r/empty/src3" && echo nested)" "0 replaced "
  # Environment that would redirect an interpreter does nothing.
  mkdir -p "$T/r/src4" "$T/pl"
  printf 'package Evil; open(F, ">", "%s/ran"); close(F); 1;\n' "$T" > "$T/pl/Evil.pm"
  PERL5OPT="-MEvil" PERL5LIB="$T/pl" deny_py "$T/r/src4" "$T/r/dst4"
  is "a caller's PERL5OPT and PERL5LIB do nothing" "$(test -d "$T/r/dst4" && echo moved) $(test -e "$T/ran" && echo ran)" "moved "
fi

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
# A skipped section proved nothing (the library case is the one that must never
# source a file under $HOME): exit 77, which CI counts as a failure; a failure wins.
[ "$FAIL" -eq 0 ] || exit 1
[ "$SKIPPED" -eq 0 ] || { echo "SKIPPED: a section did not run (exit 77)"; exit 77; }
