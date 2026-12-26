#!/usr/bin/env bash
# relock-commit: commit the flake.lock a successful switch just proved.
#
#   relock-commit [--repo DIR] [--closure-diff FILE] [--inputs FILE]
#                 [--dry-run] [--push | --no-push]
#
# WHY THIS EXISTS (2026-09-20). `nix-switch` starts with `nix flake update`,
# so every switch can move the pinned inputs -- and it left the relocked
# flake.lock sitting in the working tree, uncommitted. A lock nobody commits
# never reaches the other Mac, the fresh-Mac rebuild or the next clone, so
# "every nix-switch should update everything" (the owner's rule) stopped at
# the Mac that ran the switch: on 2026-09-20 a switch relocked nixpkgs to the
# 09-18 revision and a human had to notice and open PR #67 for it. Since the
# side-project inputs stopped carrying a rev in their URL the same day,
# flake.lock is ALSO where their reproducibility now lives -- one more reason
# it cannot be left on the floor.
#
# So this runs after a switch that ACTIVATED (never after a failed build: a
# lock that did not produce a working generation is not worth recording), and
# it is deliberately timid. The rules, in order:
#
#   1. flake.lock unchanged against HEAD -> say so, do nothing.
#   2. HEAD detached, or any OTHER tracked file modified, staged, deleted or
#      renamed -> do nothing and print the exact `git` line for the owner to
#      run. A switch
#      is not the place to guess what a half-finished edit meant, and this is
#      the common case on this fleet: the switch is usually run from inside a
#      task worktree with the task's own changes in it.
#   3. Otherwise commit ONLY flake.lock, with `git commit -- flake.lock`, so
#      anything a human happened to stage is neither committed nor unstaged.
#
# UNTRACKED files are ignored on purpose: `??` entries (a scratch file, a
# build log) say nothing about whether the lock is safe to record, and both
# Macs always have some.
#
# Pushing is off unless asked for (2026-12-13): a fork's first switch must not
# publish a commit its owner never chose to publish. It is on when paths.env
# says SC_RELOCK_PUSH=1 (the host's own declaration; an SC_RELOCK_PUSH in the
# environment wins over the file) or the caller passes `--push`; `--no-push`
# always wins over both. When it is on it is narrower still: only from `main`,
# only when the remote answers,
# never with --force, and never a branch a PR is open on -- a task
# worktree's branch belongs to its PR, so the commit lands there and the PR
# carries it. `--no-push` (and nix-switch's --no-commit-lock, which skips this
# script entirely) opt out. Before anything is pushed, a bounded fetch
# refreshes origin/main, and the push happens ONLY when the relock commit is
# the single commit main has that origin/main lacks and it touches flake.lock
# alone; anything else unpushed on main (a human's WIP: self-sync lets a
# switch run with local commits) means no push and a `pending` item. When
# origin/main moved meanwhile (the other Mac pushed) and its new commits left
# flake.lock alone, the one relock commit is rebased onto it. When they
# changed flake.lock at all, both Macs relocked, and no rebase happens: a
# rebase that merged the two locks as text would push a lock neither Mac
# built (PR #213 review round 2, M1'). A lock on origin that is equal or
# newer for every input wins and this one is dropped (main fast-forwards to
# it); otherwise it stays local and the next switch's self-sync drops it.
# Relock commits never stack: one an earlier switch could not push is folded
# into the next (2026-10-21, issue #200, PR #213 review H2/M1).
#
# This push is the one sanctioned exception to CLAUDE.md's "never push
# directly to main", and it is narrow on purpose: that rule binds agents
# doing a task, while this runs only inside the owner's own `nix-switch`,
# after an activation that proved the lock, with a commit that holds
# flake.lock and nothing else -- byte for byte the lock this Mac activated --
# as a fast-forward of origin/main: never a force, never a merge, never a
# commit a human wrote, never a tag.
#
# A FLAKE OF YOUR OWN (2026-12-26) may have no origin, or a git bundle file
# as its origin, and neither takes a push. There the lock is committed and the
# one line says so: no push is attempted and no `pending` item is left that a
# `git push` could never clear.
#
# Every path prints ONE line saying what it decided, because a switch that
# silently makes a commit is worse than one that makes none.

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/git-stored.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/checkout-layout.sh"
unset _LIBDIR

# First thing, before any git call: a caller's GIT_DIR, GIT_INDEX_FILE and the
# like would redirect every `git -C "$REPO"` below (2026-12-20, issue #220).
git_clear_repo_env

