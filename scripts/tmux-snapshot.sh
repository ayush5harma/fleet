#!/usr/bin/env bash
# tmux-snapshot: keep what each Terminal window's tmux session held, and build
# it again after the tmux server has gone (sc.features.terminalTmux).
#
#   tmux-snapshot save             every live session tagged @sc-term-id
#   tmux-snapshot restore <id>     rebuild that window's session, detached
#   tmux-snapshot replay <text> <note>    what each rebuilt pane starts with
#
# WHY (2026-12-22). Plain Terminal brings its windows back after a restart with
# their text and directories. With tmux in between, the server is gone, so each
# reopened window got an empty new session: splits, windows, directories and
# scrollback were lost. Terminal gives a RESTORED window the TERM_SESSION_ID it
# had before (/etc/zshrc_Apple_Terminal, "Resume Support"), so the session is
# keyed by that id: Terminal keeps deciding which windows come back, and each
# gets its own panes. A window opened for a command has a new id and no
# snapshot, so terminal-tmux.zsh's rule that a new window never attaches a
# session that exists is untouched.
#
# NOTHING IS RE-RUN. A pane gets its saved text and a line naming what ran
# there, then an ordinary login shell: a restored Claude Code session would
# start working by itself, and text Terminal types into the window could reach
# it.
#
# The text of every pane is kept under
# ${XDG_STATE_HOME:-~/.local/state}/system-config/tmux-windows, readable by the
# owner only. `touch ~/.config/system-config/no-tmux-restore` stops both the
# saving and the restoring.
#
# Measured with tmux 3.8, 2026-12-22, on a private server:
#   - without -u a client that has no locale (a launchd agent) is answered with
#     `_` for every non-ASCII character and tab of a format;
#   - -c, -n and rename-window expand formats, so a `#` is doubled: a directory
#     with `#H` in its name silently became $HOME;
#   - select-layout takes the JSON that #{window_layout} prints, pane ids and
#     all, and resizes a detached window to it. With more panes than cells it
#     fails; with fewer it succeeds and drops cells;
#   - splitting one pane again and again at 80x24 fails at the fourth split;
#     with `select-layout tiled` in between, 40 panes fit;
#   - display-message answers 0 and an empty line for a pane or session that
#     has gone; capture-pane and list-panes fail.
#
# TMUX_BIN, XDG_STATE_HOME, TMUX_SNAPSHOT_LINES and tmux's own TMUX_TMPDIR come
# from the environment (the tests run on a private server). Nothing here is
# exported and umask changes in `save` alone: `restore` can be what starts the
# server, and every pane would inherit them.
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

