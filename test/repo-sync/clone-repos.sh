#!/usr/bin/env bash
# clone-repos against local bare remotes: every state a declared repository
# can be in, what the sync does to it, and that it never touches local work.
#
# Nothing here reads or writes the real ~/Github, the real repos.json, the
# network or $HOME: every remote is a bare repository under `mktemp -d`, the
# manifest is written per case, HOME points into the scratch tree and
# SC_PATHS_ENV at an empty file, so the live paths.env (role, host) is never
# read. The one github.com SSH URL goes through a fake `ssh` on PATH that
# answers like a Mac with no network.
set -uo pipefail   # `run` pipes through sed; the script's status must survive it
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CR="$W/scripts/clone-repos.sh"
# The interpreter under test: bootstrap.sh runs on the stock /bin/bash 3.2,
# so run-all.sh runs this suite once more with SH=/bin/bash.
SH="${SH:-bash}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

export HOME="$T/home" SC_PATHS_ENV="$T/paths.env"
mkdir -p "$HOME" "$T/bin" "$T/remotes" "$T/seed" "$T/Github"
: >"$SC_PATHS_ENV"
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name Test
git config --global user.email test@example.invalid
git config --global commit.gpgsign false
git config --global init.defaultBranch main
git config --global advice.detachedHead false
# Offline, as far as github.com is concerned.
cat >"$T/bin/ssh" <<'EOF'
#!/bin/sh
echo "ssh: Could not resolve hostname github.com: nodename nor servname provided, or not known" >&2
exit 255
EOF
chmod +x "$T/bin/ssh"
export PATH="$T/bin:$PATH"

G="$T/Github"
# remote <name>: a bare origin with one commit, and a seed clone to push from.
remote() {
  git init -q --bare "$T/remotes/$1.git"
  git clone -q "$T/remotes/$1.git" "$T/seed/$1" 2>/dev/null
  printf 'line one\n' >"$T/seed/$1/file.txt"
  git -C "$T/seed/$1" add file.txt
  git -C "$T/seed/$1" commit -q -m "first"
  git -C "$T/seed/$1" push -q origin main
}
upstream_commit() {   # upstream_commit <name> <text>: a new commit on origin/main
  printf '%s\n' "$2" >>"$T/seed/$1/file.txt"
  git -C "$T/seed/$1" commit -q -am "upstream: $2"
  git -C "$T/seed/$1" push -q origin main
}
local_clone() { git clone -q "$T/remotes/$1.git" "$G/$1"; }
head_of()     { git -C "$1" rev-parse HEAD; }
manifest() {   # manifest <file> <json body for .repos>
  printf '{ "repos": %s }\n' "$2" >"$1"
}
run() {   # run [args...]: the sync over $G with the scratch manifest, temp root masked
  "$SH" "$CR" --dir "$G" --manifest "$T/repos.json" --role work --host testhost "$@" 2>&1 | sed "s#$T#<T>#g"
}

echo "================ setup: one repository per state ========================="
for r in behind dirty diverged midmerge detached noupstream current missing unreachable otherorigin; do remote "$r"; done
for r in behind dirty diverged midmerge detached noupstream current unreachable; do local_clone "$r"; done
git clone -q "$T/remotes/current.git" "$G/otherorigin"        # origin is not what the manifest says
mkdir -p "$G/notgit"; printf 'x\n' >"$G/notgit/readme"         # a directory, not a checkout

upstream_commit behind  "two"
upstream_commit dirty   "two";  printf 'local edit\n' >>"$G/dirty/file.txt"
upstream_commit diverged "two"
printf 'mine\n' >"$G/diverged/mine.txt"; git -C "$G/diverged" add mine.txt; git -C "$G/diverged" commit -q -m "local work"
# A real conflicted merge: the same line changed on both sides.
printf 'theirs\n' >"$T/seed/midmerge/file.txt"; git -C "$T/seed/midmerge" commit -q -am theirs; git -C "$T/seed/midmerge" push -q origin main
git -C "$G/midmerge" fetch -q origin
printf 'ours\n' >"$G/midmerge/file.txt"; git -C "$G/midmerge" commit -q -am ours
git -C "$G/midmerge" merge -q origin/main >/dev/null 2>&1
[ -e "$G/midmerge/.git/MERGE_HEAD" ] && ok "fixture: midmerge is mid-merge" || bad "fixture: midmerge is mid-merge"
upstream_commit midmerge "later"
midmerge_tracking="$(git -C "$G/midmerge" rev-parse origin/main)"
git -C "$G/detached" checkout -q --detach; upstream_commit detached "two"
git -C "$G/noupstream" checkout -q -b feature; upstream_commit noupstream "two"
upstream_commit unreachable "two"; mv "$T/remotes/unreachable.git" "$T/remotes/unreachable.moved"

