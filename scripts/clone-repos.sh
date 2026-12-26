#!/usr/bin/env bash
# clone-repos: keep every repository repos.json declares for THIS Mac cloned
# and current under ~/Github, without ever touching local work.
#
#   clone-repos [--dir DIR] [--manifest FILE] [--role ROLE] [--host HOST]
#               [--jobs N] [--dry-run] [DIR]
#   clone-repos --background [options]  start the same run detached and return
#                                     at once; its report goes to the log
#   clone-repos --last                print the last finished run's report
#   clone-repos --audit [--dir DIR]   list checkouts under DIR that have an
#                                     origin but no manifest entry in ANY scope
#                                     (read-only: it reads each repo's config)
#
# Which scopes a Mac clones: common, its own side's (the scopes the manifest's
# "sides" lists for its role, SC_ROLE, and the scope named after the role) and
# its host's (SC_HOST); with repos.json's "cloneEveryScope": true, every
# side's scopes on every Mac (the owner's choice, 2026-10-25). Until
# 2026-12-03 "every" was two built-in scope names. The scopes still say whose a
# repository is, for git-wip-backup (PR #222), not where it may live; Claude
# Code's memory and transcripts still go by the Mac, not the repository
# (issue #228).
#
# Which repos.json: the one beside this script's tree (fleet's, or a fork's).
# In a flake of your own, the flake's repos.json when it has one, else fleet's,
# which is also what its modules read unless the flake sets reposFile
# (2026-12-26).
#
# Every plain nix-switch starts it with --background (the "Repos" step) and
# prints the previous run's report, so a switch never waits on it; `pending`
# lists a finished run's failures. A fresh-Mac bootstrap runs it once in the
# foreground, because that Mac needs the clones; by hand any time. One run at
# a time: a foreground run waits for a running one, a background one skips.
# Per declared repository:
#
#   missing                    clone it (into a temporary name, renamed into
#                              place only when complete, so a clone that dies
#                              half way is retried next run instead of being
#                              mistaken for a finished one -- the old script's
#                              "skip (already cloned)" kept such a clone forever)
#   present, origin matches    fetch the CHECKED-OUT branch's upstream branch
#                              alone (no tags, no other branch), then
#                              fast-forward that branch only when the tree is
#                              clean and it is strictly behind its upstream
#   anything else              reported, never touched: dirty, diverged,
#                              detached, mid-merge/rebase/cherry-pick/revert/
#                              bisect, no upstream, a different origin, a
#                              directory that is not a checkout
#
# A fetch moves only a remote-tracking ref, so it runs for dirty and diverged
# repositories too (that is how "diverged" is known at all); a mid-operation,
# detached or untracked repository is not fetched. Up-to-date repositories
# print nothing; each one that moved or was skipped prints one line the
# moment its worker finishes, and a totals line ends the run.
#
# WHY (2026-10-21, issue #200). The script used to clone a hard-coded list and
# skip every existing directory, so nothing was ever updated, work
# repositories landed on the personal Mac, and nothing ran it after a switch.
# Every nix-switch is meant to leave the Mac current; this is the part of
# "current" that lives outside Nix.
#
# WHY one ref, one connection, in the background (PR #213 review H1). The
# first version fetched every head of 49 repositories on the switch's
# critical path: 40-90 s per no-change switch, because the largest advertises
# 48k refs and each SSH handshake to github.com took 3.6 s; its 120 s bound
# SIGKILLed the big fetches and left objects/pack/tmp_* behind. The decision
# needs one remote ref, and protocol v2 filters the advertisement down to it
# on the server; the whole run shares one SSH master (ControlMaster), which
# took later connections to 1.2-1.5 s; a bound sends SIGTERM first; and the
# switch only starts the run.
#
# Offline-tolerant: one bounded probe of github.com over SSH, and one over
# HTTPS when a manifest URL uses it, decide whether those URLs are attempted
# at all (a dead network or a captive portal would otherwise cost a bound per
# repository); an unreachable remote or a failed fetch is a skip, never a
# failure. The exit status is 1 only when a clone was attempted and failed,
# or the manifest is unusable.
#
# Env: CLONE_REPOS_JOBS (default 6), CLONE_REPOS_FETCH_SECS (120),
# CLONE_REPOS_CLONE_SECS (1800), CLONE_REPOS_LOG
# (~/.cache/system-config/repo-sync.log). bash 3.2 compatible: bootstrap.sh
# runs on the stock /bin/bash.

