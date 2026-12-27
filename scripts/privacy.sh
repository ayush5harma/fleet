#!/usr/bin/env bash
# privacy: what each identity app (sc.identities, docs/permissions.md) holds
# in macOS privacy, what it still needs, and which old rows to remove.
#
#   privacy [status]            identity by permission: granted, missing, off
#                               or not needed; the rows that went stale; where
#                               the tmux server and Claude Code sessions answer
#   privacy grant [KEY]         per identity, the permissions to grant and the
#                               folders its enabled features read
#          --open               ... and open the pane of the first one missing
#          --check              ... and read each folder INSIDE the app, which
#                               is the only proof of a folder grant (macOS may
#                               ask under the app's name: that is the grant)
#   privacy clean               the rows to remove, each with the pane it is in
#   privacy pending             `<title><TAB><command>` lines for `pending`
#
# IT CHANGES NO GRANT. A first grant is always a click in System Settings, and
# nothing here adds, removes or resets a row: `clean` names them.
# `tccutil reset <service> <path>` fails with OSStatus -10814 for a row keyed
# by a path (measured, scripts/claude-tcc.sh), so those are removed by hand.
#
# WHAT IT READS. The system privacy database, read-only: Full Disk Access,
# Accessibility, Screen Recording and the few other kinds kept there. Its
# permissions let anyone read it and macOS refuses the read to a process
# without Full Disk Access, so every answer has a "cannot tell". The per-user
# database (Automation, Calendars, Camera, and the folders macOS asks about)
# cannot be read on macOS 27 at all, and no row for a folder-limited grant was
# found in the system one on 27.4 (2026-12-28: every Full Disk Access row has
# auth_value 2 and no object). So whether an app may read a FOLDER is proved
# by a read made inside it (`grant --check`), remembered with its date, and
# `status` and `pending` report the remembered answer and never read a folder.
#
# Seams for test/identities, beside those of lib/identity.sh and
# lib/disk-access.sh: TMUX_BIN, PRIVACY_PS (ps), PRIVACY_OPEN (open),
# PRIVACY_APP_OF (a command: bundle id in, the app's path out, nothing when
# there is none; status 2 when it cannot tell), SC_MACOS_VERSION.
set -uo pipefail

usage() {
  cat <<'EOF'
Usage: privacy [status]                       what each identity app holds and needs
       privacy grant [KEY] [--open] [--check] what to grant; --open opens the pane,
                                              --check reads each folder inside the app
       privacy clean                          the stale rows to remove, and where
       privacy pending                        the same as items for `pending`
EOF
}

cmd=status; key_arg=""; do_open=0; do_check=0
case "${1:-}" in
  status | grant | clean | pending) cmd="$1"; shift ;;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help) usage; exit 0 ;;
    --open) [ "$cmd" = grant ] || { echo "privacy: --open belongs to grant" >&2; exit 2; }; do_open=1 ;;
    --check) [ "$cmd" = grant ] || { echo "privacy: --check belongs to grant" >&2; exit 2; }; do_check=1 ;;
    -*) echo "privacy: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    *)
      if [ "$cmd" != grant ] || [ -n "$key_arg" ]; then
        echo "privacy: unknown argument: $1" >&2; usage >&2; exit 2
      fi
      key_arg="$1" ;;
  esac
  shift
done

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
. "$_LIBDIR/privacy-pane.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/identity.sh"
LIBDIR="$_LIBDIR"; unset _LIBDIR
sc_load_paths

TAB="$(printf '\t')"
ROOT="$(sc_identity_root)"
STATE="${SC_IDENTITY_STATE_DIR:-$HOME/.local/state/system-config/identities}"
ANTHROPIC="com.anthropic.claude-code"
ALLFILES=kTCCServiceSystemPolicyAllFiles
TMUX_BIN="${TMUX_BIN:-tmux}"
PS_BIN="${PRIVACY_PS:-/bin/ps}"
OPEN_BIN="${PRIVACY_OPEN-/usr/bin/open}"