before_dirty="$(head_of "$G/dirty")"; before_div="$(head_of "$G/diverged")"
before_mm="$(head_of "$G/midmerge")"; before_det="$(head_of "$G/detached")"
before_nou="$(head_of "$G/noupstream")"; before_cur="$(head_of "$G/current")"

R="$T/remotes"
manifest "$T/repos.json" "{
  \"common\":   { \"current\": \"$R/current.git\", \"offline\": \"git@github.com:example/offline.git\" },
  \"work\":     { \"behind\": \"$R/behind.git\", \"dirty\": \"$R/dirty.git\", \"diverged\": \"$R/diverged.git\",
                  \"midmerge\": \"$R/midmerge.git\", \"detached\": \"$R/detached.git\",
                  \"noupstream\": \"$R/noupstream.git\", \"missing\": \"$R/missing.git\",
                  \"unreachable\": \"$R/unreachable.git\", \"otherorigin\": \"$R/otherorigin.git\",
                  \"notgit\": \"$R/notgit.git\" },
  \"personal\": { \"personalonly\": \"$R/personalonly.git\" },
  \"otherhost\": { \"hostonly\": \"$R/hostonly.git\" }
}"
mkdir -p "$G/.clone-repos.stale.999999"   # a dead run's leftover (pid 999999)

echo "================ 1. first run ==========================================="
out="$(run)"; rc=$?
printf '%s\n' "$out" | sed 's/^/    | /'
is   "exit 0 (nothing FAILED)"              "$rc" "0"
says "behind+clean is fast-forwarded"       "$out" "repos: updated behind: main"
is   "  and is now at origin's main"        "$(head_of "$G/behind")" "$(git -C "$T/remotes/behind.git" rev-parse main)"
says "missing is cloned"                    "$out" "repos: cloned  missing (main)"
is   "  and is a real clone of origin"      "$(head_of "$G/missing")" "$(git -C "$T/remotes/missing.git" rev-parse main)"
says "dirty is skipped and says why"        "$out" "repos: skipped dirty: main is 1 behind origin/main but has 1 changed file(s)"
is   "  HEAD untouched"                     "$(head_of "$G/dirty")" "$before_dirty"
says "  the local edit survives"            "$(cat "$G/dirty/file.txt")" "local edit"
says "diverged is skipped"                  "$out" "repos: skipped diverged: main diverged from origin/main (1 ahead, 1 behind)"
is   "  HEAD untouched"                     "$(head_of "$G/diverged")" "$before_div"
says "mid-merge is skipped"                 "$out" "repos: skipped midmerge: mid-merge; not fetched"
is   "  HEAD untouched"                     "$(head_of "$G/midmerge")" "$before_mm"
[ -e "$G/midmerge/.git/MERGE_HEAD" ] && ok "  the merge is still in progress" || bad "  the merge is still in progress"
is   "  not even fetched"                   "$(git -C "$G/midmerge" rev-parse origin/main)" "$midmerge_tracking"
says "detached is skipped"                  "$out" "repos: skipped detached: detached HEAD"
is   "  HEAD untouched"                     "$(head_of "$G/detached")" "$before_det"
says "a branch with no upstream is skipped" "$out" "repos: skipped noupstream: feature tracks no remote branch"
is   "  HEAD untouched"                     "$(head_of "$G/noupstream")" "$before_nou"
saysnt "an up-to-date repo is silent"       "$out" " current:"
is   "  and untouched"                      "$(head_of "$G/current")" "$before_cur"
says "an unreachable remote is a skip"      "$out" "repos: skipped unreachable: fetch failed"
says "another origin is left alone"         "$out" "repos: skipped otherorigin: origin is"
says "a non-checkout is left alone"         "$out" "repos: skipped notgit: exists but is not a git checkout"
says "offline: one warning for github"      "$out" "repos: WARNING: github.com unreachable over SSH (ssh: Could not resolve hostname"
says "offline: the github repo is reported" "$out" "repos: skipped offline: missing; not cloned (github.com unreachable over SSH)"
[ -e "$G/offline" ] && bad "offline: nothing created" || ok "offline: nothing created"
saysnt "personal scope not applied on work" "$out" "personalonly"
saysnt "another host's scope not applied"   "$out" "hostonly"
says "the totals line"                      "$out" "repos: 1 updated, 1 cloned, 9 skipped, 1 current (work/testhost"
[ -e "$G/.clone-repos.stale.999999" ] && bad "a dead run's temp dir is swept" || ok "a dead run's temp dir is swept"

