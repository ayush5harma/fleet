#!/usr/bin/env bash
# relock-commit against scratch git repositories: the whole decision table,
# plus the two guarantees the script owes -- it commits flake.lock and nothing
# else, and it never pushes anything it was not asked to.
#
# Nothing here touches the real checkout, the real remote, the network or
# $HOME: every case builds its own repository under `mktemp -d`, its own bare
# "origin" beside it, and runs the script with HOME pointed at the scratch
# tree (which is where its log goes) and --repo naming the scratch repo.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RC="$W/scripts/relock-commit.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

# mkrepo <name> [branch]: a repository with a committed flake.lock and one
# other tracked file, plus a bare origin it can push to.
mkrepo() {
  local name=$1 branch=${2:-work} d="$T/$1"
  rm -rf "$d" "$T/$name.git"
  git init -q --initial-branch=main "$d" >/dev/null 2>&1
  git -C "$d" config user.name  "Test"
  git -C "$d" config user.email "test@example.invalid"
  git -C "$d" config commit.gpgsign false
  printf '{ "nodes": { "root": {} }, "version": 7 }\n' > "$d/flake.lock"
  printf 'other\n' > "$d/other.txt"
  git -C "$d" add flake.lock other.txt
  git -C "$d" commit -q -m "base"
  git init -q --bare "$T/$name.git" >/dev/null 2>&1
  git -C "$d" remote add origin "$T/$name.git"
  git -C "$d" push -q origin main >/dev/null 2>&1
  [ "$branch" = "main" ] || git -C "$d" checkout -q -b "$branch"
  printf '%s\n' "$d"
}
relock() {   # relock <repo-dir> [args...] -- stdout+stderr, temp root masked
  local d=$1; shift
  # SC_RELOCK_PUSH=1: pushing is off by default since 2026-12-13, and this
  # table is the pushing one; relock-push-default.sh covers the default.
  HOME="$T/home" SC_RELOCK_PUSH=1 bash "$RC" --repo "$d" "$@" 2>&1 | sed "s#$T#<T>#g"
}
dirty_lock() { printf '{ "nodes": { "root": {}, "moved": {} }, "version": 7 }\n' > "$1/flake.lock"; }
head_of()    { git -C "$1" rev-parse HEAD; }
files_in_head() { git -C "$1" show --name-only --format= HEAD | grep -c .; }
mkdir -p "$T/home"

echo "================ 1. flake.lock unchanged: nothing to commit ==============="
d="$(mkrepo r1)"
before="$(head_of "$d")"
out="$(relock "$d")"
says "it says so"                  "$out" "flake.lock unchanged"
is   "no commit was made"          "$(head_of "$d")" "$before"
is   "exit 0"                      "$(HOME="$T/home" bash "$RC" --repo "$d" >/dev/null 2>&1; echo $?)" "0"

echo "================ 2. lock changed, tree clean, branch not main ============="
d="$(mkrepo r2)"
before="$(head_of "$d")"
dirty_lock "$d"
out="$(relock "$d")"
says "it committed"                "$out" "committed flake.lock on work"
[ "$(head_of "$d")" != "$before" ] && ok "HEAD moved" || bad "HEAD moved"
is   "the commit holds ONE file"   "$(files_in_head "$d")" "1"
is   "and that file is flake.lock" "$(git -C "$d" show --name-only --format= HEAD | tr -d ' \n')" "flake.lock"
says "subject is the relock form"  "$(git -C "$d" log -1 --format=%s)" "chore(flake): relock"
says "it declines to push"         "$out" "not pushed: on work, not main"
is   "the tree is clean after"     "$(git -C "$d" status --porcelain --untracked-files=no | wc -l | tr -d ' ')" "0"

echo "================ 3. another tracked file dirty: declines, names the line =="
d="$(mkrepo r3)"
before="$(head_of "$d")"
dirty_lock "$d"
printf 'edited\n' > "$d/other.txt"
out="$(relock "$d")"
says "it names the count"          "$out" "1 other tracked file(s) are dirty"
says "it names the file"           "$out" "other.txt"
says "it prints the git line"      "$out" "commit -m 'chore(flake): relock"
is   "no commit was made"          "$(head_of "$d")" "$before"
is   "exit 0 (not a failure)"      "$(HOME="$T/home" bash "$RC" --repo "$d" >/dev/null 2>&1; echo $?)" "0"

