#!/usr/bin/env bash
# helpers/identity-host.c, built with the system compiler in a scratch folder
# and run for real: it stays as the parent of the program it hosts, hands the
# program's status back, passes the signals launchd and a closing terminal
# send, and with --detach leaves its starter and its session.
#
#   bash test/identities/helper.sh
#
# What is NOT here, because no test can hold a privacy grant: that macOS names
# the app for what the hosted program reads. That was measured with tccd's log
# on 2026-12-28 (the header of the helper has the numbers).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got [$2], want [$3]"; fi; }

# /usr/bin/cc on a Mac without the developer tools is a stub that raises their
# install dialog; xcode-select answers without one.
CC=""
if /usr/bin/xcode-select -p >/dev/null 2>&1; then
  for c in /usr/bin/cc /usr/bin/clang; do
    [ -x "$c" ] && "$c" --version >/dev/null 2>&1 && { CC="$c"; break; }
  done
fi
if [ -z "$CC" ]; then echo "SKIP: no working system compiler to build the helper with"; exit 77; fi
H="$T/Host App"
if ! "$CC" -O2 -Wall -Wextra -Werror "$W/helpers/identity-host.c" -o "$H" 2>"$T/cc.err"; then
  bad "the helper compiles without a warning: $(head -3 "$T/cc.err")"
  echo "PASS=$PASS FAIL=$FAIL"; exit 1
fi
ok "the helper compiles without a warning"

wait_for() {   # wait_for <file> [tenths]: until it is there and not empty
  local n=0
  while [ "$n" -lt "${2:-50}" ]; do
    [ -s "$1" ] && return 0
    sleep 0.1; n=$((n + 1))
  done
  return 1
}

echo "================ 1. how it is called"
out="$("$H" 2>&1)"; rc=$?
is "no program: the usage status" "$rc" 64
case "$out" in *"usage: identity-host [--detach] PROGRAM"*) ok "and the usage line" ;; *) bad "usage line: $out" ;; esac
out="$("$H" --detach 2>&1)"; is "--detach with no program is a usage error too" "$?" 64
out="$("$H" "$T/not-there" 2>&1)"; rc=$?
is "a program that is not there: 127" "$rc" 127
case "$out" in *"not-there"*) ok "and it is named" ;; *) bad "the missing program is not named: $out" ;; esac
: > "$T/plain-file"
"$H" "$T/plain-file" 2>/dev/null; is "a file that cannot be run: 126" "$?" 126

echo "================ 2. the program runs as its child, unchanged"
"$H" /bin/sh -c 'exit 7'; is "the program's exit status is the helper's" "$?" 7
"$H" /bin/sh -c 'exit 0'; is "zero too" "$?" 0
"$H" /bin/sh -c 'kill -TERM $$'; is "a program ended by a signal: 128 + the signal" "$?" 143
is "arguments arrive whole, spaces and empty ones included" \
   "$("$H" /bin/sh -c 'printf "[%s]" "$@"' _ 'a b' '' 'c')" "[a b][][c]"
is "the environment is kept" "$(MARK=kept-1 "$H" /usr/bin/printenv MARK)" "kept-1"
is "its own guard variable does not reach the program" "$("$H" /bin/sh -c 'echo "[${FLEET_IDENTITY_HOST_PID:-}]"')" "[]"
is "stdin is kept" "$(printf 'through\n' | "$H" /bin/cat)" "through"
is "a program is found on PATH" "$("$H" sh -c 'echo found')" "found"
is "the working directory is kept" "$(cd "$T" && "$H" /bin/pwd -P)" "$(cd "$T" && /bin/pwd -P)"
# The whole point: the host is still there, as the parent, while the program runs.
out="$("$H" /bin/sh -c 'echo "$PPID"; /bin/ps -o comm= -p "$PPID"')"
case "$(printf '%s\n' "$out" | sed -n 2p)" in
  *"/Host App") ok "the program's parent is the helper, alive while it runs" ;;
  *) bad "the parent is not the helper: $out" ;;
esac
# A launcher records its own pid before it execs the host; the host must keep
# it through its one re-exec (the pid is how the launcher's files are found).
out="$(/bin/sh -c 'echo "$$"; exec "$0" /bin/sh -c "echo \$PPID"' "$H")"
is "exec into the helper keeps the pid" "$(printf '%s\n' "$out" | sed -n 2p)" "$(printf '%s\n' "$out" | sed -n 1p)"

