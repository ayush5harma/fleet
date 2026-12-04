#!/usr/bin/env bash
# `archive-conversation --backfill` over the session ROOTS: ~/.claude/projects
# and ~/.claude-personal/projects. claude.nix normally makes the second a
# symlink to the first (the two identities share one store), and session_roots
# dedupes by real path; but a Mac where the link was never made, or was
# replaced by a real directory, has two stores, and both must be archived.
#
#   two real roots   one distinct session in each: both archived, both ledgered
#   symlinked        the normal layout: each session archived exactly once
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AC="$W/scripts/archive-conversation.sh"
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$(mktemp -d /private/tmp/archive-roots-test.XXXXXX)"; trap 'rm -rf "$T"' EXIT
ab_setup "$T"
PERSONAL="$H/.claude-personal/projects"

echo "== two REAL roots, one session in each: both archived and ledgered =="
mkdir -p "$PERSONAL"
S1="$(ab_session proj-work 11111111-aaaa-1111-aaaa-111111111111 "$T/work/workrepo")"
ab_age "$S1" 30
# ab_session writes under $PROJ; point it at the personal root for one call.
PROJ_WORK="$PROJ"; PROJ="$PERSONAL"
S2="$(ab_session proj-personal 22222222-bbbb-2222-bbbb-222222222222 "$T/work/personalrepo")"
PROJ="$PROJ_WORK"
ab_age "$S2" 30
is "both are pending"                     "$(ab_run "$AC" --backfill --count)" "2"
ab_run "$AC" --backfill > "$T/out1" 2>&1
is "the work root's session is archived"     "$(ab_archives work-workrepo)" "1"
is "the personal root's session is archived" "$(ab_archives work-personalrepo)" "1"
is "the work root's session is ledgered"     "$(ab_ledgered "$S1")" "yes"
is "the personal root's session is ledgered" "$(ab_ledgered "$S2")" "yes"
is "nothing is pending afterwards"           "$(ab_run "$AC" --backfill --count)" "0"

echo
echo "== the SYMLINKED layout: each session archived exactly once =="
rm -rf "$PERSONAL"
ln -s "$H/.claude/projects" "$PERSONAL"
S3="$(ab_session proj-shared 33333333-cccc-3333-cccc-333333333333 "$T/work/sharedrepo")"
ab_age "$S3" 30
is "it is counted once" "$(ab_run "$AC" --backfill --count)" "1"
ab_run "$AC" --backfill > "$T/out2" 2>&1
if grep -q 'backfill: 1 session(s) to archive' "$T/out2"; then
  ok "the run names one session"
else bad "the run names one session (got: $(cat "$T/out2"))"; fi
is "it is archived once"  "$(ab_archives work-sharedrepo)" "1"
is "it has one ledger row" \
   "$(LC_ALL=C grep -c '^33333333-cccc-3333-cccc-333333333333	' "$STATE/ledger.tsv")" "1"
is "nothing is pending afterwards" "$(ab_run "$AC" --backfill --count)" "0"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
