#!/usr/bin/env bash
# The local code-signing identity (scripts/lib/local-codesign.sh): finding or
# making it, signing a bundle with it, the bound on a stuck keychain dialog and
# the sandbox guard. The library functions are driven for real against scratch
# bundles, with `security`, `codesign` and `openssl` as stubs that log their
# arguments -- so nothing here reads or writes a keychain or signs a real app.
#
#   bash test/code-signing/run-all.sh
#
# What is NOT here, because it cannot be: a real signature and what TCC makes
# of it. That was measured on a scratch copy of a locally built menu-bar app
# with this Mac's real identity (see the PR): requirement `identifier "<bundle
# id>" and certificate leaf = H"76ce..."`, strict verify ok.
# Variables set here are read inside the check strings, which shellcheck cannot see.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$W/scripts/lib/local-codesign.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

S="$T/stub"; mkdir -p "$S" "$T/bin" "$T/home/Library/Keychains"
export STUB="$S"
SHA=ABCDEF0123456789ABCDEF0123456789ABCDEF01

cat >"$T/bin/security" <<'STUB'
#!/usr/bin/env bash
printf 'security %s\n' "$*" >> "$STUB/calls"
case "$1" in
  find-certificate)
    [ -f "$STUB/identity" ] || { echo "security: not found" >&2; exit 44; }
    printf 'SHA-1 hash: %s\n' "$(cat "$STUB/identity")" ;;
  import)
    [ -e "$STUB/import-fails" ] && exit 1
    printf '%s' "$STUB_NEW_SHA" > "$STUB/identity" ;;
  *) exit 64 ;;
esac
STUB
cat >"$T/bin/openssl" <<'STUB'
#!/usr/bin/env bash
printf 'openssl %s\n' "$1" >> "$STUB/calls"
[ "$1" = rand ] && { echo 0123456789abcdef0123456789abcdef; exit 0; }
prev=""; for a in "$@"; do case "$prev" in -out|-keyout) : > "$a" ;; esac; prev=$a; done
STUB
# The signature is a file inside the bundle, so it travels with `cp -R` the way
# a real one does: "<identity or adhoc>|<identifier>".
cat >"$T/bin/codesign" <<'STUB'
#!/usr/bin/env bash
printf 'codesign %s\n' "$*" >> "$STUB/calls"
for a in "$@"; do path=$a; done
sigf="$path/Contents/_sig"
case "$1" in
  --force)
    # Whether the caller's heads-up was already on its stderr when the
    # signature was asked for: the order is the point of the heads-up.
    rm -f "$STUB/headsup-first"
    grep -q "macOS asks for keychain access" "$STUB_ERR" 2>/dev/null && : > "$STUB/headsup-first"
    sign="" id=""; prev=""
    for a in "$@"; do
      case "$prev" in --sign) sign=$a ;; --identifier) id=$a ;; esac; prev=$a
    done
    if [ "$sign" = - ]; then printf 'adhoc|' > "$sigf"; exit 0; fi
    [ -e "$STUB/sign-fails" ] && { printf 'half|' > "$sigf"; exit 1; }
    [ -e "$STUB/sign-hangs" ] && { printf 'half|' > "$sigf"; sleep 30; exit 0; }
    printf '%s|%s' "$sign" "$id" > "$sigf" ;;
  --verify)
    [ -e "$STUB/verify-fails" ] && exit 1
    [ -f "$sigf" ] && [ "$(cut -d'|' -f1 "$sigf")" != half ] ;;
  -d)
    echo "Executable=$path/Contents/MacOS/x" >&2
    s="$(cat "$sigf" 2>/dev/null)"
    case "$s" in
      adhoc*|"") echo '# designated => cdhash H"98518e3cdb73c005ab0ed0c10416928cf6ccaf2b"' ;;
      *) printf 'designated => identifier "%s" and certificate leaf = H"%s"\n' \
           "${s#*|}" "$(printf '%s' "${s%%|*}" | tr 'A-F' 'a-f')" ;;
    esac ;;
  *) exit 64 ;;
esac
STUB
chmod +x "$T/bin/"*

