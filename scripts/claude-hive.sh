#!/usr/bin/env bash
# Claude Code "hive mind": symlink the durable knowledge layer — per-project
# memory, commands/agents/workflows, rules/plans, and (if present) global
# CLAUDE.md — into THIS machine's own Google Drive account. See "Claude Code
# hive-mind: one brain per machine, not one brain shared" in
# .claude/rules/claude-code.md for why (one brain per machine, never shared;
# Claude links never touch transcripts, ~/.claude.json, or credentials;
# Codex and agy history exports are separate copies under their own roots.
#
# Deployed to ~/.local/bin/claude-hive, run at load + daily
# (hosts/common/home/services.nix); idempotent, safe to run by hand.
#
# Usage:  claude-hive [--dry-run] [--links-only | --export-only | --sessions-only]
#   --links-only     the links and the skills export, never the Codex/agy/Claude
#                    export: what the launchd agent runs, because the agent
#                    cannot list the hive (see scripts/lib/agent-hive.sh)
#   --export-only    only the export of Codex, agy and Claude's own history,
#                    task lists and the plans bundle
#   --sessions-only  --export-only without the skill and rule copies: seconds,
#                    for a session end
# Exit:   0 done (or nothing to do), 1 an export failed or wrote nothing,
#         3 the export did not start because this process cannot list the hive
#         (a launchd agent); 2 usage. A skip for an unmounted or undeclared
#         hive stays 0: pending reports those.
# Env:    CLAUDE_HIVE_DIR overrides the hive location (default: SC_HIVE_DIR
#         from /etc/system-config/paths.env — this host's declared account)

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || _LIBDIR="$HOME/Github/system-config/scripts/lib"
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/credentials.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/agent-hive.sh"
unset _LIBDIR

export PATH="/usr/bin:/bin:/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$HOME/.local/bin:$PATH"

# ── Which account owns this machine's brain: DECLARED, never discovered ──────
# See "One Google account per machine" in the root CLAUDE.md for why (globbing
# GoogleDrive-* mounts resolved alphabetically and mixed the two Macs' memory
# once, 2026-08-24). Resolution order:
#   1. CLAUDE_HIVE_DIR        explicit operator override, always wins
#   2. SC_HIVE_DIR            this host's declared account (the normal path)
# and nothing else: with neither set the run REFUSES (below). The two
# fallbacks this had until 2026-09-19 -- "wherever the links already point",
# then <iCloud>/Configuration/claude-hive -- are gone, because a fallback hive
# is a second brain nobody declared: the iCloud one was still collecting work
# memories on 2026-09-15, measured.
sc_load_paths
HIVE="${CLAUDE_HIVE_DIR:-${SC_HIVE_DIR:-}}"
CLAUDE_DIR="$HOME/.claude"
LOG="$HOME/.cache/system-config/claude-hive.log"
# Rotate past 5 MB. This agent runs at every login and switch, so it is the
# chattiest of the scheduled jobs and the one most in need of a ceiling.
log_init "$LOG"

DRY=0 LINKS_ONLY=0 EXPORT_ONLY=0
export AGENT_HIVE_SESSIONS_ONLY=0   # read by lib/agent-hive.sh
for _arg in "$@"; do
  case "$_arg" in
    --dry-run) DRY=1 ;;
    --links-only) LINKS_ONLY=1 ;;
    --export-only) EXPORT_ONLY=1 ;;
    --sessions-only) EXPORT_ONLY=1 AGENT_HIVE_SESSIONS_ONLY=1 ;;
    *) printf 'usage: claude-hive [--dry-run] [--links-only | --export-only | --sessions-only]\n' >&2; exit 2 ;;
  esac
done
unset _arg
if [ "$LINKS_ONLY" -eq 1 ] && [ "$EXPORT_ONLY" -eq 1 ]; then
  printf 'claude-hive: --links-only and --export-only exclude each other\n' >&2; exit 2
