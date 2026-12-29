#!/usr/bin/env bash
# sync-ssh-keys' authorized_keys COMPOSITION, against a scratch HOME and a
# scratch iCloud tree. Nothing real is read or written: the script's own iCloud
# root is the scratch one because it derives it from $HOME.
#
# What this has to get right, and why each one is here (PR #28 review, finding
# 3): with remote-shell.nix enforcing key-only auth, a Mac with no
# authorized_keys cannot be logged into at all, and port 22 answers either way
# so nothing else reports it. The composition is what makes the file exist,
# and the cases below are the ways it could quietly not.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SYNC="$W/scripts/sync-ssh-keys.sh"
IC='Library/Mobile Documents/com~apple~CloudDocs'
SSHREL="Documents/[90] System/SSH"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
H="$T/home"; SRC="$H/$IC/$SSHREL"; AK="$H/.ssh/authorized_keys"
mkdir -p "$SRC/authorized_keys.d" "$H/.ssh"

key() {  # key <dir> <name> -> writes <name> and <name>.pub, prints the .pub line
  ssh-keygen -q -t ed25519 -N '' -C "$2" -f "$1/$2" </dev/null
  cat "$1/$2.pub"
}
run() { HOME="$H" bash "$SYNC" "$SRC" >"$T/out" 2>&1; }
akline() { grep -c "^ssh-ed25519" "$AK" 2>/dev/null || true; }
hasc()  { grep -qF "$1" "$AK" 2>/dev/null; }

echo "== the fleet's own keys are authorised from <SSH>/*.pub =="
mac1="$(key "$SRC" id_ed25519)"
run
[ -f "$AK" ] && ok "authorized_keys was created" || bad "authorized_keys was created"
is "one key in it" "$(akline)" "1"
if hasc "${mac1##* }"; then ok "it is this Mac's own key"; else bad "it is this Mac's own key"; fi
is "mode is 0600" "$(stat -f '%Lp' "$AK" 2>/dev/null)" "600"
if head -1 "$AK" | grep -q '^#'; then ok "it carries the 'edits are overwritten' header"; else bad "header"; fi

echo
echo "== a second fleet key is picked up =="
mac2="$(key "$SRC" id_ed25519_other)"
run
is "two keys now" "$(akline)" "2"
if hasc "${mac2##* }"; then ok "the second Mac's key is in"; else bad "the second Mac's key is in"; fi

echo
echo "== the PHONE's key goes in authorized_keys.d/ and is authorised =="
phone="$(key "$SRC/authorized_keys.d" phone_ed25519)"
rm -f "$SRC/authorized_keys.d/phone_ed25519"     # a phone exports only the .pub
run
is "three keys now" "$(akline)" "3"
if hasc "${phone##* }"; then ok "the phone's key is in"; else bad "the phone's key is in"; fi
if [ ! -e "$H/.ssh/phone_ed25519.pub" ]; then
  ok "a key in authorized_keys.d is NOT also copied into ~/.ssh"
else bad "a key in authorized_keys.d is NOT also copied into ~/.ssh"; fi

echo
echo "== IDEMPOTENT: an unchanged run neither rewrites nor announces =="
before="$(stat -f %m "$AK")"
sleep 1
run
is "the file was not rewritten (same mtime)" "$(stat -f %m "$AK")" "$before"
if grep -q "Composed ~/.ssh/authorized_keys" "$T/out"; then
  bad "the second run is silent"
else ok "the second run is silent"; fi
leftovers=0
for f in "$H"/.ssh/.authorized_keys.*; do [ -e "$f" ] && leftovers=$((leftovers+1)); done
is "no temp file left behind" "$leftovers" "0"

echo
echo "== a REMOVED .pub disappears from the file =="
rm -f "$SRC/authorized_keys.d/phone_ed25519.pub"
run
is "back to two keys" "$(akline)" "2"
if hasc "${phone##* }"; then bad "the revoked key is gone"; else ok "the revoked key is gone"; fi

