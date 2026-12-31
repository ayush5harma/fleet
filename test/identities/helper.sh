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

echo "================ 3. whose grants the program uses"
# macOS is asked which program it holds responsible for the hosted one: the
# host, under the host's own file, wherever this is started from.
cat >"$T/who.c" <<'EOF'
#include <limits.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>
extern int responsibility_get_responsible_for_pid(pid_t, pid_t *, uint64_t *, size_t *, char *)
    __attribute__((weak_import));
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *, int) __attribute__((weak_import));
int main(void) {
  pid_t rpid = 0; uint64_t unique = 0; char path[PATH_MAX] = ""; size_t len = sizeof path;
  if (responsibility_get_responsible_for_pid == NULL || responsibility_spawnattrs_setdisclaim == NULL) return 77;
  if (responsibility_get_responsible_for_pid(getpid(), &rpid, &unique, &len, path) != 0) return 77;
  printf("%s\n%s\n", rpid == getppid() ? "parent" : rpid == getpid() ? "itself" : "other", path);
  return 0;
}
EOF
responsible() {   # responsible <label> <who's two lines>
  is "$1: the responsible process is the helper, the program's parent" "$(printf '%s\n' "$2" | sed -n 1p)" parent
  if [ "$(printf '%s\n' "$2" | sed -n 2p)" -ef "$H" ]; then ok "$1: macOS records the helper's own file"
  else bad "$1: macOS records [$(printf '%s\n' "$2" | sed -n 2p)]"; fi
}
if ! "$CC" -O2 -Wall -Wextra -Werror "$T/who.c" -o "$T/who" 2>"$T/cc.err"; then
  bad "the program that asks macOS compiles: $(head -3 "$T/cc.err")"
elif ! "$T/who" >/dev/null 2>&1; then
  echo "  SKIP  macOS does not say here who is responsible for a process, or cannot be told"
