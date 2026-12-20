#!/usr/bin/env bash
# What `pending` says about the local-only credentials (issue #202), against a
# scratch HOME, a scratch age identity and secrets.env.age, and a scratch
# iCloud folder. It must be SILENT once the credentials are in place and in
# the secrets (or deleted on purpose, or on the personal Mac), name the
# missing ones in one item per reason -- something holds them (a restore
# fixes it) or nothing does (a human recreates them) -- name a live file the
# secrets do not hold or hold an older copy of (only the owner can capture
# and commit it), name a plain-text iCloud copy left behind once its secret
# exists, and always exit 0. Only the credentials lines are examined: this
# Mac's other pending items are none of this suite's business.
#
# Not covered here because they read the real machine: the Xcode provisioning
# profile item (needs /Applications/Xcode.app) and the MDM item (needs
# `profiles status`).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PS="$W/scripts/pending-setup.sh"
SYNC="$W/scripts/sync-credentials.sh"
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
lacks(){ case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }

command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || {
  echo "  SKIP  age / age-keygen not on PATH"; echo; echo "pending.sh: 0 passed, 0 failed"; exit 77; }

K="$T/age-key.txt"; age-keygen -o "$K" 2>/dev/null
ENC="$T/repo/secrets.env.age"; mkdir -p "$T/repo"
export AGE_KEY_FILE="$K" SECRETS_ENC="$ENC" ICLOUD_ROOT="$T/icloud-root"
unset SC_ROLE SC_CREDENTIALS_DIR SC_AGE_KEY
printf 'GH_TOKEN=dummy\n' | age -r "$(age-keygen -y "$K")" -o "$ENC"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
git init -q --bare -b main "$T/origin.git"; git -C "$T/repo" init -q -b main; git -C "$T/repo" remote add origin "$T/origin.git"
publish() { git -C "$T/repo" add secrets.env.age && git -C "$T/repo" commit -qm s --allow-empty && git -C "$T/repo" push -q -u origin main 2>/dev/null; }
publish

H="$T/home"; SRC="$T/icloud/Credentials"; HS="$T/source"
mkdir -p "$H" "$SRC" "$HS/.workssh"
for d in .workssh/id .workssh/id.pub .workssh/vault-token .workssh/vault-token.addr .boto .npmrc .vault-token; do
  printf 'x-%s\n' "$d" > "$HS/$d"
done
mkdir -p "$HS/Library/Application Support/TablePro"
printf '{}\n' > "$HS/Library/Application Support/TablePro/connections.json"
printf "SC_SYSTEM_REPO='%s'\nSC_CREDENTIALS_DIR='%s'\nSC_ROLE='work'\nSC_HOST='ScratchHost'\n" "$W" "$SRC" > "$T/paths.env"
export SC_PATHS_ENV="$T/paths.env"
# The credential table a switch renders (issue #359), as scratch files.
# shellcheck disable=SC1091
. "$W/test/lib/cred-table.sh"
cred_table_fixture "$T/cred-table" 1; cred_table_fixture "$T/cred-table-unheld" 0
export SC_CRED_TABLE="$T/cred-table"

pend() { HOME="$H" bash "$PS" 2>&1 | /usr/bin/grep -E -A1 'Credentials (not restored|missing|on this Mac)|Plain-text credential'; }
rc()   { HOME="$H" bash "$PS" >/dev/null 2>&1; echo $?; }

echo "== nothing captured, nothing restored: one item per reason =="
printf 'icloud-boto\n' > "$SRC/boto"
out="$(pend)"
says "a credential only iCloud holds is restorable"  "$out" "Credentials not restored on this Mac yet: boto"
says "and the command is sync-credentials"           "$out" "sync-credentials    #"
says "and mentions vault login"                      "$out" "vault login"
says "the rest are held by nothing"                  "$out" "in neither secrets.env.age nor the iCloud backup: workssh-id"
says "and says how to capture them"                  "$out" "sync-credentials --capture"
case "$(printf '%s\n' "$out" | grep 'in neither')" in *boto*) bad "the lost item does not name the restorable one" ;; *) ok "the lost item does not name the restorable one" ;; esac
is   "exit 0"                                        "$(rc)" "0"

