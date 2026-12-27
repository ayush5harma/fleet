#!/usr/bin/env bash
# Where an identity app is used and where it is not: the tmux server's start
# (the launchd agent's starter, a local terminal, an ssh login), a Claude Code
# session in a pane, and a scheduled job. Each caller must do exactly what it
# did before when the app is absent, and none may touch a tmux server that
# answers.
#
#   bash test/identities/wiring.sh
#
# The apps are scratch folders whose "executable" logs its arguments; tmux,
# launchctl and the privacy database are stubs and a fixture. No real tmux
# socket, launchd, privacy grant or /Applications.
# shellcheck disable=SC2015  # `cond && ok || bad`: ok cannot fail
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got [$2], want [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: [$3] is not in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: [$3] is in: $2" ;; *) ok "$1" ;; esac; }

SRC="$T/src"; ROOT="$T/Applications/Fleet"; STATE="$T/state"; DB="$T/TCC.db"
mkdir -p "$SRC" "$T/bin" "$T/home"
printf 'tmux\torg.example.fleet.tmux\ttmux\nclaude\torg.example.fleet.claude\tClaude Sessions\nfleet\torg.example.fleet.fleet\tFleet\n' > "$SRC/identities.tsv"
printf "SC_LABEL_PREFIX='org.example.fleet'\nSC_IDENTITIES_SRC='%s'\n" "$SRC" > "$T/paths.env"
printf "SC_LABEL_PREFIX='org.example.fleet'\n" > "$T/paths-off.env"

# install <name> [behaviour]: a scratch app whose executable logs how it was
# called. `host` runs the program it is given, as the real one does; `up`
# stands for a hosted tmux server coming up; `dead` starts nothing.
install() {
  local exe="$ROOT/$1.app/Contents/MacOS/$1"
  mkdir -p "$(dirname "$exe")"
  {
    printf '#!/bin/sh\nprintf "app[%s]" >> "%s/calls"; for a in "$@"; do printf " [%%s]" "$a" >> "%s/calls"; done; echo >> "%s/calls"\n' "$1" "$T" "$T" "$T"
    case "${2:-host}" in
      host) printf 'exec "$@"\n' ;;
      up) printf 'echo up > "%s/server"\n' "$T" ;;
      dead) printf 'exit 0\n' ;;
    esac
  } > "$exe"
  chmod +x "$exe"
}
uninstall() { rm -rf "$ROOT"; }
calls() { cat "$T/calls" 2>/dev/null; }

# tmux stub: `ls` answers from $T/server (up, empty, anything else is down);
# `start-server` brings it up. launchctl stub: a kickstart brings it up.
cat > "$T/bin/tmux" <<EOF
#!/bin/sh
echo "tmux \$*" >> "$T/calls"
case "\$1" in
  start-server) echo up > "$T/server"; exit 0 ;;
esac
case "\$(cat "$T/server" 2>/dev/null)" in
  up)    echo "main: 1 windows"; exit 0 ;;
  empty) echo "no sessions"; exit 1 ;;
  *)     echo "no server running on /private/tmp/tmux-502/default"; exit 1 ;;
esac
EOF
cat > "$T/bin/launchctl" <<EOF
#!/bin/sh
echo "launchctl \$*" >> "$T/calls"
echo up > "$T/server"; exit 0
EOF
chmod +x "$T/bin/tmux" "$T/bin/launchctl"

# env_base: every seam on scratch, nothing of this Mac. /bin/bash 3.2 runs the
# scripts, as launchd and a fresh Mac do.
E() {   # E <paths.env> <command...>
  local pe="$1"; shift
  env -i HOME="$T/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" SC_PATHS_ENV="$pe" \
    SC_IDENTITY_APP_ROOT="$ROOT" SC_IDENTITY_TCC_DB="$DB" SC_IDENTITY_STATE_DIR="$STATE" \
    TMUX_BIN="$T/bin/tmux" LAUNCHCTL="$T/bin/launchctl" "$@"
}
state() { printf '%s' "$1" > "$T/server"; : > "$T/calls"; }

