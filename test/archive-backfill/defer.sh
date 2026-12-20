#!/usr/bin/env bash
# `archive-conversation --backfill` from a process that cannot LIST the
# artifacts folder. Measured 2026-10-21 (macOS 27.2) with a throwaway launchd
# agent: listing any Google Drive or iCloud directory fails with EPERM, and so
# does reading a file another process wrote, while creating a file still
# works. The artifact export's collision search needs both, so from there it
# would write a " (2)" copy of every artifact already in the folder -- e.g.
# when a resumed session is re-archived. The backfill must instead leave a
# session with an Artifact call unarchived AND unledgered for a run that can
# list the folder, and archive every other session as usual.
#
# The folder is made unlistable with chmod 0333 (write and search, no read):
# `ls` fails, files can still be created in it -- the same split launchd met.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AC="$W/scripts/archive-conversation.sh"
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$(mktemp -d /private/tmp/archive-defer-test.XXXXXX)"
# rm -rf cannot empty a directory it cannot read: restore the mode first, on
# every exit path.
trap 'chmod 0755 "$T/drive/artifacts" 2>/dev/null; rm -rf "$T"' EXIT
ab_setup "$T"
htmls() { /usr/bin/find "$ARTS" -maxdepth 1 -name '*.html' -type f | wc -l | tr -d ' '; }
SA_ID=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa
SB_ID=bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb

echo "== setup: a session with an artifact, archived while the folder is listable =="
ab_html "$T/pages/report.html" "Deferred Report"
SA="$(ab_session proj-art "$SA_ID" "$T/work/artrepo" "$T/pages/report.html")"
ab_age "$SA" 30
ab_run "$AC" --backfill > "$T/out0" 2>&1
is "it is archived"                 "$(ab_archives work-artrepo)" "1"
is "its artifact is exported once"  "$(htmls)" "1"

echo
echo "== the folder cannot be listed: the artifact session waits, the other is archived =="
# A resumed session: the transcript grew, and its artifact is already in the
# folder -- exactly the re-archive that would have written a " (2)" copy.
printf '{"type":"user","cwd":%s,"message":{"role":"user","content":"resumed"}}\n' \
  "$(ab_json "$T/work/artrepo")" >> "$SA"
ab_age "$SA" 20
SB="$(ab_session proj-plain "$SB_ID" "$T/work/plainrepo")"
ab_age "$SB" 20
chmod 0333 "$ARTS"
if /bin/ls "$ARTS" >/dev/null 2>&1; then
  # Root reads any directory; nothing here can make one unlistable for it.
  printf 'SKIP: %s is still listable after chmod 0333 (running as root?)\n' "$ARTS"
  printf '%s passed, %s failed\n' "$PASS" "$FAIL"; [ "$FAIL" -eq 0 ] || exit 1; exit 77
fi
ab_run "$AC" --backfill > "$T/out1" 2>&1
is "the session without an artifact is archived"   "$(ab_archives work-plainrepo)" "1"
is "and ledgered"                                   "$(ab_ledgered "$SB")" "yes"
is "the session with an artifact is NOT archived"   "$(ab_archives work-artrepo)" "1"
is "and NOT ledgered at its new size"               "$(ab_ledgered "$SA")" "no"
if grep -q "1 session(s) with artifacts left for the next run: this process cannot list $ARTS" "$T/out1"; then
  ok "one line names the count and why"
else bad "one line names the count and why (got: $(cat "$T/out1"))"; fi
is "--count still counts it (it is unarchived)" "$(ab_run "$AC" --backfill --count)" "1"

echo
echo "== the launchd shape: --quiet prints nothing and still defers =="
ab_run "$AC" --backfill --quiet > "$T/out-quiet" 2>&1
if [ -s "$T/out-quiet" ]; then bad "--quiet printed: $(cat "$T/out-quiet")"; else ok "--quiet printed nothing"; fi
if grep -q 'with artifacts left for the next run' "$H/.cache/system-config/archive-conversation.log"; then
  ok "the deferral is in the log"
else bad "the deferral is in the log"; fi
is "still not archived" "$(ab_archives work-artrepo)" "1"

echo
echo "== the next run that CAN list the folder archives it, without a duplicate =="
chmod 0755 "$ARTS"
ab_run "$AC" --backfill > "$T/out2" 2>&1
is "now it is archived"   "$(ab_archives work-artrepo)" "2"
is "and ledgered"         "$(ab_ledgered "$SA")" "yes"
is "still one artifact"   "$(htmls)" "1"
is "no \" (2)\" copy"     "$(/usr/bin/find "$ARTS" -maxdepth 1 -name '* (2).*' | wc -l | tr -d ' ')" "0"
if grep -q 'with artifacts left' "$T/out2"; then bad "no deferral line this time"; else ok "no deferral line this time"; fi
is "nothing is pending"   "$(ab_run "$AC" --backfill --count)" "0"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
