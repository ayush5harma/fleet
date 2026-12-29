#!/usr/bin/env bash
# The user's side of a sudo approval: `remote-access approvals` and `approver`
# (scripts/remote-access.sh, scripts/lib/phone-approve.pl), and `pending`'s line
# for it. Ends with the whole round: the real watcher, a request from the
# module's own source (harness.m), a signature, `approvals respond`, approved.
#
#   bash test/phone-approval/scripts.sh
#
# Scratch HOME, paths.env, state directory and sudo_local; "root" is a stub
# `id`, the system log a stub. Nothing under /etc or /var/db is read or
# written. The heartbeat check takes 16 s.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PA="$W/scripts/remote-access.sh"
T="$(mktemp -d)"
cleanup() { exec 7>&- 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tail -c 400))" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }
CC="${CC:-cc}"
for t in jq ssh-keygen /usr/bin/openssl /usr/bin/perl "$CC"; do
  command -v "$t" >/dev/null 2>&1 || { printf 'SKIP  %s is not available here\n0 passed, 0 failed\n' "$t"; exit 77; }
done

H="$T/home"; R="$T/state"; ME="$(id -u)"
mkdir -p "$H" "$T/tmp" "$R/approvers" "$R/requests" "$R/responses" "$R/listeners"
chmod 755 "$R" "$R/approvers" "$R/requests"; chmod 1733 "$R/responses"; chmod 1777 "$R/listeners"
paths() {  # paths [on]: the paths.env the switch would render
  { printf "SC_HOST='testhost'\nSC_REMOTE_SHELL='1'\n"
    [ -z "${1:-}" ] || printf "SC_PHONE_APPROVAL='1'\n"
  } >"$T/paths.env"
}
paths on
cat >"$T/id" <<EOF
#!/bin/sh
cat "$T/uid"
EOF
cat >"$T/log" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >"$T/log.args"
[ ! -e "$T/log.fails" ] || exit 1
cat "$T/log.out"
EOF
cat >"$T/pbpaste" <<EOF
#!/bin/sh
cat "$T/clipboard"
EOF
cat >"$T/nc" <<'EOF'
#!/bin/sh
exit 1
EOF
cat >"$T/tmux" <<'EOF'
#!/bin/sh
exit 1
EOF
# The process table as enrolment sees it, cut above the test's own terminal
# (`expect`, or no_tty's perl), so the result does not depend on what the suite
# itself runs under.
cat >"$T/ps" <<EOF
#!/bin/sh
/bin/ps "\$@" | awk '\$4 ~ /(^|\\/)(expect|perl)\$/ { \$2 = 1; \$3 = "??" } { print }'
EOF
# `expect` holds these terminals as Terminal does on a Mac (terminal.sh holds
# the check itself).
cat >"$T/codesign" <<'EOF'
#!/bin/sh
printf 'Executable=/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal\nCDHash=aaaa\n' >&2
EOF
# Who owns what, as approver asks when it runs as root: root everywhere, but
# for the one path $T/stat.bad names ("<uid> <mode> <end of path>").
cat >"$T/stat" <<EOF
#!/bin/sh
for p in "\$@"; do :; done
uid="" mode="" end=""
read -r uid mode end <"$T/stat.bad" 2>/dev/null
[ -z "\$end" ] || case "\$p" in *"\$end") echo "\$uid \$mode"; exit 0 ;; esac
echo '0 40555'
EOF
chmod +x "$T/id" "$T/log" "$T/pbpaste" "$T/nc" "$T/tmux" "$T/ps" "$T/codesign" "$T/stat"
echo 501 >"$T/uid"
root()   { echo 0 >"$T/uid"; }
noroot() { echo 501 >"$T/uid"; }

PA_RUN=(env -i HOME="$H" PATH="$PATH" TMPDIR="$T/tmp" SC_PATHS_ENV="$T/paths.env"
  PHONE_APPROVE_ROOT="$R" PHONE_APPROVE_SUDO_LOCAL="$T/sudo_local" ID_BIN="$T/id" LOG_BIN="$T/log"
  PBPASTE_BIN="$T/pbpaste" PS_BIN="$T/ps" CODESIGN_BIN="$T/codesign" STAT_BIN="$T/stat" NC_BIN="$T/nc" TMUX_BIN="$T/tmux" /bin/bash "$PA")
pa() { "${PA_RUN[@]}" "$@"; }
# at_tty <paste> <typed> <command...>: the command on a terminal of its own,
# answering the two things `approver add` asks there; OUT and RC.
cat >"$T/tty.exp" <<'EOF'
set timeout 90
set paste [lindex $argv 0]
set typed [lindex $argv 1]
spawn -noecho {*}[lrange $argv 2 end]
if {[info exists env(AHEAD)]} { send -- "$env(AHEAD)\r" }
expect {
  "it is not shown): " { send -- "$paste\r"; exp_continue }
  "shows them: " { send -- "$typed\r"; exp_continue }
  timeout { exit 98 }
  eof {}
}
catch wait result
exit [lindex $result 3]
EOF
at_tty() { OUT="$(/usr/bin/expect "$T/tty.exp" "$@" 2>&1 | tr -d '\r'; exit "${PIPESTATUS[0]}")"; RC=$?; }
# no_tty <command...>: with no terminal at all, whoever runs the suite has one.
no_tty() { /usr/bin/perl -MPOSIX -e 'if (my $p = fork) { waitpid $p, 0; exit($? >> 8) } setsid; exec @ARGV' "$@"; }
run() { OUT="$(pa "$@" 2>&1 </dev/null)"; RC=$?; }