echo "================ 2. second run is a no-op =============================="
heads1="$(for d in "$G"/*/; do [ -e "$d/.git" ] && printf '%s %s\n' "$d" "$(head_of "$d")"; done)"
out="$(run)"; rc=$?
is   "exit 0"                               "$rc" "0"
saysnt "nothing updated"                    "$out" "repos: updated"
saysnt "nothing cloned"                     "$out" "repos: cloned"
says "the totals say so"                    "$out" "repos: 0 updated, 0 cloned, 9 skipped, 3 current"
heads2="$(for d in "$G"/*/; do [ -e "$d/.git" ] && printf '%s %s\n' "$d" "$(head_of "$d")"; done)"
is   "every HEAD is where it was"           "$heads2" "$heads1"

echo "================ 3. a failed clone fails the run, leaves nothing ======="
manifest "$T/repos.json" "{ \"common\": { \"ghost\": \"$R/does-not-exist.git\" } }"
out="$(run)"; rc=$?
is   "exit 1"                               "$rc" "1"
says "it names the failure"                 "$out" "repos: FAILED  ghost: clone failed"
[ -e "$G/ghost" ] && bad "no half clone under the final name" || ok "no half clone under the final name"
ls -d "$G"/.clone-repos.* >/dev/null 2>&1 && bad "no temporary directory left" || ok "no temporary directory left"

echo "================ 4. scopes: role and host decide =========================="
manifest "$T/repos.json" "{
  \"common\":   { \"c1\": \"$R/c1.git\" },
  \"work\":     { \"w1\": \"$R/w1.git\" },
  \"personal\": { \"p1\": \"$R/p1.git\", \"shared\": \"$R/personal-shared.git\" },
  \"laptop\":   { \"h1\": \"$R/h1.git\", \"shared\": \"$R/host-shared.git\" }
}"
out="$("$SH" "$CR" --dir "$T/empty" --manifest "$T/repos.json" --role personal --host laptop --dry-run 2>&1 | sed "s#$T#<T>#g")"
says "common applies"                       "$out" "would clone c1"
says "the role applies"                     "$out" "would clone p1"
says "the host applies"                     "$out" "would clone h1"
saysnt "the other role does not"            "$out" "w1"
says "the host wins a shared name"          "$out" "would clone shared (from <T>/remotes/host-shared.git)"
[ -e "$T/empty/c1" ] && bad "--dry-run clones nothing" || ok "--dry-run clones nothing"

echo "================ 4b. cloneEveryScope: every side's scopes on every Mac ===="
# Which scopes "every" means is the manifest's own "sides" (which scopes are
# whose), not two role names: the shape below is the two-role one.
printf '%s\n' "{ \"cloneEveryScope\": true, \"sides\": { \"work\": [\"work\"], \"personal\": [\"common\", \"personal\"] }, \"repos\": {
  \"common\":   { \"c1\": \"$R/c1.git\" },
  \"work\":     { \"w1\": \"$R/w1.git\", \"both\": \"$R/work-both.git\" },
  \"personal\": { \"p1\": \"$R/p1.git\", \"both\": \"$R/personal-both.git\" },
  \"laptop\":   { \"h1\": \"$R/h1.git\" },
  \"desktop\":  { \"h2\": \"$R/h2.git\" }
} }" >"$T/repos.json"
out="$("$SH" "$CR" --dir "$T/empty" --manifest "$T/repos.json" --role personal --host laptop --dry-run 2>&1 | sed "s#$T#<T>#g")"
says "the personal Mac takes the work scope" "$out" "would clone w1"
says "and its own"                          "$out" "would clone p1"
says "its own role wins a shared name"      "$out" "would clone both (from <T>/remotes/personal-both.git)"
saysnt "another Mac's host scope does not"  "$out" "h2"
out="$("$SH" "$CR" --dir "$T/empty" --manifest "$T/repos.json" --role work --host desktop --dry-run 2>&1 | sed "s#$T#<T>#g")"
says "the work Mac takes the personal scope" "$out" "would clone p1"
says "with its own role winning"            "$out" "would clone both (from <T>/remotes/work-both.git)"
says "and its host"                         "$out" "would clone h2"
saysnt "not the other host's"               "$out" "h1"

