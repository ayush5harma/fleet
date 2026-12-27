#!/usr/bin/env bash
# The protected locations the switch's terminal reads or writes, which feature
# needs each, and how to ask macOS about one without changing anything. The one
# place that names them for that question (2026-12-23).
#
# Per location and not "is Full Disk Access on": macOS 27.3 is reported to let
# the grant be limited to chosen folders, so the whole grant is no longer what
# a terminal needs. Nothing here assumes a folder grant works for a location
# (whether one covers another app's container is unknown): it asks.
#
# TWO KINDS, by what macOS does without the grant (the `ask` column).
# quiet: the Full-Disk-Access-only places (Safari, Messages and its
# attachments, Time Machine's preferences, and Reduce Motion, which no read can
# prove), refused without a dialog. Read from every context, attended or not,
# as the switch read Safari's bookmarks and the Messages database before this
# table.
# asks: another app's container (TextEdit, the Notification Center), Desktop,
# Documents, Downloads, iCloud Drive and the cloud Drive, which macOS can ask
# about. Read only when someone is there to answer; unattended (launchd, a
# hook, the switch) they are reported as not checked.
#
# NOT MEASURED: whether a read of an `asks` place raises the dialog on a Mac
# that declined the grant; that Safari's container, which the old switch never
# read, is refused without one; and that macOS cannot refuse a write where a
# read succeeded (TextEdit, Time Machine and the widgets are proved by a read;
# Reduce Motion alone is treated as unprovable).
#
# So a terminal holding the whole grant has its privacy database read and no
# folder opened, and after a read that does not answer no other is tried: the
# quiet rows come first, so that a waiting dialog cannot hide them.
#
# WHAT A READ SAYS. The reason decides. A link whose target is not there is
# `absent`; a link into a refused folder, and a child of one, are `refused`,
# never `absent` (`test -e` says no for both, so nothing here asks it).
#
# Known and not in this table: pending-setup.sh reads the Office and OneDrive
# containers with no row (so before this file); the downloads-sweep agent reads
# Downloads and Desktop under launchd, which is its own grant and not the
# terminal's.
#
# Sourced, after paths.sh's sc_load_paths, or run:
#   disk-access.sh report    a line per finding, "tag<TAB>label<TAB>skipped
#                            <TAB>warning", tag refused, unanswered or
#                            unchecked (no warning); silent when there is
#                            nothing to say
#   disk-access.sh ready     exit 0 when every needed row is readable or
#                            absent, 1 when one is refused, 2 when none is and
#                            one could not be told (unanswered, unchecked,
#                            unknown, unproven). Nothing is read after a row
#                            that does not answer, so a refusal behind it is
#                            not seen and the answer is 2: never 0.
# `grant-fda --check` exits the same way.
#
# DA_ATTENDED=1 or 0 says whether someone is there to answer a prompt; unset,
# it is whether stdin is a terminal. A caller running as root's child must set
# 0: `sudo` leaves the terminal on stdin.
#
# bash 3.2: activation runs it with /bin/bash.
# Test seams: SC_DA_ROOT goes in front of the /Library paths; SC_PATHS_ENV
# (paths.sh); DA_TIMEOUT; DRIVE_VIEWER_STAMP_DIR (html-sidecars).

declare -F sc_feature_off >/dev/null || . "$(dirname "${BASH_SOURCE[0]}")/paths.sh"

# scripts/bootstrap.sh carries a copy of this block: it runs before there is a
# checkout to source it from. test/disk-access holds the two equal.
# BEGIN disk-access whole grant
# The SYSTEM TCC database, deliberately: `~/Library/Application Support/
# com.apple.TCC/` DOES NOT EXIST on macOS 27 (measured 2026-09-12, 27.0
# 26A428). The system file is there on every Mac as `-rw-r--r-- root wheel`:
# its permissions let anyone read it, so TCC is the only thing that can refuse,
# which is what makes it a probe. Measured the same day: a launchd-spawned
# /bin/sh got `head: ... Operation not permitted` (rc 1) on it while a terminal
# holding Full Disk Access read it (rc 0).
DA_TCC_DB="${SC_DA_ROOT:-}/Library/Application Support/com.apple.TCC/TCC.db"
da_full_grant() { /usr/bin/head -c 1 "$DA_TCC_DB" >/dev/null 2>&1; }
# END disk-access whole grant

