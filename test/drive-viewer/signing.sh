#!/usr/bin/env bash
# The signed-link HMAC, shell side (scripts/lib/viewer-sign.sh), held to
# RFC 4231's published vectors and to the viewer's own implementation: the
# .gs file's signId_ run under node (viewer-gs.mjs --sign), with node's
# crypto standing in for Utilities.computeHmacSha256Signature. A link the
# shell writes must be one the deployed viewer accepts, byte for byte.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../scripts/lib/viewer-sign.sh
. "$W/scripts/lib/viewer-sign.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

echo "================ RFC 4231 (HMAC-SHA256) ================"
is "test case 2: key \"Jefe\"" "$(_viewer_hmac_hex Jefe 'what do ya want for nothing?')" \
   5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843
# Case 1: twenty 0x0b bytes -- not a key shape viewer_sig accepts, so it goes
# through the raw function, which is what proves the pad and both passes.
k1="$(printf '\v%.0s' $(seq 1 20))"
is "test case 1: 20 x 0x0b" "$(_viewer_hmac_hex "$k1" 'Hi There')" \
   b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7

echo "================ the signature's shape ================"
K64="$(printf 'k%.0s' $(seq 1 64))"
s="$(viewer_sig "$K64" 1AbCdEfGhIjKlMnOpQrStUvWxYz)"
is "22 characters" "${#s}" 22
[[ "$s" =~ ^[A-Za-z0-9_-]{22}$ ]] && ok "base64url alphabet, no padding" || bad "alphabet: $s"
is "deterministic" "$(viewer_sig "$K64" 1AbCdEfGhIjKlMnOpQrStUvWxYz)" "$s"
[ "$(viewer_sig "$K64" 1AbCdEfGhIjKlMnOpQrStUvWxYy)" != "$s" ] && ok "another id, another signature" || bad "two ids share a signature"
viewer_sig short 1AbCdEfGhIjKlMnOp >/dev/null && bad "a short key signed" || ok "a key under 32 characters is refused"
viewer_sig "$K64" '../etc/passwd' >/dev/null && bad "a path signed as an id" || ok "an id of the wrong shape is refused"
viewer_sig "${K64}x" 1AbCdEfGhIjKlMnOp >/dev/null && bad "a 65-character key signed" || ok "a key over the block size is refused"
is "the URL form" "$(viewer_signed_url 'https://script.google.com/macros/s/AKfycbX/exec' "$K64" 1AbCdEfGhIjKlMnOpQrStUvWxYz)" \
   "https://script.google.com/macros/s/AKfycbX/exec?id=1AbCdEfGhIjKlMnOpQrStUvWxYz&s=$s"

echo "================ parity with node and with the viewer ================"
if ! command -v node >/dev/null 2>&1; then
  printf '  SKIP  node is not on PATH\n'
else
  n=0; mism=0
  for key in "$K64" "$(printf '%s' 0123456789abcdef0123456789abcdef)" "$(printf 'A-_z%.0s' $(seq 1 12))"; do
    for id in 1AbCdEfGhIjKlMnOpQrStUvWxYz 1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 0B-_x9QmZyY1 1ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ; do
      n=$((n + 1))
      sh="$(viewer_sig "$key" "$id")"
      ref="$(node -e 'const c=require("crypto");process.stdout.write(c.createHmac("sha256",process.argv[1]).update("v1:"+process.argv[2]).digest("base64url").slice(0,22))' "$key" "$id")"
      gs="$(node "$W/test/drive-viewer/viewer-gs.mjs" --sign "$key" "$id")"
      if [ "$sh" != "$ref" ] || [ "$sh" != "$gs" ]; then
        mism=$((mism + 1)); bad "key ${key:0:6}... id $id: shell $sh, node $ref, viewer $gs"
      fi
    done
  done
  [ "$mism" -eq 0 ] && ok "all $n (key, id) pairs: shell = node crypto = the viewer's signId_"
  # The owner token: minted here, checked by the viewer's own ownerTokenOk_.
  OK="$(printf 'o%.0s' $(seq 1 48))"
  now="$(/bin/date +%s)"
  is "a shell-minted owner token, 1 h ahead, is accepted by the viewer" "$(node "$W/test/drive-viewer/viewer-gs.mjs" --token-ok "$OK" "$(viewer_owner_token "$OK" $((now + 3600)))")" 1
  is "... an expired one is not" "$(node "$W/test/drive-viewer/viewer-gs.mjs" --token-ok "$OK" "$(viewer_owner_token "$OK" $((now - 5)))")" 0
  is "... nor one from another key" "$(node "$W/test/drive-viewer/viewer-gs.mjs" --token-ok "$OK" "$(viewer_owner_token "$K64" $((now + 3600)))")" 0
fi
viewer_owner_token "$K64" 12345 >/dev/null && bad "a malformed expiry minted a token" || ok "a malformed expiry mints no token"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
