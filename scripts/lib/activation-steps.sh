#!/usr/bin/env bash
# Guarded activation steps (issue #206). Source via:
#   . "${scriptsDir}/lib/activation-steps.sh"
#
# This header is the one explanation of the mechanism; callers point here.
#
# WHY. nix-darwin's activate and home-manager's both run under `set -e`, so a
# step that exits non-zero ends the switch where it stands: after /etc and
# launchd, before the installers, `pending` and the completion stamp (review
# F6). So no step that can fail is called bare or with `|| true`; each is
#
#   act_run <name> <command> [args...]
#
# and its class is a row of activation-steps.tsv:
#
#   required   stops the switch with the step's own status after one ERROR
#              line. Only preActivation runs these (hosts/common/
#              activation-steps.nix refuses anything else at evaluation):
#              it is the last point at which nothing has changed yet.
#   essential  like optional, but the Mac is not set up without it, so a
#              failure also withholds activation.complete and bootstrap runs
#              the switch again (install-apps).
#   optional   one WARNING line, recorded for `pending`, and the switch goes
#              on. The status stays in $ACT_LAST_RC for the caller.
#
# The Nix side emits every call through activation-steps.nix, so a name the
# table does not list fails both host builds; act_run still refuses one at
# run time with status 2. A step is ONE command (a script, or a function that
# returns its status): it runs inside an `if`, where `set -e` is off, so a
# multi-statement body would carry on past an inner failure.
#
# THE RECORD lists the steps THIS switch could not run, one line each,
# `name<TAB>origin<TAB>epoch<TAB>detail`, in ~/.cache/system-config/
# activation.warnings, which the user owns and `pending` reads. home-manager
# steps write it directly (origin user), after act_begin_user has dropped the
# previous switch's user lines. The root block keeps its own record in the
# root state dir (/var/db/system-config, root:wheel 0700, passed from Nix)
# and act_publish_root hands it over THROUGH THE USER, replacing the
# origin=root lines, so root never writes the user's record (review F16).
# act_write_stamp then writes activation.complete, also as the user:
#   line 1  the generation that completed
#   line 2  warnings=N   (0 = clean)
# or removes it when an essential step failed.
#
# Bash 3.2-safe, and only grep/sed/cut/coreutils: home-manager's activation
# PATH is store-only and has no awk.

_ACT_TAB=$(printf '\t')
_ACT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ACT_LIB="$_ACT_DIR/$(basename "${BASH_SOURCE[0]}")"
: "${ACT_TABLE:=$_ACT_DIR/activation-steps.tsv}"
: "${ACT_ORIGIN:=user}"
: "${ACT_WARN_FILE:=${HOME:-/nonexistent}/.cache/system-config/activation.warnings}"
ACT_LAST_RC=0

# _act_row <name> <2|3>: the class (2) or hint (3) of <name>, status 1 if absent.
_act_row() {
  local _n _c _h
  while IFS="$_ACT_TAB" read -r _n _c _h; do
    [ "$_n" = "$1" ] || continue
    if [ "$2" = 2 ]; then printf '%s' "$_c"; else printf '%s' "$_h"; fi
    return 0
  done < "$ACT_TABLE"
  return 1
}
act_class() { _act_row "$1" 2; }
act_hint()  { _act_row "$1" 3; }

# Dry runs (home-manager sets DRY_RUN_CMD) write no state.
_act_dry() { [ -n "${DRY_RUN_CMD:-}" ]; }

# Defence in depth: a root caller that has not switched to the root record
# (act_root_env) writes nothing. ACT_EUID exists for the offline test.
_act_root_on_user_record() {
  [ "$ACT_ORIGIN" != root ] && [ "${ACT_EUID:-$EUID}" -eq 0 ]
}

# _act_rewrite <name> [<detail>]: the record without <name>'s line, plus one
# for <name> when a detail is given. An empty record has nothing to drop, so
# a clean switch costs no file work here (review L1).
_act_rewrite() {
  _act_dry && return 0
  _act_root_on_user_record && return 0
  [ "${ACT_ROOT_STATE_OK:-1}" -eq 1 ] || return 0
  [ -s "$ACT_WARN_FILE" ] || [ -n "${2:-}" ] || return 0
  local _tmp="$ACT_WARN_FILE.tmp.$$" _detail
  if mkdir -p "$(dirname "$ACT_WARN_FILE")" 2>/dev/null && {
       grep -v "^$1$_ACT_TAB" "$ACT_WARN_FILE" 2>/dev/null || true
       if [ -n "${2:-}" ]; then
         _detail="$(printf '%s' "$2" | tr '\t\n' '  ')"
         printf '%s\t%s\t%s\t%s\n' "$1" "$ACT_ORIGIN" "$(date +%s)" "$_detail"
       fi
     } > "$_tmp" 2>/dev/null && mv -f "$_tmp" "$ACT_WARN_FILE" 2>/dev/null; then
    return 0
  fi
  rm -f "$_tmp" 2>/dev/null
  echo "  WARNING: could not update $ACT_WARN_FILE; \`pending\` may misreport step '$1'" >&2
  return 0
}