echo "================ 1. lib/identity.sh: where an app is"
lib() { E "$T/paths.env" /bin/bash -c '. "$1"; shift; "$@"' _ "$W/scripts/lib/identity.sh" "$@"; }
uninstall
lib sc_identity_exe tmux >/dev/null; is "an identity that is declared and not installed: status 1" "$?" 1
install tmux; install "Claude Sessions"
is "installed: its executable, named after the app" "$(lib sc_identity_exe tmux)" "$ROOT/tmux.app/Contents/MacOS/tmux"
is "a name with a space" "$(lib sc_identity_exe claude)" "$ROOT/Claude Sessions.app/Contents/MacOS/Claude Sessions"
is "the row of a key: bundle id and name" "$(lib sc_identity_row claude)" "org.example.fleet.claude	Claude Sessions"
lib sc_identity_exe nosuch >/dev/null; is "a key nobody declared: status 1" "$?" 1
E "$T/paths-off.env" /bin/bash -c '. "$1"; sc_identity_exe tmux' _ "$W/scripts/lib/identity.sh" >/dev/null
is "the toggle off (no line in paths.env): status 1 even with an app there" "$?" 1

echo "================ 2. the tmux-server agent's starter"
start() { OUT="$(E "$T/paths.env" /bin/bash "$W/scripts/tmux-server-start.sh" "$@" 2>&1)"; RC=$?; }
install tmux up
state up; start
is "a server that answers: exit 0" "$RC" 0
is "  and nothing but the question was asked of it" "$(calls)" "tmux ls"
state empty; start
is "a server with no sessions answers too: nothing started" "$(calls)" "tmux ls"
state down; start
is "no server: exit 0" "$RC" 0
has "  it is started inside the app, detached, in the foreground of the app" "$(calls)" "app[tmux] [--detach] [$T/bin/tmux] [-D]"
hasnt "  and never the plain way as well" "$(calls)" "start-server"
install tmux dead
state down; start
has "an app that brings no server up: tmux is started the plain way, as before" "$(calls)" "tmux start-server"
has "  and it says so" "$OUT" "did not bring a server up"
uninstall
state down; start
is "no app installed: exactly the old command" "$(calls | tr '\n' ';')" "tmux ls;tmux start-server;"
state down; OUT="$(E "$T/paths-off.env" /bin/bash "$W/scripts/tmux-server-start.sh" 2>&1)"
is "the toggle off: the old command" "$(calls | tr '\n' ';')" "tmux ls;tmux start-server;"
state down; start --help
has "--help prints its use" "$OUT" "Usage: tmux-server-start"
is "  and asks tmux nothing" "$(calls)" ""
start --nope; is "an unknown flag is refused" "$RC" 2

echo "================ 3. tmux-gui-server: a local terminal, and an ssh login"
gui() {   # gui <local|ssh> [paths.env]
  if [ "$1" = ssh ]; then
    OUT="$(E "${2:-$T/paths.env}" SSH_CONNECTION="192.0.2.50 50000 192.0.2.51 22" /bin/bash "$W/scripts/tmux-gui-server.sh" 2>&1)"; RC=$?
  else
    OUT="$(E "${2:-$T/paths.env}" /bin/bash "$W/scripts/tmux-gui-server.sh" 2>&1)"; RC=$?
  fi
}
uninstall
state down; gui local
is "local, no app: exit 0" "$RC" 0
is "  and no tmux or launchctl call at all, as before" "$(calls)" ""
install tmux up
state up; gui local
is "local, the app installed, a server answers: only the question" "$(calls)" "tmux ls"
state down; gui local
is "local, the app installed, no server: exit 0" "$RC" 0
has "  the server is started inside the app before the caller makes a session" "$(calls)" "app[tmux] [--detach] [$T/bin/tmux] [-D]"
hasnt "  without launchd" "$(calls)" "launchctl"
is "  and it is up when the script returns" "$(cat "$T/server")" "up"
state down; gui local "$T/paths-off.env"
is "local, the toggle off: no call at all" "$(calls)" ""
state down; gui ssh
has "over ssh, no server: the login-session agent is kickstarted, as before" "$(calls)" "launchctl kickstart gui/$(id -u)/org.example.fleet.tmux-server"
hasnt "  and the app is not started from the ssh session" "$(calls)" "app[tmux]"
state up; gui ssh
is "over ssh, a server answers: only the question" "$(calls)" "tmux ls"

