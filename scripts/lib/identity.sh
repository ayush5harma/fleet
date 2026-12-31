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
# The table, $SC_IDENTITIES_SRC/identities.tsv: key, bundle id, flags, name,
# tab separated, the name last because it may hold spaces. The flags are
# `restricted` (the app runs only the commands it was built with), `sessions`
# (Claude Code sessions may move to it), comma separated, or `-`. The
# installed app is <root>/<name>.app and its executable carries the name too,
# which is what `ps` and Activity Monitor show.
#
# AN INSTALLED APP IS NOT YET AN APP TO USE. Three questions come first, and a
# "no" to any of them is the plain command, as before:
#   does it run (sc_identity_usable)? A damaged or blocked app is killed as it
#     starts, and a job handed to it would be gone with it, without a word;
#   does it hold what the job needs (sc_identity_granted)? A job that works
#     today through some grant must not be moved into an app that has none;
#   for Claude Code sessions, was the move asked for and does the app hold
#     what Anthropic's entry holds (sc_identity_claude_ready)?
# What was found is written in the state folder, one small file each, because
# a launchd job and a pane usually cannot read the privacy database and
# `pending` and `privacy status` have to be able to say what happened.
#
# Seams, for test/identities: SC_PATHS_ENV (paths.sh), SC_IDENTITIES_SRC (set,
# even empty, it wins over paths.env), SC_IDENTITY_APP_ROOT (/Applications/Fleet),
# SC_IDENTITY_TCC_DB (the system privacy database), SC_IDENTITY_STATE_DIR,
# SC_IDENTITY_CODESIGN, SC_IDENTITY_PROBE_TTL (seconds a "it runs" is believed).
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
  local rows k id flags name
  rows="$(sc_identity_rows)" || return 1
  while IFS="$_SC_ID_TAB" read -r k id flags name; do
    [ "$k" = "$1" ] || continue
    [ -n "$name" ] || return 1
    printf '%s\t%s\n' "$id" "$name"
    return 0
  done <<EOF
$rows
EOF
  return 1
}

# sc_identity_flag KEY FLAG: does the identity carry it?
sc_identity_flag() {
  local rows k id flags name
  rows="$(sc_identity_rows)" || return 1
  while IFS="$_SC_ID_TAB" read -r k id flags name; do
    [ "$k" = "$1" ] || continue
    case ",$flags," in *",$2,"*) return 0 ;; esac
    return 1
  done <<EOF
$rows
EOF
  return 1
}

sc_identity_state_dir() { printf '%s\n' "${SC_IDENTITY_STATE_DIR:-$HOME/.local/state/system-config/identities}"; }

# sc_identity_app KEY: where its app is installed, whether or not it is yet.
sc_identity_app() {
  local row
  row="$(sc_identity_row "$1")" || return 1
  printf '%s/%s.app\n' "$(sc_identity_root)" "${row#*"$_SC_ID_TAB"}"
}

# sc_identity_exe KEY: the installed app's executable. Status 1 when the
# identity is not declared here or its app is not installed. Being there is
# not being usable: a caller that is about to start something in it asks
# sc_identity_usable.
sc_identity_exe() {
  local row name exe
  row="$(sc_identity_row "$1")" || return 1
  name="${row#*"$_SC_ID_TAB"}"
  exe="$(sc_identity_root)/$name.app/Contents/MacOS/$name"
  [ -x "$exe" ] || return 1
  printf '%s\n' "$exe"
}