# An SC_RELOCK_PUSH in the environment wins over paths.env's (the convention
# every SC_* value follows), and sc_load_paths would overwrite it.
_rp_env="${SC_RELOCK_PUSH:-}"
sc_load_paths
[ -z "$_rp_env" ] || SC_RELOCK_PUSH="$_rp_env"
unset _rp_env

# Every check below reads commits as stored (git_clear_repo_env, above, sets
# it: scripts/lib/git-stored.sh says why). A local `git replace` ref would let
# is_relock and sole_unpushed read a stand-in while the push sends the real
# commit and its real parents (PR #213 review round 3, L-r3a).

LOG="$HOME/.cache/system-config/relock-commit.log"
log_init "$LOG"

REPO="" DIFF_FILE="" INPUTS_FILE="" DRY=0 PUSH=0 NO_PUSH=0
[ "${SC_RELOCK_PUSH:-0}" = 1 ] && PUSH=1
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)         [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "relock-commit: --repo needs a value" >&2; exit 64; }; REPO="${2:-}"; shift 2 ;;
    --closure-diff) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "relock-commit: --closure-diff needs a value" >&2; exit 64; }; DIFF_FILE="${2:-}"; shift 2 ;;
    --inputs)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "relock-commit: --inputs needs a value" >&2; exit 64; }; INPUTS_FILE="${2:-}"; shift 2 ;;
    --dry-run)      DRY=1; shift ;;
    --push)         PUSH=1; shift ;;
    --no-push)      NO_PUSH=1; shift ;;
    -h|--help)      awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "relock-commit: unknown flag $1" >&2; exit 64 ;;
  esac
done

[ "$NO_PUSH" -eq 0 ] || PUSH=0   # --no-push wins over --push and over paths.env
[ -n "$REPO" ] || REPO="$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$REPO" ] || REPO="${SC_SYSTEM_REPO:-}"
# -e, not -d: a git worktree's .git is a FILE naming its gitdir.
if [ ! -e "$REPO/.git" ] || [ ! -f "$REPO/flake.lock" ]; then
  echo "lock: no flake checkout at $REPO — nothing committed"
  log "no flake checkout at $REPO"
  exit 0
fi

git_repo() { git -C "$REPO" "$@"; }
RELOCK_SUBJECT="chore(flake): relock"
folded=""
# The symbolic ref itself, not `rev-parse --abbrev-ref`: that one says
# "heads/main" once a tag named main exists. "HEAD" means detached.
branch="$(git_repo symbolic-ref -q HEAD 2>/dev/null)"
branch="${branch#refs/heads/}"
[ -n "$branch" ] || branch=HEAD

# is_relock <rev>: a commit this script made -- flake.lock alone, our subject.
is_relock() {
  [ "$(git_repo diff-tree --no-commit-id --name-only -r "$1" 2>/dev/null)" = flake.lock ] || return 1
  case "$(git_repo log -1 --format=%s "$1" 2>/dev/null)" in "$RELOCK_SUBJECT "*) return 0 ;; esac
  return 1
}
# origin_main: the sha of the remote-tracking ref, spelled in full. The short
# name `origin/main` resolves to refs/tags/origin/main or
# refs/heads/origin/main first when one exists, and every guard below then
# compared against a local ref; one stray `git branch origin/main` let the
# push publish a human's commit (PR #213 review round 3, M-r3).
origin_main() { git_repo rev-parse -q --verify 'refs/remotes/origin/main^{commit}' 2>/dev/null; }
# sole_unpushed <rev>: <rev> is the ONE commit on HEAD's history that
# origin/main (as last fetched) does not have.
sole_unpushed() {
  local base
  base="$(origin_main)" || return 1
  [ "$(git_repo rev-list "$base..$1" 2>/dev/null)" = "$(git_repo rev-parse "$1" 2>/dev/null)" ]
}