# ── the identities ───────────────────────────────────────────────────────────
IDS="$(sc_identity_rows 2>/dev/null || true)"
if [ -z "$IDS" ]; then
  [ "$cmd" = pending ] && exit 0
  echo "No identity app is declared on this Mac (sc.features.identities is off)."
  echo "docs/permissions.md says what turning it on does."
  exit 0
fi
if [ -n "$key_arg" ]; then
  sc_identity_row "$key_arg" >/dev/null || {
    echo "privacy: no identity named '$key_arg' here; there are: $(printf '%s\n' "$IDS" | cut -f1 | tr '\n' ' ')" >&2
    exit 2
  }
fi

# ── the kinds of permission the system database keeps ───────────────────────
# <service>|<what it is called>|<System Settings anchor>|<where in Settings>
kinds() {
  local ap; ap="$(sc_override_pane_path)"
  cat <<KINDS
$ALLFILES|Full Disk Access|Privacy_AllFiles|Privacy & Security > Full Disk Access
kTCCServiceAccessibility|Accessibility|Privacy_Accessibility|$ap
kTCCServiceScreenCapture|Screen & System Audio Recording|Privacy_ScreenCapture|Privacy & Security > Screen & System Audio Recording
kTCCServiceListenEvent|Input Monitoring|Privacy_ListenEvent|Privacy & Security > Input Monitoring
kTCCServicePostEvent|Sending keystrokes and clicks|Privacy_Accessibility|$ap
kTCCServiceDeveloperTool|Developer Tools|Privacy_DevTools|Privacy & Security > Developer Tools
kTCCServiceRemoteDesktop|Remote Desktop|Privacy_RemoteDesktop|Privacy & Security > Remote Desktop
KINDS
}
KINDS="$(kinds)"
kind_field() {   # kind_field <service> <2|3|4>
  local line
  line="$(printf '%s\n' "$KINDS" | grep "^$1|" | head -n 1)"
  if [ -n "$line" ]; then printf '%s\n' "$line" | cut -d'|' -f"$2"; return 0; fi
  case "$2" in
    2) printf '%s\n' "${1#kTCCService}" ;;
    3) echo Privacy ;;
    *) echo "Privacy & Security" ;;
  esac
}

# ── the database, read once ──────────────────────────────────────────────────
DB_OK=0; DB=""
if DB="$(sc_identity_tcc "SELECT service, client, client_type, auth_value FROM access ORDER BY service, client;")"; then DB_OK=1; fi

auth_of() {   # auth_of <service> <bundle id>: its auth_value, or nothing
  local s c t a
  while IFS="$TAB" read -r s c t a; do
    if [ "$s" = "$1" ] && [ "$c" = "$2" ] && [ "$t" = 0 ]; then printf '%s\n' "$a"; return 0; fi
  done <<EOF
$DB
EOF
  return 0
}
holds() { local a; a="$(auth_of "$1" "$2")"; [ -n "$a" ] && [ "$a" -ge 2 ] 2>/dev/null; }

# The columns: the three every Mac has, then any other kind Anthropic's entry
# or one of the identities has a row for.
columns() {
  local ids s c t a
  ids="$TAB$ANTHROPIC$TAB$(printf '%s\n' "$IDS" | cut -f2 | tr '\n' "$TAB")"
  printf '%s\n' "$ALLFILES" kTCCServiceAccessibility kTCCServiceScreenCapture
  while IFS="$TAB" read -r s c t a; do
    [ "$t" = 0 ] || continue
    case "$ids" in *"$TAB$c$TAB"*) printf '%s\n' "$s" ;; esac
  done <<EOF
$DB
EOF
}
COLS="$(columns | awk '!seen[$0]++')"

# ── what each identity is for ────────────────────────────────────────────────
answers_for() {
  case "$1" in
    tmux) echo "every command typed in a tmux pane, a switch run from one included" ;;
    claude) echo "the Claude Code sessions the launchers start inside tmux" ;;
    fleet) echo "the scheduled jobs that read your cloud folders, Downloads and the Desktop" ;;
    *) echo "whatever is started through: identity-run $1 COMMAND" ;;
  esac
}