echo "================ 4. a STAGED second file is 'dirty' too =================="
# The guarantee is "never commits a second file", and `git commit -- flake.lock`
# alone would already give it -- but a switch that silently leaves someone's
# staged work behind is worse than one that stops, so this must DECLINE.
d="$(mkrepo r4)"
before="$(head_of "$d")"
dirty_lock "$d"
printf 'staged\n' > "$d/other.txt"
git -C "$d" add other.txt
out="$(relock "$d")"
says "it declines"                 "$out" "other tracked file(s) are dirty"
is   "no commit was made"          "$(head_of "$d")" "$before"
is   "the staged file is still staged" "$(git -C "$d" diff --cached --name-only | tr -d ' \n')" "other.txt"

echo "================ 5. UNTRACKED files are ignored =========================="
d="$(mkrepo r5)"
dirty_lock "$d"
printf 'scratch\n' > "$d/build.log"
mkdir -p "$d/result"; printf 'x\n' > "$d/result/x"
out="$(relock "$d")"
says "it still commits"            "$out" "committed flake.lock"
is   "the commit holds ONE file"   "$(files_in_head "$d")" "1"
is   "the untracked file survives" "$(cat "$d/build.log")" "scratch"

echo "================ 6. on main, origin reachable: it pushes ================="
d="$(mkrepo r6 main)"
dirty_lock "$d"
out="$(relock "$d")"
says "it committed"                "$out" "committed flake.lock on main"
says "it pushed"                   "$out" "pushed to origin/main"
is   "origin really moved"         "$(git -C "$T/r6.git" rev-parse main)" "$(head_of "$d")"

echo "================ 7. on main with --no-push: commit, no push =============="
d="$(mkrepo r7 main)"
dirty_lock "$d"
out="$(relock "$d" --no-push)"
says "it committed"                "$out" "committed flake.lock on main"
says "it says why it did not push" "$out" "not pushed (--no-push)"
[ "$(git -C "$T/r7.git" rev-parse main)" != "$(head_of "$d")" ] && ok "origin did NOT move" || bad "origin did NOT move"

echo "================ 8. on main, origin unreachable: commit, no push ========="
d="$(mkrepo r8 main)"
git -C "$d" remote set-url origin "$T/does-not-exist.git"
dirty_lock "$d"
out="$(relock "$d")"
says "it committed anyway"         "$out" "committed flake.lock on main"
says "it names the reason"         "$out" "origin is unreachable"
saysnt "and never claims a push"   "$out" "pushed to origin/main"
MARK="$T/home/.cache/system-config/relock-push.pending"
[ -f "$MARK" ] && ok "it leaves a pending marker" || bad "it leaves a pending marker"
is   "naming the commit"           "$(sed -n 's/^sha=//p' "$MARK" 2>/dev/null)" "$(head_of "$d")"
rm -f "$MARK"

echo "================ 9. --dry-run changes nothing ==========================="
d="$(mkrepo r9 main)"
before="$(head_of "$d")"
dirty_lock "$d"
out="$(relock "$d" --dry-run)"
says "it previews the commit"      "$out" "would commit flake.lock on main"
says "it previews the push"        "$out" "would push it to origin/main"
is   "no commit was made"          "$(head_of "$d")" "$before"
is   "the lock is still dirty"     "$(git -C "$d" status --porcelain -- flake.lock | tr -d ' ')" "Mflake.lock"
[ "$(git -C "$T/r9.git" rev-parse main)" = "$before" ] && ok "origin did NOT move" || bad "origin did NOT move"

echo "================ 10. --dry-run off main says it would not push ==========="
d="$(mkrepo r10)"
dirty_lock "$d"
out="$(relock "$d" --dry-run)"
says "it says it would not push"   "$out" "would NOT push (branch is work, not main)"

echo "================ 11. no flake checkout: says so, exit 0 =================="
mkdir -p "$T/not-a-repo"
out="$(relock "$T/not-a-repo")"
says "it says so"                  "$out" "no flake checkout"
is   "exit 0"                      "$(HOME="$T/home" bash "$RC" --repo "$T/not-a-repo" >/dev/null 2>&1; echo $?)" "0"

