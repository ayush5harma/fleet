#!/usr/bin/env bash
# self-sync: bring the system-config checkout up to origin/main before a
# switch builds it -- only when that cannot cost anyone work.
#
#   self-sync [--repo DIR] [--dry-run]
#
# Run by nix-switch first thing (not on --no-update, which builds the checkout
# as it stands). It fast-forwards ONLY when all of these hold, and otherwise
# prints one WARNING line and leaves the tree exactly as it is, so the switch
# builds the local tree:
#
#   - HEAD is the branch main (a task worktree on its own branch is
#     building that branch on purpose)
#   - main tracks origin/main
#   - no merge, rebase, cherry-pick or revert is in progress
#   - no TRACKED file is modified or staged (untracked files do not count;
#     a fast-forward that would overwrite one is refused by git itself)
#   - origin answered a bounded fetch
#   - main is strictly behind origin/main (diverged is reported, never merged)
#
# One exception to "diverged is never touched": when EVERY commit main has
# that origin/main lacks is a relock commit (relock-commit.sh's subject, and
# flake.lock alone), they are dropped and main is reset to origin/main. That
# is what both Macs relocking at once leaves behind (PR #213 review M1), and
# nothing is lost: this run is an updating switch, whose `nix flake update`
# writes a lock at least as new right after. The dropped commits stay in the
# reflog, and the line names them.
#
# A FLAKE OF YOUR OWN (2026-12-26) is synced by the same rules. It often has
# no origin at all, which is its normal state and not a warning. Its origin
# may also be a git bundle file on disk, which answers a fetch like any
# remote and takes no push (scripts/relock-commit.sh).
#
# WHY (2026-10-21, review finding F7, issue #200). nix-switch never pulled its
# own repository: a Mac behind origin rebuilt and relocked its STALE
# flake.nix, so "keep current" never brought it the other Mac's config, and
# its relock commit then raced the other Mac's push. Every exit is 0: a
# switch is never blocked by this step, only told what it is building.

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/git-stored.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/checkout-layout.sh"
unset _LIBDIR

# Before the first git call (the --show-toplevel probe below reads GIT_DIR):
# a caller's repository variables must not pick the repository (issue #220).
git_clear_repo_env

REPO="" DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)    [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "self-sync: --repo needs a value" >&2; exit 64; }; REPO="${2:-}"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "self-sync: unknown flag $1" >&2; exit 64 ;;
  esac
done
[ -n "$REPO" ] || REPO="$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$REPO" ] || REPO="${SC_SYSTEM_REPO:-}"
# The checkout the environment does not name is the one paths.env does, never a
# guess (2026-12-13); with neither there is nothing to sync, said in one line.
[ -n "$REPO" ] || REPO="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
[ -n "$REPO" ] || { echo "checkout: no checkout known (set SC_SYSTEM_REPO or run it from the checkout) — nothing synced"; exit 0; }

export GIT_TERMINAL_PROMPT=0
# Commits are read as stored (git_clear_repo_env, above): a local `git replace`
# ref or a grafts line could make origin's history appear to contain a local
# commit, and the fast-forward then drops it from main (PR #213 review round
# 3, L-r3a; scripts/lib/git-stored.sh).
# Any core.sshCommand (global or this repo's own) wins: GIT_SSH_COMMAND would
# override it.
if [ -z "${GIT_SSH_COMMAND:-}" ] && [ -z "$(git -C "$REPO" config core.sshCommand 2>/dev/null)" ]; then
  export GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10"
fi

g() { git -C "$REPO" "$@"; }
local_tree() { echo "checkout: WARNING: $1 — building the local tree as it is"; exit 0; }

# -e, not -d: a worktree's .git is a file.
[ -e "$REPO/.git" ] || { echo "checkout: no git checkout at $REPO — nothing synced"; exit 0; }

OWN=0
sc_own_flake "$REPO" && OWN=1
# Asked before the branch: a flake that was never cloned from anywhere has
# nothing to be behind, whatever its branch is called.
if [ "$OWN" -eq 1 ] && ! g config remote.origin.url >/dev/null 2>&1; then
  echo "checkout: no origin remote — building the flake as it is"
  exit 0
fi

