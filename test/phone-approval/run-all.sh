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
#   scripts.sh  `phone-access approvals` and `approver`, `pending`'s line, and
#               one whole round from the watcher to an approval
#   hook.sh     the Claude sudo hook leaves the sudo to a listening phone
#   nix.sh      what the toggle makes a switch write, by evaluating the flake
#
# Nothing here reads or writes /etc, /var/db, the keychain or launchd, or runs
# the real sudo: the module has not run inside sudo until a switch puts it
# there.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0 skipped=0
for s in module.sh scripts.sh hook.sh nix.sh; do
  printf '================ %s ================\n' "$s"
  st=0; bash "$s" || st=$?
  case "$st" in
    0) ;;
    77) skipped=1 ;;
    *) rc=1 ;;
  esac
done
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