echo "================ 4. the Terminal hook asks before it makes a session"
z="$W/hosts/common/home/terminal-tmux.zsh"
a="$(grep -n 'command tmux-gui-server' "$z" | head -n 1 | cut -d: -f1)"
b="$(grep -n 'command tmux-snapshot restore' "$z" | head -n 1 | cut -d: -f1)"
c="$(grep -n 'command tmux new-session' "$z" | head -n 1 | cut -d: -f1)"
[ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ "$a" -lt "$b" ] && [ "$a" -lt "$c" ] \
  && ok "tmux-gui-server runs before the restore and before new-session" || bad "order: gui-server at ${a:-none}, restore at ${b:-none}, new-session at ${c:-none}"

echo "================ 5. identity-run: a scheduled job"
irun() { OUT="$(E "${PE:-$T/paths.env}" /bin/bash "$W/scripts/identity-run.sh" "$@" 2>&1)"; RC=$?; }
uninstall; : > "$T/calls"
irun fleet /bin/sh -c 'echo "ran $1"; exit 3' _ "a b"
is "no app: the command runs by itself, arguments whole" "$OUT" "ran a b"
is "  with its status" "$RC" 3
is "  and no app is involved" "$(calls)" ""
install Fleet; : > "$T/calls"
irun fleet /bin/sh -c 'echo "ran $1"; exit 3' _ "a b"
is "the app installed: the command still runs" "$OUT" "ran a b"
is "  with its status" "$RC" 3
has "  inside the app" "$(calls)" "app[Fleet] [/bin/sh] [-c]"
: > "$T/calls"; PE="$T/paths-off.env" irun fleet /bin/echo plain
is "the toggle off: by itself, even with an app there" "$OUT/$(calls)" "plain/"
irun fleet; is "no command: the usage status" "$RC" 64
irun --help; has "--help prints its use" "$OUT" "Usage: identity-run"
irun --nope x y; is "an unknown flag is refused" "$RC" 2

echo "================ 6. a Claude Code session in a pane"
# The fixture: the columns the readers use, with macOS's own names.
mkdb() {
  rm -f "$DB"
  /usr/bin/sqlite3 "$DB" "CREATE TABLE access (service TEXT NOT NULL, client TEXT NOT NULL, client_type INTEGER NOT NULL, auth_value INTEGER NOT NULL, auth_reason INTEGER NOT NULL DEFAULT 4);"
}
row() { /usr/bin/sqlite3 "$DB" "INSERT INTO access (service, client, client_type, auth_value) VALUES ('$1', '$2', ${4:-0}, $3);"; }
BUNDLE="$T/home/.local/share/claude/ClaudeCode.app/Contents/MacOS/claude"
mkdir -p "$(dirname "$BUNDLE")"; printf '#!/bin/sh\n' > "$BUNDLE"; chmod +x "$BUNDLE"
printf '#!/bin/sh\nexec "$@"\n' > "$T/bin/disclaim-exec"; chmod +x "$T/bin/disclaim-exec"
# disclaim <bin> [VAR=value...]: what the launchers would put in front of it.
disclaim() {
  local bin="$1"; shift
  E "$T/paths.env" PATH="$T/bin:/usr/bin:/bin" TMUX=/tmp/x,1,0 "$@" /bin/bash -c \
    '. "$1"; sc_claude_disclaim "$2"; printf "%s|%s" "$SC_CLAUDE_DISCLAIM" "$SC_CLAUDE_IDENTITY"' _ "$W/scripts/lib/claude-bin.sh" "$bin"
}
APP_EXE="$ROOT/Claude Sessions.app/Contents/MacOS/Claude Sessions"
ready() { lib sc_identity_claude_ready; }

