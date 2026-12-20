<!-- BEGIN safari-background (one source for Claude Code, Codex and agy: agent-rules/safari-background.md in system-config) -->
# Safari without interrupting the owner (every agent, both Macs)

The owner keeps working in Safari while agents run. Any agent that drives
Safari through the `claude-safari` MCP (the `claude_safari_*` tools, extension
0.43 or later) follows these rules, whichever CLI it runs in.

- Work only in tabs you opened. Open each with `claude_safari_navigate`
  `{ "url": ..., "newTab": true, "active": false }`: it lands as a background
  tab in the owner's current window and profile (the extension's default
  routing), and the answer carries its `tabId`. Do not name a `profile` or a
  `windowId` unless the task says to.
- Pin every later call by that `tabId`: read, click, fill, eval, upload,
  navigate. A call without a `tabId` acts on the tab the owner is looking at.
- Never change the tab or window the owner is looking at: no `active: true`,
  no navigating a tab that is showing, no `force: true`.
- Never screenshot a tab that is showing: that is the owner's screen.
  `claude_safari_screenshot` refuses a background tab by itself; read a
  background tab with `claude_safari_read`, or measure it with
  `claude_safari_eval`.
- Never bring Safari forward: no `open <url>`, no AppleScript `activate` or
  `make new document`, no System Events keystrokes or clicks into Safari while
  the owner works. Showing the owner a page is a different job, done only when
  asked (Claude Code: `safari-open`).
- Close only the tabs you opened, when the work is done, by exact URL and only
  if `claude_safari_tabs` shows no other tab with that URL:
  `osascript -e 'tell application "Safari" to close (every tab of every window whose URL is "<url>")'`
  (a close does not bring Safari forward). The bridge has no close tool; name
  in the reply any tab you could not close.
- A `tabId` lasts until the bridge restarts. On "no longer polling", run
  `claude_safari_tabs` again and find your tab by its URL.

## A dedicated run

A background tab is `visibilityState: "hidden"`, and so is a window on
another Space or behind the owner's window; the last two are throttled as
well (measured 2026-09-26: a 100 ms timer ticked 6 times in 5 s instead of
48, requestAnimationFrame once instead of ~300). The employer's device sessions
stalled at "Opening session" in a background tab. When a task needs the page
to actually be visible (live device streams, video, anything gated on
`visibilityState`):

- Run `agent-screen up <url>`. It opens the URL in a new Safari window on a
  virtual display of its own (AgenticScreens, one helper process per session)
  that the owner does not look at (visible, 50 ticks, 310 frames; focus stays
  where it was) and prints `session=`, `window_id=`, `tab_id=` and `url=`.
  This is the one sanctioned exception to "no `make new document`". Exit 3
  means the tool or virtual displays are unavailable on this Mac: use a
  background tab instead. Exit 4 means all four agent screens are in use:
  wait, do not force it.
- Several agents (Claude, Codex, agy) may run at once, each with its own
  session and screen. Export `AGENT_SCREEN_SESSION` from the `session=` line
  (or pass `--session <id>`) for every later `agent-screen` call, and never
  touch another session's window or screen.
- Pin every `claude_safari_*` call to the printed `tab_id`; do not look the
  tab up by URL, since two sessions may have the same one open. Only if the
  bridge says that id is no longer polling (or `tab_id=` came back empty),
  re-list with `claude_safari_tabs` and pick the tab by its window, not its
  URL. Screenshots of it are fine: it is not the owner's screen. Drive it
  through the `claude_safari_*` tools whenever that MCP is available.
  Without it, AppleScript is the fallback, always addressed by the recorded
  id: `do JavaScript "..." in current tab of window id <window_id>`, never
  by window name or index.
- `agent-screen peek` shows the owner a floating picture-in-picture of the
  screen when they ask to watch; `agent-screen peek off` hides it. It is built
  in (no licence). The owner can double-click it to enter input mode (clicks,
  drags, scrolls and typing go to the agent window; Esc or another
  double-click leaves) or Cmd+click it to forward one click without entering
  input mode: the lightweight way to intervene. While Safari is in the
  background a forwarded click carries Command, so a click on a link opens it
  in a new background tab instead of navigating; for a link, the owner follows
  it with `agent-attach`.
- Sessions are recorded (an mp4 with a timeline beside it, in the agent screen
  recordings folder of this host's artifacts folder), never while the owner
  holds the window between `attach` and `detach`: nothing typed there is
  captured. Up to four screens run at once.
- Blocked on something only the owner can do (a login, a 2FA code, a
  captcha, a decision): do NOT tear down or give up. Run
  `agent-screen need "<one line: what and why>"` (peek on, a notification),
  then `agent-screen wait-owner` (default 900 s). For a click or two the
  owner Cmd+clicks in the picture-in-picture and then runs
  `agent-screen resume`; for real work (typing, a long form) they run
  `agent-attach`, which brings the window onto their display, and
  `agent-detach` when done (aliases of `agent-screen attach` / `detach`,
  which pick the session waiting on them). Exit 0 means released: re-read
  the page and continue. Exit 5 means nobody came: report what was needed,
  then `down`.
- Run `agent-screen down` in every exit path, success or failure: while the
  window exists it is Safari's front window, so a Dock click on Safari lands
  the owner in it. It closes only the session's recorded window id, then
  finishes the recording and releases that session's screen and no other.
  Report the results and anything `down` could not close, and tell the owner how to step in next
  time: Cmd+click in the picture-in-picture (`agent-peek`) for a quick
  click, `agent-attach` / `agent-detach` to take the window over and hand it
  back, `agent-list` to see every run.
- Upload a file into a page with `claude_safari_upload` and `files: [{"path": "/abs/file"}]`:
  the bridge reads it (under ~/Downloads, ~/Desktop, ~/Documents, ~/Github,
  ~/.cache/system-config or the temp dir; never credentials; 24 MB), so the
  bytes never pass through the model. Measured 2026-09-26: a 20 MB APK in 1 s.
- A live device session in a device cloud (a remote device stream, with or
  without an accessibility scan) is always a dedicated run: the whole task -- session, app, scan, report -- happens in the agent
  window, and the answer is the report URL and its findings.
- In-app pop-ups (an Android "built for an older version" dialog, a
  permission prompt inside the app) are part of the app under test: dismiss
  them by tapping on the device stream as a user would, unless the task says
  to scan them.
- Otherwise stay with background tabs.
<!-- END safari-background -->