echo "================ 4c. the scopes are the manifest's sides, whatever the labels ===="
# dry <role> <host>: what a Mac of that role and host would clone.
dry() { "$SH" "$CR" --dir "$T/empty" --manifest "$T/repos.json" --role "$1" --host "$2" --dry-run 2>&1 | sed "s#$T#<T>#g"; }
# sides_manifest <true|false> <sides json>: three sides, the third's scope not
# named after its label; `both` is in two sides' scopes, `cw` in the shared
# scope and in one side's.
sides_manifest() {
  printf '%s\n' "{ \"cloneEveryScope\": $1, \"sides\": $2, \"repos\": {
  \"common\":   { \"c1\": \"$R/c1.git\", \"cw\": \"$R/common-cw.git\" },
  \"work\":     { \"w1\": \"$R/w1.git\", \"both\": \"$R/work-both.git\", \"cw\": \"$R/work-cw.git\" },
  \"personal\": { \"p1\": \"$R/p1.git\" },
  \"rigs\":     { \"r1\": \"$R/r1.git\", \"both\": \"$R/rigs-both.git\" },
  \"lab\":      { \"l1\": \"$R/l1.git\" },
  \"bench\":    { \"h1\": \"$R/h1.git\" },
  \"desktop\":  { \"h2\": \"$R/h2.git\" }
} }" >"$T/repos.json"
}
THREE='{ "work": ["work"], "personal": ["common", "personal"], "lab": ["rigs"] }'
sides_manifest true "$THREE"
out="$(dry lab bench)"
says "a lab Mac takes its side's scope, though it is not named after the label" "$out" "would clone r1"
says "... and the scope that is named after it"   "$out" "would clone l1"
says "... and every other side's"                 "$out" "would clone w1"
says "... the second other side's too"            "$out" "would clone p1"
says "... and the shared scope and its host's"    "$out" "would clone c1"
says "... its host's"                             "$out" "would clone h1"
says "its own side wins a name another side has"  "$out" "would clone both (from <T>/remotes/rigs-both.git)"
# ... whichever of the two the manifest lists first: with the sides in the
# other order the same two Macs must answer the same (a fold that only went by
# the manifest's order would pass one of the two and fail the other).
sides_manifest true '{ "lab": ["rigs"], "work": ["work"], "personal": ["common", "personal"] }'
says "... and with its side listed first, still"  "$(dry lab bench)" "would clone both (from <T>/remotes/rigs-both.git)"
says "... as a work Mac's does, listed second"    "$(dry work desktop)" "would clone both (from <T>/remotes/work-both.git)"
sides_manifest true "$THREE"
saysnt "another Mac's host scope is not a side's" "$out" "h2"
# The shared scope is some side's too (the personal side lists it), but among
# the other sides' scopes it stays first: a side's own scope beats it for a
# name both have, as it did when the fold was common, work, personal.
says "another side's scope beats the shared scope for a name both have" "$out" "would clone cw (from <T>/remotes/work-cw.git)"
out="$(dry work desktop)"
says "a work Mac takes the lab side's scope"      "$out" "would clone r1"
says "... with its own side winning the name"     "$out" "would clone both (from <T>/remotes/work-both.git)"
saysnt "... but not the scope named after another label, which no side names" "$out" "l1"
says "its own side wins a name the shared scope has" "$out" "would clone cw (from <T>/remotes/work-cw.git)"
out="$(dry personal laptop)"
says "a Mac whose side holds the shared scope keeps the shared scope's copy of that name" "$out" "would clone cw (from <T>/remotes/common-cw.git)"
out="$(dry "" bench)"
says "a Mac with no role still takes every side's scopes" "$out" "would clone r1"
says "... with a side's scope beating the shared scope for a name both have" "$out" "would clone cw (from <T>/remotes/work-cw.git)"
saysnt "... and no scope named after a label"     "$out" "l1"
sides_manifest false "$THREE"
out="$(dry lab bench)"
says "without the setting a lab Mac still takes its own side's scope" "$out" "would clone r1"
says "... and the scope named after it"           "$out" "would clone l1"
says "... and the shared scope"                   "$out" "would clone c1"
saysnt "... not another side's"                   "$out" "w1"
saysnt "... nor the second other side's"          "$out" "p1"
sides_manifest true '{ "work": ["work", "gone"], "lab": ["rigs"] }'
out="$(dry lab bench)"; rc=$?
is   "a side naming a scope the manifest lacks does not stop the run" "$rc" "0"
says "... and the scopes that exist are taken"    "$out" "would clone w1"
# No sides at all: the setting has no scope to add, and the run says so.
printf '%s\n' "{ \"cloneEveryScope\": true, \"repos\": {
  \"common\": { \"c1\": \"$R/c1.git\" }, \"work\": { \"w1\": \"$R/w1.git\" }, \"lab\": { \"l1\": \"$R/l1.git\" }
} }" >"$T/repos.json"
out="$(dry lab bench)"
says "with no sides the Mac takes the shared scope" "$out" "would clone c1"
says "... and the scope named after its role"     "$out" "would clone l1"
saysnt "... and no other, since nothing says which scopes are sides'" "$out" "w1"
says "... and says the setting has nothing to add" "$out" "cloneEveryScope is set but the manifest names no sides"
sides_manifest false "$THREE"
saysnt "(with the setting off nothing is said about it)" "$(dry lab bench)" "cloneEveryScope is set"
sides_manifest true '"work"'
out="$(dry lab bench)"; rc=$?
is   "sides that is not an object: exit 1"        "$rc" "1"
says "... as a manifest that is not valid"        "$out" "is not a valid manifest"
sides_manifest true '{ "work": "work" }'
out="$(dry lab bench)"; rc=$?
is   "a side that is not a list: exit 1"          "$rc" "1"
says "... as a manifest that is not valid too"    "$out" "is not a valid manifest"
sides_manifest true '{ "work": ["work", 7] }'
out="$(dry lab bench)"; rc=$?
is   "a scope that is not a string: exit 1"       "$rc" "1"
# (the script prints the first 120 characters of jq's message, path included)
says "... named as such"                          "$out" "is not a valid manifest: jq: error"
says "... by what is wrong"                       "$out" "a scope in \"sides\""
sides_manifest true 'false'
out="$(dry lab bench)"; rc=$?
is   "sides that is false is not \"no sides\": exit 1" "$rc" "1"
says "... as a manifest that is not valid"        "$out" "is not a valid manifest"
sides_manifest false 'null'
out="$(dry lab bench)"; rc=$?
is   "sides that is null is no sides: the run goes on" "$rc" "0"
says "... with the Mac's own scopes"              "$out" "would clone l1"

