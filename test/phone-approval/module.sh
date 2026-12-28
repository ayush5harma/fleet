#!/usr/bin/env bash
# helpers/pam_fleet_approve.m, the sudo line an enrolled phone may answer: a
# test binary that compiles the module's own source in (harness.m), run against
# scratch state directories owned by the runner, with approvals signed by an
# openssl P-256 key where the phone's Secure Enclave would sign. Nothing under
# /etc or /var/db is read or written, and no PAM service that runs a module is
# started. The waits take about 20 s in all.
#
#   bash test/phone-approval/module.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
HOLDER=""
trap '[ -z "$HOLDER" ] || kill "$HOLDER" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tail -c 400))" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }

CC="${CC:-cc}"
for t in "$CC" /usr/bin/openssl ssh-keygen jq /usr/bin/perl; do
  command -v "$t" >/dev/null 2>&1 || { printf 'SKIP  %s is not available here\n0 passed, 0 failed\n' "$t"; exit 77; }
done

SRC="$W/helpers/pam_fleet_approve.m"
FLAGS=(-Wall -Wextra -Werror -O1)
LIBS=(-framework Security -framework CoreFoundation)
# Named sudo: the module asks a phone only for a process that runs under that
# name, and macOS takes the name from the file that was run.
mkdir "$T/as"
H="$T/as/sudo"
"$CC" "${FLAGS[@]}" "$W/test/phone-approval/harness.m" -o "$H" "${LIBS[@]}" -lpam 2>"$T/cc.err" \
  || { bad "the test binary builds: $(head -c 2000 "$T/cc.err")"; printf '%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1; }
ME="$(id -u)"

echo "================ the module that ships"
"$CC" "${FLAGS[@]}" -bundle -fvisibility=hidden "$SRC" -o "$T/pam_fleet_approve.so" "${LIBS[@]}" 2>"$T/cc.err"
is "builds with -Werror" "$?" "0"
is "exports the two PAM entry points only" "$(nm -gU "$T/pam_fleet_approve.so" | awk '{print $NF}' | sort | tr '\n' ' ')" \
  "_pam_sm_authenticate _pam_sm_setcred "
"$CC" -O1 "$W/helpers/pam_watchid_local_load.c" -o "$T/load" 2>"$T/cc.err" && "$T/load" "$T/pam_fleet_approve.so" 2>"$T/err"
is "the load check loads and calls it" "$?" "0"
is "it takes no test switch: nothing in the source is conditional on one" "$(grep -cE '^#[[:space:]]*(if|ifdef|ifndef)' "$SRC")" "0"
is "the state directory is one constant" "$(grep -c '/var/db/fleet-approve' <(grep -v '^ \*\|^/\*' "$SRC"))" "1"
is "getenv reads TMUX_PANE alone" "$(grep -oE 'getenv\([^)]*\)' "$SRC" | sort -u)" 'getenv("TMUX_PANE")'
is "  and the rest of the environment is read in one place, to be shown" "$(grep -c '_NSGetEnviron' "$SRC")" "1"
cat >"$T/const.c" <<'C'
#include <security/pam_appl.h>
#include <stdio.h>
int main(void) { printf("%d %d %d %d\n", PAM_SUCCESS, PAM_IGNORE, PAM_SERVICE, PAM_USER); return 0; }
C
"$CC" "$T/const.c" -o "$T/const" 2>"$T/cc.err"
is "the PAM values are the SDK's" \
  "$(for n in SUCCESS IGNORE SERVICE USER; do sed -n "s/^#define PAM_$n \([0-9]*\)$/\1/p" "$SRC"; done | tr '\n' ' ')" \
  "$("$T/const") "
is "a service that is not sudo, a null handle, and setcred: PAM_IGNORE" "$("$H" pam phone-approval-test)" "25 25 25"

echo "================ the PAM line's arguments"
opt() { "$H" options "$@"; }
is "default" "$(opt)" "120 -"
is "held to at least 10" "$(opt timeout=5)" "10 -"
is "held to at most 120" "$(opt timeout=100000)" "120 -"
is "not a number" "$(opt timeout=1x)" "120 -"
is "negative" "$(opt timeout=-4)" "120 -"
is "a value and a host" "$(opt timeout=30 host=testhost)" "30 testhost"

echo "================ keys"
genkey() { /usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$1" 2>/dev/null && chmod 600 "$1" && ssh-keygen -y -f "$1" >"$1.pub"; }
genkey "$T/phone" || { bad "openssl made a P-256 key"; exit 1; }
genkey "$T/other"
FP="$("$H" pubkey "$(cat "$T/phone.pub")")"
is "the fingerprint is ssh-keygen's" "$FP" "$(ssh-keygen -l -E sha256 -f "$T/phone.pub" | awk '{print $2}')"
is "with a comment" "$("$H" pubkey "$(cat "$T/phone.pub") my phone")" "$FP"
ssh-keygen -q -t ed25519 -N '' -f "$T/ed"; ssh-keygen -q -t ecdsa -b 384 -N '' -f "$T/p384"
is "ed25519 is refused" "$("$H" pubkey "$(cat "$T/ed.pub")")" "refused"
is "P-384 is refused" "$("$H" pubkey "$(cat "$T/p384.pub")")" "refused"
is "options before the key are refused" "$("$H" pubkey "no-pty $(cat "$T/phone.pub")")" "refused"
b64="$(awk '{print $2}' "$T/phone.pub")"
last="$(printf '%s' "$b64" | /usr/bin/base64 -d | tail -c 1 | xxd -p)"
offcurve="$( { printf '%s' "$b64" | /usr/bin/base64 -d | head -c 103; printf '%02x' $(( 0x$last ^ 1 )) | xxd -r -p; } | /usr/bin/base64)"
is "a point off the curve is refused" "$("$H" pubkey "ecdsa-sha2-nistp256 $offcurve")" "refused"

# ── the scratch world ───────────────────────────────────────────────────────
mkroot() {
  R="$(mktemp -d "$T/root.XXXXXX")"
  mkdir "$R/approvers" "$R/requests" "$R/responses" "$R/listeners"
  chmod 755 "$R" "$R/approvers" "$R/requests"; chmod 1733 "$R/responses"; chmod 1777 "$R/listeners"
  cp "$T/phone.pub" "$R/approvers/phone.pub"; chmod 644 "$R/approvers/phone.pub"
}
# hold: what `phone-access approvals watch` does, an exclusive lock held by a
# process of its own.
hold() {
  rm -f "$T/held"
  /usr/bin/perl -e 'use Fcntl qw(:DEFAULT :flock); umask 077; sysopen(my $f, $ARGV[0], O_RDWR|O_CREAT, 0600) or die; flock($f, LOCK_EX) or die; open(my $m, ">", $ARGV[1]); close $m; sleep 120' \
    "$R/listeners/$ME.lock" "$T/held" >/dev/null 2>&1 &
  HOLDER=$!
  for _ in $(seq 1 100); do [ -e "$T/held" ] && return 0; sleep 0.05; done
  bad "the listener stand-in took its lock"
}
release() { [ -z "$HOLDER" ] || { kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null; HOLDER=""; }; }
# start [lifetime]: a sudo waiting; ID and REQ name its request.
start() {
  "$H" ask "$R" "${1:-8}" >"$T/out" 2>"$T/log" &
  ASK=$!
  REQ=""; ID=""
  for _ in $(seq 1 200); do
    for f in "$R"/requests/*.req; do [ -f "$f" ] && REQ="$f"; done
    [ -n "$REQ" ] && break
    sleep 0.05
  done
  ID="${REQ##*/}"; ID="${ID%.req}"
  [ -n "$REQ" ] || bad "a request was written ($(cat "$T/out" "$T/log"))"
}
# finish: waits for it; RC and OUT.
finish() { wait "$ASK"; RC=$?; OUT="$(cat "$T/out")"; RESULT="${OUT#result=}"; RESULT="${RESULT%% *}"; }
ms() { local m="${OUT#*ms=}"; printf '%s' "${m%% *}"; }
# sign <key> <id> <request file>: the base64 signature of the approval message.
sign() { "$H" message "$2" "$3" >"$T/msg" && /usr/bin/openssl dgst -sha256 -sign "$1" "$T/msg" | /usr/bin/base64; }
# rsp <id> <decision> <fp> <sig>: the line the app writes.
rsp() {
  if [ "$2" = deny ]; then printf '{"v":1,"id":"%s","decision":"deny","key":"%s"}\n' "$1" "$3"
  else printf '{"v":1,"id":"%s","decision":"%s","key":"%s","sig":"%s"}\n' "$1" "$2" "$3" "$4"; fi
}
# answer <text>: put it in responses/ID.rsp whole, as `approvals respond` does.
answer() { printf '%s\n' "$1" >"$R/responses/.t" && mv "$R/responses/.t" "$R/responses/$ID.rsp"; }

echo "================ a valid approval"
mkroot; hold; start
is "the request is mode 0400" "$(/usr/bin/stat -f '%Lp %u' "$REQ")" "400 $ME"
cp "$REQ" "$T/first.req"; first_id="$ID"
is "one line" "$(wc -l <"$T/first.req" | tr -d ' ')" "1"
is "keys in the protocol's order" "$(jq -r 'keys_unsorted | join(",")' "$T/first.req")" \
  "v,id,nonce,created,expires,host,user,uid,pid,service,tty,cwd,argv,env,pane,parent"
is "its id is its name, 32 hex" "$(jq -r .id "$T/first.req")" "$ID"
is "the nonce is 64 hex" "$(jq -r '.nonce | test("^[0-9a-f]{64}$")' "$T/first.req")" "true"
is "it lives for the timeout" "$(jq -r '.expires - .created' "$T/first.req")" "8"
is "argv is the process's own" "$(jq -r '.argv[1:] | join(" ")' "$T/first.req")" "ask $R 8"
is "service and host" "$(jq -r '"\(.service) \(.host) \(.user)"' "$T/first.req")" "sudo testhost tester"
sig="$(sign "$T/phone" "$ID" "$REQ")"
good="$(rsp "$ID" approve "$FP" "$sig")"
answer "$good"; finish
is "approved" "$RESULT $RC" "approved 0"
is "request and response are gone" "$(find "$R/requests" "$R/responses" -type f | wc -l | tr -d ' ')" "0"
log="$(cat "$T/log")"
has "the log names the result and the approver" "$log" "result=approved approver=phone"
has "and the id and the command" "$log" "id=$first_id uid=$ME"
lacks "and never the signature" "$log" "$sig"
is "one notice line" "$(grep -c '^LOG notice fleet-approve: ' "$T/log")" "1"

echo "================ what is refused"
start
is "a second sudo has a new id and nonce" \
  "$([ "$ID" != "$first_id" ] && [ "$(jq -r .nonce "$REQ")" != "$(jq -r .nonce "$T/first.req")" ] && echo yes)" "yes"
answer "$good"; finish
is "a replayed response" "$RESULT $RC" "bad-response 1"
start
answer "$(rsp "$ID" approve "$FP" "$sig")"; finish
is "an old signature under the new id" "$RESULT $RC" "bad-signature 1"

start
chmod u+w "$REQ" && sed 's/"sudo"/"sodu"/' "$REQ" >"$T/changed.req" && cat "$T/changed.req" >"$REQ"
answer "$(rsp "$ID" approve "$FP" "$(sign "$T/phone" "$ID" "$REQ")")"; finish
is "a changed byte in the request, even in the file its owner can rewrite" "$RESULT $RC" "bad-signature 1"

start
answer "$(rsp "$ID" approve "$FP" "$(sign "$T/other" "$ID" "$REQ")")"; finish
is "a wrong key under the enrolled fingerprint" "$RESULT $RC" "bad-signature 1"
start
answer "$(rsp "$ID" approve "$("$H" pubkey "$(cat "$T/other.pub")")" "$(sign "$T/other" "$ID" "$REQ")")"; finish
is "a key that is not enrolled" "$RESULT $RC" "unknown-key 1"

start
printf '%s\n' "$(rsp "$ID" approve "$FP" "$(sign "$T/phone" "$ID" "$REQ")")" >"$T/real.rsp"
ln -s "$T/real.rsp" "$R/responses/$ID.rsp"; finish
is "a symlinked response" "$RESULT $RC" "bad-response 1"

start
answer "$(rsp "$ID" approve "$FP" "$(sign "$T/phone" "$ID" "$REQ")")$(printf '%5000s' '')"; finish
is "an oversized response" "$RESULT $RC" "bad-response 1"

start; answer '{"v":1,'; finish
is "malformed JSON" "$RESULT $RC" "bad-response 1"
start; answer "$(rsp "$ID" deny "$FP")"; finish
is "a deny" "$RESULT $RC" "denied 1"

printf 'x\n' >"$T/r.rsp"
is "a response owned by the user is read" "$("$H" readrsp "$T" r.rsp "$ME")" "read 2"
is "one owned by another uid is not" "$("$H" readrsp "$T" r.rsp $((ME + 1)))" "strangers 0"
ln -s r.rsp "$T/l.rsp"; mkfifo "$T/f.rsp"
is "a link is not" "$("$H" readrsp "$T" l.rsp "$ME")" "bad 0"
is "a pipe neither, and it does not block" "$("$H" readrsp "$T" f.rsp "$ME")" "bad 0"
is "nothing there" "$("$H" readrsp "$T" none.rsp "$ME")" "none 0"

echo "================ the judgement on its own"
exp="$(jq -r .expires "$T/first.req")"
printf '%s\n' "$good" >"$T/good.rsp"
decide() { "$H" decide "$R" "$first_id" "$T/first.req" "$exp" "$1" "$T/good.rsp"; }
is "in time" "$(decide "$exp")" "approved phone"
is "one second past it" "$(decide $((exp + 1)))" "expired phone"
chmod 666 "$R/approvers/phone.pub"
is "a key others can write does not count" "$(decide "$exp")" "unknown-key "
chmod 644 "$R/approvers/phone.pub"

echo "================ the response's syntax"
id=0123456789abcdef0123456789abcdef
p() { "$H" parse "$1" 2>/dev/null; }
is "approve" "$(p "{\"v\":1,\"id\":\"$id\",\"decision\":\"approve\",\"key\":\"SHA256:k\",\"sig\":\"cw==\"}")" "approve $id SHA256:k cw=="
is "any order, spaces, and Swift's \\/" "$(p "{ \"sig\" : \"a\\/b\" , \"key\":\"SHA256:\\/\", \"decision\":\"approve\",\"id\":\"$id\",\"v\":1 }")" "approve $id SHA256:/ a/b"
is "deny" "$(p "{\"v\":1,\"id\":\"$id\",\"decision\":\"deny\"}")" "deny $id  "
while IFS= read -r line; do
  [ -n "$line" ] || continue
  is "refused: ${line:0:60}" "$(p "${line//ID/$id}")" "refused"
done <<'CASES'
{"v":2,"id":"ID","decision":"deny"}
{"v":1,"id":"ID","decision":"deny"} x
{"v":1,"id":"ID","decision":"deny"}{}
{"v":1,"id":"ID","decision":"deny","extra":"1"}
{"v":1,"id":"ID","id":"ID","decision":"deny"}
{"v":1,"id":"ID","decision":"yes","key":"k","sig":"s"}
{"v":1,"id":"ID","decision":"approve","key":"k"}
{"v":1,"id":"ID","decision":"approve","sig":"s"}
{"v":1,"id":"ID","decision":"deny","sig":"s"}
{"v":1,"id":"0123456789ABCDEF0123456789ABCDEF","decision":"deny"}
{"v":1,"id":"ID","decision":"de\u006ey"}
{"v":"1","id":"ID","decision":"deny"}
{"v":11,"id":"ID","decision":"deny"}
{"id":"ID","decision":"deny"}
{"v":1,"id":"ID","decision":"deny",}
[1]
CASES
is "refused: two lines" "$(p "{\"v\":1,\"id\":\"$id\",
\"decision\":\"deny\"}")" "refused"

echo "================ a second name for a file"
mkroot; hold
ln "$R/approvers/phone.pub" "$R/approvers/second-name"
OUT="$("$H" ask "$R" 2 2>/dev/null)"; has "a hard linked approver key is no key" "$OUT" "result=skipped"
printf 'x\n' >"$R/responses/a.rsp"; ln "$R/responses/a.rsp" "$R/responses/b.rsp"
is "a hard linked response is refused" "$("$H" readrsp "$R/responses" b.rsp "$ME")" "bad 0"
release

echo "================ nobody to ask: at once, and nothing written"
quick() {  # quick <name>: skipped, under a second, no request
  OUT="$("$H" ask "$R" 8 2>"$T/log")"
  case "$OUT" in result=skipped*) [ "$(ms)" -lt 1000 ] ;; *) false ;; esac \
    && ok "$1 ($(ms) ms)" || bad "$1 ($OUT)"
  is "  and no request or log line" "$(find "$R/requests" -type f | wc -l | tr -d ' ') $(wc -l <"$T/log" | tr -d ' ')" "0 0"
}
release; mkroot
quick "no listener: no lock file"
: >"$R/listeners/$ME.lock"; chmod 600 "$R/listeners/$ME.lock"
quick "no listener: a lock file nobody holds"
hold; chmod 644 "$R/listeners/$ME.lock"
quick "a lock file others could hold"
chmod 600 "$R/listeners/$ME.lock"; rm "$R/approvers/phone.pub"
quick "no approver"
cp "$T/phone.pub" "$R/approvers/Phone.pub"; chmod 644 "$R/approvers/Phone.pub"
quick "a file that is no approver's name"
# Removed first: on a case-insensitive disk the copy would keep the name above.
rm "$R/approvers/Phone.pub"; cp "$T/phone.pub" "$R/approvers/phone.pub"; chmod 644 "$R/approvers/phone.pub"; chmod 775 "$R/approvers"
quick "an approvers directory others can write"
chmod 755 "$R/approvers"; chmod 733 "$R/responses"
# Past the two cheap checks, so this one is found by the ask itself.
OUT="$("$H" ask "$R" 8 2>"$T/log")"; has "a responses directory without the sticky bit" "$OUT" "result=error"
is "  and no request" "$(find "$R/requests" -type f | wc -l | tr -d ' ')" "0"
chmod 1733 "$R/responses"