fi
export AGENT_HIVE_RC=0 AGENT_HIVE_EXPECTED=0 AGENT_HIVE_VERIFIED=0 AGENT_HIVE_REFUSED=0   # lib/agent-hive.sh keeps the score
# Stdout is for a human running this by hand; $LOG is the durable record,
# per "Every scheduled job runs in the background band" in CLAUDE.md.
say() { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }

# ── One run at a time (2026-09-12) ───────────────────────────────────────────
# There are two callers since the switch started running this as well as the
# launchd agent, and they can overlap: home-manager reloads the agent when its
# plist content changes, which fires RunAtLoad DURING the same switch, and a
# login or the 04:00 tick can land on top of a long one. Two runs interleaving
# link_dir's `rsync "$local_path/" "$hive_path/"` and the `rm -rf "$local_path"`
# that follows it, over ~/.claude/projects/*/memory, is how the only copy of a
# project's memory gets lost. single_flight_lock (scripts/lib/proc.sh) is an
# atomic test-and-set -- macOS has no flock -- that carries its pid from the
# first instant, and reclaims a lock whose owning pid is gone, which is
# strictly better than an age cutoff.
#
# A dry run takes NO lock: it mutates nothing, so it cannot race, and taking one
# would break the "--dry-run writes nothing" guarantee the mkdir fixes below buy.
#
# --sessions-only has its OWN lock (2026-11-30). A session end runs it for up to
# 300 s, and under the shared lock a switch whose job started inside that window
# found the lock held (switch-drive-jobs waits for it, then runs, and a session
# end can win it in between), printed "skipping this one", and had its link
# pass logged ok without ever running. The session export makes no links and no
# copies, so there is nothing for it to exclude except another session export:
# two session ends still take turns, the full run is never in their way, and
# the stamp markers carry each run's pid for the overlap that allows
# (scripts/lib/agent-hive.sh).
if [ "$DRY" -eq 0 ]; then
  _lock_note() { say "claude-hive: $*"; }
  _LOCK="$HOME/.cache/system-config/claude-hive.lock"
  [ "$AGENT_HIVE_SESSIONS_ONLY" -eq 1 ] && _LOCK="$HOME/.cache/system-config/claude-hive-sessions.lock"
  single_flight_lock "$_LOCK" _lock_note; _lock_rc=$?
  case "$_lock_rc" in
    0) trap 'single_flight_release "$_LOCK"' EXIT ;;
    1) say "claude-hive: another run (pid ${SFL_PID:-?}) is in progress — skipping this one"; exit 0 ;;
    *) say "claude-hive: could not take the single-flight lock — skipping this run"; exit 0 ;;
  esac
fi

[ -n "$HIVE" ] || { say "claude-hive: SC_HIVE_DIR is unset (no paths.env, or one that predates it) and no CLAUDE_HIVE_DIR was given — refusing to guess a hive; nothing linked"; exit 0; }

# The declared cloud must be MOUNTED before anything is repointed — see
# "Claude Code hive-mind" in .claude/rules/claude-code.md for why (repointing
# under an absent FileProvider mount would write a real local dir Drive then
# refuses to mount over). Skipping is free: the daily schedule retries.
case "$HIVE" in
  "$HOME/Library/CloudStorage/"*)
    _mount_root="${HIVE#"$HOME/Library/CloudStorage/"}"
    _mount_root="$HOME/Library/CloudStorage/${_mount_root%%/*}"
    if [ ! -d "$_mount_root/My Drive" ]; then
      say "claude-hive: declared hive is on $(basename "$_mount_root") but that Drive is not mounted — skipping this run (nothing repointed)"
      exit 0
    fi
    ;;
