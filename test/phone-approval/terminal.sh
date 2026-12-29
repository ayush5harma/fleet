#!/usr/bin/env bash
# `approver add` asks only on a terminal nothing else can type into
# (private_terminal, scripts/remote-access.sh). Real ptys, ps, lsof, tmux and
# screen, in the shape real sudo gives the command: sudo 1.9.17 runs it on a
# second pty of its own (use_pty), which `script` stands in for here. A guard
# that was proven on one pty let everything through on two (2026-12-28).
#
#   bash test/phone-approval/terminal.sh
#
# Scratch HOME and state directory; "root" is a stub `id`. The windows are
# ptys of an `expect` that nothing of this suite is an ancestor of, so the
# result does not depend on what the suite runs under. A stand-in codesign says
# that `expect` is Terminal; where a case is about who holds the window, the
# real one is asked.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# PA_UNDER_TEST names another copy of the script, to show the checks can fail.
PA="${PA_UNDER_TEST:-$W/scripts/remote-access.sh}"
T="$(mktemp -d)"
SOCK="fleet-approve-test.$$"
TMUX_REAL="$(command -v tmux 2>/dev/null || true)"
cleanup() {
  if [ -n "$TMUX_REAL" ]; then
    for i in "$SOCK" "$SOCK-login" "$SOCK-copy"; do "$TMUX_REAL" -L "$i" kill-server 2>/dev/null; done
  fi
  [ -z "${ODD:-}" ] || kill "$ODD" 2>/dev/null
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
# Root's files, whoever runs this (scripts.sh holds that check).
printf '#!/bin/sh\necho "0 40555"\n' >"$T/stat"
printf '#!/bin/sh\ncat "%s"\n' "$T/phone.pub" >"$T/pbpaste"
chmod +x "$T/id" "$T/pbpaste" "$T/stat"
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
# The codesign stand-in: `expect` holds the windows here as Terminal does on a
# Mac. $T/app makes it another listed application, one whose file is not
# signed as it should be, or one whose file is not what is running.
cat >"$T/codesign-as" <<EOF
#!/bin/sh
for a in "\$@"; do last="\$a"; done
app="\$(cat "$T/app" 2>/dev/null)"
iterm=/Applications/iTerm.app/Contents/MacOS/iTerm2
case "\$last" in
  +*) [ "\$(/bin/ps -o ucomm= -p "\${last#+}" | tr -d ' ')" = expect ] || exec /usr/bin/codesign "\$@"
      exe=/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal
      [ -z "\$app" ] || exe="\$iterm"
      printf 'Executable=%s\\nCDHash=aaaa\\n' "\$exe" >&2 ;;
  "\$iterm")
      case "\$1" in
        --verify) [ "\$app" != unsigned ] ;;
        *) if [ "\$app" = swapped ]; then echo CDHash=bbbb >&2; else echo CDHash=aaaa >&2; fi ;;
      esac ;;
  *) exec /usr/bin/codesign "\$@" ;;
esac
EOF
chmod +x "$T/codesign-as"
fault ps /bin/ps; fault lsof /usr/sbin/lsof; fault awk /usr/bin/awk; fault codesign "$T/codesign-as"

# LANG as sudo passes it on: awk then reads names as UTF-8.
ENVV=(HOME="$H" PATH="$PATH" TMPDIR="$T/tmp" SC_PATHS_ENV="$T/paths.env" LANG=en_US.UTF-8
  PHONE_APPROVE_ROOT="$R" ID_BIN="$T/id" PBPASTE_BIN="$T/pbpaste" STAT_BIN="$T/stat")
# The real tools throughout; `expect` taken for Terminal; every tool a stand-in.
ADD_REAL=(/usr/bin/env -i "${ENVV[@]}" /bin/bash "$PA" approver add phone --clipboard)
ADD=(/usr/bin/env -i "${ENVV[@]}" CODESIGN_BIN="$T/codesign-as"
  /bin/bash "$PA" approver add phone --clipboard)
ADD_F=(/usr/bin/env -i "${ENVV[@]}" PS_BIN="$T/ps" LSOF_BIN="$T/lsof" AWK_BIN="$T/awk"
  CODESIGN_BIN="$T/codesign" /bin/bash "$PA" approver add phone --clipboard)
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

echo "================ who holds the window"
window "${SUDO[@]}" "${ADD_REAL[@]}"
refused "a program that is no terminal application" "from Terminal"
for app in ok unsigned swapped; do
  echo "$app" >"$T/app"
  window "${SUDO[@]}" "${ADD[@]}"
  case "$app" in
    ok) is "another listed application, signed as it should be: enrolled" "$RC [$(enrolled)]" "0 [phone.pub ]" ;;
    unsigned) refused "a listed path whose file is not signed for it" "from Terminal" ;;
    swapped) refused "a listed path whose file is not what is running" "from Terminal" ;;
  esac