# folders_of KEY: the protected folders its enabled features read, in
# lib/disk-access.sh's row format. A pane is the terminal the switch runs in,
# so tmux has the whole table. The scheduled jobs read the cloud folders, and
# downloads-sweep reads Downloads and the Desktop under launchd, which that
# table leaves out because it lists what the switch's terminal reads. Claude
# Code sessions get what Anthropic's entry holds and no folder list.
_folders_of() {
  case "$1" in
    tmux) da_rows ;;
    fleet)
      da_rows | awk -F'\t' '$1 == "drive" || $1 == "icloud"'
      if ! sc_feature_off downloadsSweep; then
        _da_row sweep-downloads dir asks "$HOME/Downloads" "$HOME/Downloads" "Downloads" downloadsSweep "old downloads are not swept"
        _da_row sweep-desktop dir asks "$HOME/Desktop" "$HOME/Desktop" "Desktop" downloadsSweep "old screenshots are not swept"
      fi ;;
  esac
  return 0
}
F_TMUX="$(_folders_of tmux)"; F_FLEET="$(_folders_of fleet)"
folders_of() {
  case "$1" in
    tmux) [ -z "$F_TMUX" ] || printf '%s\n' "$F_TMUX" ;;
    fleet) [ -z "$F_FLEET" ] || printf '%s\n' "$F_FLEET" ;;
  esac
  return 0
}

# needs KEY SERVICE: is this permission one the identity should hold?
needs() {
  case "$1" in
    claude) holds "$2" "$ANTHROPIC" ;;
    tmux | fleet) [ "$2" = "$ALLFILES" ] && [ -n "$(folders_of "$1")" ] ;;
    *) return 1 ;;
  esac
}

# The last `grant --check` of an identity: "ok" or "refused", when, and which.
folders_known() {   # folders_known KEY: sets FK_STATE, FK_WHEN, FK_WHICH
  local line
  FK_STATE=""; FK_WHEN=""; FK_WHICH=""
  line="$(head -n 1 "$STATE/$1.folders" 2>/dev/null)" || return 0
  IFS="$TAB" read -r FK_STATE FK_WHEN FK_WHICH <<EOF
$line
EOF
  case "$FK_STATE" in ok | refused) ;; *) FK_STATE="" ;; esac
  case "$FK_WHEN" in ''|*[!0-9]*) FK_WHEN="" ;; esac
  return 0
}
day_of() { [ -n "$1" ] && /bin/date -r "$1" '+%Y-%m-%d' 2>/dev/null; }

# cell KEY ID SERVICE: CELL_WORD, the word for one identity and one
# permission, and CELL_MISSING=1 when it is a step somebody has to take.
# Called plainly, never in $( ): it answers through the two variables.
CELL_WORD=""; CELL_MISSING=0
cell() {
  local a
  CELL_MISSING=0
  if [ "$DB_OK" = 0 ]; then CELL_WORD="cannot tell"; return 0; fi
  a="$(auth_of "$3" "$2")"
  if [ -n "$a" ] && [ "$a" -ge 2 ] 2>/dev/null; then CELL_WORD=granted; return 0; fi
  if ! needs "$1" "$3"; then
    if [ -n "$a" ]; then CELL_WORD="off (listed, switched off)"; else CELL_WORD="not needed"; fi
    return 0
  fi
  # Folders in place of the whole grant, proved by the last read inside the app.
  if [ "$3" = "$ALLFILES" ] && [ "$1" != claude ]; then
    folders_known "$1"
    if [ "$FK_STATE" = ok ]; then
      CELL_WORD="not needed (its folders are allowed one by one; read $(day_of "$FK_WHEN"))"; return 0
    fi
  fi
  CELL_MISSING=1
  if [ -n "$a" ]; then CELL_WORD="off (listed, switched off)"; else CELL_WORD=missing; fi
}

