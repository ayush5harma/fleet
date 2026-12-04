#!/usr/bin/env bash
# The local-only credentials a fresh Mac cannot recreate, as ONE table for the
# scripts that must agree on it: sync-credentials (restores them from, and
# captures them into, secrets.env.age; issue #202), erase-readiness (reports
# a live one the secrets do not hold; issue #210) and git-wip (never puts one
# in a snapshot). Until 2026-10-22 erase-readiness carried its own copy of
# these rows, and a row added to one list only would have been restored but
# never reported, or the reverse.
#
# The table is this Mac's own declaration (sc.credentials in
# hosts/common/sc.nix), rendered at every switch to
# /etc/system-config/credential-table and read here. Until 2026-12-03 the
# rows were typed in this file, each scoped to the name of a role, so a Mac
# of any other label could be given none and whoever took the configuration
# inherited seven rows for tools they do not have (issue #359). One line per
# declaration, fields split on "|":
#   file|<name>|<path under $HOME>|<mode>|<held: 1 or 0>
#   dir|<path under $HOME>|<mode>       a directory kept at that mode
#   tablepro|<1 or 0>                   TablePro's support folder, below
# held=0 is a credential this Mac knows the name of and never restores,
# checks or captures: it is still kept out of every git snapshot, which is
# all git-wip reads these rows for. Blank lines and "#" lines are skipped.
#
# Sourcing sets (and runs nothing else):
#   CRED_FILES        'name|path|mode|held' rows, in the table's order
#   CRED_DIRS         'path|mode' rows
#   CRED_TABLEPRO     1 when this Mac keeps TablePro's support folder
#   CRED_TABLE_STATE  ok, absent (no table: a generation older than this
#                     script, or nothing switched yet) or bad (a line this
#                     reader refuses; nothing of the table is used then)
#   CRED_TABLE_WHY    one line for a human when the state is not ok
# A reader must not treat absent or bad as "nothing declared": an empty
# table is rendered too, so a missing one says nothing about what this Mac
# holds. The table is the one beside paths.env, so a suite that points
# SC_PATHS_ENV at a scratch rendering never reads the Mac's own;
# SC_CRED_TABLE names another file outright (the suites' scratch tables).
#
# Each file travels as ONE secret, CRED_<NAME>_B64 (cred_secret_name below),
# holding the base64 of its exact bytes on one line. Until 2026-10-26 they
# were plain 0600 copies in the iCloud Credentials folder, which the owner
# keeps without Advanced Data Protection, so Apple held the keys; those
# copies are now only a restore fallback, and `sync-credentials
# --purge-icloud` deletes each once its secret matches it.
# shellcheck disable=SC2034  # every name here is read by the scripts that source it

CRED_TABLE="${SC_CRED_TABLE:-$(dirname "${SC_PATHS_ENV:-/etc/system-config/paths.env}")/credential-table}"

# TablePro's support folder (saved database connections) travels as one zip:
# restored only into a folder with no connections.json, captured when that
# file differs from the one in the stored zip. The zip a capture replaces is
# kept as the PREV secret, as the iCloud copy kept TABLEPRO_PREV. The one
# folder sync-credentials knows how to pack, so it is a switch in the table
# rather than a row.
TABLEPRO_NAME='tablepro'
TABLEPRO_ZIP='tablepro-support.zip'
TABLEPRO_PREV='tablepro-support.prev.zip'   # the zip a capture replaced
TABLEPRO_DEST='Library/Application Support/TablePro'
TABLEPRO_MARKER='connections.json'

# _cred_rel_ok <path>: a path under $HOME and nowhere else. The table is
# root's file in /etc, but every destination a restore writes comes from
# it, so a line is judged here as well as by the option's type.
# Letters, digits, ".", "_", "-", space and "/" only: scripts/lib/git-wip.sh
# pastes a path into an extglob and an ERE, and one unbalanced "(" or "["
# emptied its whole deny list without a word (the review of #359).
_cred_rel_ok() {
  case "$1" in
    ''|/*|*/|*//*|..|../*|*/..|*/../*|.|./*|*/.|*/./*) return 1 ;;
    *[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._\ /-]*) return 1 ;;
  esac
  return 0
}
_cred_mode_ok() { case "$1" in [0-7][0-7][0-7]) return 0 ;; esac; return 1; }
# Letters spelled out: /bin/bash 3.2 under a UTF-8 locale reads [a-z] by
# collation, which lets capitals through.
_cred_name_ok() {
  case "$1" in
    ''|[.-]*|*[!abcdefghijklmnopqrstuvwxyz0123456789.-]*) return 1 ;;
  esac
  return 0
}

# cred_table_load: read CRED_TABLE into the names above. Whole or nothing:
# one refused line empties everything, so a half-read table can never
# restore some rows and leave the snapshot's deny list short of the rest.
cred_table_load() {
  local kind a b c d extra n=0
  CRED_FILES=() CRED_DIRS=() CRED_TABLEPRO=0 CRED_TABLE_STATE=ok CRED_TABLE_WHY=''
  if [ ! -f "$CRED_TABLE" ] || [ ! -r "$CRED_TABLE" ]; then
    CRED_TABLE_STATE=absent
    CRED_TABLE_WHY="no credential table at $CRED_TABLE (a switch renders it; this Mac's generation is older than this script)"
    return 0
  fi
  while IFS='|' read -r kind a b c d extra || [ -n "$kind" ]; do
    n=$((n + 1))
    case "$kind" in
      ''|'#'*) [ -z "$a$b$c$d$extra" ] || case "$kind" in '#'*) ;; *) CRED_TABLE_STATE=bad ;; esac ;;
      file)
        if _cred_name_ok "$a" && _cred_rel_ok "$b" && _cred_mode_ok "$c" && { [ "$d" = 1 ] || [ "$d" = 0 ]; } && [ -z "$extra" ]; then
          CRED_FILES+=("$a|$b|$c|$d")
        else CRED_TABLE_STATE=bad; fi ;;
      dir)
        if _cred_rel_ok "$a" && _cred_mode_ok "$b" && [ -z "$c$d$extra" ]; then CRED_DIRS+=("$a|$b")
        else CRED_TABLE_STATE=bad; fi ;;
      tablepro)
        if { [ "$a" = 1 ] || [ "$a" = 0 ]; } && [ -z "$b$c$d$extra" ]; then CRED_TABLEPRO=$a
        else CRED_TABLE_STATE=bad; fi ;;
      *) CRED_TABLE_STATE=bad ;;
    esac
    [ "$CRED_TABLE_STATE" = ok ] || break
  done < "$CRED_TABLE"
  if [ "$CRED_TABLE_STATE" = bad ]; then
    CRED_FILES=() CRED_DIRS=() CRED_TABLEPRO=0
    CRED_TABLE_WHY="the credential table at $CRED_TABLE holds a line this script refuses (line $n); nothing of it is used"
  fi
  return 0
}
cred_table_load

# cred_held <row>: whether this Mac restores, checks and captures the row.
cred_held() { case "$1" in *'|1') return 0 ;; esac; return 1; }

# cred_secret_name <name>: the secret holding that file, CRED_<NAME>_B64, NAME
# being the row's name uppercased with every non-alphanumeric character as
# `_` (ssh-id.pub -> CRED_SSH_ID_PUB_B64, tablepro-support.zip ->
# CRED_TABLEPRO_SUPPORT_ZIP_B64).
cred_secret_name() {
  printf 'CRED_%s_B64' "$(printf '%s' "$1" | LC_ALL=C tr '[:lower:]' '[:upper:]' | LC_ALL=C tr -c 'A-Z0-9' '_')"
}
