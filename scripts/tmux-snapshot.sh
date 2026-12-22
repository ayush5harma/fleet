#!/usr/bin/env bash
# tmux-snapshot: keep what each Terminal window's tmux session held, and build
# it again after the tmux server has gone (sc.features.terminalTmux).
#
#   tmux-snapshot save            every live session tagged @sc-term-id
#   tmux-snapshot restore <id>    rebuild that window's session, detached
#   tmux-snapshot replay <file>   what each rebuilt pane starts with
#
# WHY (2026-12-22). Plain Terminal brought windows back after a restart with
# their text and directories; with tmux in between, the server is gone and each
# got an empty session. Terminal gives a RESTORED window its old TERM_SESSION_ID
# (/etc/zshrc_Apple_Terminal, "Resume Support"), so a session is keyed by it and
# Terminal keeps deciding which windows come back. A window opened for a command
# has a new id and nothing saved. Nothing is re-run: a restored Claude Code
# session would start working, and text Terminal types could reach it.
#
# A snapshot may be the only copy of that text. Only one read whole replaces
# another; a session made because a restore was refused or failed is never
# saved over it (status 4 below); a restore gives up only when a session, window
# or pane cannot be made.
#
# <state>/system-config/tmux-windows/<id>/ holds `panes`, one tab-separated
# record a pane (the path last), and each pane's text in <window>.<pane>.
# Owner-only; deleted 14 days after the last save, except that time nobody was
# saving does not run out what was open at the last run. The opt-out file
# <config>/system-config/no-tmux-restore stops saving and restoring.
#
# Measured, tmux 3.8, 2026-12-22: a client with no locale (a launchd agent) needs
# -u or gets `_` for tabs and non-ASCII; -c, -s and rename-window expand formats
# (`#H` in a directory name silently became $HOME); tab and newline are refused
# in names, not in paths; select-layout takes #{window_layout}'s JSON, fails with
# more panes than cells and drops cells with fewer; splitting one pane at 80x24
# fails the fourth time unless `tiled` in between; display-message answers 0 for
# a target that has gone.
#
# TMUX_BIN, TMUX_SNAPSHOT_LINES, the XDG directories and TMUX_TMPDIR come from
# the environment (the tests use a private server). Nothing is exported and only
# `save` changes umask: `restore` can start the server, and panes inherit both.
set -uo pipefail

TMUX_BIN="${TMUX_BIN:-tmux}"
ROOT="${XDG_STATE_HOME:-$HOME/.local/state}/system-config/tmux-windows"
OPTOUT="${XDG_CONFIG_HOME:-$HOME/.config}/system-config/no-tmux-restore"
LINES_KEPT="${TMUX_SNAPSHOT_LINES:-2000}"
case "$LINES_KEPT" in '' | 0* | *[!0-9]*) LINES_KEPT=2000 ;; esac
PRUNE_DAYS=14
NONE=4   # "nothing to restore": the hook saves its replacement only then
case "$0" in /*) SELF="$0" ;; *) SELF="$PWD/$0" ;; esac
TAB=$'\t'
SESSION_ID='^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$'
IDLE_SHELL='^-?([^ ]*/)?(ba|z|fi|da|k|c|tc)?sh( -[^ ]*)*$'   # given only flags
# The order every `read` of a record follows. `=` keeps an empty window name a
# field: `read` folds tabs that touch into one.
printf -v RECORD '%s\t' '#{window_activity}' '#{session_name}' '#{window_index}' '#{window_active}' \
  '#{window_zoomed_flag}' '#{window_width}' '#{window_height}' '#{window_layout}' '#{automatic-rename}' \
  '=#{window_name}' '#{pane_index}' '#{pane_active}' '#{pane_id}' '#{pane_pid}' '#{pane_tty}' '#{pane_current_path}'
RECORD="${RECORD%"$TAB"}"

t() { "$TMUX_BIN" -u "$@"; }

# The id names a directory; no ranges, what [A-Z] matches depends on the locale.
valid_id() {
  case "$1" in
    '' | . | ..) return 1 ;;
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789:._-]*) return 1 ;;
  esac
  [ "${#1}" -le 80 ]
}

# ── save ─────────────────────────────────────────────────────────────────────

