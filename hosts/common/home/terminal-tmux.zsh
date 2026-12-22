# Terminal.app opens into tmux (sc.features.terminalTmux; appended to ~/.zshrc
# after everything else, by shell.nix).
#
# The first Terminal window creates the tmux session `main`, the one the `tm`
# alias and the phone attach to, so the Option-key splits and pane keys
# (tmux-keys.conf) work from the first keystroke and what runs there outlives
# the window. Every other window gets a session of its own.
#
# A NEW WINDOW NEVER ATTACHES A SESSION THAT ALREADY EXISTS, `main` included.
# Terminal types into a new window's shell whatever the window was opened
# for: a .command file, AppleScript's `do script`, `open -a Terminal
# x.command`. A hook that attached an existing session would deliver that
# text to whatever runs in its active pane (measured with a pane running
# `cat`: it received the command and its trailing `; exit`); for a Claude
# Code session that is a prompt, submitted. In a session this window just
# made, the same text reaches a fresh shell, which is where it was meant to
# go. Creating `main` is one atomic `new-session -d -s main`, so several
# windows opening at once (a login that restores them) cannot end up as
# mirrors of it either. `tm` is how to reach an existing `main`, from a plain
# shell and from inside tmux alike.
#
# A window's own session lives as long as the window, as a plain window's
# shell does: closing the window ends it, unless a client elsewhere is on it.
# Detaching (prefix d) or switching away does not end it: the session stays,
# with whatever runs in it, and this shell becomes a plain prompt. `main` is
# never ended from here. How a closed window is read took two mechanisms.
#
# The shell's own (the fast path): the tmux client loses its tty and exits
# non-zero, or this shell is hung up; then any session of this window's that
# nobody else is attached to is ended. That also covers a lost server,
# `detach-client -P` (which asks for the parent shell to be ended) and
# `detach-client -E` with a command that fails. A suspended client is not an
# end and is left alone.
#
# The tmux server's (the one that can be relied on): see the comment at the
# `set-hook` below. It exists because the first is not enough. On macOS 27.3
# (Terminal 489.11, 2026-12-11) a real window in a session of its own, closed
# by hand with a command still running in its pane, twice left the session
# running with nobody attached; this shell and the client were both gone.
# What this shell does then, it does on a terminal that is going away. With
# the real /usr/bin/login as its parent on a pty it is hung up twice, about
# 100 ms apart; the trap fires before the client returns, after it, or not
# at all; and zsh abandons the function at the first external command run
# on the dead tty (`bad tcgets`, outside the `always` block). That layout
# lost the session about once in 27 closes, a shell killed together with
# its window every time. Why the real windows lost it both times is not
# established, and the server's clean-up does not depend on the answer.
#
# A RESTORED WINDOW GETS ITS PANES BACK (2026-12-22). After a restart plain
# Terminal brought each window back with its text and directory; with tmux in
# between, the server is gone, so each got an empty new session: splits,
# windows, directories and scrollback were lost. Terminal gives a restored
# window the TERM_SESSION_ID it had before (/etc/zshrc_Apple_Terminal, "Resume
# Support"), so the session is tagged with it, a job saves the tagged sessions
# every minute, and `tmux-snapshot restore` builds this window's again before
# anything else is tried (scripts/tmux-snapshot.sh). Terminal keeps deciding
# which windows come back; a window opened for a command has a new id and no
# snapshot, so the rule above and its reasons stand: nothing that existed
# before this window is attached. A restored `main` is made as `main` only
# when there is none, and not while a session carries the id already. Programs
# are not started again. `touch ~/.config/system-config/no-tmux-restore` turns
# saving and restoring off.
#
# WHY A SHELL HOOK AND NOT THE PROFILE'S STARTUP COMMAND. A profile that runs
# tmux as its command has no shell underneath: a tmux that fails to start
# (a broken tmux.conf, a store path mid-switch) closes every new window, and
# there is no prompt left to fix it from. Here the shell is still the
# window's process, so every ending is a prompt or a closed window:
#   - the session cannot be made, or tmux exits non-zero: one line says so,
#     and this is a plain shell;
#   - tmux comes back within two seconds, whatever it reported: plain shell
#     (a session that lasted that long was not a session);
#   - detached: plain shell;
#   - the session ended (its last pane closed): the window's shell exits too,
#     as it would have without tmux.
# The way out for good: `touch ~/.config/system-config/no-terminal-tmux`, or
# turn the toggle off.
#
# Only Terminal.app's own interactive shells: not inside tmux, not over ssh
# (the phone uses `tm` and the agent helpers), not an editor's terminal, not a
# shell started from a window that already had its tmux (the marker below),
# and not without a tty.
# `emulate -L zsh` and `command tmux`: this runs last in the user's own
# ~/.zshrc, so under whatever options and aliases it set. Measured with
# ERR_EXIT (a failed attach ended the shell before the clean-up), KSH_ARRAYS
# (the tmux lookup failed) and an alias named tmux (it was run instead).
_sc_terminal_tmux() {
  emulate -L zsh
  [[ -o interactive && -t 0 && -t 1 ]] || return 0
  [[ ${TERM_PROGRAM:-} == Apple_Terminal ]] || return 0
  [[ -z ${TMUX:-} && -z ${SSH_CONNECTION:-} && -z ${SC_TERMINAL_TMUX_SEEN:-} ]] || return 0
  [[ ! -e ${XDG_CONFIG_HOME:-$HOME/.config}/system-config/no-terminal-tmux ]] || return 0
  (( $+commands[tmux] )) || return 0
  # A shell typed into this window later (after a detach, say) stays a shell.
  export SC_TERMINAL_TMUX_SEEN=1

  local id own=0 hup="" started=$SECONDS rc
  # The id Terminal gives this window, and gives again when it restores it.
  # got: what `tmux-snapshot restore` answered; 4 is "nothing to restore".
  local term=${TERM_SESSION_ID:-} restored="" got=4
  if [[ -n $term ]]; then
    restored="$(command tmux-snapshot restore "$term" 2>/dev/null)"
    got=$?
  fi
  if [[ $got == 0 && $restored == '$'<->' '(main|own) ]]; then
    id=${restored% *}
    [[ $restored != *' own' ]] || own=1
  else
    # A restore that failed names a file saying why: the new pane shows it.
    local -a why=()
    [[ $got != 1 || ! -f $restored ]] || why=(-- $commands[tmux-snapshot] replay $restored)
    if ! id="$(command tmux new-session -d -s main -P -F '#{session_id}' $why 2>/dev/null)" || [[ -z $id ]]; then
      own=1
      if ! id="$(command tmux new-session -d -P -F '#{session_id}' $why 2>/dev/null)" || [[ -z $id ]]; then
        print -u2 -- "terminal: tmux could not make a session; this is a plain shell"
        return 0
      fi
    fi
  fi
  # What `tmux-snapshot save` keeps: the sessions of Terminal windows, by id.
  # Only where there was nothing to restore (a restored one is tagged already):
  # one made in place of a snapshot must not be saved over it.
  [[ $got != 4 || -z $term ]] || command tmux set-option -t "$id" @sc-term-id "$term" 2>/dev/null

  # A closed window is cleaned up by the tmux SERVER, which the window cannot
  # take down with it. The session carries this window's tty and this
  # shell's pid as options, and one hook of the server's (in a slot of its
  # own, so the user's `client-detached` hooks stay) starts a job whenever a
  # client leaves, from whichever session: a window that had switched to
  # `main` is found by its tty all the same. tmux itself hands the job the
  # session watched under the tty that left, this shell's pid and how many
  # were attached at that moment (a job that asked would be told some 50 ms
  # late, by which time somebody may have come or gone: measured).
  #
  # The job waits for this shell to go, looking every second for thirty (in
  # the real windows of 2026-12-11 the shell was gone within 50 ms of its
  # client; the rest is for a slow ~/.zlogout). Shell gone means the window
  # is closed, and the session is ended if nobody else was attached when the
  # client left, nobody is now, and the shell had not said "the owner keeps
  # this" (the option set further down, on a detach and on a suspend). That
  # is the rule of the shell's own attempt, decided by state and not by the
  # clock. A shell that stays is a detach or a client replaced by a command:
  # nothing is ended. Either way the session stops being watched there, so
  # each window gets one decision and nothing stale is left to end a session
  # on the day its tty number is handed to another Terminal window. A job
  # whose server has gone (the pid in TMUX against the one that answers)
  # touches nothing in the next one.
  #
  # A `run-shell -b` job of plain sh, and not tmux's own commands on a timer:
  # an `if-shell -b` job holds the server open until it ends (a
  # `kill-server` followed by a new session met the old server), and the
  # commands of a `run-shell -d` timer were never run when somebody else was
  # attached at the close and left before it fired (a real window,
  # 2026-12-11). The job is the server's own child, is given the server's
  # socket in TMUX and does not delay the server's exit. In it a single `#`
  # is expanded by run-shell when the client leaves and `##` is the job's
  # own `#`, read when it asks; the here-document is quoted because a
  # session id is `$N`; and there is no single quote, which is what lets it
  # sit in tmux's. The path check lets the tmux path sit in the job's double
  # quotes; a tmux at a path it refuses, or a session with a
  # `client-detached` hook of its own, gets the shell's attempt alone.
  #
  # First, for the window that makes `main` as well: this tty is this
  # window's now. A session an earlier window left watched under the same
  # number (its close was never heard of) is an ordinary one from here on,
  # not something for this window's close to end. Should two carry it all
  # the same, the job takes the newest. The options are this hook's own;
  # whoever can set them can already run commands in the server.
  local tm=$commands[tmux] job stale
  for stale in ${(f)"$(command tmux list-sessions -F "#{?#{==:#{@sc-window-tty},$TTY},#{session_id},}" 2>/dev/null)"}; do
    [[ $stale == "$id" ]] || command tmux set-option -u -t "$stale" @sc-window-tty 2>/dev/null
  done
  if (( own )) && [[ $tm =~ '^/[A-Za-z0-9/._+-]+$' ]]; then
    job='T() { "TMUXBIN" -S "${TMUX%%,*}" "$@" 2>/dev/null; }
srv=${TMUX#*,}; srv=${srv%%,*}
s=""
while read -r a b c; do [ -z "$a" ] || { s=$a first=$b p=$c; }; done <<"E"
#{S:#{?#{==:#{@sc-window-tty},#{hook_client}},#{session_id} #{session_attached} #{@sc-window-shell}
,}}
E
[ -n "$s" ] || exit 0
ok=1
case "$first" in ""|*[!0-9]*) ok=0 ;; esac
case "$p" in ""|0|1|*[!0-9]*) ok=0 ;; esac
i=0
while [ "$ok" = 1 ]; do
  now=$(T display-message -p -t "$s" "##{pid} ##{session_attached}/##{@sc-window-detached}") || break
  case "$now" in "$srv "*) now=${now#* } ;; *) exit 0 ;; esac
  case "$now" in */1) break ;; esac
  if ! kill -0 "$p" 2>/dev/null; then
    [ "$first/$now" = 0/0/ ] && T kill-session -t "$s"
    break
  fi
  [ "$i" -lt 30 ] || break
  sleep 1; i=$((i + 1))
