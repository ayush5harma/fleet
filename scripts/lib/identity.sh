# shellcheck shell=bash
# scripts/lib/identity.sh -- where an identity app is, and whether a launch
# should go through it. The one definition for the tmux starter, the Claude
# Code launchers, the launchd shim, the installer and `privacy`
# (docs/permissions.md; helpers/identity-host.c says what the apps are).
#
# EVERY ANSWER CAN BE "NO", AND "NO" IS WHAT THE CALLER DID BEFORE. The
# identities are a toggle (sc.features.identities): paths.env carries
# SC_IDENTITIES_SRC, the built apps and their table, only where it is on, and
# an app is used only once scripts/identity-install.sh has put its signed copy
# in place. A Mac without the line, without the app, or mid-way through its
# first switch gets today's behaviour from each caller.
#
# The table, $SC_IDENTITIES_SRC/identities.tsv: key, bundle id, name, tab
# separated, the name last because it may hold spaces. The installed app is
# <root>/<name>.app and its executable carries the name too, which is what
# `ps` and Activity Monitor show.
#
# Seams, for test/identities: SC_PATHS_ENV (paths.sh), SC_IDENTITIES_SRC (set,
# even empty, it wins over paths.env), SC_IDENTITY_APP_ROOT (/Applications/Fleet),
# SC_IDENTITY_TCC_DB (the system privacy database), SC_IDENTITY_STATE_DIR.
#
# bash 3.2: the launchers and the shim run under /bin/bash.

_SC_ID_TAB=$'\t'
_SC_ID_NL='
'

sc_identity_root() { printf '%s\n' "${SC_IDENTITY_APP_ROOT:-/Applications/Fleet}"; }

# The built apps' folder, or nothing where the toggle is off. Builtins only,
# here and in the three functions below: every Claude Code launch inside tmux
# asks, and on a Mac without the apps the question must cost no program.
sc_identities_src() {
  local line f="${SC_PATHS_ENV:-/etc/system-config/paths.env}"
  if [ -n "${SC_IDENTITIES_SRC+x}" ]; then printf '%s\n' "$SC_IDENTITIES_SRC"; return 0; fi
  [ -r "$f" ] || return 0
  while IFS= read -r line; do
    case "$line" in
      "SC_IDENTITIES_SRC='"*"'") line="${line#SC_IDENTITIES_SRC=\'}"; printf '%s\n' "${line%\'}"; return 0 ;;
    esac
  done < "$f"
  return 0
}

# sc_identity_rows: the table, or status 1 where there is none.
sc_identity_rows() {
  local src
  src="$(sc_identities_src)"
  [ -n "$src" ] && [ -r "$src/identities.tsv" ] || return 1
  printf '%s\n' "$(<"$src/identities.tsv")"
}

# sc_identity_row KEY: "<bundle id><TAB><name>" of a declared identity.
sc_identity_row() {
  local rows k id name
  rows="$(sc_identity_rows)" || return 1
  while IFS="$_SC_ID_TAB" read -r k id name; do
    [ "$k" = "$1" ] || continue
    printf '%s\t%s\n' "$id" "$name"
    return 0
  done <<EOF
$rows
EOF
  return 1
}

# sc_identity_app KEY: where its app is installed, whether or not it is yet.
sc_identity_app() {
  local row
  row="$(sc_identity_row "$1")" || return 1
  printf '%s/%s.app\n' "$(sc_identity_root)" "${row#*"$_SC_ID_TAB"}"
}

# sc_identity_exe KEY: the installed app's executable. Status 1 when the
# identity is not declared here or its app is not installed: the caller then
# starts its program the way it always did.
sc_identity_exe() {
  local row name exe
  row="$(sc_identity_row "$1")" || return 1
  name="${row#*"$_SC_ID_TAB"}"
  exe="$(sc_identity_root)/$name.app/Contents/MacOS/$name"
  [ -x "$exe" ] || return 1
  printf '%s\n' "$exe"
}

# The system privacy database. Its permissions let anyone read it, and macOS
# refuses the read to a process without Full Disk Access all the same
# (scripts/lib/disk-access.sh has the measurement), so every reader here has a
# "cannot tell" answer beside yes and no.
sc_identity_tcc_db() { printf '%s\n' "${SC_IDENTITY_TCC_DB:-/Library/Application Support/com.apple.TCC/TCC.db}"; }

