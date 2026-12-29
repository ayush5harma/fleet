#!/usr/bin/env bash
# Guide the privacy grant this Mac's enabled features need, and check it.
#
#   grant-fda           list the folders and why, say how to grant only those,
#                       open the pane
#   grant-fda --check   ask macOS about each one. Run it in a terminal:
#                       without one, the folders macOS may raise a dialog for
#                       are not opened. Exit 0 every needed one is readable or
#                       absent; 1 at least one is refused; 2 none is refused
#                       but one could not be told (no answer, not checked, an
#                       error that is not a refusal, or Reduce Motion, which
#                       only the whole grant proves).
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
  -h | --help) echo "Usage: grant-fda [--check]   (--check exits 0 readable, 1 refused, 2 could not be told)"; exit 0 ;;
  # 64, not the 2 other commands use for a bad argument: here 2 already means
  # "could not be told", and a caller must be able to tell the two apart.
  *) echo "grant-fda: unknown argument: $1 (usage: grant-fda [--check])" >&2; exit 64 ;;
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
# shellcheck disable=SC1091
. "$_LIBDIR/identity.sh"
unset _LIBDIR
sc_load_paths

TAB="$(printf '\t')"

if [ "$check" -eq 1 ]; then
  if da_full_grant; then echo "The whole of Full Disk Access is granted to this terminal."; fi
  out="$(da_survey)"
  n=0; untold=""
  # Labels, not paths: a check's output gets pasted and logged. The guide
  # (no flag) is what prints the paths.
  while IFS="$TAB" read -r state _ _ label _ what; do
    [ -n "$state" ] || continue
    n=$((n + 1))
    case "$state" in
      readable) note="" ;;
      absent) note="   (not there yet, so nothing to allow)" ;;
      refused) note="   ($what)" ;;
      unanswered) note="   (no answer: a macOS prompt may be waiting)" ;;
      unknown) note="   (macOS gave another error; not a refusal it can tell)" ;;
      unchecked) state="not checked"; note="   (no terminal to answer a prompt, or an earlier one did not answer)" ;;
      unproven) state="cannot tell"; note="   (Reduce Motion needs the whole grant; no read can prove a folder grant)" ;;
    esac
    case "$state" in readable | absent | refused) ;; *) untold="${untold:+$untold, }$label" ;; esac
    printf '  %-11s %s%s\n' "$state" "$label" "$note"
  done <<< "$out"
  [ "$n" -gt 0 ] || echo "  This Mac's enabled features need no protected folder."
  _da_verdict <<< "$out"; rc=$?
  case "$rc" in
    1) echo "grant-fda lists the folders to allow." ;;
    2) echo "Could not be told: $untold (each line above says why)." ;;
  esac
  exit "$rc"
fi

# $TERM_PROGRAM (exported by the terminal) tells us which app to enable.
app="${TERM_PROGRAM:-}"
case "$app" in
  Apple_Terminal) app="Terminal" ;;
  iTerm.app)      app="iTerm" ;;
  vscode)         app="Visual Studio Code (look for 'Code')" ;;
  WarpTerminal)   app="Warp" ;;
  WezTerm)        app="WezTerm" ;;
  tmux)           app="your terminal app" ;;
  "")             app="the terminal/IDE you run nix-switch from" ;;
esac

# In a tmux pane macOS holds the tmux server answerable, never the terminal
# around it (docs/permissions.md), so the terminal is the wrong app to name.
# This guide used to name it all the same ("you're inside tmux -- enable the
# real terminal"): on 2026-12-29 the owner did exactly that on a Mac where
# every Terminal window opens into tmux, typed the switch in a pane again and
# got the same refusals. What can be granted from a pane is the tmux app of
# sc.features.identities, where this Mac has it; without it the way is the
# plain shell.
pane=0; quits="macOS quits the terminal when its grant changes: reopen it."
if [ -n "${TMUX:-}" ] || [ "${TERM_PROGRAM:-}" = tmux ]; then
  pane=1
  echo "This shell is a tmux pane. macOS holds tmux answerable for what runs in a pane,"
  echo "never the terminal around it: a grant to the terminal does not reach a command"
  echo "typed here, a switch included."
  tmux_app="$(sc_identity_app tmux 2>/dev/null)" || tmux_app=""
  if [ -n "$tmux_app" ] && [ -d "$tmux_app" ]; then
    app="the tmux app ($tmux_app)"
    quits="\`privacy grant tmux --open\` has the steps for the app. \`privacy status\` says whether the running tmux server is inside it: one started before the app answers as before until it next starts."
    echo "This Mac has an app for tmux, so that is what to allow, once."
  else
    echo "tmux itself is a file in the Nix store that the next rebuild replaces, so"
    echo "nothing granted to it lasts. Either:"
    echo "  - detach (prefix, d) and run nix-switch from the plain shell, where the"
    echo "    terminal's grant applies. The rest of this guide is for that terminal;"
    if [ -n "$tmux_app" ]; then
      echo "  - or wait for the tmux app this Mac declares: it is not installed yet, the"
      echo "    next nix-switch installs it and \`privacy status\` says why it has not."
    else
      echo "  - or set sc.features.identities = true: tmux then has an app of its own,"
      echo "    allowed once and kept across rebuilds (docs/permissions.md)."
    fi
  fi
  echo
fi

rows="$(da_rows)"
if [ -z "$rows" ]; then
  echo "This Mac's enabled features need no protected folder."
else
  echo "Grant $app access to the folders this Mac's enabled features read or write:"
  while IFS="$TAB" read -r _ _ _ _ folder _ who what; do
    gone=""; ! da_absent "$folder" || gone="   (not there yet: skip it)"
    printf '  %s  for %s; without it: %s%s\n' "$(da_short "$folder")" "$who" "$what" "$gone"
  done <<< "$rows"
  echo
  echo "macOS 27.3 or later is reported to let you grant only these: open Full Disk Access,"
  echo "remove $app if it is listed, add it again with +, pick \"Choose Folder\" and add"
  echo "each folder above. It is then listed under Files & Folders."
  echo "If a folder grant does not work, grant the whole of Full Disk Access (turn $app"
  echo "on); that is also the way on older macOS."
  echo "$quits"
  case "$rows" in
    *"${TAB}whole${TAB}"*)
      echo "Reduce Motion needs the whole grant: a switch refused it stops at"
      echo "\"Could not write domain com.apple.universalaccess\"." ;;
  esac
  if [ "$pane" -eq 1 ]; then echo "Then, in the shell the switch will be typed in: grant-fda --check"
  else echo "Then: grant-fda --check"; fi
fi
open "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
