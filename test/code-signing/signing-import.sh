#!/usr/bin/env bash
# scripts/signing-import.sh against a scratch root: a generated code-signing
# .p12 and a CMS-signed provisioning profile in a certificates folder whose
# path has spaces and brackets (the real one is ".../[90] System/
# Certificates"), imported into a SCRATCH keychain with the real `security`.
# The whole run has a scratch HOME (`security` reads its keychain search list
# from the home directory's preferences), so the user's real search list, which
# `security create-keychain` would append to, is never read or written (it was
# rewritten and restored until 2026-12-13); the login keychain is never named.
#
#   bash test/code-signing/signing-import.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/signing-import.sh"
T="$(mktemp -d)"
KC="$T/scratch.keychain-db"
export HOME="$T/home"; mkdir -p "$HOME/Library/Keychains" "$HOME/Library/Preferences"
cleanup() { security delete-keychain "$KC" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }

echo "== static: the password never reaches argv =="
if grep -nE -- '-passin (pass|env):|-passout pass:' "$S" >/dev/null; then bad "no -passin pass:/env:"; else ok "no -passin pass:/env:"; fi
if grep -n 'pw' "$S" | grep -v '^[0-9]*:[[:space:]]*#' | grep -E 'security (import|-i)' | grep -v '| security -i' >/dev/null; then
  bad "security sees the password only on stdin"; else ok "security sees the password only on stdin"; fi

# A code-signing identity and a profile, made here.
mk_identity() {  # mk_identity <cn> <p12> <password>
  local d="$T/mk.$RANDOM"; mkdir -p "$d"
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout "$d/key.pem" -out "$d/cert.pem" \
    -subj "/CN=$1/OU=TESTTEAM01" -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1
  printf '%s\n' "$3" | /usr/bin/openssl pkcs12 -export -inkey "$d/key.pem" -in "$d/cert.pem" -out "$2" -passout stdin >/dev/null 2>&1
  /usr/bin/openssl x509 -in "$d/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g'
}
DIR="$T/Mobile Documents/[90] System/Certificates"; mkdir -p "$DIR"
PW='pw 12'
SHA1="$(mk_identity "Test Signing" "$DIR/Certificates.p12" "$PW")"
UUID=1B4E28BA-2FA1-11D2-883F-0016D3CCA427
printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Name</key><string>t</string><key>UUID</key><string>%s</string></dict></plist>\n' "$UUID" > "$T/p.plist"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout "$T/pk.pem" -out "$T/pc.pem" -subj "/CN=profile signer" >/dev/null 2>&1
/usr/bin/openssl smime -sign -in "$T/p.plist" -outform DER -nodetach -signer "$T/pc.pem" -inkey "$T/pk.pem" \
  -out "$DIR/Dev Profile.mobileprovision" 2>/dev/null

security create-keychain -p scratch "$KC" || { bad "scratch keychain"; exit 1; }
# create-keychain appends to the search list of THIS (scratch) home: the list
# holds the scratch keychain and nothing of the user's.
case "$(security list-keychains -d user)" in
  *login.keychain*) bad "the search list is the scratch home's, not the user's" ;;
  *) ok "the search list is the scratch home's, not the user's" ;;
esac
security unlock-keychain -p scratch "$KC"
# `security cms -D` (the profile's UUID) wants a default keychain; in the scratch
# home that is the scratch keychain, never the user's login keychain.
security default-keychain -d user -s "$KC" || { bad "scratch default keychain"; exit 1; }
PROFILES="$T/Provisioning Profiles"

run() {  # run [password|-]: the script, sandboxed; "-" = no password in the environment
  if [ "${1-}" = - ]; then
    SECRETS_ENC="$T/none.age" SIGNING_KEYCHAIN="$KC" SIGNING_PROFILE_STORE="$PROFILES" \
      SIGNING_SKIP_WWDR=1 SIGNING_FETCH_TIMEOUT=5 SC_SIGNING_CERTIFICATES_DIR="$2" bash "$S" 2>&1
  else
    SIGNING_P12_PASSWORD="$1" SIGNING_KEYCHAIN="$KC" SIGNING_PROFILE_STORE="$PROFILES" \
      SIGNING_SKIP_WWDR=1 SIGNING_FETCH_TIMEOUT=5 SC_SIGNING_CERTIFICATES_DIR="$2" bash "$S" 2>&1
  fi
}
in_kc() { security find-identity -p codesigning "$KC" 2>/dev/null | grep -c "$1" | tr -d ' '; }

echo "== first run imports and installs =="
out=$(run "$PW" "$DIR"); rc=$?
is "exit 0" "$rc" 0
says "it names the imported identity" "$out" "imported Test Signing into the keychain"
is "the identity is in the scratch keychain" "$(in_kc "$SHA1")" 1
says "it installs the profile" "$out" "installed profile Dev Profile.mobileprovision ($UUID)"
if cmp -s "$DIR/Dev Profile.mobileprovision" "$PROFILES/$UUID.mobileprovision"; then ok "the profile lands as <UUID>.mobileprovision"; else bad "the profile lands as <UUID>.mobileprovision"; fi
case "$out" in *"$PW"*) bad "the password is never printed" ;; *) ok "the password is never printed" ;; esac

echo "== a re-run changes nothing =="
out=$(run "$PW" "$DIR"); rc=$?
is "exit 0" "$rc" 0
says "the identity is already there" "$out" "Test Signing already in the keychain"
says "the profile is current" "$out" "profile Dev Profile.mobileprovision current"
is "still exactly one identity" "$(in_kc "$SHA1")" 1

echo "== a .p12 the password does not open =="
OTHER="$(mk_identity "Other Signing" "$DIR/Other.p12" "different")"
out=$(run "$PW" "$DIR"); rc=$?
is "exit 1 (the next switch retries)" "$rc" 1
says "it names the file" "$out" "Other.p12 does not open with SIGNING_P12_PASSWORD"
is "it is not imported" "$(in_kc "$OTHER")" 0
says "the good one is still reported" "$out" "Test Signing already in the keychain"
rm -f "$DIR/Other.p12"

echo "== no password anywhere =="
out=$(run - "$DIR"); rc=$?
is "exit 1" "$rc" 1
says "it says how to set it" "$out" "secrets-edit --set-stdin SIGNING_P12_PASSWORD"

echo "== no certificates folder =="
out=$(run "$PW" "$T/nowhere"); rc=$?
is "exit 0" "$rc" 0
says "it says there is nothing to import" "$out" "nothing to import"

echo
printf '%d pass, %d fail\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