else
  responsible "started as a child" "$("$H" "$T/who")"
  # The helper takes the place of a process that already is its own
  # responsible process: nothing changes hands, and nothing may be lost.
  if "$CC" -O2 -Wall -Wextra -Werror "$W/helpers/disclaim-exec.c" -o "$T/disclaim-exec" 2>"$T/cc.err"; then
    responsible "started in place of its starter" "$("$T/disclaim-exec" /bin/sh -c 'exec "$0" "$1"' "$H" "$T/who")"
  else
    bad "helpers/disclaim-exec.c compiles: $(head -3 "$T/cc.err")"
  fi
  # Left behind: a helper is killed outright and its program lives on. macOS
  # then reports that program, and what it starts, as its own responsible
  # process under the path of the helper that is gone. A helper that believed
  # that answer did not take over. (A pane of a tmux server whose starter has
  # exited is the same state, with the starter's path.)
  "$H" /bin/sh -c '
    echo "$$" >"$1.tmp" && mv "$1.tmp" "$1"
    n=0; while [ ! -e "$2" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    "$3" >"$4" 2>/dev/null
    "$0" "$3" >"$5" 2>/dev/null
    echo done >"$6"' "$H" "$T/left.pid" "$T/left.go" "$T/who" "$T/left.alone" "$T/left.hosted" "$T/left.done" &
  hp=$!
  if wait_for "$T/left.pid"; then
    kill -KILL "$hp"; wait "$hp" 2>/dev/null
    : >"$T/left.go"
    if ! wait_for "$T/left.done"; then bad "left behind: the program never finished"
    elif [ "$(sed -n 1p "$T/left.alone")" != itself ]; then
      echo "  SKIP  left behind: macOS reports [$(sed -n 1p "$T/left.alone")] here, not the state this case is about"
    else
      responsible "left behind by a helper that was killed" "$(cat "$T/left.hosted")"
    fi
  else
    bad "left behind: the program never started"; kill -KILL "$hp" 2>/dev/null; wait "$hp" 2>/dev/null
  fi
fi

echo "================ 4. signals"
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

echo "================ 5. --detach"
rm -f "$T/pid" "$T/done"
start=$(date +%s)
"$H" --detach /bin/sh -c 'echo "$$ $PPID" > "$1/pid"; sleep 3; echo done > "$1/done"' _ "$T"; rc=$?
took=$(( $(date +%s) - start ))
is "--detach returns 0 at once" "$rc" 0
[ "$took" -le 2 ] && ok "  without waiting for the program ($took s)" || bad "--detach waited $took s"
if wait_for "$T/pid"; then
  read -r child host < "$T/pid"
  is "the host left its starter (its parent is launchd)" "$(/bin/ps -o ppid= -p "$host" | tr -d ' ')" 1
  # Its own session and group: launchd ends what is left of a job's process
  # group when the job exits, and a reload of the agent must not end the tmux
  # server. `ps -o sess=` prints 0 on macOS, so the group is what is compared:
  # a session leader leads a group named after itself.
  hpg="$(/bin/ps -o pgid= -p "$host" | tr -d ' ')"
  is "the host leads a group of its own (setsid)" "$hpg" "$host"
  [ "$hpg" != "$(/bin/ps -o pgid= -p $$ | tr -d ' ')" ] && ok "  which is not its starter's" || bad "the detached host is still in its starter's group ($hpg)"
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

# A file the starter held open (a lock) must not stay open in a server that
# outlives it: seen with lsof on 2026-12-28, the descriptor lasted as long as
# the detached program.
rm -f "$T/fd"
"$H" --detach /bin/sh -c '{ : >&9; } 2>/dev/null && echo open > "$1/fd" || echo closed > "$1/fd"' _ "$T" 9>"$T/lock"
wait_for "$T/fd" || bad "--detach with an open file: the program never started"
is "--detach closes what the starter had open above stderr" "$(cat "$T/fd" 2>/dev/null)" closed
is "without --detach an open file is passed on, as before" \
   "$("$H" /bin/sh -c '{ : >&9; } 2>/dev/null && echo open || echo closed' 9>"$T/lock")" open

echo "================ 6. what is not passed on, and --probe"
# A program of our own prints them: the system's are protected, and the loader
# strips the variables for those before anything could be seen.
cat > "$T/penv.c" <<'EOF'
#include <stdio.h>
#include <string.h>
extern char **environ;
int main(void) {
  for (char **e = environ; *e; e++) if (strncmp(*e, "DYLD_", 5) == 0 || strncmp(*e, "MARK=", 5) == 0) puts(*e);
  return 0;
}
EOF
"$CC" -O1 "$T/penv.c" -o "$T/penv" 2>/dev/null || bad "the test's own program does not compile"
is "no DYLD_ variable reaches the program; the rest of the environment does" \
   "$(DYLD_LIBRARY_PATH="$T" DYLD_FRAMEWORK_PATH="$T" DYLD_FALLBACK_LIBRARY_PATH="$T" MARK=kept "$H" "$T/penv")" "MARK=kept"
"$H" --probe; is "--probe: the app can start a program" "$?" 0
rm -f "$T/ran"
"$H" --probe /bin/sh -c 'echo ran > "$1/ran"' _ "$T"; is "--probe with a program answers 0 where nothing is sealed" "$?" 0
[ ! -e "$T/ran" ] && ok "  and does not run it" || bad "--probe ran the program"

echo "================ 7. a restricted app runs only its sealed list"
# Built the way hosts/common/identity-apps.nix builds the `fleet` app, with a
# scratch folder standing for the store (IDENTITY_STORE exists for this test).
S="$(cd "$T" && pwd -P)/store"
mkdir -p "$S/pkg" "$T/home"
cat > "$S/pkg/job.sh" <<'EOF'
#!/bin/sh
echo "ran $0 [$*] PATH=$PATH HOME=$HOME EVIL=${EVIL:-} BASH_ENV=${BASH_ENV:-} JOB_VAR=${JOB_VAR:-} LANG=${LANG:-}"
exit 3
EOF
cat > "$T/home/job.sh" <<'EOF'
#!/bin/sh
echo "ran from home"
EOF
chmod +x "$S/pkg/job.sh" "$T/home/job.sh"
ln -s "$S/pkg/job.sh" "$T/home/link-to-job"
ln -s "$T/home/job.sh" "$S/pkg/leads-out"
{
  printf 'static const char sealed_list[] =\n'
  printf '  "%s\\t--sweep\\n"\n' "$S/pkg/job.sh"
  printf '  " JOB_VAR=from the list\\n"\n'
  printf '  " PATH=/sealed/bin:/usr/bin:/bin\\n"\n'
  printf '  "%s\\tone\\t\\ttwo words\\n"\n' "$S/pkg/job.sh"
  printf '  "%s\\n"\n' "$T/home/job.sh"
  printf '  "%s\\n";\n' "$S/pkg/leads-out"
} > "$T/sealed.h"
R="$T/Sealed App"
if "$CC" -O2 -Wall -Wextra -Werror -DIDENTITY_SEALED "-DIDENTITY_STORE=\"$S/\"" -include "$T/sealed.h" \
     "$W/helpers/identity-host.c" -o "$R" 2>"$T/cc.err"; then
  ok "the restricted build compiles without a warning"
  out="$(EVIL=1 BASH_ENV="$T/home/job.sh" PATH="$T/home:$PATH" HOME="$T/home" LANG=C "$R" "$S/pkg/job.sh" --sweep 2>&1)"; rc=$?
  is "a listed command runs, and its status comes back" "$rc" 3
  case "$out" in "ran $S/pkg/job.sh [--sweep] "*) ok "  with the arguments it was sealed with" ;; *) bad "the listed command: $out" ;; esac
  case "$out" in *" PATH=/sealed/bin:/usr/bin:/bin "*) ok "  PATH is the sealed one, not the caller's" ;; *) bad "PATH: $out" ;; esac
  case "$out" in *" JOB_VAR=from the list "*) ok "  a variable sealed beside it is set" ;; *) bad "sealed variable: $out" ;; esac
  case "$out" in *" EVIL= BASH_ENV= "*) ok "  the caller's other variables are not passed on" ;; *) bad "caller variables leaked: $out" ;; esac
  case "$out" in *" HOME=$T/home "*) bad "HOME was taken from the caller" ;; *" HOME=/"*) ok "  HOME is the account's, whatever the caller set" ;; *) bad "HOME: $out" ;; esac
  case "$out" in *" LANG=C") ok "  a harmless variable (LANG) is kept" ;; *) bad "LANG: $out" ;; esac
  out="$("$R" "$S/pkg/job.sh" one '' 'two words' 2>&1)"
  case "$out" in "ran $S/pkg/job.sh [one  two words] PATH=/usr/bin:/bin:/usr/sbin:/sbin "*) ok "a second entry, an empty argument included, with launchd's PATH where none is sealed" ;; *) bad "second entry: $out" ;; esac
  refused() {   # refused <what> <command...>
    local what="$1" o rc; shift
    o="$("$R" "$@" 2>&1)"; rc=$?
    if [ "$rc" = 126 ]; then
      case "$o" in *"refused"*"not a command this app was built to run"*) ok "$what: refused with 126 and one line" ;; *) bad "$what: 126, but said: $o" ;; esac
    else bad "$what: status $rc, said: $o"; fi
    case "$o" in *"ran "*) bad "$what: it ran all the same" ;; esac
  }
  refused "the listed file with another argument" "$S/pkg/job.sh" --apply
  refused "the listed file with one argument more" "$S/pkg/job.sh" --sweep extra
  refused "the listed file with no argument" "$S/pkg/job.sh"
  refused "any other program" /bin/sh -c 'echo ran anyway'
  refused "a name looked up on PATH" sh -c 'echo ran anyway'
  refused "a file outside the store, even one somebody put on the list" "$T/home/job.sh"
  refused "a listed store name that leads outside the store" "$S/pkg/leads-out"
  out="$("$R" "$T/home/link-to-job" --sweep 2>&1)"
  case "$out" in "ran $S/pkg/job.sh [--sweep] "*) ok "a link to the listed file runs the store's file, under the store's name" ;; *) bad "link to a listed file: $out" ;; esac
  "$R" --probe; is "--probe by itself: a restricted app can still start a program" "$?" 0
  "$R" --probe "$S/pkg/job.sh" --sweep >/dev/null 2>&1; is "--probe with a listed command: 0, and nothing runs" "$?" 0
  out="$("$R" --probe "$S/pkg/job.sh" --apply 2>&1)"; is "--probe with a command that is not listed: 126" "$?" 126
  out="$("$R" --detach /bin/sh -c 'echo ran' 2>&1)"; is "--detach does not get around the list" "$?" 126
else
  bad "the restricted build compiles without a warning: $(head -3 "$T/cc.err")"
fi

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
