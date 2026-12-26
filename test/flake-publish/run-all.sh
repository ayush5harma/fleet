#!/usr/bin/env bash
# scripts/flake-publish.sh and scripts/pending-flake-bundle.sh, offline: real
# git in scratch directories, a scratch folder whose name has the spaces and
# brackets of the iCloud one, a scratch paths.env and HOME. Nothing of the
# account's own is read or written. The script under test runs on the stock
# /bin/bash (3.2), the strictest one it can meet.
#
#   bash test/flake-publish/run-all.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
command -v git >/dev/null 2>&1 || { echo "  SKIP  no git on PATH"; exit 77; }
T="$(mktemp -d)"; T="$(cd -P "$T" && pwd)"
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }
has()   { if [ -e "$2" ]; then ok "$1"; else bad "$1 (no $2)"; fi; }
hasnt() { if [ -e "$2" ] || [ -L "$2" ]; then bad "$1 ($2 exists)"; else ok "$1"; fi; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=owner@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=owner@example.com
g() { git -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }

H="$T/home"; DOCS="$T/icloud/Documents/[90] System/Flake"
mkdir -p "$H" "$DOCS" "$T/tmp"
B="$DOCS/my-macs.bundle"; SNAP="$DOCS/my-macs"
A="$H/my-macs"
mkdir -p "$A/hosts/testhost"
printf '{ }\n' > "$A/flake.nix"
printf 'one\n' > "$A/registry.nix"
printf 'lock-0\n' > "$A/flake.lock"
printf 'x\n' > "$A/hosts/testhost/home.nix"
g -C "$A" init -q && g -C "$A" add -A && g -C "$A" commit -qm one

PE="$T/paths.env"
penv() {   # penv <repo> <bundle>: the paths.env the next run reads
  printf "SC_HOST='testhost'\nSC_SYSTEM_REPO='%s'\nSC_FLAKE_BUNDLE='%s'\n" "$1" "$2" > "$PE"
}
penv "$A" "$B"

OUT=""; RC=0
run() {   # run [flake-publish args...]: sets OUT and RC
  OUT="$(env -u SC_SYSTEM_REPO -u SC_FLAKE_BUNDLE HOME="$H" TMPDIR="$T/tmp" SC_PATHS_ENV="$PE" \
    FLAKE_PUBLISH_IO_SECS="${IO:-30}" /bin/bash "$W/scripts/flake-publish.sh" "$@" 2>&1)"
  RC=$?
}
head_of() { git -C "$1" rev-parse HEAD; }
pub_head() { git bundle list-heads "$B" | awk '$2 == "HEAD" { print $1 }'; }
sum() { /usr/bin/shasum -a 256 "$1" | awk '{ print $1 }'; }
commit() {   # commit <repo> <text>: one commit changing registry.nix
  printf '%s\n' "$2" > "$1/registry.nix"; g -C "$1" commit -qam "$2"
}
leftovers() { find "$DOCS" -name '.*' -newer "$PE" 2>/dev/null | head -n 3; }
lines() { printf '%s\n' "$1" | grep -c .; }

echo "== the feature off =="
penv "$A" ""
run
is "exit 0" "$RC" 0
says "one line saying so" "$OUT" "off"
is "exactly one line" "$(lines "$OUT")" 1
run --check
is "--check: exit 0" "$RC" 0
hasnt "nothing was published" "$B"
penv "$A" "$B"

echo "== before the first publish =="
run --check
is "--check: exit 1" "$RC" 1
says "it says nothing is published" "$OUT" "no copy of $A is published yet"
is "one line" "$(lines "$OUT")" 1
run --dry-run
is "--dry-run: exit 0" "$RC" 0
says "--dry-run says what it would do" "$OUT" "would publish"
hasnt "--dry-run writes no bundle" "$B"
hasnt "--dry-run writes no snapshot" "$SNAP"

echo "== the first publish =="
printf 'scratch\n' > "$A/untracked.txt"
run
is "exit 0" "$RC" 0
says "it says it published" "$OUT" "published"
has "the bundle is there" "$B"
is "its HEAD is the checkout's" "$(pub_head)" "$(head_of "$A")"
says "it carries the branch" "$(git bundle list-heads "$B")" "refs/heads/main"
has "the snapshot holds the tracked files" "$SNAP/registry.nix"
has "and the host folder" "$SNAP/hosts/testhost/home.nix"
hasnt "not an untracked one" "$SNAP/untracked.txt"
hasnt "and no repository" "$SNAP/.git"
note="$(cat "$SNAP/SNAPSHOT-README.txt")"
says "the note says what it is" "$note" "snapshot written by a switch"
says "from which commit" "$note" "commit: $(head_of "$A")"
says "which Mac" "$note" "on testhost"
says "that edits are overwritten" "$note" "overwritten"
says "and where the working copy is" "$note" "working copy is $A"
is "no temporary file left beside it" "$(leftovers)" ""
run --check
is "--check: current is exit 0" "$RC" 0
is "--check: and silent" "$OUT" ""

echo "== already current =="
before="$(/usr/bin/stat -f '%i %m' "$B" "$SNAP/SNAPSHOT-README.txt")"
sleep 1
run
is "exit 0" "$RC" 0
says "it says so" "$OUT" "already current"
is "neither file was rewritten" "$(/usr/bin/stat -f '%i %m' "$B" "$SNAP/SNAPSHOT-README.txt")" "$before"
run --dry-run
says "--dry-run says the same" "$OUT" "already current"

echo "== a lost snapshot comes back, the bundle untouched =="
rm -rf "$SNAP"
run
is "exit 0" "$RC" 0
has "the snapshot is rewritten" "$SNAP/registry.nix"
is "the bundle was not" "$(/usr/bin/stat -f '%i %m' "$B")" "$(printf '%s\n' "$before" | head -n 1)"

echo "== uncommitted changes are not published =="
printf 'edited\n' > "$A/registry.nix"
run --check
is "--check: exit 1" "$RC" 1
says "it names them" "$OUT" "1 uncommitted tracked file(s)"
says "and what to run" "$OUT" "-- run: git -C '$A' status"
run
is "publish: exit 0" "$RC" 0
says "it notes what is left out" "$OUT" "uncommitted changes are not in the copy"
is "the snapshot keeps the committed content" "$(cat "$SNAP/registry.nix")" "one"
g -C "$A" checkout -q -- registry.nix

echo "== a clone of the published bundle, then a later publish =="
C="$T/mac-b/my-macs"
g clone -q "$B" "$C"
is "the clone checks out main" "$(git -C "$C" symbolic-ref --short HEAD)" main
is "origin is the bundle file" "$(git -C "$C" remote get-url origin)" "$B"
commit "$A" two
run --check
is "--check: behind is exit 1" "$RC" 1
says "by how much" "$OUT" "1 commit(s) behind"
run
is "the fast-forward publishes" "$RC" 0
is "the bundle moved" "$(pub_head)" "$(head_of "$A")"
is "the snapshot moved" "$(cat "$SNAP/registry.nix")" "two"
says "and records the commit" "$(cat "$SNAP/SNAPSHOT-README.txt")" "commit: $(head_of "$A")"
g -C "$C" fetch -q origin
is "the clone fetches it from the same file" "$(git -C "$C" rev-parse origin/main)" "$(head_of "$A")"
g -C "$C" merge -q --ff-only origin/main
is "no old snapshot or temporary left" "$(find "$DOCS" -name '.*' | head -n 3)" ""

echo "== the other Mac publishes: refused, nothing touched =="
commit "$C" from-b
penv "$C" "$B"
run
is "Mac B publishes" "$RC" 0
is "its tracking ref moved without a fetch" "$(git -C "$C" rev-parse origin/main)" "$(head_of "$C")"
penv "$A" "$B"
printf 'mine\n' > "$A/mine.txt"; g -C "$A" add mine.txt; g -C "$A" commit -qm mine
old="$(sum "$B")"; snap_before="$(cat "$SNAP/SNAPSHOT-README.txt")"
run
is "exit 3" "$RC" 3
says "it says another Mac published" "$OUT" "does not have (another Mac published)"
says "and names the command that pulls" "$OUT" "git -C '$A' pull --rebase '$B' main"
is "the old bundle is untouched" "$(sum "$B")" "$old"
is "and the snapshot" "$(cat "$SNAP/SNAPSHOT-README.txt")" "$snap_before"
run --check
is "--check: exit 3" "$RC" 3
is "one line" "$(lines "$OUT")" 1
run --dry-run
is "--dry-run: exit 3" "$RC" 3
g -C "$A" fetch -q "$B" main
run
is "fetched but not merged is still refused" "$RC" 3
pull="${OUT#*-- run: }"
( cd "$T" && eval "g ${pull#git }" ) >/dev/null 2>&1
is "the named command works" "$?" 0
run
is "and the publish then goes through" "$RC" 0
is "with both Macs' commits" "$(pub_head)" "$(head_of "$A")"

echo "== a relock folded into the next does not refuse for ever =="
printf 'lock-1\n' > "$A/flake.lock"; g -C "$A" commit -qm "chore(flake): relock 2026-01-01" -- flake.lock
run
is "the relock is published" "$RC" 0
g -C "$A" reset -q --soft HEAD~1; g -C "$A" reset -q -- flake.lock
printf 'lock-2\n' > "$A/flake.lock"; g -C "$A" commit -qm "chore(flake): relock 2026-01-02" -- flake.lock
run
is "the folded relock replaces it" "$RC" 0
is "the bundle holds it" "$(pub_head)" "$(head_of "$A")"

echo "== a relock another Mac published is not replaced =="
g -C "$C" fetch -q origin; g -C "$C" reset -q --hard origin/main
printf 'lock-b\n' > "$C/flake.lock"; g -C "$C" commit -qm "chore(flake): relock 2026-01-03" -- flake.lock
penv "$C" "$B"; run; is "Mac B publishes its relock" "$RC" 0; penv "$A" "$B"
run
is "refused" "$RC" 3
g -C "$A" pull -q --rebase "$B" main

echo "== a rewritten commit of one's own is refused, --force replaces it =="
commit "$A" three; run; is "published" "$RC" 0
g -C "$A" commit -q --amend -m "three, reworded"
old="$(sum "$B")"
run
is "an amended commit is not silently dropped" "$RC" 3
says "it says whose commits they are" "$OUT" "an amend or a rebase here"
saysnt "and blames no other Mac" "$OUT" "another Mac"
is "the bundle is untouched" "$(sum "$B")" "$old"
run --force
is "--force replaces it" "$RC" 0
says "and says so" "$OUT" "replaced commits"
is "the bundle is the checkout" "$(pub_head)" "$(head_of "$A")"

echo "== an experiment on another branch is not published over the copy =="
old="$(sum "$B")"
g -C "$A" checkout -q -b try && commit "$A" experiment
run
is "exit 0" "$RC" 0
says "it says why not" "$OUT" "is on branch try, and the published copy is of main"
is "the bundle is untouched" "$(sum "$B")" "$old"
run --check
is "--check has nothing to ask for" "$RC/$OUT" "0/"
g -C "$A" checkout -q main
run
is "back on main it is current" "$RC" 0
says "... and says so" "$OUT" "already current"
g -C "$A" branch -q -D try

echo "== a published file that is no bundle =="
printf 'not a bundle\n' > "$B"
run
is "exit 4" "$RC" 4
says "it says so" "$OUT" "not a git bundle"
is "it is left" "$(cat "$B")" "not a bundle"
run --check
is "--check: non-zero" "$RC" 4
run --force
is "--force replaces it" "$RC" 0

echo "== a folder that is not a snapshot is left alone =="
rm -rf "$SNAP"; mkdir -p "$SNAP"; printf 'keep\n' > "$SNAP/mine.txt"
commit "$A" four
run
is "exit 4" "$RC" 4
says "it says why" "$OUT" "not a snapshot this wrote"
is "the folder is untouched" "$(cat "$SNAP/mine.txt")" keep
is "the bundle was still published" "$(pub_head)" "$(head_of "$A")"
rm -rf "$SNAP"; mkdir "$SNAP"
run
is "an empty folder is taken" "$RC" 0
has "and filled" "$SNAP/SNAPSHOT-README.txt"

echo "== an unwritable destination =="
commit "$A" five
old="$(sum "$B")"
chmod a-w "$DOCS"
run
chmod u+w "$DOCS"
is "exit 4" "$RC" 4
says "it says it could not write" "$OUT" "could not write"
is "the old bundle is untouched" "$(sum "$B")" "$old"
is "no temporary file left" "$(find "$DOCS" -name '.*' | head -n 3)" ""

echo "== a missing destination =="
penv "$A" "$T/nowhere/at/all/my-macs.bundle"
run
is "exit 4" "$RC" 4
says "it says the folder is not there" "$OUT" "does not exist"
hasnt "nothing was invented" "$T/nowhere"
run --dry-run
is "--dry-run agrees" "$RC" 4
penv "$A" "$T/icloud/Documents/Fresh/my-macs.bundle"
run
is "one missing level is made" "$RC" 0
has "with the bundle in it" "$T/icloud/Documents/Fresh/my-macs.bundle"
# Where paths.env puts it on a Mac that keeps no secrets: [90] System is not
# there yet either.
penv "$A" "$T/icloud/Documents/Dry System/Flake/my-macs.bundle"
run --dry-run
is "--dry-run of two missing levels: exit 0" "$RC" 0
hasnt "and makes neither" "$T/icloud/Documents/Dry System"
penv "$A" "$T/icloud/Documents/New System/Flake/my-macs.bundle"
run
is "two missing levels are made" "$RC" 0
has "with the bundle in it" "$T/icloud/Documents/New System/Flake/my-macs.bundle"
has "and its snapshot" "$T/icloud/Documents/New System/Flake/my-macs/flake.nix"
penv "$A" "$T/icloud/Absent/New System/Flake/my-macs.bundle"
run
is "three is iCloud not being there: exit 4" "$RC" 4
hasnt "and nothing was invented" "$T/icloud/Absent"
penv "$A" "$B"

echo "== a destination that never answers is given up on =="
mkdir -p "$T/stuck"; mkfifo "$T/stuck/my-macs.bundle"
penv "$A" "$T/stuck/my-macs.bundle"
t0=$(date +%s)
IO=2 run
t1=$(date +%s)
is "exit 4" "$RC" 4
says "it says it could not read it" "$OUT" "could not read"
if [ $((t1 - t0)) -lt 20 ]; then ok "and within the bound"; else bad "took $((t1 - t0)) s"; fi
[ -p "$T/stuck/my-macs.bundle" ] && ok "the destination is left as it was" || bad "the destination was replaced"
penv "$A" "$B"

echo "== what cannot be published =="
g -C "$A" checkout -q --detach
run
is "a detached HEAD: exit 4" "$RC" 4
says "it says so" "$OUT" "detached"
g -C "$A" checkout -q main
run --repo "$T/tmp"
is "not a checkout: exit 4" "$RC" 4
g clone -q --depth 1 "file://$A" "$T/shallow"
run --repo "$T/shallow" --to "$DOCS/shallow.bundle"
is "a shallow checkout: exit 4" "$RC" 4
hasnt "and nothing written" "$DOCS/shallow.bundle"
run --to "$DOCS/my-macs.tar"
is "a name that is no bundle: exit 64" "$RC" 64
run --nope
is "an unknown flag: exit 64" "$RC" 64
run --to
is "a flag without its value: exit 64" "$RC" 64

echo "== --repo and --to win over paths.env =="
run --repo "$C" --to "$DOCS/other.bundle"
is "exit 0" "$RC" 0
is "the named checkout into the named file" "$(git bundle list-heads "$DOCS/other.bundle" | awk '$2 == "HEAD" { print $1 }')" "$(head_of "$C")"

echo "== the pending item =="
run; is "published first" "$RC" 0
# As home-manager lays it out: a link in pending.d to the script in the tree.
mkdir -p "$H/.config/system-config/pending.d"
ln -s "$W/scripts/pending-flake-bundle.sh" "$H/.config/system-config/pending.d/flake-bundle"
pend() {
  OUT="$(env -u SC_SYSTEM_REPO -u SC_FLAKE_BUNDLE HOME="$H" TMPDIR="$T/tmp" SC_PATHS_ENV="$PE" \
    "$H/.config/system-config/pending.d/flake-bundle" 2>/dev/null)"
  RC=$?
}
pend
is "current: exit 0" "$RC" 0
is "current: silent" "$OUT" ""
commit "$A" six
pend
is "behind: exit 0" "$RC" 0
is "behind: one line" "$(lines "$OUT")" 1
IFS="$(printf '\t')" read -r title cmd <<<"$OUT"
says "a title" "$title" "Published flake copy: the published copy is 1 commit(s) behind"
says "a tab, then the command" "$cmd" "flake-publish"
saysnt "the separator is not shown" "$OUT" "-- run:"
mkdir -p "$H/.cache/system-config"
ln -s "$$" "$H/.cache/system-config/nix-maintenance.lock"
pend
is "while a switch holds the lock: silent" "$OUT" ""
rm -f "$H/.cache/system-config/nix-maintenance.lock"
ln -s 999999 "$H/.cache/system-config/nix-maintenance.lock"
pend
says "a dead switch's lock hides nothing" "$OUT" "behind"
rm -f "$H/.cache/system-config/nix-maintenance.lock"
penv "$A" ""
pend
is "the feature off: silent" "$OUT$RC" 0
penv "$A" "$B"

# pending-setup's own "extra checks" block, lifted, over that folder: the item
# it lists is the contract, not this suite's reading of it.
{
  echo 'item() { printf "ITEM %s | %s\n" "$1" "$2"; }'
  echo "_ACT_TAB=\"\$(printf '\\t')\""
  echo ". '$W/scripts/lib/proc.sh'"
  awk '/^_px_dir=/ { p = 1 } p { print } p && /^unset _px_dir/ { exit }' "$W/scripts/pending-setup.sh"
} > "$T/extra.sh"
OUT="$(env -u SC_SYSTEM_REPO -u SC_FLAKE_BUNDLE HOME="$H" TMPDIR="$T/tmp" SC_PATHS_ENV="$PE" /bin/bash "$T/extra.sh" 2>&1)"
says "pending lists it" "$OUT" "ITEM Published flake copy: the published copy is 1 commit(s) behind"

echo "== files iCloud evicted are asked for before they are read =="
# stat calls a listed file dataless until brctl was asked for it, as iCloud
# does. A read of such a file fails at once in a shell that may not fetch.
EV="$T/evicted"; ASKED="$T/asked"; : > "$ASKED"
cat > "$T/stat" <<EOF
#!/bin/sh
for a; do last="\$a"; done
if [ "\$1 \$2" = "-f %Sf" ] && grep -qxF "\$last" "$EV" 2>/dev/null; then echo "compressed,dataless"; exit 0; fi
exec /usr/bin/stat "\$@"
EOF
cat > "$T/brctl" <<EOF
#!/bin/sh
echo "\$2" >> "$ASKED"
grep -vxF "\$2" "$EV" > "$EV.new"; mv "$EV.new" "$EV"
EOF
chmod +x "$T/stat" "$T/brctl"
penv "$A" "$B"
run --force
commit "$A" evicted
printf '%s\n%s\n' "$B" "$SNAP/SNAPSHOT-README.txt" > "$EV"
FLAKE_PUBLISH_STAT="$T/stat" FLAKE_PUBLISH_BRCTL="$T/brctl" run
is "a publish over evicted files: exit 0" "$RC" 0
says "the bundle was asked for" "$(cat "$ASKED")" "$B"
says "and the snapshot's marker" "$(cat "$ASKED")" "$SNAP/SNAPSHOT-README.txt"
is "the copy holds the new commit" "$(pub_head)" "$(head_of "$A")"
says "and so does the snapshot" "$(cat "$SNAP/SNAPSHOT-README.txt")" "commit: $(head_of "$A")"
: > "$ASKED"
FLAKE_PUBLISH_STAT="$T/stat" FLAKE_PUBLISH_BRCTL="$T/brctl" run --check
is "files that are local are not asked for" "$(cat "$ASKED")" ""

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
