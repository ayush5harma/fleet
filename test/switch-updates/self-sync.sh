#!/usr/bin/env bash
# self-sync against scratch repositories: the whole decision table of
# scripts/self-sync.sh -- it fast-forwards main from origin/main only when
# main is checked out, tracks origin, is clean and strictly behind, and in
# every other state prints ONE warning line, changes nothing and exits 0.
#
# Every case builds its own bare "origin" and clones under `mktemp -d`, plus a
# second clone that plays the other Mac pushing; nothing touches the real
# checkout, the network or $HOME.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SS="$W/scripts/self-sync.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

export HOME="$T/home" GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
git config --global user.name Test
git config --global user.email test@example.invalid
git config --global commit.gpgsign false
git config --global init.defaultBranch main
git config --global advice.detachedHead false

# mk <name>: origin (bare), the Mac's clone on main, and "other" -- the other
# Mac's clone, which pushes with `other_push`.
mk() {
  local n=$1
  git init -q --bare "$T/$n.git"
  git clone -q "$T/$n.git" "$T/$n.other" 2>/dev/null
  printf 'base\n' >"$T/$n.other/flake.nix"
  git -C "$T/$n.other" add flake.nix
  git -C "$T/$n.other" commit -q -m base
  git -C "$T/$n.other" push -q origin main
  git clone -q "$T/$n.git" "$T/$n"
  printf '%s\n' "$T/$n"
}
other_push() {   # other_push <name> <text>
  printf '%s\n' "$2" >>"$T/$1.other/flake.nix"
  git -C "$T/$1.other" commit -q -am "other: $2"
  git -C "$T/$1.other" push -q origin main
}
sync() { local d=$1; shift; bash "$SS" --repo "$d" "$@" 2>&1 | sed "s#$T#<T>#g"; }
rc_of() { bash "$SS" --repo "$1" >/dev/null 2>&1; echo $?; }
head_of() { git -C "$1" rev-parse HEAD; }
tracking() { git -C "$1" rev-parse refs/remotes/origin/main; }

echo "================ 1. on main, clean, behind: fast-forwards =================="
d="$(mk s1)"; other_push s1 "two"; other_push s1 "three"
out="$(sync "$d")"
says "it says so"                    "$out" "checkout: fast-forwarded main"
says "with the count"                "$out" "(2 commit(s) from origin/main)"
is   "HEAD is origin's main"         "$(head_of "$d")" "$(git -C "$T/s1.git" rev-parse main)"
is   "exit 0"                        "$(rc_of "$d")" "0"

echo "================ 2. run again: current, nothing moves ======================"
before="$(head_of "$d")"
out="$(sync "$d")"
says "it says current"               "$out" "checkout: main is current with origin/main"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"

echo "================ 3. a feature branch builds as it is, unfetched ============"
d="$(mk s3)"; git -C "$d" checkout -q -b feat/x; other_push s3 "two"
before="$(head_of "$d")" track="$(tracking "$d")"
out="$(sync "$d")"
says "one warning line"              "$out" "checkout: WARNING: on feat/x, not main — building the local tree as it is"
is   "exactly one line"              "$(printf '%s\n' "$out" | grep -c .)" "1"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
is   "not even fetched"              "$(tracking "$d")" "$track"
is   "exit 0"                        "$(rc_of "$d")" "0"

echo "================ 4. a dirty tracked file: warning, untouched =============="
d="$(mk s4)"; other_push s4 "two"; printf 'edit\n' >>"$d/flake.nix"
before="$(head_of "$d")"
out="$(sync "$d")"
says "it names the reason"           "$out" "checkout: WARNING: 1 tracked file(s) changed"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
says "the edit survives"             "$(cat "$d/flake.nix")" "edit"

echo "================ 5. untracked files do not block it ======================="
d="$(mk s5)"; other_push s5 "two"; printf 'scratch\n' >"$d/build.log"
out="$(sync "$d")"
says "it fast-forwards"              "$out" "checkout: fast-forwarded main"
is   "the untracked file survives"   "$(cat "$d/build.log")" "scratch"