missing_of() {   # missing_of KEY ID: the names of the permissions still to grant
  local s out=""
  for s in $COLS; do
    cell "$1" "$2" "$s"
    [ "$CELL_MISSING" = 0 ] || out="${out:+$out, }$(kind_field "$s" 2)"
  done
  printf '%s' "$out"
}

# ── stale rows ───────────────────────────────────────────────────────────────
# app_of ID: the app that has this bundle id. Spotlight, because it is the one
# index every Mac has that answers by bundle id without loading an app; where
# it does not answer for an app every Mac has, nothing is called stale.
app_of() {
  if [ -n "${PRIVACY_APP_OF:-}" ]; then "$PRIVACY_APP_OF" "$1"; return $?; fi
  /usr/bin/mdfind "kMDItemCFBundleIdentifier == '$1'" 2>/dev/null | head -n 1
}
spotlight_answers() {
  [ -n "${PRIVACY_APP_OF:-}" ] && { "$PRIVACY_APP_OF" com.apple.Terminal >/dev/null 2>&1; [ $? -ne 2 ]; return $?; }
  [ -n "$(app_of com.apple.Terminal)" ]
}

# stale_rows: "<service><TAB><client><TAB><why>" for
#   a row keyed by a path whose file is gone, or which names one build of a
#   tool (a Claude Code version file, a Nix store path): macOS made those for a
#   process with no app, and the next update leaves them behind;
#   a row keyed by a bundle id no app on this Mac has.
# Apple's own ids are left out: many belong to system services with no app.
STALE_NOTE="Spotlight does not answer by bundle id here, so rows of apps that are gone were not looked for."
stale_rows() {
  local s c t a ids seen="" can=1
  [ "$DB_OK" = 1 ] || return 0
  ids="$TAB$ANTHROPIC$TAB$(printf '%s\n' "$IDS" | cut -f2 | tr '\n' "$TAB")"
  spotlight_answers || can=0
  while IFS="$TAB" read -r s c t a; do
    [ -n "$c" ] || continue
    case "$c" in
      /*)
        case "$c" in
          */.local/share/claude/versions/*) printf '%s\t%s\t%s\n' "$s" "$c" "one version of Claude Code; the next update leaves it behind" ;;
          /nix/store/*) printf '%s\t%s\t%s\n' "$s" "$c" "one build in the Nix store; the next rebuild leaves it behind" ;;
          *) [ -e "$c" ] || printf '%s\t%s\t%s\n' "$s" "$c" "the file is gone" ;;
        esac ;;
      com.apple.*) ;;
      *)
        [ "$t" = 0 ] && [ "$can" = 1 ] || continue
        case "$ids" in *"$TAB$c$TAB"*) continue ;; esac
        case "$seen" in
          *"$TAB$c=gone$TAB"*) ;;
          *"$TAB$c=there$TAB"*) continue ;;
          *) if [ -n "$(app_of "$c")" ]; then seen="$seen$TAB$c=there$TAB"; continue; else seen="$seen$TAB$c=gone$TAB"; fi ;;
        esac
        printf '%s\t%s\t%s\n' "$s" "$c" "no app on this Mac has this bundle id" ;;
    esac
  done <<EOF
$DB
EOF
  return 0
}

# ── where the tmux server answers ────────────────────────────────────────────
# hosted, plain or none, and TMUX_PID. Read-only: `display-message -p` answers
# from a running server (with or without sessions) and starts none (measured
# 2026-12-28, tmux 3.8). The server is hosted when its parent is an identity
# app executable, the installed one or a copy moved aside by an update.
TMUX_PID=""; TMUX_STATE=none
tmux_server() {
  local pid ppid comm
  TMUX_STATE=none; TMUX_PID=""
  pid="$("$TMUX_BIN" display-message -p '#{pid}' 2>/dev/null)" || return 0
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  TMUX_PID="$pid"; TMUX_STATE=plain
  ppid="$("$PS_BIN" -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
  case "$ppid" in ''|*[!0-9]*) return 0 ;; esac
  comm="$("$PS_BIN" -o comm= -p "$ppid" 2>/dev/null)"
  case "$comm" in
    "$ROOT"/*.app/Contents/MacOS/*) TMUX_STATE=hosted ;;
  esac
  return 0
}

# ── status ───────────────────────────────────────────────────────────────────
cmd_status() {
  local key id name app s state n
  echo "Identity apps in $ROOT"
  if [ "$DB_OK" = 0 ]; then
    echo "  (the system privacy database cannot be read from here: this terminal has no Full Disk"
    echo "   Access, so every grant below is \"cannot tell\". Run it from one that has.)"
  fi
  while IFS="$TAB" read -r key id name; do
    [ -n "$key" ] || continue
    app="$ROOT/$name.app"
    if [ -x "$app/Contents/MacOS/$name" ]; then state="installed"; else state="NOT INSTALLED (the next switch installs it; identity-install says why not)"; fi
    echo
    printf '  %s  [%s]  %s  %s\n' "$name" "$key" "$id" "$state"
    printf '    answers for: %s\n' "$(answers_for "$key")"
    for s in $COLS; do
      cell "$key" "$id" "$s"
      printf '    %-34s %s\n' "$(kind_field "$s" 2)" "$CELL_WORD"
    done
    n="$(folders_of "$key" | grep -c . || true)"
    if [ "$n" -gt 0 ] && ! holds "$ALLFILES" "$id"; then
      folders_known "$key"
      case "$FK_STATE" in
        ok) printf '    %-34s %s\n' "its $n folders" "all readable inside the app on $(day_of "$FK_WHEN")" ;;
        refused) printf '    %-34s %s\n' "its $n folders" "refused on $(day_of "$FK_WHEN"): $FK_WHICH" ;;
        *) printf '    %-34s %s\n' "its $n folders" "not read yet (privacy grant $key --check)" ;;
      esac
    fi
  done <<EOF
$IDS
EOF

  echo
  if sc_identity_row tmux >/dev/null; then
    tmux_server
    case "$TMUX_STATE" in
      hosted) echo "tmux server: running inside the tmux app (pid $TMUX_PID); its panes answer to the app." ;;
      plain)
        echo "tmux server: running OUTSIDE the app (pid $TMUX_PID): its panes answer to the tmux binary."
        echo "  It is never restarted for you. The next server to start (after a restart of the Mac, or"
        echo "  \`tmux kill-server\` when you choose to end your sessions) starts inside the app." ;;
      *) echo "tmux server: not running; the next one starts inside the tmux app when it is installed." ;;
    esac
  fi
  if sc_identity_row claude >/dev/null; then
    name="$(sc_identity_row claude)"; name="${name#*"$TAB"}"
    if ! sc_identity_exe claude >/dev/null; then
      echo "Claude Code sessions in a pane: answer to Anthropic's \"Claude Code\" entry ($name is not installed)."
    elif sc_identity_claude_ready; then
      echo "Claude Code sessions in a pane: start inside \"$name\"."
    elif [ "$DB_OK" = 1 ]; then
      echo "Claude Code sessions in a pane: still answer to Anthropic's \"Claude Code\" entry,"
      echo "  until \"$name\" holds what that entry holds: $(missing_of claude "$(sc_identity_row claude | cut -f1)")."
    else
      echo "Claude Code sessions in a pane: still answer to Anthropic's \"Claude Code\" entry"
      echo "  (nothing has yet seen \"$name\" hold the same grants)."
    fi
  fi

  if [ "$DB_OK" = 1 ]; then
    n="$(stale_rows | grep -c . || true)"
    echo
    if [ "$n" -gt 0 ]; then echo "Stale rows: $n (privacy clean lists them and where each is removed)."
    else echo "Stale rows: none."
    fi
  fi
  return 0
}

# ── grant ────────────────────────────────────────────────────────────────────
# check_folders KEY: read each folder inside the app and remember the answer.
# An `asks` folder is read only with someone there to answer macOS, and nothing
# is read after one that does not answer (a waiting prompt): lib/disk-access.sh.
check_folders() {
  local exe rows id kind ask probe label state stop=0 bad="" untold=0 n=0 here=0
  exe="$(sc_identity_exe "$1")" || { echo "    (not installed, so nothing can be read inside it)"; return 0; }
  rows="$(folders_of "$1")"
  [ -n "$rows" ] || return 0
  # Asked before the loop takes stdin over.
  ! _da_attended || here=1
  while IFS="$TAB" read -r id kind ask probe _ label _; do
    [ -n "$id" ] || continue
    n=$((n + 1))
    if [ "$stop" = 1 ] || { [ "$ask" = asks ] && [ "$here" = 0 ]; }; then state="not checked"
    else
      # shellcheck disable=SC2016  # expanded by the shell inside the app
      state="$("$exe" /bin/bash -c '. "$1"; da_probe "$2" "$3"' _ "$LIBDIR/disk-access.sh" "$kind" "$probe" </dev/null 2>/dev/null)"
      [ -n "$state" ] || state=unknown
    fi
    case "$state" in
      readable | absent) ;;
      refused) bad="${bad:+$bad, }$label" ;;
      unanswered) stop=1; untold=1 ;;
      unproven) untold=1; state="cannot tell"; label="$label (only the whole grant proves it)" ;;
      *) untold=1 ;;
    esac
    printf '      %-12s %s\n' "$state" "$label"
  done <<EOF
$rows
EOF
  mkdir -p "$STATE" 2>/dev/null || return 0
  if [ -n "$bad" ]; then printf 'refused\t%s\t%s\n' "$(/bin/date +%s)" "$bad" >"$STATE/$1.folders"
  elif [ "$untold" = 0 ] && [ "$n" -gt 0 ]; then printf 'ok\t%s\t\n' "$(/bin/date +%s)" >"$STATE/$1.folders"
  fi
  return 0
}

FIRST_ANCHOR=""
grant_one() {   # grant_one KEY ID NAME
  local key="$1" id="$2" name="$3" app s rows any=0 r_id r_folder r_label r_who
  app="$ROOT/$name.app"
  echo
  echo "$name  [$key]"
  echo "  the app: $app$([ -d "$app" ] || echo "   (NOT INSTALLED yet: the next switch, or identity-install)")"
  echo "  answers for: $(answers_for "$key")"
  for s in $COLS; do
    cell "$key" "$id" "$s"
    case "$CELL_WORD" in "not needed"*) continue ;; esac
    [ "$any" = 1 ] || { echo "  In System Settings (if the app is not in a list yet: the + button, then choose it in $ROOT):"; any=1; }
    printf '    %-34s %-12s %s\n' "$(kind_field "$s" 2)" "$CELL_WORD" "$(kind_field "$s" 4)"
    if [ "$CELL_MISSING" = 1 ] && [ -z "$FIRST_ANCHOR" ]; then FIRST_ANCHOR="$(kind_field "$s" 3)"; fi
  done
  [ "$any" = 1 ] || echo "  Nothing the system database keeps is needed$([ "$DB_OK" = 1 ] || echo " (it could not be read from here, so this is not known)")."
  if [ "$key" = claude ]; then
    echo "  The list is what Anthropic's \"Claude Code\" entry holds: sessions in a pane move to this app"
    echo "  once it holds the same, and not before, so nothing that works today stops."
  fi
  rows="$(folders_of "$key")"
  if [ -n "$rows" ]; then
    echo "  In place of Full Disk Access, only the folders its features read (macOS 27.3 and later can"
    echo "  limit that grant to folders; for Desktop, Documents, Downloads and the cloud folders macOS"
    echo "  asks by itself when something inside the app first reads one -- not yet measured for these apps):"
    while IFS="$TAB" read -r r_id _ _ _ r_folder r_label r_who _; do
      [ -n "$r_id" ] || continue
      printf '    %-24s %s   (needed by %s)\n' "$r_label" "$(da_short "$r_folder")" "$r_who"
    done <<EOF
$rows
EOF
    if [ "$do_check" = 1 ]; then
      echo "  Read inside the app just now:"
      check_folders "$key"
    else
      echo "  privacy grant $key --check reads each inside the app and remembers the answer."
    fi
  fi
}

cmd_grant() {
  local key id name
  echo "What each identity app needs. Nothing here grants anything: a first grant is a click."
  while IFS="$TAB" read -r key id name; do
    [ -n "$key" ] || continue
    [ -z "$key_arg" ] || [ "$key" = "$key_arg" ] || continue
    grant_one "$key" "$id" "$name"
  done <<EOF
$IDS
EOF
  if [ "$do_open" = 1 ] && [ -n "$OPEN_BIN" ]; then
    "$OPEN_BIN" "x-apple.systempreferences:com.apple.preference.security?${FIRST_ANCHOR:-Privacy}" 2>/dev/null || true
  fi
  return 0
}

# ── clean ────────────────────────────────────────────────────────────────────
cmd_clean() {
  local rows s c why last="" shown
  if [ "$DB_OK" = 0 ]; then
    echo "The system privacy database cannot be read from here (this terminal has no Full Disk Access),"
    echo "so the stale rows cannot be listed. Run it from a terminal that has."
    return 1
  fi
  rows="$(stale_rows)"
  ! spotlight_answers || STALE_NOTE=""
  if [ -z "$rows" ]; then
    echo "No stale row: nothing is keyed by a file that is gone, by one build of a tool, or by an app that is gone."
    [ -z "$STALE_NOTE" ] || echo "$STALE_NOTE"
    return 0
  fi
  echo "Rows to remove. Nothing here removes one: macOS does not let a command remove a row keyed by"
  echo "a path (tccutil answers -10814), so each is named with the list it is in. Select it there and"
  echo "press the minus button."
  while IFS="$TAB" read -r s c why; do
    [ -n "$s" ] || continue
    if [ "$s" != "$last" ]; then
      echo
      echo "$(kind_field "$s" 4)   (open \"x-apple.systempreferences:com.apple.preference.security?$(kind_field "$s" 3)\")"
      last="$s"
    fi
    case "$c" in
      /*) shown="${c##*/}"
          printf '  "%s"   %s\n      %s\n' "$shown" "$why" "$(da_short "$c")" ;;
      *)  printf '  %s   %s\n      or try: tccutil reset %s %s   (not measured for an app that is gone)\n' \
            "$c" "$why" "${s#kTCCService}" "$c" ;;
    esac
  done <<EOF
