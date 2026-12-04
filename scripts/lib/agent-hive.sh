#!/usr/bin/env bash

# THE EXPORT RUNS WHERE DRIVE CAN BE READ, AND NOWHERE ELSE (2026-11-30).
# Both stamps in ~/.local/state/system-config/agent-hive were dated 11 Nov and
# the 04:00 run on 30 Nov logged 823 PermissionError lines, because the daily
# launchd agent can stat the hive but not open it: every rsync died with
# "<dest>/: open: Operation not permitted" (22,943 such lines in
# claude-hive.launchd.log), and the python snapshotter's os-level calls raised
# PermissionError on every file another process had written. The same probe
# from an agent session reproduces it: stat works, listing and reading refuse.
# The only complete run since 11 Nov was one from a terminal's switch job. So:
#   - agent_hive_reachable asks the one question that separates the two
#     contexts (can this process LIST the hive, within a bound) and the export
#     does not start when the answer is no, saying so once instead of failing a
#     thousand times;
#   - every export is verified by effect (files exist in the hive with a
#     non-zero size) before a stamp is written, and a run that wrote nothing
#     says so and exits non-zero (AGENT_HIVE_RC, read by claude-hive.sh).

# 0 when this process can list the hive within AGENT_HIVE_REACH_SECS. A stat is
# no evidence (it succeeds in the failing context), and neither is [ -w ].
agent_hive_reachable() {
  [ -d "$HIVE" ] || return 1
  run_bounded "${AGENT_HIVE_REACH_SECS:-30}" /bin/ls "$HIVE" >/dev/null 2>&1
}

# Names an export never copies, so a verification never expects them.
agent_hive_skipped_name() {   # agent_hive_skipped_name <path> <copy|archive>
  agent_hive_sensitive "$1" && return 0
  case "${1##*/}" in .lock|*.lock) return 0 ;; esac
  if [ "$2" = copy ]; then
    [ "${1##*/}" = history.jsonl ] && return 0
    case "$1" in */sessions/*) return 0 ;; esac
  fi
  return 1
}

# agent_hive_verify <source> <destination> <copy|archive>: the newest files of
# the source (AGENT_HIVE_VERIFY_MAX, default 20, so a tree of thousands costs
# one find) must exist at the destination with a non-zero size. By stat, which
# works in every context, so it can say "wrote nothing" instead of trusting
# rsync's exit status. Adds to AGENT_HIVE_EXPECTED / AGENT_HIVE_VERIFIED.
agent_hive_verify() {
  local source="$1" destination="$2" mode="$3" max="${AGENT_HIVE_VERIFY_MAX:-20}"
  local line f dest expect=0 have=0 follow=""
  [ "$DRY" -eq 0 ] || return 0
  if [ -d "$source" ]; then
    [ "$mode" != copy ] || follow="-L"
    # shellcheck disable=SC2086  # $follow is "" or one flag
    while IFS= read -r line; do
      f="${line#* }"
      agent_hive_skipped_name "$f" "$mode" && continue
      expect=$((expect + 1))
      dest="$destination/${f#"$source"/}"
      if [ -f "$dest" ] && [ "$(/usr/bin/stat -f %z "$dest" 2>/dev/null || echo 0)" -gt 0 ]; then have=$((have + 1)); fi
      [ "$expect" -lt "$max" ] || break
    done < <(/usr/bin/find $follow "$source" -type f -size +0c -exec /usr/bin/stat -f '%m %N' {} + 2>/dev/null | /usr/bin/sort -rn)
  elif [ -s "$source" ] && ! agent_hive_skipped_name "$source" "$mode"; then
    expect=1
    if [ -f "$destination" ] && [ "$(/usr/bin/stat -f %z "$destination" 2>/dev/null || echo 0)" -gt 0 ]; then have=1; fi
  fi
  AGENT_HIVE_EXPECTED=$((${AGENT_HIVE_EXPECTED:-0} + expect))
  AGENT_HIVE_VERIFIED=$((${AGENT_HIVE_VERIFIED:-0} + have))
  [ "$have" -eq "$expect" ] && return 0
  say "  WARNING: export not in the hive: $(disp "$destination") holds $have of $expect file(s) it should"
  return 1
}

# Keep selected cloud copies separate from CLI homes: a whole-home copy would
# also include credentials (2026-09-27, source layouts inspected in this repo).
agent_hive_safe() {
  local source="$1" destination="$2" source_real hive_real part current
  source_real="$(readlink -f "$source" 2>/dev/null)" || return 1
  hive_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$HIVE")" || return 1
  case "$source_real/" in "$hive_real/"*) return 1 ;; esac
  case "$hive_real/" in "$source_real/"*) return 1 ;; esac
  case "$destination" in "$HIVE/"*) ;; *) return 1 ;; esac
  [ ! -L "$HIVE" ] || return 1
  current="$HIVE"
  part="${destination#"$HIVE"/}"
  while [ -n "$part" ]; do
    current="$current/${part%%/*}"
    [ ! -L "$current" ] || return 1
    [ "$part" = "${part#*/}" ] && break
    part="${part#*/}"
  done
}

