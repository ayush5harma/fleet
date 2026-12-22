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
# PROMPTS. Some of these (other apps' containers, Desktop, Documents,
# Downloads, iCloud Drive, a cloud Drive) are of the kinds macOS normally asks
# about with a dialog. WHETHER THESE PROBES RAISE ONE ON A MAC THAT DECLINED
# THE GRANT IS NOT MEASURED. So a terminal holding the whole grant is asked
# nothing else, those folders are not opened unattended (launchd, a hook, the
# switch) and are reported as not checked, and the first one that does not
# answer is the last one asked.
#
# A write is proved by a read (TextEdit, Time Machine, the widgets): that macOS
# cannot refuse the write where the read succeeds is not measured either.
# Reduce Motion alone is treated as unprovable.
#
# Sourced, after paths.sh's sc_load_paths, or run:
#   disk-access.sh report    a line per finding, "tag<TAB>folders<TAB>skipped",
#                            tag refused, unanswered or unchecked; silent when
#                            there is nothing to say
#   disk-access.sh ready     exit 0 when everything needed is proved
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

_da_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@"; }  # id kind ask probe folder needed-by skipped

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
# the whole grant proves it). `ask` is asks (opening it may raise a dialog, so
# not unattended) or quiet.
da_rows() {
  local c="$HOME/Library/Containers" sys="${SC_DA_ROOT:-}/Library/Preferences"
  local msg="${MESSAGES_SOURCE_DIR:-$HOME/Library/Messages}"
  local drive="${SC_MY_DRIVE:-}"
  local icloud="${SC_ICLOUD:-$HOME/Library/Mobile Documents/com~apple~CloudDocs}"
  local docs="${SC_DOCUMENTS_TARGET:-}" desk="${SC_DESKTOP_TARGET:-}" gate="${SC_FINDER_GATE:-}"
  local copies="${SC_MESSAGES_BACKUP_DIR:-}"
  local _da_who="" _da_what=""

  _da_on safariSettings && _da_row safari file asks \
    "$c/com.apple.Safari/Data/Library/Preferences/com.apple.Safari.plist" "$c/com.apple.Safari" \
    safariSettings "Safari settings are not applied"
  if _da_on macosDefaults; then
    _da_row textedit dir asks "$c/com.apple.TextEdit/Data/Library/Preferences" "$c/com.apple.TextEdit" \
      macosDefaults "TextEdit's plain-text settings are not written"
    _da_row timemachine file quiet "$sys/com.apple.TimeMachine.plist" "$sys" \
      macosDefaults "Time Machine's new-disk prompt is not turned off"
    # nix-darwin writes it under set -e before every other step, so a refusal
    # here ends the switch rather than skipping something.
    _da_row reduce-motion whole quiet "$HOME/Library/Preferences/com.apple.universalaccess.plist" "$HOME/Library/Preferences" \
      macosDefaults "the switch stops where it writes Reduce Motion"
  fi
  _da_on finderDefaults && _da_row widgets dir asks \
    "$c/com.apple.notificationcenterui/Data/Library/Preferences" "$c/com.apple.notificationcenterui" \
    finderDefaults "desktop widgets are not removed"
  if [ "${SC_MESSAGES_BACKUP:-0}" = 1 ]; then
    _da_row messages file quiet "$msg/chat.db" "$msg" messagesBackup "the Messages backup is not made"
    # A row of its own: a folder grant on Messages is reported to reach the
    # database and not the attachments.
    _da_row message-files dir quiet "$msg/Attachments" "$msg/Attachments" \
      messagesBackup "Messages attachments are not copied"
  fi

  # The cloud folders: every job a switch queues that reads or writes one
  # (hosts/common/home/{activation,claude,fleet}.nix, switch-drive-jobs.sh).
  if [ -n "$drive" ]; then
    # --artifacts and --archive-backfill.
    _da_on claudeCode && _da_add claudeCode "the artifacts folder is not tidied and the conversation archive is not filled"
    _da_on claudeCode claudeHive && _da_add claudeHive "agent memory is not linked"
    _da_on filing && _da_add filing "filing is skipped"
    # resilience-backup --hive-only reads the hive here wherever it writes.
    _da_on backups && _da_add backups "the backup's copy of agent memory is not made"
    [ "${SC_FLEET:-0}" = 1 ] && _da_add fleet "findings and memory are not exported"
    _da_viewer && _da_add sidecars "pages get no viewer link"
    [ "${SC_MESSAGES_BACKUP:-0}" = 1 ] && _da_under "$drive" "$copies/." && _da_add messagesBackup "the Messages copy has nowhere to go"
    _da_under "$drive" "$docs" "$desk" "$gate/." && _da_add finderTree "the Finder tree is not wired"
    [ -z "$_da_who" ] || _da_row drive dir asks "$drive" "$drive" "$_da_who" "$_da_what"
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
  [ -z "$_da_who" ] || _da_row icloud dir asks "$icloud" "$icloud" "$_da_who" "$_da_what"

  # The Finder tree (finderTree.enable) moves what is in these into the cloud.
  # Once it has, Desktop and Documents are links and it leaves them alone
  # (hosts/common/finder-tree.nix), so there is nothing left to allow.
  [ -n "$desk" ] && [ ! -L "$HOME/Desktop" ] && _da_row desktop dir asks "$HOME/Desktop" "$HOME/Desktop" finderTree "Desktop is not moved into the tree"
  [ -n "$docs" ] && [ ! -L "$HOME/Documents" ] && _da_row documents dir asks "$HOME/Documents" "$HOME/Documents" finderTree "Documents is not moved into the tree"
  [ -n "$gate" ] && _da_row downloads dir asks "$HOME/Downloads" "$HOME/Downloads" finderTree "the Downloads inbox is not restored"
  return 0
}

