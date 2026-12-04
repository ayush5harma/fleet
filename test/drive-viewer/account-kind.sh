#!/usr/bin/env bash
# Which account is "work" is declared (SC_WORK_ACCOUNT, from hosts/owner.nix),
# never recognised by a domain the scripts know.
#
#   bash test/drive-viewer/account-kind.sh
#
# The viewer keeps one deployment, one stamp and one pair of keys per account
# kind, so a wrong kind signs a work link with the personal key or the
# reverse. Until this test the kind was `case "$acct" in *<employer>*`, which
# is right for one company and wrong for every other (review of PR #305).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# shellcheck source=../../scripts/lib/paths.sh
. "$W/scripts/lib/paths.sh"

echo "================ sc_account_kind ================"
# Read by the sourced sc_account_kind, which shellcheck cannot follow.
# shellcheck disable=SC2034
SC_WORK_ACCOUNT='staff@corp.example'
is "the declared account is work"            "$(sc_account_kind 'staff@corp.example')" work
is "whatever its case"                       "$(sc_account_kind 'Staff@CORP.example')" work
is "another address at the company is not"   "$(sc_account_kind 'other@corp.example')" personal
is "an address that only contains it is not" "$(sc_account_kind 'xstaff@corp.example.org')" personal
is "an empty account is personal"            "$(sc_account_kind '')" personal
# shellcheck disable=SC2034
SC_WORK_ACCOUNT=''
is "with no work account declared, nothing is work" "$(sc_account_kind 'staff@corp.example')" personal
is "... not even an empty account"           "$(sc_account_kind '')" personal
unset SC_WORK_ACCOUNT
is "the same with the variable unset"        "$(sc_account_kind 'staff@corp.example')" personal

export HOME="$T/home"; mkdir -p "$HOME"
export SECRETS_ENC="$T/none.env.age" AGE_KEY_FILE="$T/none-identity.txt"
A="$T/My Drive/[01] Work/[04] Artifacts & Reports"; mkdir -p "$A"
printf '<html></html>\n' > "$A/Report (2026-12-03).html"
env_for() {  # env_for <drive account> <work account>
  printf "SC_ARTIFACTS_DIR='%s'\nSC_DRIVE_ACCOUNT='%s'\nSC_WORK_ACCOUNT='%s'\nSC_ARTIFACTS_LAYOUT=flat\n" "$A" "$1" "$2" > "$T/paths.env"
}
export SC_PATHS_ENV="$T/paths.env"
unset DRIVE_VIEWER_URL DRIVE_VIEWER_SIGNING_KEY_OVERRIDE DRIVE_VIEWER_OWNER_KEY_OVERRIDE

echo "================ artifact-url asks for that kind's viewer ================"
# With no secrets file the failure names the secret it wanted, which is the
# one observable trace of the kind that needs no deployment.
env_for 'staff@corp.example' 'staff@corp.example'
out="$(bash "$W/scripts/artifact-url.sh" "$A/Report (2026-12-03).html" 2>&1)"
case "$out" in *DRIVE_VIEWER_URL_WORK*) ok "the declared work account: the work viewer" ;; *) bad "work account did not ask for the work viewer: $out" ;; esac
env_for 'me@home.example' 'staff@corp.example'
out="$(bash "$W/scripts/artifact-url.sh" "$A/Report (2026-12-03).html" 2>&1)"
case "$out" in *DRIVE_VIEWER_URL_PERSONAL*) ok "any other account: the personal viewer" ;; *) bad "personal account did not ask for the personal viewer: $out" ;; esac
# A file in ANOTHER account's My Drive goes through that account's viewer,
# whichever account this host's own is: the kind is taken from the mount the
# file sits in, not from SC_DRIVE_ACCOUNT.
WM="$T/Library/CloudStorage/GoogleDrive-staff@corp.example/My Drive/[01] Work"; mkdir -p "$WM"
PM="$T/Library/CloudStorage/GoogleDrive-me@home.example/My Drive/[01] Personal"; mkdir -p "$PM"
printf '<html></html>\n' > "$WM/Elsewhere.html"; printf '<html></html>\n' > "$PM/Elsewhere.html"
env_for 'me@home.example' 'staff@corp.example'
out="$(bash "$W/scripts/artifact-url.sh" "$WM/Elsewhere.html" 2>&1)"
case "$out" in *DRIVE_VIEWER_URL_WORK*) ok "a file in the work account's mount, asked from a personal host: the work viewer" ;; *) bad "a work-mount file did not ask for the work viewer: $out" ;; esac
env_for 'staff@corp.example' 'staff@corp.example'
out="$(bash "$W/scripts/artifact-url.sh" "$PM/Elsewhere.html" 2>&1)"
case "$out" in *DRIVE_VIEWER_URL_PERSONAL*) ok "a file in a personal account's mount, asked from the work host: the personal viewer" ;; *) bad "a personal-mount file did not ask for the personal viewer: $out" ;; esac

echo "================ drive-viewer-keys names that kind's keys ================"
env_for 'staff@corp.example' 'staff@corp.example'
out="$(bash "$W/scripts/drive-viewer-keys.sh" status 2>&1)"
case "$out" in *"drive-viewer-keys (work)"*) ok "the declared work account: the work keys" ;; *) bad "work keys not chosen: $out" ;; esac
env_for 'me@home.example' 'staff@corp.example'
out="$(bash "$W/scripts/drive-viewer-keys.sh" status 2>&1)"
case "$out" in *"drive-viewer-keys (personal)"*) ok "any other account: the personal keys" ;; *) bad "personal keys not chosen: $out" ;; esac

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