_da_on() {
  local f
  for f in "$@"; do sc_feature_off "$f" && return 1; done
  return 0
}

_da_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@"; }  # id kind ask probe folder label needed-by skipped

# A cloud folder is shared by several features: each adds itself.
_da_add() { _da_who="${_da_who:+$_da_who, }$1"; _da_what="${_da_what:+$_da_what, }$2"; }

_da_under() {  # _da_under <root> <path>...: one of the paths is inside root
  local root="$1" p
  shift
  [ -n "$root" ] || return 1
  for p in "$@"; do
    case "$p" in "$root"/*) return 0 ;; esac
  done
  return 1
}

# Would the switch's html-sidecars job write anything? Its own gate, from the
# stamps drive-viewer-deploy leaves. It walks the Drive either way, but with no
# recorded viewer there is nothing for a refusal to cost.
_da_viewer() {
  local dir="${DRIVE_VIEWER_STAMP_DIR:-$HOME/.cache/system-config/drive-viewer}" kind
  kind="$(sc_account_kind "${SC_DRIVE_ACCOUNT:-}")"
  [ "$(/usr/bin/head -n 1 "$dir/$kind.access" 2>/dev/null | tr -d '[:space:]')" = MYSELF ] ||
    [ "$(/usr/bin/head -n 1 "$dir/$kind.signing" 2>/dev/null | tr -d '[:space:]')" = v1 ]
}

# da_rows: the table, only the rows this Mac's enabled features need. `kind` is
# file or dir (a read answers), or whole (a write no read can predict, so only
# the whole grant proves it). `ask` is quiet or asks, as above. `label` is what
# a warning calls the folder: a cloud folder's path holds an account address.
da_rows() {
  local c="$HOME/Library/Containers" sys="${SC_DA_ROOT:-}/Library/Preferences"
  local msg="${MESSAGES_SOURCE_DIR:-$HOME/Library/Messages}"
  local drive="${SC_MY_DRIVE:-}"
  local icloud="${SC_ICLOUD:-$HOME/Library/Mobile Documents/com~apple~CloudDocs}"
  local docs="${SC_DOCUMENTS_TARGET:-}" desk="${SC_DESKTOP_TARGET:-}" gate="${SC_FINDER_GATE:-}"
  local copies="${SC_MESSAGES_BACKUP_DIR:-}"
  local _da_who="" _da_what=""

  # quiet: macOS refuses these without asking.
  _da_on safariSettings && _da_row safari file quiet \
    "$c/com.apple.Safari/Data/Library/Preferences/com.apple.Safari.plist" "$c/com.apple.Safari" \
    "Safari" safariSettings "Safari settings are not applied"
  if [ "${SC_MESSAGES_BACKUP:-0}" = 1 ]; then
    _da_row messages file quiet "$msg/chat.db" "$msg" "Messages" \
      messagesBackup "the Messages backup is not made"
    # A row of its own: a folder grant on Messages is reported to reach the
    # database and not the attachments.
    _da_row message-files dir quiet "$msg/Attachments" "$msg/Attachments" "Messages attachments" \
      messagesBackup "Messages attachments are not copied"
  fi
  if _da_on macosDefaults; then
    _da_row timemachine file quiet "$sys/com.apple.TimeMachine.plist" "$sys" "Time Machine preferences" \
      macosDefaults "Time Machine's new-disk prompt stays on"
    # nix-darwin writes it under set -e before every other step, so a refusal
    # here ends the switch rather than skipping something.
    _da_row reduce-motion whole quiet "$HOME/Library/Preferences/com.apple.universalaccess.plist" "$HOME/Library/Preferences" \
      "Reduce Motion" macosDefaults "the switch stops where it writes Reduce Motion"
  fi

  # asks: macOS can raise a dialog for these.
  _da_on macosDefaults && _da_row textedit dir asks "$c/com.apple.TextEdit/Data/Library/Preferences" \
    "$c/com.apple.TextEdit" "TextEdit" macosDefaults "TextEdit's plain-text settings are not written"
  _da_on finderDefaults && _da_row widgets dir asks \
    "$c/com.apple.notificationcenterui/Data/Library/Preferences" "$c/com.apple.notificationcenterui" \
    "desktop widgets" finderDefaults "desktop widgets are not removed"

  # The cloud folders: every job a switch queues that reads or writes one
  # (hosts/common/home/{activation,claude,fleet}.nix, switch-drive-jobs.sh).
  if [ -n "$drive" ]; then
    # --artifacts and --archive-backfill.
    _da_on claudeCode && _da_add claudeCode "artifacts and the conversation archive are left alone"
    _da_on claudeCode claudeHive && _da_add claudeHive "agent memory is not linked"
    _da_on filing && _da_add filing "filing is skipped"
    # resilience-backup --hive-only reads the hive here wherever it writes.
    _da_on backups && _da_add backups "the backup's copy of agent memory is not made"
    [ "${SC_FLEET:-0}" = 1 ] && _da_add fleet "findings and memory are not exported"
    _da_viewer && _da_add sidecars "pages get no viewer link"
    [ "${SC_MESSAGES_BACKUP:-0}" = 1 ] && _da_under "$drive" "$copies/." && _da_add messagesBackup "the Messages copy has nowhere to go"
    _da_under "$drive" "$docs" "$desk" "$gate/." && _da_add finderTree "the Finder tree is not wired"
    [ -z "$_da_who" ] || _da_row drive dir asks "$drive" "$drive" "Google Drive" "$_da_who" "$_da_what"
  fi

  _da_who=""; _da_what=""
  [ "${SC_ICLOUD_FILING:-0}" = 1 ] && _da_on filing && _da_add icloudFiling "iCloud filing is skipped"
  _da_on bootstrapCopy && _da_add bootstrapCopy "the bootstrapper is not copied to iCloud"
  _da_on sshKeySync && _da_add sshKeySync "SSH keys are not restored"
  _da_on backups && [ "${SC_RESILIENCE_DEST:-}" = icloud ] && _da_add backups "the backup's copy of agent memory is not made"
  [ "${SC_MESSAGES_BACKUP:-0}" = 1 ] && _da_under "$icloud" "$copies/." && _da_add messagesBackup "the Messages copy has nowhere to go"
  if _da_on safariBridge || _da_on wblock; then _da_add "safariBridge or wblock" "the signing identity is not imported"; fi
  [ -n "${SC_SAFARI_EXTENSIONS_DIR:-}" ] && _da_add safariIosExport "the Safari iOS build is not handed over"
  [ -f "${SC_SYSTEM_REPO:-/nonexistent}/secrets.env.age" ] && _da_add secrets "secrets are not restored"
  _da_under "$icloud" "$docs" "$desk" "$gate/." && _da_add finderTree "the Finder tree is not wired"
  [ -z "$_da_who" ] || _da_row icloud dir asks "$icloud" "$icloud" "iCloud Drive" "$_da_who" "$_da_what"

  # The Finder tree (finderTree.enable) moves what is in these into the cloud.
  # Once it has, Desktop and Documents are links and it leaves them alone
  # (hosts/common/finder-tree.nix), so there is nothing left to allow.
  [ -n "$desk" ] && [ ! -L "$HOME/Desktop" ] && _da_row desktop dir asks "$HOME/Desktop" "$HOME/Desktop" \
    "Desktop" finderTree "Desktop is not moved into the tree"
  [ -n "$docs" ] && [ ! -L "$HOME/Documents" ] && _da_row documents dir asks "$HOME/Documents" "$HOME/Documents" \
    "Documents" finderTree "Documents is not moved into the tree"
  [ -n "$gate" ] && _da_row downloads dir asks "$HOME/Downloads" "$HOME/Downloads" \
    "Downloads" finderTree "the Downloads inbox is not restored"
  return 0
}

# _da_reason <error text>: what a failed read or stat means.
_da_reason() {
  case "$1" in
    *"Operation not permitted"* | *"Permission denied"*) echo refused ;;
    *"No such file or directory"* | *"Not a directory"*) echo absent ;;
    *) echo unknown ;;
  esac
}

# da_probe <file|dir|whole> <path>: readable, refused, absent (never made: an
# app never opened has no container), unanswered (no answer in time, which a
# waiting prompt looks like), unknown (any other error: a sick mount is not a
# privacy refusal) or unproven. One byte or one listing, output discarded.
da_probe() {
  local err rc
  case "$1" in
    whole) if da_full_grant; then echo readable; else echo unproven; fi; return 0 ;;
    # The slash: without it a link whose target cannot be reached lists itself.
    dir) set -- /bin/ls "$2/" ;;
    *) set -- /usr/bin/head -c 1 "$2" ;;
  esac
  err="$( { LC_ALL=C /usr/bin/perl -e 'alarm shift; exec {$ARGV[0]} @ARGV or exit 127' \
    "${DA_TIMEOUT:-10}" "$@" </dev/null >/dev/null; } 2>&1 )"
  rc=$?
  case "$rc" in
    0) echo readable ;;
    142) echo unanswered ;;  # 128 + SIGALRM
    *) _da_reason "$err" ;;
  esac
}

# da_absent <folder>: nothing is there. For the guide, which opens nothing: a
# stat, and its reason, so that a child of a refused folder is not called gone.
da_absent() {
  local err
  err="$(LC_ALL=C /usr/bin/stat "$1/" 2>&1 >/dev/null)" && return 1
  [ "$(_da_reason "$err")" = absent ]
}

_da_attended() {
  case "${DA_ATTENDED:-}" in
    1) return 0 ;;
    0) return 1 ;;
  esac
  [ -t 0 ]
}

# _da_context: asked once, before a loop takes stdin over.
_da_context() {
  _da_full=0; _da_can_ask=0
  da_full_grant && _da_full=1
  _da_attended && _da_can_ask=1
  return 0
}

_da_state() {  # _da_state <kind> <ask> <probe>: after _da_context
  if [ "$2" = asks ] && [ "$_da_full" = 0 ] && [ "$_da_can_ask" = 0 ]; then echo unchecked
  else da_probe "$1" "$3"
  fi
}

# da_survey: state, id, folder, label, needed-by, skipped -- one line per
# needed row. With the whole grant nothing is opened: every row is readable.
# Nothing is tried after a row that did not answer: each wait is DA_TIMEOUT.
da_survey() {
  local id kind ask probe folder label who what state stop=0 _da_full _da_can_ask
  _da_context
  while IFS="$(printf '\t')" read -r id kind ask probe folder label who what; do
    if [ "$_da_full" = 1 ]; then state=readable
    elif [ "$stop" = 1 ]; then state=unchecked
    else state="$(_da_state "$kind" "$ask" "$probe")"
    fi
    [ "$state" != unanswered ] || stop=1
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$state" "$id" "$folder" "$label" "$who" "$what"
  done < <(da_rows)
}

# _da_verdict: what a whole survey (stdin) amounts to: 0, 1 or 2 as above.
_da_verdict() {
  local state rest v=0
  while IFS="$(printf '\t')" read -r state rest; do
    case "$state" in
      readable | absent | "") ;;
      refused) v=1 ;;
      *) [ "$v" = 1 ] || v=2 ;;
    esac
  done
  return "$v"
}

# da_warning <refused|unanswered> <label> <needed-by> <skipped>: one row's line
# for the switch, whose summary cuts it at 110 columns (lib/switch-ui.sh). A
# folder several features share has more steps than that holds.
da_warning() {
  local line n
  if [ "$1" = unanswered ]; then
    printf 'WARNING: no answer from macOS for %s; the rest was not checked (grant-fda --check).' "$2"
    return 0
  fi
  line="WARNING: macOS refuses $2 -- skipped: $4."
  if [ "${#line}" -gt 110 ]; then
    n="$(printf '%s' "$3" | awk -F', ' '{ print NF }')"
    line="WARNING: macOS refuses $2 -- skipped: the steps of $n features (grant-fda lists them)."
  fi
  printf '%s' "$line"
}

da_short() {  # da_short <path>: under HOME written with ~
  case "$1" in
    "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# da_report: what a switch and `pending` say. Nothing at all, and no probe,
# for a terminal holding the whole grant.
da_report() {
  local out state id folder label who what warning
  da_full_grant && return 0
  out="$(da_survey)"
  while IFS="$(printf '\t')" read -r state id folder label who what; do
    case "$state" in
      refused | unanswered) warning="$(da_warning "$state" "$label" "$who" "$what")" ;;
      unchecked) warning="" ;;
      *) continue ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "$state" "$label" "$what" "$warning"
  done <<< "$out"
  return 0
}

# da_ready: a gate's question, stricter than a report's.
da_ready() { da_survey | _da_verdict; }

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -u
  sc_load_paths
  case "${1:-}" in
    rows) da_rows ;;
    survey) da_survey ;;
    report) da_report ;;
    ready) da_ready ;;
    *) echo "usage: disk-access.sh rows|survey|report|ready" >&2; exit 64 ;;
  esac
fi