echo "================ 12. the message carries what moved ======================"
d="$(mkrepo r12)"
dirty_lock "$d"
printf 'nixpkgs:\n  old (2026-09-14)\n  -> new (2026-09-18)\n' > "$T/moved.txt"
printf 'netbird: 1.3.1 -> 1.3.2\n' > "$T/diff.txt"
relock "$d" --inputs "$T/moved.txt" --closure-diff "$T/diff.txt" >/dev/null
body="$(git -C "$d" log -1 --format=%B)"
says "it lists the inputs"         "$body" "Inputs that moved:"
says "with the input's name"       "$body" "nixpkgs:"
says "it lists the closure diff"   "$body" "What moved in the closure:"
says "with the closure line"       "$body" "netbird: 1.3.1 -> 1.3.2"

# The other Mac: a second clone of the same origin that pushes first.
other_push() {   # other_push <name> <file> <text>
  local o="$T/$1.other"
  [ -d "$o" ] || git clone -q "$T/$1.git" "$o" 2>/dev/null
  git -C "$o" pull -q --ff-only origin main 2>/dev/null
  printf '%s\n' "$3" >"$o/$2"
  git -C "$o" add "$2"
  git -C "$o" -c user.name=Other -c user.email=o@example.invalid -c commit.gpgsign=false commit -q -m "other: $2"
  git -C "$o" push -q origin main
}

echo "================ 13. push rejected: rebased onto origin/main, pushed ======"
d="$(mkrepo r13 main)"
other_push r13 other.txt "the other Mac's change"
dirty_lock "$d"
out="$(relock "$d")"
says "it committed"                "$out" "committed flake.lock on main"
says "it pushed after a rebase"    "$out" "rebased onto the origin/main another push had moved"
is   "origin is the local HEAD"    "$(git -C "$T/r13.git" rev-parse main)" "$(head_of "$d")"
is   "on top of the other push"    "$(git -C "$d" log -1 --format=%s HEAD~1)" "other: other.txt"
is   "the commit holds ONE file"   "$(files_in_head "$d")" "1"
is   "and it is flake.lock"        "$(git -C "$d" show --name-only --format= HEAD | tr -d ' \n')" "flake.lock"
is   "the other change is here"    "$(cat "$d/other.txt")" "the other Mac's change"
[ -f "$MARK" ] && bad "no pending marker" || ok "no pending marker"

echo "================ 14. both Macs relocked: conflict, stays local, pending ==="
d="$(mkrepo r14 main)"
other_push r14 flake.lock '{ "nodes": { "root": {}, "theirs": {} }, "version": 7 }'
dirty_lock "$d"
out="$(relock "$d")"
says "it committed"                "$out" "committed flake.lock on main"
says "it says why not pushed"      "$out" "NOT pushed: origin/main changed flake.lock too"
mine="$(head_of "$d")"
says "the relock commit is kept"   "$(git -C "$d" log -1 --format=%s)" "chore(flake): relock"
is   "  on its ORIGINAL base"      "$(git -C "$d" log -1 --format=%s HEAD~1)" "base"
says "  with this Mac's lock"      "$(cat "$d/flake.lock")" '"moved"'
[ -d "$d/.git/rebase-merge" ] || [ -d "$d/.git/rebase-apply" ] && bad "no rebase left in progress" || ok "no rebase left in progress"
is   "the tree is clean"           "$(git -C "$d" status --porcelain --untracked-files=no | wc -l | tr -d ' ')" "0"
[ "$(git -C "$T/r14.git" rev-parse main)" != "$mine" ] && ok "origin did NOT get it" || bad "origin did NOT get it"
is   "the marker names it"         "$(sed -n 's/^sha=//p' "$MARK" 2>/dev/null)" "$mine"
says "with the owner's command"    "$(sed -n 's/^command=//p' "$MARK" 2>/dev/null)" "reset --keep refs/remotes/origin/main"
rm -f "$MARK"

echo "================ 15. other unpushed work on main: no rebase at all ========"
d="$(mkrepo r15 main)"
printf 'human\n' >"$d/human.txt"; git -C "$d" add human.txt; git -C "$d" commit -q -m "human work"
other_push r15 other.txt "moved"
dirty_lock "$d"
out="$(relock "$d")"
says "it declines the rebase"      "$out" "main holds 1 other unpushed commit(s) besides the relock"
is   "the human commit is untouched" "$(git -C "$d" log -1 --format=%s HEAD~1)" "human work"
is   "nothing of theirs merged in" "$(git -C "$d" log --format=%s | grep -c '^other:')" "0"
[ -f "$MARK" ] && ok "a pending marker" || bad "a pending marker"
rm -f "$MARK"