echo "================ 5. --dry-run reports a fetched-but-behind repo ========"
remote dry; local_clone dry; upstream_commit dry "two"; git -C "$G/dry" fetch -q origin
before="$(head_of "$G/dry")"
manifest "$T/repos.json" "{ \"common\": { \"dry\": \"$R/dry.git\" } }"
out="$(run --dry-run)"
says "it says what it would do"             "$out" "repos: would update dry: main, 1 commit(s) behind origin/main"
is   "and does not do it"                   "$(head_of "$G/dry")" "$before"

echo "================ 6. the manifest is checked at the boundary ============="
manifest "$T/repos.json" "{ \"common\": { \"../escape\": \"$R/current.git\", \"opt\": \"--upload-pack=touch\", \"q\": \"$R/a'b.git\" } }"
out="$(run)"; rc=$?
says "a path-like name is refused"          "$out" "ignored the manifest name '../escape'"
says "an option-like URL is refused"        "$out" "ignored opt: '--upload-pack=touch' is not a clone URL"
says "a quoted URL is refused"              "$out" "ignored q: a blank or a quote in its URL"
[ -e "$T/escape" ] && bad "nothing written outside --dir" || ok "nothing written outside --dir"
printf 'not json\n' >"$T/repos.json"
out="$(run)"; rc=$?
is   "a broken manifest exits 1"            "$rc" "1"
says "and says so"                          "$out" "is not a valid manifest"

