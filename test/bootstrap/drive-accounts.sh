#!/usr/bin/env bash
# Which Google Drive accounts bootstrap expects, per host (the owner's
# decision, 2026-10-07: "personal only should be mounted on the personal Mac"): the
# work account on both Macs, the personal one on the personal Mac only. The Macs
# are two invented ones, a personal and a work Mac with a work account
# (test/lib/two-macs.sh), and the bootstrap.sh driven is the one the flake
# renders for them: this checkout's script with their host block. Two halves.
# (1) That bootstrap.sh, --auths and --status, unattended with a scratch
# HOME whose ~/.local/bin holds a stub `scutil` (bootstrap puts that
# directory first on PATH), so the host is whatever the stub says. (2) The
# Drive functions lifted out of bootstrap.sh by name and run against a
# scratch ~/Library/CloudStorage, with HOST set the way pick_host sets it and
# unset the way --auths leaves it.
#
#   bash test/bootstrap/drive-accounts.sh
# Variables set here are read inside the check strings.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# nix may be off PATH while the default profile has it (as test/lib/hosts.sh
# allows).
command -v nix >/dev/null 2>&1 || PATH="$PATH:/nix/var/nix/profiles/default/bin"
command -v nix >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { echo "SKIP: nix and jq are needed"; exit 77; }
# shellcheck source=test/lib/two-macs.sh
. "$W/test/lib/two-macs.sh"
two_macs "$T/flake" || exit 1
# shellcheck disable=SC1091
. "$T/flake/test/lib/hosts.sh"
BS="$T/flake/scripts/bootstrap.sh"
# The block the flake would publish for these Macs, by its own renderer.
nix eval --raw "path:$T/flake#packages.aarch64-darwin.bootstrap.text" > "$T/bootstrap.sh" 2>"$T/nix.err" \
  && cp "$T/bootstrap.sh" "$BS" \
  || { printf 'FAIL  bootstrap.sh did not render: %s\n' "$(grep error "$T/nix.err" | tail -1)"; exit 1; }
WORK="$REG_WORK_ACCOUNT"
PERS="$REG_PERSONAL_ACCOUNT"
H="$T/home"; BIN="$H/.local/bin"; mkdir -p "$BIN"
cat >"$BIN/scutil" <<'STUB'
#!/bin/sh
cat "$HOME/hostname"
STUB
chmod +x "$BIN/scutil"

bs() {   # bs <flag>: the real bootstrap, every question answered no
  OUT=$(HOME="$H" BOOTSTRAP_UNATTENDED=1 \
    BOOTSTRAP_BD_APP="$T/absent.app" BOOTSTRAP_TAILSCALED_PLIST="$T/absent.plist" \
    bash "$BS" "$1" </dev/null 2>&1)
}

echo "1. --auths names this host's accounts"
echo "$REG_WORK" > "$H/hostname"
bs --auths
check "work Mac: the Drive step names the work account only" \
  'grep -q "Google Drive signed in (the work account)" <<<"$OUT"'
check "... and never asks for both" '! grep -qi "both accounts" <<<"$OUT"'
echo "$REG_PERSONAL" > "$H/hostname"
bs --auths
check "the personal Mac: the Drive step names the personal and the work account" \
  'grep -q "Google Drive signed in (the personal and the work account)" <<<"$OUT"'

echo "2. the Drive functions, lifted out of bootstrap.sh"
lift() {
  awk -v f="$1() {" 'index($0, f) == 1 { p = 1; print; if ($0 !~ /\{[[:space:]]*(#.*)?$/) exit; next }
                     p { print } p && /^}/ { exit }' "$BS"
}
HARNESS="$T/drive-harness.sh"
{
  echo 'say() { printf "%s\n" "$*"; }; hdr() { printf "== %s ==\n" "$*"; }'
  echo 'ok() { printf "  [done] %s\n" "$*"; }; todo() { printf "  [    ] %s\n" "$*"; }'
  echo 'scutil() { cat "$HOME/hostname"; }'
  # The host block, exactly as bootstrap.sh spells it (PR #214 moved the
  # per-host accounts into HOST_DRIVE_ACCOUNTS, rendered from the registry).
  sed -n '/^# BEGIN host registry$/,/^# END host registry$/p' "$BS"
  echo 'HANDOVER_WAIT=60; DRIVE_WAIT=0'
  lift drive_accounts; lift drive_who; lift drive_mounts_ok; lift step_handover; lift step_drive
  echo '"$@"'
} > "$HARNESS"
check "every function was lifted" \
  '( for f in drive_accounts drive_who drive_mounts_ok step_handover step_drive; do grep -q "^$f() {" "$HARNESS" || exit 1; done )'
check "the per-host and the work account tables were lifted" \
  '[ "$(grep -cE "^(HOST_DRIVE_ACCOUNTS|DRIVE_WORK_ACCOUNT)=" "$HARNESS")" = 2 ]'
run() {   # run <HOST or -> <command...>: "-" leaves HOST unset, as --auths does
  local host=$1; shift
  if [ "$host" = - ]; then OUT=$(HOME="$H" bash "$HARNESS" "$@" 2>&1)
  else OUT=$(HOME="$H" HOST="$host" bash "$HARNESS" "$@" 2>&1); fi
}
CS="$H/Library/CloudStorage"
mounts() {   # mounts <account>...: exactly these GoogleDrive-<account> mounts
  rm -rf "$CS"; mkdir -p "$CS"
  local a; for a in "$@"; do mkdir -p "$CS/GoogleDrive-$a"; done
}

