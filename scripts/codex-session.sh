#!/usr/bin/env bash
# codex-session: attach to (or create) the `codex` tmux session, so ONE command
# typed in an SSH or mosh client on a phone lands in the right place.
#
# WHY A SCRIPT AND NOT AN ALIAS. The phone types this; it cannot read a
# mistake. `tmux new-session -A` is already attach-or-create, but the two
# things that make it right for this route are not in the flag: the session is
# NAMED per agent (so `codex`, `claude` and the general-purpose `main` are
# three sessions the tmux status line tells apart on a small screen), and the
# command only runs when the session is NEW -- -A attaches to an existing
# session and ignores the command, which is exactly the "pick up where I left
# off" semantics the phone wants.
#
# CODEX IS INSTALLED AGAIN, ON THE HOSTS THAT DECLARE IT (2026-09-20,
# sc.features.codexCli -> SC_CODEX_CLI in paths.env). It came from nixpkgs for
# one day and has come from its UPSTREAM RELEASE since 2026-09-21, installed
# by scripts/tools-update.sh into ~/.local/share/codex/<version> with
# ~/.local/bin/codex a symlink into it -- because nixpkgs is structurally a
# packaging cycle behind and these tools are meant to be latest. Either way
# the objection that removed it on 2026-08-22 stays answered: that was an npm
# copy with NO update step, and tools-update.sh is the update step.
#
# So this script no longer refuses on principle -- but it refuses on the two
# facts it can check locally and for free: a host that did not DECLARE the
# feature (which is what stops a leftover binary reading as "enabled"), and a
# `codex` that is genuinely not on PATH.
set -uo pipefail

# Resolve scripts/lib/*.sh -- same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
unset _LIBDIR
# SC_CODEX_CLI: what this HOST declared, which is the gate below. A tmux
# command runs through no interactive shell, so nothing else would have loaded
# paths.env for us.
sc_load_paths

SESSION="codex"
AGENT="codex"
remote=0
dir=""

usage() {
  cat <<'USAGE'
usage: codex-session [--remote] [dir]

  (no args)   attach to the `codex` tmux session, creating it in $PWD and
              starting codex in it when it does not exist yet
  dir         create the session in <dir> instead (ignored if it exists)
  --remote    print how to reach a Codex session from a phone, and exit
USAGE
}

for a in "$@"; do
  case "$a" in
    --remote) remote=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) printf 'codex-session: unknown option %s\n' "$a" >&2; usage >&2; exit 2 ;;
    *) [ -z "$dir" ] && dir="$a" ;;
  esac
done

# `codex-remote`. A phone reaches this exact CLI process through tmux over SSH
# or mosh. The ChatGPT app remains a separate pairing to the Codex Mac app; it
# does not attach to this tmux process.
if [ "$remote" -eq 1 ]; then
  printf 'Attach to the `codex` tmux session over SSH or mosh from the phone.\n'
  # The desktop app ships as ChatGPT.app since its 24 Oct 2026 build (same bundle id).
  if [ -d "/Applications/ChatGPT.app" ] || [ -d "/Applications/Codex.app" ]; then
    printf 'Separately, the Codex Mac app can pair with ChatGPT mobile; that route does not attach to this CLI session.\n'
  fi
  exit 0
fi

if [ "${SC_CODEX_CLI:-0}" != "1" ]; then
  printf 'codex-session: this Mac does not declare the Codex CLI.\n' >&2
  printf '  `sc.features.codexCli` is false here (off unless this host or its role'"'"'s module,\n' >&2
  printf '  hosts/roles/<role>.nix, turns it on; the option text says what a Mac an employer manages would have to answer first).\n' >&2
  printf '  Turn it on in that host'"'"'s default.nix and switch; do NOT install codex by hand into\n' >&2
  printf '  ~/.local/bin, which tools-update deletes on every run.\n' >&2
  printf '  For a plain shell over the same phone route: `tm` (the shared `main` tmux session).\n' >&2
  exit 1
fi

if ! command -v "$AGENT" >/dev/null 2>&1; then
  printf 'codex-session: `codex` is declared for this Mac but not on PATH.\n' >&2
  printf '  It is installed from its upstream release by scripts/tools-update.sh, so the fix is a\n' >&2
  printf '  switch (or `tools-update`) rather than an install by hand: nix-switch. A shell opened\n' >&2
  printf '  before that has the old PATH -- open a new one.\n' >&2
  exit 1
fi

# `-c` is only consulted when the session is created, so resolving it here
# costs nothing on an attach. Default to $PWD, the way `tm` does.
[ -n "$dir" ] || dir="$PWD"
if [ ! -d "$dir" ]; then
  printf 'codex-session: %s is not a directory\n' "$dir" >&2
  exit 1
fi

# A clean, linked worktree opened through an agent launcher is opted into the (reviewed 2026-09-23)
# session-bound close hook.  `begin` refuses the primary checkout and anything
# carrying local files, so a human's active changes never become eligible.
command -v agent-worktree-lifecycle >/dev/null 2>&1 && agent-worktree-lifecycle begin "$dir" >/dev/null 2>&1 || true

# The generated config floor remains owned by generate-mcp-config.sh. Enable
# Codex's stable hook feature for this durable session without adding a second
# writer to config.toml; ~/.codex/hooks.json is merged by codex-hooks-sync.
# Start tmux in the login session first when called over ssh (Keychain;
# scripts/tmux-gui-server.sh).
command -v tmux-gui-server >/dev/null 2>&1 && tmux-gui-server
exec tmux new-session -A -s "$SESSION" -c "$dir" "$AGENT" --enable hooks