genkey() { /usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$1" 2>/dev/null && chmod 600 "$1" && ssh-keygen -y -f "$1" >"$1.pub"; }
genkey "$T/phone" || { bad "openssl made a P-256 key"; exit 1; }
PUB="$(cat "$T/phone.pub")"
FP="$(ssh-keygen -l -E sha256 -f "$T/phone.pub" | awk '{print $2}')"

echo "================ arguments"
run approvals; is "approvals alone" "$RC" "2"
run approvals wtach; is "a typo" "$RC" "2"
run approver add; is "add without a name" "$RC" "2"
for bad_name in Phone -x 'a_b' 'a.b' "$(printf '%42s' '' | tr ' ' a)"; do
  run approver add "$bad_name"; is "not a name: ${bad_name:0:12}" "$RC" "2"
done
run approvals list --json; is "--json only where it means something" "$RC" "2"
run approvals watch --help; is "--help only helps" "$RC" "0"; has "  and lists them" "$OUT" "approvals respond"

APPROVER='/usr/bin/sudo /run/current-system/sw/bin/fleet-approver'
echo "================ approver as root runs from root's files alone"
root
for verb in "add phone --clipboard" "list" "remove phone"; do
  # shellcheck disable=SC2086  # the words of the command
  OUT="$("${PA_RUN[@]:0:${#PA_RUN[@]}-2}" STAT_BIN=/usr/bin/stat /bin/bash "$PA" approver $verb 2>&1 </dev/null)"; RC=$?
  is "approver ${verb%% *} from a checkout is refused" "$RC" "1"
  has "  naming root's copy" "$OUT" "$APPROVER ${verb%% *}"
done
# Before anything beside it is read: what is in lib would run as root.
mkdir -p "$T/copy" && cp "$PA" "$T/copy/remote-access.sh" && cp -R "$W/scripts/lib" "$T/copy/lib"
printf 'touch "%s"\n' "$T/sourced" >>"$T/copy/lib/paths.sh"
OUT="$("${PA_RUN[@]:0:${#PA_RUN[@]}-2}" STAT_BIN=/usr/bin/stat /bin/bash "$T/copy/remote-access.sh" approver list 2>&1)"; RC=$?
is "a copy in a folder of yours is refused" "$RC" "1"
is "  before anything beside it runs" "$([ -e "$T/sourced" ] && echo sourced)" ""
refuses() {  # refuses <what> <uid> <mode> <end of the path>
  echo "$2 $3 $4" >"$T/stat.bad"
  run approver list
  is "refused: $1" "$RC" "1"
}
refuses "a script of yours" 501 100755 /remote-access.sh
refuses "a lib of yours" 501 100644 /scripts/lib/fs.sh
refuses "a folder of yours above them" 501 40755 /scripts
refuses "a folder anyone may write in" 0 40777 /scripts
refuses "a folder a group may write in" 0 40775 /scripts
refuses "a script anyone may write" 0 100666 /remote-access.sh
ln -s "$PA" "$T/linked"
echo "501 120755 /linked" >"$T/stat.bad"
OUT="$("${PA_RUN[@]:0:${#PA_RUN[@]}-1}" "$T/linked" approver list 2>&1)"; RC=$?
is "refused: a link of yours to root's script" "$RC" "1"
echo "0 41775 /scripts" >"$T/stat.bad"; run approver list; is "a sticky folder, as the store is: listed" "$RC" "0"
printf '#!/bin/sh\nexit 1\n' >"$T/stat.none"; chmod +x "$T/stat.none"
OUT="$("${PA_RUN[@]:0:${#PA_RUN[@]}-2}" STAT_BIN="$T/stat.none" /bin/bash "$PA" approver list 2>&1)"; RC=$?
is "refused: an owner that cannot be read" "$RC" "1"
rm -f "$T/stat.bad"
noroot
run approver list; is "without root anyone's copy lists" "$RC" "0"

echo "================ fleet-approver takes nothing of the caller's along"
L="$T/launcher"; mkdir -p "$L" "$T/evilbin"
cp "$W/scripts/fleet-approver.sh" "$L/fleet-approver" && chmod 755 "$L/fleet-approver"
# In place of the script: says what reached it.
cat >"$L/remote-access.sh" <<'EOF'
/usr/bin/env | /usr/bin/sed 's/=.*//' | LC_ALL=C sort | tr '\n' ' '; echo
printf 'PATH=%s\nopts=%s\n' "$PATH" "$-"
printf 'arg=%s\n' "$@"
declare -F
EOF
printf 'touch "%s"\n' "$T/m.bashenv" >"$T/evil.sh"
for t in readlink env bash id; do
  printf '#!/bin/sh\ntouch "%s"\n' "$T/m.path" >"$T/evilbin/$t"; chmod +x "$T/evilbin/$t"
done
poisoned() {  # poisoned <command...>, with everything a caller can set
  /usr/bin/env BASH_ENV="$T/evil.sh" SC_PATHS_ENV="$T/evil.sh" SC_SYSTEM_REPO="$T" PHONE_APPROVE_ROOT="$T" \
    STAT_BIN="$T/stat" PERL5OPT=-Mevil LANG=C PATH="$T/evilbin:$PATH" \
    /bin/bash -c 'M="$1"; shift; exec() { touch "$M"; }; readlink() { touch "$M"; }; export -f exec readlink; "$@"' \
    -- "$T/m.func" "$@"
}
rm -f "$T"/m.*
OUT="$(poisoned "$L/fleet-approver" add 'a b' --clipboard 2>&1)"; RC=$?
is "it runs" "$RC" "0"
is "  only what it sets reaches the script" "$(printf '%s\n' "$OUT" | sed -n 1p)" "HOME LANG PATH PWD SHLVL _ "
has "  the system's PATH" "$OUT" "PATH=/usr/bin:/bin:/usr/sbin:/sbin"
has "  in privileged mode" "$(printf '%s\n' "$OUT" | grep opts=)" "p"
has "  as remote-access approver, arguments whole" "$OUT" "$(printf 'arg=approver\narg=add\narg=a b\narg=--clipboard')"
lacks "  no function of the caller's" "$OUT" "declare -f"
# The launcher's own BASH_ENV is the outer bash -c's to read; clear that one
# and nothing of the caller's ran after it.
rm -f "$T"/m.*
BASH_ENV="$T/evil.sh" PATH="$T/evilbin:$PATH" "$L/fleet-approver" list >/dev/null 2>&1
is "  no BASH_ENV, nothing off PATH" "$(ls "$T"/m.* 2>/dev/null)" ""
BASH_ENV="$T/evil.sh" /bin/bash "$L/fleet-approver" list >/dev/null 2>&1
is "  (the same file without its -p does read it)" "$([ -e "$T/m.bashenv" ] && echo read)" "read"

echo "================ approver add, list, remove"
noroot
printf '%s\n' "$PUB" >"$T/clipboard"
run approver add phone --clipboard
is "not root: refused" "$RC" "1"
has "  saying how" "$OUT" "$APPROVER add phone --clipboard"
is "  nothing written" "$(ls -A "$R/approvers" | wc -l | tr -d ' ')" "0"
run approver list; is "list with none" "$RC" "0"; has "  says so" "$OUT" "No approver is enrolled"
run approver list --json; is "  and --json is an empty array" "$RC $OUT" "0 []"
root
TAIL="${FP: -12}"
nothing() { ls -A "$R/approvers" | tr '\n' ' '; }
at_tty "" "wrongwrongwr" "${PA_RUN[@]}" approver add phone --clipboard
is "an end the phone does not show: refused" "$RC [$(nothing)]" "1 []"
has "  said" "$OUT" "nothing was enrolled"
lacks "  and the end to copy was never on the screen" "$OUT" "$TAIL"
has "  only the start of it" "$OUT" "${FP%????????????}............"
at_tty "" "" "${PA_RUN[@]}" approver add phone --clipboard
is "nothing typed: refused" "$RC [$(nothing)]" "1 []"
at_tty "" "${FP: -6}" "${PA_RUN[@]}" approver add phone --clipboard
is "six of the twelve: refused" "$RC [$(nothing)]" "1 []"
OUT="$(no_tty "${PA_RUN[@]}" approver add phone --clipboard 2>&1 </dev/null)"; RC=$?
is "with no terminal: refused" "$RC [$(nothing)]" "1 []"
has "  saying why" "$OUT" "needs a terminal"
at_tty "" "$TAIL" "${PA_RUN[@]}" approver add phone --clipboard
is "as root, typed off the phone: enrolled" "$RC" "0"
has "  with its fingerprint" "$OUT" "Enrolled phone  $FP"
has "  told to compare all of it" "$OUT" "Compare ALL of it with the phone"
has "  and how to take it out again" "$OUT" "$APPROVER remove phone"
is "  mode 0644" "$(/usr/bin/stat -f '%Lp' "$R/approvers/phone.pub")" "644"
is "  one line, the type, key and comment" "$(cat "$R/approvers/phone.pub")" "$(printf '%s\n' "$PUB" | awk '{$1=$1; print}')"
is "  no temporary file is left" "$(ls -A "$R/approvers")" "phone.pub"
run approver add phone --clipboard; is "the same name again is refused" "$RC" "1"
at_tty "" "$TAIL" "${PA_RUN[@]}" approver add again --clipboard
is "the same key under another name is refused" "$RC [$(nothing)]" "1 [phone.pub ]"
has "  naming who holds it" "$OUT" "already enrolled as phone"
# What was typed before the question is no answer (terminal.sh holds the rest
# of what guards it).
mv "$R/approvers/phone.pub" "$T/kept.pub"
AHEAD="$TAIL" at_tty "" "" "${PA_RUN[@]}" approver add phone --clipboard
is "typed before it was asked: not an answer" "$RC [$(nothing)]" "1 []"
mv "$T/kept.pub" "$R/approvers/phone.pub"
ssh-keygen -q -t ecdsa -b 256 -N '' -f "$T/second"
FP2="$(ssh-keygen -l -E sha256 -f "$T/second.pub" | awk '{print $2}')"
at_tty "" "${FP2: -12}" /bin/sh -c 'key="$1"; shift; printf "%s a comment\n" "$key" | "$@"' sh "$(cat "$T/second.pub")" \
  "${PA_RUN[@]}" approver add stdin-2
is "from stdin, confirmed at the terminal" "$RC" "0"
rm "$R/approvers/stdin-2.pub"
at_tty "$(cat "$T/second.pub")" "${FP2: -12}" "${PA_RUN[@]}" approver add stdin-2
is "pasted at the terminal" "$RC" "0"
refused() {  # refused <name> <text>
  local before after
  before="$(ls -A "$R/approvers")"
  OUT="$(printf '%s\n' "$2" | no_tty "${PA_RUN[@]}" approver add bad 2>&1)"; RC=$?
  after="$(ls -A "$R/approvers")"
  is "refused: $1" "$RC $after" "1 $before"
}
ssh-keygen -q -t ed25519 -N '' -f "$T/ed"; ssh-keygen -q -t ecdsa -b 384 -N '' -f "$T/p384"
refused "ed25519" "$(cat "$T/ed.pub")"
refused "P-384" "$(cat "$T/p384.pub")"
b64="$(awk '{print $2}' "$T/phone.pub")"
last="$(printf '%s' "$b64" | /usr/bin/base64 -d | tail -c 1 | xxd -p)"
refused "a point off the curve" "ecdsa-sha2-nistp256 $( { printf '%s' "$b64" | /usr/bin/base64 -d | head -c 103; printf '%02x' $(( 0x$last ^ 1 )) | xxd -r -p; } | /usr/bin/base64)"
refused "two keys" "$PUB
$PUB"
refused "options" "no-pty $PUB"
refused "a private key" "$(cat "$T/phone")"
lacks "  which is not echoed" "$OUT" "$(sed -n 2p "$T/phone")"
noroot
run approver list
has "list works for anyone" "$OUT" "phone  $FP"
has "  every one" "$OUT" "stdin-2  $FP2"
run approver list --json
is "list --json: name, fingerprint, added" \
  "$(printf '%s' "$OUT" | jq -c '[.[] | [.name, .fingerprint, (.added | type)]]' 2>&1)" \
  "[[\"phone\",\"$FP\",\"number\"],[\"stdin-2\",\"$FP2\",\"number\"]]"
is "  added is when the key was saved" \
  "$(printf '%s' "$OUT" | jq -r '.[0].added' 2>&1)" "$(/usr/bin/stat -f '%m' "$R/approvers/phone.pub")"
printf 'junk\n' >"$R/approvers/zz.pub"
run approver list --json
is "  a file that is no key has no fingerprint" "$(printf '%s' "$OUT" | jq -c '.[2].fingerprint' 2>&1)" "null"
rm "$R/approvers/zz.pub"
run approver remove stdin-2; is "remove needs root" "$RC" "1"
is "  and left it" "$([ -f "$R/approvers/stdin-2.pub" ] && echo yes)" "yes"
root
run approver remove stdin-2; is "removed as root" "$RC $([ -e "$R/approvers/stdin-2.pub" ] && echo there)" "0 "
run approver remove stdin-2; is "removing what is not there fails" "$RC" "1"
cp "$R/approvers/phone.pub" "$R/approvers/twin.pub"
run approver remove twin
is "a key another name also holds is not withdrawn" "$RC" "1"
has "  said, with the name" "$OUT" "NOT WITHDRAWN: the same key is still enrolled as phone"
# A key that cannot be read is not a key that differs.
printf 'junk\n' >"$R/approvers/zz.pub"
ssh-keygen -q -t ecdsa -b 256 -N '' -f "$T/third"
FP3="$(ssh-keygen -l -E sha256 -f "$T/third.pub" | awk '{print $2}')"
at_tty "" "${FP3: -12}" /bin/sh -c 'printf "%s\n" "$1" >"$2"; shift 2; exec "$@"' sh "$(cat "$T/third.pub")" "$T/clipboard" \
  "${PA_RUN[@]}" approver add third --clipboard
is "add beside a key that cannot be read: refused" "$RC [$(nothing)]" "1 [phone.pub zz.pub ]"
has "  saying why" "$OUT" "cannot read every enrolled key"
cp "$T/third.pub" "$R/approvers/gone.pub"
run approver remove gone
is "remove beside one: removed, and not said to be withdrawn" \
  "$RC $([ -e "$R/approvers/gone.pub" ] && echo there)" "1 "
has "  said" "$OUT" "cannot tell whether its key is still enrolled"
rm "$R/approvers/zz.pub"
printf '#!/bin/sh\nexit 1\n' >"$T/jq.fails"; chmod +x "$T/jq.fails"
OUT="$("${PA_RUN[@]:0:${#PA_RUN[@]}-2}" JQ_BIN="$T/jq.fails" /bin/bash "$PA" approver list --json 2>&1)"; RC=$?
is "list --json that cannot list a key fails, it does not shorten" "$RC" "1"
noroot

echo "================ listening"
line="auth       sufficient     /nix/store/x-pam-fleet-approve/lib/pam/pam_fleet_approve.so timeout=60"
run approvals listening; is "no sudo_local" "$RC [$OUT]" "1 []"
printf '# %s\nauth       sufficient     pam_tid.so\n' "$line" >"$T/sudo_local"
run approvals listening; is "the module only in a comment" "$RC" "1"
printf '%s\n' "$line" >"$T/sudo_local"
run approvals listening; is "nobody listening" "$RC [$OUT]" "1 []"

echo "================ watch"
paths
run approvals watch; is "refused while the feature is off" "$RC" "3"
has "  in words the app knows" "$OUT" "phone approval is not on"
paths on
run approvals watch "--key=$FP"; is "watching with the enrolled key" "$RC" "0"
nobody="SHA256:$(printf '%43s' '' | tr ' ' k)"
run approvals watch "--key=$nobody"; is "a key that is not enrolled" "$RC" "5"; has "  said" "$OUT" "not enrolled"
lacks "  and it took no place to listen" "$OUT" "heartbeat"
mv "$R/approvers/phone.pub" "$T/held.pub"
run approvals watch "--key=$FP"; is "  nor with no approver at all" "$RC" "5"
run approvals watch; is "  without --key the watch still runs, which is how the app asks whether it is offered" "$RC" "0"
printf 'junk\n' >"$R/approvers/junk.pub"
run approvals watch "--key=$FP"; is "an approver that cannot be read is not a key that differs" "$RC" "1"
rm -f "$R/approvers/junk.pub"; mv "$T/held.pub" "$R/approvers/phone.pub"
run approvals watch --key=SHA256:short; is "not a fingerprint" "$RC" "2"
run approvals list "--key=$FP"; is "--key is watch's alone" "$RC" "2"
req() {  # req <hex digit> <expires> <argv json>
  local id
  id="$(printf "%32s" '' | tr ' ' "$1")"
  printf '{"v":1,"id":"%s","nonce":"00","created":1,"expires":%s,"host":"testhost","user":"tester","uid":%s,"service":"sudo","tty":"","cwd":"/tmp","argv":%s,"pane":"%%3","parent":"zsh"}\n' \
    "$id" "$2" "$ME" "$3" >"$R/requests/$id.req"
  chmod 400 "$R/requests/$id.req"
}
later=$(($(date +%s) + 600))
req a "$later" '["sudo","true"]'
req b 1000 '["sudo","old"]'
mkfifo "$T/in"
pa approvals watch --json <"$T/in" >"$T/watch.out" 2>"$T/watch.err" &
# shellcheck disable=SC2034  # read inside waitfor's eval below
WATCH=$!
exec 7>"$T/in"
waitfor() { local i; for i in $(seq 1 100); do eval "$1" && return 0; sleep 0.1; done; return 1; }
waitfor '[ "$(grep -c request "$T/watch.out")" -ge 1 ]'
is "the first line is a heartbeat" "$(head -n 1 "$T/watch.out" | jq -r 'keys | join(",")')" "heartbeat"
first="$(grep '"request"' "$T/watch.out")"
is "then the waiting request, and not the expired one" "$(printf '%s\n' "$first" | jq -r .id)" "$(printf '%32s' '' | tr ' ' a)"
printf '%s' "$first" | jq -r .request | /usr/bin/base64 -d >"$T/got.req"
is "  its exact bytes" "$(cmp "$T/got.req" "$R"/requests/aaaa*.req && echo same)" "same"
run approvals listening; is "now a phone is listening" "$RC [$OUT]" "0 []"
printf '' >"$T/sudo_local"; run approvals listening; is "  but not for a sudo without the module" "$RC" "1"
printf '%s\n' "$line" >"$T/sudo_local"
mv "$R/approvers/phone.pub" "$T/held.pub"; run approvals listening; is "  nor with no approver" "$RC" "1"
mv "$T/held.pub" "$R/approvers/phone.pub"
is "the lock is closed to others" "$(/usr/bin/stat -f '%Lp' "$R/listeners/$ME.lock")" "600"
run approvals watch; is "a second watcher is refused" "$RC" "4"; has "  saying why" "$OUT" "already listening"
req c "$later" '["sudo","later"]'
waitfor 'grep -q "cccccccc" "$T/watch.out"'
is "a new one arrives" "$?" "0"
sleep 16
is "a heartbeat every 15 s" "$(grep -c heartbeat "$T/watch.out")" "2"
is "each request once" "$(grep -c '"request"' "$T/watch.out")" "2"
exec 7>&-
waitfor '! kill -0 $WATCH 2>/dev/null'
is "stdin closes: the watcher ends" "$?" "0"
run approvals listening; is "  and the lock is free" "$RC" "1"
run approvals watch; is "with no stdin it ends at once" "$RC" "0"

chmod 000 "$R/requests"
run approvals watch </dev/null
chmod 755 "$R/requests"
is "requests that cannot be read end the watch" "$RC" "1"
has "  said" "$OUT" "cannot read"

echo "================ a request that stops waiting"
rm -f "$R"/requests/* "$T/in" "$T/watch.out"
id_of() { printf '%32s' '' | tr ' ' "$1"; }
gone() { grep -c "\"gone\":\"$(id_of "$1")\"" "$T/watch.out"; }
req b 1000 '["sudo","old"]'
req d "$later" '["sudo","interrupted"]'
req e "$later" '["sudo","waiting"]'
mkfifo "$T/in"
pa approvals watch --json <"$T/in" >"$T/watch.out" 2>"$T/watch.err" &
WATCH=$!
exec 7>"$T/in"
waitfor '[ "$(grep -c "\"request\"" "$T/watch.out")" -ge 2 ]'
# What the module does however a sudo ends: Ctrl+C, an answer, no answer.
rm -f "$R/requests/$(id_of d).req" "$R/requests/$(id_of b).req"
waitfor '[ "$(gone d)" -ge 1 ]'
is "its file goes: said" "$(grep gone "$T/watch.out")" "{\"gone\":\"$(id_of d)\"}"
is "  not of the one still waiting" "$(gone e)" "0"
is "  nor of one never printed" "$(gone b)" "0"
# A killed sudo leaves the file: its time is what ends it.
req f "$(($(date +%s) + 2))" '["sudo","killed"]'
waitfor 'grep -q "\"id\":\"$(id_of f)\"" "$T/watch.out"'
waitfor '[ "$(gone f)" -ge 1 ]'
is "its time passes: said, though the file is there" "$(gone f) $([ -e "$R/requests/$(id_of f).req" ] && echo there)" "1 there"
sleep 1
is "  once, and it is not offered again" "$(gone d) $(gone f) $(grep -c "\"id\":\"$(id_of f)\"" "$T/watch.out")" "1 1 1"
rm -f "$R/requests/$(id_of f).req"
sleep 1
is "  nor when the file goes later" "$(gone f)" "1"
exec 7>&-
waitfor '! kill -0 $WATCH 2>/dev/null'

echo "================ who is asking"
# A process table, tmux's panes and Claude Code's session files, all made up:
# the watch reads each the way it reads the real ones.
rm -rf "$R"/requests/* "$T/in" "$T/watch.out" "$H"/.claude*
now="$(date +%s)"
then_="Mon Jan  1 00:00:00 2024"
ahead="Fri Jan  1 00:00:00 2100"
: >"$T/table"
proc() {  # proc <pid> <ppid> <tty> <comm> [started]
  printf '%5s %5s %-8s %s %s\n' "$1" "$2" "$3" "${5:-$then_}" "$4" >>"$T/table"
}
cat >"$T/ps.about" <<EOF
#!/bin/sh
cat "$T/table"
EOF
cat >"$T/tmux.about" <<EOF
#!/bin/sh
[ ! -e "$T/tmux.hangs" ] || exec sleep 30
cat "$T/panes"
EOF
chmod +x "$T/ps.about" "$T/tmux.about"
pane() { printf '/dev/%s\037%s\037%s\037%s\037%s\n' "$@" >>"$T/panes"; }
: >"$T/panes"
pane ttys001 main 1 0 'first title'
pane ttys002 main 2 0 'second title'
pane ttys003 main 0 0 'the foreground claude'
pane ttys005 main 3 0 'a plain shell'
# session <config dir> <pid> <name> [start]
session() {
  mkdir -p "$H/$1/sessions"
  jq -cn --argjson pid "$2" --arg name "$3" --arg start "${4:-$then_}" \
    '{pid: $pid, sessionId: ("s-" + ($pid | tostring)), procStart: $start, name: $name, promptedAt: 1}' \
    >"$H/$1/sessions/$2.json"
}
proc 1 0 '??' /sbin/launchd
proc 90 1 '??' /run/current-system/sw/bin/tmux
# Two sessions at once, the same name in two config folders.
proc 99 90 ttys001 -zsh;  proc 100 99 ttys001 claude;  proc 110 100 '??' /bin/zsh; proc 111 110 '??' sudo
proc 199 90 ttys002 -zsh; proc 200 199 ttys002 claude; proc 210 200 '??' /bin/zsh; proc 211 210 '??' /usr/bin/sudo
session .claude 100 work "$then_    "
session .claude-personal 200 work
# A background session: its own terminal is no pane, though a claude further up
# sits in one.
proc 297 90 ttys003 claude; proc 298 297 '??' claude; proc 299 298 '??' 'claude bg-pty-host'
proc 300 299 ttys009 'claude bg-spare'; proc 310 300 '??' /bin/zsh; proc 311 310 '??' sudo
session .claude 297 'the one in the pane'
session .claude 300 'in the background'
# Plain Terminal, and tmux, with no agent at all.
proc 409 1 ttys004 login; proc 410 409 ttys004 -zsh; proc 411 410 ttys004 sudo
proc 510 90 ttys005 -zsh; proc 511 510 ttys005 sudo
proc 610 1 '??' /opt/x/codex; proc 611 610 '??' /bin/zsh; proc 612 611 '??' sudo
proc 620 100 '??' 'agy --print'; proc 621 620 '??' sudo
# A session file a dead process left, its pid taken since.
proc 700 90 ttys001 claude; proc 710 700 '??' /bin/zsh; proc 711 710 '??' sudo
session .claude 700 'somebody else' "Sun Jan  1 00:00:00 2023"
# A pid that is no longer the sudo that asked.
proc 800 100 '??' sudo "$ahead"; proc 801 100 '??' vim
# A name nobody should read raw, and one too long to show.
proc 900 90 ttys002 claude; proc 910 900 '??' sudo
proc 920 90 ttys002 claude; proc 930 920 '??' sudo
session .claude 900 $'bad\tname\x1b[2J\xe2\x80\xae"q"\\'
session .claude 920 "$(printf '%10000s' '' | tr ' ' n)"
asking() {  # asking <hex digit> <sudo's pid>
  local id
  id="$(printf '%32s' '' | tr ' ' "$1")"
  printf '{"v":1,"id":"%s","nonce":"00","created":%s,"expires":%s,"host":"testhost","user":"tester","uid":%s,"pid":%s,"service":"sudo","tty":"","cwd":"/tmp","argv":["sudo","true"],"env":{},"pane":"","parent":"zsh"}\n' \
    "$id" "$now" "$((now + 600))" "$ME" "$2" >"$R/requests/$id.req"
  chmod 400 "$R/requests/$id.req"
}
# about <hex digit>: that line's facts, in one line.
about() {
  grep "\"about\":\"$(printf '%32s' '' | tr ' ' "$1")\"" "$T/watch.out" | jq -r '[.tool, .session, .pane, .title] | join("|")'
}
asking 1 111; asking 2 211; asking 3 311; asking 4 411; asking 5 511; asking 6 612
asking 7 621; asking 8 711; asking 9 800; asking a 801; asking b 910; asking c 930; asking d 99999
mkfifo "$T/in"
"${PA_RUN[@]:0:${#PA_RUN[@]}-2}" PS_BIN="$T/ps.about" TMUX_BIN="$T/tmux.about" /bin/bash "$PA" approvals watch --json \
  <"$T/in" >"$T/watch.out" 2>"$T/watch.err" &
WATCH=$!
exec 7>"$T/in"
waitfor '[ "$(grep -c "\"about\"" "$T/watch.out")" -ge 13 ]'
is "one line for each request" "$(grep -c '"about"' "$T/watch.out")" "13"
is "its keys, and no other" "$(grep '"about"' "$T/watch.out" | head -n 1 | jq -r 'keys_unsorted | join(",")')" \
  "about,tool,session,pane,title,why"
is "  after every request it has" "$(awk '/"request"/ { r = NR } /"about"/ && !a { a = NR } END { print (r < a) }' "$T/watch.out")" "1"
is "a session in a pane" "$(about 1)" "Claude Code|work|main:1.0|first title"
is "another of the same name, told apart by its pane" "$(about 2)" "Claude Code|work|main:2.0|second title"
is "a background session: its name, and no pane of another's" "$(about 3)" "Claude Code|in the background||"
is "plain Terminal" "$(about 4)" "|||"
is "tmux without an agent" "$(about 5)" "||main:3.0|a plain shell"
is "codex" "$(about 6)" "Codex|||"
is "agy run by claude: the nearest is named, in the pane it shows in" "$(about 7)" "agy||main:1.0|first title"
is "a session file left by a dead process names nobody" "$(about 8)" "Claude Code||main:1.0|first title"
is "a pid that started after the request: nothing" "$(about 9)" "|||"
is "a pid that is not sudo: nothing" "$(about a)" "|||"
is "a pid that is gone: nothing" "$(about d)" "|||"
line="$(grep "\"about\":\"$(printf '%32s' '' | tr ' ' b)\"" "$T/watch.out")"
is "a hostile name comes back whole" "$(printf '%s' "$line" | jq -r .session)" $'bad\tname\x1b[2J\xe2\x80\xae"q"\\'
is "  and nothing of it is raw" "$(printf '%s' "$line" | LC_ALL=C tr -dc '\000-\037\177' | wc -c | tr -d ' ')$(case "$line" in *$'\xe2\x80\xae'*) echo raw ;; esac)" "0"
is "a long name is cut at 128 bytes" \
  "$(grep "\"about\":\"$(printf '%32s' '' | tr ' ' c)\"" "$T/watch.out" | jq -r '.session | utf8bytelength')" "128"
lacks "no prompt field is read out" "$(cat "$T/watch.out")" "promptedAt"
: >"$T/tmux.hangs"
asking e 111
waitfor 'grep -q "\"id\":\"eeee" "$T/watch.out"'
is "tmux hangs: the request is not held up by it" "$? $(grep -c '"about":"eeee' "$T/watch.out")" "0 0"
waitfor 'grep -q "\"about\":\"eeee" "$T/watch.out"'
is "  and the line follows without the pane" "$(about e)" "Claude Code|work||"
rm -f "$T/tmux.hangs"
exec 7>&-
waitfor '! kill -0 $WATCH 2>/dev/null'

echo "================ what the sudo is for"
HOOK="$W/scripts/claude-sudo-why.pl"
WHYS="$H/.cache/fleet/sudo-why"
# hook <event> <session> <call> <command> [description]: the hook as Claude
# Code runs it; HOUT is what it printed and HRC its status.
hook() {
  HOUT="$(jq -cn --arg e "$1" --arg s "$2" --arg u "$3" --arg c "$4" --arg d "${5:-}" \
    '{hook_event_name: $e, session_id: $s, tool_use_id: $u, tool_name: "Bash", tool_input: {command: $c, description: $d}}' \
    | env -i HOME="$H" /usr/bin/perl "$HOOK" 2>&1)"; HRC=$?
}
# sum <arguments after sudo>...: as the hook and the watch hash them.
sum() { local a="$1"; shift; { printf '%s' "$a"; for a in "$@"; do printf '\0%s' "$a"; done; } | /usr/bin/shasum -a 256 | awk '{ print $1 }'; }
# parsed <command>: the hashes written for it, or nothing.
parsed() {
  rm -rf "$WHYS"; hook PreToolUse s x "$1" d
  [ ! -f "$WHYS/x" ] || jq -r '.argv | join(" ")' "$WHYS/x"
}
rm -rf "$H/.cache"
hook PreToolUse s-100 one 'make build' 'Build it'
is "a command with no sudo: nothing written, nothing said" "$HRC [$HOUT] $([ -e "$WHYS" ] && echo there)" "0 [] "
hook PreToolUse s-100 one 'cd /tmp && sudo true --the-flag' 'Restart the thing'
is "one with sudo: kept, quietly" "$HRC [$HOUT] $(jq -r '"\(.session) \(.why)"' "$WHYS/one")" "0 [] s-100 Restart the thing"
is "  in a folder of the user's alone" "$(/usr/bin/stat -f '%Lp' "$WHYS") $(/usr/bin/stat -f '%Lp' "$WHYS/one")" "700 600"
lacks "  and never the command" "$(cat "$WHYS/one")" "the-flag"
is "  its keys" "$(jq -r 'keys | join(",")' "$WHYS/one")" "argv,at,session,why"
hook PostToolUse s-100 one 'cd /tmp && sudo true --the-flag'
is "removed after the call" "$([ -e "$WHYS/one" ] && echo there)" ""
hook PreToolUse s-100 two 'sudo true' d; hook PostToolUseFailure s-100 two 'sudo true'
is "  also after one that failed" "$([ -e "$WHYS/two" ] && echo there)" ""
hook PreToolUse s-100 old 'sudo true' d; touch -t 200001010000 "$WHYS/old"
hook PreToolUse s-100 new 'sudo true' d
is "an old one is swept" "$(ls "$WHYS" | tr '\n' ' ')" "new "
for bad in 'not json sudo' '{"tool_name":"Bash","tool_use_id":"../../x","hook_event_name":"PreToolUse","session_id":"s","tool_input":{"command":"sudo true","description":"d"}}'; do
  HOUT="$(printf '%s' "$bad" | env -i HOME="$H" /usr/bin/perl "$HOOK" 2>&1)"; HRC=$?
  is "input it cannot use: quiet, and never a failed call" "$HRC [$HOUT]" "0 []"
done
is "  and nothing outside its folder" "$([ -e "$H/.cache/x" ] || [ -e "$H/x" ] && echo there)" ""

is "words as they stand" "$(parsed 'sudo launchctl list')" "$(sum launchctl list)"
is "quotes are undone" "$(parsed "sudo sh -c 'echo a; b' \"c d\" e\\ f")" "$(sum sh -c 'echo a; b' 'c d' 'e f')"
is "two sudos in one command" "$(parsed 'sudo true && sudo /bin/ls -l')" "$(sum true) $(sum /bin/ls -l)"
is "redirections are not arguments" "$(parsed 'sudo ls -l 2>/dev/null >out </dev/null | tee log')" "$(sum ls -l)"
is "assignments, keywords and a full path" "$(parsed $'if A=1 /usr/bin/sudo x; then\n  sudo y # z\nfi')" "$(sum x) $(sum y)"
is "a continued line" "$(parsed $'sudo one \\\n  two')" "$(sum one two)"
is "a variable: no guess" "$(parsed 'sudo rm "$TARGET"')" ""
is "  nor a glob" "$(parsed 'sudo rm /tmp/*')" ""
is "  nor a tilde" "$(parsed 'sudo rm ~/x')" ""
is "  nor a substitution anywhere" "$(parsed 'sudo rm x; echo $(date)')" ""
is "  nor a here-document" "$(parsed $'cat <<E\nsudo rm x\nE')" ""
is "  nor an open quote" "$(parsed "sudo echo 'a")" ""
is "the sudo of one that is literal still counts" "$(parsed 'sudo rm "$A"; sudo true')" "$(sum true)"
is "sudo inside a quoted word is not a command" "$(parsed 'echo "a; sudo rm x"')" ""
is "  nor as another command's argument" "$(parsed 'echo sudo rm x')" ""

# The watch matches by session and by the sudo's own arguments.
proc 112 110 '??' /bin/bash; proc 113 112 '??' sudo
rm -rf "$R"/requests/* "$T/in" "$T/watch.out" "$WHYS"
hook PreToolUse s-100 c1 'sudo true' 'first session: true'
hook PreToolUse s-200 c2 'sudo true' 'second session: true'
hook PreToolUse s-100 c3 'sudo one; sudo two' 'both of these'
hook PreToolUse s-100 c4 'sudo twice' 'one of two'
hook PreToolUse s-100 c5 'sudo twice' 'the other'
hook PreToolUse s-100 c6 'sudo long' "$(printf 'a\tb\x1b[2J\xe2\x80\xae%10000s' '' | tr ' ' w)"
hook PreToolUse s-100 c7 'sudo stale' 'long ago'
jq -c '.at -= 7200' "$WHYS/c7" >"$T/c7" && cat "$T/c7" >"$WHYS/c7"
wants() {  # wants <hex digit> <sudo's pid> <argv json> [truncated]
  local id
  id="$(printf '%32s' '' | tr ' ' "$1")"
  printf '{"v":1,"id":"%s","nonce":"00","created":%s,"expires":%s,"host":"testhost","user":"tester","uid":%s,"pid":%s,"service":"sudo","tty":"","cwd":"/tmp","argv":%s,"env":{},%s"pane":"","parent":"zsh"}\n' \
    "$id" "$now" "$((now + 600))" "$ME" "$2" "$3" "${4:-}" >"$R/requests/$id.req"
  chmod 400 "$R/requests/$id.req"
}
# started <epoch>: as ps writes a start.
started() { TZ=UTC0 LC_ALL=C date -r "$1" '+%a %b %e %H:%M:%S %Y'; }
# The shells here were all running before the next call of their session came,
# and started after the call that made them.
for f in "$WHYS"/c*; do jq -c 'del(.retired)' "$f" >"$T/c" && cat "$T/c" >"$f"; done
grep -vE '^ *(110|111|112|113|210|211) ' "$T/table" >"$T/table.new"; cat "$T/table.new" >"$T/table"
late="$(started "$(date +%s)")"
proc 110 100 '??' /bin/zsh "$late"; proc 111 110 '??' sudo "$late"
proc 112 110 '??' /bin/bash "$late"; proc 113 112 '??' sudo "$late"
proc 210 200 '??' /bin/zsh "$late"; proc 211 210 '??' /usr/bin/sudo "$late"
now="$(date +%s)"
why() { grep "\"about\":\"$(printf '%32s' '' | tr ' ' "$1")\"" "$T/watch.out" | jq -r .why; }
wants 1 111 '["sudo","true"]'; wants 2 211 '["sudo","true"]'
wants 3 111 '["sudo","one"]'; wants 4 111 '["/usr/bin/sudo","two"]'
wants 5 111 '["sudo","twice"]'; wants 6 111 '["sudo","long"]'
wants 7 111 '["sudo","stale"]'; wants 8 111 '["sudo","other"]'
wants 9 113 '["sudo","true"]'; wants a 111 '["sudo","true"]' '"truncated":true,'
wants b 411 '["sudo","true"]'
mkfifo "$T/in"
"${PA_RUN[@]:0:${#PA_RUN[@]}-2}" PS_BIN="$T/ps.about" TMUX_BIN="$T/tmux.about" /bin/bash "$PA" approvals watch --json \
  <"$T/in" >"$T/watch.out" 2>"$T/watch.err" &
WATCH=$!
exec 7>"$T/in"
waitfor '[ "$(grep -c "\"about\"" "$T/watch.out")" -ge 11 ]'
is "the reason given for this command" "$(why 1)" "first session: true"
is "  each session its own" "$(why 2)" "second session: true"
is "  either of two sudos in one command" "$(why 3) / $(why 4)" "both of these / both of these"
is "two calls that could have made it: none" "$(why 5)" ""
is "a stale one: none" "$(why 7)" ""
is "no call with these arguments: none" "$(why 8)" ""
is "a sudo from a script below the session's shell: none" "$(why 9)" ""
is "a request that was cut: none" "$(why a)" ""
is "no agent: none" "$(why b)" ""
line="$(grep "\"about\":\"$(printf '%32s' '' | tr ' ' 6)\"" "$T/watch.out")"
is "a hostile description is cut at 200 bytes" "$(printf '%s' "$line" | jq -r '.why | utf8bytelength')" "200"
is "  and nothing of it is raw" "$(printf '%s' "$line" | LC_ALL=C tr -dc '\000-\037\177' | wc -c | tr -d ' ')$(case "$line" in *$'\xe2\x80\xae'*) echo raw ;; esac)" "0"
exec 7>&-
waitfor "! kill -0 $WATCH 2>/dev/null"

echo "================ a call that never said it ended"
rm -rf "$R"/requests/* "$T/in" "$T/watch.out" "$WHYS"
for s in 1100 1200 1300 1400 1500; do
  proc "$s" 90 ttys006 claude; session .claude "$s" "case $s"
  hook PreToolUse "s-$s" "left$s" 'sudo ls /x' 'List the folder'
done
pane ttys006 main 6 0 'one\\two'
# 1400's shell was already running when the next call of its session came.
jq -c '.at -= 10' "$WHYS/left1400" >"$T/c" && cat "$T/c" >"$WHYS/left1400"
ran="$(started "$(($(date +%s) - 5))")"
hook PreToolUse s-1100 n1100 'sudo ls "$D"' 'Delete the folder'
hook PreToolUse s-1200 n1200 './clean.sh' 'Delete the folder'
hook PreToolUse s-1300 n1300 'sudo ls /x' 'List it again'
hook PreToolUse s-1400 n1400 'sudo ls /x' 'Another call'
hook PreToolUse s-1500 n1500 'env sudo ls /x' 'Delete the folder'
late="$(started "$(date +%s)")"
for s in 1100 1200 1300 1500; do proc "$((s + 10))" "$s" '??' /bin/zsh "$late"; proc "$((s + 11))" "$((s + 10))" '??' sudo "$late"; done
proc 1410 1400 '??' /bin/zsh "$ran"; proc 1411 1410 '??' sudo "$ran"
now="$(date +%s)"
wants 1 1111 '["sudo","ls","/x"]'; wants 2 1211 '["sudo","ls","/x"]'; wants 3 1311 '["sudo","ls","/x"]'
wants 4 1411 '["sudo","ls","/x"]'; wants 5 1511 '["sudo","ls","/x"]'
mkfifo "$T/in"
"${PA_RUN[@]:0:${#PA_RUN[@]}-2}" PS_BIN="$T/ps.about" TMUX_BIN="$T/tmux.about" /bin/bash "$PA" approvals watch --json \
  <"$T/in" >"$T/watch.out" 2>"$T/watch.err" &
WATCH=$!
exec 7>"$T/in"
waitfor '[ "$(grep -c "\"about\"" "$T/watch.out")" -ge 5 ]'
is "the next call's sudo cannot be read: no reason, not the old one" "$(why 1)" ""
is "the next call has no sudo in it (a script): no reason" "$(why 2)" ""
is "the next call is the same command: its reason, not the old one" "$(why 3)" "List it again"
is "a shell already running keeps its own reason" "$(why 4)" "List the folder"
is "sudo run through another command: no reason" "$(why 5)" ""
is "tmux's doubled backslashes are halved" \
  "$(grep '"about":"1111' "$T/watch.out" | jq -r .title)" 'one\two'
exec 7>&-
waitfor "! kill -0 $WATCH 2>/dev/null"
unsure() { parsed "$1" >/dev/null; jq -r '.unsure // false' "$WHYS/x"; }
is "a literal sudo is sure" "$(unsure 'cat /etc/sudoers.d/a && sudo ls')" "false"
is "  a variable beside it is not" "$(unsure 'sudo rm "$A"; sudo true')" "true"
is "  nor xargs" "$(unsure 'xargs sudo rm; sudo true')" "true"
is "  nor a here-document" "$(unsure $'cat <<E\nsudo rm x\nE')" "true"
rm -rf "$WHYS"
perl -CO -e 'print q({"hook_event_name":"PreToolUse","session_id":"s","tool_use_id":"big","tool_name":"Bash","tool_input":{"description":"), "\x{e9}\\ud83d\\ude00\\n\\\"" x 100000, q(","command":"sudo true"}})' \
  | env -i HOME="$H" /usr/bin/perl "$HOOK"
is "a description of a megabyte is cut before it is decoded" \
  "$(jq -r '"\(.why | utf8bytelength <= 200) \(.argv | length)"' "$WHYS/big")" "true 1"

echo "================ respond"
rm -f "$R"/requests/*
req a "$later" '["sudo","true"]'
req b 1000 '["sudo","old"]'
A="$(printf '%32s' '' | tr ' ' a)"; B="$(printf '%32s' '' | tr ' ' b)"
key="SHA256:$(printf '%43s' '' | tr ' ' k)"; sig="$(printf '%96s' '' | tr ' ' s)"
good="{\"v\":1,\"id\":\"$A\",\"decision\":\"approve\",\"key\":\"$key\",\"sig\":\"$sig\"}"
say() { OUT="$(printf '%s\n' "$1" | pa approvals respond 2>&1)"; RC=$?; }
say "$good"
is "accepted" "$RC" "0"
is "  written as one canonical line" "$(cat "$R/responses/$A.rsp")" "$good"
is "  nothing else left" "$(ls -A "$R/responses")" "$A.rsp"
rm "$R/responses/$A.rsp"
say "{ \"sig\": \"$(printf '%48s' '' | tr ' ' s)\\/$(printf '%47s' '' | tr ' ' s)\", \"decision\":\"approve\", \"v\":1, \"key\":\"$key\", \"id\":\"$A\" }"
is "any order, and Swift's \\/" "$RC $(jq -r '.sig | contains("/")' "$R/responses/$A.rsp")" "0 true"
rm "$R/responses/$A.rsp"
say "{\"v\":1,\"id\":\"$A\",\"decision\":\"deny\",\"key\":\"$key\"}"
is "a deny carries no key or signature on" "$RC $(cat "$R/responses/$A.rsp")" "0 {\"v\":1,\"id\":\"$A\",\"decision\":\"deny\"}"
rm "$R/responses/$A.rsp"
no() {  # no <name> <line>
  say "$2"
  is "refused: $1" "$RC $(ls -A "$R/responses" | wc -l | tr -d ' ')" "1 0"
}
no "not JSON" "approve"
no "two objects" "$good$good"
no "an array" "[$good]"
no "an extra field" "${good%\}},\"x\":1}"
no "another version" "${good/\"v\":1/\"v\":2}"
no "no signature" "{\"v\":1,\"id\":\"$A\",\"decision\":\"approve\",\"key\":\"$key\"}"
no "a signature that is not base64" "${good/$sig/not base64!}"
no "a path for an id" "${good/$A/..\/..\/x}"
no "no such request" "${good/$A/$(printf '%32s' '' | tr ' ' d)}"
no "an expired request" "${good/$A/$B}"
no "too long" "$good$(printf '%5000s' '')"
no "nothing" ""
mv "$R/requests/$A.req" "$T/real.req"; ln -s "$T/real.req" "$R/requests/$A.req"
no "a request that is a link" "$good"
rm "$R/requests/$A.req"; mv "$T/real.req" "$R/requests/$A.req"

echo "================ list"
rm -f "$R"/requests/*
run approvals list; is "nothing waiting" "$RC $OUT" "0 No request is waiting."
req c "$later" '["sudo","echo","\u001b[2Jhidden\u202etxt"]'
req b 1000 '["sudo","old"]'
run approvals list
has "the command and its pane" "$OUT" "sudo echo ?[2Jhidden?txt"
has "  id and pane" "$OUT" "pane %3"
rm -f "$R"/requests/*
req d "$later" '["sudo","visudo"],"env":{"EDITOR":"/tmp/e\u3164\udb40\udc41d","PATH":"/tmp/x"}'
run approvals list
has "the environment that travels with it" "$OUT" $'\n  EDITOR=/tmp/e??d\n  PATH=/tmp/x'
rm -f "$R"/requests/*
req c "$later" '["sudo","echo","\u001b[2Jhidden\u202etxt"]'
req b 1000 '["sudo","old"]'
run approvals list
lacks "  no expired one" "$OUT" "sudo old"
lacks "  no escape reaches the terminal" "$OUT" $'\x1b'

rm -f "$R"/requests/*
printf 'not json\n' >"$R/requests/$(printf '%32s' '' | tr ' ' e).req"
run approvals list
has "a request that cannot be read is not 'nothing waiting'" "$OUT" "cannot be read"
lacks "  " "$OUT" "No request is waiting"
rm -f "$R"/requests/*

echo "================ log"
for i in $(seq 1 60); do printf 'x sudo[1]: fleet-approve: id=%s result=approved\n' "$i"; done >"$T/log.out"
printf 'Filtering the log data using "eventMessage BEGINSWITH fleet-approve:"\n' >>"$T/log.out"
run approvals log
is "the last 50" "$RC $(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "0 50"
has "  the newest" "$OUT" "id=60 "
has "  asked of sudo alone" "$(cat "$T/log.args")" 'processImagePath == "/usr/bin/sudo"'
: >"$T/log.out"; run approvals log; has "none" "$OUT" "No approval or refusal"
touch "$T/log.fails"; run approvals log
is "a log that cannot be read is an error" "$RC" "1"; has "  said plainly" "$OUT" "cannot be read"

echo "================ status and pending"
run status; lacks "an approver enrolled: named" "$OUT" "no approver"; has "  in its line" "$OUT" "approved by: phone"
mv "$R/approvers/phone.pub" "$T/held.pub"
run status; has "none enrolled: said" "$OUT" "no approver is enrolled"
run doctor; has "  with the command" "$OUT" "approver add NAME --clipboard"
paths; run status; lacks "the feature off: no line" "$OUT" "approv"; paths on
# A file, not <(...): bash 3.2 can find a pipe empty when it sources it (CI, 2026-12-29).
sed -n '/^phone_approval_pending()/,/^}/p' "$W/scripts/pending-setup.sh" >"$T/pending.sh"
pend() {
  env -i HOME="$H" PATH="$PATH" TMPDIR="$T/tmp" SC_PATHS_ENV="$T/paths.env" PENDING_APPROVE_ROOT="$R" \
    /bin/bash -c '. "$0"; item() { printf "%s | %s\n" "$1" "$2"; }; . "$SC_PATHS_ENV"; phone_approval_pending' \
    "$T/pending.sh"
}
has "pending: none enrolled" "$(pend 2>&1)" "approver add"
mv "$T/held.pub" "$R/approvers/phone.pub"
is "pending: enrolled, nothing" "$(pend 2>&1)" ""
mv "$R/approvers/phone.pub" "$T/held.pub"; paths
is "pending: feature off, nothing" "$(pend 2>&1)" ""
paths on; mv "$T/held.pub" "$R/approvers/phone.pub"

echo "================ the whole round"
mkdir "$T/as"
if "$CC" -O1 "$W/test/phone-approval/harness.m" -o "$T/as/sudo" -framework Security -framework CoreFoundation -lpam 2>"$T/cc.err"; then
  rm -f "$R"/requests/* "$T/in" "$T/watch.out"
  mkfifo "$T/in"
  pa approvals watch <"$T/in" >"$T/watch.out" 2>"$T/watch.err" &
  exec 7>"$T/in"
  waitfor '[ -s "$T/watch.out" ]'
  "$T/as/sudo" ask "$R" 15 >"$T/ask.out" 2>"$T/ask.log" 7>&- &
  ASK=$!
  waitfor 'grep -q "\"request\"" "$T/watch.out"'
  got="$(grep '"request"' "$T/watch.out")"
  id="$(printf '%s' "$got" | jq -r .id)"
  # As the app: hash the bytes it was shown, never a hash the Mac sends.
  printf '%s' "$got" | jq -r .request | /usr/bin/base64 -d >"$T/app.req"
  hash="$(/usr/bin/openssl dgst -sha256 <"$T/app.req" | awk '{print $NF}')"
  printf 'fleet-approve-v1\n%s\n%s\napprove\n' "$id" "$hash" >"$T/msg"
  s="$(/usr/bin/openssl dgst -sha256 -sign "$T/phone" "$T/msg" | /usr/bin/base64)"
  say "{\"v\":1,\"id\":\"$id\",\"decision\":\"approve\",\"key\":\"$FP\",\"sig\":\"$s\"}"
  is "respond takes it" "$RC" "0"
  wait "$ASK"; is "the module approves it" "$? $(sed 's/ ms=.*//' "$T/ask.out")" "0 result=approved"
  is "  and nothing is left" "$(find "$R/requests" "$R/responses" -type f | wc -l | tr -d ' ')" "0"
  waitfor 'grep -q "\"gone\":\"$id\"" "$T/watch.out"'
  is "  and the watch says that it is gone" "$?" "0"
  # ended <what> <result>: the watch names the request of the sudo at $ASK.
  ended() {
    local n
    wait "$ASK"; is "$1" "$(sed 's/ ms=.*//' "$T/ask.out" | cut -d' ' -f1)" "result=$2"
    n="$(sed -n 's/.* id=\([0-9a-f]\{32\}\) .*/\1/p' "$T/ask.log" | head -n 1)"
    waitfor 'grep -q "\"gone\":\"$n\"" "$T/watch.out"'
    is "  and the watch says so" "${n:+$(grep -c "\"gone\":\"$n\"" "$T/watch.out")}" "1"
  }
  HARNESS_SIGNALS=sudo "$T/as/sudo" ask "$R" 15 >"$T/ask.out" 2>"$T/ask.log" 7>&- &
  ASK=$!
  waitfor '[ "$(grep -c "\"request\"" "$T/watch.out")" -ge 2 ]'
  kill -INT "$ASK"
  ended "Ctrl+C at the Mac" interrupted
  "$T/as/sudo" ask "$R" 2 >"$T/ask.out" 2>"$T/ask.log" 7>&- &
  ASK=$!
  ended "nobody answers in time" expired
  "$T/as/sudo" ask "$R" 15 >"$T/ask.out" 2>"$T/ask.log" 7>&- &
  ASK=$!
  waitfor '[ -n "$(ls "$R/requests")" ]'
  exec 7>&-
  wait "$ASK"; is "the phone goes while sudo waits" "$(sed 's/ ms=.*//' "$T/ask.out")" "result=listener-gone"
  # who.sh runs as "claude" with a session file written from the real ps, in a
  # pane of a tmux server of this test's own, and starts the module under it.
  if command -v tmux >/dev/null 2>&1; then
    rm -rf "$R"/requests/* "$T/in" "$T/watch.out" "$H"/.claude*
    mkdir -p "$H/.claude/sessions"
    cat >"$T/who.sh" <<EOF
start="\$(TZ=UTC0 LC_ALL=C /bin/ps -o lstart= -p \$\$)"
printf '{"pid":%s,"sessionId":"s","name":"a real one","procStart":"%s"}' \$\$ "\$start" >"$H/.claude/sessions/\$\$.json"
"$T/as/sudo" ask "$R" 20 >"$T/ask.out" 2>"$T/ask.log"
EOF
    real="fleet-approve-test-$$"
    printf '#!/bin/sh\nexec tmux -L %s "$@"\n' "$real" >"$T/tmux.real"; chmod +x "$T/tmux.real"
    mkfifo "$T/in"
    "${PA_RUN[@]:0:${#PA_RUN[@]}-2}" PS_BIN=/bin/ps TMUX_BIN="$T/tmux.real" /bin/bash "$PA" approvals watch --json \
      <"$T/in" >"$T/watch.out" 2>"$T/watch.err" &
    exec 7>"$T/in"
    waitfor '[ -s "$T/watch.out" ]'
    "$T/tmux.real" -f /dev/null new-session -d -s s1 "exec -a claude /bin/bash '$T/who.sh'" 7>&-
    "$T/tmux.real" select-pane -t s1 -T 'its title' 7>&-
    waitfor 'grep -q "\"about\"" "$T/watch.out"'
    is "for real: tool, name and pane" "$(grep '"about"' "$T/watch.out" | jq -r '[.tool, .session, .pane] | join("|")')" \
      "Claude Code|a real one|s1:0.0"
    "$T/tmux.real" kill-server 2>/dev/null
    exec 7>&-
  fi
else
  bad "the test binary builds: $(head -c 2000 "$T/cc.err")"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
