#!/usr/bin/env bash
# secrets_load when the age key is an evicted iCloud stub, offline.
#
#   bash test/cloud-fetch/secrets.sh
#
# WHY (2026-10-16). secrets_load skipped an evicted key ("iCloud is still
# syncing it ... this run skips"), so every switch generated the MCP configs
# with PLACEHOLDER values on a Mac that had evicted the 189-byte key. It now
# requests the download and waits up to SECRETS_AGE_KEY_FETCH_TIMEOUT (60 s).
# A throwaway key cannot decrypt the real ciphertext, so "got past the key
# gate" is rc 4 (decryption failed) and "still a stub" is rc 6; the decrypt
# itself is exercised by test/one-scheme/secrets-key-path.sh.
#
# The stub is a test double (has_local_bytes answering "no" until the request
# removes a marker), defined AFTER sourcing, which secrets_load honours: it
# sources fs.sh only when cloud_fetch_bytes is not already defined.
# shellcheck disable=SC2034  # AGE_KEY_FILE and SECRETS_ENC are read by the sourced secrets.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 -- got '$2', want '$3'"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }

command -v age-keygen >/dev/null 2>&1 || { echo "SKIP: age-keygen is not on PATH"; exit 77; }

KEY="$T/age-key.txt"
age-keygen -o "$KEY" 2>/dev/null; chmod 600 "$KEY"

# A ciphertext the throwaway key cannot open: made for another key. The
# repository's own file was read here until 2026-12-26; the public tree has
# none, so every case that needs one failed there.
ENC="$T/secrets.enc"
age-keygen -o "$T/other.txt" 2>/dev/null
printf 'A=b\n' | age -r "$(age-keygen -y "$T/other.txt")" -o "$ENC" || { echo "SKIP: age is not usable here"; exit 77; }

REQLOG="$T/requests.log"
cat > "$T/request.sh" <<'EOF'
#!/bin/bash
printf '%s\n' "$1" >> "$REQLOG"
[ -z "${REQ_LAND:-}" ] || rm -f "$1.stub"
echo requested
EOF
chmod +x "$T/request.sh"
export REQLOG CLOUD_FETCH_REQUEST_CMD="$T/request.sh" CLOUD_FETCH_POLL=0.01

load() {   # secrets_load against the scratch key, in a subshell
  (
    unset SC_AGE_KEY
    AGE_KEY_FILE="$KEY"
    # shellcheck source=../../scripts/lib/fs.sh
    . "$W/scripts/lib/fs.sh"
    # shellcheck source=../../scripts/lib/secrets.sh
    . "$W/scripts/lib/secrets.sh"
    SECRETS_ENC="$ENC"
    has_local_bytes() { [ -f "$1" ] && [ ! -e "$1.stub" ]; }   # test double
    secrets_load 2>&1; echo "rc=$?"
  )
}

echo "================ 1. key already local: straight to the decrypt, no request"
: > "$REQLOG"; rm -f "$KEY.stub"
out="$(load)"
says "reached the decrypt"       "$out" "decryption failed"
eq   "no request"                "$(wc -l < "$REQLOG" | tr -d ' ')" 0

echo "================ 2. key is a stub and iCloud delivers it: one request, then the decrypt"
: > "$REQLOG"; touch "$KEY.stub"
out="$(REQ_LAND=1 load)"
says "reached the decrypt"       "$out" "decryption failed"
eq   "exactly one request"       "$(wc -l < "$REQLOG" | tr -d ' ')" 1
case "$out" in *"has no local bytes"*) bad "skipped despite the download landing" ;; *) ok "did not skip" ;; esac

echo "================ 3. key never arrives: rc 6 after the bound, never a read"
: > "$REQLOG"; touch "$KEY.stub"
start=$(date +%s)
out="$(SECRETS_AGE_KEY_FETCH_TIMEOUT=0.3 load)"
took=$(( $(date +%s) - start ))
says "skips with rc 6"           "$out" "rc=6"
says "says the next run asks again" "$out" "the next one asks again"
case "$out" in *"decryption failed"*) bad "read the stub" ;; *) ok "never reached the decrypt" ;; esac
[ "$took" -le 3 ] && ok "bounded (${took}s)" || bad "held ${took}s on a 0.3s timeout"

echo "================ 4. timeout 0 (the preActivation gate): rc 6 at once, and no request"
: > "$REQLOG"; touch "$KEY.stub"
out="$(SECRETS_AGE_KEY_FETCH_TIMEOUT=0 load)"
says "skips with rc 6"           "$out" "rc=6"
eq   "no request from root's context" "$(wc -l < "$REQLOG" | tr -d ' ')" 0
rm -f "$KEY.stub"
out="$(SECRETS_AGE_KEY_FETCH_TIMEOUT=0 load)"
says "a local key still reaches the decrypt" "$out" "decryption failed"

echo "================ 5. the encrypted file is a stub too (settings kept in iCloud)"
: > "$REQLOG"; touch "$ENC.stub"
out="$(REQ_LAND=1 load)"
says "delivered: reached the decrypt" "$out" "decryption failed"
eq   "it was the file asked for"      "$(cat "$REQLOG")" "$ENC"
: > "$REQLOG"; touch "$ENC.stub"
out="$(SECRETS_AGE_KEY_FETCH_TIMEOUT=0.3 load)"
says "never delivered: rc 6"          "$out" "rc=6"
says "and it says which"              "$out" "the encrypted file has no local bytes"
: > "$REQLOG"
out="$(SECRETS_AGE_KEY_FETCH_TIMEOUT=0 load)"
says "timeout 0: rc 6"                "$out" "rc=6"
eq   "and no request"                 "$(wc -l < "$REQLOG" | tr -d ' ')" 0
rm -f "$ENC.stub"

echo
echo "cloud-fetch (secrets): $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
