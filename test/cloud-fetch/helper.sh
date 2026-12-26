#!/usr/bin/env bash
# cloud_fetch_bytes (scripts/lib/fs.sh): request an evicted file's download and
# wait for it, bounded, offline.
#
#   bash test/cloud-fetch/helper.sh
#
# WHY (2026-10-16). Every scripts/ caller that needs a cloud file's bytes
# refused an iCloud stub ("open it in Finder to download it") and the switch
# reported eight installers, the age key and a signing profile as failures. The
# helper asks the cloud for the bytes and polls metadata until they arrive. The
# guard it must keep is the 2026-08-25 one: a stub is never READ.
#
# No real iCloud and no real sleep beyond a 10 ms injected poll. The two
# things that cannot be a real stub in a scratch dir are replaced the way the
# helper makes injectable: has_local_bytes is redefined after sourcing (the
# helper calls it by name) to answer from a poll counter, and the request is
# CLOUD_FETCH_REQUEST_CMD, a script that logs each call.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 -- got '$2', want '$3'"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }

# shellcheck source=../../scripts/lib/fs.sh
. "$W/scripts/lib/fs.sh"

REQLOG="$T/requests.log"
# The fake request: logs its argument, answers per REQ_REPLY.
cat > "$T/request.sh" <<'EOF'
#!/bin/bash
printf '%s\n' "$1" >> "$REQLOG"
[ -z "${REQ_HANG:-}" ] || exec /bin/sleep 30
printf '%s\n' "${REQ_REPLY:-requested}"
EOF
chmod +x "$T/request.sh"
export REQLOG
export CLOUD_FETCH_REQUEST_CMD="$T/request.sh"
export CLOUD_FETCH_POLL=0.01 CLOUD_FETCH_PROGRESS=0.05

# The fake stub state: local once has_local_bytes has been asked STUB_LOCAL_AT
# times (0 = already local; "never" = never).
CALLS=0; STUB_LOCAL_AT=0
# While it is a stub the file is also chmod 000, and readable once delivered,
# so a helper that READ the file before its bytes arrived would fail here.
has_local_bytes() {
  CALLS=$((CALLS + 1))
  if [ "$STUB_LOCAL_AT" != never ] && [ "$CALLS" -ge "$STUB_LOCAL_AT" ]; then
    chmod 644 "$F"; return 0
  fi
  chmod 000 "$F"; return 1
}
reset() { CALLS=0; : > "$REQLOG"; unset REQ_REPLY REQ_HANG; }
requests() { wc -l < "$REQLOG" | tr -d ' '; }

F="$T/Some Installer [1].dmg"
head -c 4096 /dev/urandom > "$F"

echo "================ 1. already local: 0 at once, no request"
reset; STUB_LOCAL_AT=0
err=$(cloud_fetch_bytes "$F" 5 2>&1); rc=$?
eq   "returns 0"              "$rc" 0
eq   "no request made"        "$(requests)" 0
eq   "silent"                 "$err" ""

echo "================ 2. dataless, local after 4 polls: 0, exactly one request"
reset; STUB_LOCAL_AT=6   # call 1 is the entry check, calls 2..6 are polls
err=$(cloud_fetch_bytes "$F" 5 2>&1); rc=$?
eq   "returns 0"              "$rc" 0
# The request ran in $(...) above, so its log is the evidence, not CALLS.
eq   "one request"            "$(requests)" 1
eq   "path passed verbatim"   "$(cat "$REQLOG")" "$F"
[ -r "$F" ] && ok "readable once delivered" || bad "still unreadable after landing"
says "says it is downloading" "$err" "downloading Some Installer [1].dmg from its cloud"

echo "================ 3. never local: non-zero (2) within the timeout"
reset; STUB_LOCAL_AT=never
start=$(date +%s)
err=$(cloud_fetch_bytes "$F" 0.3 2>&1); rc=$?
took=$(( $(date +%s) - start ))
eq   "returns 2 (timed out)"  "$rc" 2
[ "$took" -le 3 ] && ok "returned within the bound (${took}s)" || bad "took ${took}s for a 0.3s timeout"
says "names the wait"         "$err" "still has no local bytes after 0.3s"
says "printed a progress line" "$err" "still downloading ("
[ ! -r "$F" ] && ok "the stub was never read (still mode 000)" || bad "the stub became readable without landing"
eq   "still one request"      "$(requests)" 1

echo "================ 4. request refused: 1 with the reason"
reset; STUB_LOCAL_AT=never; export REQ_REPLY='refused: not in an iCloud container'
err=$(cloud_fetch_bytes "$F" 5 2>&1); rc=$?
eq   "returns 1"              "$rc" 1
says "carries the reason"     "$err" "refused: not in an iCloud container"
unset REQ_REPLY

echo "================ 5. request that hangs is killed, not waited on"
reset; STUB_LOCAL_AT=never
start=$(date +%s)
err=$(REQ_HANG=1 CLOUD_FETCH_REQUEST_TIMEOUT=1 cloud_fetch_bytes "$F" 5 2>&1); rc=$?
took=$(( $(date +%s) - start ))
eq   "returns 2 (not delivering)" "$rc" 2
[ "$took" -le 4 ] && ok "bounded (${took}s)" || bad "request hang held it ${took}s"
says "says it hung"           "$err" "hung past 1s"

