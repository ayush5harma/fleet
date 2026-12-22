#!/usr/bin/env bash
# tmux-snapshot: keep what each Terminal window's tmux session held, and build
# it again after the tmux server has gone (sc.features.terminalTmux).
#
#   tmux-snapshot save            every live session tagged @sc-term-id
#   tmux-snapshot restore <id>    rebuild that window's session, detached
#   tmux-snapshot replay <file>   what each rebuilt pane starts with
#
# WHY (2026-12-22). Plain Terminal brings its windows back after a restart with
# their text and directories. With tmux in between, the server is gone, so each
# reopened window got an empty new session. Terminal gives a RESTORED window the
# TERM_SESSION_ID it had before (/etc/zshrc_Apple_Terminal, "Resume Support"),
# so a session is keyed by that id: Terminal keeps deciding which windows come
# back, and each gets its own panes. A window opened for a command has a new id
# and nothing saved, so terminal-tmux.zsh's rule that a new window never
# attaches a session that exists is untouched.
#
# NOTHING IS RE-RUN. A pane gets its saved text and a line naming what ran
# there, then a shell: a restored Claude Code session would start working by
# itself, and text Terminal types into the window could reach it.
#
# A SNAPSHOT MAY BE THE ONLY COPY OF THAT TEXT, so only one that was read whole
# replaces another, a session made because a restore was refused or failed is
# never saved over it (the status below), and a restore gives up only when a
# session, window or pane cannot be made.
#
# Kept under ${XDG_STATE_HOME:-~/.local/state}/system-config/tmux-windows/<id>:
# `panes`, one tab-separated record per pane (the path last), and each pane's
# text in <window>.<pane>; readable by the owner only, deleted 14 days after
# the last save. `touch ~/.config/system-config/no-tmux-restore` stops both the
# saving and the restoring.
#
# Measured with tmux 3.8, 2026-12-22, on a private server:
#   - without -u a client that has no locale (a launchd agent) is answered with
#     `_` for every non-ASCII character and tab of a format;
#   - tab and newline are refused in session and window names and come raw in a
#     pane's path;
#   - -c, -n, -s and rename-window expand formats, so a `#` is doubled: a
#     directory with `#H` in its name silently became $HOME;
#   - select-layout takes the JSON that #{window_layout} prints, pane ids and
#     all, and resizes a detached window to it. With more panes than cells it
#     fails; with fewer it succeeds and drops cells;
#   - splitting one pane again and again at 80x24 fails at the fourth split;
#     with `select-layout tiled` in between, 40 panes fit;
#   - display-message answers 0 and an empty line for a pane or session that
#     has gone; capture-pane and list-panes fail.
#
# TMUX_BIN, XDG_STATE_HOME, XDG_CONFIG_HOME, TMUX_SNAPSHOT_LINES and tmux's own
# TMUX_TMPDIR come from the environment (the tests run on a private server).
# Nothing here is exported and umask changes in `save` alone: `restore` can be
# what starts the server, and every pane would inherit them.
set -uo pipefail