export LCS_SECURITY="$T/bin/security" LCS_CODESIGN="$T/bin/codesign" LCS_OPENSSL="$T/bin/openssl"
export LCS_KEYCHAIN="$T/home/Library/Keychains/login.keychain-db"
export HOME="$T/home"
export STUB_NEW_SHA="$SHA"
export STUB_ERR="$T/err"

# bundle <path> <bundle id>: a minimal app, signed ad hoc like a fresh build.
bundle() {
  rm -rf "$1"; mkdir -p "$1/Contents/MacOS"
  /usr/bin/plutil -create xml1 "$1/Contents/Info.plist"
  /usr/bin/plutil -insert CFBundleIdentifier -string "$2" "$1/Contents/Info.plist"
  printf '#!/bin/sh\n' > "$1/Contents/MacOS/app"
  chmod +x "$1/Contents/MacOS/"*
  printf 'adhoc|' > "$1/Contents/_sig"
}
reset() { rm -f "$S"/calls "$S"/identity "$S"/import-fails "$S"/sign-fails "$S"/sign-hangs "$S"/verify-fails "$S"/headsup-first; : > "$S/calls"; }
calls() { cat "$S/calls"; }
sig() { cat "$1/Contents/_sig" 2>/dev/null; }
# lcs <function> [args...]: one library function in a fresh shell, the way a
# caller sources the library; stdout in OUT, stderr in ERR, status in RC.
lcs() { OUT="$(bash -c '. "$1"; shift; "$@"' _ "$LIB" "$@" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"; }

echo "== the identity: found, made, or refused"
APP="$T/Applications/Example.app"
ID=com.example.app
reset; printf '%s' "$SHA" > "$S/identity"
lcs lcs_ensure_identity
check "an identity already in the keychain is found, and nothing is made" '[ "$OUT" = "$SHA" ] && ! calls | grep -q "^openssl" && ! calls | grep -q "^security import"'
reset
lcs lcs_ensure_identity
check "none yet: one is made and imported for codesign, and its hash printed" '[ "$OUT" = "$SHA" ] && calls | grep -q "^openssl req" && calls | grep -q "^security import .* -T /usr/bin/codesign"'
reset; touch "$S/import-fails"
lcs lcs_ensure_identity
check "no identity can be made: nothing printed, exit 0 (the caller leaves the build ad hoc)" '[ "$RC" = 0 ] && [ -z "$OUT" ]'
# The two refusals that keep a test (or a caller with a scratch HOME) off the
# real keychain. Each is asked for by its own message: the keychain path used
# above IS $HOME's, so with the real `security` only the second can fire
# there, and a case that greps for "refusing" alone cannot tell them apart
# (it passed with the first guard removed). The guards key on the tool being
# NAMED `security`, so the name is given and PATH puts the logging stub first:
# with the real tool on PATH a missing guard would have reached the real
# keychain commands, and "no security call was logged" could never fail (the
# review ran that mutant with a tripwire and caught a real find-certificate).
# The moved keychain EXISTS, so the second guard cannot refuse in the first's
# place (a first guard that only printed its message passed until it did).
reset; : > "$LCS_KEYCHAIN"; : > "$T/elsewhere.keychain-db"
OUT="$(PATH="$T/bin:$PATH" LCS_SECURITY=security LCS_KEYCHAIN="$T/elsewhere.keychain-db" bash -c '. "$1"; lcs_ensure_identity' _ "$LIB" 2>"$T/err")"; ERR="$(cat "$T/err")"
check "sandbox guard: a moved keychain with the real security is refused" 'grep -q "refusing: LCS_KEYCHAIN is overridden" <<<"$ERR" && [ -z "$OUT" ] && ! calls | grep -q "^security"'
rm -f "$LCS_KEYCHAIN"
OUT="$(PATH="$T/bin:$PATH" LCS_SECURITY=security bash -c '. "$1"; lcs_ensure_identity' _ "$LIB" 2>"$T/err")"; ERR="$(cat "$T/err")"
check "sandbox guard: no login keychain under this HOME, so none is looked up or made" 'grep -q "refusing: no login keychain" <<<"$ERR" && [ -z "$OUT" ] && ! calls | grep -q "^security"'

