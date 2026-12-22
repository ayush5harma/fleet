#!/usr/bin/env bash
# Guide the privacy grant this Mac's enabled features need, and check it.
#
#   grant-fda           list the folders and why, say how to grant only those,
#                       open the pane
#   grant-fda --check   ask macOS about each one; exit 1 when one is refused.
#                       Run it in a terminal: without one, folders macOS may
#                       raise a dialog for are not opened.
#
# macOS does NOT allow granting it programmatically — TCC requires a manual,
# per-app click by design (no script, `defaults`, or self-installed profile can
# do it on a non-MDM Mac). The folders come from scripts/lib/disk-access.sh.
# Both forms answer for the terminal they are run in, so run them in the one
# you use for nix-switch.

set -uo pipefail

check=0
case "${1:-}" in
  "") ;;
  --check) check=1 ;;
  -h | --help) echo "usage: grant-fda [--check]"; exit 0 ;;
  *) echo "usage: grant-fda [--check]" >&2; exit 2 ;;
esac

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/disk-access.sh"
unset _LIBDIR
sc_load_paths

TAB="$(printf '\t')"

if [ "$check" -eq 1 ]; then
  refused=0; n=0
  while IFS="$TAB" read -r state _ folder _ what; do
    n=$((n + 1))
    case "$state" in
      readable) note="" ;;
      absent) note="   (not there yet, so nothing to allow)" ;;
      refused) note="   ($what)"; refused=1 ;;
      unanswered) note="   (no answer: a macOS prompt may be waiting)" ;;
      unknown) note="   (macOS gave another error; not a refusal it can tell)" ;;
      unchecked) state="not checked"; note="   (no terminal to answer a prompt, or an earlier one did not answer)" ;;
      unproven) state="cannot tell"; note="   (Reduce Motion needs the whole grant; no read can prove a folder grant)" ;;
    esac
    printf '  %-11s %s%s\n' "$state" "$(da_short "$folder")" "$note"
  done < <(da_survey)
  [ "$n" -gt 0 ] || echo "  This Mac's enabled features need no protected folder."
  exit "$refused"
fi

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

rows="$(da_rows)"
if [ -z "$rows" ]; then
  echo "This Mac's enabled features need no protected folder."
else
  echo "Grant $app access to the folders this Mac's enabled features read or write:"
  while IFS="$TAB" read -r _ _ _ _ folder who what; do
    gone=""; [ -e "$folder" ] || gone="   (not there yet: skip it)"
    printf '  %s  for %s; without it: %s%s\n' "$(da_short "$folder")" "$who" "$what" "$gone"
  done <<< "$rows"
  echo
  echo "macOS 27.3 or later is reported to let you grant only these: open Full Disk Access,"
  echo "remove $app if it is listed, add it again with +, pick \"Choose Folder\" and add"
  echo "each folder above. It is then listed under Files & Folders."
  echo "If a folder grant does not work, grant the whole of Full Disk Access (turn $app"
  echo "on); that is also the way on older macOS."
  echo "macOS quits the terminal when its grant changes: reopen it."
  case "$rows" in
    *"${TAB}whole${TAB}"*)
      echo "Reduce Motion needs the whole grant: a switch refused it stops at"
      echo "\"Could not write domain com.apple.universalaccess\"." ;;
  esac
  echo "Then: grant-fda --check"
fi
open "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