echo "================ 7. --audit lists what the manifest does not declare ===="
A="$T/audit"; mkdir -p "$A"
git clone -q "$R/current.git" "$A/declared"
git clone -q "$R/behind.git"  "$A/undeclared"
git clone -q "$R/current.git" "$A/thing-wt"                          # a *-wt clone of a declared repository
git clone -q "$R/behind.git"  "$A/orphan-wt"                         # a *-wt full clone of an undeclared one
git -C "$A/undeclared" worktree add -q "$A/undeclared-4412" -b t 2>/dev/null   # a git worktree
mkdir -p "$A/plain"                                                  # not a checkout
git init -q "$A/noorigin"                                            # no origin
git clone -q "$R/behind.git"  "$A/system-config"                     # self-sync's, not the manifest's
manifest "$T/repos.json" "{ \"personal\": { \"declared\": \"$R/current.git\" } }"
out="$("$SH" "$CR" --audit --dir "$A" --manifest "$T/repos.json" 2>&1 | sed "s#$T#<T>#g")"
says "the undeclared repo is listed"        "$out" "repos: undeclared undeclared	<T>/remotes/behind.git"
saysnt "a declared one (any scope) is not"  "$out" "undeclared declared"
saysnt "a *-wt clone of a declared repo is not" "$out" "thing-wt"
says "a *-wt full clone of an undeclared repo is" "$out" "repos: undeclared orphan-wt	<T>/remotes/behind.git (a *-wt full clone"
saysnt "a git worktree is not"              "$out" "undeclared-4412"
saysnt "a non-checkout is not"              "$out" "plain"
saysnt "a repo with no origin is not"       "$out" "noorigin"
saysnt "system-config is not"               "$out" "system-config"
says "with a count"                         "$out" "repos: 2 undeclared checkout(s)"

echo "================ 8. only the upstream branch is fetched, no tags ========"
remote narrow; local_clone narrow
git -C "$T/seed/narrow" checkout -q -b side; printf 's\n' >"$T/seed/narrow/side.txt"
git -C "$T/seed/narrow" add side.txt; git -C "$T/seed/narrow" commit -q -m side
git -C "$T/seed/narrow" push -q origin side; git -C "$T/seed/narrow" tag v9; git -C "$T/seed/narrow" push -q origin v9
git -C "$T/seed/narrow" checkout -q main; upstream_commit narrow "two"
manifest "$T/repos.json" "{ \"common\": { \"narrow\": \"$R/narrow.git\" } }"
out="$(run)"
says "main is fast-forwarded"               "$out" "repos: updated narrow: main"
git -C "$G/narrow" rev-parse -q --verify refs/remotes/origin/side >/dev/null && bad "another branch is not fetched" || ok "another branch is not fetched"
git -C "$G/narrow" rev-parse -q --verify refs/tags/v9 >/dev/null && bad "tags are not fetched" || ok "tags are not fetched"

echo "================ 9. an upstream branch deleted on the remote ============"
remote gone; local_clone gone
git -C "$T/seed/gone" checkout -q -b feat; git -C "$T/seed/gone" push -q origin feat
git -C "$G/gone" fetch -q origin; git -C "$G/gone" checkout -q -b feat --track origin/feat
git -C "$T/seed/gone" push -q origin --delete feat
manifest "$T/repos.json" "{ \"common\": { \"gone\": \"$R/gone.git\" } }"
out="$(run)"
says "it says the upstream is gone"         "$out" "repos: skipped gone: feat: its upstream branch is gone from origin"

echo "================ 10. stale tmp packs swept, a fresh one kept ============"
pk="$G/narrow/.git/objects/pack"
printf 'x' >"$pk/tmp_pack_old"; touch -t 202001010000 "$pk/tmp_pack_old"
printf 'x' >"$pk/tmp_pack_live"
manifest "$T/repos.json" "{ \"common\": { \"narrow\": \"$R/narrow.git\" } }"
run >/dev/null
[ -e "$pk/tmp_pack_old" ] && bad "an old tmp pack is removed" || ok "an old tmp pack is removed"
[ -e "$pk/tmp_pack_live" ] && ok "a fresh one (a live fetch's) is kept" || bad "a fresh one (a live fetch's) is kept"

echo "================ 11. HTTPS behind a captive portal: one probe, a skip ===="
printf '#!/bin/sh\necho "curl: (60) SSL certificate problem: unable to get local issuer certificate" >&2\nexit 60\n' >"$T/bin/curl"
chmod +x "$T/bin/curl"
manifest "$T/repos.json" "{ \"common\": { \"viahttps\": \"https://github.com/example/viahttps.git\" } }"
out="$(run)"; rc=$?
is   "exit 0"                               "$rc" "0"
says "one warning"                          "$out" "repos: WARNING: github.com unreachable over HTTPS (curl: (60)"
says "the repo is reported, not tried"      "$out" "repos: skipped viahttps: missing; not cloned (github.com unreachable over HTTPS)"
rm -f "$T/bin/curl"