echo "================ 3. signals"
# sig <name>: the program traps it and says so; the signal goes to the HOST.
sig() {
  local name="$1" hp
  rm -f "$T/ready" "$T/got"
  "$H" /bin/sh -c 'trap "echo '"$name"' > \"$1/got\"; exit 0" '"$name"'; echo up > "$1/ready"; while :; do sleep 0.1; done' _ "$T" &
  hp=$!
  if ! wait_for "$T/ready"; then bad "$name: the program never started"; kill -KILL "$hp" 2>/dev/null; return; fi
  kill "-$name" "$hp"
  wait "$hp"; is "SIG$name sent to the helper reaches the program, which ends the helper" "$?" 0
  is "  and the program saw SIG$name" "$(cat "$T/got" 2>/dev/null)" "$name"
}
sig TERM
sig HUP
sig USR1
sig USR2
# Ctrl-C and Ctrl-\ go to the whole foreground group from the terminal: the
# program gets its own copy, and the host must outlive it to report the status.
rm -f "$T/ready"
"$H" /bin/sh -c 'echo up > "$1/ready"; sleep 2; exit 5' _ "$T" &
hp=$!
wait_for "$T/ready" || bad "INT: the program never started"
kill -INT "$hp"; kill -QUIT "$hp"
wait "$hp"; is "SIGINT and SIGQUIT sent to the helper alone do not end it: the program's status comes back" "$?" 5

# A stop is mirrored where a shell does job control over the host (Ctrl-Z in a
# pane): the program stops, the host stops too so that the shell sees its job
# stopped, and continuing the host continues the program.
rm -f "$T/ready" "$T/pid"
"$H" /bin/sh -c 'echo "$$" > "$1/pid"; echo up > "$1/ready"; while :; do sleep 0.1; done' _ "$T" &
hp=$!
if wait_for "$T/ready"; then
  cp="$(cat "$T/pid")"
  stat_of() { /bin/ps -o stat= -p "$1" 2>/dev/null | tr -d ' '; }
  until_stat() {   # until_stat <pid> <T|not-T>: up to 3 s
    local n=0 s
    while [ "$n" -lt 30 ]; do
      s="$(stat_of "$1")"
      case "$2/$s" in T/T*) return 0 ;; not-T/T*) ;; not-T/?*) return 0 ;; esac
      sleep 0.1; n=$((n + 1))
    done
    return 1
  }
  kill -STOP "$cp"
  until_stat "$hp" T && ok "the program stops: the host stops too" || bad "the host did not stop with its program (stat $(stat_of "$hp"))"
  kill -CONT "$hp"
  until_stat "$cp" not-T && ok "the host is continued: it continues the program" || bad "the program stayed stopped (stat $(stat_of "$cp"))"
  kill -TERM "$hp"; wait "$hp" 2>/dev/null
  is "  and both still end on SIGTERM" "$?" 143
else
  bad "stop: the program never started"; kill -KILL "$hp" 2>/dev/null
fi

echo "================ 4. --detach"
rm -f "$T/pid" "$T/done"
start=$(date +%s)
"$H" --detach /bin/sh -c 'echo "$$ $PPID" > "$1/pid"; sleep 3; echo done > "$1/done"' _ "$T"; rc=$?
took=$(( $(date +%s) - start ))
is "--detach returns 0 at once" "$rc" 0
[ "$took" -le 2 ] && ok "  without waiting for the program ($took s)" || bad "--detach waited $took s"
if wait_for "$T/pid"; then
  read -r child host < "$T/pid"
  is "the host left its starter (its parent is launchd)" "$(/bin/ps -o ppid= -p "$host" | tr -d ' ')" 1
  # Its own session: launchd ends what is left of a job's process group when
  # the job exits, and a reload of the agent must not end the tmux server.
  is "the host leads a session of its own" "$(/bin/ps -o sess= -p "$host" 2>/dev/null | tr -d ' ' | sed 's/^0*//')" \
     "$(/bin/ps -o sess= -p "$child" 2>/dev/null | tr -d ' ' | sed 's/^0*//')"
  is "with no terminal" "$(/bin/ps -o tty= -p "$host" | tr -d ' ')" "??"
  case "$(/bin/ps -o comm= -p "$host")" in *"/Host App") ok "and it is still the helper, the program's parent" ;; *) bad "the detached parent is $(/bin/ps -o comm= -p "$host")" ;; esac
  kill -TERM "$host"
  n=0; while kill -0 "$child" 2>/dev/null && [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
  if kill -0 "$child" 2>/dev/null; then bad "SIGTERM to the detached host did not end the program"; kill -KILL "$child" 2>/dev/null
  else ok "SIGTERM to the detached host ends the program"; fi
  [ ! -e "$T/done" ] && ok "  before it finished by itself" || bad "the program ran to its end"
else
  bad "--detach: the program never started"
fi

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
