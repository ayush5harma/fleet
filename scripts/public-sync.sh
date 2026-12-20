#!/usr/bin/env bash
# public-sync: bring the public repository up to this repository's main.
#
#   public-sync [--rev REV] [--branch NAME] [--remote URL] [--dry-run]
#               [--no-pr] [--merge]
#
#   --rev REV      what to publish (default origin/main: only what is merged)
#   --branch NAME  the branch it pushes to the public repository
#                  (default sync/<UTC date and time>); an existing one is
#                  refused, never overwritten
#   --remote URL   the public repository (default: the stand-in owner file's
#                  repoUrl, template/owner.nix, the address the export
#                  writes into the public tree)
#   --dry-run      export and compare, print what would change, push nothing
#   --no-pr        push the branch only
#   --merge        merge the pull request it opens (the owner's word "sync"
#                  covers it; nothing else merges into the public main)
#
# WHY (2026-12-04, issue #301). The public repository started as ONE commit
# of scripts/public-export.sh's tree, with none of this repository's history.
# From then on it keeps its own history: each sync is one commit on top of
# the public main holding exactly a fresh export, so a reader sees what
# changed and a contributor's pull request can be compared with it. The
# export proves the tree names no one before anything is committed; this
# script adds no file of its own.
#
# What it does: (1) public-export.sh --rev REV into a scratch directory
# (PUBLIC_SYNC_EXPORT_DIR, a test hook, hands in a prepared tree instead);
# (2) clones the public repository; (3) replaces its tree with the export,
# every file whatever the export's .gitignore says; (4) if nothing changed,
# says so and stops; (5) one commit by the public handle's noreply address,
# dated in UTC, built with no global git configuration (the clone and push
# do use the caller's, for credentials); (6) pushes a new
# branch and, unless --no-pr, opens a pull request against main with gh.
#
# Exit status: 0 done (or already current); 1 the export or a git step
# failed; 2 usage, or a branch name that already exists.
set -euo pipefail

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; }
die()   { echo "public-sync: $*" >&2; exit 2; }
fail()  { echo "public-sync: FAILED: $*" >&2; exit 1; }

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REV=origin/main BRANCH="" REMOTE="" DRY=0 PR=1 MERGE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --rev|--branch|--remote)
      [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "$1 needs a value"
      case "$1" in --rev) REV="$2" ;; --branch) BRANCH="$2" ;; --remote) REMOTE="$2" ;; esac
      shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --no-pr)   PR=0; shift ;;
    --merge)   MERGE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument '$1'" ;;
  esac
done
[ -n "$BRANCH" ] || BRANCH="sync/$(date -u +%Y-%m-%d-%H%M)"
case "$BRANCH" in main|master|''|-*|*' '*) die "not a branch to push: '$BRANCH'" ;; esac

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

if [ -z "$REMOTE" ]; then
  REMOTE="$(nix eval --raw --file "$REPO/template/owner.nix" repoUrl 2>/dev/null)" \
    || die "no --remote, and template/owner.nix has no readable repoUrl"
fi

# The same identity public-export.sh --commit uses: the public handle's plain
# noreply address (the <id>+<login> form would publish the account number).
# The handle is PUBLIC_COMMIT_NAME when set, else the owner part of the public
# repository's address (<owner>/<repository>, the last two parts of REMOTE): no
# account is written into this script (2026-12-13).
COMMIT_NAME="${PUBLIC_COMMIT_NAME:-}"
if [ -z "$COMMIT_NAME" ]; then
  COMMIT_NAME="$(printf '%s' "$REMOTE" | sed -E 's#/+$##; s#\.git$##' | awk -F'[:/]+' 'NF >= 3 { print $(NF - 1) }')"
fi
[ -n "$COMMIT_NAME" ] || die "cannot tell the public handle to commit as from '$REMOTE' (set PUBLIC_COMMIT_NAME)"
COMMIT_EMAIL="$COMMIT_NAME@users.noreply.github.com"

# (1) The export, proved clean by the export itself.
if [ -n "${PUBLIC_SYNC_EXPORT_DIR:-}" ]; then
  [ -d "$PUBLIC_SYNC_EXPORT_DIR" ] || fail "PUBLIC_SYNC_EXPORT_DIR $PUBLIC_SYNC_EXPORT_DIR is not a directory"
  EX="$PUBLIC_SYNC_EXPORT_DIR"
