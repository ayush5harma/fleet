# Terminal and tmux

With `sc.features.terminalTmux` on (both shipped roles turn it on), a new
Terminal.app window opens straight into tmux. The first window makes the
session `main`; every later window gets a session of its own. The tmux
configuration and the keys below are deployed only when `terminalTmux` or
`remoteShell` is on. The keys need no prefix but need Option sent as Meta:
the Terminal profile the flake installs (`terminalProfile`) does that, and with
a profile of your own you turn on "Use Option as Meta key" in it.
`touch ~/.config/system-config/no-terminal-tmux` turns the behaviour off on
one Mac without a switch.

| Keys | Effect |
| --- | --- |
| Option + `\` or Option + Shift + `\` (the `\|` key) | Split right (side by side), in the pane's directory |
| Option + `-` | Split below |
| Option + `h` `j` `k` `l` | Move focus left, down, up, right |
| Option + Shift + `h` `j` `k` `l` | Resize the pane by five cells |
| Option + `z` | Zoom the pane to the whole window; again to restore |
| Option + `w` | Close the pane (asks y/n); whatever runs in it ends |
| Option + `c` | New tmux window in the pane's directory |
| Option + Shift + `]` or `[` | Next or previous tmux window |
| Option + `1` to `9` | Jump to a tmux window by number |
| Option + `s` | Pick a pane: every pane of every session with its state and title, type to filter, Enter goes there (tmux's own tree where `fzf` is not installed). zsh loses its own Option + `s` (spell-word) inside tmux |
| Option + `a` | Go to the next pane that needs you, in any session; says so when there is none. zsh loses its own Option + `a` (accept-and-hold) inside tmux |
| Option + `=` | Make the window's panes the same size (tiled). Not Option + `t`: Claude Code uses it for thinking |
| Ctrl-b `d` | Detach: back to a plain shell, everything keeps running |
| Ctrl-b `[` | Scroll and copy mode (`q` leaves); a mouse drag copies to the clipboard |
| Ctrl-b `&` | Close the tmux window and all its panes (asks y/n) |
| Ctrl-b `?` | List every key binding |
| Cmd + `W`, Cmd + `Q` | Close the Terminal window, quit Terminal |
| `tm` | Go to `main` from any shell or pane, creating it if needed |
| Shift + Return, or Option + Return | A new line in a Claude Code prompt. Read on Terminal 489.11 (macOS 27.3) with the flake's profile, which sends Option as Meta: both keys send Escape then Return, and Return alone does not. Not read with that setting off |
| Ctrl + `J`, or `\` then Enter | The same, in any terminal and any profile |

The stock tmux keys still work behind the prefix (Ctrl-b `%` and `"` split,
`x` closes a pane, `z` zooms, Ctrl-b Option + arrows resize).

## Telling panes and tabs apart

Each pane has a line above it with its number, its title (Claude Code names it
after the conversation) and, for a Claude Code session, what it is doing:

| Word | Meaning | Set when |
| --- | --- | --- |
| `working` (blue) | A turn is running | You send a prompt; also when the tool calls you were asked about have run |
| `needs you` (amber, and an amber border) | Claude Code is waiting for an answer | A permission prompt or a question, or a turn an API error ended. A finished pane stays `done`: the idle notice a minute later rings the bell and changes no word, unless the pane still says `working`, which means the turn ended without finishing |
| `done` (green) | The turn ended | Claude Code stops |
| none | No session, a new or cleared one, or one you interrupted | |

The bottom line shows `session@host` on the left, and on the right how many
panes of all sessions need you, are working or are done, then the date and
time; a client under 80 columns gets the time alone, so that the window list
stays. A
Terminal tab is titled `session · pane title`, with the number of tmux windows
when there is more than one. The titles come from the flake's Terminal profile;
a profile of your own may still show the running command.

The states come from Claude Code's hooks (`tmux-pane-state`), so nothing polls.
What they do not cover:

- A permission prompt you allow keeps `needs you` until it has run, together
  with any other calls Claude made in the same step: Claude Code has no event
  for the answer itself, and names no call in its permission request. So the
  pane goes back to `working` when that whole batch of the asking thread (the
  session or one of its subagents) is over, never while a prompt of it is open.
  A subagent that is still asking keeps the pane at `needs you` even after the
  session's own turn has ended.
- A question that is not a permission request (an MCP server's own form) keeps
  `needs you` until the turn ends. In bypass mode only questions and plans to
  approve are marked at once; any other prompt that shows there is marked by
  Claude Code's notice a few seconds later.
- Background sessions (`claude --bg`, `claude agents`) get no pane in their
  hooks and mark nothing, also while you are attached to one. `claude -p` run
  by a session in a pane leaves that pane's word alone.
- Codex, agy and other programs set no state. A Claude Code session killed
  without a chance to end (`kill -9`) leaves its last word on the pane.

In a small pane the Claude Code status line is one row: model and effort,
context used and the current plan step. A rate-limit window that has turned
yellow or red (from 60%), and the `direct` bytes figure likewise, are always
shown, ahead of the step, on a second row where the first has no room; the calm
windows and the fleet's word follow if the pane is wide enough. Small means
under 30 rows, or under 40 in a window with more than one pane; a zoomed pane
counts as the only one. Claude Code redraws it at its next update, not at the
moment you zoom or resize. `SC_STATUSLINE_FULL=1` in the environment Claude
Code is started from keeps the full block at every size.

## What closing Terminal does to running work

The tmux server is a background process of its own and it stays up with no
window attached. With `sc.features.remoteShell` on, a launchd agent starts it
at login; without it, the first Terminal window starts it. What survives
depends on which session the window showed:

| Action | `main` | A later window's own session |
| --- | --- | --- |
| Close the window, or quit Terminal | Keeps running in the background; `tm` returns to it | Ends, with everything in its panes, unless somebody else is attached to it at that moment: then it is theirs and stays. The tmux server ends it once the window's shell has gone, also when the window had moved to `main` with `tm`. A session whose client was suspended (prefix Ctrl-z) is kept from then on, as a detached one is. Left to the window's own shell, which a closing terminal can cut short: a session given a `client-detached` hook of its own, a `set-hook -g client-detached` without an index in your own tmux.conf (it wipes the server's hook until the next window opens), a shell that takes more than thirty seconds to exit, a tmux at a path with unusual characters. `tmux ls` shows a session left behind |
| Detach (Ctrl-b `d`) | Keeps running | Keeps running, also after that window is closed: from then on it is an ordinary session (`tmux ls` lists it, `tmux kill-session -t NAME` ends it) |
| `exit` in the last pane, or Option + `w` on it | Ends | Ends |
| Log out, restart, shut down | Ends; rebuilt when Terminal restores its window (below) | Ends; rebuilt when Terminal restores its window (below) |

So long-running work belongs in `main`, or in a session you name yourself
(`tmux new -s NAME` from a plain shell, `tmux attach -t NAME` to return).
Terminal's own "ask before closing" prompt still appears for a window with
tmux in it; it is the one warning before a later window's session ends. A
sleeping Mac pauses every pane; `caffeinate -i <command>` keeps it awake for
one command.

For macOS privacy, a Claude Code session started in a pane by the launchers
answers to the one "Claude Code" entry in System Settings (a first prompt per
service, answered once). A command typed by hand in a pane, and the other
agent CLIs there, answer to the tmux binary, not to Terminal, so Terminal's
Full Disk Access does not cover them.

A grant given to "Claude Code" carries to later versions, but a session that
was already running when Claude Code updated itself can lose its grants; until
that is solved, restart it. Running each version from a bundle of its own is an
experiment meant to fix this, and it is off by default: on macOS 27.4
(2026-12-23) such a bundle had worked, and 74 minutes after it was built, with
Claude Code updated in between, macOS killed it and showed a "damaged, move to
Trash" dialog. The cause is not established. `touch
~/.config/system-config/claude-bundles` turns the experiment on at that risk,
and `~/.config/system-config/no-claude-bundles` wins over it.

## What comes back after a restart

Terminal still decides which windows come back (macOS's window restoration),
and each restored window gets its own panes back. Terminal hands a restored
window the `TERM_SESSION_ID` it had before. The window's session is tagged with
that id, a launchd agent (`tmux-snapshot save`) writes each tagged session down
once a minute, and the shell hook rebuilds it (`tmux-snapshot restore`) before
it would make a new session.

- **Comes back:** the tmux windows, their splits and names, zoom, the active
  pane, each pane's directory and its last 2000 lines of text, then one line
  saying when that text was taken and what was running. For Claude Code that is
  `claude --resume <id>` where its session registry names the conversation, and
  the command line that ran where it does not. A session you renamed gets its
  name back when the name is free, and a restored pane ends in your
  `default-command` when your tmux has one.
- **Does not come back:** running programs. Nothing is started again, and what
  changed in the last minute before the restart can be missing.
- **Only Terminal windows' sessions.** A session you made yourself
  (`tmux new -s NAME`, `claude-session`) is not saved.
- **`main`** is saved as the session of the window that made it: close that
  window for good and no other window rebuilds it. If another window makes
  `main` first after a restart, the restored one comes back under a number.
  It still outlives its window, but the name is lost (`tmux rename-session`
  puts it back once the other has ended).
- **A window that does not get its snapshot** (reopened while its session is
  still alive, the opt-out file in place, or a rebuild that failed) gets a new
  session, and that session is not saved until its window is reopened, so the
  snapshot stays as it was. A failed rebuild says so in the pane and names the
  folder.
- **The text is on disk**, under
  `~/.local/state/system-config/tmux-windows`, readable by you only, with
  whatever was printed in a pane in it. The every-minute job deletes a snapshot
  14 days after its last save, so this needs the toggle on: **turning
  `terminalTmux` off leaves the folder**, delete it yourself. A long shutdown
  does not cost you what was open: when the job runs again after a gap (the Mac
  off, asleep or logged out), whatever it saved on its last run starts its 14
  days again. A window closed before then ages by the calendar.
  `touch ~/.config/system-config/no-tmux-restore` stops saving and restoring;
  old snapshots are still deleted.
- **The job sees** `xdg.stateHome` and `xdg.configHome` as Home Manager sets
  them. It does not see what only your shell exports: with a `TMUX_TMPDIR` set
  there, it finds no tmux server and saves nothing.