echo "================ 12. a repo's own core.sshCommand is honoured ==========="
remote ownssh; local_clone ownssh
git -C "$G/ownssh" remote set-url origin "ssh://git@example.invalid/ownssh.git"
printf '#!/bin/sh\ntouch "%s/ownssh-used"\nexit 1\n' "$T" >"$T/bin/own-ssh"; chmod +x "$T/bin/own-ssh"
git -C "$G/ownssh" config core.sshCommand "$T/bin/own-ssh"
manifest "$T/repos.json" "{ \"common\": { \"ownssh\": \"ssh://git@example.invalid/ownssh.git\" } }"
run >/dev/null
[ -e "$T/ownssh-used" ] && ok "the fetch used the repo's ssh command" || bad "the fetch used the repo's ssh command"

echo "================ 13. a fast-forward runs no hooks ======================"
remote hooked; local_clone hooked; upstream_commit hooked "two"
printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$T" >"$G/hooked/.git/hooks/post-merge"; chmod +x "$G/hooked/.git/hooks/post-merge"
manifest "$T/repos.json" "{ \"common\": { \"hooked\": \"$R/hooked.git\" } }"
out="$(run)"
says "it fast-forwarded"                    "$out" "repos: updated hooked: main"
[ -e "$T/hook-ran" ] && bad "the post-merge hook did not run" || ok "the post-merge hook did not run"

echo "================ 14. one run at a time; --last; --background ============"
LOCKF="$HOME/.cache/system-config/clone-repos.lock"
LOGF="$HOME/.cache/system-config/repo-sync.log"
mkdir -p "$(dirname "$LOCKF")"
out="$("$SH" "$CR" --last 2>&1)"
says "--last before any run"                "$out" "repos: no finished sync yet"
: >"$LOGF.part"
out="$("$SH" "$CR" --last 2>&1)"
says "an interrupted run is named"          "$out" "the last sync was interrupted"
rm -f "$LOGF.part"
sleep 30 & holder=$!
ln -s "$holder" "$LOCKF"
out="$(run --background)"
says "a running sync is not doubled"        "$out" "repos: a sync is already running (pid $holder)"
out="$(CLONE_REPOS_WAIT_SECS=2 run)"; rc=$?
says "a foreground run waits for it"        "$out" "repos: waiting for the sync already running (pid $holder)"
says "  within a bound"                     "$out" "did not finish in 2 s"
is   "  and then fails"                     "$rc" "1"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null; rm -f "$LOCKF"
upstream_commit hooked "three"
t0=$(date +%s)
out="$(run --background)"
t1=$(date +%s)
says "--background returns at once"         "$out" "repos: syncing in the background"
[ $((t1 - t0)) -le 2 ] && ok "  in under 2 s" || bad "  in under 2 s (took $((t1 - t0)) s)"
i=0; while [ ! -s "$LOGF" ] && [ "$i" -lt 100 ]; do sleep 0.2; i=$((i + 1)); done
out="$("$SH" "$CR" --last 2>&1 | sed "s#$T#<T>#g")"
says "--last shows the finished run"        "$out" "repos: last sync finished"
says "  with its lines"                     "$out" "repos: updated hooked: main"
says "  and its totals"                     "$out" "repos: 1 updated, 0 cloned, 0 skipped, 0 current"
[ -e "$LOGF.part" ] && bad "  no partial log left" || ok "  no partial log left"
[ -e "$LOCKF" ] && bad "  the lock is released" || ok "  the lock is released"

echo "================ 14b. a --log run that loses the lock leaves the live log =="
# The review round 2 overlap (L-b): the loser used to truncate the live run's
# .part, then rename it as finished, without the run's FAILED line.
rm -f "$LOGF" "$LOGF.part"
sleep 30 & holder=$!
ln -s "$holder" "$LOCKF"
printf 'repos: FAILED  gone: the live run is still writing\n' >"$LOGF.part"
out="$("$SH" "$CR" --log "$LOGF" --dir "$G" --manifest "$T/repos.json" --role work --host testhost 2>&1)"; rc=$?
is   "the loser exits 0"                    "$rc" "0"
says "  and says why"                       "$out" "another sync is running (pid $holder)"
is   "the live .part is untouched"          "$(cat "$LOGF.part" 2>/dev/null)" "repos: FAILED  gone: the live run is still writing"
[ -e "$LOGF" ] && bad "  and not renamed as finished" || ok "  and not renamed as finished"
out="$("$SH" "$CR" --last 2>&1)"
says "--last still says it is running"      "$out" "a sync is running now (pid $holder)"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null; rm -f "$LOCKF" "$LOGF.part"