# sc_identity_usable KEY [COMMAND [ARG...]]: the executable, once the app has
# shown that it runs (and, for a restricted app, that it would run COMMAND).
# Status 1 otherwise, with one line on stderr and the same line kept in the
# state folder for `pending` and `privacy status`; the caller then starts its
# program the way it always did.
#
# WHY ASK EVERY TIME. `[ -x ]` was the only check, and with a damaged app
# `identity-run fleet /bin/echo JOB-RAN` printed nothing and exited 137
# (reviewed 2026-12-28): the kernel kills an executable whose signature no
# longer matches as it starts, so one bad file would have stopped every
# scheduled job, the backup among them, without a word. The app is asked with
# its own --probe (helpers/identity-host.c), which starts /usr/bin/true and,
# given COMMAND, answers 126 where its sealed list does not hold it: an app
# left over from an earlier build must not swallow a job either. Bounded at
# five seconds. A bare "it runs" is believed for two minutes, for the same
# file, so a burst of launches costs one `date` each and not a probe; a
# question about a command is asked each time, once per job.
sc_identity_usable() {
  local key="$1" exe dir stamp="" was="" now pid n=0 rc="" why row name
  shift
  exe="$(sc_identity_exe "$key")" || return 1
  dir="$(sc_identity_state_dir)"
  if [ $# -eq 0 ] && [ -r "$dir/$key.runs" ] && [ ! "$exe" -nt "$dir/$key.runs" ]; then
    IFS="$_SC_ID_TAB" read -r stamp was < "$dir/$key.runs" || true
    case "$stamp" in
      '' | *[!0-9]*) ;;
      *) now="$(/bin/date +%s)"
         if [ "$was" = "$exe" ] && [ "$now" -ge "$stamp" ] && [ $((now - stamp)) -lt "${SC_IDENTITY_PROBE_TTL:-120}" ]; then
           printf '%s\n' "$exe"; return 0
         fi ;;
    esac
  fi
  "$exe" --probe "$@" >/dev/null 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$n" -ge 50 ]; then kill -KILL "$pid" 2>/dev/null; rc=124; break; fi
    sleep 0.1; n=$((n + 1))
  done
  # The braces keep bash's own "Killed: 9" off the job's log.
  { wait "$pid"; n=$?; } 2>/dev/null
  [ -n "$rc" ] || rc="$n"
  if [ "$rc" -eq 0 ]; then
    { mkdir -p "$dir" && { [ $# -gt 0 ] || printf '%s\t%s\n' "$(/bin/date +%s)" "$exe" >"$dir/$key.runs"; }
      [ ! -e "$dir/$key.unusable" ] || rm -f "$dir/$key.unusable"; } 2>/dev/null || true
    printf '%s\n' "$exe"
    return 0
  fi
  case "$rc" in
    126) if [ $# -gt 0 ]; then why="it was not built to run ${1##*/} (an app from before the last switch, or a command that is not one of its agents)"
         else why="it could not be started (exit 126)"; fi ;;
    124) why="it did not answer in 5 s" ;;
    *) why="it did not start (exit $rc): damaged, or blocked by macOS" ;;
  esac
  row="$(sc_identity_row "$key")"; name="${row#*"$_SC_ID_TAB"}"
  { mkdir -p "$dir" && rm -f "$dir/$key.runs" && printf '%s\t%s\t%s\n' "$(/bin/date +%s)" "$rc" "$why" >"$dir/$key.unusable"; } 2>/dev/null || true
  printf 'identity: the app "%s" was not used: %s. Running the command by itself; identity-install puts the app back.\n' "$name" "$why" >&2
  return 1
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

# sc_identity_leaf KEY: the certificate its installed app is signed with now,
# as the requirement names it (H"..."), in capitals. macOS keeps a grant under
# the bundle id together with that requirement; if this Mac's signing
# certificate was made again, the app is signed with another one, the rows in
# the database still say "allowed", and macOS refuses all the same. So a row
# counts only when its stored requirement holds this certificate: the stored
# form is binary, and the certificate's 20 bytes are in it as they are.
sc_identity_leaf() {
  local app out
  app="$(sc_identity_app "$1")" || return 1
  [ -d "$app" ] || return 1
  out="$("${SC_IDENTITY_CODESIGN:-${LCS_CODESIGN:-/usr/bin/codesign}}" -d -r- "$app" 2>/dev/null)" || return 1
  case "$out" in *'certificate leaf = H"'*) ;; *) return 1 ;; esac
  out="${out##*certificate leaf = H\"}"; out="${out%%\"*}"
  case "$out" in '' | *[!0-9A-Fa-f]*) return 1 ;; esac
  printf '%s\n' "$out" | tr 'a-f' 'A-F'
}