echo "================ 6. diverged: warning, never merged ======================="
d="$(mk s6)"; other_push s6 "two"
printf 'local\n' >"$d/local.txt"; git -C "$d" add local.txt; git -C "$d" commit -q -m local
before="$(head_of "$d")"
out="$(sync "$d")"
says "it says diverged"              "$out" "checkout: WARNING: main has diverged from origin/main (1 local, 1 upstream)"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
is   "no merge commit"               "$(git -C "$d" rev-list --count HEAD)" "2"

echo "================ 7. only ahead: current, the local commit named ==========="
d="$(mk s7)"
printf 'local\n' >"$d/local.txt"; git -C "$d" add local.txt; git -C "$d" commit -q -m local
out="$(sync "$d")"
says "current, with the count"       "$out" "checkout: main is current, with 1 local commit(s) not on origin yet"

echo "================ 8. main tracking something else ==========================="
d="$(mk s8)"; git -C "$d" branch -q --unset-upstream main
out="$(sync "$d")"
says "it says so"                    "$out" "checkout: WARNING: main tracks nothing, not origin/main"

echo "================ 9. origin unreachable: warning, exit 0 ==================="
d="$(mk s9)"; git -C "$d" remote set-url origin "$T/gone.git"
before="$(head_of "$d")"
out="$(sync "$d")"
says "it says origin did not answer" "$out" "checkout: WARNING: origin did not answer"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
is   "exit 0"                        "$(rc_of "$d")" "0"

echo "================ 10. --dry-run fetches and moves nothing ==================="
d="$(mk s10)"; other_push s10 "two"
before="$(head_of "$d")" track="$(tracking "$d")"
out="$(sync "$d" --dry-run)"
says "it says what it would do"      "$out" "checkout: would fetch origin and fast-forward main if it is behind"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
is   "not fetched"                   "$(tracking "$d")" "$track"

echo "================ 11. detached HEAD ========================================="
d="$(mk s11)"; git -C "$d" checkout -q --detach
out="$(sync "$d")"
says "it says detached"              "$out" "checkout: WARNING: detached HEAD, not main"

echo "================ 12. a merge in progress ==================================="
d="$(mk s12)"
printf 'theirs\n' >"$T/s12.other/flake.nix"; git -C "$T/s12.other" commit -q -am theirs; git -C "$T/s12.other" push -q origin main
git -C "$d" fetch -q origin
printf 'ours\n' >"$d/flake.nix"; git -C "$d" commit -q -am ours
git -C "$d" merge -q origin/main >/dev/null 2>&1
out="$(sync "$d")"
says "it says so"                    "$out" "checkout: WARNING: a merge or rebase is in progress"
[ -e "$d/.git/MERGE_HEAD" ] && ok "the merge is left as it was" || bad "the merge is left as it was"

echo "================ 13. an untracked file in the way: refused, kept =========="
d="$(mk s13)"
printf 'new\n' >"$T/s13.other/new.txt"; git -C "$T/s13.other" add new.txt; git -C "$T/s13.other" commit -q -m new; git -C "$T/s13.other" push -q origin main
printf 'mine\n' >"$d/new.txt"
before="$(head_of "$d")"
out="$(sync "$d")"
says "git refused the fast-forward"  "$out" "checkout: WARNING: the fast-forward was refused"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
is   "the untracked file is intact"  "$(cat "$d/new.txt")" "mine"

echo "================ 14. not a checkout ========================================"
mkdir -p "$T/plain"
out="$(sync "$T/plain")"
says "it says so"                    "$out" "checkout: no git checkout at <T>/plain"
is   "exit 0"                        "$(rc_of "$T/plain")" "0"

# relock <dir> <text>: the commit relock-commit.sh makes -- flake.lock alone.
relock_commit() {
  printf '%s\n' "$2" >"$1/flake.lock"; git -C "$1" add flake.lock
  git -C "$1" commit -q -m "chore(flake): relock 2026-10-21" -- flake.lock
}