echo "================ the wait ends"
start 1; finish
is "it expires" "$RESULT $RC" "expired 1"
is "about then" "$([ "$(ms)" -ge 900 ] && [ "$(ms)" -le 3500 ] && echo yes || ms)" "yes"
is "  and removes the request" "$(find "$R/requests" -type f | wc -l | tr -d ' ')" "0"
start 30; release; finish
is "when the listener goes" "$RESULT" "listener-gone"
is "  at once" "$([ "$(ms)" -lt 5000 ] && echo yes || ms)" "yes"
hold
# Ctrl+C: sudo holds SIGINT blocked for the whole authentication, so it must be
# seen pending, and stay pending for sudo's own check.
export HARNESS_SIGNALS=sudo
start 30; kill -INT "$ASK"; t0="$(date +%s)"; finish
is "Ctrl+C as sudo holds it (blocked)" "$RESULT" "interrupted"
is "  within a second or two" "$([ $(($(date +%s) - t0)) -le 2 ] && echo yes)" "yes"
has "  and stays pending for sudo" "$OUT" "int-pending=1"
is "  and removes the request" "$(find "$R/requests" -type f | wc -l | tr -d ' ')" "0"
export HARNESS_SIGNALS=caught
for s in HUP TERM INT; do
  start 30; kill -"$s" "$ASK"; finish
  is "SIG$s caught by sudo's handler ends the wait" "$RESULT" "interrupted"
  is "  and the handler still ran" "$([ "${OUT##*caught=}" -gt 0 ] && echo yes)" "yes"
done
unset HARNESS_SIGNALS

echo "================ pending requests"
for i in 1 2 3 4 5 6 7 8; do : >"$R/requests/0000000000000000000000000000000$i.req"; done
OUT="$("$H" ask "$R" 8 2>"$T/log")"
has "eight waiting: no ninth" "$OUT" "result=too-many-pending"
is "  nothing added" "$(find "$R/requests" -type f | wc -l | tr -d ' ')" "8"
has "  and it is logged" "$(cat "$T/log")" "result=too-many-pending"
rm -f "$R/requests/00000000000000000000000000000008.req"
OUT="$("$H" ask "$R" 1 2>/dev/null)"
has "seven waiting: the eighth is asked" "$OUT" "result=expired"
for f in "$R"/requests/*.req; do touch -t 200001010000 "$f"; done
: >"$R/responses/old.rsp"; touch -t 200001010000 "$R/responses/old.rsp"
start 1; finish
is "what a killed sudo left is swept" "$(find "$R/requests" "$R/responses" -type f | wc -l | tr -d ' ') $RESULT" "0 expired"

echo "================ what the request says, whatever the command holds"
esc=$'\x1b'; rlo=$'\xe2\x80\xae'; raw=$'\xff'
"$H" request 'a "q" \ b' $'two\nlines\ttab' "${esc}[2J" "x${rlo}y" "bad${raw}byte" '' 'é 日本' >"$T/q.req" 2>"$T/log"
is "it is JSON" "$(jq -e . "$T/q.req" >/dev/null 2>&1 && echo yes)" "yes"
is "no control byte is raw" "$(LC_ALL=C tr -d '\n' <"$T/q.req" | LC_ALL=C tr -dc '\000-\037\177' | wc -c | tr -d ' ')" "0"
lacks "no bidi override is raw" "$(cat "$T/q.req")" "$rlo"
is "the arguments come back" "$(jq -c '.argv[2:]' "$T/q.req")" \
  "$(jq -cn --arg a 'a "q" \ b' --arg b $'two\nlines\ttab' --arg c "${esc}[2J" --arg d "x${rlo}y" --arg e 'bad�byte' --arg f 'é 日本' '[$a,$b,$c,$d,$e,"",$f]')"
lacks "the log line holds no control character" "$(tr -d '\n' <"$T/log")" "$esc"
lacks "  nor a bidi override" "$(cat "$T/log")" "$rlo"
long="$(printf '%500s' '' | tr ' ' a)"
"$H" request "$long" >/dev/null 2>"$T/log"
cmd="$(sed -n 's/.* command=//p' "$T/log")"
is "the log's command is cut at 200 bytes" "${#cmd}" "200"
many=(); for i in $(seq 1 100); do many+=("$i"); done
"$H" request "${many[@]}" >"$T/q.req" 2>/dev/null
is "64 arguments at most, marked" "$(jq -r '"\(.argv | length) \(.truncated)"' "$T/q.req")" "64 true"
is "  truncated stands before pane" "$(jq -r 'keys_unsorted[12:16] | join(",")' "$T/q.req")" "argv,env,truncated,pane"
"$H" request "$(printf '%9000s' '' | tr ' ' b)" tail >"$T/q.req" 2>/dev/null
is "4096 bytes of arguments at most, marked" "$(jq -r '"\([.argv[] | utf8bytelength] | add) \(.truncated)"' "$T/q.req")" "4096 true"
TMUX_PANE='%12' "$H" request >"$T/q.req" 2>/dev/null; is "a tmux pane id" "$(jq -r .pane "$T/q.req")" "%12"
TMUX_PANE='%1;x' "$H" request >"$T/q.req" 2>/dev/null; is "anything else is no pane" "$(jq -r .pane "$T/q.req")" ""
is "the parent's name" "$(jq -r .parent "$T/q.req")" "bash"
bash -c 'echo $$ >"$1"; exec "$2" request' -- "$T/pid" "$H" >"$T/q.req" 2>/dev/null
is "the asking process's own id, from the kernel" "$(jq -r .pid "$T/q.req")" "$(cat "$T/pid")"
(exec -a '' "$H" request after) >"$T/q.req" 2>/dev/null
is "an empty argv[0] does not slide the environment into argv" "$(jq -c .argv "$T/q.req")" '["","request","after"]'

echo "================ sudo that edits files is not asked about"
# sudo under the name sudoedit (a link) edits files while its command line can
# read like a command to run.
ln -s "$H" "$T/as/sudoedit"; ln -s "$H" "$T/as/sudo-other"
is "a link named sudoedit" "$("$T/as/sudoedit" request /etc/hosts 2>/dev/null)" "not-run-as-sudo"
is "  whatever argv[0] says" "$( (exec -a sudo "$T/as/sudoedit" request /bin/ls) 2>/dev/null)" "not-run-as-sudo"
is "  nor with a path there" "$( (exec -a /usr/bin/sudo "$T/as/sudoedit" request) 2>/dev/null)" "not-run-as-sudo"
is "a link by any other name" "$("$T/as/sudo-other" request 2>/dev/null)" "not-run-as-sudo"
is "a name that cannot be read" "$(HARNESS_PROGNAME='' "$H" request 2>/dev/null)" "not-run-as-sudo"
is "sudo under another argv[0] still runs commands: asked, and shown it" \
  "$( (exec -a sudoedit "$H" request x) 2>/dev/null | jq -r '.argv[0]')" "sudoedit"
is "  the same with a path" "$( (exec -a /x/y/sudoedit "$H" request x) 2>/dev/null | jq -r '.argv[0]')" "/x/y/sudoedit"
is "sudo -e stays in the command line" "$("$H" request -e /etc/hosts 2>/dev/null | jq -c '.argv[1:]')" \
  '["request","-e","/etc/hosts"]'

echo "================ a command line that cannot be read whole"
# A padded environment, the largest exec takes: KERN_PROCARGS2 then returns
# the end of the process's strings, and the leading arguments vanish from it.
env -i /usr/bin/perl -e 'for (my $n = 1048576; $n > 800000; $n -= 16) { $ENV{PAD} = "A" x $n; exec @ARGV } die "no size fits"' \
  "$H" request LEADING-one LEADING-two >"$T/q.req" 2>/dev/null
is "a padded environment takes no argument out of the request" "$(jq -c '.argv[1:]' "$T/q.req")" \
  '["request","LEADING-one","LEADING-two"]'
is "sudo splits --preserve-env=A,B where it stands: not asked" "$("$H" cut --preserve-env=HOME,PATH -v 2>/dev/null)" "cannot-read"
is "  nor when it is the last argument" "$("$H" cut -s --preserve-env=HOME,PATH 2>/dev/null)" "cannot-read"
is "  nor abbreviated there" "$("$H" cut -s --preserve-e=HOME,PATH 2>/dev/null)" "cannot-read"
is "one variable, not the last argument: asked" "$("$H" request --preserve-env=HOME -s 2>/dev/null | jq -r '.argv[2]')" \
  "--preserve-env=HOME"
is "another --name=value at the end: asked" "$("$H" request --accept-dns=false 2>/dev/null | jq -r '.argv[2]')" \
  "--accept-dns=false"
cat >"$T/twice.c" <<'C'
#include <unistd.h>
int main(int argc, char **argv) {
  char *env[] = { "EDITOR=/usr/bin/true", "EDITOR=/bin/sh", 0 };
  if (argc > 1) execve(argv[1], argv + 1, env);
  return 1;
}
C
"$CC" "$T/twice.c" -o "$T/twice" 2>"$T/cc.err"
is "a variable set twice: not asked" "$("$T/twice" "$H" request 2>/dev/null)" "cannot-read"
mkdir "$T/gone"
is "a directory that no longer exists: not asked" "$( (cd "$T/gone" && rmdir "$T/gone" && "$H" request 2>/dev/null) )" "cannot-read"

echo "================ the environment that travels with the command"
reqenv() { env -i "$@" "$H" request 2>/dev/null | jq -c .env; }
OWN="$(/usr/bin/perl -e 'print((getpwuid($<))[7])')"
is "nothing set" "$(reqenv)" "{}"
is "HOME as the account has it is left out" "$(reqenv HOME="$OWN")" "{}"
is "the five, in their order" "$(reqenv PATH=/tmp/x:/usr/bin SUDO_EDITOR=s VISUAL=v EDITOR=e HOME=/tmp/h LANG=C)" \
  '{"HOME":"/tmp/h","EDITOR":"e","VISUAL":"v","SUDO_EDITOR":"s","PATH":"/tmp/x:/usr/bin"}'
env -i EDITOR=e PATH="$(printf '%9000s' '' | tr ' ' p)" "$H" request >"$T/q.req" 2>/dev/null
is "4096 bytes of them at most, marked" "$(jq -r '"\([.env[] | utf8bytelength] | add) \(.truncated)"' "$T/q.req")" "4096 true"

echo "================ characters that show nothing"
shy=$'\xc2\xad'; filler=$'\xe3\x85\xa4'; tag=$'\xf3\xa0\x81\x81'
"$H" request "a${shy}b" "c${filler}d" "e${tag}f" >"$T/q.req" 2>"$T/log"
for c in "$shy" "$filler" "$tag"; do lacks "not raw in the request" "$(cat "$T/q.req")" "$c"; lacks "  nor in the log" "$(cat "$T/log")" "$c"; done
has "past U+FFFF, a surrogate pair" "$(cat "$T/q.req")" 'e\udb40\udc41f'
is "  and all of them come back" "$(jq -c '.argv[2:]' "$T/q.req")" \
  "$(jq -cn --arg a "a${shy}b" --arg b "c${filler}d" --arg c "e${tag}f" '[$a,$b,$c]')"

echo "================ a directory anybody fills"
mkroot; hold
( cd "$R/responses" && i=0; while [ "$i" -lt 2000 ]; do : >"junk$i"; i=$((i+1)); done; touch -t 200001010000 junk* )
export HARNESS_SIGNALS=sudo HARNESS_PRESIGNAL=1
OUT="$("$H" ask "$R" 8 2>/dev/null)"
unset HARNESS_SIGNALS HARNESS_PRESIGNAL
has "a Ctrl+C already pending ends the sweep" "$OUT" "result=interrupted"
is "  before it touched anything, and no request" \
  "$(find "$R/responses" -type f | wc -l | tr -d ' ') $(find "$R/requests" -type f | wc -l | tr -d ' ')" "2000 0"
start 1; finish
left="$(find "$R/responses" -type f | wc -l | tr -d ' ')"
is "one sweep looks at 512 entries, no more" "$left $RESULT" "1488 expired"
release

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