set -uo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
_LIBDIR="$(dirname "$SELF")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/git-stored.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/checkout-layout.sh"
unset _LIBDIR

# Repository variables a caller inherited (a git hook sets GIT_DIR) must not
# redirect the clones and fetches below (issue #220).
git_clear_repo_env

# A bound sends SIGTERM and gives git this long to remove its temporary
# files before the SIGKILL (scripts/lib/proc.sh).
# shellcheck disable=SC2034  # read by bounded_capture in scripts/lib/proc.sh
BOUNDED_GRACE=5

# Never a prompt: an https remote with no credential fails instead of asking,
# and ssh never asks for a passphrase or a host-key decision mid-switch. The
# parent adds the shared-connection options once it has a socket directory.
export GIT_TERMINAL_PROMPT=0
# The run happens in the background while the owner works in these very
# repositories: a `git status` that refreshes the index takes index.lock, and
# a `git commit` of theirs at that instant fails (review round 2, L-d). The
# fast-forward's lock is a required one and is still taken.
export GIT_OPTIONAL_LOCKS=0
# Commits are read as stored (git_clear_repo_env, above): a local `git replace`
# ref could make the upstream's history appear to contain a local commit, and
# the fast-forward would then drop that commit from the branch (PR #213 review
# round 3, L-r3a; scripts/lib/git-stored.sh).
if [ -z "${GIT_SSH_COMMAND:-}" ] && [ -z "$(git config --global core.sshCommand 2>/dev/null)" ]; then
  export GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new"
  OWN_SSH=1
else
  OWN_SSH=0
fi

# ── One repository (run by the parent through xargs -P) ──────────────────────
# Writes "<status><TAB><text>" to $CR_RESULTS/<name> and prints the line at
# once, so a long run (bootstrap's first clones) shows progress. Status is
# one of current | moved | cloned | skipped | failed; current prints nothing.
# Always exits 0: the result file is the answer.
result() {
  printf '%s\t%s\n' "$2" "$3" >"$CR_RESULTS/$1"
  case "$2" in
    current) ;;
    moved)   if [ "$CR_DRY" -eq 1 ]; then echo "repos: would update $1: $3"; else echo "repos: updated $1: $3"; fi ;;
    cloned)  if [ "$CR_DRY" -eq 1 ]; then echo "repos: would clone $1 ($3)"; else echo "repos: cloned  $1 ($3)"; fi ;;
    skipped) echo "repos: skipped $1: $3" ;;
    *)       echo "repos: FAILED  $1: $3" ;;
  esac
}