esac
command -v rsync >/dev/null 2>&1 || { say "claude-hive: rsync not found — aborting"; exit 0; }
# A DRY RUN WRITES NOTHING (2026-09-12). This mkdir, and the one in link_dir
# below, ran before their branches' --dry-run checks, so a preview created the
# whole hive skeleton in the declared account -- five real directories Drive
# then uploaded -- which is the one thing the flag exists to avoid. The log is
# the deliberate exception: `say` records a dry run like any other.
[ "$DRY" -eq 1 ] || { [ ! -d "$CLAUDE_DIR" ] || mkdir -p "$HIVE/memory" "$HIVE/commands" "$HIVE/agents" "$HIVE/rules" "$HIVE/plans"; }

# Migrate a real local dir into the hive (merge, newest-wins), then symlink
# it. Already linked to THIS hive: no-op; a DIFFERENT hive: merge + repoint.
link_dir() {
  local local_path="$1" hive_path="$2"
  if [ -L "$local_path" ]; then
    local current; current="$(readlink "$local_path")"
    [ "$current" = "$hive_path" ] && return 0
    # A link into another hive root (what happens after the hive default
    # moves, e.g. iCloud -> Drive) merges forward and repoints — see "Claude
    # Code hive-mind" in .claude/rules/claude-code.md for why (returning
    # early here once split the brain across two clouds).
    #
    # ONLY links into a recognisable hive root are hijacked — a link this
    # script did not make (dotfiles, project-local notes, a relative target)
    # is reported and left alone.
    if ! _is_hive_path "$current"; then
      say "  NOTE: $(disp "$local_path") points outside any known hive ($(disp "$current")) — leaving it alone"
      return 0
    fi
    # Merge forward only WITHIN one identity: a different Google account's
    # hive is the other machine's brain (reachable here only because this Mac
    # mounts both accounts), so it is repointed WITHOUT merging. An iCloud or
    # local source is this machine's own former hive and still merges forward.
    local merge=1 cur_acct new_acct
    cur_acct="$(_hive_account "$current")"; new_acct="$(_hive_account "$hive_path")"
    if [ -n "$cur_acct" ] && [ -n "$new_acct" ] && [ "$cur_acct" != "$new_acct" ]; then
      merge=0
    fi
    if [ "$DRY" -eq 1 ]; then
      say "  [dry] repoint $(disp "$local_path"): $(disp "$current") -> $(disp "$hive_path")$([ "$merge" -eq 0 ] && echo ' (no merge — different account)')"
      return 0
    fi
    mkdir -p "$hive_path"
    if [ "$merge" -eq 0 ]; then
      say "  NOTE: $(disp "$current") belongs to a different account — repointing WITHOUT merging (its copy is left for its owner)"
    elif [ -d "$current" ] && ! rsync -a --update "$current/" "$hive_path/" 2>/dev/null; then
      say "  WARNING: rsync from $(disp "$current") into the hive failed — leaving the existing link (will retry next run)"
      return 0
    fi
    rm -f "$local_path"
    ln -s "$hive_path" "$local_path" \
      && say "  repointed $(disp "$local_path") -> hive (was $(disp "$current"); old copy left in place)"
    return 0
  fi
  # Each branch creates the hive directory itself, AFTER its own --dry-run
  # check: a shared mkdir here ran before them and made a preview write
  # (2026-09-12; see the skeleton mkdir above).
  if [ -d "$local_path" ]; then
    if [ "$DRY" -eq 1 ]; then say "  [dry] merge + link $(disp "$local_path")"; return 0; fi
    mkdir -p "$hive_path"
    # Delete the local dir ONLY if the rsync into the hive fully succeeded —
    # a partial copy must never cost the only copy of this memory; on
    # failure, keep local, skip the symlink, retry next run.
    if ! rsync -a --update "$local_path/" "$hive_path/" 2>/dev/null; then
      say "  WARNING: rsync into hive failed for $(disp "$local_path") — keeping local copy (will retry next run)"
      return 0
    fi
    rm -rf "$local_path"
  elif [ "$DRY" -eq 1 ]; then
    say "  [dry] link $(disp "$local_path")"; return 0
  else
    mkdir -p "$hive_path"
  fi
  ln -s "$hive_path" "$local_path" && say "  linked $(disp "$local_path") -> hive"
}
disp() { printf '%s' "$1" | sed "s#$HOME#~#"; }