TMUX_BIN="${TMUX_BIN:-tmux}"
ROOT="${XDG_STATE_HOME:-$HOME/.local/state}/system-config/tmux-windows"
OPTOUT="${XDG_CONFIG_HOME:-$HOME/.config}/system-config/no-tmux-restore"
LINES_KEPT="${TMUX_SNAPSHOT_LINES:-2000}"
case "$LINES_KEPT" in '' | 0* | *[!0-9]*) LINES_KEPT=2000 ;; esac
PRUNE_DAYS=14
# restore's status for "there was nothing to restore". The hook saves the
# session it makes instead only then: after any other failure a snapshot may
# be there, and saving an empty session under its id would destroy it.
NONE=4
case "$0" in /*) SELF="$0" ;; *) SELF="$PWD/$0" ;; esac
TAB=$'\t'
# The order every `read` of a record follows. `=` keeps an empty window name a
# field: `read` folds tabs that touch into one.
printf -v RECORD '%s\t' '#{window_activity}' '#{session_name}' '#{window_index}' '#{window_active}' \
  '#{window_zoomed_flag}' '#{window_width}' '#{window_height}' '#{window_layout}' '#{automatic-rename}' \
  '=#{window_name}' '#{pane_index}' '#{pane_active}' '#{pane_id}' '#{pane_pid}' '#{pane_tty}' '#{pane_current_path}'
RECORD="${RECORD%"$TAB"}"

t() { "$TMUX_BIN" -u "$@"; }

# The id names a directory. Spelled out rather than ranges: what [A-Z] matches
# depends on the locale.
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

# The session id Claude Code recorded for a live process, or nothing: each
# login's registry is <config dir>/sessions/<pid>.json (see live_names in
# claude-launch.sh), and both logins share the transcripts, so `claude
# --resume <id>` finds it from either.
claude_session_of() {
  local d id
  for d in "$HOME/.claude" "${CLAUDE_PERSONAL_CONFIG_DIR:-$HOME/.claude-personal}"; do
    [ -f "$d/sessions/$1.json" ] || continue
    id="$(jq -r '.sessionId // empty' "$d/sessions/$1.json" 2>/dev/null)" || continue
    case "$id" in *[!0123456789abcdefABCDEF-]*) continue ;; esac
    case "$id" in ????????-????-????-????-????????????) printf '%s' "$id"; return 0 ;; esac
  done
  return 1
}

# A shell given nothing but flags: what a pane runs when nothing is running.
bare_shell() {
  local first rest
  read -r first rest <<<"$1"
  first="${first##*/}"
  case "${first#-}" in sh | bash | zsh | fish | dash | ksh | tcsh | csh | nu) ;; *) return 1 ;; esac
  case " $rest" in *" "[!\ -]*) return 1 ;; esac
}

# Prints the command line of the pane's foreground job, unless that is its own
# idle shell; 2 when the pane is still printing its restored text.
running_in() {   # <pane pid> <pane tty>
  local rows pid cmd leader="" leader_pid="" claude="" note="" id
  # The foreground process group of the pane's tty, its leader first. A UTF-8
  # locale for ps: without one it writes non-ASCII arguments as M-x escapes.
  rows="$(LC_ALL=en_US.UTF-8 ps -ww -o pid=,pgid=,tpgid=,command= -t "${2#/dev/}" 2>/dev/null |
    LC_ALL=C awk -v pane="$1" '
      { n++; pid[n] = $1; grp[n] = $2; if ($1 == pane) fg = $3
        c = $0; sub(/^ *[0-9]+ +[0-9]+ +-?[0-9]+ +/, "", c); cmd[n] = c }
      END { for (i = 1; i <= n; i++) if (grp[i] == fg && pid[i] == fg) print pid[i], cmd[i]
            for (i = 1; i <= n; i++) if (grp[i] == fg && pid[i] != fg) print pid[i], cmd[i] }')" || return 0
  [ -n "$rows" ] || return 0
  read -r leader_pid leader <<<"$rows"
  case "$leader" in *tmux-snapshot*" replay "*) return 2 ;; esac
  [ "$leader_pid" != "$1" ] || ! bare_shell "$leader" || return 0
  while read -r pid cmd; do
    case "$cmd" in
      *claude*) if id="$(claude_session_of "$pid")"; then note="claude --resume $id"; break; fi ;;
    esac
    cmd="${cmd%% *}"
    [ "${cmd##*/}" != claude ] || claude=1
  done <<<"$rows"
  if [ -z "$note" ]; then
    if [ -n "$claude" ]; then note="claude --continue"; else note="$leader"; fi
  fi
  note="$(printf '%s' "$note" | LC_ALL=C tr -d '\000-\037\177')"
  printf '%s' "${note:0:1000}"
}