run "$REG_WORK" drive_accounts
check "HOST is the work Mac: the work account alone" '[ "$OUT" = "$WORK" ]'
run "$REG_PERSONAL" drive_accounts
check "HOST is the personal Mac: personal, then work" '[ "$OUT" = "$PERS $WORK" ]'
echo "$REG_PERSONAL" > "$H/hostname"
run - drive_accounts
check "no HOST: the LocalHostName decides (personal Mac)" '[ "$OUT" = "$PERS $WORK" ]'
echo "$REG_WORK" > "$H/hostname"
run - drive_accounts
check "no HOST: the LocalHostName decides (work Mac)" '[ "$OUT" = "$WORK" ]'
echo "$REG_PERSONAL" > "$H/hostname"
run "$REG_WORK" drive_accounts
check "HOST wins over the LocalHostName" '[ "$OUT" = "$WORK" ]'

mounts "$WORK"
check "work Mac, work Drive mounted: mounts ok" 'HOME="$H" HOST="$REG_WORK" bash "$HARNESS" drive_mounts_ok'
check "the personal Mac, only the work Drive: not ok" '! HOME="$H" HOST="$REG_PERSONAL" bash "$HARNESS" drive_mounts_ok'
mounts "$PERS" "$WORK"
check "the personal Mac, both Drives: ok" 'HOME="$H" HOST="$REG_PERSONAL" bash "$HARNESS" drive_mounts_ok'
mounts "$PERS"
check "work Mac, only the personal Drive: not ok" '! HOME="$H" HOST="$REG_WORK" bash "$HARNESS" drive_mounts_ok'
mounts "$PERS" "$WORK"
mkdir -p "$CS/GoogleDrive-someone@else.example"
check "a stray third mount changes nothing on the work Mac" 'HOME="$H" HOST="$REG_WORK" bash "$HARNESS" drive_mounts_ok'

run "$REG_WORK" step_handover
check "hand-over, work Mac: names the work account and only it" \
  'grep -q "$WORK" <<<"$OUT" && ! grep -q "$PERS" <<<"$OUT" && ! grep -qi "both accounts" <<<"$OUT"'
run "$REG_PERSONAL" step_handover
check "hand-over, the personal Mac: names both accounts" 'grep -q "$PERS" <<<"$OUT" && grep -q "$WORK" <<<"$OUT"'

mounts "$WORK"
run "$REG_WORK" step_drive
check "step_drive, work Mac with the work Drive: done, naming the work account" \
  'grep -qF "[done] the work account mounted" <<<"$OUT" && ! grep -qi "both" <<<"$OUT"'
run "$REG_PERSONAL" step_drive
check "step_drive, the personal Mac with only the work Drive: not done (the wait is off here)" \
  '! grep -qF "[done]" <<<"$OUT" && grep -q "the personal and the work account" <<<"$OUT"'

echo "3. pending's Drive item covers this host's own account and the work one"
# The real pending-setup.sh against a scratch paths.env (SC_PATHS_ENV, the
# seam scripts/lib/paths.sh reads); only the Drive line is examined.
PS="$W/scripts/pending-setup.sh"
WD="$T/drives/GoogleDrive-$WORK/My Drive"
PD="$T/drives/GoogleDrive-$PERS/My Drive"
penv() {   # penv <own account> <own My Drive>: a paths.env shaped like a host
  cat > "$T/paths.env" <<EOF
SC_DRIVE_ACCOUNT='$1'
SC_MY_DRIVE='$2'
SC_WORK_ACCOUNT='$WORK'
SC_WORK_MY_DRIVE='$WD'
SC_PERSONAL_ACCOUNT='$PERS'
SC_PERSONAL_MY_DRIVE='$PD'
EOF
}
pend() { OUT=$(HOME="$H" SC_PATHS_ENV="$T/paths.env" bash "$PS" </dev/null 2>&1 | grep 'Google Drive for Desktop is not mounted'); }
drives() {   # drives <work 0|1> <personal 0|1>
  rm -rf "$T/drives"
  [ "$1" = 1 ] && mkdir -p "$WD"
  [ "$2" = 1 ] && mkdir -p "$PD"
  return 0
}
penv "$WORK" "$WD"
drives 1 0
pend
check "work Mac, personal Drive absent: no Drive item" '[ -z "$OUT" ]'
drives 0 0
pend
check "work Mac, work Drive absent: the item names the work account and only it" \
  'grep -q "$WORK" <<<"$OUT" && ! grep -q "$PERS" <<<"$OUT"'
check "... and its remedy asks for no second account" '! HOME="$H" SC_PATHS_ENV="$T/paths.env" bash "$PS" </dev/null 2>&1 | grep -qi "BOTH accounts"'
penv "$PERS" "$PD"
drives 1 0
pend
check "the personal Mac, personal Drive absent: the item names it" 'grep -q "$PERS" <<<"$OUT" && ! grep -q "$WORK" <<<"$OUT"'
drives 0 1
pend
check "the personal Mac, work Drive absent: the item names the work account" 'grep -q "$WORK" <<<"$OUT"'
drives 1 1
pend
check "the personal Mac, both mounted: no Drive item" '[ -z "$OUT" ]'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
