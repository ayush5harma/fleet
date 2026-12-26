#!/usr/bin/env bash
# flake-publish: the off-machine copy of a flake that has no git host.
#
#   flake-publish [--repo DIR] [--to FILE] [--dry-run] [--check] [--force]
#
# Publishes the committed state of the checkout SC_SYSTEM_REPO names to the git
# bundle SC_FLAKE_BUNDLE names (both from paths.env; --repo and --to win), in
# the machine's area of iCloud ([90] System/Flake), where the fresh-Mac clone
# step finds it. An empty SC_FLAKE_BUNDLE is the feature off. Beside the
# bundle, in a folder of the same name without ".bundle", goes a readable
# snapshot of the same commit.
#
#   --dry-run  say what a run would do; write nothing
#   --check    at most one line, "<what is wrong> -- run: <command>", when the
#              copy is missing, behind or diverged, or tracked changes are
#              uncommitted; write nothing
#   --force    replace a copy that holds commits this checkout does not have
#
# Exit: 0  published, already current, or the feature is off
#       1  --check only: missing, behind, or uncommitted changes
#       3  the copy holds commits this checkout does not have; left as it is
#       4  it could not be done (destination unreachable, no checkout, ...)
#      64  usage
#
# WHY A BUNDLE (2026-12-26). This is for a flake kept on no git host. A bare
# repository in iCloud Drive is many small files that sync one by one and
# corrupt; a bundle is one file, replaced in one rename, and `git clone` and
# `git fetch` read it as they are.
#
# EVERY OPERATION ON THE DESTINATION IS BOUNDED. It is a FileProvider folder,
# where a read of an evicted file can block for ever, and this runs at the end
# of a switch: a hang or a failure here must cost a line, never the switch.
# So the published bundle is copied out once, bounded, and all git work on it
# is done on the copy.

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/git-stored.sh"
unset _LIBDIR

SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
MARK="SNAPSHOT-README.txt"
MARK_HEAD="fleet flake snapshot"

say() { printf 'flake-publish: %s\n' "$*"; }
die() { say "$*"; exit 4; }
usage() { say "$*" >&2; exit 64; }

REPO_ARG="" TO_ARG="" DRY=0 CHECK=0 FORCE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)    [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || usage "--repo needs a value"; REPO_ARG="$2"; shift 2 ;;
    --to)      [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || usage "--to needs a value"; TO_ARG="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --check)   CHECK=1; shift ;;
    --force)   FORCE=1; shift ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) usage "unknown flag $1" ;;
  esac
done

sc_seed_path
git_clear_repo_env
sc_load_paths
REPO="${REPO_ARG:-${SC_SYSTEM_REPO:-}}"
TO="${TO_ARG:-${SC_FLAKE_BUNDLE:-}}"

if [ -z "$TO" ]; then
  say "off: no SC_FLAKE_BUNDLE is declared, so no copy is published"
  exit 0
fi
case "$TO" in *.bundle) ;; *) usage "the bundle's name must end in .bundle: $TO" ;; esac
case "$TO" in /*) ;; *) TO="$PWD/$TO" ;; esac
[ -n "$REPO" ] || die "no checkout known (SC_SYSTEM_REPO in paths.env, or --repo)"
DIR="${TO%/*}" BASE="${TO##*/}" SNAP="${TO%.bundle}"

# Seconds one destination operation may take. --check runs inside `pending`,
# which gives an extra check 10 s in all.
IO_SECS="${FLAKE_PUBLISH_IO_SECS:-}"
case "$IO_SECS" in ''|*[!0-9]*) if [ "$CHECK" -eq 1 ]; then IO_SECS=4; else IO_SECS=30; fi ;; esac

# Read-only questions of the checkout.
repo() { git -C "$REPO" "$@"; }
H="$(repo rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || die "$REPO is not a git checkout with a commit"
ref="$(repo symbolic-ref -q HEAD 2>/dev/null)" || die "HEAD of $REPO is detached: check out a branch to publish it"
branch="${ref#refs/heads/}"
[ "$(repo rev-parse --is-shallow-repository 2>/dev/null)" != true ] \
  || die "$REPO is a shallow checkout: its bundle could not be cloned (git -C '$REPO' fetch --unshallow)"
dirty="$(repo --no-optional-locks status --porcelain --untracked-files=no 2>/dev/null | grep -c . || true)"
dirty="${dirty:-0}"