echo "== a live file the secrets do not hold is drift =="
H="$HS"
out="$(pend)"
says "uncaptured files are named"  "$out" "Credentials on this Mac that secrets.env.age does not hold yet, or holds an older copy of: workssh-id"
says "TablePro too"                "$out" "tablepro"
says "with --capture and the commit" "$out" "sync-credentials --capture    # then commit and push secrets.env.age"

echo "== captured: silent on the source Mac, except the iCloud copy left behind =="
HOME="$HS" bash "$SYNC" --capture "$SRC" >/dev/null 2>&1
cp "$HS/.boto" "$SRC/boto"
out="$(pend)"
lacks "no drift once captured"     "$out" "does not hold yet"
lacks "no purge offered before secrets.env.age is pushed" "$out" "sync-credentials --purge-icloud"
publish
out="$(pend)"
says "once pushed, the identical copy is named" "$out" "identical to their secret in the pushed secrets.env.age: boto"
says "with the purge"              "$out" "sync-credentials --purge-icloud"
printf 'other\n' > "$SRC/npmrc"
out="$(pend)"
says "a copy that differs is its own item" "$out" "not shown identical to their secret: npmrc"
case "$(printf '%s\n' "$out" | grep 'pushed secrets.env.age')" in *npmrc*) bad "the purge item names only identical copies" ;; *) ok "the purge item names only identical copies" ;; esac
HOME="$HS" bash "$SYNC" --purge-icloud "$SRC" >/dev/null 2>&1
lacks "the purge item clears once purged" "$(pend)" "pushed secrets.env.age"
rm -f "$SRC/npmrc"
is "silent once the odd copy is gone too" "$(pend)" ""

echo "== a changed live file is drift again =="
printf 'rotated\n' > "$HS/.vault-token"
says "differs is named" "$(pend)" "holds an older copy of: vault-token"
HOME="$HS" bash "$SYNC" --capture "$SRC" >/dev/null 2>&1; publish

echo "== a fresh Mac restores from the secrets; then silent =="
H="$T/home2"; mkdir -p "$H"
out="$(pend)"
says "the restorable ones are one item" "$out" "Credentials not restored on this Mac yet: workssh-id"
lacks "nothing is lost"                 "$out" "in neither"
HOME="$H" bash "$SYNC" "$SRC" >/dev/null 2>&1
is "silent after the restore" "$(pend)" ""

echo "== a credential deleted on purpose is not a pending item =="
rm -f "$H/.boto"
is "silent" "$(pend)" ""

echo "== secrets.env.age unreadable: named as restorable, never as lost =="
H="$T/home3"; mkdir -p "$H"
out="$(AGE_KEY_FILE="$T/absent.txt" pend)"
says "restorable"   "$out" "Credentials not restored on this Mac yet: workssh-id"
lacks "never lost"  "$out" "in neither"

echo "== a Mac that holds none of the rows has no credentials item at all =="
H="$T/home4"; mkdir -p "$H"
export SC_CRED_TABLE="$T/cred-table-unheld"
is "silent" "$(pend)" ""
is "... and no table item either" "$(HOME="$H" bash "$PS" 2>&1 | /usr/bin/grep -c 'credentials cannot be checked')" "0"

echo "== no credential table: an item of its own, never silence =="
H="$T/home5"; mkdir -p "$H"
export SC_CRED_TABLE="$T/absent-table"
out="$(HOME="$H" bash "$PS" 2>&1 | /usr/bin/grep -A1 'credentials cannot be checked')"
says "named"                    "$out" "The local-only credentials cannot be checked: this Mac renders no credential table"
says "with a switch as the fix" "$out" "nix-switch"
is "no other credentials item beside it" "$(pend)" ""
export SC_CRED_TABLE="$T/cred-table"

printf '\npending.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