trim_text() {   # stdin: trailing spaces and blank lines off, the last lines
  LC_ALL=C awk '
    { sub(/ +$/, ""); line[NR] = $0; s = $0
      gsub(/\033\[[0-9;:]*m/, "", s); gsub(/[ \t]/, "", s)
      if (s != "") last = NR }
    END { for (i = 1; i <= last; i++) print line[i] }' | tail -n "$LINES_KEPT"
}

# The session id Claude Code recorded for a live process (live_names in
# claude-launch.sh); both logins share the transcripts.
claude_session_of() {
  local d id
  for d in "$HOME/.claude" "${CLAUDE_PERSONAL_CONFIG_DIR:-$HOME/.claude-personal}"; do
    id="$(jq -r '.sessionId // empty' "$d/sessions/$1.json" 2>/dev/null)"
    [[ ! $id =~ $SESSION_ID ]] || { printf '%s' "$id"; return 0; }
  done
  return 1
}

# Prints what runs in a pane, unless that is its idle shell: the command line,
# or for Claude Code how to resume. 2: the pane is still printing its text.
running_in() {   # <pane pid> <pane tty>
  local rows pid cmd leader note="" id
  # `+` in stat is the tty's foreground job, sorted leader first. A UTF-8
  # locale: without one ps writes non-ASCII arguments as M-x escapes.
  rows="$(LC_ALL=en_US.UTF-8 ps -ww -o stat=,pid=,pgid=,command= -t "${2#/dev/}" 2>/dev/null |
    LC_ALL=C awk '$1 ~ /\+/ { k = $2 != $3; p = $2; sub(/^ *[^ ]+ +[0-9]+ +[0-9]+ +/, ""); print k, p, $0 }' |
    sort -n)" || return 0
  read -r _ pid leader <<<"$rows"
  case "$leader" in '') return 0 ;; *tmux-snapshot*" replay "*) return 2 ;; esac
  [[ $pid != "$1" || ! $leader =~ $IDLE_SHELL ]] || return 0
  while read -r _ pid cmd; do
    case "$cmd" in *claude*) if id="$(claude_session_of "$pid")"; then note="claude --resume $id"; break; fi ;; esac
  done <<<"$rows"
  note="$(printf '%s' "${note:-$leader}" | LC_ALL=C tr -d '\000-\037\177')"
  printf '%s' "${note:0:1000}"
}