# act_warn <name> <detail>: the one visible line plus the record.
act_warn() {
  printf '  WARNING: %s failed (%s) — %s; the switch continues and `pending` lists it\n' \
    "$1" "$2" "$(act_hint "$1" || echo 'no hint in activation-steps.tsv')" >&2
  _act_rewrite "$1" "$2"
}

act_run() {
  local _name="${1:-}" _class _rc
  shift || true
  _class="$(act_class "$_name")" || _class=""
  case "$_class" in
    required|essential|optional) ;;
    *)
      echo "ERROR: activation step '$_name' is not in $ACT_TABLE as required, essential or optional — classify it there first" >&2
      ACT_LAST_RC=2
      return 2 ;;
  esac
  if "$@"; then _rc=0; else _rc=$?; fi
  # shellcheck disable=SC2034 # read by the caller after act_run returns
  ACT_LAST_RC=$_rc
  if [ "$_rc" -eq 0 ]; then _act_rewrite "$_name"; return 0; fi
  if [ "$_class" = required ]; then
    echo "ERROR: required activation step '$_name' failed (exit $_rc) — $(act_hint "$_name"); stopping here" >&2
    return "$_rc"
  fi
  act_warn "$_name" "exit $_rc"
  return 0
}

# act_count: how many failed steps the record holds.
act_count() {
  local _n
  _n="$(grep -c . "$ACT_WARN_FILE" 2>/dev/null || true)"
  printf '%s' "${_n:-0}"
}

# act_failed_essential: prints the first recorded step whose class is
# essential; status 1 when there is none.
act_failed_essential() {
  local _line _n
  [ -s "$ACT_WARN_FILE" ] || return 1
  while IFS= read -r _line; do
    _n="${_line%%"$_ACT_TAB"*}"
    if [ "$(act_class "$_n")" = essential ]; then printf '%s' "$_n"; return 0; fi
  done < "$ACT_WARN_FILE"
  return 1
}

# _act_filter <grep-v pattern>: rewrite the record without the matching lines.
_act_filter() {
  local _tmp="$ACT_WARN_FILE.tmp.$$"
  { grep -v "$1" "$ACT_WARN_FILE" 2>/dev/null || true; } > "$_tmp" 2>/dev/null \
    && mv -f "$_tmp" "$ACT_WARN_FILE" 2>/dev/null && return 0
  rm -f "$_tmp" 2>/dev/null
  return 1
}

# act_begin_user: the first home-manager entry. Drops the previous switch's
# origin=user lines, so the record and warnings=N describe this switch only,
# the same rule act_root_begin applies to the root lines.
act_begin_user() {
  _act_dry && return 0
  _act_root_on_user_record && return 0
  [ -s "$ACT_WARN_FILE" ] || return 0
  _act_filter "^[^$_ACT_TAB]*${_ACT_TAB}user$_ACT_TAB" \
    || echo "  WARNING: could not reset $ACT_WARN_FILE; \`pending\` may list an earlier switch's failures" >&2
  return 0
}

# act_prune: drop records of steps the table no longer lists.
act_prune() {
  [ -f "$ACT_WARN_FILE" ] || return 0
  _act_dry && return 0
  local _tmp="$ACT_WARN_FILE.tmp.$$" _line _n
  : > "$_tmp" 2>/dev/null || return 0
  while IFS= read -r _line; do
    _n="${_line%%"$_ACT_TAB"*}"
    case "$(act_class "$_n")" in required|essential|optional) printf '%s\n' "$_line" >> "$_tmp" ;; esac
  done < "$ACT_WARN_FILE"
  mv -f "$_tmp" "$ACT_WARN_FILE" 2>/dev/null || rm -f "$_tmp"
}

# ── the user side of the root block's hand-over ──────────────────────────────

# act_import_root: stdin is the root block's record; it replaces every
# origin=root line of the user's record. Runs AS THE USER.
act_import_root() {
  _act_dry && return 0
  mkdir -p "$(dirname "$ACT_WARN_FILE")" || return 1
  local _tmp="$ACT_WARN_FILE.tmp.$$"
  {
    grep -v "^[^$_ACT_TAB]*$_ACT_TAB""root$_ACT_TAB" "$ACT_WARN_FILE" 2>/dev/null || true
    cat
  } > "$_tmp" && mv -f "$_tmp" "$ACT_WARN_FILE" || { rm -f "$_tmp"; return 1; }
  act_prune
}

