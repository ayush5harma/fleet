#!/usr/bin/env bash
# Open the Full Disk Access pane so you can grant it to your terminal / IDE.
#
# macOS does NOT allow granting Full Disk Access programmatically — TCC requires
# a manual, per-app toggle by design (no script, `defaults`, or self-installed
# profile can do it on a non-MDM Mac). This just jumps you straight to the right
# pane and names the app to enable. Run it from the terminal you use for
# nix-switch, toggle that app on, then re-run nix-switch.

set -uo pipefail

case "${1:-}" in
  "") ;;
  -h|--help) echo "Usage: grant-fda    open the Full Disk Access list in System Settings and say what to add"; exit 0 ;;
  *) echo "grant-fda: unknown argument: $1 (it takes none)" >&2; exit 2 ;;
esac

# $TERM_PROGRAM (exported by the terminal) tells us which app to enable.
app="${TERM_PROGRAM:-}"
case "$app" in
  Apple_Terminal) app="Terminal" ;;
  iTerm.app)      app="iTerm" ;;
  vscode)         app="Visual Studio Code (look for 'Code')" ;;
  WarpTerminal)   app="Warp" ;;
  WezTerm)        app="WezTerm" ;;
  tmux)           app="your terminal app (you're inside tmux — enable the real terminal)" ;;
  "")             app="the terminal/IDE you run nix-switch from" ;;
esac

echo "Grant Full Disk Access to: $app"
echo "Toggle it ON in the list that's opening, then re-run nix-switch."
open "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