# A flake of one's own whose origin takes no push (see the header). Asked of
# the PUSH url, which may differ from the one fetched.
no_push_why="" bundle=""
if [ "$NO_PUSH" -eq 0 ] && sc_own_flake "$REPO"; then
  url="$(git_repo remote get-url --push origin 2>/dev/null)" || url=""
  case "$url" in
    "")      no_push_why="this flake has no origin remote to push to" ;;
    file://*) bundle="${url#file://}" ;;
    /*)      bundle="$url" ;;
    *)       [ ! -f "$REPO/$url" ] || bundle="$REPO/$url" ;;
  esac
  # A file, or a .bundle that is not there now (its volume away): never a
  # repository. A bare repository is a directory and takes a push.
  case "$bundle" in
    "") ;;
    *.bundle) [ -d "$bundle" ] || no_push_why="origin is a git bundle file, which takes no push" ;;
    *) [ ! -f "$bundle" ] || no_push_why="origin is a git bundle file, which takes no push" ;;
  esac
  [ -n "$no_push_why" ] || bundle=""
  [ -z "$no_push_why" ] || PUSH=0
fi

# ── 1. Did flake.lock change at all? ─────────────────────────────────────────
# Against HEAD, not against the index: a lock `git add`ed but not committed by
# an earlier run of this script is still a change worth recording.
# An unchanged lock still owes a push when HEAD is a relock an earlier switch
# committed and could not push: nothing else would ever send it.
retry_push=0
if git_repo diff --quiet HEAD -- flake.lock 2>/dev/null; then
  if [ "$PUSH" -eq 1 ] && [ "$DRY" -eq 0 ] && [ "$branch" = main ] && is_relock HEAD && sole_unpushed HEAD; then
    retry_push=1
    echo "lock: flake.lock unchanged; pushing the earlier relock $(git_repo rev-parse --short HEAD) that never reached origin"
  else
    echo "lock: flake.lock unchanged — nothing to commit"
    log "flake.lock unchanged"
    exit 0
  fi
fi

# A detached HEAD has no branch to carry the commit: it would be an orphan the
# next checkout leaves behind, and no PR would ever take it (review round 2,
# L-f).
if [ "$branch" = HEAD ]; then
  echo "lock: flake.lock changed, but HEAD is detached — left for you:"
  echo "lock:   git -C $REPO switch <branch> && git -C $REPO commit -m '$RELOCK_SUBJECT $(date '+%Y-%m-%d')' -- flake.lock"
  log "declined: detached HEAD"
  exit 0
fi

# ── 2. Is anything ELSE tracked dirty? ───────────────────────────────────────
# --porcelain gives two status columns then the path; `??` is untracked (see
# the header) and a rename prints "old -> new", so the path is taken after the
# last " -> ". Everything else -- modified, added, deleted, unmerged -- counts.
dirty_others() {
  git_repo status --porcelain --untracked-files=no 2>/dev/null |
    while IFS= read -r line; do
      p="${line:3}"
      case "$p" in *" -> "*) p="${p##* -> }" ;; esac
      p="${p%\"}"; p="${p#\"}"
      [ "$p" = "flake.lock" ] || printf '%s\n' "$p"
    done
}
others=""
[ "$retry_push" -eq 1 ] || others="$(dirty_others)"
if [ -n "$others" ]; then
  n="$(printf '%s\n' "$others" | grep -c .)"
  echo "lock: flake.lock changed, but $n other tracked file(s) are dirty — left for you:"
  printf '%s\n' "$others" | sed 's/^/lock:   /' | head -n 10
  echo "lock:   git -C $REPO commit -m '$RELOCK_SUBJECT $(date '+%Y-%m-%d')' -- flake.lock"
  log "declined: $n other dirty tracked file(s)"
  exit 0
fi

# ── 3. Commit exactly one file ───────────────────────────────────────────────
msg_file="$(mktemp "${TMPDIR:-/tmp}/relock-commit.XXXXXX")"
reach="$(mktemp "${TMPDIR:-/tmp}/relock-reach.XXXXXX")"
ours_lock="$(mktemp "${TMPDIR:-/tmp}/relock-ours.XXXXXX")"
theirs_lock="$(mktemp "${TMPDIR:-/tmp}/relock-theirs.XXXXXX")"
trap 'rm -f "$msg_file" "$reach" "$ours_lock" "$theirs_lock"' EXIT
{
  printf '%s %s\n\n' "$RELOCK_SUBJECT" "$(date '+%Y-%m-%d')"
  printf 'Committed by nix-switch after a successful activation, so the lock that\n'
  printf 'built this generation reaches the other Mac and the fresh-Mac rebuild\n'
  printf 'instead of staying on the Mac that ran the switch.\n'
  if [ -n "$INPUTS_FILE" ] && [ -s "$INPUTS_FILE" ]; then
    printf '\nInputs that moved:\n\n'
    sed 's/^/  /' "$INPUTS_FILE"
  fi
  if [ -n "$DIFF_FILE" ] && [ -s "$DIFF_FILE" ]; then
    printf '\nWhat moved in the closure:\n\n'
    sed 's/^/  /' "$DIFF_FILE"
  fi
} >"$msg_file"

# Never stack relock commits. A relock an earlier switch committed on main and
# could not push (offline, or both Macs relocked) is folded into this one:
# it is unpublished by definition, and a second relock on top of it would
# fail the "only the relock is ahead" push rule below for ever.
fold=0
if [ "$retry_push" -eq 0 ] && [ "$branch" = main ] && is_relock HEAD && sole_unpushed HEAD; then fold=1; fi

if [ "$DRY" -eq 1 ]; then
  echo "lock: would commit flake.lock on $branch as:"
  sed 's/^/lock:   /' "$msg_file"
  [ "$fold" -eq 0 ] || echo "lock:   folding in the unpushed relock $(git_repo rev-parse --short HEAD)"
  if [ "$PUSH" -eq 1 ] && [ "$branch" = "main" ]; then
    echo "lock:   and would push it to origin/main"
  elif [ -n "$no_push_why" ]; then
    echo "lock:   and would NOT push: $no_push_why"
  elif [ "$PUSH" -eq 0 ]; then
    echo "lock:   and would NOT push (pushing is off; SC_RELOCK_PUSH=1 in paths.env or --push turns it on)"
  else
    echo "lock:   and would NOT push (branch is $branch, not main)"
  fi
  log "dry run on $branch"
  exit 0
fi

if [ "$fold" -eq 1 ]; then
  folded="$(git_repo rev-parse --short HEAD)"
  # --soft then the one path back to HEAD's: the index holds nothing of the
  # old relock, and the working tree keeps the lock this switch proved.
  if ! git_repo reset -q --soft HEAD~1 || ! git_repo reset -q -- flake.lock; then
    echo "lock: could not fold the unpushed relock $folded — nothing committed"
    log "fold of $folded failed"
    exit 0
  fi
  log "folded unpushed relock $folded"
  if git_repo diff --quiet HEAD -- flake.lock 2>/dev/null; then
    echo "lock: dropped the unpushed relock $folded — this switch's lock is the committed one"
    exit 0
  fi
fi

# `git commit -- <path>` commits the WORKING TREE version of that path and
# nothing else, whatever is staged -- which is the guarantee this script owes.
if [ "$retry_push" -eq 0 ]; then
  if ! out="$(git_repo commit -q -F "$msg_file" -- flake.lock 2>&1)"; then
    echo "lock: committing flake.lock failed — ${out%%$'\n'*}"
    log "commit failed: $out"
    exit 0
  fi
  sha="$(git_repo rev-parse --short HEAD 2>/dev/null)"
  echo "lock: committed flake.lock on $branch ($sha)${folded:+, folding in the unpushed $folded}"
  log "committed $sha on $branch"
fi

# ── 4. Push, from main only, and only the relock ─────────────────────────────
if [ "$PUSH" -eq 0 ]; then
  if [ "$NO_PUSH" -eq 1 ]; then
    echo "lock:   not pushed (--no-push)"
  elif [ -n "$no_push_why" ]; then
    echo "lock:   not pushed: $no_push_why"
    if [ -n "$bundle" ]; then
      if command -v flake-publish >/dev/null 2>&1; then
        echo "lock:   to put this lock in the bundle: flake-publish"
      else
        echo "lock:   to put this lock in the bundle: git -C $REPO bundle create '$bundle' main"
      fi
    fi
    # A marker an earlier origin of THIS checkout left can never be cleared.
    mark="$HOME/.cache/system-config/relock-push.pending"
    ! grep -qxF "repo=$REPO" "$mark" 2>/dev/null || rm -f "$mark"
    log "not pushed: $no_push_why"
  else
    echo "lock:   not pushed (pushing is off; SC_RELOCK_PUSH=1 in paths.env or --push turns it on)"
  fi
  exit 0
fi
if [ "$branch" != "main" ]; then
  echo "lock:   not pushed: on $branch, not main — it goes out with that branch's PR"
  exit 0
fi
# A relock commit that did not reach origin is a `pending` item until it does
# (scripts/pending-setup.sh reads this marker and drops it once the commit is
# on origin/main or no longer on main), so "updated" never silently stops at
# this Mac again.
PENDING_MARK="$HOME/.cache/system-config/relock-push.pending"
not_pushed() {   # not_pushed <reason> <command for the owner>
  mkdir -p "$(dirname "$PENDING_MARK")"
  printf 'sha=%s\nrepo=%s\nreason=%s\ncommand=%s\n' \
    "$(git_repo rev-parse HEAD 2>/dev/null)" "$REPO" "$1" "$2" >"$PENDING_MARK"
  echo "lock:   NOT pushed: $1 — \`pending\` lists it until it is"
  log "not pushed: $1"
  exit 0
}
settled() {      # settled <line>: nothing left to push; the marker is stale
  rm -f "$PENDING_MARK"
  echo "lock:   $1"
  log "$1"
  exit 0
}
# Bounded, because a Mac on a captive portal or a dead VPN makes a git fetch
# hang for minutes and this is the last step of a switch, not its own job.
# One call both proves origin answers and refreshes origin/main, which the
# rule below is judged against: `om` is its sha, read once per fetch and used
# by every check, the rebase and the fast-forward (see origin_main).
om=""
fetch_main() {
  bounded_capture 20 0.2 "$reach" git -C "$REPO" fetch --quiet --no-tags origin '+refs/heads/main:refs/remotes/origin/main' \
    && om="$(origin_main)"
}

# lock_not_older <theirs> <ours>: every input <ours> pins is pinned by
# <theirs> too, at the same or a later lastModified. Needs jq; without it the
# answer is "no", the timid one.
lock_not_older() {
  command -v jq >/dev/null 2>&1 || return 1
  jq -e -n --slurpfile t "$1" --slurpfile o "$2" '
    ($o[0].root // "root") as $root | $t[0].nodes as $th
    | all($o[0].nodes | to_entries[] | select(.key != $root);
          ($th[.key] // null) as $x
          | $x != null and ((.value.locked.lastModified // 0) <= ($x.locked.lastModified // 0)))' \
    >/dev/null 2>&1
}

rebase_in_progress() {
  local p
  for p in rebase-merge rebase-apply; do
    [ -e "$(git_repo rev-parse --path-format=absolute --git-path "$p" 2>/dev/null)" ] && return 0
  done
  return 1
}

# integrate: origin/main moved past this commit's base (the other Mac pushed
# after this switch's self-sync). The commit is local and unpublished, so
# moving it rewrites nothing anyone else has. Returns 0 when there is a
# rebased commit to push; every other outcome ends the script.
integrate() {
  local out
  # Origin's new commits touched flake.lock: both Macs relocked. Never a
  # rebase then, even a clean one: hunks that do not overlap merge into a
  # lock with their pins for some inputs and ours for others, which no Mac
  # built (review round 2, M1': peer moved a, this Mac moved b, the push
  # carried both).
  git_repo diff --quiet "$(git_repo merge-base HEAD "$om")" "$om" -- flake.lock || both_relocked
  if out="$(git_repo -c rebase.autoStash=false -c core.hooksPath=/dev/null rebase --quiet "$om" 2>&1)"; then
    # Origin left flake.lock alone, so the rebased lock is this Mac's byte for
    # byte. Checked anyway: it is the whole claim the push makes.
    git_repo diff --quiet "$ours" HEAD -- flake.lock && return 0
    not_pushed "the rebased flake.lock differs from the one this Mac activated" \
      "git -C $REPO diff $ours HEAD -- flake.lock    # then push or drop it by hand"
  fi
  log "rebase failed: $out"
  # A rebase that refused to start (another tracked file dirty, which the
  # retry path does not check) has nothing to abort.
  if rebase_in_progress && ! git_repo rebase --abort >/dev/null 2>&1; then
    not_pushed "the rebase onto origin/main failed and could not be aborted (${out%%$'\n'*})" \
      "git -C $REPO status    # finish or abort the rebase by hand"
  fi
  not_pushed "the rebase onto origin/main failed: ${out%%$'\n'*}" \
    "git -C $REPO pull --rebase origin main && git -C $REPO push origin main"
}

# both_relocked: origin/main changed flake.lock since this commit's base.
# When origin's lock is at least as new for every input, this one adds
# nothing: drop it (it holds flake.lock alone, so nothing else is lost) and
# fast-forward to theirs. Otherwise it stays local, and the next switch's
# self-sync drops it before relocking on top of theirs.
both_relocked() {
  local out dropped
  git_repo show "$om:flake.lock" >"$theirs_lock" 2>/dev/null
  git_repo show HEAD:flake.lock >"$ours_lock" 2>/dev/null
  if ! lock_not_older "$theirs_lock" "$ours_lock"; then
    not_pushed "origin/main changed flake.lock too (both Macs relocked) and this lock is newer for some input; it stays local and the next nix-switch drops it" \
      "git -C $REPO reset --keep refs/remotes/origin/main && nix-switch    # drop this lock, relock on top of theirs"
  fi
  dropped="$(git_repo rev-parse --short HEAD)"
  if ! git_repo reset -q --soft HEAD~1 || ! git_repo checkout -q HEAD -- flake.lock; then
    not_pushed "origin/main already has an equal or newer flake.lock, but dropping this relock failed" \
      "git -C $REPO reset --keep refs/remotes/origin/main"
  fi
  log "dropped relock $dropped: origin/main's lock is equal or newer"
  if ! out="$(git_repo -c core.hooksPath=/dev/null merge --ff-only --quiet "$om" 2>&1)"; then
    settled "dropped relock $dropped (origin/main's lock is equal or newer); the fast-forward was refused (${out%%$'\n'*}) — the next switch's checkout sync retries it"
  fi
  settled "origin/main already has an equal or newer flake.lock (the other Mac relocked) — dropped $dropped and fast-forwarded main to it"
}

ours="$(git_repo rev-parse HEAD)"
fetch_main || not_pushed "origin is unreachable" "git -C $REPO push origin main"
attempt=1
integrated=0
while :; do
  # HEAD is read once, here, and every check below and the push are given
  # this sha: read again after the checks (as it was until 2026-12-20), a
  # commit a human made in the gap became the thing pushed (issue #220).
  checked="$(git_repo rev-parse HEAD)"
  # The push carries exactly one commit, the one made above: anything else
  # unpushed on main is a human's (self-sync lets a switch run with local
  # commits), and publishing it here is the one thing this step must never do.
  # Two refusals, named apart: a commit hook can stage a second file into the
  # relock commit itself, and "0 other commits" would hide why (round 3, L-r3b).
  touched="$(git_repo diff-tree --no-commit-id --name-only -r "$checked" 2>/dev/null)"
  if [ "$touched" != flake.lock ]; then
    not_pushed "the relock commit touches more than flake.lock ($(printf '%s' "$touched" | tr '\n' ' ' | cut -c1-80); a commit hook staged it)" \
      "git -C $REPO show --stat HEAD    # take the other file(s) out of the commit by hand, then: git -C $REPO push origin main"
  fi
  if ! sole_unpushed "$checked"; then
    n="$(git_repo rev-list --count "$om..$checked" 2>/dev/null || echo '?')"
    not_pushed "main holds $((n - 1)) other unpushed commit(s) besides the relock" \
      "git -C $REPO log --oneline refs/remotes/origin/main..refs/heads/main    # push or drop them by hand, then: git -C $REPO push origin main"
  fi
  if ! git_repo merge-base --is-ancestor "$om" "$checked"; then
    # The rebase makes a new commit: once per fetch, then every check again
    # on what it made.
    [ "$integrated" -eq 0 ] || not_pushed "origin/main is still not under the relock after a rebase" \
      "git -C $REPO pull --rebase origin main && git -C $REPO push origin main"
    integrated=1
    integrate
    continue
  fi
  sha="$(git_repo rev-parse --short "$checked")"
  # No --force, ever. The branch alone: --no-follow-tags because a
  # push.followTags=true would publish local annotated tags with it, and a
  # full refspec because a tag named `main` makes a bare `main` ambiguous
  # (review round 2, L-a).
  if out="$(git_repo push --quiet --no-follow-tags --recurse-submodules=no origin "$checked:refs/heads/main" 2>&1)"; then
    rm -f "$PENDING_MARK"
    if [ "$checked" = "$ours" ]; then
      echo "lock:   pushed to origin/main"
    else
      echo "lock:   pushed to origin/main ($sha, rebased onto the origin/main another push had moved)"
    fi
    log "pushed $sha to origin/main"
    exit 0
  fi
  log "push rejected: $out"
  [ "$attempt" -lt 2 ] || not_pushed "the push was rejected twice" \
    "git -C $REPO pull --rebase origin main && git -C $REPO push origin main"
  attempt=2
  integrated=0
  fetch_main || not_pushed "the push was rejected and origin/main could not be fetched" \
    "git -C $REPO pull --rebase origin main && git -C $REPO push origin main"
done