echo "================ 15. diverged by relocks only: dropped, then current ======="
# PR #213 review M1: both Macs relocked, this one's push was declined, and the
# next switch used to build the stale tree and stack a second relock.
d="$(mk s15)"
relock_commit "$d" mine-1; relock_commit "$d" mine-2
other_push s15 "two"
r1="$(git -C "$d" rev-parse --short HEAD~1)"; r2="$(git -C "$d" rev-parse --short HEAD)"
out="$(sync "$d")"
says "it names what it dropped"      "$out" "checkout: dropped 2 unpushed relock commit(s) ($r2 $r1)"
says "then reports the move"         "$out" "checkout: fast-forwarded main $r2.."
says "listing the incoming commit"   "$out" "other: two"
says "and the way back"              "$out" "reset --keep $r2"
is   "HEAD is origin's main"         "$(head_of "$d")" "$(git -C "$T/s15.git" rev-parse main)"
is   "the tree is clean"             "$(git -C "$d" status --porcelain --untracked-files=no | wc -l | tr -d ' ')" "0"
out="$(sync "$d")"
says "a second run: current"         "$out" "checkout: main is current with origin/main"

echo "================ 16. diverged by a relock AND human work: untouched ========"
d="$(mk s16)"
printf 'local\n' >"$d/local.txt"; git -C "$d" add local.txt; git -C "$d" commit -q -m "human work"
relock_commit "$d" mine
other_push s16 "two"
before="$(head_of "$d")"
out="$(sync "$d")"
says "it says diverged"              "$out" "checkout: WARNING: main has diverged from origin/main (2 local, 1 upstream)"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"

echo "================ 17. a relock-subject commit touching more: untouched ======"
d="$(mk s17)"
printf 'x\n' >"$d/flake.lock"; printf 'y\n' >"$d/other.txt"; git -C "$d" add flake.lock other.txt
git -C "$d" commit -q -m "chore(flake): relock 2026-10-21"
other_push s17 "two"
before="$(head_of "$d")"
out="$(sync "$d")"
says "it says diverged"              "$out" "checkout: WARNING: main has diverged"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"

echo "================ 18. M-r3: a branch and a tag named origin/main are ignored =="
# PR #213 review round 3: a short `origin/main` resolves to a tag or a local
# branch of that name before the remote-tracking ref. Here both sit one
# commit past the human's, so read by the short name main looks merely behind.
d="$(mk s18)"
printf 'local\n' >"$d/local.txt"; git -C "$d" add local.txt; git -C "$d" commit -q -m "human work"
git -C "$d" branch stray
printf 's\n' >"$d/s.txt"; git -C "$d" add s.txt; git -C "$d" commit -q -m "stray"
git -C "$d" branch origin/main; git -C "$d" tag origin/main
git -C "$d" reset -q --hard HEAD~1; git -C "$d" branch -q -D stray
other_push s18 "two"
before="$(head_of "$d")"
out="$(sync "$d")"
says "it judges against origin"      "$out" "checkout: WARNING: main has diverged from origin/main (1 local, 1 upstream)"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"

echo "================ 19. M-r3: a tag named main does not stop a fast-forward ===="
# A tag `main` made `--short` read "heads/main", and a stray origin/main branch
# is not where main goes: the real remote-tracking ref is.
d="$(mk s19)"
git -C "$d" checkout -q -b origin/main
printf 's\n' >"$d/s.txt"; git -C "$d" add s.txt; git -C "$d" commit -q -m "stray"
git -C "$d" checkout -q main
git -C "$d" tag main
other_push s19 "two"
tagged="$(git -C "$d" rev-parse refs/tags/main)"
out="$(sync "$d")"
says "it fast-forwards"              "$out" "checkout: fast-forwarded main"
is   "to origin's main"              "$(head_of "$d")" "$(git -C "$T/s19.git" rev-parse refs/heads/main)"
is   "the tag is untouched"          "$(git -C "$d" rev-parse refs/tags/main)" "$tagged"
is   "the stray commit stayed off main" "$(git -C "$d" log --format=%s HEAD | grep -c '^stray$')" "0"