echo "================ 16. a clean push clears an old marker ===================="
d="$(mkrepo r16 main)"
mkdir -p "$(dirname "$MARK")"; printf 'sha=deadbeef\n' >"$MARK"
dirty_lock "$d"
out="$(relock "$d")"
says "it pushed"                   "$out" "pushed to origin/main"
[ -f "$MARK" ] && bad "the old marker is gone" || ok "the old marker is gone"

echo "================ 17. H2: a human commit on main is never published ========"
# The PR #213 review reproduction: one human WIP commit, origin NOT moved, a
# dirty lock. The first push used to publish the WIP along with the relock.
d="$(mkrepo r17 main)"
base17="$(git -C "$T/r17.git" rev-parse main)"
printf 'wip\n' >"$d/wip.txt"; git -C "$d" add wip.txt; git -C "$d" commit -q -m "human WIP, not for main"
dirty_lock "$d"
out="$(relock "$d")"
says "it committed the lock"       "$out" "committed flake.lock on main"
says "it refuses to push"          "$out" "NOT pushed: main holds 1 other unpushed commit(s) besides the relock"
saysnt "and never claims a push"   "$out" "pushed to origin/main"
is   "origin is exactly where it was" "$(git -C "$T/r17.git" rev-parse main)" "$base17"
is   "origin never saw the WIP"    "$(git -C "$T/r17.git" log --format=%s main | grep -c 'human WIP')" "0"
is   "the WIP is still local"      "$(git -C "$d" log -1 --format=%s HEAD~1)" "human WIP, not for main"
[ -f "$MARK" ] && ok "a pending marker" || bad "a pending marker"
says "  naming the owner's command" "$(sed -n 's/^command=//p' "$MARK" 2>/dev/null)" "log --oneline refs/remotes/origin/main..refs/heads/main"
rm -f "$MARK"

echo "================ 18. M1: both relocked, origin's lock is newer: drop + ff ==="
lock_at() { printf '{ "nodes": { "root": { "inputs": { "nixpkgs": "nixpkgs" } }, "nixpkgs": { "locked": { "lastModified": %s } } }, "root": "root", "version": 7 }\n' "$1"; }
d="$(mkrepo r18 main)"
other_push r18 flake.lock "$(lock_at 200)"
lock_at 100 >"$d/flake.lock"
out="$(relock "$d")"
says "it says why"                 "$out" "origin/main already has an equal or newer flake.lock"
saysnt "nothing pushed"            "$out" "pushed to origin/main"
is   "main IS origin/main now"     "$(head_of "$d")" "$(git -C "$T/r18.git" rev-parse main)"
is   "with origin's lock"          "$(cat "$d/flake.lock")" "$(lock_at 200)"
is   "no relock left on main"      "$(git -C "$d" log --format=%s | grep -c 'chore(flake): relock')" "0"
is   "the tree is clean"           "$(git -C "$d" status --porcelain --untracked-files=no | wc -l | tr -d ' ')" "0"
[ -f "$MARK" ] && bad "no pending marker" || ok "no pending marker"

echo "================ 19. M1: both relocked, an EQUAL lock is dropped too ======="
d="$(mkrepo r19 main)"
# The same pins, written in another key order: equal, not identical (the
# byte-identical lock is case 24).
other_push r19 flake.lock '{ "version": 7, "root": "root", "nodes": { "nixpkgs": { "locked": { "lastModified": 300 } }, "root": { "inputs": { "nixpkgs": "nixpkgs" } } } }'
lock_at 300 >"$d/flake.lock"
out="$(relock "$d")"
says "it drops its own"            "$out" "equal or newer flake.lock"
is   "main IS origin/main"         "$(head_of "$d")" "$(git -C "$T/r19.git" rev-parse main)"
rm -f "$MARK"

echo "================ 20. relock commits never stack ============================"
d="$(mkrepo r20 main)"
git -C "$d" remote set-url origin "$T/does-not-exist.git"
dirty_lock "$d"
relock "$d" >/dev/null                      # offline: committed, not pushed
first="$(git -C "$d" rev-parse --short HEAD)"
git -C "$d" remote set-url origin "$T/r20.git"
lock_at 400 >"$d/flake.lock"                # the next switch moves the lock again
out="$(relock "$d")"
says "it folds the earlier relock" "$out" "folding in the unpushed $first"
says "and pushes"                  "$out" "pushed to origin/main"
is   "ONE relock on top of base"   "$(git -C "$d" log -1 --format=%s HEAD~1)" "base"
is   "origin is the local HEAD"    "$(git -C "$T/r20.git" rev-parse main)" "$(head_of "$d")"
is   "holding the newest lock"     "$(git -C "$d" show HEAD:flake.lock)" "$(lock_at 400)"
[ -f "$MARK" ] && bad "the marker is cleared" || ok "the marker is cleared"

