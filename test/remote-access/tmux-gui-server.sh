#!/usr/bin/env bash
# scripts/tmux-gui-server.sh against stub tmux and launchctl: it acts only over
# ssh with no server, kickstarts the login-session agent, waits for the
# server, and never fails its caller.
#
#   bash test/remote-access/tmux-gui-server.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
say() { if [ "$1" = 1 ]; then printf '  PASS  %s\n' "$2"; else printf '  FAIL  %s\n     %s\n' "$2" "$3"; fails=$((fails+1)); fi; }

# tmux stub: `ls` answers from state/server (up, empty, down).
cat > "$T/tmux" <<EOF
#!/bin/sh
echo "tmux \$*" >> "$T/calls"
case "\$(cat "$T/server")" in
  up)    echo "claude: 1 windows"; exit 0 ;;
  empty) echo "no sessions"; exit 1 ;;
  *)     echo "no server running on /private/tmp/tmux-502/default"; exit 1 ;;
esac
EOF
# launchctl stub: kickstart brings the server up unless state/kick_fails.
cat > "$T/launchctl" <<EOF
#!/bin/sh
echo "launchctl \$*" >> "$T/calls"
[ -e "$T/kick_fails" ] && exit 113
echo up > "$T/server"; exit 0
EOF
chmod 755 "$T/tmux" "$T/launchctl"

# The agent's label is the owner's prefix (hosts/owner.nix, rendered into
# paths.env) plus ".tmux-server"; an invented prefix proves the script reads
# it rather than spelling one.
printf "SC_LABEL_PREFIX='org.example.fleet'\n" > "$T/paths.env"
run() {  # run <server state> [ssh=1]
  printf '%s' "$1" > "$T/server"; : > "$T/calls"
  if [ "${2:-1}" = 1 ]; then
    env -u SC_LABEL_PREFIX SC_PATHS_ENV="$T/paths.env" \
      SSH_CONNECTION="192.168.1.50 50000 192.168.1.51 22" TMUX_BIN="$T/tmux" LAUNCHCTL="$T/launchctl" \
      bash "$W/scripts/tmux-gui-server.sh" 2>&1
  else
    env -u SSH_CONNECTION -u SC_LABEL_PREFIX SC_PATHS_ENV="$T/paths.env" \
      TMUX_BIN="$T/tmux" LAUNCHCTL="$T/launchctl" bash "$W/scripts/tmux-gui-server.sh" 2>&1
  fi
}

echo "=== 1. a local terminal: nothing to do, not even a probe ==="
out=$(run down 0); rc=$?
say "$([ ! -s "$T/calls" ] && [ "$rc" = 0 ] && echo 1 || echo 0)" "no tmux or launchctl call outside ssh" "$(cat "$T/calls") rc=$rc"

echo "=== 2. ssh, server already up: no kickstart ==="
out=$(run up); rc=$?
case "$(cat "$T/calls")" in *launchctl*) say 0 "no kickstart" "$(cat "$T/calls")";; *) say 1 "no kickstart";; esac
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "exits 0" "rc=$rc"

echo "=== 3. ssh, server up with no sessions (exit-empty off): no kickstart ==="
out=$(run empty)
case "$(cat "$T/calls")" in *launchctl*) say 0 "an empty server counts as up" "$(cat "$T/calls")";; *) say 1 "an empty server counts as up";; esac

echo "=== 4. ssh, no server: the login-session agent is kickstarted, then it waits ==="
out=$(run down); rc=$?
case "$(cat "$T/calls")" in *"launchctl kickstart gui/$(id -u)/org.example.fleet.tmux-server"*) say 1 "kickstarts the agent in this user's gui domain";; *) say 0 "kickstarts the agent" "$(cat "$T/calls")";; esac
say "$([ "$(cat "$T/server")" = up ] && [ -z "$out" ] && [ "$rc" = 0 ] && echo 1 || echo 0)" "the server is up, silently, exit 0" "out=$out rc=$rc"

echo "=== 5. ssh, no server, no login session to kickstart into: says so, exit 0 ==="
: > "$T/kick_fails"
out=$(run down); rc=$?
case "$out" in *"will not see its Keychain login"*) say 1 "names the consequence";; *) say 0 "names the consequence" "$out";; esac
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "never fails the caller" "rc=$rc"

echo "=== 6. ssh, no server, no label prefix (a Mac not switched since the prefix moved): no guess ==="
rm -f "$T/kick_fails"; : > "$T/paths.env"
out=$(run down); rc=$?
case "$(cat "$T/calls")" in *launchctl*) say 0 "no kickstart of a guessed label" "$(cat "$T/calls")";; *) say 1 "no kickstart of a guessed label";; esac
case "$out" in *"SC_LABEL_PREFIX"*"will not see its Keychain login"*) say 1 "says what is missing and the consequence";; *) say 0 "says what is missing and the consequence" "$out";; esac
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "never fails the caller" "rc=$rc"
rm -f "$T/paths.env"
out=$(run down); rc=$?
say "$([ "$rc" = 0 ] && case "$(cat "$T/calls")" in *launchctl*) false;; esac && echo 1 || echo 0)" "the same with no paths.env at all" "rc=$rc $(cat "$T/calls")"
case "$out" in *"SC_LABEL_PREFIX"*) say 1 "and it still says what is missing";; *) say 0 "and it still says what is missing" "$out";; esac

echo "=== 7. a prefix already in the caller's environment wins over the file ==="
printf "SC_LABEL_PREFIX='org.example.fleet'\n" > "$T/paths.env"; printf 'down' > "$T/server"; : > "$T/calls"
SC_LABEL_PREFIX=net.example.other SC_PATHS_ENV="$T/paths.env" SSH_CONNECTION="192.168.1.50 50000 192.168.1.51 22" \
  TMUX_BIN="$T/tmux" LAUNCHCTL="$T/launchctl" bash "$W/scripts/tmux-gui-server.sh" >/dev/null 2>&1
case "$(cat "$T/calls")" in *"/net.example.other.tmux-server"*) say 1 "the exported prefix is used";; *) say 0 "the exported prefix is used" "$(cat "$T/calls")";; esac

echo
printf '%d failure(s)\n' "$fails"
exit $((fails > 0))