else
  git -C "$REPO" fetch -q origin 2>/dev/null || true
  EX="$T/export"
  bash "$REPO/scripts/public-export.sh" --rev "$REV" "$EX" >&2 || fail "the export did not verify (above); nothing was pushed"
fi

# Git without the caller's identity, signing and hooks: the caller's holds a
# private address and may sign commits or run hooks. The caller's global
# configuration is still read here, on purpose: the clone and the push reach
# the public repository through the caller's credential helper and URL
# rewrites, which isolating it would break.
g() {
  env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL \
      -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE \
      GIT_CONFIG_NOSYSTEM=1 \
    git -c user.name="$COMMIT_NAME" -c user.email="$COMMIT_EMAIL" \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
# Everything that decides what the commit holds (add, diff, commit) uses no
# global or system configuration at all: a global core.autocrlf or attributes
# file would rewrite the exported bytes, and the commit must be the export.
# The attributes file is named away too: git reads $XDG_CONFIG_HOME/git/attributes
# by default, with no configuration entry pointing at it.
gi() { GIT_CONFIG_GLOBAL=/dev/null g -c core.attributesFile=/dev/null "$@"; }

# (2) The public repository, as it is now.
P="$T/public"
g clone -q "$REMOTE" "$P" 2>"$T/clone.err" || fail "cannot clone $REMOTE: $(head -1 "$T/clone.err")"
if g -C "$P" ls-remote --exit-code --heads origin "$BRANCH" >/dev/null 2>&1; then
  die "the branch $BRANCH already exists on the public repository; name another"
fi
g -C "$P" checkout -q -b "$BRANCH" origin/main

# (3) Its tree becomes the export's, exactly.
g -C "$P" ls-files -z | (cd "$P" && xargs -0 rm -f --)
find "$P" -mindepth 1 -depth -type d -not -path "$P/.git" -not -path "$P/.git/*" -empty -delete
( cd "$EX" && tar --exclude=./.git -cf - . ) | ( cd "$P" && tar -xf - )
gi -C "$P" add -A -f

# (4) What changed, counted. --no-renames: a move is one D and one A (git
# would report R100, which no counter below knows). Whether anything changed
# is the diff itself, not the counters.
read -r added changed removed < <(gi -C "$P" diff --cached --no-renames --name-status \
  | awk '$1 == "A" { a++ } $1 == "M" || $1 ~ /^T/ { m++ } $1 == "D" { d++ } END { print a+0, m+0, d+0 }')
summary="$added added, $changed changed, $removed removed"
if gi -C "$P" diff --cached --no-renames --quiet; then
  echo "public-sync: the public repository is already current ($REMOTE main)"
  exit 0
fi
echo "public-sync: $summary"
if [ "$DRY" = 1 ]; then
  gi -C "$P" diff --cached --no-renames --stat | tail -15
  echo "public-sync: --dry-run, nothing pushed"
  exit 0
fi

# (5) One commit; (6) a branch and a pull request.
msg="sync: $summary

A fresh export of the upstream repository (scripts/public-export.sh),
proved to name no one before it was committed.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
TZ=UTC gi -C "$P" commit -q --no-verify -m "$msg"
n_tree="$(gi -C "$P" ls-files | wc -l | tr -d ' ')"
n_export="$(cd "$EX" && find . -name .git -prune -o \( -type f -o -type l \) -print | wc -l | tr -d ' ')"
[ "$n_tree" = "$n_export" ] || fail "committed $n_tree files of the export's $n_export; nothing was pushed"
g -C "$P" push -q origin "$BRANCH" || fail "push of $BRANCH failed"
echo "public-sync: pushed $BRANCH ($(g -C "$P" rev-parse --short HEAD))"

if [ "$PR" = 1 ]; then
  slug="$(perl -e '$_ = shift; s{/+$}{}; s{\.git$}{}; my @p = split m{[:/]+}; print join("/", @p[-2, -1]) if @p >= 3' "$REMOTE")"
  [ -n "$slug" ] || fail "cannot tell the GitHub repository from $REMOTE"
  url="$(gh pr create -R "$slug" --base main --head "$BRANCH" --title "sync: $summary" \
          --body "A fresh export of the upstream repository, proved to name no one (scripts/public-export.sh). $summary.")" \
    || fail "gh pr create failed; the branch $BRANCH is pushed"
  echo "public-sync: $url"
  if [ "$MERGE" = 1 ]; then
    gh pr merge -R "$slug" "$url" --merge >/dev/null || fail "gh pr merge failed: $url"
    echo "public-sync: merged $url"
  fi
fi