echo "================ 21. an unchanged lock still pushes an unpushed relock ====="
d="$(mkrepo r21 main)"
git -C "$d" remote set-url origin "$T/does-not-exist.git"
dirty_lock "$d"
relock "$d" >/dev/null
git -C "$d" remote set-url origin "$T/r21.git"
out="$(relock "$d")"                        # nothing moved since; online again
says "it says so"                  "$out" "pushing the earlier relock"
says "and pushes it"               "$out" "pushed to origin/main"
is   "origin has it"               "$(git -C "$T/r21.git" rev-parse main)" "$(head_of "$d")"
[ -f "$MARK" ] && bad "the marker is cleared" || ok "the marker is cleared"

# lock2 <a> <b>: a pretty-printed lock with two inputs whose pins sit far
# enough apart that a three-way merge takes one side's a and the other's b
# without a conflict.
lock2() {
  printf '{\n  "nodes": {\n    "a": {\n      "locked": {\n        "lastModified": %s\n      }\n    },\n' "$1"
  printf '    "b": {\n      "locked": {\n        "lastModified": %s\n      }\n    },\n' "$2"
  printf '    "root": {\n      "inputs": {\n        "a": "a",\n        "b": "b"\n      }\n    }\n  },\n  "root": "root",\n  "version": 7\n}\n'
}
# lock2_repo <name>: mkrepo on main whose committed, pushed lock is lock2 100 100.
lock2_repo() {
  local d; d="$(mkrepo "$1" main)"
  lock2 100 100 >"$d/flake.lock"
  git -C "$d" commit -q -am "two inputs"; git -C "$d" push -q origin main
  printf '%s\n' "$d"
}
# peer_lock <name> <lock text>: the other Mac relocks AND edits flake.nix in
# the same push, so origin's new commit is not a relock-only one.
peer_lock() {
  local o="$T/$1.other"
  [ -d "$o" ] || git clone -q "$T/$1.git" "$o" 2>/dev/null
  git -C "$o" pull -q --ff-only origin main 2>/dev/null
  printf '%s\n' "$2" >"$o/flake.lock"; printf '{ }\n' >"$o/flake.nix"
  git -C "$o" add flake.lock flake.nix
  git -C "$o" -c user.name=Other -c user.email=o@example.invalid -c commit.gpgsign=false commit -q -m "peer: relock with a flake.nix change"
  git -C "$o" push -q origin main
}

echo "================ 22. M1': both relocked, disjoint hunks: never a text merge =="
# The review round 2 reproduction: the peer moved a 100->200, this Mac moved
# b 100->300. A clean rebase used to push a=200,b=300, a lock no Mac built.
d="$(lock2_repo r22)"
peer_lock r22 "$(lock2 200 100)"
theirs22="$(git -C "$T/r22.git" rev-parse main)"
lock2 100 300 >"$d/flake.lock"
out="$(relock "$d")"
says "it committed"                "$out" "committed flake.lock on main"
says "it says both relocked"       "$out" "NOT pushed: origin/main changed flake.lock too"
saysnt "and never claims a push"   "$out" "pushed to origin/main"
is   "origin is the peer's commit" "$(git -C "$T/r22.git" rev-parse main)" "$theirs22"
is   "  with the peer's lock"      "$(git -C "$T/r22.git" show main:flake.lock)" "$(lock2 200 100)"
is   "HEAD holds this Mac's lock"  "$(git -C "$d" show HEAD:flake.lock)" "$(lock2 100 300)"
is   "  on its original base"      "$(git -C "$d" log -1 --format=%s HEAD~1)" "two inputs"
[ -d "$d/.git/rebase-merge" ] || [ -d "$d/.git/rebase-apply" ] && bad "no rebase left in progress" || ok "no rebase left in progress"
says "a pending marker, the way back" "$(sed -n 's/^command=//p' "$MARK" 2>/dev/null)" "reset --keep refs/remotes/origin/main"
rm -f "$MARK"