# da_probe <file|dir|whole> <path>: readable, refused, absent (never made: an
# app never opened has no container), unanswered (no answer in time, which a
# waiting prompt looks like), unknown (any other error: a sick mount is not a
# privacy refusal) or unproven. One byte or one listing, output discarded. The
# reason decides, because a refused parent also makes `test -e` say no.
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
    *) case "$err" in
         *"Operation not permitted"* | *"Permission denied"*) echo refused ;;
         *"No such file or directory"* | *"Not a directory"*) echo absent ;;
         *) echo unknown ;;
       esac ;;
  esac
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

# da_survey: state, id, folder, needed-by, skipped -- one line per needed row.
# Nothing is asked after a row that did not answer: each wait is DA_TIMEOUT.
da_survey() {
  local id kind ask probe folder who what state stop=0 _da_full _da_can_ask
  _da_context
  while IFS="$(printf '\t')" read -r id kind ask probe folder who what; do
    if [ "$stop" = 1 ]; then state=unchecked; else state="$(_da_state "$kind" "$ask" "$probe")"; fi
    [ "$state" != unanswered ] || stop=1
    printf '%s\t%s\t%s\t%s\t%s\n' "$state" "$id" "$folder" "$who" "$what"
  done < <(da_rows)
}

da_short() {  # da_short <path>: under HOME written with ~
  case "$1" in
    "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
    *) printf '%s' "$1" ;;
  esac
}

_da_list() {  # _da_list <list> <folder>: comma-joined, each folder once
  case ", $1, " in
    *", $2, "*) printf '%s' "$1" ;;
    *) printf '%s%s' "${1:+$1, }" "$2" ;;
  esac
}

# da_report: what a switch and `pending` say. Nothing at all, and no probe,
# for a terminal holding the whole grant.
da_report() {
  local out state id folder who what
  local refused="" refused_what="" waiting="" waiting_what="" unchecked="" unchecked_what=""
  da_full_grant && return 0
  out="$(da_survey)"
  while IFS="$(printf '\t')" read -r state id folder who what; do
    case "$state" in
      refused) refused="$(_da_list "$refused" "$(da_short "$folder")")"; refused_what="${refused_what:+$refused_what; }$what" ;;
      unanswered) waiting="$(da_short "$folder")"; waiting_what="$what" ;;
      unchecked) unchecked="$(_da_list "$unchecked" "$(da_short "$folder")")"; unchecked_what="${unchecked_what:+$unchecked_what; }$what" ;;
    esac
  done <<< "$out"
  [ -z "$refused" ] || printf 'refused\t%s\t%s\n' "$refused" "$refused_what"
  [ -z "$waiting" ] || printf 'unanswered\t%s\t%s\n' "$waiting" "$waiting_what"
  [ -z "$unchecked" ] || printf 'unchecked\t%s\t%s\n' "$unchecked" "$unchecked_what"
  return 0
}

# da_ready: a gate's question, stricter than a report's. The whole grant, or
# every needed location answering; anything else is a no, at the first one.
da_ready() {
  local id kind ask probe folder who what _da_full _da_can_ask
  _da_context
  [ "$_da_full" = 0 ] || return 0
  while IFS="$(printf '\t')" read -r id kind ask probe folder who what; do
    case "$(_da_state "$kind" "$ask" "$probe")" in
      readable | absent) ;;
      *) return 1 ;;
    esac
  done < <(da_rows)
  return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -u
  sc_load_paths
  case "${1:-}" in
    rows) da_rows ;;
    survey) da_survey ;;
    report) da_report ;;
    ready) da_ready ;;
    *) echo "usage: disk-access.sh rows|survey|report|ready" >&2; exit 2 ;;
  esac
fi