W="$(mktemp -d "${TMPDIR:-/tmp}/flake-publish.XXXXXX")" || die "mktemp failed"
TMP_BUNDLE="" TMP_SNAP="" LOCK=""
# dest <command...>: bounded, its output in $W/io.out; 124 when it did not end.
dest() { bounded_capture "$IO_SECS" 0.1 "$W/io.out" "$@"; }
why() { sed -n '/./{p;q;}' "$W/io.out" 2>/dev/null | cut -c1-160; }
probe() {   # probe -e|-d <path>: test(1), bounded; a hang ends the run
  local rc=0
  dest /bin/test "$1" "$2" || rc=$?
  [ "$rc" -ne 124 ] || die "the destination did not answer within ${IO_SECS}s: $2"
  return "$rc"
}
# ask <file>: a file iCloud has evicted is asked for and waited for, bounded,
# before it is read. A read fetches it by itself only in a process that may
# materialise files; an agent's shell may not, and there the read fails at
# once. Seen 2026-12-26: hours after a publish the snapshot's marker was
# evicted, and the next publish took the folder for somebody else's.
STAT="${FLAKE_PUBLISH_STAT:-/usr/bin/stat}" BRCTL="${FLAKE_PUBLISH_BRCTL:-/usr/bin/brctl}"
ask() {
  local i=0
  dest "$STAT" -f %Sf "$1" || return 0
  case "$(cat "$W/io.out")" in *dataless*) ;; *) return 0 ;; esac
  dest "$BRCTL" download "$1" || true
  while [ "$i" -lt $((IO_SECS * 5)) ]; do
    dest "$STAT" -f %Sf "$1" || return 0
    case "$(cat "$W/io.out")" in *dataless*) sleep 0.2; i=$((i + 1)) ;; *) return 0 ;; esac
  done
}
cleanup() {
  [ -z "$TMP_BUNDLE" ] || dest /bin/rm -f "$TMP_BUNDLE" || true
  [ -z "$TMP_SNAP" ] || dest /bin/rm -rf "$TMP_SNAP" || true
  [ -z "$LOCK" ] || single_flight_release "$LOCK"
  rm -rf "$W"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
git init -q --bare "$W/bare" >/dev/null 2>&1 || die "git init failed"

# ── What is published now ────────────────────────────────────────────────────
have=0 broken=0 tips="" pub_head="" pub_ref=""
if probe -e "$TO"; then
  have=1
  ask "$TO"
  dest /bin/cp "$TO" "$W/old.bundle" || die "could not read the published copy within ${IO_SECS}s, is iCloud still downloading it? $TO"
  if tips="$(git -C "$W/bare" bundle list-heads "$W/old.bundle" 2>/dev/null)" && [ -n "$tips" ]; then
    pub_head="$(printf '%s\n' "$tips" | awk '$2 == "HEAD" { print $1; exit }')"
    pub_ref="$(printf '%s\n' "$tips" | awk -v h="$pub_head" '$1 == h && $2 ~ /^refs\/heads\// { print $2; exit }')"
  else
    broken=1 tips=""
  fi
elif probe -e "$DIR/.$BASE.icloud"; then
  die "the published copy is in iCloud but not on this Mac yet: open $DIR in Finder, then run it again"
fi

# rewritten_relock <sha>: this checkout had <sha> at HEAD, and every commit of
# it that HEAD no longer has is a relock. relock-commit folds an unpushed relock
# into the next one and self-sync drops them, so without this the switch after
# one that published a relock would refuse for ever. The same rule as
# self-sync's only_relocks: flake.lock alone, relock-commit's subject. Nothing a
# person wrote, and nothing another Mac published that this one never had
# checked out, can match.
rewritten_relock() {
  local c
  repo log -g --format=%H HEAD 2>/dev/null | grep -x "$1" >/dev/null || return 1
  for c in $(repo rev-list "$1" "^$H" 2>/dev/null); do
    [ "$(repo diff-tree --no-commit-id --name-only -r "$c" 2>/dev/null)" = flake.lock ] || return 1
    case "$(repo log -1 --format=%s "$c" 2>/dev/null)" in "chore(flake): relock "*) ;; *) return 1 ;; esac
  done
}
# The copy is of one branch, the one published first. An experiment on another
# is not published over it: the bundle then held that branch alone, and back on
# the first one the publish was refused as another Mac's (review, 2026-12-26).
# --force publishes the branch that is checked out, for one renamed on purpose.
if [ "$FORCE" -eq 0 ] && [ -n "$pub_ref" ] && [ "$pub_ref" != "$ref" ]; then
  [ "$CHECK" -eq 1 ] || say "not published: $REPO is on branch $branch, and the published copy is of ${pub_ref#refs/heads/}"
  exit 0