# Fills <dir> with one session's text. 1: a capture failed or the session
# changed under it; 2: a pane is still replaying.
capture_session() {   # <session id> <dir> <records>
  local sid="$1" dir="$2" ids="" taken widx pidx pane ppid tty note rc
  taken="$(date '+%Y-%m-%d %H:%M')"
  while IFS="$TAB" read -r _ _ widx _ _ _ _ _ _ _ pidx _ pane ppid tty _ <&3; do
    case "$tty" in /dev/*) ;; *) continue ;; esac   # the rest of a path with a newline
    ids="$ids$pane"$'\n'
    rc=0
    note="$(running_in "$ppid" "$tty")" || rc=$?
    [ "$rc" -ne 2 ] || return 2
    { t capture-pane -p -e -J -S "-$LINES_KEPT" -t "$pane" 2>/dev/null | trim_text &&
      printf '\033[0m\033[2m-- snapshot of %s%s\033[0m\n' "$taken" "${note:+, was running: $note}"
    } >"$dir/$widx.$pidx" || return 1
  done 3<<<"$3"
  # A window closed while it is read must not replace a whole snapshot.
  [ "$(t list-panes -s -t "$sid" -F '#{pane_id}' 2>/dev/null)"$'\n' = "$ids" ]
}

# Written beside the snapshot and swapped in only when whole. `+` is in no
# acceptable id, so these names cannot be a window's.
save_session() {   # <session id> <terminal id>
  local tmp="$ROOT/+new.$2" old="$ROOT/+old.$2" dir="$ROOT/$2" rc=0 rows now
  now="$(date +%s)"
  rows="$(t list-panes -s -t "$1" -F "$RECORD" 2>/dev/null)" && [ -n "$rows" ] || return 1
  # Idle since it was written (#{window_activity} holds still): only kept
  # from the prune.
  [ "$rows" != "$(cat "$dir/panes" 2>/dev/null)" ] || { touch "$dir"; return 0; }
  rm -rf "$tmp"
  mkdir "$tmp" || return 1
  capture_session "$1" "$tmp" "$rows" || rc=$?
  if [ "$rc" -eq 0 ]; then
    # Activity in the very second of the read may be followed by more in it:
    # stored as 0, never as seen. The old copy stands aside until the new one
    # is in place, and restore falls back to it.
    printf '%s\n' "$rows" | LC_ALL=C awk -F"$TAB" -v OFS="$TAB" -v now="$now" \
      '$1 ~ /^[0-9]+$/ && $1 + 0 >= now + 0 { $1 = 0 } 1' >"$tmp/panes" &&
      { [ ! -e "$dir" ] || { rm -rf "$old" && mv "$dir" "$old"; }; } &&
      mv "$tmp" "$dir" && rm -rf "$old" || rc=1
  fi
  rm -rf "$tmp"
  return "$rc"
}

save_all() {   # under the lock
  local live sid key rc ran="$ROOT/+ran"   # touched by every run
  local -a all=("$ROOT/" -mindepth 1 -maxdepth 1 -type d)   # `/`: a linked folder
  # Before the prune: nobody has saved for 10 minutes (off, asleep, logged out),
  # so what that last run kept fresh, within 2 minutes of it, starts again. -A
  # is BSD's, and the agent's PATH may find GNU's touch first.
  if [ ! -e "$ran" ]; then
    find "${all[@]}" -exec touch {} +
  elif [ -n "$(find "$ran" -mmin +10)" ]; then
    /usr/bin/touch -A -000200 "$ran" && find "${all[@]}" -newer "$ran" -exec touch {} +
  fi
  find "${all[@]}" -mmin +$((PRUNE_DAYS * 1440)) -exec rm -rf {} +
  touch "$ran"
  [ ! -e "$OPTOUT" ] || return 0
  live="$(t list-sessions -F '#{session_id} #{@sc-term-id}' 2>/dev/null)" || return 0   # starts no server
  while read -r sid key <&4; do
    valid_id "$key" || continue
    rc=0
    save_session "$sid" "$key" || rc=$?
    # A session that has just gone is the ordinary case and says nothing.
    if [ "$rc" -eq 1 ] && t has-session -t "$sid" 2>/dev/null; then
      printf 'tmux-snapshot: could not read session %s; its previous snapshot is kept\n' "$sid" >&2
    fi
  done 4<<<"$live"
}

cmd_save() {
  local rc
  umask 077
  mkdir -p "$ROOT" && chmod 700 "$ROOT" || return 1
  # One save at a time; the kernel drops the lock with its holder. 75: taken.
  /usr/bin/lockf -k -s -t 0 "$ROOT/+lock" "$BASH" "$SELF" save-locked
  rc=$?
  [ "$rc" -eq 75 ] || return "$rc"
}

# A save's stderr is the agent's log, which nothing rotates: the same words
# once an hour at most.
once_an_hour() {   # <text>
  local seen="$ROOT.said"
  [ -n "$1" ] || return 0
  [ "$1" != "$(cat "$seen" 2>/dev/null)" ] || [ -z "$(find "$seen" -mmin -60 2>/dev/null)" ] || return 0
  printf '%s\n' "$1" | (umask 077; tee "$seen") >&2
}

# ── restore ──────────────────────────────────────────────────────────────────

# A value tmux will take as it is: `#` would be expanded as a format, and a
# final `;` read as the end of the command.
literal() {
  local v="${1//\#/##}"
  case "$v" in *\;) v="${v%;}\\;" ;; esac
  printf '%s' "$v"
}

SID=""
KIND=own
abort_build() { [ -z "$SID" ] || t kill-session -t "$SID" 2>/dev/null; SID=""; }

# Dresses the window build_session has just filled (its locals), as far as it
# goes: a layout another tmux wrote and this one refuses leaves them tiled.
dress() {
  [ -n "$wid" ] || return 0
  t select-layout -t "$wid" "$layout" >/dev/null 2>&1
  [ "$auto" = 1 ] || t rename-window -t "$wid" -- "$(literal "${wname#=}")" 2>/dev/null
  [ -z "$active" ] || t select-pane -t "$active" 2>/dev/null
  [ "$zoomed" != 1 ] || t resize-pane -Z -t "${active:-$wid}" 2>/dev/null
  [ "$front" != 1 ] || front_window="$wid"
}

build_session() {   # <dir>: sets SID and KIND; 1 when something cannot be made
  local dir="$1" rows out name widx wact wzoom ww wh wlay wauto wn pidx pact tty path
  local cur="" wid="" last="" layout="" auto="" wname="" zoomed="" front="" active="" front_window=""
  local -a args run
  rows="$(cat "$dir/panes" 2>/dev/null)" || return 1
  while IFS="$TAB" read -r _ name widx wact wzoom ww wh wlay wauto wn pidx pact _ _ tty path <&3; do
    case "$tty" in /dev/*) ;; *) continue ;; esac
    [ -d "$path" ] || path="$HOME"
    path="$(literal "$path")"
    run=("$SELF" replay "$dir/$widx.$pidx")
    if [ "$widx" = "$cur" ]; then
      # Always the newest pane, so the index order is the saved order.
      last="$(t split-window -d -t "$last" -P -F '#{pane_id}' -c "$path" -- "${run[@]}")" || return 1
      t select-layout -t "$wid" tiled >/dev/null 2>&1   # room for the next
    else
      dress
      cur="$widx" layout="$wlay" auto="$wauto" wname="$wn" zoomed="$wzoom" front="$wact" active=""
      if [ -n "$SID" ]; then
        out="$(t new-window -d -t "$SID:$widx" -P -F '#{window_id} #{pane_id}' -c "$path" -- "${run[@]}")" || return 1
        read -r wid last <<<"$out"
      else
        args=(new-session -d -P -F '#{session_id} #{window_id} #{pane_id}' -x "$ww" -y "$wh" -c "$path")
        out=""
        # Under its name when that is free, in one atomic creation; a number
        # is tmux's own, not a name to ask for.
        case "$name" in *[!0-9]*) out="$(t "${args[@]}" -s "$(literal "$name")" -- "${run[@]}" 2>/dev/null)" || out="" ;; esac
        [ -n "$out" ] || out="$(t "${args[@]}" -- "${run[@]}")" || return 1
        read -r SID wid last <<<"$out"
        # What closing the window may end goes by what was saved, not by who
        # got the name: a `main` outlived its window before the restart.
        [ "$name" != main ] || KIND=main
        [ "$(t display-message -p -t "$wid" '#{window_index}')" = "$widx" ] ||
          t move-window -d -s "$wid" -t "$SID:$widx" 2>/dev/null
      fi
    fi
    [ "$pact" != 1 ] || active="$last"
  done 3<<<"$rows"
  [ -n "$SID" ] || return 1
  dress
  [ -z "$front_window" ] || t select-window -t "$front_window" 2>/dev/null
  # new-session -x -y leaves them as the session's default size.
  t set-option -u -t "$SID" default-size 2>/dev/null
  return 0
}

cmd_restore() {
  local key="$1" dir live
  valid_id "$key" || return 1
  # A live session holds this window's work already, saved or not yet.
  live="$(t list-sessions -F '#{@sc-term-id}' 2>/dev/null)" || live=""
  case $'\n'"$live"$'\n' in *$'\n'"$key"$'\n'*) return 1 ;; esac
  dir="$ROOT/$key"
  [ -d "$dir" ] || dir="$ROOT/+old.$key"   # a save stopped between its renames
  [ -d "$dir" ] || return "$NONE"
  [ ! -e "$OPTOUT" ] || return 1
  trap 'abort_build; exit 1' HUP INT TERM
  if build_session "$dir" && t set-option -t "$SID" @sc-term-id "$key"; then
    printf '%s %s\n' "$SID" "$KIND"
    return 0
  fi
  abort_build
  # stderr is lost behind the session, so the hook shows this in its pane.
  # In a subshell: a umask set here would reach the server and its panes.
  (umask 077; printf 'tmux-snapshot: this window could not be rebuilt, and is not saved.\nIts saved text is in %s\n' \
    "$dir" >"$dir/why") && printf '%s\n' "$dir/why"
  return 1
}

# ── replay ───────────────────────────────────────────────────────────────────

cmd_replay() {
  local sh="${SHELL:-/bin/zsh}" own
  # Ctrl-C or Ctrl-\ stops the printing, not the pane; exec resets the trap.
  trap : INT QUIT
  [ ! -r "$1" ] || [ -d "$1" ] || cat -- "$1"
  [ -f "$sh" ] && [ -x "$sh" ] || sh=/bin/zsh
  # Where a new pane would end up, started the way tmux starts it.
  own="$(t show-options -gqv default-command 2>/dev/null)"
  [ -z "$own" ] || exec "$sh" -c "$own"
  exec -l "$sh"
}

case "${1:-}" in
  save)
    said="$(cmd_save 2>&1 >/dev/null)"
    rc=$?
    once_an_hour "$said"
    exit "$rc" ;;
  save-locked) save_all ;;
  restore) cmd_restore "${2:-}" ;;
  replay)  cmd_replay "${2:-}" ;;
  *)       printf 'usage: tmux-snapshot save | restore <id> | replay <file>\n' >&2; exit 2 ;;
esac