# sc_identity_tcc SQL: one read-only query, tab separated. Status 1 when the
# database is absent or does not answer.
sc_identity_tcc() {
  local db
  db="$(sc_identity_tcc_db)"
  [ -r "$db" ] || return 1
  /usr/bin/sqlite3 -readonly -separator "$_SC_ID_TAB" "$db" "$1" 2>/dev/null
}

# sc_identity_claude_ready: true when a Claude Code session in a pane should
# start inside the `claude` identity app instead of answering to Anthropic's
# own bundle.
#
# WHY A CONDITION AND NOT "WHEN INSTALLED". The owner has already granted
# Anthropic's entry ("Claude Code") what sessions need. A new app starts with
# nothing, and a first grant is always a click, so moving sessions to it the
# moment it is installed would take working permissions away. So: only once
# the app holds every service Anthropic's bundle is allowed (the six kinds the
# system database records; the per-user kinds cannot be read back on macOS 27,
# scripts/claude-tcc.sh). A bundle that is allowed nothing has nothing to lose.
#
# REMEMBERED, because the launch that needs the answer usually cannot read the
# database: it runs in a pane, where it answers to the tmux app, and that app
# may hold a few folders and not Full Disk Access. Whoever can read it (a
# switch, `privacy status` in a terminal that has the grant, a launch from one)
# writes the answer down; a launch that cannot read uses the last one written.
# No record and no read means no: the session keeps the path it had.
sc_identity_claude_ready() {
  local row id out dir state="" theirs="" ours="" client svc
  row="$(sc_identity_row claude)" || return 1
  id="${row%%"$_SC_ID_TAB"*}"
  case "$id" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
  dir="${SC_IDENTITY_STATE_DIR:-$HOME/.local/state/system-config/identities}"
  if out="$(sc_identity_tcc "SELECT DISTINCT client, service FROM access
       WHERE client IN ('com.anthropic.claude-code', '$id') AND client_type = 0 AND auth_value >= 2;")"; then
    while IFS="$_SC_ID_TAB" read -r client svc; do
      [ -n "$svc" ] || continue
      if [ "$client" = "$id" ]; then ours="$ours$_SC_ID_NL$svc"; else theirs="$theirs$_SC_ID_NL$svc"; fi
    done <<EOF
$out
EOF
    state=1
    for svc in $theirs; do
      case "$ours$_SC_ID_NL" in *"$_SC_ID_NL$svc$_SC_ID_NL"*) ;; *) state=0; break ;; esac
    done
    if [ "$(head -n 1 "$dir/claude-ready" 2>/dev/null)" != "$state" ]; then
      { mkdir -p "$dir" && printf '%s\n' "$state" >"$dir/claude-ready.$$" && mv -f "$dir/claude-ready.$$" "$dir/claude-ready"; } 2>/dev/null || true
    fi
  else
    state="$(head -n 1 "$dir/claude-ready" 2>/dev/null)"
  fi
  [ "$state" = 1 ]
}

# sc_identity_tmux_start [TMUX]: start a tmux server inside the tmux identity
# app, detached. Status 1, and nothing started, where there is no installed
# app or no tmux at an absolute path: the caller starts tmux as it always did.
#
# `tmux -D` keeps the server in the foreground as the app's child, which is
# what makes the app the responsible process of every pane (measured
# 2026-12-28, helpers/identity-host.c); a server left to daemonize becomes its
# own, keyed to a store path. -D also turns exit-empty off, as tmux.conf does.
# NEVER CALLED WHILE A SERVER ANSWERS: the callers ask first, and nothing here
# stops, restarts or adopts a running server. One started the plain way keeps
# its old identity until it next starts.
sc_identity_tmux_start() {
  local exe bin
  exe="$(sc_identity_exe tmux)" || return 1
  bin="$(command -v "${1:-tmux}" 2>/dev/null)" || return 1
  case "$bin" in /*) ;; *) return 1 ;; esac
  "$exe" --detach "$bin" -D
}
