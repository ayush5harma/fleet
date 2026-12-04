#!/usr/bin/env bash
# The backfill's SURVEY, batched on 2026-10-21 (one find + stat per root, one
# awk over the ledger, one jq for the titler's cwd) so that a daily +
# at-login launchd agent with nothing to do costs a fraction of a second
# rather than 54 s. Two things must hold:
#
#   every skip at once   an empty file, a live one, a ledgered one, the session
#                        the command runs inside and the titler's own sessions,
#                        side by side: --count is exactly the genuinely pending
#                        ones, and the counters in the log line are the old
#                        loop's
#   the cwd shortcut     awk hands jq only each file's first line containing
#                        "cwd"; a file that line does not settle (the key
#                        nested, empty, or the line not JSON) must still get
#                        transcript_cwd's answer, and one with no cwd in its
#                        first 40 lines is pending
#   a no-op is cheap     a few hundred ledgered sessions and a hundred titler
#                        ones: it completes, finds nothing, and the elapsed
#                        time is printed (not asserted: machines vary)
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AC="$W/scripts/archive-conversation.sh"
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(mktemp -d /private/tmp/archive-survey-test.XXXXXX)"; trap 'rm -rf "$ROOT"' EXIT
ab_setup "$ROOT"   # sets T=$ROOT; the no-op section below moves T under it
TITLER="$H/.cache/titler"
LOGF="$H/.cache/system-config/archive-conversation.log"
SELF_ID=55555555-5555-4555-8555-555555555555

# raw <project dir> <id> <line>...: a transcript written verbatim, for the
# shapes ab_session does not produce. Aged past the live window.
raw() {
  local dir="$1" id="$2"; shift 2
  mkdir -p "$PROJ/$dir"
  printf '%s\n' "$@" > "$PROJ/$dir/$id.jsonl"
  ab_age "$PROJ/$dir/$id.jsonl" 30
}
ledger_row() {  # <session file>: the row a successful archive would append
  printf '%s\t%s\t%s\t2026-10-21T00:00:00Z\n' "$(basename "$1" .jsonl)" \
    "$(/usr/bin/stat -f %z "$1")" "$(/usr/bin/stat -f %m "$1")" >> "$STATE/ledger.tsv"
}
TJ="$(ab_json "$TITLER")"

echo "== every skip at once: --count is exactly the genuinely pending =="
P1="$(ab_session proj-p1 11111111-1111-4111-8111-111111111111 "$T/work/p1")"; ab_age "$P1" 30
P2="$(ab_session proj-p2 22222222-2222-4222-8222-222222222222 "$T/work/p2")"; ab_age "$P2" 30
# An older archive of P1, at a size the file has since grown past, must not
# hide it: the key is id + size + mtime, not the id.
printf '%s\t1\t1\t2026-01-01T00:00:00Z\n' 11111111-1111-4111-8111-111111111111 >> "$STATE/ledger.tsv"
mkdir -p "$PROJ/proj-empty"; : > "$PROJ/proj-empty/66666666-6666-4666-8666-666666666666.jsonl"
ab_age "$PROJ/proj-empty/66666666-6666-4666-8666-666666666666.jsonl" 30
ab_session proj-live 77777777-7777-4777-8777-777777777777 "$T/work/live" > /dev/null
L1="$(ab_session proj-done 88888888-8888-4888-8888-888888888888 "$T/work/done")"; ab_age "$L1" 30
ledger_row "$L1"
S1="$(ab_session proj-self "$SELF_ID" "$T/work/self")"; ab_age "$S1" 30
ab_session proj-titler 99999999-9999-4999-8999-999999999999 "$TITLER" > /dev/null
ab_age "$PROJ/proj-titler/99999999-9999-4999-8999-999999999999.jsonl" 30
# The shortcut's fallbacks. The first line naming "cwd" does not settle these,
# so the exact per-file rule decides -- and it says "titler" for all three.
raw proj-nested   a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1 \
  '{"type":"summary","data":{"cwd":"/somewhere/else"}}' \
  "{\"type\":\"user\",\"cwd\":$TJ,\"message\":{\"role\":\"user\",\"content\":\"t\"}}"
raw proj-emptycwd b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2 \
  '{"type":"user","cwd":"","message":{"role":"user","content":"t"}}' \
  "{\"type\":\"user\",\"cwd\":$TJ,\"message\":{\"role\":\"user\",\"content\":\"t\"}}"
raw proj-garbage  c3c3c3c3-c3c3-4c3c-8c3c-c3c3c3c3c3c3 \
  '{"cwd":"/truncated' \
  "{\"type\":\"user\",\"cwd\":$TJ,\"message\":{\"role\":\"user\",\"content\":\"t\"}}"
# And a transcript with no cwd at all in its head: its cwd is empty, so it is
# pending, as it always was.
raw proj-nocwd    d4d4d4d4-d4d4-4d4d-8d4d-d4d4d4d4d4d4 \
  '{"type":"summary","summary":"x"}' \
  '{"type":"user","message":{"role":"user","content":"a session that recorded no cwd"}}'