echo "================ 23. M1': the peer's lock is newer everywhere: drop + ff ===="
d="$(lock2_repo r23)"
peer_lock r23 "$(lock2 200 300)"
lock2 100 300 >"$d/flake.lock"
out="$(relock "$d")"
says "it drops its own"            "$out" "equal or newer flake.lock"
is   "main IS origin/main"         "$(head_of "$d")" "$(git -C "$T/r23.git" rev-parse main)"
is   "with the peer's lock"        "$(cat "$d/flake.lock")" "$(lock2 200 300)"
[ -f "$MARK" ] && bad "no pending marker" || ok "no pending marker"

echo "================ 24. both relocked to the byte-identical lock: drop + ff ===="
d="$(lock2_repo r24)"
peer_lock r24 "$(lock2 200 300)"
lock2 200 300 >"$d/flake.lock"
out="$(relock "$d")"
says "it drops its own"            "$out" "equal or newer flake.lock"
is   "main IS origin/main"         "$(head_of "$d")" "$(git -C "$T/r24.git" rev-parse main)"
is   "no relock left on main"      "$(git -C "$d" log --format=%s | grep -c 'chore(flake): relock')" "0"

echo "================ 25. L-a: the push carries the branch, never a tag =========="
d="$(mkrepo r25 main)"
git -C "$d" config push.followTags true
git -C "$d" tag -a private-tag -m "not for origin"
git -C "$d" tag main              # a tag named main: a bare `main` refspec is ambiguous
dirty_lock "$d"
out="$(relock "$d")"
says "it pushed"                   "$out" "pushed to origin/main"
is   "origin has the relock"       "$(git -C "$T/r25.git" rev-parse refs/heads/main)" "$(head_of "$d")"
is   "origin has no tags"          "$(git -C "$T/r25.git" tag -l | grep -c .)" "0"

echo "================ 26. L-c: retry path, another file dirty, origin moved ======"
d="$(mkrepo r26 main)"
git -C "$d" remote set-url origin "$T/does-not-exist.git"
dirty_lock "$d"
relock "$d" >/dev/null                      # offline: committed, not pushed
git -C "$d" remote set-url origin "$T/r26.git"
other_push r26 peer.txt "the other Mac's file"
printf 'edited\n' >"$d/other.txt"           # the retry path skips dirty_others
out="$(relock "$d")"
says "it says the rebase failed"   "$out" "NOT pushed: the rebase onto origin/main failed"
saysnt "  not 'could not be aborted'" "$out" "could not be aborted"
is   "the edit survives"           "$(cat "$d/other.txt")" "edited"
[ -d "$d/.git/rebase-merge" ] || [ -d "$d/.git/rebase-apply" ] && bad "no rebase left in progress" || ok "no rebase left in progress"
[ "$(git -C "$T/r26.git" log -1 --format=%s main)" = "other: peer.txt" ] && ok "origin did NOT get it" || bad "origin did NOT get it"
rm -f "$MARK"

echo "================ 27. L-f: a detached HEAD gets no orphan commit ============="
d="$(mkrepo r27 main)"
git -C "$d" checkout -q --detach
before="$(head_of "$d")"
dirty_lock "$d"
out="$(relock "$d")"
says "it says why"                 "$out" "HEAD is detached"
saysnt "  never 'that branch's PR'" "$out" "that branch's PR"
is   "no commit was made"          "$(head_of "$d")" "$before"
is   "the lock is still dirty"     "$(git -C "$d" status --porcelain -- flake.lock | tr -d ' ')" "Mflake.lock"

# human_commit <dir>: an unpushed human commit on main that edits other.txt,
# the file origin must never receive from this script.
human_commit() {
  printf 'human edit\n' >"$1/other.txt"
  git -C "$1" commit -q -am "human WIP 1"
}
# never_published <name> <dir> <origin sha before>: origin did not move, never
# saw the human edit, and the human commit is still local under the relock.
never_published() {
  is   "  origin is exactly where it was" "$(git -C "$T/$1.git" rev-parse refs/heads/main)" "$3"
  is   "  origin's other.txt is untouched" "$(git -C "$T/$1.git" show refs/heads/main:other.txt)" "other"
  # As stored: case 31's replace ref would otherwise answer for HEAD~1.
  is   "  the human commit is still local" "$(GIT_NO_REPLACE_OBJECTS=1 git -C "$2" log -1 --format=%s HEAD~1)" "human WIP 1"
  rm -f "$MARK"
}