echo "================ 14c. the sync never takes the owner's index.lock ========="
# L-d: a behind, dirty repo gets a `git status`; with stat-stale entries that
# status would rewrite .git/index (through index.lock) unless optional locks
# are off. A rewrite shows as a new inode.
remote idx
printf 'b\n' >"$T/seed/idx/b.txt"; git -C "$T/seed/idx" add b.txt; git -C "$T/seed/idx" commit -q -m b; git -C "$T/seed/idx" push -q origin main
local_clone idx; upstream_commit idx "two"
sleep 1; printf 'edit\n' >>"$G/idx/file.txt"; touch "$G/idx/b.txt"
ino() { ls -i "$1" | awk '{print $1}'; }
before_ino="$(ino "$G/idx/.git/index")"
manifest "$T/repos.json" "{ \"common\": { \"idx\": \"$R/idx.git\" } }"
out="$(run)"
says "the dirty repo is reported"           "$out" "repos: skipped idx: main is 1 behind"
is   "its index was not rewritten"          "$(ino "$G/idx/.git/index")" "$before_ino"

echo "================ 15. a bound sends SIGTERM before SIGKILL ==============="
out="$(
  # shellcheck disable=SC1091
  . "$W/scripts/lib/proc.sh"
  # shellcheck disable=SC2034  # read by bounded_capture in scripts/lib/proc.sh
  BOUNDED_GRACE=3
  bounded_capture 1 0.2 "$T/bc.out" /bin/sh -c "trap 'touch $T/termed; exit 0' TERM; sleep 30 & wait"
  echo "rc=$?"
)"
is   "it still reports the timeout"         "$out" "rc=124"
[ -e "$T/termed" ] && ok "the command got SIGTERM and cleaned up" || bad "the command got SIGTERM and cleaned up"

echo "================ 16. L-r3a: a replace ref cannot fake a fast-forward ========"
# origin's new commit replaced by a copy whose parent is the local commit:
# read through the replacement the branch is merely behind, and the
# fast-forward dropped the local commit (PR #213 review round 3, L-r3a).
remote replaced; local_clone replaced
printf 'mine\n' >"$G/replaced/mine.txt"; git -C "$G/replaced" add mine.txt; git -C "$G/replaced" commit -q -m "local work"
upstream_commit replaced "two"
git -C "$G/replaced" fetch -q origin
o="$(git -C "$G/replaced" rev-parse refs/remotes/origin/main)"
fake="$(git -C "$G/replaced" commit-tree "$o^{tree}" -p HEAD -m "upstream: two")"
git -C "$G/replaced" replace "$o" "$fake"
is   "fixture: git alone sees it merely behind" "$(git -C "$G/replaced" rev-list --left-right --count 'HEAD...@{upstream}' | tr -s '\t ' ' ')" "0 1"
before_rep="$(head_of "$G/replaced")"
manifest "$T/repos.json" "{ \"common\": { \"replaced\": \"$R/replaced.git\" } }"
out="$(run)"
says "it is reported as diverged"           "$out" "repos: skipped replaced: main diverged from origin/main (1 ahead, 1 behind)"
is   "HEAD unchanged"                       "$(head_of "$G/replaced")" "$before_rep"
is   "the local file is still here"         "$(cat "$G/replaced/mine.txt" 2>/dev/null)" "mine"

echo "================ 17. L-r3a: a grafts file cannot fake a fast-forward ======="
# The same fake through .git/info/grafts, which GIT_NO_REPLACE_OBJECTS leaves
# alone: the upstream commit grafted onto the local one.
remote grafted; local_clone grafted
printf 'mine\n' >"$G/grafted/mine.txt"; git -C "$G/grafted" add mine.txt; git -C "$G/grafted" commit -q -m "local work"
upstream_commit grafted "two"
git -C "$G/grafted" fetch -q origin
printf '%s %s\n' "$(git -C "$G/grafted" rev-parse refs/remotes/origin/main)" "$(head_of "$G/grafted")" >"$G/grafted/.git/info/grafts"
is   "fixture: git alone sees it merely behind" "$(git -C "$G/grafted" -c advice.graftFileDeprecated=false rev-list --left-right --count 'HEAD...@{upstream}' | tr -s '\t ' ' ')" "0 1"
before_gr="$(head_of "$G/grafted")"
manifest "$T/repos.json" "{ \"common\": { \"grafted\": \"$R/grafted.git\" } }"
out="$(run)"
says "it is reported as diverged"           "$out" "repos: skipped grafted: main diverged from origin/main (1 ahead, 1 behind)"
is   "HEAD unchanged"                       "$(head_of "$G/grafted")" "$before_gr"
is   "the local file is still here"         "$(cat "$G/grafted/mine.txt" 2>/dev/null)" "mine"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