# A source that is itself a link into its own destination is already in the
# hive: there is nothing to copy, and copying it onto itself is what failed.
# Measured 2026-10-11 on the personal Mac, where ~/.codex/archived_sessions and
# ~/.gemini/config/workflows are hand-made links into the hive and every run
# logged "unsafe archive path" and "export failed" for them.
agent_hive_linked() {
  [ -L "$1" ] && [ -e "$2" ] && [ "$1" -ef "$2" ]
}

agent_hive_preflight() {
  local source="$1" root resolved path
  root="$(readlink -f "$source" 2>/dev/null)" || return 1
  [ -n "$root" ] || return 1
  while IFS= read -r -d '' path; do
    [ -L "$path" ] || continue
    resolved="$(readlink -f "$path" 2>/dev/null)" || return 1
    if [ -z "$resolved" ] || agent_hive_sensitive "$resolved"; then
      say "  WARNING: credential or broken symlink in export: $(disp "$path")"
      return 1
    fi
    case "$resolved" in "$root"|"$root"/*|/nix/store/*) continue ;; esac
    if [ -d "$resolved" ] && [ -f "$resolved/SKILL.md" ]; then continue; fi
    if [ "${path##*/}" = "${resolved##*/}" ]; then
      case "$path:$resolved" in
        */references/*:*/references/*|*/AGENTS.md:*/AGENTS.md|*/rules/*:*/rules/*|*/agents/*:*/agents/*|*/workflows/*:*/workflows/*) continue ;;
      esac
    fi
    say "  WARNING: external symlink in export: $(disp "$path")"
    return 1
  done < <(find -L "$source" -print0 2>/dev/null)
}

agent_hive_sensitive() {
  # 2026-09-27: a skill directory named debugging-and-error-recovery is
  # valid; credentials.sh reserves word matches for plain files, not dirs.
  is_key_file "$1" && return 0
  if [ ! -d "$1" ]; then
    is_credential_top "$1" && return 0
  fi
  case "${1##*/}" in
    auth.json|settings.json|config.toml|*.db|*.db-*|.envrc) return 0 ;;
  esac
  return 1
}

agent_hive_excludes() {
  local glob
  AGENT_HIVE_EXCLUDES=()
  for glob in "${CREDENTIAL_KEY_GLOBS[@]}"; do AGENT_HIVE_EXCLUDES+=("--exclude=$glob"); done
}

# agent_hive_writable DIR: give the owner write permission on everything under
# DIR that lacks it. A pack from the Nix store is 0444/0555 and rsync -a
# carries those modes into the hive; a later --delete then cannot unlink
# inside the read-only directories (the personal Mac, 2026-12-01: 1,008 "unlinkat:
# Permission denied" lines after the skill keep-list shrank the pack). Run
# before the copy so the prune can work, and after it so the hive is never
# left with a copy nobody can remove. --chmod is not enough: macOS's
# /usr/bin/rsync (openrsync, protocol 29) accepts --chmod=u+w and ignores it
# (measured the same day); rsync 3.5.2 from Nix honours it.
agent_hive_writable() {
  [ -d "$1" ] || return 0
  /usr/bin/find "$1" ! -type l ! -perm -200 -exec /bin/chmod u+w {} + 2>/dev/null || true
}

