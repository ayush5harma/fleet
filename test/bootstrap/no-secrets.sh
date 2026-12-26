#!/usr/bin/env bash
# bootstrap.sh's iCloud step on a Mac that keeps no secrets, offline. A fork's
# or a starter flake's first Mac has no age key and no SSH folder in iCloud:
# the switch needs neither, so the bootstrapper goes on with a note instead
# of stopping. As soon as either one is there, the old rule holds: both are
# waited for, and a missing one stops the run. step_icloud is lifted out of
# the script verbatim and run against a scratch iCloud; nothing real is read.
#
#   bash test/bootstrap/no-secrets.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BS="$W/scripts/bootstrap.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }

lift() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$BS"; }
FNS="ic_pick materialise icloud_has_secrets flake_bundle have_bundle step_icloud"
{
  echo 'say() { printf "%s\n" "$*"; }; hdr() { printf "== %s ==\n" "$*"; }'
  echo 'ok() { printf "  [done] %s\n" "$*"; }; todo() { printf "  [todo] %s\n" "$*"; }'
  for f in $FNS; do
    # a one-line function ends on its own line
    grep "^$f() {.*}\$" "$BS" || lift "$f"
  done
} > "$T/lib.sh"
for f in $FNS; do
  grep -q "^$f() {" "$T/lib.sh" && ok "lifted $f" || bad "lifted $f"
done

run_icloud() {  # run_icloud: step_icloud against the scratch iCloud; prints, returns its status
  # shellcheck disable=SC2034  # read by the lifted functions
  ( ICLOUD="$T/icloud" ICLOUD_SYSTEM="$T/icloud/Documents/[90] System"
    HANDOVER_WAIT=2 SECRETS_GRACE=2 REPO_DIR=Github/my-macs
    # shellcheck source=/dev/null
    . "$T/lib.sh"; step_icloud ) 2>&1
}
SYS="$T/icloud/Documents/[90] System"

echo "== neither a key nor an SSH folder: no secrets, the run goes on =="
mkdir -p "$T/icloud/Documents"
out=$(run_icloud); rc=$?
is "exit 0" "$rc" "0"
says "it says this Mac has no secrets" "$out" "no secrets"
says "and how to start them on a first Mac" "$out" "secrets-init"
says "keeping the rule for a second Mac" "$out" "never a second secrets-init"
saysnt "it does not claim a key is present" "$out" "age key + SSH key present"

echo "== a key and an SSH key: both are taken, as before =="
mkdir -p "$SYS/SSH"; printf 'AGE-SECRET-KEY-DUMMY\n' > "$SYS/age-key.txt"; printf 'dummy\n' > "$SYS/SSH/id_ed25519"
out=$(run_icloud); rc=$?
is "exit 0" "$rc" "0"
says "both are present" "$out" "age key + SSH key present"
saysnt "no no-secrets note" "$out" "no secrets"

echo "== a key but no SSH key: the run stops, as before =="
rm -f "$SYS/SSH/id_ed25519"
out=$(run_icloud); rc=$?
is "exit 1" "$rc" "1"
says "it names the missing SSH key" "$out" "no SSH key in"

echo "== an SSH key but no key: the run stops, as before =="
printf 'dummy\n' > "$SYS/SSH/id_ed25519"; rm -f "$SYS/age-key.txt"
out=$(run_icloud); rc=$?
is "exit 1" "$rc" "1"
says "it names the missing key" "$out" "age-key.txt never materialised"

echo "== an empty SSH folder alone still means secrets are on their way =="
rm -f "$SYS/SSH/id_ed25519"
out=$(run_icloud); rc=$?
is "exit 1" "$rc" "1"
saysnt "no no-secrets note" "$out" "this Mac has no secrets"

echo "== the retired root spelling counts too =="
rm -rf "$SYS"; printf 'AGE-SECRET-KEY-DUMMY\n' > "$T/icloud/age-key.txt"
out=$(run_icloud); rc=$?
is "exit 1 (the root key, no SSH key)" "$rc" "1"
saysnt "no no-secrets note" "$out" "this Mac has no secrets"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