done
rm -f "$T/app"
# A process name that is not UTF-8 is some program's, not a reason to refuse.
/usr/bin/perl -e 'exec { "/bin/sleep" } "\xff\xfe\xc3", 300' >/dev/null 2>&1 &
ODD=$!
window "${SUDO[@]}" "${ADD[@]}"
is "a process name that is not UTF-8 blocks nothing" "$RC [$(enrolled)]" "0 [phone.pub ]"
kill "$ODD"; ODD=""

echo "================ tmux and screen, answered by the program that would"
# The multiplexer runs the command on two terminals, as above, and this types
# the end of the fingerprint if it ever asks.
printf '#!/bin/sh\nunset TMUX STY\n/usr/bin/script -q -t 0 "%s" %s\necho "RC $?" >"%s"\n' \
  "$T/typescript" "$(printf '%q ' "${ADD_REAL[@]}")" "$T/muxrc" >"$T/in-mux"
# mux <start command> <type command>: OUT, RC.
mux() {
  clear_keys
  rm -f "$T/typescript" "$T/muxrc"
  eval "$1" >/dev/null 2>&1
  await "$T/typescript" 'shows them|nothing was enrolled|^remote-access:'
  ! grep -q 'shows them' "$T/typescript" 2>/dev/null || eval "$2" >/dev/null 2>&1
  await "$T/muxrc" '^RC '
  OUT="$(tr -d '\r' <"$T/typescript" 2>/dev/null)"
  RC="$(sed -n 's/^RC //p' "$T/muxrc" 2>/dev/null)"
}
if [ -n "$TMUX_REAL" ]; then
  mux '"$TMUX_REAL" -L "$SOCK" -f /dev/null new-session -d -s w /bin/sh "$T/in-mux"' \
    '"$TMUX_REAL" -L "$SOCK" send-keys -t w "$TAIL" Enter'
  refused "tmux, TMUX unset" "tmux or screen"
  # ps shows argv[0], which the one who starts the server chooses; a copy of
  # tmux carries whatever file name it was given.
  mux '/bin/bash -c '\''exec -a login "$0" "$@"'\'' "$TMUX_REAL" -L "$SOCK-login" -f /dev/null new-session -d -s w /bin/sh "$T/in-mux"' \
    '"$TMUX_REAL" -L "$SOCK-login" send-keys -t w "$TAIL" Enter'
  refused "tmux started under the name login" "from Terminal"
  cp -L "$TMUX_REAL" "$T/Terminal"
  mux '"$T/Terminal" -L "$SOCK-copy" -f /dev/null new-session -d -s w /bin/sh "$T/in-mux"' \
    '"$T/Terminal" -L "$SOCK-copy" send-keys -t w "$TAIL" Enter'
  refused "a copy of tmux named Terminal" "from Terminal"
else
  printf '  SKIP  tmux is not available here\n'
fi
mux '/usr/bin/screen -dmS "$SOCK" /bin/sh "$T/in-mux"' \
  '/usr/bin/screen -S "$SOCK" -p 0 -X stuff "$TAIL$(printf "\r")"'
refused "screen, TMUX unset" "tmux or screen"

echo "================ the listed applications' requirements"
reqs="$(sed -n "/^TERMINAL_APPS='/,/'\$/p" "$PA" | sed -e "s/^TERMINAL_APPS='//" -e "s/'\$//")"
is "there is a list, Terminal first" "$(printf '%s\n' "$reqs" | head -n 1 | cut -d'|' -f1)" \
  "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"
while IFS='|' read -r app wanted; do
  if [ -z "$wanted" ]; then
    case "$app" in /System/*) ok "$app needs none: the system volume cannot be written" ;; *) bad "$app has no requirement" ;; esac
  else
    /usr/bin/csreq "-r=$wanted" -t >/dev/null 2>&1
    is "$app: the requirement reads" "$?" "0"
  fi
done <<<"$reqs"

echo "================ whatever it cannot see is a refusal"
for f in 'ps fail 1' 'ps empty 1' 'ps junk 1' 'ps fail 2' 'ps empty 2' 'ps junk 2' \
  'lsof fail 1' 'lsof empty 1' 'lsof junk 1' 'lsof ptmx 1' \
  'awk fail 1' 'awk empty 1' 'awk junk 1' 'awk fail 2' 'awk empty 2' 'awk junk 2' \
  'codesign fail 1' 'codesign empty 1'; do
  printf '%s\n' "$f" >"$T/fault"
  window "${SUDO[@]}" "${ADD_F[@]}"
  refused "$f" "nothing was enrolled"
done
rm -f "$T/fault"
window "${SUDO[@]}" "${ADD_F[@]}"
is "the stand-ins with no fault: enrolled" "$RC [$(enrolled)]" "0 [phone.pub ]"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
