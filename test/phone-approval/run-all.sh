#!/usr/bin/env bash
# The offline suites of sudo approval from the phone
# (sc.features.phoneApproval, docs/phone-approval.md).
#
#   bash test/phone-approval/run-all.sh
#
#   module.sh   helpers/pam_fleet_approve.m, compiled into a test binary
#               (harness.m) over scratch state directories: a signature by an
#               openssl P-256 key passes, and each forgery, replay, bad file
#               and missing phone is refused
#   scripts.sh  `remote-access approvals` and `approver`, `pending`'s line, and
#               one whole round from the watcher to an approval
#   terminal.sh enrolment refuses a terminal something else could type into,
#               on the two ptys real sudo gives it, and whatever it cannot see
#   hook.sh     the Claude sudo hook leaves the sudo to a listening phone
#   nix.sh      what the toggle makes a switch write, by evaluating the flake,
#               and that activation text run over scratch directories
#   fuzz.sh     the module's parsers under AddressSanitizer and UBSan
#
# They share nothing, so they run at once; each one's output comes out whole.
# Nothing here reads or writes /etc, /var/db, the keychain or launchd, or runs
# the real sudo: the module has not run inside sudo until a switch puts it
# there.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0 skipped=0
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT
suites=(module.sh scripts.sh terminal.sh hook.sh nix.sh fuzz.sh)
pids=()
for s in "${suites[@]}"; do
  bash "$s" >"$T/$s" 2>&1 &
  pids+=("$!")
done
i=0
for s in "${suites[@]}"; do
  st=0; wait "${pids[$i]}" || st=$?
  i=$((i + 1))
  printf '================ %s ================\n' "$s"
  cat "$T/$s"
  case "$st" in
    0) ;;
    77) skipped=1 ;;
    *) rc=1 ;;
  esac
done
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
