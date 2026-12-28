#!/usr/bin/env bash
# `approver add` asks only on a terminal nothing else can type into
# (private_terminal, scripts/phone-access.sh). Real ptys, ps, lsof, tmux and
# screen, in the shape real sudo gives the command: sudo 1.9.17 runs it on a
# second pty of its own (use_pty), which `script` stands in for here. A guard
# that was proven on one pty let everything through on two (2026-12-28).
#
#   bash test/phone-approval/terminal.sh
#
# Scratch HOME and state directory; "root" is a stub `id`. The windows are
# ptys of an `expect` that nothing of this suite is an ancestor of, so the
# result does not depend on what the suite runs under.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# PA_UNDER_TEST names another copy of the script, to show the checks can fail.
PA="${PA_UNDER_TEST:-$W/scripts/phone-access.sh}"
T="$(mktemp -d)"
SOCK="fleet-approve-test.$$"
TMUX_REAL="$(command -v tmux 2>/dev/null || true)"
cleanup() {
  [ -z "$TMUX_REAL" ] || "$TMUX_REAL" -L "$SOCK" kill-server 2>/dev/null
  /usr/bin/screen -S "$SOCK" -X quit >/dev/null 2>&1
  rm -rf "$T"
}
trap cleanup EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tail -c 400))" ;; esac; }
for t in ssh-keygen /usr/bin/expect /usr/bin/script /usr/bin/perl /usr/sbin/lsof; do
  command -v "$t" >/dev/null 2>&1 || { printf 'SKIP  %s is not available here\n0 passed, 0 failed\n' "$t"; exit 77; }
done

H="$T/home"; R="$T/state"
mkdir -p "$H" "$T/tmp" "$R/approvers"
printf "SC_HOST='testhost'\n" >"$T/paths.env"
ssh-keygen -q -t ecdsa -b 256 -N '' -f "$T/phone"
FP="$(ssh-keygen -l -E sha256 -f "$T/phone.pub" | awk '{print $2}')"
TAIL="${FP: -12}"
printf '#!/bin/sh\necho 0\n' >"$T/id"
printf '#!/bin/sh\ncat "%s"\n' "$T/phone.pub" >"$T/pbpaste"
chmod +x "$T/id" "$T/pbpaste"
# fault <tool> <real>: a stand-in that passes through, but on the call $T/fault
# names ("<tool> <how> <n>") fails, says nothing or says nonsense.
fault() {
  cat >"$T/$1" <<EOF
#!/bin/sh
n=\$((\$(cat "$T/calls.$1" 2>/dev/null || echo 0) + 1)); echo \$n >"$T/calls.$1"
read -r who how nth <"$T/fault" 2>/dev/null
if [ "\$who \$nth" = "$1 \$n" ]; then
  case \$how in
    fail) "$2" "\$@"; exit 2 ;;
    empty) exit 0 ;;
    junk) "$2" "\$@"; echo 'no such thing'; exit 0 ;;
    ptmx) "$2" -n -w -F pr /dev/ptmx; exit 0 ;;
  esac
fi
exec "$2" "\$@"
EOF
  chmod +x "$T/$1"
}
fault ps /bin/ps; fault lsof /usr/sbin/lsof; fault awk /usr/bin/awk

ENVV=(HOME="$H" PATH="$PATH" TMPDIR="$T/tmp" SC_PATHS_ENV="$T/paths.env"
  PHONE_APPROVE_ROOT="$R" ID_BIN="$T/id" PBPASTE_BIN="$T/pbpaste")
# The real tools, and the stand-ins.
ADD=(/usr/bin/env -i "${ENVV[@]}" /bin/bash "$PA" approver add phone --clipboard)
ADD_F=(/usr/bin/env -i "${ENVV[@]}" PS_BIN="$T/ps" LSOF_BIN="$T/lsof" AWK_BIN="$T/awk"
  /bin/bash "$PA" approver add phone --clipboard)
# `script` as sudo's pty: the command's terminal is not the window's.
SUDO=(/usr/bin/script -q /dev/null)

