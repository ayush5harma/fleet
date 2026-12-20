#!/usr/bin/env bash
# nix-switch takes the built closure's path from the build's stdout in memory.
# Until 2026-12-12 it wrote the path to a file in $TMPDIR and read it back: a
# file there is the user's to rewrite between the build and the read, and root
# activates whatever path that names. The block is lifted out of the real
# script and run with a stand-in build and sink; nothing is built.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SW="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

awk '/^exec 7>&1$/ { p = 1 } p { print } p && /^esac$/ { exit }' "$SW" > "$T/block"
[ -s "$T/block" ] && grep -q '^exec 7>&-$' "$T/block" && ok "the capture block was found in the script" \
  || { bad "the capture block was not found in the script"; echo "build-out: $PASS passed, $FAIL failed"; exit 1; }
if grep -q 'mktemp\|BUILD_OUT' "$T/block" || grep -q 'BUILD_OUT' "$SW"; then bad "the path is read back from a file again"; else ok "no file holds the path"; fi

# run <stdout of the build> <rc of the build>: prints rc=<n> out=<path>, and the
# sink's output above them.
run() {
  mkdir -p "$T/tmp" "$T/repo"
  STUB_OUT="$1" STUB_RC="$2" TMPDIR="$T/tmp" bash -c '
    set -uo pipefail
    REPO="$1" HOST=testhost RESULT_LINK="$1/result"
    nix_build() { echo "building noise" >&2; printf "%s\n" "$STUB_OUT"; return "$STUB_RC"; }
    build_sink() { sed "s/^/sink: /"; }
    . "$2"
    printf "rc=%s out=%s\n" "$build_rc" "$SYSTEM_OUT"
  ' _ "$T/repo" "$T/block" 2>"$T/err"
}

GOOD="/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-darwin-system-27.3+abc"
out="$(run "$GOOD" 0)"
is "a built closure: its path is captured"            "$(printf '%s\n' "$out" | tail -1)" "rc=0 out=$GOOD"
is "the build's messages still reach the sink"        "$(printf '%s\n' "$out" | grep -c '^sink: building noise$')" "1"
is "the path itself is not printed through the sink"  "$(printf '%s\n' "$out" | grep -c "^sink: $GOOD")" "0"
is "nothing was written under TMPDIR"                 "$(find "$T/tmp" -type f | wc -l | tr -d ' ')" "0"
out="$(run "$GOOD" 1)"
is "a failed build: its status is kept"               "$(printf '%s\n' "$out" | tail -1 | cut -d' ' -f1)" "rc=1"
out="$(run "" 1)"
is "a failed build with no path: empty, status kept"  "$(printf '%s\n' "$out" | tail -1)" "rc=1 out="
for badp in "/tmp/decoy" "$GOOD;touch $T/pwned" "/nix/store/../../tmp/decoy" "$GOOD
/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-second" "/nix/store/"; do
  out="$(run "$badp" 0)"
  is "not one store path [$(printf '%s' "$badp" | tr '\n' '|' | cut -c1-40)]: refused" "$(printf '%s\n' "$out" | tail -1)" "rc=0 out="
done
[ ! -e "$T/pwned" ] && ok "nothing in a refused path was run" || bad "a refused path was run"

echo
echo "build-out: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
