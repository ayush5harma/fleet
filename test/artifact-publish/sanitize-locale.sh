#!/usr/bin/env bash
# artifact_sanitize cuts a title on a character boundary whatever the caller's
# locale (2026-12-13 review): launchd and hooks run in the C locale, where
# `${s:0:90}` counted bytes and could split a multi-byte character, a name the
# file system refuses. Each case runs under LC_ALL=C and under a UTF-8 locale,
# in bash and in /bin/bash 3.2, and ends by creating the file to prove it.
#
#   bash test/artifact-publish/sanitize-locale.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${ARTIFACTS_LIB_UNDER_TEST:-$W/scripts/lib/artifacts.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf 'ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL %s\n' "$1"; }

san() {   # san <shell> <locale> <title>
  LC_ALL="$2" "$1" -c '. "$1"; artifact_sanitize "$2"' _ "$LIB" "$3"
}
valid_utf8() { printf '%s' "$1" | /usr/bin/iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; }
bytes() { printf '%s' "$1" | LC_ALL=C wc -c | tr -d ' '; }

A89="$(printf 'a%.0s' $(seq 89))"
CJK="$(printf '日%.0s' $(seq 120))"
for sh in bash /bin/bash; do
  for loc in C en_US.UTF-8; do
    tag="$sh under $loc"
    # a 2-byte character straddling byte 90 (89 ASCII bytes, then e-acute)
    got="$(san "$sh" "$loc" "${A89}éxyz")"
    valid_utf8 "$got" && ok "$tag: no half character when the cut lands inside one" || bad "$tag: invalid UTF-8 after the cut"
    [ "$got" = "${A89}é" ] && ok "$tag: the cut is 90 characters, not 90 bytes" || bad "$tag: got '$got'"
    # 3-byte characters: valid, and short enough for APFS with date and suffix
    got="$(san "$sh" "$loc" "$CJK")"
    valid_utf8 "$got" && ok "$tag: CJK title is valid UTF-8" || bad "$tag: CJK title is invalid UTF-8"
    [ "$(bytes "$got")" -le 200 ] && ok "$tag: CJK title is at most 200 bytes ($(bytes "$got"))" || bad "$tag: CJK title is $(bytes "$got") bytes"
    name="$got (2026-12-13) (2).html"
    ( cd "$T" && LC_ALL=C : > "$name" ) 2>/dev/null && ok "$tag: the file system accepts the resulting name" || bad "$tag: the file system refused the name"
    rm -f "$T"/*.html
    # ASCII is unchanged
    [ "$(san "$sh" "$loc" "Plain Title")" = "Plain Title" ] && ok "$tag: an ASCII title is unchanged" || bad "$tag: ASCII title changed"
  done
done
printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
