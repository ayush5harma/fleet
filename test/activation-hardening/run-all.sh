#!/usr/bin/env bash
#
# The offline suites for issue #206 (one bad optional activation step must not
# stop a switch half-way).
#
#   bash test/activation-hardening/run-all.sh
#
# Everything runs against scratch directories: no root, no sudo, no network,
# no real switch. The root block is driven through the lib's own functions
# with `ACT_AS_USER=env` standing in for `sudo -H -u <user>` and stub
# launchctl/open binaries, so what is asserted is the DECISION each step takes
# and where it writes, not an activation.
#
#   steps.sh    act_run: an optional or essential step that fails is logged,
#               recorded and skipped over; a required step that fails stops a
#               `set -e` script with its exit status; a second run changes
#               nothing; each switch's user half starts its own record
#   root.sh     the root block end to end: warnings published to the user's
#               record, the completion stamp saying "warnings=N" or clean and
#               withheld after an essential failure, root stamps under the
#               root state dir (never ~/.cache), legacy stamps migrated once
#   pending.sh  `pending` lists a recorded warning with its time, stays silent
#               without one, and words the last secrets read
#   pending-fleet.sh  `pending`'s fleet items (agy sign-ins, fleet doctor's
#               report, the skills keep-list) and the Atlassian single
#               sign-in, against stub commands and a scratch paths.env
#   pending-google-photos.sh  `pending`'s Google Photos MCP item: the personal Mac
#               only, while the account file or the cookie session is missing
#   pending-mdm.sh  `pending`'s device-management item: a Mac that declares
#               the enrolment, has the profile file and is not enrolled
#   pending-extra.sh  `pending`'s extra-check directory: a linked executable's
#               items show, a broken or hanging one adds nothing
#   secrets.sh  restore-secrets and generate-mcp-config when the age key is
#               missing or wrong (a scratch age identity, dummy values)
#   table.sh    the step table and every Nix file under hosts/ and private/ name the same
#               steps; required steps run only in preActivation
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
SUITES="steps.sh root.sh pending.sh pending-fleet.sh pending-google-photos.sh pending-mdm.sh pending-extra.sh secrets.sh table.sh"
LOGDIR="$(mktemp -d)"; rc=0
for s in $SUITES; do
  if bash "$s" >"$LOGDIR/$s.out" 2>&1; then
    printf 'PASS  %s  (%s)\n' "$s" "$(tail -n 1 "$LOGDIR/$s.out")"
  else
    rc=1; printf 'FAIL  %s\n' "$s"; sed 's/^/      /' "$LOGDIR/$s.out"
  fi
done
rm -rf "$LOGDIR"
exit "$rc"