agent_hive_copy() {
  local source="$1" destination="$2"
  [ -e "$source" ] || return 0
  if agent_hive_linked "$source" "$destination"; then
    say "  already in the hive: $(disp "$source")"
    return 0
  fi
  if ! agent_hive_safe "$source" "$destination" || ! agent_hive_preflight "$source"; then
    say "  WARNING: unsafe export path: $(disp "$source") -> $(disp "$destination")"
    return 1
  fi
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] export $(disp "$source") -> $(disp "$destination")"
    return 0
  fi
  if [ -d "$source" ]; then
    agent_hive_excludes
    mkdir -p "$destination" || return 1
    agent_hive_writable "$destination"
    if ! rsync -aL --delete --chmod=u+w "${AGENT_HIVE_EXCLUDES[@]}" \
      --exclude='auth.json' --exclude='settings.json' --exclude='config.toml' \
      --exclude='history.jsonl' --exclude='sessions/' --exclude='*.db' \
      "$source/" "$destination/"; then
      say "  WARNING: export failed: $(disp "$source")"
      return 1
    fi
    agent_hive_writable "$destination"
  else
    mkdir -p "$(dirname "$destination")" || return 1
    if ! rsync -aL "$source" "$destination"; then
      say "  WARNING: export failed: $(disp "$source")"
      return 1
    fi
  fi
  agent_hive_verify "$source" "$destination" copy || return 1
  say "  exported $(disp "$source") -> $(disp "$destination")"
}

# Session archives can grow between runs. A removed local session remains in
# the cloud after a later run (2026-09-27, test/agent-hive/run-all.sh).
agent_hive_archive() {
  local source="$1" destination="$2"
  [ -e "$source" ] || return 0
  if agent_hive_linked "$source" "$destination"; then
    say "  already in the hive: $(disp "$source")"
    return 0
  fi
  if [ -L "$source" ] || ! agent_hive_safe "$source" "$destination"; then
    say "  WARNING: unsafe archive path: $(disp "$source") -> $(disp "$destination")"
    return 1
  fi
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] archive $(disp "$source") -> $(disp "$destination")"
    return 0
  fi
  if [ -d "$source" ]; then
    agent_hive_excludes
    mkdir -p "$destination" || return 1
    if ! rsync -a --no-links "${AGENT_HIVE_EXCLUDES[@]}" \
      --exclude='auth.json' --exclude='settings.json' --exclude='config.toml' \
      --exclude='*.db' --exclude='*.db-*' --exclude='.lock' --exclude='*.lock' \
      "$source/" "$destination/"; then
      say "  WARNING: archive failed: $(disp "$source")"
      return 1
    fi
  else
    mkdir -p "$(dirname "$destination")" || return 1
    if ! rsync -a "$source" "$destination"; then
      say "  WARNING: archive failed: $(disp "$source")"
      return 1
    fi
  fi
  agent_hive_verify "$source" "$destination" archive || return 1
  say "  archived $(disp "$source") -> $(disp "$destination")"
}

agent_hive_sqlite() {   # agent_hive_sqlite [<conversations dir> <destination>]: the primary account's by default
  local source="${1:-$HOME/.gemini/antigravity-cli/conversations}" destination="${2:-$HIVE/agy/conversations}"
  local result line
  [ -d "$source" ] || return 0
  if [ -L "$source" ] || ! agent_hive_safe "$source" "$destination"; then
    say "  WARNING: unsafe SQLite archive path: $(disp "$source") -> $(disp "$destination")"
    return 1
  fi
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] archive SQLite conversations -> $(disp "$destination")"
    return 0
  fi
  if ! result="$(python3 "$(dirname "${BASH_SOURCE[0]}")/agent-hive-sqlite.py" "$source" "$destination" 2>&1)"; then
    while IFS= read -r line; do [ -z "$line" ] || say "  SQLite: $line"; done <<< "$result"
    say "  WARNING: SQLite conversation archive failed"
    return 1
  fi
  while IFS= read -r line; do [ -z "$line" ] || say "  SQLite: $line"; done <<< "$result"
  # By effect: one snapshot per source database, none empty. The snapshotter
  # reports per file, and a run that raised on all of them must not look done.
  local db expect=0 have=0
  for db in "$source"/*.db; do
    [ -f "$db" ] && [ -s "$db" ] || continue
    expect=$((expect + 1))
    [ -s "$destination/${db##*/}" ] && have=$((have + 1))
  done
  AGENT_HIVE_EXPECTED=$((${AGENT_HIVE_EXPECTED:-0} + expect))
  AGENT_HIVE_VERIFIED=$((${AGENT_HIVE_VERIFIED:-0} + have))
  if [ "$have" -ne "$expect" ]; then
    say "  WARNING: SQLite conversations not in the hive: $have of $expect snapshot(s) present"
    return 1
  fi
  say "  archived SQLite conversations -> $(disp "$destination")"
}