# Fills <dir> with one session. 1: a capture failed or the session changed
# under it; 2: a pane has not finished replaying. Either way the caller drops
# <dir>.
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
  # A window being closed while it is read must not leave a part of itself
  # where a whole snapshot was.
  [ "$(t list-panes -s -t "$sid" -F '#{pane_id}' 2>/dev/null)"$'\n' = "$ids" ]
}

# Written beside the snapshot and swapped in only when whole. `+` is in no
# acceptable id, so these names cannot be a window's.
save_session() {   # <session id> <terminal id>
  local tmp="$ROOT/+new.$2" old="$ROOT/+old.$2" dir="$ROOT/$2" rc=0 rows now
  now="$(date +%s)"
  rows="$(t list-panes -s -t "$1" -F "$RECORD" 2>/dev/null)" && [ -n "$rows" ] || return 1
  # Nothing has happened since it was written (#{window_activity} holds still
  # while a window is idle): keep it from the prune, and write nothing.
  [ "$rows" != "$(cat "$dir/panes" 2>/dev/null)" ] || { touch "$dir"; return 0; }
  rm -rf "$tmp"
  mkdir "$tmp" || return 1
  capture_session "$1" "$tmp" "$rows" || rc=$?
  # Activity in the second the records were read may be followed by more in
  # that same second: stored as 0, so it never counts as seen.
  [ "$rc" -ne 0 ] || printf '%s\n' "$rows" | LC_ALL=C awk -F"$TAB" -v OFS="$TAB" -v now="$now" \
    '$1 ~ /^[0-9]+$/ && $1 + 0 >= now + 0 { $1 = 0 } 1' >"$tmp/panes" || rc=1
  if [ "$rc" -eq 0 ] && [ -e "$dir" ]; then
    rm -rf "$old" && mv "$dir" "$old" || rc=1
  fi
  # Set aside until the new one is in place: restore falls back to it when a
  # save was stopped between the two.
  if [ "$rc" -eq 0 ]; then
    mv "$tmp" "$dir" && rm -rf "$old" || rc=1
  fi
  rm -rf "$tmp"
  return "$rc"
}

save_all() {   # under the lock
  local live sid key rc
  # First, whatever follows: the age limit is a promise about text on disk.
  # `/` so that a folder which is a link is still looked into.
  [ ! -d "$ROOT" ] || find "$ROOT/" -mindepth 1 -maxdepth 1 -type d -mmin +$((PRUNE_DAYS * 1440)) -exec rm -rf {} +
  # list-sessions never starts a server.
  live="$(t list-sessions -F '#{session_id} #{@sc-term-id}' 2>/dev/null)" || return 0
  [ -n "$live" ] || return 0
  [ ! -e "$OPTOUT" ] || return 0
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
  # One save at a time, so two never swap the same folder. The kernel drops
  # the lock with its holder, however that ended. 75: somebody else has it.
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

# The window build_session has just filled, from its locals. Each as it comes:
# the panes and their text are there without it, and a refused layout (another
# tmux wrote it) leaves them tiled.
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
  # A live session holds this window's work already, saved or not yet; no
  # server holds none.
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
  # stderr is gone with the window's switch to the session, so the hook shows
  # this in the pane of the one it makes instead.
  printf 'tmux-snapshot: this window could not be rebuilt, and is not saved.\nIts saved text is in %s\n' \
    "$dir" >"$dir/why" && printf '%s\n' "$dir/why"
  return 1
}

# ── replay ───────────────────────────────────────────────────────────────────

cmd_replay() {
  local sh="${SHELL:-/bin/zsh}"
  # Ctrl-C or Ctrl-\ stops the printing, not the pane; exec resets the trap.
  trap : INT QUIT
  [ ! -r "$1" ] || [ -d "$1" ] || cat -- "$1"
  [ -f "$sh" ] && [ -x "$sh" ] || sh=/bin/zsh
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