# Every ref below is spelled in full, or is HEAD once HEAD is known to be
# refs/heads/main: a short `main` or `origin/main` resolves to a tag or a
# local branch of that name first (PR #213 review round 3, M-r3).
head_ref="$(g symbolic-ref --quiet HEAD 2>/dev/null || true)"
[ -n "$head_ref" ] || local_tree "detached HEAD, not main"
[ "$head_ref" = refs/heads/main ] || local_tree "on ${head_ref#refs/heads/}, not main"
up="$(g rev-parse --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
if [ "$up" != refs/remotes/origin/main ]; then
  how=""
  [ "$OWN" -eq 0 ] || how=" (to sync it: git -C $REPO fetch origin && git -C $REPO branch --set-upstream-to=origin/main main)"
  local_tree "main tracks ${up:-nothing}, not origin/main$how"
fi
gitdir="$(g rev-parse --absolute-git-dir 2>/dev/null)"
for f in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do
  [ -e "$gitdir/$f" ] && local_tree "a merge or rebase is in progress"
done
dirty="$(g status --porcelain --untracked-files=no 2>/dev/null | grep -c . || true)"
[ "${dirty:-0}" -eq 0 ] || local_tree "$dirty tracked file(s) changed"

if [ "$DRY" -eq 1 ]; then
  echo "checkout: would fetch origin and fast-forward main if it is behind"
  exit 0
fi

# Bounded: a captive portal or a dead VPN makes a fetch hang for minutes, and
# this is the first thing a switch does.
log="$(mktemp "${TMPDIR:-/tmp}/self-sync.XXXXXX")"
trap 'rm -f "$log"' EXIT
if ! bounded_capture 30 1 "$log" git -C "$REPO" fetch --quiet origin '+refs/heads/main:refs/remotes/origin/main'; then
  local_tree "origin did not answer ($(sed -n '/./{p;q;}' "$log" | cut -c1-100))"
fi

om="$(g rev-parse -q --verify 'refs/remotes/origin/main^{commit}' 2>/dev/null)" \
  || local_tree "origin/main is missing after the fetch"
counts="$(g rev-list --left-right --count "HEAD...$om" 2>/dev/null)" \
  || local_tree "cannot compare main with origin/main"
ahead="${counts%%[[:space:]]*}"; behind="${counts##*[[:space:]]}"
if [ "$behind" -eq 0 ]; then
  if [ "$ahead" -gt 0 ]; then
    echo "checkout: main is current, with $ahead local commit(s) not on origin yet"
  else
    echo "checkout: main is current with origin/main"
  fi
  exit 0
fi
# only_relocks: every commit on main that origin/main lacks is a relock.
only_relocks() {
  local c
  for c in $(g rev-list "$om..HEAD" 2>/dev/null); do
    [ "$(g diff-tree --no-commit-id --name-only -r "$c" 2>/dev/null)" = flake.lock ] || return 1
    case "$(g log -1 --format=%s "$c" 2>/dev/null)" in "chore(flake): relock "*) ;; *) return 1 ;; esac
  done
}

old="$(g rev-parse HEAD)" old_short="$(g rev-parse --short HEAD)"
if [ "$ahead" -gt 0 ]; then
  only_relocks || local_tree "main has diverged from origin/main ($ahead local, $behind upstream)"
  dropped="$(g rev-list --abbrev-commit "$om..HEAD" | tr '\n' ' ')"
  g -c core.hooksPath=/dev/null reset --quiet --keep "$om" >"$log" 2>&1 \
    || local_tree "could not drop the unpushed relock commit(s) ${dropped% } ($(sed -n '/./{p;q;}' "$log" | cut -c1-100))"
  echo "checkout: dropped $ahead unpushed relock commit(s) (${dropped% }): origin/main moved, and this switch relocks on top of it"
else
  # Hooks off: a fast-forward of this repository runs no code it pulled.
  g -c core.hooksPath=/dev/null merge --ff-only --quiet "$om" >"$log" 2>&1 \
    || local_tree "the fast-forward was refused ($(sed -n '/./{p;q;}' "$log" | cut -c1-100))"
fi
echo "checkout: fast-forwarded main $old_short..$(g rev-parse --short HEAD) ($behind commit(s) from origin/main):"
# What is about to be built and activated as root, and the way back: origin/main
# has no branch protection, so these lines are the only review it gets here.
g log --oneline --no-decorate "$old..HEAD" 2>/dev/null | head -n 8 | sed 's/^/checkout:   /'
[ "$behind" -le 8 ] || echo "checkout:   ... and $((behind - 8)) more"
echo "checkout:   back to the old tree: git -C $REPO reset --keep $old_short && nix-switch --no-update"
exit 0