is "--count is the three pending (p1, p2, no-cwd)" \
   "$(ARCHIVE_SKIP_SESSION="$SELF_ID" ab_run "$AC" --backfill --count)" "3"
ARCHIVE_SKIP_SESSION="$SELF_ID" ab_run "$AC" --backfill > "$T/out1" 2>&1
is "p1 archived"      "$(ab_archives work-p1)" "1"
is "p2 archived"      "$(ab_archives work-p2)" "1"
is "nothing else was" "$(/usr/bin/find "$ARCH" -maxdepth 1 -name '*.md' -type f | wc -l | tr -d ' ')" "3"
ARCHIVE_SKIP_SESSION="$SELF_ID" ab_run "$AC" --backfill > "$T/out2" 2>&1
if [ -s "$T/out2" ]; then bad "the run after is silent (got: $(cat "$T/out2"))"; else ok "the run after is silent"; fi
# 11 files: p1, p2, no-cwd and done in the ledger; live; self; four titler;
# one empty. The same line the per-file loop logged.
want='nothing to archive (11 found, 4 in the ledger, 1 still open, 1 this session, 4 titler, 1 empty)'
if [ "$(grep 'backfill: nothing to archive' "$LOGF" | tail -1 | sed 's/^[^ ]* backfill: //')" = "$want" ]; then
  ok "the counters are the per-file loop's"
else bad "the counters (want '$want', got '$(grep 'nothing to archive' "$LOGF" | tail -1)')"; fi

echo
echo "== a NO-OP over hundreds of sessions is cheap =="
ab_setup "$ROOT/noop"
TITLER="$H/.cache/titler"; TJ="$(ab_json "$TITLER")"
LOGF="$H/.cache/system-config/archive-conversation.log"
i=1
while [ "$i" -le 300 ]; do
  d="$PROJ/proj-$((i % 30))"; mkdir -p "$d"
  printf '{"type":"user","cwd":"%s","message":{"role":"user","content":"session %s"}}\n' \
    "$T/work/r$i" "$i" > "$d/$(printf '00000000-0000-4000-8000-%012d' "$i").jsonl"
  i=$((i + 1))
done
mkdir -p "$PROJ/proj-titler"
i=1
while [ "$i" -le 100 ]; do
  printf '{"type":"user","cwd":%s,"message":{"role":"user","content":"title this"}}\n' \
    "$TJ" > "$PROJ/proj-titler/$(printf 'ffffffff-0000-4000-8000-%012d' "$i").jsonl"
  i=$((i + 1))
done
stamp="$(/bin/date -r "$(( $(/bin/date +%s) - 3600 ))" '+%Y%m%d%H%M.%S')"
/usr/bin/find "$PROJ" -name '*.jsonl' -type f -exec /usr/bin/touch -t "$stamp" {} +
/usr/bin/find "$PROJ" -path '*/proj-[0-9]*' -name '*.jsonl' -type f \
    -exec /usr/bin/stat -f "%N$(printf '\t')%z$(printf '\t')%m" {} + \
  | /usr/bin/awk -F '\t' '{ id = $1; sub(/^.*\//, "", id); sub(/\.jsonl$/, "", id)
                            print id "\t" $2 "\t" $3 "\t2026-10-21T00:00:00Z" }' > "$STATE/ledger.tsv"
is "300 ledger rows" "$(wc -l < "$STATE/ledger.tsv" | tr -d ' ')" "300"
TIMEFORMAT='%R'
{ time ab_run "$AC" --backfill --count > "$T/noop-count" 2>&1; } 2> "$T/noop-count-time"
is "--count finds nothing pending" "$(cat "$T/noop-count")" "0"
{ time ab_run "$AC" --backfill > "$T/noop-run" 2>&1; } 2> "$T/noop-run-time"
if [ -s "$T/noop-run" ]; then bad "the no-op run is silent (got: $(cat "$T/noop-run"))"; else ok "the no-op run completes, silent"; fi
is "and archived nothing" "$(/usr/bin/find "$ARCH" -maxdepth 1 -type f | wc -l | tr -d ' ')" "0"
want='nothing to archive (400 found, 300 in the ledger, 0 still open, 0 this session, 100 titler, 0 empty)'
if [ "$(grep 'backfill: nothing to archive' "$LOGF" | tail -1 | sed 's/^[^ ]* backfill: //')" = "$want" ]; then
  ok "it logs 400 found, 300 ledgered, 100 titler"
else bad "the counters (want '$want', got '$(grep 'nothing to archive' "$LOGF" | tail -1)')"; fi
printf '  TIME  no-op over 400 session files (%s): --count %ss, --backfill %ss\n' \
  "${AB_BASH:-bash}" "$(tr -d ' \n' < "$T/noop-count-time")" "$(tr -d ' \n' < "$T/noop-run-time")"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