trim_text() {   # <file>: trailing spaces and blank lines off, the last lines
  LC_ALL=C awk '
    { sub(/ +$/, ""); line[NR] = $0; s = $0
      gsub(/\033\[[0-9;:]*m/, "", s); gsub(/[ \t]/, "", s)
      if (s != "") last = NR }
    END { for (i = 1; i <= last; i++) print line[i] }' "$1" | tail -n "$LINES_KEPT"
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

PANE_FMT='#{window_id} #{window_index} #{window_active} #{window_zoomed_flag} #{window_width} #{window_height} #{pane_id} #{pane_index} #{pane_active} #{pane_pid} #{pane_tty}'

# Fills <dir> with one session. 1: a capture failed or the session changed
# under it; 2: a pane has not finished replaying. Either way the caller drops
# <dir>.
capture_session() {   # <session id> <dir>
  local sid="$1" tmp="$2" panes ids taken w p nw=0 np=0 note rc
  local win widx wact wzoom ww wh pane pidx pact ppid tty
  panes="$(t list-panes -s -t "$sid" -F "$PANE_FMT" 2>/dev/null)" || return 1
  [ -n "$panes" ] || return 1
  ids="$(printf '%s\n' "$panes" | awk '{ print $7 }')"
  taken="$(date '+%Y-%m-%d %H:%M')"
  t display-message -p -t "$sid" '#{session_name}' >"$tmp/name" 2>/dev/null || return 1
  while read -r win widx wact wzoom ww wh pane pidx pact ppid tty <&3; do
    w="$tmp/w$(printf '%05d' "$widx")"
    if [ ! -d "$w" ]; then
      mkdir "$w" || return 1
      nw=$((nw + 1))
      printf '%s\n' "$widx" >"$w/index" && printf '%s\n' "$wact" >"$w/active" &&
        printf '%s\n' "$wzoom" >"$w/zoomed" && printf '%s\n' "$ww" >"$w/width" &&
        printf '%s\n' "$wh" >"$w/height" &&
        t display-message -p -t "$win" '#{window_name}' >"$w/name" 2>/dev/null &&
        t display-message -p -t "$win" '#{window_layout}' >"$w/layout" 2>/dev/null &&
        t display-message -p -t "$win" '#{automatic-rename}' >"$w/auto" 2>/dev/null || return 1
    fi
    p="$w/p$(printf '%05d' "$pidx")"
    mkdir "$p" || return 1
    np=$((np + 1))
    printf '%s\n' "$pact" >"$p/active" || return 1
    t display-message -p -t "$pane" '#{pane_current_path}' >"$p/path" 2>/dev/null || return 1
    t capture-pane -p -e -J -S "-$LINES_KEPT" -t "$pane" >"$p/raw" 2>/dev/null || return 1
    trim_text "$p/raw" >"$p/text" || return 1
    rm -f "$p/raw"
    rc=0
    note="$(running_in "$ppid" "$tty")" || rc=$?
    [ "$rc" -ne 2 ] || return 2
    printf '%s\n' "$taken" ${note:+"$note"} >"$p/note" || return 1
  done 3<<<"$panes"
  # A window being closed while it is read must not leave a part of itself
  # where a whole snapshot was.
  [ "$(t list-panes -s -t "$sid" -F '#{pane_id}' 2>/dev/null)" = "$ids" ] || return 1
  printf '%s\n' "$nw" >"$tmp/windows" && printf '%s\n' "$np" >"$tmp/panes"
}

# Written beside the snapshot and swapped in only when whole. `+` is in no
# acceptable id, so these names cannot be a window's.
save_session() {   # <session id> <terminal id>
  local tmp="$ROOT/+new.$2.$$" old="$ROOT/+old.$2.$$" dir="$ROOT/$2" rc=0
  rm -rf "$tmp"
  mkdir "$tmp" || return 1
  capture_session "$1" "$tmp" || rc=$?
  if [ "$rc" -eq 0 ]; then
    [ ! -e "$dir" ] || mv "$dir" "$old" || rc=1
  fi
  if [ "$rc" -eq 0 ]; then
    mv "$tmp" "$dir" || { rc=1; [ ! -e "$old" ] || mv "$old" "$dir"; }
  fi
  rm -rf "$tmp" "$old"
  return "$rc"
}

cmd_save() {
  local live sid key rc
  umask 077
  # First, whatever follows: the age limit is a promise about text on disk.
  # `/` so that a folder which is a link is still looked into.
  [ ! -d "$ROOT" ] || find "$ROOT/" -mindepth 1 -maxdepth 1 -type d -mmin +$((PRUNE_DAYS * 1440)) -exec rm -rf {} +
  # list-sessions never starts a server.
  live="$(t list-sessions -F '#{session_id} #{@sc-term-id}' 2>/dev/null)" || return 0
  [ -n "$live" ] || return 0
  if [ ! -e "$OPTOUT" ]; then
    mkdir -p "$ROOT" && chmod 700 "$ROOT" || return 1
    while read -r sid key <&4; do
      valid_id "$key" || continue
      rc=0
      save_session "$sid" "$key" || rc=$?
      # A session that has just gone is the ordinary case and says nothing.
      if [ "$rc" -eq 1 ] && t has-session -t "$sid" 2>/dev/null; then
        printf 'tmux-snapshot: could not read session %s; its previous snapshot is kept\n' "$sid" >&2
      fi
    done 4<<<"$live"
  fi
}

# ── restore ──────────────────────────────────────────────────────────────────

is_number() { case "$1" in '' | *[!0-9]*) return 1 ;; esac; }
value() { cat "$1" 2>/dev/null; }

# Everything restore reads is there and in range, before anything is built.
readable_snapshot() {   # <dir>
  local d="$1" w p f nw=0 np=0 here
  for f in name windows panes; do [ -f "$d/$f" ] || return 1; done
  for w in "$d"/w[0-9]*; do
    [ -d "$w" ] || return 1
    nw=$((nw + 1)); here=0
    for f in index width height; do is_number "$(value "$w/$f")" || return 1; done
    for f in name active zoomed auto; do [ -f "$w/$f" ] || return 1; done
    [ -s "$w/layout" ] || return 1
    for p in "$w"/p[0-9]*; do
      for f in active path text note; do [ -f "$p/$f" ] || return 1; done
      here=$((here + 1))
    done
    [ "$here" -gt 0 ] || return 1
    np=$((np + here))
  done
  [ "$nw" = "$(value "$d/windows")" ] && [ "$np" = "$(value "$d/panes")" ]
}

# A value tmux will take as it is: `#` would be expanded as a format, and a
# final `;` read as the end of the command.
literal() {
  local v="${1//\#/##}"
  case "$v" in *\;) v="${v%;}\\;" ;; esac
  printf '%s' "$v"
}

start_dir() {   # <pane dir>: the saved directory, or home when it has gone
  local d
  d="$(value "$1/path")"
  [ -n "$d" ] && [ -d "$d" ] || d="$HOME"
  literal "$d"
}

