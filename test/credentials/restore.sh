#!/usr/bin/env bash
# scripts/sync-credentials.sh against a scratch HOME, a scratch age identity,
# a scratch secrets.env.age and a scratch iCloud folder. Nothing real is read
# or written: the script derives every destination from $HOME, the age key
# and the ciphertext come from AGE_KEY_FILE and SECRETS_ENC, paths.env from
# SC_PATHS_ENV, and the iCloud folder is handed to it as an argument.
#
#   bash test/credentials/restore.sh
#
# Why each group is here. Issue #202: a fresh Mac needs the employer ssh
# identity, vault tokens, ~/.boto, ~/.npmrc and TablePro's connections back,
# and the ways this goes wrong are all quiet: overwriting a live credential
# that is newer than its copy (a refreshed vault token), resurrecting one
# deleted on purpose, putting a work credential on the personal Mac, and
# reading an evicted iCloud stub, which blocks with no timeout. 2026-10-26:
# the copy moved from plain files in iCloud (ADP is off) into secrets.env.age
# as CRED_<NAME>_B64, so the new ways are: a binary file or zip that does not
# survive base64 byte for byte, a restore that takes a stale iCloud copy over
# the secret, a fallback that happens silently or while the secrets merely
# could not be read, a purge that deletes a copy its secret does not match
# or that runs before secrets.env.age is pushed (then the iCloud copy is the
# only one off the Mac),
# and a value that reaches a command line, where every user can read it.
# The secrets here are throwaway markers; the suite asserts on modes, names,
# hashes and bytes, and never prints a file's content.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SYNC="$W/scripts/sync-credentials.sh"
LIB="$W/scripts/lib/fs.sh"
PROC="$W/scripts/lib/proc.sh"
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
lacks(){ case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }
yes_() { if "$@"; then echo yes; else echo no; fi; }
mode() { /usr/bin/stat -f '%Lp' "$1" 2>/dev/null; }