# _sc_identity_req_ok HEX LEAF: does a row's stored requirement belong to the
# app as it is signed now? A row without one is matched by its id alone.
_sc_identity_req_ok() {
  [ -z "$1" ] && return 0
  [ -n "$2" ] || return 1
  case "$1" in *"$2"*) return 0 ;; esac
  return 1
}

# sc_identity_auth KEY SERVICE: what the system database holds for the
# identity's app and one permission, as macOS would honour it: 2 allowed, 0
# switched off, nothing when it was never asked. A row that says allowed for a
# certificate the app is no longer signed with grants nothing
# (sc_identity_leaf): `old`, because the list shows it switched on and only
# removing the row and adding the app again helps. Where the app's certificate
# cannot be read at all, nothing says the row is old: it reads as never asked.
# Status 1 when the identity is not declared here or the database does not
# answer.
sc_identity_auth() {
  local row id out a="" hex="" leaf
  row="$(sc_identity_row "$1")" || return 1
  id="${row%%"$_SC_ID_TAB"*}"
  case "$id" in '' | *[!A-Za-z0-9._-]*) return 1 ;; esac
  case "$2" in kTCCService?*) ;; *) return 1 ;; esac
  case "$2" in *[!A-Za-z0-9]*) return 1 ;; esac
  out="$(sc_identity_tcc "SELECT auth_value, hex(csreq) FROM access
       WHERE service = '$2' AND client = '$id' AND client_type = 0 LIMIT 1;")" || return 1
  [ -n "$out" ] || return 0
  IFS="$_SC_ID_TAB" read -r a hex <<EOF
$out
EOF
  if [ "$a" -ge 2 ] 2>/dev/null; then
    leaf="$(sc_identity_leaf "$1")" || leaf=""
    if ! _sc_identity_req_ok "$hex" "$leaf"; then
      [ -z "$leaf" ] || printf 'old\n'
      return 0
    fi
  fi
  printf '%s\n' "$a"
}

# _sc_identity_remember FILE STATE: written only when it changed.
_sc_identity_remember() {
  local dir have=""
  dir="$(sc_identity_state_dir)"
  [ -r "$dir/$1" ] && IFS= read -r have < "$dir/$1"
  [ "$have" = "$2" ] && return 0
  { mkdir -p "$dir" && printf '%s\n' "$2" >"$dir/$1.$$" && mv -f "$dir/$1.$$" "$dir/$1"; } 2>/dev/null || true
}

# sc_identity_granted KEY: may a job move into this app? Yes once the app
# holds Full Disk Access under its present signature, or once `privacy grant
# KEY --check` read every folder its jobs need inside the app and wrote that
# down. WHY: the scheduled jobs moved to "Fleet" at the first switch, before
# anybody had granted it anything, and a job that worked through an existing
# grant would have stopped (reviewed 2026-12-28). Until then the plain
# command, and `pending` says what to grant. Remembered like the answer
# below, since a launchd job cannot read the database.
sc_identity_granted() {
  local key="$1" row id dir line="" out leaf="" hex state=""
  row="$(sc_identity_row "$key")" || return 1
  id="${row%%"$_SC_ID_TAB"*}"
  case "$id" in '' | *[!A-Za-z0-9._-]*) return 1 ;; esac
  dir="$(sc_identity_state_dir)"
  [ -r "$dir/$key.folders" ] && IFS= read -r line < "$dir/$key.folders"
  case "$line" in "ok$_SC_ID_TAB"*) return 0 ;; esac
  if out="$(sc_identity_tcc "SELECT 'row', hex(csreq) FROM access WHERE client = '$id' AND client_type = 0
       AND auth_value >= 2 AND service = 'kTCCServiceSystemPolicyAllFiles';")"; then
    state=0
    if [ -n "$out" ]; then
      leaf="$(sc_identity_leaf "$key")" || leaf=""
      while IFS="$_SC_ID_TAB" read -r _ hex; do
        _sc_identity_req_ok "$hex" "$leaf" && state=1
      done <<EOF
