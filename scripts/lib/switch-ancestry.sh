# shellcheck shell=bash
# sc_switch_ancestry [pid]: the apps a switch was started from, one line each,
# on the USER side of nix-switch where the process tree and the environment
# are intact (root's activation has neither: sudo resets the environment and
# the root block's parent is sudo, not the terminal).
#
#   path:<bundle>   an ancestor process whose executable lives in <bundle>.app
#   id:<bundle id>  __CFBundleIdentifier, or the id TERM_PROGRAM names
#
# Both, because each misses a case the other covers. A switch run inside tmux
# has no app ancestor (the tmux server daemonises to launchd) but its panes
# inherit __CFBundleIdentifier from the server's environment; a switch under a
# launcher that scrubs the environment still has its parent chain. TERM_PROGRAM
# is the fallback for terminals that set it and not the bundle id; `tmux` is
# deliberately not in the map, because it hides which terminal is underneath.
#
# install-apps.sh reads the result (SC_SWITCH_ANCESTRY, entries joined by `|`)
# so it never quits or trashes the app the running switch lives in: killing a
# terminal ends the switch mid-activation.
sc_switch_ancestry() {
  local pid="${1:-$$}" ppid comm hops=0 bundle
  while [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null && [ "$hops" -lt 64 ]; do
    read -r ppid comm < <(/bin/ps -o ppid=,comm= -p "$pid" 2>/dev/null) || break
    case "$comm" in
      */*.app/Contents/MacOS/*)
        # The outermost bundle: a helper app nested inside another is the
        # same application as far as quitting it goes.
        bundle="${comm%%.app/*}.app"
        printf 'path:%s\n' "$bundle" ;;
    esac
    pid="$ppid"; hops=$((hops + 1))
  done
  [ -z "${__CFBundleIdentifier:-}" ] || printf 'id:%s\n' "$__CFBundleIdentifier"
  case "${TERM_PROGRAM:-}" in
    Apple_Terminal) printf 'id:com.apple.Terminal\n' ;;
    ghostty)        printf 'id:com.mitchellh.ghostty\n' ;;
    iTerm.app)      printf 'id:com.googlecode.iterm2\n' ;;
  esac
}

# The ancestry also travels in a state file, because the environment variable
# is the only link between the user-side walk and the root step and a lost
# variable turns the guard into a silent no-op (2026-12-01 review): the switch
# would then quit its own terminal. The file sits in the user's cache, which
# root can read, and holds the switch's pid and the time, so a file left by a
# crashed switch is told from a live one.
#
#   pid=<nix-switch pid>
#   epoch=<seconds since 1970 when written>
#   ancestry=<entries joined by `|`>
SC_SWITCH_ANCESTRY_MAX_AGE="${SC_SWITCH_ANCESTRY_MAX_AGE:-10800}"   # 3 hours

# sc_switch_ancestry_state_write <file> <pid> <ancestry>: nothing when empty.
sc_switch_ancestry_state_write() {
  [ -n "$3" ] || return 0
  mkdir -p "$(dirname "$1")" 2>/dev/null || return 1
  printf 'pid=%s\nepoch=%s\nancestry=%s\n' "$2" "$(date +%s)" "$3" >"$1.$$" && mv -f "$1.$$" "$1" \
    || { rm -f "$1.$$"; return 1; }
}

# sc_switch_ancestry_state_read <file>: prints the ancestry when the file is
# fresh (written within SC_SWITCH_ANCESTRY_MAX_AGE) and its pid is alive;
# otherwise prints nothing and returns 1.
sc_switch_ancestry_state_read() {
  local line pid="" epoch="" anc="" now
  [ -f "$1" ] || return 1
  while IFS= read -r line; do
    case "$line" in
      pid=*)      pid="${line#pid=}" ;;
      epoch=*)    epoch="${line#epoch=}" ;;
      ancestry=*) anc="${line#ancestry=}" ;;
    esac
  done <"$1"
  case "$pid$epoch" in *[!0-9]*|"") return 1 ;; esac
  [ -n "$pid" ] && [ -n "$epoch" ] && [ -n "$anc" ] || return 1
  now="$(date +%s)"
  [ "$epoch" -le "$now" ] && [ $((now - epoch)) -lt "$SC_SWITCH_ANCESTRY_MAX_AGE" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  printf '%s' "$anc"
}