# The last COMPLETE session export per CLI, for erase-readiness (issue #210),
# which counts the session files newer than it as existing only on this Mac:
# <state>/<cli>.exported, whose mtime is when that export STARTED (the marker
# is created first and renamed at the end), so a session written during the
# export still counts as newer. Renamed into place only when every session
# archive of that CLI succeeded -- a launchd run that Drive refuses (the
# 2026-10-21 TCC measurement in scripts/erase-readiness.sh) leaves the last
# good stamp, and the report keeps naming the gap -- and never on a dry run.
#
# The marker carries this run's pid, because a session-end export
# (claude-hive --sessions-only, its own lock) can run beside a full run: with one
# shared marker the first to finish moved it, and the other's failure could not
# withhold a stamp it did not hold. Each run now renames, or removes, its own.
agent_hive_stamp_dir() { printf '%s' "${AGENT_HIVE_STATE:-$HOME/.local/state/system-config/agent-hive}"; }
agent_hive_stamp_begin() {   # agent_hive_stamp_begin <cli>
  local d; d="$(agent_hive_stamp_dir)"
  [ "$DRY" -eq 1 ] && return 0
  mkdir -p "$d" 2>/dev/null && : > "$d/$1.exporting.$$" 2>/dev/null
  return 0
}
agent_hive_stamp_end() {   # agent_hive_stamp_end <cli> <failed 0|1>
  local d; d="$(agent_hive_stamp_dir)"
  [ "$DRY" -eq 1 ] && return 0
  [ -f "$d/$1.exporting.$$" ] || return 0
  if [ "$2" -eq 0 ]; then
    mv -f "$d/$1.exporting.$$" "$d/$1.exported" 2>/dev/null || true
  else
    rm -f "$d/$1.exporting.$$"
    say "  WARNING: $1 sessions not fully exported -- erase-readiness keeps naming them"
  fi
}

# A copy that failed is a failed export (AGENT_HIVE_RC), but only a session
# archive that failed withholds the stamp: the skills a CLI loads are rebuilt
# from the flake, the sessions are not. AGENT_HIVE_SESSIONS_ONLY=1 (claude-hive
# --sessions-only) skips the copies, which is what a session-end run wants.
agent_hive_copies() { [ "${AGENT_HIVE_SESSIONS_ONLY:-0}" != 1 ]; }

# THE SESSIONS GO FIRST (2026-11-30). The two switch jobs of 30 Nov were killed
# at their 600 s bound before the export even began: the skills-export rsync
# that precedes it took about 200 s on 11 Nov, when the last complete run
# stamped, and more than 600 s on 30 Nov, so no stamp could ever be written
# from a switch. The session archives are the data that exists nowhere else, the
# skill and rule copies are rebuilt from the flake, so claude-hive.sh runs the
# sessions phase before the slow copies, and a kill during the copies leaves
# fresh stamps. AGENT_HIVE_PHASE is sessions, copies or all.
agent_hive_phase() {   # agent_hive_phase <sessions|copies>: does this call run that part?
  case "${AGENT_HIVE_PHASE:-all}" in all|"$1") return 0 ;; esac
  return 1
}

agent_hive_codex() {
  local codex_home="${CODEX_HOME:-$HOME/.codex}" name failed=0
  [ -d "$codex_home" ] || { say "  Codex home absent — skipping export"; return 0; }
  if agent_hive_phase sessions; then
    agent_hive_stamp_begin codex
    for name in sessions archived_sessions history.jsonl session_index.jsonl; do
      agent_hive_archive "$codex_home/$name" "$HIVE/codex/$name" || failed=1
    done
    [ "$failed" -eq 0 ] || AGENT_HIVE_RC=1
    agent_hive_stamp_end codex "$failed"
  fi
  if agent_hive_copies && agent_hive_phase copies; then
    for name in AGENTS.md agents skills references; do
      agent_hive_copy "$codex_home/$name" "$HIVE/codex/$name" || AGENT_HIVE_RC=1
    done
  fi
}