command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || {
  echo "  SKIP  age / age-keygen not on PATH"; echo; echo "0 passed, 0 failed"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
SRC="$T/icloud/Credentials"; mkdir -p "$SRC"; chmod 700 "$SRC"
# The scratch identity and ciphertext, for this script and every child it
# starts (secrets-edit included). ICLOUD_ROOT and SC_PATHS_ENV point into the
# scratch tree too, so no default can reach this Mac's real key.
K="$T/age-key.txt"; age-keygen -o "$K" 2>/dev/null; chmod 600 "$K"
ENC="$T/repo/secrets.env.age"; mkdir -p "$T/repo"
export AGE_KEY_FILE="$K" SECRETS_ENC="$ENC" ICLOUD_ROOT="$T/icloud-root" SC_PATHS_ENV="$T/paths.env"
unset SC_ROLE SC_CREDENTIALS_DIR SC_AGE_KEY SECRETS_AGE_KEY_FETCH_TIMEOUT CRED_SYNC_WAIT
# The table a switch renders, as a scratch file: every row held, and a second
# one in which this Mac only knows the names (what a Mac renders for another
# Mac's credentials). The role's name decides nothing since 2026-12-03, so
# paths.env carries none.
printf "SC_HOST='scratch'\n" > "$T/paths.env"
# shellcheck disable=SC1091
. "$W/test/lib/cred-table.sh"
cred_table_fixture "$T/cred-table" 1; cred_table_fixture "$T/cred-table-unheld" 0
export SC_CRED_TABLE="$T/cred-table"
seal() { printf '%s\n' "$@" | age -r "$(age-keygen -y "$K")" -o "$ENC"; }
seal "GH_TOKEN=dummy"
# The scratch repo the secrets file lives in, with a bare "origin": a purge
# needs secrets.env.age committed AND pushed as it is on disk.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
git init -q --bare -b main "$T/origin.git"
git -C "$T/repo" init -q -b main
git -C "$T/repo" remote add origin "$T/origin.git"
publish() {  # commit and push secrets.env.age as it is now
  git -C "$T/repo" add secrets.env.age && git -C "$T/repo" commit -qm "secrets" --allow-empty \
    && git -C "$T/repo" push -q -u origin main 2>/dev/null
}
publish
# plain <name>: one secret's value from the scratch file, for comparisons
# that never print it.
plain_value() { age --decrypt --identity "$K" "$ENC" 2>/dev/null | awk -v k="$1=" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }'; }
enc_sha() { /sbin/sha256 -q < "$ENC"; }

NAMES="workssh-id workssh-id.pub workssh-vault-token workssh-vault-token.addr boto npmrc vault-token"
dest() {
  case "$1" in
    workssh-id) echo ".workssh/id" ;;          workssh-id.pub) echo ".workssh/id.pub" ;;
    workssh-vault-token) echo ".workssh/vault-token" ;;
    workssh-vault-token.addr) echo ".workssh/vault-token.addr" ;;
    boto) echo ".boto" ;;                npmrc) echo ".npmrc" ;;
    vault-token) echo ".vault-token" ;;
  esac
}
secret_of() { printf 'CRED_%s_B64' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Z0-9' '_')"; }

# argv_watch <log> <cmd>...: a function per command, exported, that appends
# its argv to <log> and then runs the real one. A function wins over PATH in
# the script and in every bash it starts, so every command it runs BY NAME is
# logged, secrets-edit's included; printf and read are builtins and start no
# process, so they have no argv to leak.
WATCHED="base64 tr mktemp cp chmod touch mv rm dirname basename find unzip ditto awk sed grep cat wc cmp age age-keygen mkdir shasum readlink id bash env head cut"
argv_watch() {
  local log=$1 c; shift
  for c in "$@"; do
    eval "$c() { printf '%s\\n' \"$c \$*\" >> '$log'; command $c \"\$@\"; }"
    # shellcheck disable=SC2163
    export -f "$c"
  done
}

# The source Mac: live files, one of them binary (an ssh key is), and a
# TablePro folder holding a binary database beside connections.json.
HS="$T/source"; mkdir -p "$HS/.workssh"
for n in $NAMES; do printf 'marker-%s\n' "$n" > "$HS/$(dest "$n")"; chmod 600 "$HS/$(dest "$n")"; done
head -c 4096 /dev/urandom > "$HS/.workssh/id"; chmod 600 "$HS/.workssh/id"
TPS="$HS/Library/Application Support/TablePro"; mkdir -p "$TPS"
printf '{"connections":["marker-tp"]}\n' > "$TPS/connections.json"
head -c 65536 /dev/urandom > "$TPS/query_history.db"

run()   { HOME="$1" bash "$SYNC" "${@:2}" "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"; }
out()   { cat "$T/out"; }
rc()    { cat "$T/rc"; }

echo "== --capture stores every live file in secrets.env.age, nothing in iCloud =="
: > "$T/argv.log"
( argv_watch "$T/argv.log" $WATCHED; HOME="$HS" bash "$SYNC" --capture "$SRC" ) >"$T/out" 2>&1; echo $? > "$T/rc"
is "exit 0" "$(rc)" "0"
says "it names what it captured" "$(out)" "Captured into secrets.env.age: workssh-id, workssh-id.pub"
says "TablePro too" "$(out)" "tablepro"
says "and says to commit and push the file" "$(out)" "git add secrets.env.age"
lacks "output never carries a content" "$(out)" "marker-"
for n in $NAMES; do
  if plain_value "$(secret_of "$n")" | base64 --decode 2>/dev/null | cmp -s - "$HS/$(dest "$n")"; then ok "secret holds $n byte for byte"; else bad "secret holds $n byte for byte"; fi
done
is "the iCloud folder was not written" "$(find "$SRC" -type f | wc -l | tr -d ' ')" "0"
is "no PREV zip on a first capture" "$(plain_value CRED_TABLEPRO_SUPPORT_PREV_ZIP_B64)" ""
is "GH_TOKEN, there before, is untouched" "$(plain_value GH_TOKEN)" "dummy"
for n in $NAMES; do
  if grep -qF "marker-$n" "$T/argv.log"; then bad "no argv carried $n"; else ok "no argv carried $n"; fi
done
v="$(plain_value CRED_BOTO_B64)"
if [ -n "$v" ] && grep -qF "$v" "$T/argv.log"; then bad "no argv carried a base64 value"; else ok "no argv carried a base64 value"; fi
if [ -s "$T/argv.log" ] && grep -q '^bash .*secrets-edit' "$T/argv.log"; then ok "the watch saw secrets-edit run"; else bad "the watch saw secrets-edit run"; fi
if [ "$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'sync-credentials.*' -newer "$K" 2>/dev/null | wc -l | tr -d ' ')" = 0 ]; then ok "no private temp directory left behind"; else bad "no private temp directory left behind"; fi

echo
echo "== a second capture changes nothing; a changed file is the only one captured =="
before="$(enc_sha)"
run "$HS" --capture
is "exit 0" "$(rc)" "0"
says "it says there is nothing to capture" "$(out)" "nothing to capture"
is "secrets.env.age was not rewritten" "$(enc_sha)" "$before"
is "secrets-edit left no temp file beside secrets.env.age" "$(find "$T/repo" -maxdepth 1 -name '.secrets.env.age.*' | wc -l | tr -d ' ')" "0"
printf 'rotated-boto\n' > "$HS/.boto"
run "$HS" --capture
is "only the changed one is named" "$(out | grep Captured)" "  Captured into secrets.env.age: boto"
if plain_value CRED_BOTO_B64 | base64 --decode | cmp -s - "$HS/.boto"; then ok "the secret holds the new bytes"; else bad "the secret holds the new bytes"; fi
lacks "and never the content" "$(out)" "rotated-boto"
mv "$HS/.npmrc" "$T/npmrc.away"
run "$HS" --capture
if [ -n "$(plain_value CRED_NPMRC_B64)" ]; then ok "a live file that vanished never deletes its secret"; else bad "a live file that vanished never deletes its secret"; fi
mv "$T/npmrc.away" "$HS/.npmrc"

echo
echo "== TablePro: captured when connections.json changes, the old zip kept as PREV =="
head -c 1000 /dev/urandom >> "$TPS/query_history.db"
before="$(enc_sha)"
run "$HS" --capture
is "a changed history alone is not a capture" "$(enc_sha)" "$before"
old_zip="$(plain_value CRED_TABLEPRO_SUPPORT_ZIP_B64)"
printf '{"connections":["marker-tp-2"]}\n' > "$TPS/connections.json"
run "$HS" --capture
says "changed connections are captured" "$(out)" "Captured into secrets.env.age: tablepro"
prev_zip="$(plain_value CRED_TABLEPRO_SUPPORT_PREV_ZIP_B64)"
is "the replaced zip is the PREV secret" "$(printf '%s' "$prev_zip" | /sbin/sha256 -q)" "$(printf '%s' "$old_zip" | /sbin/sha256 -q)"
unset prev_zip
plain_value CRED_TABLEPRO_SUPPORT_ZIP_B64 | base64 --decode > "$T/stored.zip"
if /usr/bin/unzip -p "$T/stored.zip" TablePro/connections.json | cmp -s - "$TPS/connections.json"; then ok "the stored zip holds the new connections.json"; else bad "the stored zip holds the new connections.json"; fi

echo
echo "== an absent destination is restored from the secret, with the right modes =="
H="$T/home"; mkdir -p "$H"
# iCloud holds OTHER bytes for every name: the secret must win.
for n in $NAMES; do printf 'icloud-%s\n' "$n" > "$SRC/$n"; chmod 600 "$SRC/$n"; done
: > "$T/argv.log"
( argv_watch "$T/argv.log" $WATCHED; HOME="$H" bash "$SYNC" "$SRC" ) >"$T/out" 2>&1; echo $? > "$T/rc"
is "exit 0" "$(rc)" "0"
for n in $NAMES; do
  if cmp -s "$HS/$(dest "$n")" "$H/$(dest "$n")"; then ok "restored $n from the secret, not iCloud"; else bad "restored $n from the secret, not iCloud"; fi
done
is "id is 0600"                  "$(mode "$H/.workssh/id")" "600"
is "id.pub is 0600"              "$(mode "$H/.workssh/id.pub")" "600"
is ".boto is 0600"               "$(mode "$H/.boto")" "600"
is ".npmrc is 0600"              "$(mode "$H/.npmrc")" "600"
is ".vault-token is 0600"        "$(mode "$H/.vault-token")" "600"
is "the .workssh directory is 0700" "$(mode "$H/.workssh")" "700"
TP="$H/Library/Application Support/TablePro"
if cmp -s "$TPS/query_history.db" "$TP/query_history.db" && cmp -s "$TPS/connections.json" "$TP/connections.json"; then
  ok "TablePro restored from the secret's zip, binary file byte for byte"; else bad "TablePro restored from the secret's zip, binary file byte for byte"; fi
says  "output names the source" "$(out)" "from secrets.env.age"
lacks "no fallback warning when every secret is set" "$(out)" "WARNING"
lacks "output never carries a file's content" "$(out)" "marker-"
says  "a vault token restore says it may have expired" "$(out)" "vault login"
if grep -qF "marker-" "$T/argv.log" || grep -qF "$(plain_value CRED_NPMRC_B64)" "$T/argv.log"; then bad "no argv carried a credential during the restore"; else ok "no argv carried a credential during the restore"; fi
if [ "$(find "$H" -maxdepth 3 -name '.*.??????' | wc -l | tr -d ' ')" = 0 ]; then ok "no temp file left behind"; else bad "no temp file left behind"; fi

echo
echo "== present and identical: nothing to do, nothing printed =="
sum1="$(cd "$H" && find . -type f -exec /usr/bin/stat -f '%N %m %Lp' {} + | sort)"
run "$H"
is "exit 0" "$(rc)" "0"
is "silent" "$(out)" ""
is "second run changes no file or mode" "$(cd "$H" && find . -type f -exec /usr/bin/stat -f '%N %m %Lp' {} + | sort)" "$sum1"

echo
echo "== present and different: untouched and silent; --check says so =="
printf 'live-rotated\n' > "$H/.vault-token"
run "$H"
is "the live file is untouched" "$(cat "$H/.vault-token")" "live-rotated"
is "a switch says nothing about it" "$(out)" ""
run "$H" --check
says "--check: differs from the secret" "$(out)" "differs  vault-token: ~/.vault-token differs from secrets.env.age"
says "with both ways to settle it" "$(out)" "mv ~/.vault-token ~/.vault-token.old && sync-credentials --force vault-token"
is "--check exits 0 for a difference alone" "$(rc)" "0"
lacks "--check never carries a content" "$(out)" "live-rotated"

echo
echo "== a credential deleted on purpose stays deleted; --force brings it back =="
rm -f "$H/.npmrc"
run "$H"
is "a held credential is not restored again" "$(yes_ [ -e "$H/.npmrc" ])" "no"
run "$H" --check
says "--check lists it as removed" "$(out)" "removed  npmrc"
is "a removed credential is not missing" "$(rc)" "0"
run "$H" --force npmrc
is "--force exit 0" "$(rc)" "0"
if cmp -s "$HS/.npmrc" "$H/.npmrc"; then ok "--force restores it from the secret"; else bad "--force restores it from the secret"; fi
run "$H" --force npmrc
is "--force onto a present file refuses" "$(rc)" "1"
says "and says why" "$(out)" "never overwritten"
run "$H" --force no-such-name
is "--force of an unknown name: exit 2" "$(rc)" "2"

echo
echo "== a live symlink and a symlinked ~/.workssh are never written through =="
rm -f "$H/.npmrc"; ln -s "$T/elsewhere" "$H/.npmrc"
run "$H" --force npmrc
is "--force onto a symlink refuses" "$(rc)" "1"
is "nothing was written through it" "$(yes_ [ -e "$T/elsewhere" ])" "no"
rm -f "$H/.npmrc"
H7="$T/home7"; mkdir -p "$H7" "$T/workssh-target"; ln -s "$T/workssh-target" "$H7/.workssh"
run "$H7"
is "nothing lands in the symlink's target" "$(find "$T/workssh-target" -type f | wc -l | tr -d ' ')" "0"
says "and it says why" "$(out)" "is a symlink"

echo
echo "== no secret for a name: the iCloud copy, with ONE warning naming --capture =="
full="$(age --decrypt --identity "$K" "$ENC")"
printf '%s\n' "$full" | grep -v '^CRED_NPMRC_B64=' | age -r "$(age-keygen -y "$K")" -o "$ENC"
H2="$T/home2"; mkdir -p "$H2"
run "$H2"
is "exit 0" "$(rc)" "0"
is "npmrc came from the iCloud copy" "$(cat "$H2/.npmrc")" "icloud-npmrc"
if cmp -s "$HS/.boto" "$H2/.boto"; then ok "the others still came from their secrets"; else bad "the others still came from their secrets"; fi
is "exactly one warning line" "$(out | grep -c WARNING)" "1"
says "naming the name" "$(out | grep WARNING)" "npmrc"
says "and sync-credentials --capture" "$(out | grep WARNING)" "sync-credentials --capture"
run "$H2" --check
says "--check: the live npmrc is uncaptured" "$(out)" "uncaptured npmrc"
says "--check: its iCloud copy is not in the secrets yet" "$(out)" "plaintext npmrc: the iCloud copy is not in secrets.env.age yet"
rm -f "$SRC/npmrc"
H2b="$T/home2b"; mkdir -p "$H2b"
run "$H2b" --check
says "--check: in neither" "$(out)" "missing  npmrc -> ~/.npmrc (in neither secrets.env.age nor iCloud"
printf 'icloud-npmrc\n' > "$SRC/npmrc"
run "$H2b" --check
says "--check: in iCloud only" "$(out)" "missing  npmrc -> ~/.npmrc (in iCloud only"
says "--check: in the secrets" "$(out)" "missing  boto -> ~/.boto (in secrets.env.age"
is "--check exits 1 with credentials missing" "$(rc)" "1"
is "--check wrote nothing" "$(find "$H2b" -type f | wc -l | tr -d ' ')" "0"
printf '%s\n' "$full" | age -r "$(age-keygen -y "$K")" -o "$ENC"

echo
echo "== secrets.env.age not readable: no fallback, nothing restored, said once =="
H3="$T/home3"; mkdir -p "$H3"
HOME="$H3" AGE_KEY_FILE="$T/absent-key.txt" bash "$SYNC" "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"
is "exit 0" "$(rc)" "0"
is "nothing was written" "$(find "$H3" -type f ! -path '*/.local/state/*' | wc -l | tr -d ' ')" "0"
says "it says the secrets were not readable" "$(out)" "not readable here yet"
is "in one line" "$(out | grep -c .)" "1"
HOME="$H3" AGE_KEY_FILE="$T/absent-key.txt" bash "$SYNC" --check "$SRC" >"$T/out" 2>&1
says "--check: unknown" "$(out)" "unknown  secrets.env.age is not readable here"
says "--check: missing, read the secrets first" "$(out)" "missing  boto -> ~/.boto (secrets.env.age is not readable here"
HOME="$H3" AGE_KEY_FILE="$T/absent-key.txt" bash "$SYNC" --capture "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"
is "--capture refuses" "$(rc)" "1"
HOME="$H3" AGE_KEY_FILE="$T/absent-key.txt" bash "$SYNC" --purge-icloud "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"
is "--purge-icloud refuses" "$(rc)" "1"
is "and deletes nothing" "$(find "$SRC" -type f | wc -l | tr -d ' ')" "7"

echo
echo "== a binary zip survives base64 byte for byte =="
mkdir -p "$T/zipsrc/TablePro"; head -c 200000 /dev/urandom > "$T/zipsrc/TablePro/blob.bin"
printf '{"connections":["z"]}\n' > "$T/zipsrc/TablePro/connections.json"
( cd "$T/zipsrc" && /usr/bin/zip -q -r "$T/plain.zip" TablePro )
printf '%s\n' "$full" | grep -v '^CRED_TABLEPRO' | { cat; printf 'CRED_TABLEPRO_SUPPORT_ZIP_B64=%s\n' "$(base64 < "$T/plain.zip" | tr -d '\n')"; } \
  | age -r "$(age-keygen -y "$K")" -o "$ENC"
if plain_value CRED_TABLEPRO_SUPPORT_ZIP_B64 | base64 --decode | cmp -s - "$T/plain.zip"; then ok "decoded secret == the zip"; else bad "decoded secret == the zip"; fi
cp "$T/plain.zip" "$SRC/tablepro-support.zip"
run "$H" --check
says "--check hashes the decoded secret against the iCloud zip" "$(out)" "plaintext tablepro-support.zip: the iCloud copy matches CRED_TABLEPRO_SUPPORT_ZIP_B64"
H8="$T/home8"; mkdir -p "$H8"
run "$H8"
if cmp -s "$T/zipsrc/TablePro/blob.bin" "$H8/Library/Application Support/TablePro/blob.bin"; then ok "the restored folder holds the binary byte for byte"; else bad "the restored folder holds the binary byte for byte"; fi

echo
echo "== --check: plain-text iCloud copies against their secret =="
printf '%s\n' "$full" | age -r "$(age-keygen -y "$K")" -o "$ENC"
for n in $NAMES; do cp "$HS/$(dest "$n")" "$SRC/$n"; done
printf 'stale\n' > "$SRC/boto"
H4="$T/home4"; mkdir -p "$H4"; run "$H4"
REQLOG="$T/req.log"; : > "$REQLOG"
cat > "$T/request.sh" <<'EOF'
#!/bin/bash
printf '%s\n' "$1" >> "$REQLOG"
[ -z "${REQ_LAND:-}" ] || rm -f "$1.stub"
echo requested
EOF
chmod +x "$T/request.sh"
drive() {   # drive <HOME> <args...>: sourced after the has_local_bytes stub
  local home=$1; shift
  HOME="$home" REQLOG="$REQLOG" REQ_LAND="${REQ_LAND:-}" CLOUD_FETCH_REQUEST_CMD="$T/request.sh" \
    CLOUD_FETCH_POLL=0.01 CRED_SYNC_WAIT="${CRED_SYNC_WAIT_T:-1}" bash -c '
      . "$1"; . "$2"
      has_local_bytes() { [ -f "$1" ] && [ ! -e "$1.stub" ]; }
      shift 2
      . "$@"' _ "$LIB" "$PROC" "$SYNC" "$@" >"$T/out" 2>&1
  echo $? > "$T/rc"
}
touch "$SRC/vault-token.stub"
drive "$H4" --check "$SRC"
says "an identical copy stays while secrets.env.age is not pushed" "$(out)" "plaintext npmrc: the iCloud copy matches CRED_NPMRC_B64, but it stays: secrets.env.age is not committed and pushed"
publish
drive "$H4" --check "$SRC"
says "once pushed, an identical copy can be purged" "$(out)" "plaintext npmrc: the iCloud copy matches CRED_NPMRC_B64, and secrets.env.age is pushed (sync-credentials --purge-icloud moves it to the Trash)"
says "a different copy is kept by the purge" "$(out)" "plaintext boto: the iCloud copy differs from secrets.env.age"
says "an evicted copy is not compared" "$(out)" "plaintext vault-token: the iCloud copy is evicted, not compared"
is "and --check never requested it" "$(wc -l < "$REQLOG" | tr -d ' ')" "0"
lacks "no missing, uncaptured or differs on a restored Mac" "$(out)" "missing  "
is "--check exits 0" "$(rc)" "0"

echo
echo "== --purge-icloud refuses unless secrets.env.age is committed and pushed =="
n_src="$(find "$SRC" -type f | wc -l | tr -d ' ')"
printf '%s\n' "$full" | age -r "$(age-keygen -y "$K")" -o "$ENC"   # same secrets, new ciphertext: a change not committed
run "$H4" --purge-icloud
is "an uncommitted secrets.env.age: refused, exit 1" "$(rc)" "1"
says "with the reason" "$(out)" "not purging: secrets.env.age is not committed and pushed"
is "nothing moved" "$(find "$SRC" -type f | wc -l | tr -d ' ')" "$n_src"
git -C "$T/repo" commit -qam "local only"
run "$H4" --purge-icloud
is "committed but not pushed: refused" "$(rc)" "1"
is "nothing moved" "$(find "$SRC" -type f | wc -l | tr -d ' ')" "$n_src"
SECRETS_ENC="$T/loose/secrets.env.age" HOME="$H4" bash -c 'mkdir -p "$(dirname "$SECRETS_ENC")"; cp "$1" "$SECRETS_ENC"; bash "$2" --purge-icloud "$3"' _ "$ENC" "$SYNC" "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"
is "a secrets.env.age git does not track: refused" "$(rc)" "1"
says "with the reason" "$(out)" "not a file git tracks"
git -C "$T/repo" push -q 2>/dev/null

echo
echo "== --purge-icloud moves only byte-identical copies, to the Trash =="
REQ_LAND="" drive "$H4" --purge-icloud "$SRC"
is "exit 0" "$(rc)" "0"
is "an identical copy is gone from iCloud" "$(yes_ [ -e "$SRC/npmrc" ])" "no"
says "and reported" "$(out)" "moved    npmrc from iCloud to the Trash (byte-identical to CRED_NPMRC_B64)"
trashed="$(find "$H4/.Trash" -name 'npmrc.purged-*' | head -1)"
if [ -n "$trashed" ] && cmp -s "$trashed" "$HS/.npmrc"; then ok "the Trash holds it, byte for byte"; else bad "the Trash holds it, byte for byte"; fi
is "a different copy is kept" "$(cat "$SRC/boto")" "stale"
says "and reported" "$(out)" "kept     boto: differs from its secret"
is "a still-evicted copy is kept" "$(yes_ [ -e "$SRC/vault-token" ])" "yes"
says "and reported" "$(out)" "kept     vault-token: still evicted"
REQ_LAND=1 drive "$H4" --purge-icloud "$SRC"
is "once it lands it is compared, and deleted" "$(yes_ [ -e "$SRC/vault-token" ])" "no"
printf 'unknown\n' > "$SRC/tablepro-support.prev.zip"
full_nozip="$(printf '%s\n' "$full" | grep -v '^CRED_TABLEPRO')"
printf '%s\n' "$full_nozip" | age -r "$(age-keygen -y "$K")" -o "$ENC"; publish
cp "$T/plain.zip" "$SRC/tablepro-support.zip"
run "$H4" --purge-icloud
says "a copy no secret holds is kept" "$(out)" "kept     tablepro-support.zip: no secret holds it yet"
printf '%s\n' "$full" | age -r "$(age-keygen -y "$K")" -o "$ENC"; publish
plain_value CRED_TABLEPRO_SUPPORT_PREV_ZIP_B64 | base64 --decode > "$SRC/tablepro-support.prev.zip"
run "$H4" --purge-icloud
is "the PREV zip is moved when its secret matches" "$(yes_ [ -e "$SRC/tablepro-support.prev.zip" ])" "no"
is "a zip matching neither secret is kept" "$(yes_ [ -e "$SRC/tablepro-support.zip" ])" "yes"
lacks "the purge never prints a content" "$(out)" "marker-"

echo
echo "== an evicted iCloud fallback source is requested, then restored =="
printf '%s\n' "$full" | grep -v '^CRED_BOTO_B64=' | age -r "$(age-keygen -y "$K")" -o "$ENC"
printf 'icloud-boto\n' > "$SRC/boto"; touch "$SRC/boto.stub"; : > "$REQLOG"
H5="$T/home5"; mkdir -p "$H5"
REQ_LAND="" drive "$H5" "$SRC"
is "exit 0 when a stub never lands" "$(rc)" "0"
is "nothing was read or written for the stub" "$(yes_ [ -e "$H5/.boto" ])" "no"
says "it was requested from the cloud" "$(cat "$REQLOG")" "boto"
says "and reported as still evicted" "$(out)" "evicted"
REQ_LAND=1 drive "$H5" "$SRC"
is "restored after the stub lands" "$(cat "$H5/.boto" 2>/dev/null)" "icloud-boto"
H6="$T/home6"; mkdir -p "$H6"; touch "$SRC/boto.stub"
s0=$SECONDS
CRED_SYNC_WAIT_T=0 drive "$H6" "$SRC"
if [ $((SECONDS - s0)) -le 5 ]; then ok "activation's zero wait returns within 5 s"; else bad "activation's zero wait returns within 5 s"; fi
is "and the stub was not read" "$(yes_ [ -e "$H6/.boto" ])" "no"
rm -f "$SRC/boto.stub"
printf '%s\n' "$full" | age -r "$(age-keygen -y "$K")" -o "$ENC"

echo
echo "== held: a credential this Mac only knows the name of never reaches, or leaves, it =="
HP="$T/homep"; mkdir -p "$HP"
SC_CRED_TABLE="$T/cred-table-unheld" HOME="$HP" bash "$SYNC" "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"
is "personal: exit 0" "$(rc)" "0"
is "personal: nothing restored" "$(find "$HP" -type f | wc -l | tr -d ' ')" "0"
is "personal: silent" "$(out)" ""
printf 'personal-boto\n' > "$HP/.boto"
before="$(enc_sha)"
SC_CRED_TABLE="$T/cred-table-unheld" HOME="$HP" bash "$SYNC" --capture "$SRC" >"$T/out" 2>&1
is "personal: a live work file is never captured" "$(enc_sha)" "$before"
SC_CRED_TABLE="$T/cred-table-unheld" HOME="$HP" bash "$SYNC" --check "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"
is "personal: --check exits 0" "$(rc)" "0"
says "personal: --check says nothing is declared for it" "$(out)" "no local-only credentials"
n_before="$(find "$SRC" -type f | wc -l | tr -d ' ')"
SC_CRED_TABLE="$T/cred-table-unheld" HOME="$HP" bash "$SYNC" --purge-icloud "$SRC" >"$T/out" 2>&1
is "personal: --purge-icloud deletes nothing" "$(find "$SRC" -type f | wc -l | tr -d ' ')" "$n_before"
SC_CRED_TABLE="$T/cred-table-unheld" HOME="$HP" bash "$SYNC" --force boto "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"
is "--force of a row this Mac does not hold is refused" "$(rc)" "2"
SC_CRED_TABLE="$T/cred-table-unheld" HOME="$HP" bash "$SYNC" --force tablepro "$SRC" >"$T/out" 2>&1; echo $? > "$T/rc"
is "... and of TablePro where it is off" "$(rc)" "2"
# The role's name decides nothing: the same rows, held, are restored on a Mac
# whose role is called personal (until 2026-12-03 the rows said "work").
HR="$T/homer"; mkdir -p "$HR"
SC_ROLE=personal HOME="$HR" bash "$SYNC" "$SRC" >"$T/out" 2>&1
is "held rows are restored whatever the role is called" "$(yes_ [ -f "$HR/.boto" ])" "yes"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