$out
EOF
    fi
    _sc_identity_remember "$key.granted" "$state"
  else
    [ -r "$dir/$key.granted" ] && IFS= read -r state < "$dir/$key.granted"
  fi
  [ "$state" = 1 ]
}

# sc_identity_claude_ready: true when a Claude Code session in a pane should
# start inside the `claude` identity app instead of answering to Anthropic's
# own bundle.
#
# ASKED FOR FIRST (sc.identities.claude.claudeSessions, the `sessions` flag;
# off as shipped). macOS keeps part of what Anthropic's entry may hold per
# user (Automation, Calendar, the microphone, single folders) and nothing can
# read that part back on macOS 27 (scripts/claude-tcc.sh), so no check here
# can promise that a session loses nothing by moving. The owner decides.
#
# THEN A CONDITION, NOT "WHEN INSTALLED". The owner has already granted
# Anthropic's entry ("Claude Code") what sessions need. A new app starts with
# nothing, and a first grant is always a click, so moving sessions to it the
# moment it is installed would take working permissions away. So: only once
# the app holds, under its present signature, every service the system
# database records for Anthropic's bundle. A bundle that is allowed nothing
# there has nothing there to lose.
#
# REMEMBERED, because the launch that needs the answer usually cannot read the
# database: it runs in a pane, where it answers to the tmux app, and that app
# may hold a few folders and not Full Disk Access. Whoever can read it (a
# switch, `privacy status` in a terminal that has the grant, a launch from one)
# writes the answer down; a launch that cannot read uses the last one written.
# No record and no read means no: the session keeps the path it had.
sc_identity_claude_ready() {
  local row id out dir state="" theirs="" ours="" client svc hex leaf=""
  sc_identity_flag claude sessions || return 1
  row="$(sc_identity_row claude)" || return 1
  id="${row%%"$_SC_ID_TAB"*}"
  case "$id" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
  dir="$(sc_identity_state_dir)"
  if out="$(sc_identity_tcc "SELECT client, service, hex(csreq) FROM access
       WHERE client IN ('com.anthropic.claude-code', '$id') AND client_type = 0 AND auth_value >= 2;")"; then
    case "$out" in *"$id$_SC_ID_TAB"*) leaf="$(sc_identity_leaf claude)" || leaf="" ;; esac
    while IFS="$_SC_ID_TAB" read -r client svc hex; do
      [ -n "$svc" ] || continue
      if [ "$client" != "$id" ]; then theirs="$theirs$_SC_ID_NL$svc"
      elif _sc_identity_req_ok "$hex" "$leaf"; then ours="$ours$_SC_ID_NL$svc"
      fi
    done <<EOF
$out
EOF
    state=1
    for svc in $theirs; do
      case "$ours$_SC_ID_NL" in *"$_SC_ID_NL$svc$_SC_ID_NL"*) ;; *) state=0; break ;; esac
    done
    _sc_identity_remember claude-ready "$state"
  else
    [ -r "$dir/claude-ready" ] && IFS= read -r state < "$dir/claude-ready"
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
# its old identity until it next starts. An app that does not run answers 1
# at once (sc_identity_usable), so the caller starts tmux the plain way
# without waiting for a server that will not come.
sc_identity_tmux_start() {
  local exe bin
  exe="$(sc_identity_usable tmux)" || return 1
  bin="$(command -v "${1:-tmux}" 2>/dev/null)" || return 1
  case "$bin" in /*) ;; *) return 1 ;; esac
  "$exe" --detach "$bin" -D
}