fi
foreign=0 own=1
for tip in $(printf '%s\n' "$tips" | awk 'NF { print $1 }' | sort -u); do
  if repo cat-file -e "$tip^{commit}" 2>/dev/null; then
    if repo merge-base --is-ancestor "$tip" "$H" 2>/dev/null; then continue; fi
    if rewritten_relock "$tip"; then continue; fi
  fi
  foreign=1
  repo log -g --format=%H HEAD 2>/dev/null | grep -x "$tip" >/dev/null || own=0
done
current=0
if [ "$have" -eq 1 ] && [ "$broken" -eq 0 ] && [ "$pub_head" = "$H" ] && [ "$pub_ref" = "$ref" ]; then current=1; fi

# The command that runs this script, for a line a person reads.
self_cmd="flake-publish"
command -v flake-publish >/dev/null 2>&1 || self_cmd="bash '$SELF'"
pull_branch="${pub_ref#refs/heads/}"
pull_cmd="git -C '$REPO' pull --rebase '$TO' ${pull_branch:-HEAD}"
refusal="the published copy holds commits $REPO does not have (another Mac published) -- run: $pull_cmd"
# Every such commit was this checkout's own HEAD once: an amend or a rebase, and
# a pull would only bring the old commits back.
[ "$own" -eq 0 ] || refusal="the published copy holds commits that $REPO had and no longer has (an amend or a rebase here) -- to replace the copy run: $self_cmd --force"
unreadable="the published file is not a git bundle this can read: $TO (move it away, or $self_cmd --force)"

if [ "$CHECK" -eq 1 ]; then
  [ "$foreign" -eq 0 ] || { say "$refusal"; exit 3; }
  [ "$broken" -eq 0 ] || die "$unreadable"
  problem="" cmd="$self_cmd"
  if [ "$have" -eq 0 ]; then
    problem="no copy of $REPO is published yet"
  elif [ "$current" -eq 0 ]; then
    behind="$(repo rev-list --count "$pub_head..$H" 2>/dev/null || echo 0)"
    if [ "$behind" -gt 0 ]; then problem="the published copy is $behind commit(s) behind $REPO"
    else problem="the published copy is not at $REPO's $branch"; fi
  fi
  if [ "$dirty" -gt 0 ]; then
    [ -n "$problem" ] || cmd="git -C '$REPO' status    # commit, then $self_cmd"
    problem="${problem:+$problem, and }$dirty uncommitted tracked file(s) in $REPO are not in the published copy"
  fi
  [ -n "$problem" ] || exit 0
  say "$problem -- run: $cmd"
  exit 1
fi

if [ "$FORCE" -eq 0 ]; then
  [ "$foreign" -eq 0 ] || { say "$refusal"; exit 3; }
  [ "$broken" -eq 0 ] || die "$unreadable"
fi

short="$(repo rev-parse --short "$H")"
note_dirty() {
  [ "$dirty" -eq 0 ] || say "note: $dirty tracked file(s) with uncommitted changes are not in the copy"
}
# snapshot_current: the folder records this commit and branch.
snapshot_current() {
  probe -e "$SNAP/$MARK" || return 1
  ask "$SNAP/$MARK"
  dest /bin/cp "$SNAP/$MARK" "$W/mark" || return 1
  [ "$(head -n 1 "$W/mark")" = "$MARK_HEAD" ] && grep -x "commit: $H" "$W/mark" >/dev/null \
    && grep -x "branch: $branch" "$W/mark" >/dev/null
}
if [ "$current" -eq 1 ] && snapshot_current; then
  say "already current: $short ($branch) is published"
  note_dirty
  exit 0
fi

# ── The destination folder ───────────────────────────────────────────────────
# Two levels are made: Flake/, and [90] System above it on a Mac that keeps no
# secrets and so has none yet. A missing folder above those is iCloud not
# being there, and is not invented.
if ! probe -d "$DIR"; then
  UP="${DIR%/*}"
  if ! probe -d "$UP"; then
    probe -d "${UP%/*}" || die "the destination folder does not exist: $DIR (is iCloud Drive signed in?)"
    [ "$DRY" -eq 1 ] || dest /bin/mkdir "$UP" || die "could not make $UP: $(why)"
  fi
  [ "$DRY" -eq 1 ] || dest /bin/mkdir "$DIR" || die "could not make $DIR: $(why)"
fi

if [ "$DRY" -eq 1 ]; then
  if [ "$current" -eq 1 ]; then say "would rewrite the snapshot of $short in $SNAP (the bundle is current)"
  else say "would publish $short ($branch) to $TO, with its snapshot in $SNAP"; fi
  note_dirty
  exit 0
fi

mkdir -p "$HOME/.cache/system-config" 2>/dev/null || true
if single_flight_lock "$HOME/.cache/system-config/flake-publish.lock"; then
  LOCK="$HOME/.cache/system-config/flake-publish.lock"