echo "================ 28. M-r3: a local BRANCH named origin/main is not origin ===="
# The review round 3 reproduction: one mistyped `git branch origin/main` at the
# human commit made every short-name guard compare against it, and the
# relock and the human commit were pushed together.
d="$(mkrepo r28 main)"
base28="$(git -C "$T/r28.git" rev-parse refs/heads/main)"
human_commit "$d"
git -C "$d" branch origin/main
dirty_lock "$d"
out="$(relock "$d")"
says "it committed the lock"       "$out" "committed flake.lock on main"
says "it refuses to push"          "$out" "NOT pushed: main holds 1 other unpushed commit(s) besides the relock"
saysnt "and never claims a push"   "$out" "pushed to origin/main"
never_published r28 "$d" "$base28"

echo "================ 29. M-r3: a TAG named origin/main is not origin ============="
d="$(mkrepo r29 main)"
base29="$(git -C "$T/r29.git" rev-parse refs/heads/main)"
human_commit "$d"
git -C "$d" tag origin/main
dirty_lock "$d"
out="$(relock "$d")"
says "it refuses to push"          "$out" "NOT pushed: main holds 1 other unpushed commit(s) besides the relock"
saysnt "and never claims a push"   "$out" "pushed to origin/main"
never_published r29 "$d" "$base29"

echo "================ 30. M-r3: a stray origin/main ahead of the human commit ====="
# The third variant: the stray branch is the human commit plus another local
# one, so the old guard passed and the rebase went onto the stray branch.
d="$(mkrepo r30 main)"
base30="$(git -C "$T/r30.git" rev-parse refs/heads/main)"
human_commit "$d"
git -C "$d" checkout -q -b origin/main
printf 'x\n' >"$d/x.txt"; git -C "$d" add x.txt; git -C "$d" commit -q -m "local X"
git -C "$d" checkout -q main
dirty_lock "$d"
out="$(relock "$d")"
says "it refuses to push"          "$out" "NOT pushed: main holds 1 other unpushed commit(s) besides the relock"
saysnt "no rebase onto the stray branch" "$out" "rebased onto"
is   "  X never came onto main"    "$(git -C "$d" log --format=%s refs/heads/main | grep -c 'local X')" "0"
never_published r30 "$d" "$base30"

echo "================ 31. L-r3a: a replace ref cannot stand in for the relock ====="
# A relock R on top of a human commit H, and `git replace R R3` where R3 is a
# flake.lock-only relock on origin's main: read through the replacement, R
# looked like the one unpushed relock, and the push sent the real R and H.
d="$(mkrepo r31 main)"
base31="$(git -C "$T/r31.git" rev-parse refs/heads/main)"
human_commit "$d"
dirty_lock "$d"
git -C "$d" commit -q -m "chore(flake): relock 2026-10-22" -- flake.lock
r31="$(head_of "$d")"
git -C "$d" checkout -q -b stand-in refs/remotes/origin/main
dirty_lock "$d"
git -C "$d" commit -q -m "chore(flake): relock 2026-10-22" -- flake.lock
r3="$(head_of "$d")"
git -C "$d" checkout -q -f main; git -C "$d" branch -q -D stand-in
git -C "$d" replace "$r31" "$r3"
# The fixture is only worth something if git, left alone, is fooled by it.
is   "fixture: git alone sees one unpushed commit" "$(git -C "$d" rev-list --count refs/remotes/origin/main..HEAD)" "1"
out="$(relock "$d")"
saysnt "it never claims a push"    "$out" "pushed to origin/main"
saysnt "  nor takes the retry path" "$out" "pushing the earlier relock"
says "the real R is no lone relock" "$out" "flake.lock unchanged"
never_published r31 "$d" "$base31"

echo "================ 32. L-r3b: a hook that stages a second file is named ========"
d="$(mkrepo r32 main)"
base32="$(git -C "$T/r32.git" rev-parse refs/heads/main)"
printf '#!/bin/sh\necho hooked >>other.txt\ngit add other.txt\n' >"$d/.git/hooks/pre-commit"
chmod +x "$d/.git/hooks/pre-commit"
dirty_lock "$d"
out="$(relock "$d")"
says "it names the real reason"    "$out" "NOT pushed: the relock commit touches more than flake.lock (flake.lock other.txt"
saysnt "  not '0 other commits'"   "$out" "0 other unpushed commit(s)"
is   "origin is exactly where it was" "$(git -C "$T/r32.git" rev-parse refs/heads/main)" "$base32"
says "the owner's command"         "$(sed -n 's/^command=//p' "$MARK" 2>/dev/null)" "show --stat HEAD"
rm -f "$MARK"

