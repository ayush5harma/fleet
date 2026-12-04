# Safari from a session (every repo, both Macs)

Rules for a Claude Code session that has a page to show, or a browser to
drive, on this fleet. Measured 2026-09-07 on Safari 27; the mechanisms are
`scripts/safari-open.sh` and `.claude/rules/safari.md` in system-config; the
extension and its bridge are the public claude-for-safari repo, pinned there
as a flake input.

- To SHOW the user a page (only when they asked to see it), run
  `safari-open <url> [<url>...]`: it opens each
  URL as a tab at the end of the existing front Safari window, in whatever
  profile that window belongs to, and never opens a new window. Do not use
  `open <url>` (it picks a window on its own and can spawn one), do not use
  AppleScript `make new document`, and do not use `safari-cleanroom`'s
  `create_tab` for this: that server is a WebDriver session with its own
  automation window, no logins and no profile.
- To READ or drive a page AS THE USER, with their logins, use the
  `claude-safari` MCP (the extension bridge; the default since 2026-09-09),
  and do it WITHOUT INTERRUPTING THEM (2026-09-26): background tabs you open
  yourself, every call pinned by `tabId`, never the tab they are looking at.
  The full rule is `safari-background.md` beside this file, the same text
  Codex and agy get (one source: `agent-rules/safari-background.md` in
  system-config). `safari-open` is only for a tab meant for the owner to
  see. Never open a second window. Only when a run must be logged out, or
  needs network or console capture, dialogs or emulation, use
  `safari-cleanroom` (Safari's own `safaridriver --mcp`, a WebDriver window of
  its own) and say so. Profile-exact page scripting without the extension is
  AppleScript (the table in `.claude/rules/safari.md`).
- Tab groups cannot be created or named programmatically on Safari 27: no
  AppleScript class, no WebDriver or WebExtension API, and UI scripting of
  File > New Empty Tab Group misfired (the typed name landed in the Start
  Page's search field). So the per-session tab group the user wants is one
  drag for them: keep a session's tabs contiguous at the end of the window
  (safari-open does), and say in the reply which tabs the session opened and
  the session's name (`claude agents --json` shows it) so the group can be
  named after it.
- Sessions get a placeholder name at launch (claude-launch: the prompt's first
  words, else repo@branch) and are retitled automatically from their content
  (claude-session-title); a `/rename` always wins and is never overridden.
  Suggest `/rename <name>` once, in one line, only for a user who wants a
  specific name.
