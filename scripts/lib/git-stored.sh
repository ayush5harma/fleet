#!/usr/bin/env bash
# Read a repository's commits as stored, and only the repository the script
# was told to read. Source via the _LIBDIR probe every script uses (see
# scripts/lib/proc.sh for its header).
#
# WHY (2026-12-20, issue #220). relock-commit.sh, self-sync.sh and
# clone-repos.sh decide whether a commit may be pushed or dropped from what
# git says the history is. A local `git replace` ref or a .git/info/grafts
# line changes that history as git reads it, and the same fake fooled the
# checks while the push or the reset acted on the real commits (PR #213
# review round 3, L-r3a). Each script carried its own copy of the export, and
# pending-setup.sh's merge-base calls carried none: one definition now.

# git_stored_env: the two switches, for a script that makes many calls.
# GIT_NO_REPLACE_OBJECTS leaves .git/info/grafts alone, so grafts are pointed
# at a path that cannot exist: git reads that (ENOTDIR) as none, silently,
# where /dev/null prints a deprecation hint.
git_stored_env() {
  export GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/dev/null/grafts
}

# git_clear_repo_env: drop the repository-level variables a caller may have
# inherited (GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_OBJECT_DIRECTORY and
# the rest of `git rev-parse --local-env-vars`: git hooks and `git rebase
# --exec` set them). A script started from inside another repository's hook
# would otherwise run every `git -C "$REPO"` against that repository's index
# and object store, and push or reset the wrong one. Then the two switches
# above, since the list includes them.
git_clear_repo_env() {
  local v
  for v in $(git rev-parse --local-env-vars 2>/dev/null); do unset "$v"; done
  git_stored_env
}

# git_stored <git args>: one call as stored, for a script that makes a few
# (pending-setup.sh) and must not change the environment of its other calls.
git_stored() {
  GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/dev/null/grafts git "$@"
}