echo "================ 20. L-r3a: a replace ref cannot fake a fast-forward ========"
# origin's new commit O replaced by a copy whose parent is the local human
# commit: read through the replacement main is merely behind, and the
# fast-forward dropped the human commit from main.
d="$(mk s20)"
printf 'local\n' >"$d/local.txt"; git -C "$d" add local.txt; git -C "$d" commit -q -m "human work"
other_push s20 "two"
git -C "$d" fetch -q origin
o="$(tracking "$d")"
fake="$(git -C "$d" commit-tree "$o^{tree}" -p HEAD -m "other: two")"
git -C "$d" replace "$o" "$fake"
is   "fixture: git alone sees main merely behind" "$(git -C "$d" rev-list --left-right --count HEAD...refs/remotes/origin/main | tr -s '\t ' ' ')" "0 1"
before="$(head_of "$d")"
out="$(sync "$d")"
says "it says diverged"              "$out" "checkout: WARNING: main has diverged from origin/main (1 local, 1 upstream)"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
is   "the human file is still here"  "$(cat "$d/local.txt" 2>/dev/null)" "local"

echo "================ 21. L-r3a: a grafts file cannot fake a fast-forward ======="
# The same fake through .git/info/grafts, which GIT_NO_REPLACE_OBJECTS leaves
# alone: origin's commit grafted onto the local human commit.
d="$(mk s21)"
printf 'local\n' >"$d/local.txt"; git -C "$d" add local.txt; git -C "$d" commit -q -m "human work"
other_push s21 "two"
git -C "$d" fetch -q origin
printf '%s %s\n' "$(tracking "$d")" "$(head_of "$d")" >"$d/.git/info/grafts"
is   "fixture: git alone sees main merely behind" "$(git -C "$d" -c advice.graftFileDeprecated=false rev-list --left-right --count HEAD...refs/remotes/origin/main | tr -s '\t ' ' ')" "0 1"
before="$(head_of "$d")"
out="$(sync "$d")"
says "it says diverged"              "$out" "checkout: WARNING: main has diverged from origin/main (1 local, 1 upstream)"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
is   "the human file is still here"  "$(cat "$d/local.txt" 2>/dev/null)" "local"

echo "================ 22. #220: a grafts file cannot fake a relock-only drop ===="
# The drop path (test 15) resets main to origin's commit when every commit
# main has beyond it is a relock. A human's hand edit of flake.lock (right
# file, wrong subject) under a relock is 2 ahead, 1 behind and must be kept.
# A graft that cuts the hand edit out of the relock's history shows the relock
# alone on the base, a one-file change with the right subject: the reset would
# take the human commit with it.
d="$(mk s22)"
printf 'by hand\n' >"$d/flake.lock"; git -C "$d" add flake.lock
git -C "$d" commit -q -m "edit the lock by hand"
relock_commit "$d" mine
other_push s22 "two"
git -C "$d" fetch -q origin
printf '%s %s\n' "$(head_of "$d")" "$(git -C "$d" rev-parse HEAD~2)" >"$d/.git/info/grafts"
is   "fixture: git alone sees only the relock ahead" "$(git -C "$d" -c advice.graftFileDeprecated=false rev-list --left-right --count HEAD...refs/remotes/origin/main | tr -s '\t ' ' ')" "1 1"
before="$(head_of "$d")"
out="$(sync "$d")"
saysnt "it drops nothing"            "$out" "checkout: dropped"
says "it says diverged"              "$out" "checkout: WARNING: main has diverged from origin/main (2 local, 1 upstream)"
is   "HEAD unchanged"                "$(head_of "$d")" "$before"
is   "the hand edit is still on main" "$(GIT_GRAFT_FILE=/dev/null/grafts git -C "$d" log --format=%s | grep -c '^edit the lock by hand$')" "1"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