# The agy accounts that live in a home of their own (~/.agy-profiles/<name>),
# one "<name><TAB><home>" line each, from the accounts file the flake renders.
# Those accounts are the ones that take automatic work, and until 2026-11-30 their
# brain and conversations were in no export at all: only the primary account's
# were. A jq failure or a missing file is "none", never an error: the primary
# account's export does not wait on it. scripts/erase-readiness.sh and
# fleetlib/cmd_doctor.py read the same file the same way, so a root added here is
# a root they count.
agent_hive_agy_profiles() {
  local cfg="${FLEET_CONFIG_DIR:-$HOME/.config/system-config/fleet}/accounts.json"
  [ -f "$cfg" ] && command -v jq >/dev/null 2>&1 || return 0
  jq -r '.agy[]? | select((.name // "") != "" and (.home // "") != "") | [.name, .home] | @tsv' "$cfg" 2>/dev/null
}

agent_hive_agy_sessions() {   # agent_hive_agy_sessions: 0, or 1 when any archive failed
  local name home failed=0
  while IFS=$'\t' read -r name home; do
    [ -n "$name" ] || continue
    # The name becomes a folder in the hive: one path component, nothing else.
    case "$name" in *[!A-Za-z0-9._-]*|.|..) say "  NOTE: agy account name not exportable: $name"; continue ;; esac
    case "$home" in \~/*) home="$HOME/${home#"~/"}" ;; esac
    case "$home" in /*) ;; *) say "  NOTE: agy account $name has a home that is not an absolute path: $home"; continue ;; esac
    # Only brain and conversations. The token file sits beside them in
    # antigravity-cli and is never named here.
    agent_hive_archive "$home/.gemini/antigravity-cli/brain" "$HIVE/agy/profiles/$name/brain" || failed=1
    agent_hive_sqlite "$home/.gemini/antigravity-cli/conversations" "$HIVE/agy/profiles/$name/conversations" || failed=1
  done < <(agent_hive_agy_profiles)
  return "$failed"
}

agent_hive_agy() {
  local config="$HOME/.gemini/config" entry path parent pack skill hash failed=0
  if agent_hive_phase sessions; then
    agent_hive_stamp_begin agy
    agent_hive_archive "$HOME/.gemini/antigravity-cli/brain" "$HIVE/agy/brain" || failed=1
    agent_hive_sqlite || failed=1
    agent_hive_agy_sessions || failed=1
    [ "$failed" -eq 0 ] || AGENT_HIVE_RC=1
    agent_hive_stamp_end agy "$failed"
  fi
  agent_hive_copies && agent_hive_phase copies || return 0
  agent_hive_copy "$config/rules" "$HIVE/agy/config/rules" || AGENT_HIVE_RC=1
  agent_hive_copy "$config/workflows" "$HIVE/agy/config/workflows" || AGENT_HIVE_RC=1
  agent_hive_copy "$config/skills.json" "$HIVE/agy/config/skills.json" || AGENT_HIVE_RC=1
  if [ -f "$config/skills.json" ] && command -v jq >/dev/null 2>&1 \
    && jq -e '.entries | type == "array"' "$config/skills.json" >/dev/null 2>&1; then
    while IFS= read -r entry; do
    case "$entry" in
      \~/*) path="$HOME/${entry#"~/"}" ;;
      /*) path="$entry" ;;
      *) say "  NOTE: agy relative skill path unsupported: $entry"; continue ;;
    esac
    [ -d "$path" ] || { say "  NOTE: agy skill path absent: $(disp "$path")"; continue; }
    # Entry order changes as packs are added; path-derived IDs keep each
    # pack in place across runs (2026-09-27, registration is manifest ordered).
    hash="$(printf '%s' "$(readlink -f "$path")" | shasum -a 256 | cut -c1-12)"
    pack="pack-$hash"
    for skill in "$path"/*; do
      [ -d "$skill" ] && [ -f "$skill/SKILL.md" ] || continue
      agent_hive_copy "$skill" "$HIVE/agy/packs/$pack/skills/$(basename "$skill")" || AGENT_HIVE_RC=1
    done
    parent="$(dirname "$path")"
    if [ -d "$parent/references" ]; then
      agent_hive_copy "$parent/references" "$HIVE/agy/packs/$pack/references" || AGENT_HIVE_RC=1
    fi
    done < <(jq -r '.entries[]?.path | select(type == "string")' "$config/skills.json")
  elif [ -f "$config/skills.json" ]; then
    say "  WARNING: agy skills.json unreadable — skipping registered skills"
  fi
}

# Claude's own prompt history and task lists were local only (2026-11-30): the
# transcripts are archive-conversation's, memory and rules are linked into the
# hive, and these two were in neither. history.jsonl is one file shared by both
# profiles (claude.nix links ~/.claude-personal/history.jsonl to it); the task
# lists are per profile, with ids that cannot collide, so each profile keeps its
# own destination. A task list's .lock is skipped (lock files never go to a
# synced folder); .highwatermark is the next task number and travels.
agent_hive_claude() {
  local failed=0
  agent_hive_stamp_begin claude
  agent_hive_archive "$HOME/.claude/history.jsonl" "$HIVE/claude/history.jsonl" || failed=1
  agent_hive_archive "$HOME/.claude/tasks" "$HIVE/claude/tasks" || failed=1
  agent_hive_archive "$HOME/.claude-personal/tasks" "$HIVE/claude/tasks-personal" || failed=1
  [ "$failed" -eq 0 ] || AGENT_HIVE_RC=1
  agent_hive_stamp_end claude "$failed"
}

# The plans repository as one bundle, rewritten only when a ref has moved since
# the last bundle. The weekly resilience-backup run bundles the same history
# into its snapshot (bundle_repo plans); this is the copy in this host's own
# Drive. A fingerprint of every ref and its object is the change test, kept in
# the state directory beside the stamps (local, never in the hive), and the
# bundle is built and checked in a local scratch directory first so git's own
# .lock file never appears in the synced folder. The destination is a single
# file replaced by rename, so an interrupted run leaves the last good bundle.
#
# ONLY A REPOSITORY OF THIS HOST'S SIDE IS BUNDLED HERE (2026-11-30, review H1).
# This host's hive is this host's own Drive, and the plans history is the
# owner's personal repository: the first version bundled it on every host, which
# put the personal history in the work Drive on the work Mac. The side
# comes from git_wip_side, the rule the Git WIP backup already keeps (a GitHub
# owner of this host's role; a repository of the other side, or one whose side
# cannot be told, is never written to this Drive). Its history is not lost: the
# weekly resilience-backup keeps the bundle of such a repository in the legacy
# backup root, where it went before this export existed, and `fleet doctor`
# says so.
agent_hive_own_repo() {   # agent_hive_own_repo <repo|bare> <path>
  declare -F resilience_repo_is_own >/dev/null 2>&1 \
    || . "$(dirname "${BASH_SOURCE[0]}")/resilience.sh" 2>/dev/null || return 1
  resilience_repo_is_own "$@"
}

agent_hive_plans() {
  local git_dir="${SC_PLANS_GIT_DIR:-$HOME/Github/plans.git}" refs state last dest scratch tmp
  [ -d "$git_dir" ] || return 0
  git --git-dir="$git_dir" rev-parse --git-dir >/dev/null 2>&1 || return 0
  [ -n "$(git --git-dir="$git_dir" for-each-ref --count=1 2>/dev/null)" ] || return 0
  if ! agent_hive_own_repo bare "$git_dir"; then
    say "  plans history is not of this host's side (SC_ROLE=${SC_ROLE:-unset}): not bundled into this Drive; resilience-backup keeps its bundle in the legacy backup root"
    return 0
  fi
  refs="$(git --git-dir="$git_dir" for-each-ref --format='%(refname) %(objectname)' 2>/dev/null | shasum -a 256 | cut -d' ' -f1)"
  state="$(agent_hive_stamp_dir)/plans.bundled"
  dest="$HIVE/plans-history/plans.bundle"
  last="$(cat "$state" 2>/dev/null || true)"
  if [ "$last" = "$refs" ] && [ -s "$dest" ]; then
    say "  plans bundle current: $(disp "$dest")"
    return 0
  fi
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] bundle plans -> $(disp "$dest")"
    return 0
  fi
  if ! agent_hive_safe "$git_dir" "$dest"; then
    say "  WARNING: unsafe bundle path: $(disp "$git_dir") -> $(disp "$dest")"
    return 1
  fi
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/agent-hive-plans.XXXXXX")" || return 1
  if ! { git --git-dir="$git_dir" bundle create "$scratch/plans.bundle" --all >/dev/null 2>&1 \
         && git --git-dir="$git_dir" bundle verify "$scratch/plans.bundle" >/dev/null 2>&1 \
         && [ -s "$scratch/plans.bundle" ]; }; then
    rm -rf "$scratch"
    say "  WARNING: bundling plans failed: $(disp "$git_dir")"
    return 1
  fi
  mkdir -p "$HIVE/plans-history" || { rm -rf "$scratch"; return 1; }
  tmp="$HIVE/plans-history/.plans.bundle.$$"
  if ! { cp "$scratch/plans.bundle" "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$dest"; }; then
    rm -rf "$scratch" "$tmp"
    say "  WARNING: could not publish the plans bundle into $(disp "$dest")"
    return 1
  fi
  rm -rf "$scratch"
  AGENT_HIVE_EXPECTED=$((${AGENT_HIVE_EXPECTED:-0} + 1))
  if [ ! -s "$dest" ]; then
    say "  WARNING: plans bundle not in the hive after publishing: $(disp "$dest")"
    return 1
  fi
  AGENT_HIVE_VERIFIED=$((${AGENT_HIVE_VERIFIED:-0} + 1))
  mkdir -p "$(dirname "$state")" 2>/dev/null && printf '%s\n' "$refs" > "$state"
  say "  bundled plans -> $(disp "$dest")"
}

# claude-hive.sh reads AGENT_HIVE_RC: 0 exported (or nothing to export), 1 an
# export failed or wrote nothing, 3 this context cannot reach the hive so the
# export did not start. A dry run changes none of them.
#   agent_hive_exports sessions   the stamped session archives, Claude's own
#                                 history and tasks, the plans bundle
#   agent_hive_exports copies     the skill, rule and agent copies
#   agent_hive_exports all        both (the default)
# then agent_hive_finish once, which judges the whole run.
agent_hive_exports() {
  AGENT_HIVE_PHASE="${1:-all}"
  : "${AGENT_HIVE_RC:=0}" "${AGENT_HIVE_EXPECTED:=0}" "${AGENT_HIVE_VERIFIED:=0}"
  [ "${AGENT_HIVE_REFUSED:-0}" -eq 0 ] || return 0
  if [ "$DRY" -eq 0 ] && ! agent_hive_reachable; then
    say "  agent export NOT run: this process cannot list the hive ($(disp "$HIVE")). A launchd agent has no Full Disk Access, so"
    say "    every write it made was refused; run claude-hive from a terminal, or let the switch's drive job do it. Stamps are untouched."
    AGENT_HIVE_RC=3 AGENT_HIVE_REFUSED=1
    return 0
  fi
  [ "${SC_CODEX_CLI:-0}" != 1 ] || agent_hive_codex
  [ "${SC_ANTIGRAVITY_CLI:-0}" != 1 ] || agent_hive_agy
  if agent_hive_phase sessions; then
    agent_hive_claude
    agent_hive_plans || AGENT_HIVE_RC=1
  fi
  return 0
}

agent_hive_finish() {
  [ "$DRY" -eq 0 ] || return 0
  [ "${AGENT_HIVE_REFUSED:-0}" -eq 0 ] || return 0
  if [ "${AGENT_HIVE_EXPECTED:-0}" -gt 0 ] && [ "${AGENT_HIVE_VERIFIED:-0}" -eq 0 ]; then
    say "  WARNING: the export wrote NOTHING: none of $AGENT_HIVE_EXPECTED expected file(s) is in the hive"
    AGENT_HIVE_RC=1
  fi
  [ "${AGENT_HIVE_RC:-0}" -eq 0 ] || say "claude-hive: the agent export FAILED (see the warnings above); stamps were written only for exports that verified"
  return 0
}
