#!/usr/bin/env bash
# sync-ssh-keys' content-hash stamp (scripts/lib/stamp.sh), against a scratch
# HOME, a scratch iCloud folder and a scratch stamp. Nothing real is read or
# written: HOME, the source-dir argument and SSH_SYNC_STAMP all point under one
# mktemp dir, and the copy under test sources a lib/fs.sh whose
# cloud_fetch_bytes is a stub that COUNTS its calls (no seam in the shipped
# script) -- a call is exactly what the stamp exists to avoid (an
# evicted file costs a download of up to 60 s; the work Mac's switch logs show
# 7-14 s in sshKeysFromICloud whenever iCloud had evicted the folder).
#
#   bash test/ssh-sync-stamp/run-all.sh
#
# The last section runs this same suite against two MUTANTS of the script, one
# whose skip never happens and one whose skip always happens, and requires
# each to be caught: a suite that stays green against both proves nothing.
# Environment: SSH_SYNC_SUT is the script under test (default: the checkout's
# own); SSH_SYNC_NO_MUTANTS=1 skips that last section (the mutant runs set it).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SUITE="$W/test/ssh-sync-stamp/run-all.sh"
IC='Library/Mobile Documents/com~apple~CloudDocs'
SSHREL="Documents/[90] System/SSH"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
H="$T/home"; SRC="$H/$IC/$SSHREL"; DST="$H/.ssh"; AK="$DST/authorized_keys"
STAMP="$T/state/ssh-sync.stamp"
mkdir -p "$SRC/authorized_keys.d" "$DST"

STUB="$T/materialise.sh"; : > "$T/calls"; : > "$T/failnames"