SID=""
KIND=own
abort_build() { [ -z "$SID" ] || t kill-session -t "$SID" 2>/dev/null; SID=""; }

build_session() {   # <dir>: sets SID and KIND
  local dir="$1" w p first wid last pane out idx name zoomed active active_window=""
  local -a args
  for w in "$dir"/w[0-9]*; do
    first=""
    for p in "$w"/p[0-9]*; do first="$p"; break; done
    idx="$(value "$w/index")"
    if [ -z "$SID" ]; then
      args=(new-session -d -P -F '#{session_id} #{window_id} #{pane_id}'
        -x "$(value "$w/width")" -y "$(value "$w/height")" -c "$(start_dir "$first")")
      name="$(value "$dir/name")"
      out=""
      # Under its name when that is free, in one atomic creation; a number is
      # tmux's own, not a name to ask for.
      case "$name" in *[!0-9]*)
        out="$(t "${args[@]}" -s "$(literal "$name")" -- "$SELF" replay "$first/text" "$first/note" 2>/dev/null)" || out="" ;;
      esac
      # What closing the window may end goes by what was saved, not by who got
      # the name: a `main` outlived its window before the restart.
      [ "$name" != main ] || KIND=main
      [ -n "$out" ] || out="$(t "${args[@]}" -- "$SELF" replay "$first/text" "$first/note")" || return 1
      read -r SID wid last <<<"$out"
      [ "$(t display-message -p -t "$wid" '#{window_index}')" = "$idx" ] ||
        t move-window -d -s "$wid" -t "$SID:$idx" 2>/dev/null
    else
      out="$(t new-window -d -t "$SID:$idx" -P -F '#{window_id} #{pane_id}' -c "$(start_dir "$first")" \
        -- "$SELF" replay "$first/text" "$first/note")" || return 1
      read -r wid last <<<"$out"
    fi
    active=""
    zoomed="$(value "$w/zoomed")"
    for p in "$w"/p[0-9]*; do
      if [ "$p" = "$first" ]; then
        pane="$last"
      else
        # Always the newest pane, so the index order is the saved order.
        last="$(t split-window -d -t "$last" -P -F '#{pane_id}' -c "$(start_dir "$p")" \
          -- "$SELF" replay "$p/text" "$p/note")" || return 1
        t select-layout -t "$wid" tiled >/dev/null 2>&1   # room for the next
        pane="$last"
      fi
      [ "$(value "$p/active")" != 1 ] || active="$pane"
    done
    # From here on each as it comes: the panes and their text are there without
    # it, and a refused layout (another tmux wrote it) leaves them tiled.
    t select-layout -t "$wid" "$(value "$w/layout")" >/dev/null 2>&1
    [ "$(value "$w/auto")" = 1 ] || t rename-window -t "$wid" -- "$(literal "$(value "$w/name")")" 2>/dev/null
    [ -z "$active" ] || t select-pane -t "$active" 2>/dev/null
    [ "$zoomed" != 1 ] || t resize-pane -Z -t "${active:-$wid}" 2>/dev/null
    [ "$(value "$w/active")" != 1 ] || active_window="$wid"
  done
  [ -z "$active_window" ] || t select-window -t "$active_window" 2>/dev/null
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
  [ -d "$dir" ] || return "$NONE"
  [ ! -e "$OPTOUT" ] || return 1
  trap 'abort_build; exit 1' HUP INT TERM
  if readable_snapshot "$dir" && build_session "$dir" &&
    t set-option -t "$SID" @sc-term-id "$key"; then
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
  local text="$1" note="$2" taken="" was="" sh
  # Ctrl-C or Ctrl-\ stops the printing, not the pane; exec resets the trap.
  trap : INT QUIT
  [ ! -r "$text" ] || [ -d "$text" ] || cat -- "$text"
  if [ -r "$note" ] && [ ! -d "$note" ]; then
    { IFS= read -r taken; IFS= read -r was; } <"$note"
  fi
  taken="${taken//[[:cntrl:]]/}"
  was="${was//[[:cntrl:]]/}"
  [ -z "$taken" ] || printf '\033[0m\033[2m-- snapshot of %s%s\033[0m\n' "$taken" "${was:+, was running: $was}"
  sh="${SHELL:-/bin/zsh}"
  [ -x "$sh" ] && [ ! -d "$sh" ] || sh=/bin/zsh
  [ -x "$sh" ] || sh=/bin/sh
  shopt -s execfail
  exec -l "$sh"
  exec -l /bin/sh
}

case "${1:-}" in
  save)    cmd_save ;;
  restore) cmd_restore "${2:-}" ;;
  replay)  cmd_replay "${2:-}" "${3:-}" ;;
  *)       printf 'usage: tmux-snapshot save | restore <id> | replay <text-file> <note-file>\n' >&2; exit 2 ;;
esac