else
  die "another flake-publish is running (pid ${SFL_PID:-?}); nothing done"
fi

# ── The bundle ───────────────────────────────────────────────────────────────
if [ "$current" -eq 0 ]; then
  # HEAD beside the branch, so that `git clone` of the file checks it out.
  repo bundle create "$W/new.bundle" HEAD "$ref" >"$W/io.out" 2>&1 || die "git bundle create failed: $(why)"
  H="$(git -C "$W/bare" bundle list-heads "$W/new.bundle" | awk '$2 == "HEAD" { print $1 }')"
  short="$(repo rev-parse --short "$H")"
  # In an empty repository: a bundle that leans on commits it does not hold
  # fails here rather than on the Mac that needs it.
  git -C "$W/bare" bundle verify "$W/new.bundle" >"$W/io.out" 2>&1 || die "the new bundle is not complete: $(why)"
  TMP_BUNDLE="$DIR/.$BASE.tmp.$$"
  dest /bin/cp "$W/new.bundle" "$TMP_BUNDLE" || die "could not write in $DIR: $(why)"
  dest git -C "$W/bare" bundle verify "$TMP_BUNDLE" || die "the copy written in $DIR does not verify: $(why)"
  dest /usr/bin/cmp -s "$W/new.bundle" "$TMP_BUNDLE" || die "the copy written in $DIR differs from the bundle"
  dest /bin/mv -f "$TMP_BUNDLE" "$TO" || die "could not replace $TO: $(why)"
  TMP_BUNDLE=""
  [ "$foreign" -eq 0 ] || say "replaced commits the published copy had and this checkout does not (--force)"
  say "published $short ($branch) to $TO"
  # A checkout cloned from the bundle has it as origin: its tracking ref moves
  # now, without a fetch, so nothing takes the published commit for unpushed
  # (relock-commit folds an unpushed relock, and `pending` lists one).
  url="$(repo config --get remote.origin.url 2>/dev/null || true)"
  if [ -n "$url" ] && dest /bin/test "$url" -ef "$TO"; then
    repo update-ref "refs/remotes/origin/$branch" "$H" 2>/dev/null || true
  fi
else
  say "the bundle is current; rewriting its snapshot"
fi

# ── The readable snapshot, only once the bundle is in place ──────────────────
# It replaces a folder, so only one this script wrote (or an empty one): a
# folder of the same name that is somebody's is left alone.
snapshot_replaceable() {
  probe -e "$SNAP" || return 0
  ask "$SNAP/$MARK"
  if dest /bin/cp "$SNAP/$MARK" "$W/mark" && [ "$(head -n 1 "$W/mark")" = "$MARK_HEAD" ]; then return 0; fi
  probe -d "$SNAP" && dest /bin/ls -A "$SNAP" && [ ! -s "$W/io.out" ]
}
write_snapshot() {
  local old="$DIR/.${SNAP##*/}.old.$$"
  mkdir "$W/snap" || return 1
  repo archive --format=tar -o "$W/snap.tar" "$H" >"$W/io.out" 2>&1 || return 1
  tar -xf "$W/snap.tar" -C "$W/snap" >"$W/io.out" 2>&1 || return 1
  rm -f "$W/snap/$MARK"
  {
    printf '%s\n' "$MARK_HEAD"
    printf 'commit: %s\nbranch: %s\n' "$H" "$branch"
    printf 'written: %s on %s\n\n' "$(date '+%Y-%m-%d %H:%M %Z')" "$(sc_host)"
    printf 'This folder is a snapshot written by a switch (flake-publish). Edits here are\n'
    printf 'overwritten by the next one. The working copy is %s:\n' "$REPO"
    printf 'change it there and commit. The history is in %s beside this folder,\n' "$BASE"
    printf 'and `git clone` reads that file as it is.\n'
  } >"$W/snap/$MARK" || return 1
  TMP_SNAP="$DIR/.${SNAP##*/}.tmp.$$"
  dest /bin/cp -R "$W/snap" "$TMP_SNAP" || return 1
  if probe -e "$SNAP"; then dest /bin/mv "$SNAP" "$old" || return 1; fi
  if ! dest /bin/mv "$TMP_SNAP" "$SNAP"; then dest /bin/mv "$old" "$SNAP" || true; return 1; fi
  TMP_SNAP=""
  dest /bin/rm -rf "$old" || true
}
if ! snapshot_replaceable; then
  die "$SNAP is not a snapshot this wrote, so it is left alone (the bundle is published)"
fi
write_snapshot || die "the bundle is published, but its snapshot in $SNAP could not be written: $(why)"
note_dirty
exit 0