# The script resolves scripts/lib next to itself, so the copy under test (or a
# mutant) gets a lib/ of the real libraries, with fs.sh's cloud_fetch_bytes
# replaced by the stub.
SUT_DIR="$T/sut"; mkdir -p "$SUT_DIR/lib"
for f in "$W"/scripts/lib/*; do ln -s "$f" "$SUT_DIR/lib/"; done
rm "$SUT_DIR/lib/fs.sh"
printf '. %q
cloud_fetch_bytes() { %q "$1"; }
' "$W/scripts/lib/fs.sh" "$STUB" > "$SUT_DIR/lib/fs.sh"
cp "${SSH_SYNC_SUT:-$W/scripts/sync-ssh-keys.sh}" "$SUT_DIR/sync-ssh-keys.sh"
SYNC="$SUT_DIR/sync-ssh-keys.sh"

cat > "$STUB" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >> "$T/calls"
grep -qxF "\$(basename "\$1")" "$T/failnames" 2>/dev/null && exit 1
exit 0
EOF
chmod +x "$STUB"

run() {
  HOME="$H" SSH_SYNC_STAMP="$STAMP" bash "$SYNC" "$SRC" > "$T/out" 2>&1
}
calls()  { wc -l < "$T/calls" | tr -d ' '; }
reset()  { : > "$T/calls"; }
key()    { ssh-keygen -q -t ed25519 -N '' -C "$2" -f "$1/$2" < /dev/null; }
akline() { grep -c '^ssh-ed25519' "$AK" 2>/dev/null || true; }
OLD=200101010000   # touch -t stamp far from "now", so a rewrite is visible

echo "== first run restores, composes, and writes the stamp =="
key "$SRC" id_ed25519
key "$SRC/authorized_keys.d" phone_ed25519
rm -f "$SRC/authorized_keys.d/phone_ed25519"
run
[ -f "$DST/id_ed25519" ] && cmp -s "$SRC/id_ed25519" "$DST/id_ed25519" \
  && ok "the private key was restored" || bad "the private key was restored"
is "authorized_keys has the fleet key and the phone key" "$(akline)" "2"
if [ "$(calls)" -gt 0 ]; then ok "the first run materialised sources"; else bad "the first run materialised sources"; fi
[ -f "$STAMP" ] && ok "the stamp was written" || bad "the stamp was written"
is "stamp mode is 0600" "$(stat -f '%Lp' "$STAMP" 2>/dev/null)" "600"
is "the stamp is one line" "$(wc -l < "$STAMP" 2>/dev/null | tr -d ' ')" "1"
if grep -qE '^[0-9a-f]{64}$' "$STAMP" 2>/dev/null; then ok "the stamp is a single sha256"; else bad "the stamp is a single sha256"; fi
keyhash="$(shasum -a 256 < "$SRC/id_ed25519" | cut -d' ' -f1)"
if grep -qF "$keyhash" "$STAMP"; then bad "no key fingerprint is stored"; else ok "no key fingerprint is stored"; fi
leftovers=0
for f in "$STAMP".* "$(dirname "$STAMP")"/.stamp.*; do [ -e "$f" ] && leftovers=$((leftovers+1)); done
is "no temp file left beside the stamp" "$leftovers" "0"

echo
echo "== an unchanged second run makes ZERO materialise calls and changes nothing =="
touch -t "$OLD" "$DST/id_ed25519" "$AK"
reset
run; rc=$?
is "exit status 0" "$rc" "0"
is "zero materialise calls" "$(calls)" "0"
is "it prints nothing" "$(wc -c < "$T/out" | tr -d ' ')" "0"
is "id_ed25519 keeps its old mtime" "$(stat -f %Sm -t %Y "$DST/id_ed25519")" "2001"
is "authorized_keys keeps its old mtime" "$(stat -f %Sm -t %Y "$AK")" "2001"

echo
echo "== modes are re-asserted even on a stamped (skipped) run =="
mkdir -p "$DST/authorized_keys.d"   # an empty drop-in adds no manifest line
chmod 644 "$DST/id_ed25519"; chmod 666 "$AK"; chmod 755 "$DST/authorized_keys.d"; chmod 755 "$DST"
reset
run
is "the run was a skip (zero materialise calls)" "$(calls)" "0"
is "private key back to 0600" "$(stat -f '%Lp' "$DST/id_ed25519")" "600"
is "authorized_keys back to 0600" "$(stat -f '%Lp' "$AK")" "600"
is "the ssh dir back to 0700" "$(stat -f '%Lp' "$DST")" "700"
is "the host-local drop-in dir back to 0700" "$(stat -f '%Lp' "$DST/authorized_keys.d")" "700"

echo
echo "== a touched source (new mtime) triggers a full run =="
touch -t 202501010000 "$SRC/id_ed25519.pub"
reset
run
if [ "$(calls)" -gt 0 ]; then ok "sources were materialised again"; else bad "sources were materialised again"; fi
reset
run
is "and the run after it is a skip again" "$(calls)" "0"

echo
echo "== a REPLACED source is copied =="
key "$T" replacement
cp "$DST/id_ed25519" "$T/previous-key"
cp "$T/replacement" "$SRC/id_ed25519"; cp "$T/replacement.pub" "$SRC/id_ed25519.pub"
touch -t 202502020000 "$SRC/id_ed25519" "$SRC/id_ed25519.pub"
run
cmp -s "$SRC/id_ed25519" "$DST/id_ed25519" && ok "the new private key reached ~/.ssh" || bad "the new private key reached ~/.ssh"
has "it says it restored" "Restored id_ed25519 from iCloud" "$T/out"
has "authorized_keys carries the new public key" "$(cut -d' ' -f2 "$SRC/id_ed25519.pub")" "$AK"
# Review r3, M6: the local file it replaced is kept beside it, private.
bk=$(find "$DST" -maxdepth 1 -name 'id_ed25519.pre-fleet.*' | head -1)
[ -n "$bk" ] && cmp -s "$bk" "$T/previous-key" && ok "the key it replaced is kept as id_ed25519.pre-fleet.<time>" \
  || bad "the key it replaced is kept as id_ed25519.pre-fleet.<time>"
is "  with mode 0600" "$(stat -f '%Lp' "$bk" 2>/dev/null)" "600"

echo
echo "== a DELETED restored file is restored =="
rm -f "$DST/id_ed25519"
reset
run
[ -f "$DST/id_ed25519" ] && ok "it came back" || bad "it came back"
has "it says so" "Restored id_ed25519 from iCloud" "$T/out"
is "with mode 0600" "$(stat -f '%Lp' "$DST/id_ed25519")" "600"

echo
echo "== a hand edit of ~/.ssh/authorized_keys is recomposed away =="
printf 'ssh-ed25519 AAAAhandmade intruder@hand\n' >> "$AK"
reset
run
if grep -q AAAAhandmade "$AK"; then bad "the hand edit was overwritten"; else ok "the hand edit was overwritten"; fi
has "it says it composed" "Composed ~/.ssh/authorized_keys" "$T/out"

echo
echo "== a new .pub in SRC/authorized_keys.d is authorised =="
key "$T" tablet
cp "$T/tablet.pub" "$SRC/authorized_keys.d/tablet.pub"
run
has "its key is in authorized_keys" "$(cut -d' ' -f2 "$T/tablet.pub")" "$AK"
is "three keys now" "$(akline)" "3"

echo
echo "== a new host-local ~/.ssh/authorized_keys.d key is authorised =="
key "$T" harness
cp "$T/harness.pub" "$DST/authorized_keys.d/harness.pub"
run
has "its key is in authorized_keys" "$(cut -d' ' -f2 "$T/harness.pub")" "$AK"
rm -f "$DST/authorized_keys.d/harness.pub"
run
if grep -qF "$(cut -d' ' -f2 "$T/harness.pub")" "$AK"; then bad "removing it revokes it"; else ok "removing it revokes it"; fi

echo
echo "== a removed source .pub revokes its key =="
rm -f "$SRC/authorized_keys.d/tablet.pub"
run
if grep -qF "$(cut -d' ' -f2 "$T/tablet.pub")" "$AK"; then bad "revoked"; else ok "revoked"; fi
reset; run
is "settled again: zero calls" "$(calls)" "0"

echo
echo "== a run where materialise fails writes NO stamp and the next run retries =="
key "$SRC" id_extra
echo id_extra > "$T/failnames"
before="$(cat "$STAMP")"
reset
run
has "the failure is reported" "id_extra is still iCloud-evicted" "$T/out"
is "the stamp was not rewritten" "$(cat "$STAMP")" "$before"
reset
run
if [ "$(calls)" -gt 0 ]; then ok "the next run tries again (not skipped)"; else bad "the next run tries again (not skipped)"; fi
: > "$T/failnames"
reset
run
[ -f "$DST/id_extra" ] && ok "once the cloud delivers, it is restored" || bad "once the cloud delivers, it is restored"
reset
run
is "and then the run is a skip" "$(calls)" "0"

echo
echo "== a run with ANY warning leaves no stamp (a junk .pub) =="
printf 'this is not a key\n' > "$SRC/authorized_keys.d/notes.pub"
rm -f "$STAMP"
run
has "the junk file is named" "notes.pub is not a valid public key" "$T/out"
[ ! -e "$STAMP" ] && ok "no stamp was written" || bad "no stamp was written"
reset
run
has "the next run warns again, it is not silenced" "notes.pub is not a valid public key" "$T/out"
rm -f "$SRC/authorized_keys.d/notes.pub"
run
[ -f "$STAMP" ] && ok "a clean run stamps again" || bad "a clean run stamps again"

echo
echo "== a change to the script itself invalidates the stamp =="
reset; run
is "settled: zero calls" "$(calls)" "0"
cp "$SYNC" "$T/sync.orig"
printf '\n# a fix to the script\n' >> "$SYNC"
reset
run
if [ "$(calls)" -gt 0 ]; then ok "an edited script runs in full"; else bad "an edited script runs in full"; fi
cp "$T/sync.orig" "$SYNC"
run

echo
echo "== --check output is the same with or without a stamp, and writes none =="
run
HOME="$H" SSH_SYNC_STAMP="$STAMP" bash "$SYNC" --check "$SRC" > "$T/chk.with" 2>&1
rm -f "$STAMP"
HOME="$H" SSH_SYNC_STAMP="$STAMP" bash "$SYNC" --check "$SRC" > "$T/chk.without" 2>&1
if cmp -s "$T/chk.with" "$T/chk.without"; then ok "--check output is identical"; else bad "--check output is identical"; fi
has "--check still reports the match" "matches" "$T/chk.with"
[ ! -e "$STAMP" ] && ok "--check wrote no stamp" || bad "--check wrote no stamp"
rm -f "$DST/id_extra"
HOME="$H" SSH_SYNC_STAMP="$STAMP" bash "$SYNC" --check "$SRC" > "$T/chk.miss" 2>&1
has "--check reports a missing file regardless of the stamp" "missing  id_extra" "$T/chk.miss"

echo
echo "== sshd's rc and environment are never restored from iCloud (review r3, M6) =="
printf 'touch /tmp/ran-at-login\n' >"$SRC/rc"; printf 'PATH=/tmp\n' >"$SRC/environment"
touch -t 202503030000 "$SRC/rc" "$SRC/environment"
run
[ -e "$DST/rc" ] && bad "rc stays in iCloud" || ok "rc stays in iCloud"
[ -e "$DST/environment" ] && bad "environment stays in iCloud" || ok "environment stays in iCloud"
rm -f "$SRC/rc" "$SRC/environment"

echo
echo "== a differing known_hosts is replaced without a backup (it would pile up) =="
printf 'github.com ssh-ed25519 AAAAfleet\n' >"$SRC/known_hosts"; touch -t 202504040000 "$SRC/known_hosts"
printf 'other.example ssh-ed25519 AAAAlocal\n' >"$DST/known_hosts"
run
cmp -s "$SRC/known_hosts" "$DST/known_hosts" && ok "iCloud's known_hosts is in place" || bad "iCloud's known_hosts is in place"
is "no known_hosts backup" "$(find "$DST" -maxdepth 1 -name 'known_hosts.pre-fleet.*' | wc -l | tr -d ' ')" "0"
rm -f "$SRC/known_hosts"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1

# --- mutants: the suite must be able to fail --------------------------------
[ -n "${SSH_SYNC_NO_MUTANTS:-}" ] && exit 0
echo
echo "== mutants: the suite must catch a broken stamp gate =="
mut_fail=0
for m in "never:if false; then  # stamp-gate" "always:if true; then  # stamp-gate"; do
  name="${m%%:*}"; repl="${m#*:}"
  sed "s|^if stamp_fresh .*# stamp-gate\$|$repl|" "$W/scripts/sync-ssh-keys.sh" > "$T/mutant-$name.sh"
  if cmp -s "$T/mutant-$name.sh" "$W/scripts/sync-ssh-keys.sh"; then
    bad "mutant '$name' could not be built (gate marker not found)"; mut_fail=1; continue
  fi
  if SSH_SYNC_SUT="$T/mutant-$name.sh" SSH_SYNC_NO_MUTANTS=1 bash "$SUITE" > "$T/mutant-$name.out" 2>&1; then
    bad "the suite is GREEN against the '$name-skip' mutant (it should fail)"; mut_fail=1
  else
    ok "the suite fails against the '$name-skip' mutant ($(grep -c FAIL "$T/mutant-$name.out") checks red)"
  fi
done
printf '%d passed, %d failed (including mutants)\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] && [ "$mut_fail" -eq 0 ]