done
T set-option -u -t "$s" @sc-window-tty
exit 0'
    command tmux set-option -t "$id" @sc-window-tty "$TTY" \; \
      set-option -t "$id" @sc-window-shell $$ \; \
      set-hook -g 'client-detached[4217]' "run-shell -b '${job//TMUXBIN/$tm}'" 2>/dev/null
  fi

  # Trapped so that a hangup sent to this shell does not end it before the
  # clean-up below, and left in place until the function returns (`emulate
  # -L` makes it local): under a parent that dies of the hangup, this shell
  # is sent its own one a moment AFTER the client has gone (measured: with
  # the trap already lifted the shell died between the two lines below it
  # and the session stayed).
  trap 'hup=1' HUP
  # The `always` block is for the layout Terminal has, `login` leading the
  # tty's session: when that parent dies of the hangup the tty is revoked,
  # zsh cannot read its settings back as the client returns ("bad tcgets"),
  # and that error would abandon this function here, before the clean-up
  # (measured: the session stayed). Clearing it lets the function go on.
  {
    command tmux attach-session -t "$id"
  } always {
    rc=$?
    (( TRY_BLOCK_ERROR = 0 ))
  }

  # A suspended client (prefix C-z, a default key) has not ended: zsh reports
  # 128 plus the stop signal and keeps it as a job, and tmux no longer counts
  # it as attached. Leave the session alone (measured before this test: it
  # was ended, with whatever ran in it); `fg` returns to it.
  if [[ -z $hup ]] && (( rc > 128 )) && [[ ${signals[rc-127]:-} == (TSTP|STOP|TTIN|TTOU) ]]; then
    # This function ends here and cannot tell a later detach from a close,
    # so the session is the owner's to end from now on: marked as a detach
    # is, which is also what makes the server stand down.
    (( ! own )) || command tmux set-option -t "$id" @sc-window-detached 1 2>/dev/null
    return 0
  fi

  if [[ -n $hup ]] || (( rc != 0 )); then
    if (( own )) && [[ "$(command tmux display-message -p -t "$id" '#{session_attached}' 2>/dev/null)" == 0 ]]; then
      command tmux kill-session -t "$id" 2>/dev/null
    fi
    [[ -z $hup ]] || exit 0
    if (( SECONDS - started < 2 )); then
      print -u2 -- "terminal: tmux did not start (status $rc); this is a plain shell"
    else
      print -u2 -- "terminal: tmux ended with status $rc; this is a plain shell"
    fi
    return 0
  fi
  # The client came back clean on a terminal that is still there: a detach
  # (or the session's own end, where this fails and nothing is lost). Said
  # at once, so that closing the window a moment later does not read as the
  # close of an attached window.
  if (( own )); then
    command tmux set-option -t "$id" @sc-window-detached 1 2>/dev/null
  fi
  (( SECONDS - started >= 2 )) || return 0
  command tmux has-session -t "$id" 2>/dev/null && return 0
  exit 0
}
_sc_terminal_tmux
unfunction _sc_terminal_tmux 2>/dev/null