echo
echo "== an EMPTY source never empties a good authorized_keys =="
mv "$SRC/id_ed25519.pub" "$T/held1"; mv "$SRC/id_ed25519_other.pub" "$T/held2"
run
is "the existing two keys are kept" "$(akline)" "2"
if grep -q "left as it is" "$T/out"; then ok "it says it left the file alone"; else bad "it says it left the file alone"; fi
mv "$T/held1" "$SRC/id_ed25519.pub"; mv "$T/held2" "$SRC/id_ed25519_other.pub"

echo
echo "== the HOST-LOCAL drop-in (~/.ssh/authorized_keys.d) is a third source =="
# This is what keeps fresh-mac-vm's harness key alive across the guest's first
# switch: the composition is a REWRITE, so a line appended to authorized_keys
# is dropped, and a key that must never reach iCloud needs somewhere local.
mkdir -p "$H/.ssh/authorized_keys.d"
local_key="$(key "$H/.ssh/authorized_keys.d" harness)"
rm -f "$H/.ssh/authorized_keys.d/harness"          # only the .pub belongs here
run
is "three keys: two fleet plus the local one" "$(akline)" "3"
if hasc "${local_key##* }"; then ok "the host-local key is authorised"; else bad "the host-local key is authorised"; fi
is "the drop-in directory is 0700" "$(stat -f '%Lp' "$H/.ssh/authorized_keys.d")" "700"
is "the key file in it is 0644" "$(stat -f '%Lp' "$H/.ssh/authorized_keys.d/harness.pub")" "644"

echo
echo "== the local key STAYS across runs (the fresh-mac-vm lock-out) =="
run; run
is "still three keys after two more runs" "$(akline)" "3"
if hasc "${local_key##* }"; then ok "the harness key is still there"; else bad "the harness key is still there"; fi

echo
echo "== removing the local .pub drops its key =="
rm -f "$H/.ssh/authorized_keys.d/harness.pub"
run
is "back to the two fleet keys" "$(akline)" "2"
if hasc "${local_key##* }"; then bad "the removed local key is gone"; else ok "the removed local key is gone"; fi

echo
echo "== a JUNK file in the folder is skipped, not written as a key line =="
printf 'this is not a key\n' > "$SRC/authorized_keys.d/notes.pub"
run
is "still two keys" "$(akline)" "2"
if grep -q "not a valid public key" "$T/out"; then ok "it names the junk file"; else bad "it names the junk file"; fi
if grep -q "this is not a key" "$AK"; then bad "the junk line is NOT in the file"; else ok "the junk line is NOT in the file"; fi
rm -f "$SRC/authorized_keys.d/notes.pub"

echo
echo "== a literal authorized_keys in iCloud is NOT copied over the composed one =="
printf 'ssh-ed25519 AAAAsomeoneelse stale@hand-made\n' > "$SRC/authorized_keys"
run
if hasc "AAAAsomeoneelse"; then bad "the hand-made copy does not win"; else ok "the hand-made copy does not win"; fi
is "still the two composed keys" "$(akline)" "2"
rm -f "$SRC/authorized_keys"

echo
echo "== --check reports the state rather than composing it =="
rm -f "$AK"
HOME="$H" bash "$SYNC" --check "$SRC" >"$T/chk" 2>&1
if grep -q "missing  authorized_keys" "$T/chk"; then ok "--check names a missing authorized_keys"; else bad "--check names a missing authorized_keys"; fi
if [ ! -e "$AK" ]; then ok "--check wrote nothing"; else bad "--check wrote nothing"; fi
rm -f "$SRC"/authorized_keys.d/*.pub 2>/dev/null
HOME="$H" bash "$SYNC" --check "$SRC" >"$T/chk2" 2>&1
if grep -q "no phone (or other non-fleet) key" "$T/chk2"; then ok "--check names an empty authorized_keys.d"; else bad "--check names an empty authorized_keys.d"; fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
