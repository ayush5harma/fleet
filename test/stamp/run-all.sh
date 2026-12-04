#!/usr/bin/env bash
# Offline contract for scripts/lib/stamp.sh: stamp_fresh is true for exactly
# the recorded digest, never for an empty one, never with no stamp; stamp_write
# is atomic (no temp file left, on success or failure), 0600, and creates its
# directory. Every case runs under /bin/bash (3.2, what activation runs) too.
# The last section runs the suite against MUTANTS of the library, each of which
# it must fail (STAMP_NO_MUTANTS=1 skips that section; the mutant runs set it).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${STAMP_SUT:-$W/scripts/lib/stamp.sh}"
SUITE="$W/test/stamp/run-all.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
d1="$(printf 'k\tone\n' | /usr/bin/shasum -a 256 | cut -d' ' -f1)"
d3="$(printf 'k\ttwo\n' | /usr/bin/shasum -a 256 | cut -d' ' -f1)"

i=0
for SH in bash /bin/bash; do
  i=$((i + 1))
  echo "-- under $SH ($("$SH" -c 'echo $BASH_VERSION'))"
  r() { "$SH" -c '. "$1"; shift; "$@"' _ "$LIB" "$@"; }

  S="$T/state-$i/sub/stamp"
  r stamp_fresh "$S" "$d1"; is "$SH: no stamp is never fresh" "$?" "1"
  r stamp_write "$S" "$d1"; is "$SH: stamp_write creates its directory" "$?" "0"
  is "$SH: the stamp holds the digest" "$(cat "$S")" "$d1"
  is "$SH: mode 0600" "$(/usr/bin/stat -f '%Lp' "$S")" "600"
  is "$SH: no temp file left" "$(find "$(dirname "$S")" -maxdepth 1 -name '.stamp.*' | wc -l | tr -d ' ')" "0"
  r stamp_fresh "$S" "$d1"; is "$SH: the recorded digest is fresh" "$?" "0"
  r stamp_fresh "$S" "$d3"; is "$SH: any other digest is stale" "$?" "1"
  : >"$T/empty-stamp"
  r stamp_fresh "$T/empty-stamp" ""; is "$SH: an empty digest is never fresh (even against an empty stamp)" "$?" "1"

  RO="$T/ro-$i"; mkdir -p "$RO"; chmod 500 "$RO"
  r stamp_write "$RO/stamp" "$d1" 2>/dev/null; is "$SH: an unwritable directory returns 1" "$?" "1"
  is "$SH: ... and leaves nothing behind" "$(find "$RO" -mindepth 1 | wc -l | tr -d ' ')" "0"
  chmod 700 "$RO"
done

# --- mutants: the suite must be able to fail --------------------------------
if [ -z "${STAMP_NO_MUTANTS:-}" ]; then
  echo "== mutants: each must be caught =="
  mutant() {   # mutant <name> <sed-expression> <the FAIL line that must appear>
    local m="$T/mutant-$1.sh"
    sed "$2" "$LIB" >"$m"
    if cmp -s "$m" "$LIB"; then bad "mutant '$1' could not be built"; return; fi
    if STAMP_SUT="$m" STAMP_NO_MUTANTS=1 bash "$SUITE" >"$m.out" 2>&1; then
      bad "mutant '$1' PASSED the suite"
    elif grep -q "FAIL  .*$3" "$m.out"; then
      ok "mutant '$1' fails at: $3"
    else
      bad "mutant '$1' failed, but not at: $3"
    fi
  }
  # Drops the empty-digest guard: an empty stamp would read as "nothing changed".
  mutant empty-digest 's#\[ -n "\${2:-}" \] && \[ -f "\$1" \]#[ -f "$1" ]#' "an empty digest is never fresh"
  # Writes in place: the stamp gets the umask's mode (a digest over private
  # keys readable by all) and a crash mid-write leaves half a digest.
  mutant in-place 's#if printf .%s.n. "\$2" > "\$tmp" && mv "\$tmp" "\$1"; then#if printf "%s\\n" "$2" > "$1"; then#' "mode 0600"
fi

echo
echo "stamp: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