echo "================ 6. missing file: 1, no request"
reset; STUB_LOCAL_AT=0
err=$(cloud_fetch_bytes "$T/nope.dmg" 5 2>&1); rc=$?
eq   "returns 1"              "$rc" 1
eq   "no request made"        "$(requests)" 0
says "says so"                "$err" "no such file"

echo "================ 7. the timeout comes from CLOUD_FETCH_TIMEOUT when no argument"
reset; STUB_LOCAL_AT=never
err=$(CLOUD_FETCH_TIMEOUT=0.2 cloud_fetch_bytes "$F" 2>&1); rc=$?
eq   "returns 2"              "$rc" 2
says "uses the env timeout"   "$err" "after 0.2s"

echo "================ 8. a request that exits non-zero is a refusal"
reset; STUB_LOCAL_AT=never
printf '#!/bin/bash\nexit 3\n' > "$T/fail.sh"; chmod +x "$T/fail.sh"
err=$(CLOUD_FETCH_REQUEST_CMD="$T/fail.sh" cloud_fetch_bytes "$F" 5 2>&1); rc=$?
eq   "returns 1"              "$rc" 1
says "reports the exit"       "$err" "exit 3"

echo "================ 9. the real has_local_bytes on a real local file"
unset -f has_local_bytes
# shellcheck source=../../scripts/lib/fs.sh
. "$W/scripts/lib/fs.sh"
reset
cloud_fetch_bytes "$F" 5 >/dev/null 2>&1; rc=$?
eq   "a materialised file is 0" "$rc" 0
eq   "and asks nothing"       "$(requests)" 0

echo "================ 10. CLOUD_FETCH_PROGRESS_FD sends every line to that fd, none to stderr"
unset -f has_local_bytes
has_local_bytes() { CALLS=$((CALLS + 1)); [ "$CALLS" -ge 3 ]; }
reset
export CLOUD_FETCH_PROGRESS_FD=3
cloud_fetch_bytes "$F" 5 3>"$T/fd3" 2>"$T/err3"; rc=$?
eq   "returns 0"              "$rc" 0
says "the heartbeat is on fd 3" "$(cat "$T/fd3")" "downloading Some Installer [1].dmg"
eq   "stderr stays empty"     "$(cat "$T/err3")" ""
:
CALLS=0; cloud_fetch_bytes "$T/nope.dmg" 5 3>"$T/fd3b" 2>"$T/err3b"
says "a missing-file reason also goes to fd 3" "$(cat "$T/fd3b")" "no such file"
unset CLOUD_FETCH_PROGRESS_FD

echo "================ a whole folder (cloud_fetch_tree)"
mkdir -p "$T/set tings/sub"; echo a > "$T/set tings/a file"; echo b > "$T/set tings/sub/b"; : > "$T/set tings/.DS_Store"
: > "$REQLOG"
( has_local_bytes() { [ -f "$1" ] && [ ! -e "$T/marks/$(basename "$1")" ]; }
  mkdir -p "$T/marks"
  cloud_fetch_tree "$T/set tings" 1 2>/dev/null; echo "all=$?"
  : > "$T/marks/b"; : > "$T/marks/.DS_Store"
  CLOUD_FETCH_POLL=0.01 cloud_fetch_tree "$T/set tings" 0.1 2>/dev/null; echo "one=$?" ) > "$T/tree.out"
eq   "every file here: 0"         "$(sed -n 's/^all=//p' "$T/tree.out")" 0
eq   "one that never comes: 1"    "$(sed -n 's/^one=//p' "$T/tree.out")" 1
eq   "only that one was asked for" "$(cat "$REQLOG")" "$T/set tings/sub/b"
# More files than one batch, every one evicted: each is asked for once and the
# answer waits for all of them.
mkdir -p "$T/many"; for i in 1 2 3 4 5 6 7 8 9 10 11; do echo x > "$T/many/f$i"; done
: > "$REQLOG"
( set -u
  has_local_bytes() { [ -f "$1" ] && grep -qxF "$1" "$REQLOG"; }
  CLOUD_FETCH_POLL=0.01 cloud_fetch_tree "$T/many" 2 2>/dev/null; echo "many=$?"
  mkdir -p "$T/empty"; cloud_fetch_tree "$T/empty" 1 2>/dev/null; echo "empty=$?"
  cloud_fetch_tree "$T/nothing here" 1 2>/dev/null; echo "absent=$?"
  mkdir -p "$T/shut/in"; chmod 000 "$T/shut/in"; cloud_fetch_tree "$T/shut" 1 2>/dev/null; echo "shut=$?"; chmod 755 "$T/shut/in" ) > "$T/tree.out"
eq   "eleven evicted files: 0"    "$(sed -n 's/^many=//p' "$T/tree.out")" 0
eq   "each asked for once"        "$(sort -u "$REQLOG" | wc -l | tr -d ' ')/$(wc -l < "$REQLOG" | tr -d ' ')" 11/11
eq   "nothing to fetch: 0"        "$(sed -n 's/^empty=//p' "$T/tree.out")" 0
eq   "no such folder: 1"          "$(sed -n 's/^absent=//p' "$T/tree.out")" 1
eq   "one that cannot be listed: 1" "$(sed -n 's/^shut=//p' "$T/tree.out")" 1

echo
echo "cloud-fetch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