norm_url() {   # git@github.com:o/r.git, https://github.com/o/r, ssh://... -> o/r
  local u="$1"
  u="${u#git@github.com:}"; u="${u#ssh://git@github.com/}"; u="${u#https://github.com/}"
  u="${u%/}"; u="${u%.git}"
  printf '%s\n' "$u" | tr '[:upper:]' '[:lower:]'
}
is_github_ssh()   { case "$1" in git@github.com:*|ssh://git@github.com/*) return 0 ;; esac; return 1; }
is_github_https() { case "$1" in https://github.com/*) return 0 ;; esac; return 1; }
# unreachable <url>: the reason this run will not try <url>, if the probe said so.
unreachable() {
  if is_github_ssh "$1" && [ "$CR_SSH_OK" -eq 0 ]; then echo "github.com unreachable over SSH"
  elif is_github_https "$1" && [ "$CR_HTTPS_OK" -eq 0 ]; then echo "github.com unreachable over HTTPS"
  fi
}
first_line() { sed -n '/./{s/^[[:space:]]*//;p;q;}' "$1" 2>/dev/null | cut -c1-120; }

mid_operation() {   # mid_operation <gitdir>: the operation in progress, if any
  local g="$1"
  if [ -e "$g/MERGE_HEAD" ]; then echo "mid-merge"
  elif [ -d "$g/rebase-merge" ] || [ -d "$g/rebase-apply" ]; then echo "mid-rebase"
  elif [ -e "$g/CHERRY_PICK_HEAD" ]; then echo "mid-cherry-pick"
  elif [ -e "$g/REVERT_HEAD" ]; then echo "mid-revert"
  elif [ -e "$g/BISECT_LOG" ]; then echo "mid-bisect"
  fi
}

# sweep_tmp_packs <gitdir> <dir>: a fetch SIGKILLed mid-pack leaves
# objects/pack/tmp_* (one large repository held two). A live index-pack keeps its file's
# mtime fresh, so only files untouched for 30 minutes are someone's leftovers.
sweep_tmp_packs() {
  local pack="$1/objects/pack"
  [ -d "$pack" ] || pack="$(git -C "$2" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/objects/pack"
  [ -d "$pack" ] || return 0
  /usr/bin/find "$pack" -maxdepth 1 -type f -name 'tmp_*' -mmin +30 -delete 2>/dev/null
  return 0
}

submodules() {   # submodules <dir>: init/update recorded submodules; "" or a note
  [ -f "$1/.gitmodules" ] || return 0
  local log="$CR_RESULTS/.$2.sub"
  bounded_capture "$CR_CLONE_SECS" 1 "$log" git -C "$1" submodule update --init --recursive --quiet \
    || printf '; submodules not updated: %s' "$(first_line "$log")"
}

clone_one() {
  local name="$1" url="$2" dest="$CR_DIR/$1" tmp log note why
  if [ "$CR_DRY" -eq 1 ]; then result "$name" cloned "from $url"; return 0; fi
  why="$(unreachable "$url")"
  if [ -n "$why" ]; then result "$name" skipped "missing; not cloned ($why)"; return 0; fi
  tmp="$CR_DIR/.clone-repos.$name.$$"
  log="$CR_RESULTS/.$name.log"
  rm -rf "$tmp"
  if ! bounded_capture "$CR_CLONE_SECS" 0.2 "$log" git clone --quiet -- "$url" "$tmp"; then
    rm -rf "$tmp"
    result "$name" failed "clone failed: $(first_line "$log")"; return 0
  fi
  if [ -e "$dest" ]; then
    rm -rf "$tmp"; result "$name" skipped "appeared while it was being cloned; left alone"; return 0
  fi
  mv "$tmp" "$dest" || { rm -rf "$tmp"; result "$name" failed "could not move the clone into place"; return 0; }
  note="$(submodules "$dest" "$name")"
  result "$name" cloned "$(git -C "$dest" rev-parse --abbrev-ref HEAD 2>/dev/null)$note"
}

sync_one() {
  local name="$1" url="$2" dest="$CR_DIR/$1"
  local gitdir origin op branch up counts ahead behind dirty log old new note remote merge rurl track why
  if [ ! -e "$dest" ]; then clone_one "$name" "$url"; return 0; fi
  if [ ! -e "$dest/.git" ]; then result "$name" skipped "exists but is not a git checkout"; return 0; fi
  gitdir="$(git -C "$dest" rev-parse --absolute-git-dir 2>/dev/null)" \
    || { result "$name" skipped "git cannot read it"; return 0; }
  origin="$(git -C "$dest" config --get remote.origin.url 2>/dev/null || true)"
  if [ "$(norm_url "$origin")" != "$(norm_url "$url")" ]; then
    result "$name" skipped "origin is ${origin:-<none>}, the manifest says $url"; return 0
  fi
  op="$(mid_operation "$gitdir")"
  if [ -n "$op" ]; then result "$name" skipped "$op; not fetched"; return 0; fi
  # A repository with its own core.sshCommand (a deploy key, a second
  # account) keeps it: an exported GIT_SSH_COMMAND would override it.
  if [ -n "$(git -C "$dest" config core.sshCommand 2>/dev/null)" ]; then unset GIT_SSH_COMMAND; fi

  branch="$(git -C "$dest" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  if [ -z "$branch" ]; then result "$name" skipped "detached HEAD"; return 0; fi
  remote="$(git -C "$dest" config --get "branch.$branch.remote" 2>/dev/null || true)"
  merge="$(git -C "$dest" config --get "branch.$branch.merge" 2>/dev/null || true)"
  if [ -z "$remote" ] || [ -z "$merge" ]; then result "$name" skipped "$branch tracks no remote branch"; return 0; fi

  if [ "$CR_DRY" -eq 0 ] && [ "$remote" != . ]; then
    rurl="$(git -C "$dest" config --get "remote.$remote.url" 2>/dev/null || true)"
    if [ -z "$rurl" ]; then result "$name" skipped "$branch tracks $remote, which is not a configured remote"; return 0; fi
    why="$(unreachable "$rurl")"
    if [ -n "$why" ]; then result "$name" skipped "not fetched ($why)"; return 0; fi
    # The ref @{upstream} reads, from the remote's own fetch refspec; spelled
    # out when that ref does not exist yet.
    track="$(git -C "$dest" rev-parse --symbolic-full-name "$branch@{upstream}" 2>/dev/null || true)"
    case "$track" in refs/remotes/*) ;; *) track="refs/remotes/$remote/${merge#refs/heads/}" ;; esac
    sweep_tmp_packs "$gitdir" "$dest"
    log="$CR_RESULTS/.$name.log"
    if ! bounded_capture "$CR_FETCH_SECS" 0.2 "$log" git -C "$dest" fetch --no-tags --quiet "$remote" "+$merge:$track"; then
      if grep -q "couldn't find remote ref" "$log" 2>/dev/null; then
        result "$name" skipped "$branch: its upstream branch is gone from $remote"
      else
        result "$name" skipped "fetch failed: $(first_line "$log")"
      fi
      return 0
    fi
  fi

  up="$(git -C "$dest" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
  if [ -z "$up" ]; then result "$name" skipped "$branch: its upstream branch is gone"; return 0; fi
  counts="$(git -C "$dest" rev-list --left-right --count 'HEAD...@{upstream}' 2>/dev/null)" \
    || { result "$name" skipped "$branch: cannot compare with $up"; return 0; }
  ahead="${counts%%[[:space:]]*}"; behind="${counts##*[[:space:]]}"
  if [ "$behind" -eq 0 ]; then result "$name" current ""; return 0; fi
  if [ "$ahead" -gt 0 ]; then
    result "$name" skipped "$branch diverged from $up ($ahead ahead, $behind behind)"; return 0
  fi
  dirty="$(git -C "$dest" status --porcelain --untracked-files=no 2>/dev/null | grep -c . || true)"
  if [ "${dirty:-0}" -gt 0 ]; then
    result "$name" skipped "$branch is $behind behind $up but has $dirty changed file(s)"; return 0
  fi
  if [ "$CR_DRY" -eq 1 ]; then
    result "$name" moved "$branch, $behind commit(s) behind $up as of its last fetch"; return 0
  fi
  old="$(git -C "$dest" rev-parse --short HEAD)"
  log="$CR_RESULTS/.$name.log"
  # Hooks off: a background job must not run code a fast-forward just pulled
  # (a tracked core.hooksPath such as .husky would). LFS smudge still runs.
  if ! git -C "$dest" -c core.hooksPath=/dev/null merge --ff-only --quiet '@{upstream}' >"$log" 2>&1; then
    result "$name" skipped "$branch: fast-forward refused: $(first_line "$log")"; return 0
  fi
  new="$(git -C "$dest" rev-parse --short HEAD)"
  note="$(submodules "$dest" "$name")"
  result "$name" moved "$branch $old..$new ($behind commit(s) from $up)$note"
}

if [ "${1:-}" = "--worker" ]; then
  sync_one "$2" "$3"
  exit 0
fi

# ── The run ──────────────────────────────────────────────────────────────────
TARGET_DIR="" MANIFEST="" ROLE="" HOST="" DRY=0 AUDIT=0 BACKGROUND=0 LAST=0 LOG_TO=""
JOBS="${CLONE_REPOS_JOBS:-${MAX_JOBS:-6}}"
FWD=()   # what a --background run hands to the detached one
for a in "$@"; do [ "$a" = --background ] || FWD+=("$a"); done
while [ $# -gt 0 ]; do
  case "$1" in
    --audit)      AUDIT=1; shift ;;
    --background) BACKGROUND=1; shift ;;
    --last)       LAST=1; shift ;;
    --log)        [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "clone-repos: --log needs a value" >&2; exit 64; }; LOG_TO="${2:-}"; shift 2 ;;
    --dir)        [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "clone-repos: --dir needs a value" >&2; exit 64; }; TARGET_DIR="${2:-}"; shift 2 ;;
    --manifest)   [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "clone-repos: --manifest needs a value" >&2; exit 64; }; MANIFEST="${2:-}"; shift 2 ;;
    --role)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "clone-repos: --role needs a value" >&2; exit 64; }; ROLE="${2:-}"; shift 2 ;;
    --host)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "clone-repos: --host needs a value" >&2; exit 64; }; HOST="${2:-}"; shift 2 ;;
    --jobs)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "clone-repos: --jobs needs a value" >&2; exit 64; }; JOBS="${2:-}"; shift 2 ;;
    --dry-run)    DRY=1; shift ;;
    -h|--help)    awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$SELF"; exit 0 ;;
    -*)           echo "clone-repos: unknown flag $1" >&2; exit 64 ;;
    *)            TARGET_DIR="$1"; shift ;;   # the old positional form
  esac
done

REPO_LOG="${CLONE_REPOS_LOG:-$HOME/.cache/system-config/repo-sync.log}"
LOCK="$(dirname "$REPO_LOG")/clone-repos.lock"
running_pid() {   # the pid of a run holding the lock, if one is alive
  local p; p="$(_sfl_owner "$LOCK")"
  [ -n "$p" ] && _sfl_pid_alive "$p" && echo "$p"
  return 0
}

if [ "$LAST" -eq 1 ]; then
  p="$(running_pid)"
  [ -z "$p" ] || echo "repos: a sync is running now (pid $p)"
  if [ -s "$REPO_LOG" ]; then
    at="$(/usr/bin/stat -f %m "$REPO_LOG")"; age=$(( ($(/bin/date +%s) - at) / 60 ))
    if [ "$age" -lt 120 ]; then ago="${age} min"; else ago="$((age / 60)) h"; fi
    echo "repos: last sync finished $(/bin/date -r "$at" '+%Y-%m-%d %H:%M') ($ago ago):"
    cat "$REPO_LOG"
  elif [ -e "$REPO_LOG.part" ] && [ -z "$p" ]; then
    echo "repos: WARNING: the last sync was interrupted before it finished (partial log: $REPO_LOG.part)"
  else
    echo "repos: no finished sync yet"
  fi
  exit 0
fi

if [ "$BACKGROUND" -eq 1 ]; then
  if [ "$DRY" -eq 1 ] || [ "$AUDIT" -eq 1 ]; then echo "clone-repos: --background is for a real run" >&2; exit 64; fi
  p="$(running_pid)"
  if [ -n "$p" ]; then echo "repos: a sync is already running (pid $p); not starting another"; exit 0; fi
  mkdir -p "$(dirname "$REPO_LOG")" || { echo "repos: FAILED: cannot create $(dirname "$REPO_LOG")"; exit 1; }
  # Its own session (setsid after a fork, so never a group leader): a Ctrl-C
  # or a closed terminal ends the switch, not the sync.
  /usr/bin/perl -MPOSIX -e 'exit 0 if fork; POSIX::setsid(); exec { $ARGV[0] } @ARGV or exit 127' \
    "${BASH:-bash}" "$SELF" --log "$REPO_LOG" ${FWD[@]+"${FWD[@]}"} </dev/null >/dev/null 2>&1
  echo "repos: syncing in the background; the next switch shows the result (now: clone-repos --last)"
  exit 0
fi

WORK="" CM_DIR="" HAVE_LOCK=0 KILLED=0 OWN_PART=0 LOCK_NOTE=""
cleanup() {
  if [ -n "$CM_DIR" ]; then
    ssh -o ControlPath="$CM_DIR/%C" -O exit git@github.com >/dev/null 2>&1
    rm -rf "$CM_DIR"
  fi
  [ -z "$WORK" ] || rm -rf "$WORK"
  [ "$HAVE_LOCK" -eq 0 ] || single_flight_release "$LOCK"
  # A log that exists is a finished run's: a killed one leaves its .part, and
  # a run that never wrote one leaves the live run's alone.
  if [ "$OWN_PART" -eq 1 ] && [ "$KILLED" -eq 0 ]; then mv -f "$LOG_TO.part" "$LOG_TO" 2>/dev/null; fi
  return 0
}
trap cleanup EXIT
trap 'KILLED=1; exit 143' TERM HUP INT

# One run at a time (two would race on the same clones): a background run
# that finds one running leaves it be, a foreground one (bootstrap, by hand)
# waits for it, since its caller wants the result. Taken BEFORE the log is
# touched: a --log run that lost the race used to truncate the live run's
# .part and, on exit, rename it as a finished log missing its FAILED lines
# (review round 2, L-b).
if [ "$DRY" -eq 0 ] && [ "$AUDIT" -eq 0 ]; then
  mkdir -p "$(dirname "$LOCK")"
  waited=0
  while :; do
    single_flight_lock "$LOCK"
    case $? in
      0) HAVE_LOCK=1; break ;;
      2) LOCK_NOTE="repos: WARNING: cannot take the run lock $LOCK; running unguarded"; break ;;
    esac
    if [ -n "$LOG_TO" ]; then echo "repos: another sync is running (pid ${SFL_PID:-?}); this one stops"; exit 0; fi
    [ "$waited" -gt 0 ] || echo "repos: waiting for the sync already running (pid ${SFL_PID:-?})"
    if [ "$waited" -ge "${CLONE_REPOS_WAIT_SECS:-1800}" ]; then echo "repos: FAILED: the running sync did not finish in ${CLONE_REPOS_WAIT_SECS:-1800} s"; exit 1; fi
    sleep 2; waited=$((waited + 2))
  done
fi

if [ -n "$LOG_TO" ]; then
  mkdir -p "$(dirname "$LOG_TO")" && : >"$LOG_TO.part" || { echo "repos: FAILED: cannot write $LOG_TO.part" >&2; exit 1; }
  OWN_PART=1
  # Appending: the workers write their lines to the same file at once.
  exec >>"$LOG_TO.part" 2>&1
fi
[ -z "$LOCK_NOTE" ] || echo "$LOCK_NOTE"

sc_load_paths
TARGET_DIR="${TARGET_DIR:-$HOME/Github}"
ROLE="${ROLE:-${SC_ROLE:-}}"
HOST="${HOST:-$(sc_host)}"
case "$JOBS" in ''|*[!0-9]*|0) JOBS=6 ;; esac
if [ -z "$MANIFEST" ] && sc_own_flake "${SC_SYSTEM_REPO:-}"; then
  if [ -f "$SC_SYSTEM_REPO/repos.json" ]; then
    MANIFEST="$SC_SYSTEM_REPO/repos.json"
  else
    echo "repos: no repos.json in $SC_SYSTEM_REPO, so fleet's is used (add one there to declare your own)"
  fi
fi
if [ -z "$MANIFEST" ]; then
  MANIFEST="$(dirname "$(dirname "$SELF")")/repos.json"
  [ -f "$MANIFEST" ] || [ -z "${SC_SYSTEM_REPO:-}" ] || MANIFEST="$SC_SYSTEM_REPO/repos.json"
fi
command -v jq >/dev/null 2>&1 || { echo "repos: FAILED: jq is not on PATH"; exit 1; }
[ -r "$MANIFEST" ] || { echo "repos: FAILED: no manifest at $MANIFEST"; exit 1; }
[ -n "$ROLE" ] || [ "$AUDIT" -eq 1 ] || echo "repos: WARNING: no role (SC_ROLE unset, no --role) — no scope of its own side, so only common, $HOST and (with cloneEveryScope) every side's scopes"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/clone-repos.XXXXXX")"
mkdir -p "$WORK/results"

# What a Mac has that the manifest does not say, so a repository cloned by
# hand can be declared before a fresh Mac needs it. A `git worktree` (its .git
# is a file) belongs to its main clone; a directory with no .git, or no
# origin, has nothing to clone from. A *-wt directory is usually a worktree,
# but one that is a full clone of a repository declared under no name at all
# is listed too: core-cloud-a11y-scaledown-wt was the only copy of
# the employer's core-cloud on the work Mac, and this audit passed over it.
if [ "$AUDIT" -eq 1 ]; then
  { jq -r '[.repos[] | keys[]] | unique[]' "$MANIFEST" >"$WORK/declared" \
      && jq -r '[.repos[][]] | unique[]' "$MANIFEST" >"$WORK/declared-urls"; } 2>/dev/null \
    || { echo "repos: FAILED: $MANIFEST is not a valid manifest"; exit 1; }
  n=0
  for d in "$TARGET_DIR"/*/; do
    d="${d%/}"; name="${d##*/}"
    # system-config is self-sync's, never the manifest's (see repos.json).
    [ "$name" = "$(basename "${SC_SYSTEM_REPO:-system-config}")" ] && continue
    [ -d "$d/.git" ] || continue
    url="$(git -C "$d" config --get remote.origin.url 2>/dev/null)" || continue
    case "$name" in
      *-wt|*-wt-*)
        grep -qxF -- "$url" "$WORK/declared-urls" && continue
        printf 'repos: undeclared %s\t%s (a *-wt full clone: declare its repository under its own name)\n' "$name" "$url"
        n=$((n + 1)); continue ;;
    esac
    grep -qxF -- "$name" "$WORK/declared" && continue
    printf 'repos: undeclared %s\t%s\n' "$name" "$url"; n=$((n + 1))
  done
  echo "repos: $n undeclared checkout(s) with an origin under $TARGET_DIR"
  exit 0
fi

# common, then this Mac's own side, then the host: a later scope wins a name.
# Which scopes are a side's is the manifest's "sides" (the mapping the git
# snapshot's owner table is built from, hosts/common/sc.nix), so a side may
# own a scope that is not named after its label; the scope that IS named after
# the role is the Mac's own too, as it always was. With the manifest's
# "cloneEveryScope": true (the owner's choice, 2026-10-25) every side's scopes
# come in after common, in the manifest's order, and this Mac's own are
# applied again after them so its side still wins a shared name; a scope no
# side names (another Mac's host scope) never comes in. Until 2026-12-03
# "every" was the two scopes `work` and `personal`, by name. Which scope a
# repository is in still decides whose it is, not which Mac may hold it. A
# scope a side names that the manifest lacks adds nothing here; the build's
# assertion is what names it. The shape of "sides" is checked here all the
# same (absent or null is no sides; anything else must be an object of lists
# of strings): a fresh-Mac bootstrap runs this from a checkout no build has
# judged. Names are directory names and URLs go to
# `git clone --`, so both are checked here, at the boundary, before anything
# is built from them.
if ! jq -r --arg role "$ROLE" --arg host "$HOST" '
    .repos as $r
    | ((if .sides == null then {} else .sides end) | if type == "object" then . else error("\"sides\" is not an object") end) as $sides
    | [$sides[] | if type == "array" then .[] else error("a side in \"sides\" is not a list of scopes") end
       | if type == "string" then . else error("a scope in \"sides\" is not a string") end] as $shared
    | [($r.common // {})]
      + (if .cloneEveryScope == true then [$shared[] | select(. != "common") | ($r[.] // {})] else [] end)
      + [($sides[$role] // [])[] | ($r[.] // {})]
      + [(if $role == "" then {} else ($r[$role] // {}) end), ($r[$host] // {})]
    | add | to_entries[] | "\(.key)\t\(.value)"' "$MANIFEST" >"$WORK/all" 2>"$WORK/jq.err"; then
  echo "repos: FAILED: $MANIFEST is not a valid manifest: $(first_line "$WORK/jq.err")"
  exit 1
fi
# The setting with no sides has no scope to bring in: said once, since the
# run otherwise looks like a manifest whose other scopes were all cloned.
if [ "$(jq -r '(.cloneEveryScope == true) and ((.sides == null) or ((.sides | length) == 0))' "$MANIFEST" 2>/dev/null)" = true ]; then
  echo "repos: WARNING: cloneEveryScope is set but the manifest names no sides, so no scope beyond this Mac's own is cloned"
fi
: >"$WORK/queue"
while IFS=$'\t' read -r name url; do
  [ -n "$name" ] || continue
  case "$name" in
    .|..|.*|*[!A-Za-z0-9._-]*) echo "repos: WARNING: ignored the manifest name '$name'"; continue ;;
  esac
  case "$url" in
    git@*:*|ssh://*|https://*|file://*|/*) ;;
    *) echo "repos: WARNING: ignored $name: '$url' is not a clone URL"; continue ;;
  esac
  # xargs splits on blanks and reads quotes and backslashes as its own syntax.
  case "$url" in *[[:space:]\'\"\\]*) echo "repos: WARNING: ignored $name: a blank or a quote in its URL"; continue ;; esac
  printf '%s %s\n' "$name" "$url" >>"$WORK/queue"
done <"$WORK/all"
sort -f -o "$WORK/queue" "$WORK/queue"
n_total="$(grep -c . "$WORK/queue" || true)"
[ "$n_total" -gt 0 ] || { echo "repos: the manifest declares nothing for ${ROLE:-no role}/$HOST"; exit 0; }

[ "$DRY" -eq 1 ] || mkdir -p "$TARGET_DIR" || { echo "repos: FAILED: cannot create $TARGET_DIR"; exit 1; }
# A clone killed mid-way (a switch interrupted) leaves its temporary directory;
# its pid is in the name, so only a dead run's leftovers are removed.
for d in "$TARGET_DIR"/.clone-repos.*; do
  [ -d "$d" ] || continue
  pid="${d##*.}"
  case "$pid" in ''|*[!0-9]*) continue ;; esac
  kill -0 "$pid" 2>/dev/null || rm -rf "$d"
done

# One SSH master for the whole run; the probe opens it and every worker's
# fetch rides on it. Under /tmp because a socket path may not exceed 104
# bytes and macOS's $TMPDIR alone is about 50.
SSH_PROBE=(ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
if [ "$DRY" -eq 0 ] && [ "$OWN_SSH" -eq 1 ] && CM_DIR="$(mktemp -d /tmp/cr-ssh.XXXXXX 2>/dev/null)"; then
  mux="-o ControlMaster=auto -o ControlPath=$CM_DIR/%C -o ControlPersist=60"
  export GIT_SSH_COMMAND="$GIT_SSH_COMMAND $mux"
  # shellcheck disable=SC2206  # word-split on purpose: three -o pairs
  SSH_PROBE+=($mux)
fi

# One probe per transport instead of a bound per repository when the network,
# the SSH key or a captive portal is in the way (a fresh Mac, a train).
SSH_OK=1 HTTPS_OK=1
if [ "$DRY" -eq 0 ] && grep -qE ' (git@github\.com:|ssh://git@github\.com/)' "$WORK/queue"; then
  # `ssh -T` exits 1 even when it works; the greeting is the only real answer.
  bounded_capture 20 0.2 "$WORK/probe" "${SSH_PROBE[@]}" -T git@github.com
  if ! grep -q "successfully authenticated" "$WORK/probe"; then
    SSH_OK=0
    echo "repos: WARNING: github.com unreachable over SSH ($(first_line "$WORK/probe")) — its repositories are reported, not fetched"
  fi
fi
if [ "$DRY" -eq 0 ] && grep -q ' https://github\.com/' "$WORK/queue"; then
  if ! bounded_capture 12 0.2 "$WORK/probe-https" curl -sS -o /dev/null --max-time 10 https://github.com/; then
    HTTPS_OK=0
    echo "repos: WARNING: github.com unreachable over HTTPS ($(first_line "$WORK/probe-https")) — its repositories are reported, not fetched"
  fi
fi

export CR_DIR="$TARGET_DIR" CR_RESULTS="$WORK/results" CR_DRY="$DRY" CR_SSH_OK="$SSH_OK" CR_HTTPS_OK="$HTTPS_OK"
export CR_FETCH_SECS="${CLONE_REPOS_FETCH_SECS:-120}" CR_CLONE_SECS="${CLONE_REPOS_CLONE_SECS:-1800}"
xargs -n 2 -P "$JOBS" "${BASH:-bash}" "$SELF" --worker <"$WORK/queue"

n_moved=0 n_cloned=0 n_skipped=0 n_failed=0 n_current=0
verb="updated" clv="cloned"
[ "$DRY" -eq 1 ] && verb="to update" clv="to clone"
while read -r name _; do
  if [ ! -s "$WORK/results/$name" ]; then
    n_failed=$((n_failed + 1)); echo "repos: FAILED  $name: the worker left no result"; continue
  fi
  IFS=$'\t' read -r status _ <"$WORK/results/$name"
  case "$status" in
    current) n_current=$((n_current + 1)) ;;
    moved)   n_moved=$((n_moved + 1)) ;;
    cloned)  n_cloned=$((n_cloned + 1)) ;;
    skipped) n_skipped=$((n_skipped + 1)) ;;
    *)       n_failed=$((n_failed + 1)) ;;
  esac
done <"$WORK/queue"

summary="repos: $n_moved $verb, $n_cloned $clv, $n_skipped skipped, $n_current current"
[ "$n_failed" -gt 0 ] && summary="$summary, $n_failed FAILED"
echo "$summary (${ROLE:-no role}/$HOST, $TARGET_DIR)"
[ "$n_failed" -eq 0 ]