# Is this a path into a hive root this script made? The current one; any
# NUMBERED "Claude Hive" folder, matched by its trailing name alone and
# deliberately so, because the number is the one part that moves: [06] under a
# work area since 2026-09-19, [10] under the personal Drive's [01] Personal
# since 2026-09-20 (flake.nix `claudeFolders`), and the work Drive's own
# renumbering in between. One pattern covers every spelling this fleet has
# had, so a link made by an older generation is still recognised. And the
# Configuration/claude-hive name before all of them, which must stay
# recognised while any link still names it: the owner's layout migration renames
# that folder, every link into it dangles until this run repoints it, and a
# link this did not recognise would stay dangling for good. The bracketed
# patterns are quoted because an unquoted "[06]" is a glob character class.
#
# And a NUMBERED folder named exactly "Hive" (2026-10-11): the personal
# Drive's `[01] Personal/[10] Hive`, the live hive since 2026-08-24, held 18
# links (~/.claude, ~/.codex, ~/.gemini/config, 9 project memory links) that
# this treated as user-managed, so it never repointed them while the declared
# `[10] Claude Hive` filled up beside it. The owner's layout migration folds that
# folder into the declared one; recognising the name is what moves the links
# with it. Matched by the same "] <name>" tail as Claude Hive and no wider: a
# plain unnumbered "Hive" folder is not one this fleet made.
_is_hive_path() {
  case "$1" in
    "$HIVE"|"$HIVE"/*) return 0 ;;
    *"] Claude Hive"|*"] Claude Hive/"*) return 0 ;;
    *"] Hive"|*"] Hive/"*) return 0 ;;
    */Configuration/claude-hive|*/Configuration/claude-hive/*) return 0 ;;
  esac
  return 1
}

# The path below a recognised hive root (`codex/memories` for
# <any hive>/codex/memories); fails for anything _is_hive_path rejects, so a
# link is only ever moved to the SAME place in this host's hive.
_hive_rel() {
  case "$1" in
    "$HIVE"/*) printf '%s' "${1#"$HIVE"/}" ;;
    *"] Claude Hive/"*) printf '%s' "${1#*"] Claude Hive/"}" ;;
    *"] Hive/"*) printf '%s' "${1#*"] Hive/"}" ;;
    */Configuration/claude-hive/*) printf '%s' "${1#*/Configuration/claude-hive/}" ;;
    *) return 1 ;;
  esac
}

# The Google account a path belongs to; empty means "this machine's own
# storage" (iCloud/local), which is why those sources still merge forward.
_hive_account() {
  case "$1" in
    "$HOME/Library/CloudStorage/GoogleDrive-"*)
      local rest="${1#"$HOME/Library/CloudStorage/GoogleDrive-"}"
      printf '%s' "${rest%%/*}"
      ;;
    *) printf '' ;;
  esac
}

shopt -s nullglob

# The sessions are exported FIRST, before the skills-export below, which is slow
# (about 200 s on 11 Nov, over 600 s on 30 Nov) and sat in front of the export
# when the switch's bound killed it: no stamp was ever written.
[ "$LINKS_ONLY" -eq 1 ] || agent_hive_exports sessions

if [ "$EXPORT_ONLY" -eq 0 ]; then

if [ -d "$CLAUDE_DIR" ]; then