$rows
EOF
  [ -z "$STALE_NOTE" ] || { echo; echo "$STALE_NOTE"; }
  return 0
}

# ── pending ──────────────────────────────────────────────────────────────────
# What somebody has to do, one line each. With the database unreadable nothing
# is known about a grant and nothing is said: an item that cannot be cleared
# by doing what it says is worse than none.
cmd_pending() {
  local key id name miss n
  while IFS="$TAB" read -r key id name; do
    [ -n "$key" ] || continue
    if [ ! -x "$ROOT/$name.app/Contents/MacOS/$name" ]; then
      printf 'The identity app %s is not installed yet\tidentity-install\n' "$name"
      continue
    fi
    [ "$DB_OK" = 1 ] || continue
    miss="$(missing_of "$key" "$id")"
    [ -z "$miss" ] || printf 'Grant the app %s: %s\tprivacy grant %s --open\n' "$name" "$miss" "$key"
  done <<EOF
$IDS
EOF
  # Rows named after a Claude Code version or a store path are an item of
  # `pending` already (pending-setup.sh, through claude-tcc): only what that
  # item leaves out is counted here, so the same rows are not listed twice.
  if [ "$DB_OK" = 1 ]; then
    n="$(stale_rows | grep -v -e 'one version of Claude Code' -e 'one build in the Nix store' | grep -c . || true)"
    [ "$n" -eq 0 ] || printf '%s privacy rows for files or apps that are gone, to remove by hand\tprivacy clean\n' "$n"
  fi
  return 0
}

case "$cmd" in
  status) cmd_status ;;
  grant) cmd_grant ;;
  clean) cmd_clean ;;
  pending) cmd_pending ;;
esac