echo "== signing a bundle with it"
bundle "$APP" "$ID"
reset
lcs lcs_signed_with "$APP" "$ID" "$SHA"
check "an ad-hoc build is not signed with the identity" '[ "$RC" != 0 ]'
lcs lcs_sign "$APP" "$ID" "$SHA" --preserve-metadata=entitlements,flags
check "signed in place with the identity and the identifier it was given" '[ "$RC" = 0 ] && [ "$(sig "$APP")" = "$SHA|$ID" ]'
check "... keeping the build's entitlements and flags" 'calls | grep -q "^codesign --force .*--preserve-metadata=entitlements,flags"'
check "... and the seal was checked strictly afterwards" 'calls | grep -q "^codesign --verify --strict"'
check "... the keychain heads-up first, on stderr" 'grep -q "macOS asks for keychain access" <<<"$ERR" && [ -z "$OUT" ] && [ -e "$S/headsup-first" ]'
reset
lcs lcs_signed_with "$APP" "$ID" "$SHA"
check "already signed with this identity: recognised, so a caller leaves it alone" '[ "$RC" = 0 ] && ! calls | grep -q "^codesign --force"'
printf 'adhoc|' > "$APP/Contents/_sig"      # what a rebuild leaves behind
lcs lcs_signed_with "$APP" "$ID" "$SHA"
check "rebuilt (ad hoc again): no longer recognised" '[ "$RC" != 0 ]'
printf '%s|%s' "0000000000000000000000000000000000000000" "$ID" > "$APP/Contents/_sig"
lcs lcs_signed_with "$APP" "$ID" "$SHA"
check "signed with a different identity: not recognised as this one" '[ "$RC" != 0 ]'
printf '%s|%s' "$SHA" com.example.other > "$APP/Contents/_sig"
lcs lcs_signed_with "$APP" "$ID" "$SHA"
check "this identity under another identifier: not recognised either" '[ "$RC" != 0 ]'
printf '%s|%s' "$SHA" "$ID" > "$APP/Contents/_sig"; touch "$S/verify-fails"
lcs lcs_signed_with "$APP" "$ID" "$SHA"
check "this identity and identifier, but the seal does not verify: not recognised" '[ "$RC" != 0 ]'
reset; touch "$S/verify-fails"
lcs lcs_sign "$APP" "$ID" "$SHA"
check "codesign said yes but the seal does not verify strictly: a failure" '[ "$RC" != 0 ] && calls | grep -q "^codesign --force"'
reset
OTHER="$T/Applications/Other.app"; bundle "$OTHER" com.example.renamed
lcs lcs_sign "$OTHER" com.example.renamed "$SHA"
check "the identifier is the caller's own, never a literal" '[ "$(sig "$OTHER")" = "$SHA|com.example.renamed" ]'
reset; touch "$S/sign-fails"
lcs lcs_sign "$APP" "$ID" "$SHA"
check "a signing failure is reported as one (non-zero)" '[ "$RC" != 0 ]'
# 2026-10-07: a keychain dialog nobody answers held a real switch 30+ min in
# this codesign. The call is announced first and bounded.
reset; touch "$S/sign-hangs"
t0=$(date +%s); LCS_SIGN_TIMEOUT=2 lcs lcs_sign "$APP" "$ID" "$SHA"; dt=$(( $(date +%s) - t0 ))
check "a codesign stuck on a keychain dialog is stopped at the bound (124), not waited on" '[ "$dt" -lt 10 ] && [ "$RC" = 124 ]'
check "... the keychain heads-up came first, on stderr" 'grep -q "macOS asks for keychain access" <<<"$ERR" && [ -z "$OUT" ] && [ -e "$S/headsup-first" ]'
check "... the WARNING names the dialog and the app" 'grep -q "WARNING: codesign for Example waited 2 s, almost certainly on an unanswered keychain dialog" <<<"$ERR"'
reset; : > "$T/defer"
LCS_DEFER_FILE="$T/defer" lcs lcs_sign "$APP" "$ID" "$SHA"
check "while bootstrap defers signing: nothing is signed (75)" '[ "$RC" = 75 ] && ! calls | grep -q "^codesign"'

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
