#!/usr/bin/env bash
# safari-open: open URLs as tabs in the EXISTING Safari window, never a new one.
#
# The standing rule for a Claude session that has something to show the user
# (claude-rules/safari-tabs.md): the page lands in the window the user is
# already working in, as a tab at the end, in the profile that window belongs
# to. Plain `open <url>` and the native `safari` MCP both fail that rule --
# `open` picks a window on its own and can spawn one, and safaridriver's MCP
# drives its OWN automation window with no logins and no profile (measured
# 2026-09-02). AppleScript's `make new tab` in the
# front window is the one path that lands exactly where a person is looking.
#
# Tab groups: NOT possible programmatically on Safari 27. There is no
# AppleScript class (sdef has no "tab group"), no WebDriver or WebExtension
# API, and UI scripting of File > New Empty Tab Group misfires -- measured
# 2026-09-07: the group was not created and the typed name went into the
# Start Page's search field, opening a Google search instead. So the
# per-session group the user wants is theirs to make once; this script keeps
# a session's tabs CONTIGUOUS at the end of the window so the group is one
# drag, and names the tabs' origin in the log.
#
# Usage:
#   safari-open [--background] [--profile <name>] <url> [<url> ...]
#     --background   open without switching to the new tab
#     --profile      when NO Safari window exists, create the first one through
#                    Safari's own "New <name> Window" menu entry (Personal, Work,
#                    ...), so the tabs land in that profile. With a window
#                    already open, the FRONT window is used: AppleScript cannot
#                    tell which profile a window belongs to.
# Exit 0 = every URL opened; the tab count and the window name are printed.
set -uo pipefail

BACKGROUND=0
PROFILE=""
URLS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --background) BACKGROUND=1; shift ;;
    --profile)    [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "safari-open: --profile needs a value" >&2; exit 2; }; PROFILE="${2:-}"; shift 2 ;;
    --help|-h)    awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --*)          echo "safari-open: unknown flag: $1" >&2; exit 2 ;;
    *)            URLS+=("$1"); shift ;;
  esac
done
[ "${#URLS[@]}" -gt 0 ] || { echo "usage: safari-open [--background] [--profile <name>] <url>..." >&2; exit 2; }
for u in "${URLS[@]}"; do
  case "$u" in http://*|https://*|file://*|about:*) ;; *) echo "safari-open: not a URL: $u" >&2; exit 2 ;; esac
done

# Safari must be running for `make new tab`; `open -a` without a URL only
# launches it (a window follows from its own "new window at start" setting).
if ! pgrep -xq Safari; then
  open -a Safari
  for _ in $(seq 1 50); do pgrep -xq Safari && break; sleep 0.2; done
fi

# No window at all (Safari running but everything closed): make the first one
# through the profile's own menu entry when asked, else Safari's plain new
# window, so the tabs never land in a window the user cannot see.
have_window() { [ "$(osascript -e 'tell application "Safari" to count of windows' 2>/dev/null || echo 0)" -gt 0 ]; }
if ! have_window; then
  if [ -n "$PROFILE" ]; then
    # The profile name is an argument, not AppleScript source (2026-12-13): a
    # quote in it would end the string and run as script.
    osascript -e 'on run argv' -e 'tell application "Safari" to activate' \
      -e 'tell application "System Events" to tell process "Safari" to click menu item ("New " & (item 1 of argv) & " Window") of menu "File" of menu bar item "File" of menu bar 1' \
      -e 'end run' "$PROFILE" >/dev/null 2>&1 \
      || echo "safari-open: no \"New $PROFILE Window\" menu entry — using Safari's default window" >&2
  fi
  have_window || osascript -e 'tell application "Safari" to make new document' >/dev/null 2>&1
  for _ in $(seq 1 25); do have_window && break; sleep 0.2; done
  have_window || { echo "safari-open: Safari has no window to open into" >&2; exit 1; }
fi

# One AppleScript call for all URLs: each becomes a tab at the END of the
# front window (contiguous, in the given order); the last one is shown unless
# --background. The window is left where it is: showing is not stealing focus.
script='tell application "Safari"
  tell window 1
    set opened to 0
    repeat with u in argv
      set t to make new tab at end of tabs with properties {URL:(u as text)}
      set opened to opened + 1
    end repeat
    if (background is 0) and (opened > 0) then set current tab to t
    return {opened, name, count of tabs}
  end tell
end tell'
result=$(osascript -e "on run argv" -e "set background to ${BACKGROUND}" -e "$script" -e "end run" "${URLS[@]}" 2>&1) || {
  echo "safari-open: Safari refused: $result" >&2; exit 1; }
IFS=', ' read -r opened wname total <<< "$result"
echo "opened $opened tab(s) at the end of the front Safari window (${wname:-untitled}; $total tabs)"