echo "================ 33. L-r3a: a grafts file cannot hide the human commit ======"
# GIT_NO_REPLACE_OBJECTS leaves .git/info/grafts alone. A graft giving origin's
# main the human commit H as its parent put H "on origin": the relock R on top
# looked like the one unpushed relock and the retry path pushed it, which only
# origin's own connectivity check then refused.
d="$(mkrepo r33 main)"
base33="$(git -C "$T/r33.git" rev-parse refs/heads/main)"
human_commit "$d"
dirty_lock "$d"
git -C "$d" commit -q -m "chore(flake): relock 2026-10-25" -- flake.lock
printf '%s %s\n' "$base33" "$(git -C "$d" rev-parse HEAD~1)" >"$d/.git/info/grafts"
is   "fixture: git alone sees one unpushed commit" "$(git -C "$d" -c advice.graftFileDeprecated=false rev-list --count refs/remotes/origin/main..HEAD)" "1"
out="$(relock "$d")"
saysnt "it never takes the retry path" "$out" "pushing the earlier relock"
says "the real R is no lone relock" "$out" "flake.lock unchanged"
saysnt "  and git's graft hint stays out" "$out" "grafts is deprecated"
never_published r33 "$d" "$base33"

echo "================ 34. #220: the push names the sha that was checked =========="
# A ref that moved after the checks must not go out: the refspec carries the
# commit's own id, which a pre-push hook sees as the local ref (a branch name
# there would mean the ref is resolved again at push time).
d="$(mkrepo r34 main)"
printf '#!/bin/sh\ncat >"%s/prepush.in"\n' "$T" >"$d/.git/hooks/pre-push"
chmod +x "$d/.git/hooks/pre-push"
dirty_lock "$d"
out="$(relock "$d")"
says "it pushed"                   "$out" "pushed to origin/main"
is   "the local ref is the checked sha" "$(cut -d' ' -f1,2 "$T/prepush.in")" "$(head_of "$d") $(head_of "$d")"
is   "the remote ref is the branch" "$(cut -d' ' -f3 "$T/prepush.in")" "refs/heads/main"

echo "================ 34b. #220: a commit landing after the checks stays local ===="
# A git first on PATH that, the first time the ancestry check runs (the last
# check before the push), makes a human commit on main and then does what it
# was asked. With HEAD read again after the checks that commit was pushed.
d="$(mkrepo r34b main)"
mkdir -p "$T/racebin"
cat >"$T/racebin/git" <<RACE
#!/bin/bash
real="$(command -v git)"
case " \$* " in *" merge-base --is-ancestor "*)
  if [ ! -e "$T/raced" ]; then
    : >"$T/raced"
    printf 'human edit\n' >"$d/other.txt"
    "\$real" -C "$d" commit -q -am "human WIP in the gap"
  fi ;;
esac
exec "\$real" "\$@"
RACE
chmod +x "$T/racebin/git"
dirty_lock "$d"
out="$(PATH="$T/racebin:$PATH" relock "$d")"
is   "fixture: the commit landed in the gap" "$(git -C "$d" log -1 --format=%s)" "human WIP in the gap"
says "it pushed"                   "$out" "pushed to origin/main"
is   "origin has the relock alone" "$(git -C "$T/r34b.git" rev-parse refs/heads/main)" "$(git -C "$d" rev-parse HEAD~1)"
is   "origin's other.txt is untouched" "$(git -C "$T/r34b.git" show refs/heads/main:other.txt)" "other"

echo "================ 35. #220: an inherited GIT_DIR cannot redirect it =========="
# A switch started from a git hook or `git rebase --exec` inherits GIT_DIR and
# GIT_INDEX_FILE; every `git -C "$REPO"` would then act on that repository.
d="$(mkrepo r35 main)"
decoy="$(mkrepo r35decoy main)"
decoy_head="$(head_of "$decoy")"
dirty_lock "$d"
out="$(GIT_DIR="$decoy/.git" GIT_INDEX_FILE="$decoy/.git/index" relock "$d")"
says "it pushed the checkout"      "$out" "pushed to origin/main"
is   "origin has the relock"       "$(git -C "$T/r35.git" rev-parse refs/heads/main)" "$(head_of "$d")"
is   "the other repository is untouched" "$(head_of "$decoy")" "$decoy_head"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