cat >"$T/win.exp" <<'EOF'
set timeout 150
set typed [lindex $argv 0]
spawn -noecho {*}[lrange $argv 1 end]
expect {
  "shows them: " { send -- "$typed\r"; exp_continue }
  timeout { puts "TIMEOUT"; exit 98 }
  eof {}
}
puts "RC [lindex [wait] 3]"
EOF
# await <file> <pattern>: until the file holds it, two minutes at most.
await() {
  local i
  for ((i = 0; i < 600; i++)); do grep -qE "$2" "$1" 2>/dev/null && return 0; sleep 0.2; done
  return 1
}
# window <command...>: the command in a window of its own, the end of the
# fingerprint typed when asked; OUT, and RC its status.
window() {
  clear_keys
  rm -f "$T"/calls.*
  : >"$T/out"
  /usr/bin/perl -MPOSIX -e '
    my $out = shift;
    exit 0 if fork;
    setsid;
    select(undef, undef, undef, 0.05) while getppid != 1;
    open STDIN, "<", "/dev/null"; open STDOUT, ">", $out; open STDERR, ">&STDOUT";
    exec @ARGV' "$T/out" /usr/bin/expect "$T/win.exp" "$TAIL" "$@"
  await "$T/out" '^RC |TIMEOUT'
  OUT="$(tr -d '\r' <"$T/out")"
  RC="$(printf '%s\n' "$OUT" | sed -n 's/^RC //p' | tail -n 1)"
}
# Nobody enrolled, and no file a run that was cut off staged.
clear_keys() { rm -rf "$R/approvers"; mkdir "$R/approvers"; }
enrolled() { ls -A "$R/approvers" | tr '\n' ' '; }
refused() {  # refused <what> <text it says>
  is "$1: refused" "$RC [$(enrolled)]" "1 []"
  has "  and says why" "$OUT" "$2"
}
# beside: a job of its own process group on the terminal it is run on, then
# the command.
BESIDE=(/bin/sh -c 'set -m; /bin/sleep 90 </dev/tty & "$@"; r=$?; kill $!; exit $r' sh)

echo "================ a clean window"
window /bin/sh -c '/usr/bin/tty; exec /usr/bin/script -q /dev/null /usr/bin/tty'
is "script gives the command a second terminal" \
  "$(printf '%s\n' "$OUT" | grep -o 'ttys[0-9]*' | sort -u | wc -l | tr -d ' ')" "2"
window "${SUDO[@]}" "${ADD[@]}"
is "two terminals and nothing else on them: enrolled" "$RC [$(enrolled)]" "0 [phone.pub ]"
window "${ADD[@]}"
is "one terminal and nothing else on it: enrolled" "$RC [$(enrolled)]" "0 [phone.pub ]"

echo "================ something else on either terminal"
window "${BESIDE[@]}" "${SUDO[@]}" "${ADD[@]}"
refused "a job on the window's terminal" "sleep"
window "${SUDO[@]}" "${BESIDE[@]}" "${ADD[@]}"
refused "a job on the command's terminal" "sleep"

echo "================ tmux and screen, answered by the program that would"
# The multiplexer runs the command on two terminals, as above, and this types
# the end of the fingerprint if it ever asks.
printf '#!/bin/sh\nunset TMUX STY\n/usr/bin/script -q -t 0 "%s" %s\necho "RC $?" >"%s"\n' \
  "$T/typescript" "$(printf '%q ' "${ADD[@]}")" "$T/muxrc" >"$T/in-mux"
# mux <start command> <type command>: OUT, RC.
mux() {
  clear_keys
  rm -f "$T/typescript" "$T/muxrc"
  eval "$1" >/dev/null 2>&1
  await "$T/typescript" 'shows them|nothing was enrolled|^phone-access:'
  ! grep -q 'shows them' "$T/typescript" 2>/dev/null || eval "$2" >/dev/null 2>&1
  await "$T/muxrc" '^RC '
  OUT="$(tr -d '\r' <"$T/typescript" 2>/dev/null)"
  RC="$(sed -n 's/^RC //p' "$T/muxrc" 2>/dev/null)"
}
if [ -n "$TMUX_REAL" ]; then
  mux '"$TMUX_REAL" -L "$SOCK" -f /dev/null new-session -d -s w /bin/sh "$T/in-mux"' \
    '"$TMUX_REAL" -L "$SOCK" send-keys -t w "$TAIL" Enter'
  refused "tmux, TMUX unset" "tmux or screen"
else
  printf '  SKIP  tmux is not available here\n'
fi
mux '/usr/bin/screen -dmS "$SOCK" /bin/sh "$T/in-mux"' \
  '/usr/bin/screen -S "$SOCK" -p 0 -X stuff "$TAIL$(printf "\r")"'
refused "screen, TMUX unset" "tmux or screen"

echo "================ whatever it cannot see is a refusal"
for f in 'ps fail 1' 'ps empty 1' 'ps junk 1' 'ps fail 2' 'ps empty 2' 'ps junk 2' \
  'lsof fail 1' 'lsof empty 1' 'lsof junk 1' 'lsof ptmx 1' \
  'awk fail 1' 'awk empty 1' 'awk junk 1' 'awk fail 2' 'awk empty 2' 'awk junk 2'; do
  printf '%s\n' "$f" >"$T/fault"
  window "${SUDO[@]}" "${ADD_F[@]}"
  refused "$f" "nothing was enrolled"
done
rm -f "$T/fault"
window "${SUDO[@]}" "${ADD_F[@]}"
is "the stand-ins with no fault: enrolled" "$RC [$(enrolled)]" "0 [phone.pub ]"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