# act_stamp_user <generation>: the completion stamp, written atomically AS THE
# USER (bootstrap reads it from $HOME). An essential failure removes it, so
# bootstrap's `managed` check sends the next run back through the switch.
act_stamp_user() {
  local _stamp="${ACT_STAMP:-$HOME/.cache/system-config/activation.complete}" _ess
  if _ess="$(act_failed_essential)"; then
    rm -f "$_stamp" || return 1
    echo "  activation.complete withheld: '$_ess' failed, so bootstrap will run the switch again" >&2
    return 0
  fi
  mkdir -p "$(dirname "$_stamp")" || return 1
  printf '%s\nwarnings=%s\n' "$1" "$(act_count)" > "$_stamp.tmp.$$" \
    && mv -f "$_stamp.tmp.$$" "$_stamp" || { rm -f "$_stamp.tmp.$$"; return 1; }
}

# ── the root side ────────────────────────────────────────────────────────────

# Run a command as the user: `sudo -H -u` in a switch, ACT_AS_USER (a command
# prefix such as `env HOME=/scratch`) in the offline tests.
_act_as_user() {
  if [ -n "${ACT_AS_USER:-}" ]; then
    # shellcheck disable=SC2086 # a command prefix, split on purpose
    $ACT_AS_USER "$@"
  else
    sudo -H -u "$ACT_USER" "$@"
  fi
}

# Run an act_* function in a fresh shell as the user, with a clean environment
# for the record's location (the user's own, not the root block's).
_act_user_call() {  # _act_user_call <fn> [args...]
  _act_as_user env -u ACT_WARN_FILE -u ACT_ORIGIN -u ACT_ROOT_STATE_OK ACT_TABLE="$ACT_TABLE" \
    /bin/bash -c '. "$1" && shift && "$@"' _ "$ACT_LIB" "$@"
}

# act_root_env <user> <user-home> <root-state-dir>: the globals the root
# block's steps read. No side effects, so every root block calls it. As root,
# the test seams are dropped and the table and state dir pinned to what Nix
# passed (review L7: sudo's env_reset keeps them out today, but a seam that
# executes a string must not be live in a root activation).
act_root_env() {
  ACT_USER="$1"
  # shellcheck disable=SC2034 # read by lib/activation-root.sh
  ACT_USERHOME="$2"
  ACT_ORIGIN=root
  # `|| ACT_EUID=0` lets the offline test take this branch without being root;
  # it can only make a run stricter: a real root takes it whatever ACT_EUID says.
  if [ "$EUID" -eq 0 ] || [ "${ACT_EUID:-}" = 0 ]; then
    # ACT_SYSTEMSETUP is executed by root (act_remote_login_release) and
    # ACT_PREV_SYSTEM decides whether sshd is turned off: both are seams too
    # (2026-12-13).
    unset ACT_AS_USER ACT_GUI_AS_USER ACT_LAUNCHCTL ACT_EUID ACT_STAMP ACT_NIX_CUSTOM_CONF \
      ACT_SYSTEMSETUP ACT_PREV_SYSTEM
    ACT_TABLE="$_ACT_DIR/activation-steps.tsv"
    ACT_ROOT_STATE="${3:-}"
  else
    : "${ACT_ROOT_STATE:=${3:-}}"
  fi
  [ -n "$ACT_ROOT_STATE" ] || ACT_ROOT_STATE_OK=0
  ACT_WARN_FILE="$ACT_ROOT_STATE/activation-warnings"
}

# The root state dir is prepared by nix-gc.nix in preActivation, before any
# of this; a symlink or a stray file there is refused, and until it is fixed
# nothing is recorded and the root stamps are skipped.
act_root_state_init() {
  if [ -n "$ACT_ROOT_STATE" ] && [ -d "$ACT_ROOT_STATE" ] && [ ! -L "$ACT_ROOT_STATE" ]; then
    ACT_ROOT_STATE_OK=1
    return 0
  fi
  echo "  WARNING: ${ACT_ROOT_STATE:-the root state dir} is not a directory — root stamps and the warnings record are unavailable this switch" >&2
  ACT_ROOT_STATE_OK=0
  return 1
}

# act_root_begin <user> <user-home> <root-state-dir>: start of the root
# block, with a fresh root record (the published copy replaces the old one).
act_root_begin() {
  act_root_env "$@"
  act_root_state_init || return 0
  : > "$ACT_WARN_FILE" 2>/dev/null || true
}

# act_publish_root: hand this switch's root record to the user's file, through
# the user. Safe to call twice (a later failure is then still counted), and
# never fails the caller: a failed hand-over is said once on stderr.
act_publish_root() {
  local _src="$ACT_WARN_FILE"
  [ "${ACT_ROOT_STATE_OK:-1}" -eq 1 ] && [ -f "$_src" ] || _src=/dev/null
  _act_user_call act_import_root < "$_src" && return 0
  echo "  WARNING: the root block's warnings could not be handed to the user's record; \`pending\` will not list them" >&2
  return 0
}

# act_write_stamp <generation>: activation.complete, as the user, last thing.
act_write_stamp() {
  _act_user_call act_stamp_user "$1"
}