uninstall; rm -rf "$STATE"; mkdb
row kTCCServiceSystemPolicyAllFiles com.anthropic.claude-code 2
row kTCCServiceAccessibility com.anthropic.claude-code 2
is "the app not installed: disclaim-exec, as before" "$(disclaim "$BUNDLE")" "$T/bin/disclaim-exec|"
install "Claude Sessions"
ready; is "installed with no grant while Anthropic's entry holds two: not ready" "$?" 1
is "  so sessions keep disclaim-exec and lose nothing" "$(disclaim "$BUNDLE")" "$T/bin/disclaim-exec|"
is "  and the answer is written down" "$(cat "$STATE/claude-ready")" "0"
row kTCCServiceSystemPolicyAllFiles org.example.fleet.claude 2
ready; is "one of the two granted: still not ready" "$?" 1
row kTCCServiceAccessibility org.example.fleet.claude 0
ready; is "the second one listed and switched off: still not ready" "$?" 1
/usr/bin/sqlite3 "$DB" "UPDATE access SET auth_value = 2 WHERE client = 'org.example.fleet.claude';"
ready; is "both granted: ready" "$?" 0
is "  written down" "$(cat "$STATE/claude-ready")" "1"
is "  and sessions start inside the app, which is named for the report" "$(disclaim "$BUNDLE")" "$APP_EXE|Claude Sessions"
row kTCCServiceScreenCapture com.anthropic.claude-code 2
ready; is "Anthropic's entry is granted one more: not ready again" "$?" 1
row kTCCServiceScreenCapture /somewhere/versions/2.1.0 2 1
/usr/bin/sqlite3 "$DB" "DELETE FROM access WHERE service = 'kTCCServiceScreenCapture' AND client = 'com.anthropic.claude-code';"
ready; is "a row keyed by a path is nobody's grant: ready" "$?" 0

# The same questions the old path asked still decide whether anything is used.
is "CLAUDE_TCC_INHERIT=1: nothing in front" "$(disclaim "$BUNDLE" CLAUDE_TCC_INHERIT=1)" "|"
is "a binary that is not the verified bundle: nothing in front" "$(disclaim "$T/home/.local/bin/claude")" "|"
is "outside tmux: nothing in front" "$(E "$T/paths.env" PATH="$T/bin:/usr/bin:/bin" /bin/bash -c '. "$1"; sc_claude_disclaim "$2"; printf "%s|%s" "$SC_CLAUDE_DISCLAIM" "$SC_CLAUDE_IDENTITY"' _ "$W/scripts/lib/claude-bin.sh" "$BUNDLE")" "|"
is "SC_DISCLAIM_EXEC names the helper: the app is not looked for" "$(disclaim "$BUNDLE" SC_DISCLAIM_EXEC="$T/bin/disclaim-exec")" "$T/bin/disclaim-exec|"
is "SC_DISCLAIM_EXEC empty: none at all" "$(disclaim "$BUNDLE" SC_DISCLAIM_EXEC=)" "|"

# A pane that cannot read the database uses the answer last written.
printf 'not a database\n' > "$DB"
ready; is "the database unreadable, the last answer was yes: ready" "$?" 0
is "  and the remembered answer is left as it was" "$(cat "$STATE/claude-ready")" "1"
rm -rf "$STATE"
ready; is "the database unreadable and nothing remembered: not ready" "$?" 1
is "  so the session keeps disclaim-exec" "$(disclaim "$BUNDLE")" "$T/bin/disclaim-exec|"
mkdb
ready; is "Anthropic's entry holds nothing: nothing to lose, ready" "$?" 0

# The launcher itself: its dry run names the app.
rm -rf "$STATE"; mkdb; row kTCCServiceAccessibility com.anthropic.claude-code 2; row kTCCServiceAccessibility org.example.fleet.claude 2
out="$(E "$T/paths.env" PATH="$T/bin:/usr/bin:/bin" TMUX=/tmp/x,1,0 /bin/bash -c \
  '. "$1"; sc_claude_disclaim "$2"; exec ${SC_CLAUDE_DISCLAIM:+"$SC_CLAUDE_DISCLAIM"} /bin/echo launched' _ "$W/scripts/lib/claude-bin.sh" "$BUNDLE")"
is "the launchers' exec line works unchanged with the app in front" "$out" "launched"
grep -q 'inside the app "%s" for privacy grants' "$W/scripts/claude-launch.sh" && ok "claude-launch --dry-run has a line for the app" || bad "claude-launch has no note for the identity app"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