# 1. Per-project memory (the brain) — adopt any real local memory dir.
for memdir in "$CLAUDE_DIR"/projects/*/memory; do
  link_dir "$memdir" "$HIVE/memory/$(basename "$(dirname "$memdir")")"
done
# Link hive memory for projects that exist locally but aren't linked yet
# (e.g. memory authored on the other Mac, for a project also used here).
for hivemem in "$HIVE"/memory/*; do
  [ -d "$hivemem" ] || continue
  projdir="$CLAUDE_DIR/projects/$(basename "$hivemem")"
  { [ -d "$projdir" ] && [ ! -e "$projdir/memory" ]; } || continue
  [ "$DRY" -eq 1 ] && { say "  [dry] link $(disp "$projdir/memory")"; continue; }
  ln -s "$hivemem" "$projdir/memory" && say "  linked $(disp "$projdir/memory") -> hive"
done

# 2. Global commands / agents / workflows (shared authored tooling); workflows
# holds Workflow-tool scripts for reuse, same durability class (2026-09-01).
link_dir "$CLAUDE_DIR/commands"  "$HIVE/commands"
link_dir "$CLAUDE_DIR/agents"    "$HIVE/agents"
link_dir "$CLAUDE_DIR/workflows" "$HIVE/workflows"
# User-level rules and plan-mode plans (2026-09-02) — see "The memory system
# is three Drive-backed layers" in .claude/rules/claude-code.md for why
# (global-memory.md's role as the root MEMORY.md of the Jeff Su Cowork
# system; plansDirectory/autoMemoryDirectory can't point at Drive from
# settings, so linking the defaults here is the only way to keep both in
# this host's own account).
link_dir "$CLAUDE_DIR/rules" "$HIVE/rules"
link_dir "$CLAUDE_DIR/plans" "$HIVE/plans"

# 2b. Skills EXPORT — a one-way COPY, deliberately not link_dir. See "Claude
# Code hive-mind" in .claude/rules/claude-code.md for why (skills are flake-
# owned /nix/store symlinks; linking the dir would park stubs in Drive).
# -L dereferences them into real files (2026-09-01); --delete keeps the
# mirror true.
if [ -d "$CLAUDE_DIR/skills" ]; then
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] export skills -> $(disp "$HIVE/skills-export")"
  elif ! agent_hive_reachable; then
    # Its rsync's stderr is discarded below, so from a context that cannot list
    # the hive this was a silent no-op on every run (2026-11-30).
    say "  skills export NOT run: this process cannot list the hive"
  else
    # BOUNDED (2026-12-01): the switch's 600 s bound killed claude-hive at 02:14,
    # 03:39 and 23:54 on 30 Nov, the last one after the session archives were
    # done and before this copy printed anything, so the whole run was lost to
    # one rsync into a Drive folder whose files were evicted. The same job took
    # 10 s once Drive had them local (12:36 and 14:23 on 1 Dec). The copy is
    # rewritten from the flake at every switch and rsync resumes where it
    # stopped, so past the bound it is deferred to the next run instead of
    # taking the rest of the export with it.
    mkdir -p "$HIVE/skills-export"
    run_bounded "${CLAUDE_HIVE_SKILLS_EXPORT_SECS:-180}" "${CLAUDE_HIVE_RSYNC:-$(command -v rsync)}" -aL --delete "$CLAUDE_DIR/skills/" "$HIVE/skills-export/"
    case "$?" in
      0) say "  exported skills -> $(disp "$HIVE/skills-export")" ;;
      124) say "  skills export is slow (Drive is fetching evicted files): deferred to the next run" ;;
    esac
  fi
fi

# 3. Global CLAUDE.md — only link when the hive actually has one (no
# dangling link). Same repoint rule as link_dir applies here too: a link
# into a DIFFERENT hive must follow the move (a bare `-e` gate alone missed
# a dangling link, since `-e` is false there while ln -s's "File exists"
# failure still logged success). A REAL file is left alone.
if [ -f "$HIVE/CLAUDE.md" ]; then
  if [ -L "$CLAUDE_DIR/CLAUDE.md" ]; then
    _cur="$(readlink "$CLAUDE_DIR/CLAUDE.md")"
    _cur_is_hive=0                      # a user-managed link: leave it alone
    _is_hive_path "$_cur" && _cur_is_hive=1
    if [ "$_cur" != "$HIVE/CLAUDE.md" ] && [ "$_cur_is_hive" -eq 1 ]; then
      if [ "$DRY" -eq 1 ]; then
        say "  [dry] repoint $(disp "$CLAUDE_DIR/CLAUDE.md"): $(disp "$_cur") -> hive"
      elif [ -f "$_cur" ] && ! rsync -a --update "$_cur" "$HIVE/CLAUDE.md" 2>/dev/null; then
        # Merge the old hive's copy forward first (same policy as link_dir).
        say "  WARNING: could not merge $(disp "$_cur") forward — leaving the existing link"
      else
        ln -sfn "$HIVE/CLAUDE.md" "$CLAUDE_DIR/CLAUDE.md" \
          && say "  repointed $(disp "$CLAUDE_DIR/CLAUDE.md") -> hive (was $(disp "$_cur"); old copy left in place)"
      fi
    fi
  elif [ ! -e "$CLAUDE_DIR/CLAUDE.md" ]; then
    if [ "$DRY" -eq 1 ]; then
      say "  [dry] link $(disp "$CLAUDE_DIR/CLAUDE.md") -> hive"
    else
      ln -s "$HIVE/CLAUDE.md" "$CLAUDE_DIR/CLAUDE.md" \
        && say "  linked $(disp "$CLAUDE_DIR/CLAUDE.md") -> hive"
    fi
  fi
elif [ -f "$CLAUDE_DIR/CLAUDE.md" ] && [ ! -L "$CLAUDE_DIR/CLAUDE.md" ]; then
  # ADOPT (2026-09-02): the hive has no global CLAUDE.md and this machine
  # has a real one — see "The memory system is three Drive-backed layers"
  # in .claude/rules/claude-code.md for why. Seed the hive from it and link
  # back; the local original is kept as CLAUDE.md.pre-hive.
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] adopt $(disp "$CLAUDE_DIR/CLAUDE.md") -> hive"
  elif cp -p "$CLAUDE_DIR/CLAUDE.md" "$HIVE/CLAUDE.md" 2>/dev/null \
       && mv "$CLAUDE_DIR/CLAUDE.md" "$CLAUDE_DIR/CLAUDE.md.pre-hive" \
       && ln -s "$HIVE/CLAUDE.md" "$CLAUDE_DIR/CLAUDE.md"; then
    say "  adopted $(disp "$CLAUDE_DIR/CLAUDE.md") -> hive (local original kept as CLAUDE.md.pre-hive)"
  else
    say "  WARNING: could not adopt $(disp "$CLAUDE_DIR/CLAUDE.md") into the hive — left as-is"
  fi
fi

else
  say "claude-hive: ~/.claude not found — skipping Claude links"
fi

# 4. Codex and agy links that already point into a hive (2026-10-11). Nothing
# in this repo creates ~/.codex/memories, ~/.codex/archived_sessions or
# ~/.gemini/config/workflows as links; on the personal Mac they were made by hand into
# the old `[10] Hive`, so the migration that folds that folder into this one
# would leave all three dangling. Only an EXISTING link into a recognised hive
# root is touched, moved to the same relative path here under link_dir's
# policy (merge forward, repoint, old copy left); nothing is created where
# there is no link, and a link anywhere else is not this script's.
for _link in "${CODEX_HOME:-$HOME/.codex}/memories" \
             "${CODEX_HOME:-$HOME/.codex}/archived_sessions" \
             "$HOME/.gemini/config/workflows"; do
  [ -L "$_link" ] || continue
  _rel="$(_hive_rel "$(readlink "$_link")")" || continue
  link_dir "$_link" "$HIVE/$_rel"
done

fi   # EXPORT_ONLY: the links above are skipped by --export-only and --sessions-only

# The skill and rule copies, then the verdict of the whole export (see
# scripts/lib/agent-hive.sh): AGENT_HIVE_RC is the exit status.
if [ "$LINKS_ONLY" -eq 0 ]; then
  agent_hive_exports copies
  agent_hive_finish
fi

say "claude-hive: done (hive: $(disp "$HIVE"))"
exit "$AGENT_HIVE_RC"
