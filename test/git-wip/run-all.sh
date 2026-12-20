#!/usr/bin/env bash
# git-wip-backup against a scratch ~/Github and a scratch Drive folder (issue
# #210): the dry run, the first snapshot and what it holds, restoring from it,
# the read-only contract (every git call recorded and checked against the
# allowlist), idempotence, a one-file change, retention, an unmounted Drive,
# the launchd TCC wall, a live lock, the weekly mode, deep, nested and
# root-level work, colliding names, a changed tracked credential, retention
# per kind, one side per Drive (the owner routing, on a work host and on the
# personal one), the secret deny list and rebuilt folders in the root.
# Nothing here needs root, a Google account or the network: every path comes
# from the script's own overrides (GIT_WIP_ROOT, GIT_WIP_DIR,
# GIT_WIP_STATE_DIR, GIT_WIP_DATE, GIT_WIP_GIT, SC_PATHS_ENV, HOME), and the
# role, owner table and declarations from a scratch paths.env.
#
# The script is run with /bin/bash on purpose: launchd runs it through
# `#!/usr/bin/env bash` with a minimal PATH, which is macOS bash 3.2, so a
# bash 4 feature must fail here rather than in the weekly agent.
#
#   test/git-wip/run-all.sh
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GWB="$W/scripts/git-wip-backup.sh"
T="$(cd "$(mktemp -d)" && pwd -P)"
LOCKPID=""
# The TCC case leaves the destination unlistable if it fails midway.
trap '[ -n "$LOCKPID" ] && kill "$LOCKPID" 2>/dev/null; chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()  { if [ -e "$1" ]; then ok "$2"; else bad "$2 -- missing $1"; fi; }
hasnt(){ if [ -e "$1" ]; then bad "$2 -- $1 exists"; else ok "$2"; fi; }
contains() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
lacks()    { case "$2" in *"$3"*) bad "$1 ('$3' found)" ;; *) ok "$1" ;; esac; }
TAB="$(printf '\t')"

REAL_GIT="$(command -v git)" || { echo "git not found"; exit 1; }
G() { "$REAL_GIT" "$@"; }   # the suite's own git, never the recording wrapper

export HOME="$T/home"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
export GIT_WIP_ROOT="$T/Github" GIT_WIP_STATE_DIR="$T/state"
# Brackets and spaces, as in the real "[04] Backups/[01] Git WIP": a glob or
# regex built from the path breaks here first.
export GIT_WIP_DIR="$T/drive/[04] Backups/[01] Git WIP"
# A work host whose work owner is "acme" and personal owner "me"; the plain
# folder "loose" and the root's own files are declared work (they have no
# owner to read).
cat > "$T/paths.env" <<'EOF'
SC_ROLE='work'
SC_GIT_OWNERS='personal:me|work:acme'
SC_GIT_WIP_SIDES='work:loose|work:.'
EOF
export SC_PATHS_ENV="$T/paths.env" GIT_WIP_CAP_BYTES=200000
# The credential table a switch renders (issue #359), as a scratch file whose
# rows this Mac only knows the names of: the deny list holds them all the same.
# shellcheck disable=SC1091
. "$W/test/lib/cred-table.sh"
cred_table_fixture "$T/cred-table" 0
export SC_CRED_TABLE="$T/cred-table"
unset GIT_WIP_KEEP SC_GIT_WIP_DIR SC_MY_DRIVE GIT_DIR GIT_WORK_TREE GIT_WIP_HELD
DAY="$(date +%Y%m%d)"
export GIT_WIP_DATE="$DAY"   # pinned, so a run straddling midnight cannot split a day
ROOT="$GIT_WIP_ROOT" DEST="$GIT_WIP_DIR" STATE="$GIT_WIP_STATE_DIR"
mkdir -p "$ROOT" "$HOME" "$T/bin"

# Every git call the script makes is recorded, one line per call, arguments
# separated by \037, then the real git runs.
cat > "$T/bin/git" <<'EOF'
#!/bin/bash
line=""
for a in "$@"; do line="$line$a"$'\037'; done
printf '%s\n' "$line" >> "$GWT_LOG"
exec "$GWT_REAL" "$@"
EOF
chmod +x "$T/bin/git"
export GWT_REAL="$REAL_GIT" GWT_LOG="$T/git-argv.log"
: > "$GWT_LOG"

run() {   # run [args...]: OUT holds stdout+stderr, RC the exit status
  OUT="$(GIT_WIP_GIT="$T/bin/git" /bin/bash "$GWB" "$@" 2>&1)"; RC=$?
}

# ── Fixtures ─────────────────────────────────────────────────────────────────
A="$ROOT/app" WT="$ROOT/.wt/app-wt"
G init -q --bare -b main "$T/remote.git"
G clone -q "$T/remote.git" "$A" 2>/dev/null
printf 'one\n' > "$A/a.txt"; printf 'two\n' > "$A/b.txt"; printf 'three\n' > "$A/c.txt"
head -c 4096 /dev/urandom > "$A/bin.dat"
G -C "$A" add -A && G -C "$A" commit -qm init && G -C "$A" push -q origin main 2>/dev/null
G -C "$A" checkout -qb pushed
printf 'p\n' > "$A/p.txt"; G -C "$A" add p.txt; G -C "$A" commit -qm pushed
G -C "$A" push -q origin pushed 2>/dev/null
G -C "$A" checkout -q main
G -C "$A" checkout -qb feature
printf 'f1\n' > "$A/f.txt"; G -C "$A" add f.txt; G -C "$A" commit -qm f1
printf 'f2\n' >> "$A/f.txt"; G -C "$A" commit -qam f2
G -C "$A" checkout -q main
FEATURE="$(G -C "$A" rev-parse feature)"
# Two stashes, made before the final dirty state.
printf 's1\n' >> "$A/a.txt"; G -C "$A" stash push -qm 'first stash'
printf 's2\n' >> "$A/c.txt"; G -C "$A" stash push -qm 'second stash'
STASH0="$(G -C "$A" rev-parse 'stash@{0}')"; STASH1="$(G -C "$A" rev-parse 'stash@{1}')"
# The final dirty state: staged, unstaged, binary, untracked of every kind.
printf 'staged\n' >> "$A/a.txt"; G -C "$A" add a.txt
printf 'unstaged\n' >> "$A/b.txt"
head -c 1024 /dev/urandom >> "$A/bin.dat"
printf 'my notes\n' > "$A/notes.md"
mkdir -p "$A/node_modules" "$A/.venv" "$A/build"
printf 'x\n' > "$A/node_modules/x.js"; printf 'v\n' > "$A/.venv/lib.py"; printf 'o\n' > "$A/build/out.o"
printf 'not really a key\n' > "$A/id_rsa"
G -C "$A" worktree add -q "$WT" -b wt-branch 2>/dev/null
printf 'wt dirty\n' >> "$WT/c.txt"; printf 'wt untracked\n' > "$WT/wt-notes.md"
# GitHub URLs, so the owner routing sees a work repo (the case differs from
# the table on purpose); the remote-tracking refs from the local remote stay.
G -C "$A" remote set-url origin git@github.com:Acme/app.git

G init -q -b main "$ROOT/solo"
printf 's\n' > "$ROOT/solo/s.txt"; G -C "$ROOT/solo" add s.txt; G -C "$ROOT/solo" commit -qm solo
SOLO="$(G -C "$ROOT/solo" rev-parse main)"
# A work remote never fetched: no remote-tracking ref, so the bundle is whole.
G -C "$ROOT/solo" remote add origin git@github.com:acme/solo.git

mkdir -p "$ROOT/loose/sub" "$ROOT/loose/node_modules"
printf 'r\n' > "$ROOT/loose/readme.txt"; printf 'd\n' > "$ROOT/loose/sub/data.csv"
printf 'n\n' > "$ROOT/loose/node_modules/dep.js"; ln -s readme.txt "$ROOT/loose/link"

G init -q -b main "$ROOT/group/inner"
printf 'i\n' > "$ROOT/group/inner/todo.txt"
G -C "$ROOT/group/inner" remote add origin https://github.com/acme/inner.git

G init -q -b main "$ROOT/big"
G -C "$ROOT/big" remote add origin git@github.com:acme/big.git
head -c 300000 /dev/urandom > "$ROOT/big/blob.bin"

# What a run must never change in the repo it reads. The index sha comes
# first and status runs without optional locks, so the check cannot itself
# refresh the index it is checking.
snap() {
  /usr/bin/shasum -a 256 < "$A/.git/index"
  G -C "$A" rev-parse HEAD
  G -C "$A" for-each-ref
  G -C "$A" stash list --format='%H %gs'
  GIT_OPTIONAL_LOCKS=0 G -C "$A" status --porcelain=v2 --branch
}
untouched_run() {   # untouched_run <label> [args...]: run, prove app untouched
  local label="$1" before after; shift
  before="$(snap)"
  run "$@"
  after="$(snap)"
  if [ "$before" = "$after" ]; then ok "$label: app's refs, stashes, status, HEAD and index untouched"
  else bad "$label: app changed under the run"; diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -5; fi
  is "$label: no refs/backup/* left in app" "$(G -C "$A" for-each-ref refs/backup/ | wc -l | tr -d ' ')" "0"
}
dest_names() { /bin/ls -1 "$DEST" 2>/dev/null | LC_ALL=C sort; }
# One line per Drive file: inode, nanosecond mtime, size, sha256, name. A
# republish gets a new inode even within the same second.
dest_state() {
  local f
  for f in "$DEST"/*; do
    [ -f "$f" ] || continue
    printf '%s %s %s\n' "$(/usr/bin/stat -f '%i %Fm %z' "$f")" "$(/usr/bin/shasum -a 256 < "$f" | cut -c1-64)" "${f##*/}"
  done
}
mrow() {   # mrow <manifest> <repo> <kind> <column>
  awk -F'\t' -v r="$2" -v k="$3" -v c="$4" '$1 == r && $2 == k { print $c }' "$1"
}
lastrun() { awk -F'\t' -v k="$2" '$1 == k { print $2 }' "$1/last-run.tsv" 2>/dev/null; }
M="$DEST/${DAY}_git-wip-manifest.tsv"

echo "================ 1. dry run ============================================="
untouched_run "1. dry run"
is       "1. exits 0"                               "$RC" "0"
hasnt    "$T/drive"                                 "1. no destination created"
hasnt    "$STATE"                                   "1. no state dir, so no fingerprints.tsv"
hasnt    "$HOME/.cache/system-config/git-wip-backup.log" "1. not even a log line"
contains "1. plans app's branches"                  "$OUT" "would write ${DAY}_app_branches.bundle -- never snapshotted: 1 branches: feature"
contains "1. plans the worktree of the linked worktree" "$OUT" "would write ${DAY}_app@app-wt_worktree.patch"
contains "1. names big as over the cap"             "$OUT" "big untracked: SKIPPED"
contains "1. says nothing was written"              "$OUT" "nothing was written"

echo "================ 2. first --apply ======================================="
untouched_run "2. first --apply" --apply
is       "2. exits 0"                               "$RC" "0"
EXPECT="$(printf '%s\n' "${DAY}_app_branches.bundle" "${DAY}_app_stashes.bundle" "${DAY}_app_worktree.patch" \
  "${DAY}_app_untracked.tar.gz" "${DAY}_app@app-wt_worktree.patch" "${DAY}_app@app-wt_untracked.tar.gz" \
  "${DAY}_solo_branches.bundle" "${DAY}_loose_dir.tar.gz" "${DAY}_group-inner_untracked.tar.gz" \
  "${DAY}_git-wip-manifest.tsv" | LC_ALL=C sort)"
is       "2. exactly the expected artefacts, and no big untracked one" "$(dest_names)" "$EXPECT"
is       "2. no hidden partial left in Drive"        "$(/bin/ls -A "$DEST" | grep -c '^\.')" "0"
contains "2. the manifest has a SKIPPED row for big" "$(mrow "$M" big untracked 6)" "SKIPPED: 0.3 MB over the 0.2 MB cap"
is       "2. oversize.tsv names big"                 "$(awk -F'\t' '{ print $2 "/" $3 }' "$STATE/oversize.tsv")" "big/untracked"
is       "2. no fingerprint for the skipped kind (it stays at risk)" "$(awk -F'\t' '$1 == "big" && $2 == "untracked"' "$STATE/fingerprints.tsv")" ""
is       "2. last-run STATUS ok"                     "$(lastrun "$STATE" STATUS)" "ok"
is       "2. last-run WRITTEN 9"                     "$(lastrun "$STATE" WRITTEN)" "9"
is       "2. last-run SKIPPED 1"                     "$(lastrun "$STATE" SKIPPED)" "1"
is       "2. state dir is 0700"                      "$(/usr/bin/stat -f %Lp "$STATE")" "700"
contains "2. prints the summary"                     "$OUT" "9 written, 1 skipped over the cap, 0 failed"
is       "2. manifest header"                        "$(head -1 "$M")" "repo${TAB}kind${TAB}file${TAB}bytes${TAB}sha256${TAB}verify${TAB}notes"
contains "2. stash notes say how to restore"         "$(mrow "$M" app stashes 7)" "2 stashes as refs/backup/git-wip/stash-N"

echo "================ 3. manifest matches Drive =============================="
n=0; mism=0
while IFS="$TAB" read -r repo _ file bytes sha verify _; do
  [ "$repo" = repo ] && continue
  case "$verify" in SKIPPED*) continue ;; esac
  n=$((n+1))
  [ "$verify" = OK ] || { mism=$((mism+1)); echo "    $file: verify $verify"; }
  [ "$(/usr/bin/shasum -a 256 < "$DEST/$file" | cut -c1-64)" = "$sha" ] || { mism=$((mism+1)); echo "    $file: sha differs"; }
  [ "$(/usr/bin/stat -f %z "$DEST/$file")" = "$bytes" ] || { mism=$((mism+1)); echo "    $file: size differs"; }
done < "$M"
is "3. nine artefact rows"                                     "$n" "9"
is "3. every sha256 and size matches the Drive file, verify OK" "$mism" "0"
is "3. the index lists the same nine"                          "$(wc -l < "$STATE/index.tsv" | tr -d ' ')" "9"

echo "================ 4. restore from the bundles ============================"
G clone -q "$T/remote.git" "$T/restore" 2>/dev/null
G -C "$T/restore" fetch -q "$DEST/${DAY}_app_branches.bundle" refs/heads/feature:refs/heads/feature 2>/dev/null
is    "4. feature restored at its original tip"   "$(G -C "$T/restore" rev-parse -q --verify feature)" "$FEATURE"
heads="$(G -C "$T/restore" bundle list-heads "$DEST/${DAY}_app_branches.bundle")"
lacks "4. the pushed branch is not in the bundle" "$heads" "refs/heads/pushed"
lacks "4. nor is main, which is on the remote"    "$heads" "refs/heads/main"
G -C "$T/restore" fetch -q "$DEST/${DAY}_app_stashes.bundle" 'refs/backup/git-wip/*:refs/backup/git-wip/*' 2>/dev/null
is    "4. stash-0 is the newest stash"            "$(G -C "$T/restore" rev-parse -q --verify refs/backup/git-wip/stash-0)" "$STASH0"
is    "4. stash-1 is the older one"               "$(G -C "$T/restore" rev-parse -q --verify refs/backup/git-wip/stash-1)" "$STASH1"
contains "4. the stash bundle is thin: the remote's commits are prerequisites, not content" \
      "$(G -C "$A" bundle verify "$DEST/${DAY}_app_stashes.bundle" 2>&1)" "requires"
G -C "$T/restore" stash store -m 'first stash' "$STASH1" && G -C "$T/restore" stash store -m 'second stash' "$STASH0"
is    "4. git stash store takes them back"        "$(G -C "$T/restore" stash list | wc -l | tr -d ' ')" "2"
G clone -q "$DEST/${DAY}_solo_branches.bundle" "$T/solo-restore" 2>/dev/null
is    "4. solo clones from its bundle alone"      "$(G -C "$T/solo-restore" rev-parse -q --verify refs/remotes/origin/main)" "$SOLO"

echo "================ 5. the patch reproduces the worktree ==================="
G clone -q "$T/remote.git" "$T/fresh" 2>/dev/null
G -C "$T/fresh" checkout -q "$(G -C "$A" rev-parse HEAD)" 2>/dev/null
is "5. the binary file really is changed"      "$(G -C "$A" diff --quiet HEAD -- bin.dat; echo $?)" "1"
G -C "$T/fresh" apply --binary "$DEST/${DAY}_app_worktree.patch"; is "5. git apply --binary succeeds" "$?" "0"
diffs=0
while IFS= read -r f; do
  cmp -s "$A/$f" "$T/fresh/$f" || { diffs=$((diffs+1)); echo "    differs: $f"; }
done < <(G -C "$A" ls-files)
is "5. every tracked file byte for byte, binary included" "$diffs" "0"

echo "================ 6. what the tars hold =================================="
tl="$(/usr/bin/tar -tzf "$DEST/${DAY}_app_untracked.tar.gz")"
is       "6. app untracked holds notes.md and nothing else" "$tl" "notes.md"
for x in node_modules .venv build id_rsa; do lacks "6. app untracked has no $x" "$tl" "$x"; done
is       "6. id_rsa is in no tar at all" "$(for f in "$DEST"/*.tar.gz; do /usr/bin/tar -tzf "$f"; done | grep -c id_rsa)" "0"
is       "6. held.tsv names it, locally"  "$(grep -c "^app${TAB}id_rsa\$" "$STATE/held.tsv")" "1"
lt="$(/usr/bin/tar -tvzf "$DEST/${DAY}_loose_dir.tar.gz")"
contains "6. loose holds readme.txt"      "$lt" "readme.txt"
contains "6. loose holds sub/data.csv"    "$lt" "sub/data.csv"
contains "6. a symlink is archived as a link" "$lt" "link -> readme.txt"
lacks    "6. loose has no node_modules"   "$lt" "node_modules"
is       "6. group-inner holds its untracked file" "$(/usr/bin/tar -tzf "$DEST/${DAY}_group-inner_untracked.tar.gz")" "todo.txt"
is       "6. the linked worktree's untracked file" "$(/usr/bin/tar -tzf "$DEST/${DAY}_app@app-wt_untracked.tar.gz")" "wt-notes.md"

echo "================ 9. a second run the same day ==========================="
before="$(dest_state)"
untouched_run "9. second --apply" --apply
is       "9. exits 0"                        "$RC" "0"
is       "9. Drive unchanged (inode, mtime, size, sha)" "$(dest_state)" "$before"
contains "9. says so in one line"            "$OUT" "nothing changed since the last snapshot"
is       "9. last-run WRITTEN 0"             "$(lastrun "$STATE" WRITTEN)" "0"

echo "================ 10. one new untracked file ============================="
before="$(dest_state)"
printf 'more\n' > "$A/todo.md"
untouched_run "10. third --apply" --apply
after="$(dest_state)"
changed="$(diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | grep '^>' | awk '{ print $NF }' | LC_ALL=C sort | tr '\n' ' ')"
is "10. only app's untracked tar and the manifest were rewritten" "$changed" "${DAY}_app_untracked.tar.gz ${DAY}_git-wip-manifest.tsv "
is "10. the manifest row carries the new sha" "$(mrow "$M" app untracked 5)" "$(/usr/bin/shasum -a 256 < "$DEST/${DAY}_app_untracked.tar.gz" | cut -c1-64)"
is "10. and the new file count"               "$(mrow "$M" app untracked 7)" "2 files; 1 credential-looking name(s) kept off Drive"
is "10. the other rows are kept"              "$(($(wc -l < "$M") - 1))" "10"

echo "================ 11. retention =========================================="
printf 'hand placed\n' > "$DEST/20250101_app_merge-state.txt"
for d in 20260101 20260102 20260103 20260104 20260105; do
  printf 'r%s\n' "$d" >> "$A/c.txt"
  GIT_WIP_DATE="$d" untouched_run "11. run $d" --apply
  [ "$RC" -eq 0 ] || bad "11. run $d exited $RC"
done
want="$(printf '%s\n' "$DAY" 20260101 20260102 20260103 20260104 20260105 | LC_ALL=C sort -r | head -4 | LC_ALL=C sort | tr '\n' ' ')"
is    "11. only the newest four days of app's worktree patch remain" \
      "$(dest_names | grep '_app_worktree\.patch$' | cut -c1-8 | tr '\n' ' ')" "$want"
hasnt "$DEST/20260101_git-wip-manifest.tsv"            "11. the 20260101 manifest is gone from Drive"
hasnt "$STATE/manifests/20260101_git-wip-manifest.tsv" "11. ... and from the local copies"
has   "$M"                                             "11. today's manifest, whose other snapshots are kept, stays"
has   "$DEST/20250101_app_merge-state.txt"             "11. a name it does not write survives"
is    "11. the index forgot the pruned days" "$(awk -F'\t' '$4 ~ /^2026010[12]_/' "$STATE/index.tsv")" ""
has   "$DEST/${DAY}_solo_branches.bundle"              "11. a target with one day keeps it"

echo "================ 12. Drive not mounted, no destination =================="
printf "SC_MY_DRIVE='%s'\nSC_GIT_WIP_DIR='%s'\n" "$T/nodrive" "$T/nodrive/x" > "$T/paths-nodrive.env"
OUT="$(env -u GIT_WIP_DIR SC_PATHS_ENV="$T/paths-nodrive.env" GIT_WIP_STATE_DIR="$T/state-nodrive" \
  GIT_WIP_GIT="$T/bin/git" /bin/bash "$GWB" --apply 2>&1)"; RC=$?
is    "12. unmounted: exit 0"               "$RC" "0"
hasnt "$T/nodrive"                          "12. unmounted: nothing created where Drive should be"
is    "12. unmounted: last-run STATUS"      "$(lastrun "$T/state-nodrive" STATUS)" "unmounted"
OUT="$(env -u GIT_WIP_DIR SC_PATHS_ENV=/nonexistent GIT_WIP_STATE_DIR="$T/state-nodest" \
  GIT_WIP_GIT="$T/bin/git" /bin/bash "$GWB" --apply 2>&1)"; RC=$?
is    "12. no destination: exit 0"          "$RC" "0"
is    "12. no destination: last-run STATUS" "$(lastrun "$T/state-nodest" STATUS)" "no-dest"

echo "================ 13. the launchd TCC wall ==============================="
# Writable and searchable but not listable: what a launchd agent meets.
chmod 0333 "$DEST"
printf 'tcc\n' >> "$A/c.txt"
GIT_WIP_DATE=20260106 untouched_run "13. walled run" --apply
chmod 0755 "$DEST"
is       "13. exits 0"                                "$RC" "0"
is       "13. the new patch was written and verified" "$(mrow "$DEST/20260106_git-wip-manifest.tsv" app worktree 6)" "OK"
hasnt    "$DEST/20260103_app_worktree.patch"          "13. the fifth-newest day was pruned from the index alone"
hasnt    "$DEST/20260103_git-wip-manifest.tsv"        "13. ... with its manifest"
has      "$DEST/20250101_app_merge-state.txt"         "13. the hand-placed file is still there"
contains "13. the log says the listing was refused"   "$(cat "$HOME/.cache/system-config/git-wip-backup.log")" "refused the listing"
is       "13. last-run STATUS ok"                     "$(lastrun "$STATE" STATUS)" "ok"

echo "================ 14. a live lock ========================================"
sleep 60 & LOCKPID=$!
ln -s "$LOCKPID" "$STATE/run.lock"
printf 'while locked\n' > "$A/locked.md"
before="$(dest_state)"
run --apply
is       "14. exits 0"                 "$RC" "0"
contains "14. says why it skipped"     "$OUT" "another run (pid $LOCKPID) is in progress -- skipping"
is       "14. Drive untouched"         "$(dest_state)" "$before"
kill "$LOCKPID" 2>/dev/null; wait "$LOCKPID" 2>/dev/null; LOCKPID=""
rm -f "$STATE/run.lock" "$A/locked.md"

echo "================ 16. --weekly ==========================================="
# A copy beside a stub erase-readiness.sh, which is where --weekly looks.
mkdir -p "$T/sx"; cp "$GWB" "$T/sx/git-wip-backup.sh"; ln -s "$W/scripts/lib" "$T/sx/lib"
cat > "$T/sx/erase-readiness.sh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" > "$ER_ARGS"
exit 3
EOF
export ER_ARGS="$T/er-args"
printf 'weekly\n' > "$A/weekly.md"
OUT="$(GIT_WIP_GIT="$T/bin/git" /bin/bash "$T/sx/git-wip-backup.sh" --weekly 2>&1)"; RC=$?
is "16. exits 0 although erase-readiness failed" "$RC" "0"
is "16. prints nothing"                         "$OUT" ""
is "16. ran erase-readiness --quiet"            "$(cat "$ER_ARGS" 2>/dev/null)" "--quiet"
is "16. and still wrote the change"             "$(mrow "$M" app untracked 6)" "OK"
# The stub cannot tell whether the REAL script accepts those arguments: until
# 2026-10-22 --weekly passed a --write that erase-readiness rejects (exit 2),
# so the weekly agent never refreshed the report pending reads.
read -r -a er_args < "$ER_ARGS"
env PATH="/usr/bin:/bin" ERASE_READINESS_STATE="$T/er-state" /bin/bash "$W/scripts/erase-readiness.sh" "${er_args[@]}" > "$T/er-real.out" 2>&1
is "16. the real erase-readiness accepts them"  "$?" "0"
has "$T/er-state/report.tsv"                    "16. and writes the report pending reads"
# The backup's own state, read by the real report: big's skip is named.
contains "16. which names big's artefact over the cap" "$(cat "$T/er-state/report.tsv" 2>/dev/null)" "big untracked (0 MB)"

echo "================ 17. usage =============================================="
run --bogus;  is "17. an unknown flag exits 2" "$RC" "2"
run --help;   is "17. --help exits 0" "$RC" "0"; contains "17. --help prints the usage" "$OUT" "git-wip-backup --apply"
OUT="$(GIT_WIP_DATE=2026-01-01 GIT_WIP_GIT="$T/bin/git" /bin/bash "$GWB" 2>&1)"; RC=$?
is "17. a malformed GIT_WIP_DATE exits 2" "$RC" "2"

echo "================ 18. deep, nested and root-level work ==================="
G init -q -b main "$ROOT/group/sub/deep"
printf 'd\n' > "$ROOT/group/sub/deep/d.txt"; G -C "$ROOT/group/sub/deep" add d.txt; G -C "$ROOT/group/sub/deep" commit -qm deep
G -C "$ROOT/group/sub/deep" remote add origin git@github.com:acme/deep.git
G init -q -b main "$ROOT/solo/inner"
printf 'n\n' > "$ROOT/solo/inner/n.txt"; G -C "$ROOT/solo/inner" add n.txt; G -C "$ROOT/solo/inner" commit -qm inner
G -C "$ROOT/solo/inner" remote add origin git@github.com:acme/solo-inner.git
printf 'root note\n' > "$ROOT/todo-root.txt"
untouched_run "18. --apply" --apply
is       "18. exits 0"                                   "$RC" "0"
has      "$DEST/${DAY}_group-sub-deep_branches.bundle"   "18. a repo three levels into a plain folder is its own target"
has      "$DEST/${DAY}_solo-inner_branches.bundle"       "18. a repo nested untracked inside a repo is its own target"
hasnt    "$DEST/${DAY}_solo_untracked.tar.gz"            "18. and is not tarred into its parent's untracked files"
is       "18. a file lying in the root is snapshotted"   "$(/usr/bin/tar -tzf "$DEST/${DAY}_Github_loose.tar.gz" 2>/dev/null)" "todo-root.txt"
lacks    "18. the deep repo is not in the folder's tar"  "$(/usr/bin/tar -tzf "$DEST/${DAY}_group_dir.tar.gz" 2>/dev/null)" "d.txt"

echo "================ 19. two worktrees with one basename ===================="
G -C "$A" worktree add -q "$ROOT/.wt/fix" -b fix-one 2>/dev/null
G -C "$A" worktree add -q "$A/.claude/worktrees/fix" -b fix-two 2>/dev/null
printf 'one\n' >> "$ROOT/.wt/fix/a.txt"; printf 'two\n' >> "$A/.claude/worktrees/fix/b.txt"
untouched_run "19. --apply" --apply
fixes="$(dest_names | grep -c "^${DAY}_app@fix+[0-9a-f]\{6\}_worktree\.patch\$")"
is       "19. each gets its own hash-suffixed patch"      "$fixes" "2"
hasnt    "$DEST/${DAY}_app@fix_worktree.patch"            "19. and neither takes the bare name"
is       "19. one fingerprint row each" "$(awk -F'\t' '$1 ~ /^app@fix\+/ && $2 == "worktree"' "$STATE/fingerprints.tsv" | wc -l | tr -d ' ')" "2"
before="$(dest_state)"
run --apply
is       "19. a second run rewrites neither"              "$(dest_state)" "$before"

echo "================ 20. a changed tracked credential stays off Drive ======="
printf 'cert v1\n' > "$ROOT/solo/cert.pem"; G -C "$ROOT/solo" add cert.pem; G -C "$ROOT/solo" commit -qm cert
printf 'cert v2\n' > "$ROOT/solo/cert.pem"; printf 's2\n' >> "$ROOT/solo/s.txt"
untouched_run "20. --apply" --apply
patch20="$(cat "$DEST/${DAY}_solo_worktree.patch" 2>/dev/null)"
contains "20. the ordinary change is in the patch"        "$patch20" "+s2"
lacks    "20. the credential's change is not"             "$patch20" "cert"
is       "20. held.tsv names it, locally"                 "$(grep -c "^solo${TAB}cert.pem\$" "$STATE/held.tsv")" "1"

echo "================ 21. retention is per target AND kind ==================="
for d in 20991201 20991202 20991203 20991204 20991205; do
  printf 'r%s\n' "$d" >> "$A/c.txt"
  GIT_WIP_DATE="$d" untouched_run "21. run $d" --apply
  [ "$RC" -eq 0 ] || bad "21. run $d exited $RC"
done
is    "21. app's patches: the newest four days" \
      "$(dest_names | grep '^[0-9]*_app_worktree\.patch$' | cut -c1-8 | tr '\n' ' ')" "20991202 20991203 20991204 20991205 "
has   "$DEST/${DAY}_app_stashes.bundle"                   "21. the stash bundle, older than all four, is kept"
has   "$DEST/${DAY}_app_branches.bundle"                  "21. so is the branches bundle"
is    "21. and the report still calls app's stashes safe" \
      "$(cd "$W" && env GIT_WIP_ROOT="$ROOT" GIT_WIP_STATE_DIR="$STATE" bash -c '. scripts/lib/paths.sh; sc_load_paths; . scripts/lib/credentials.sh; . scripts/lib/git-wip.sh; git_wip_at_risk' | awk -F'\t' '$1 == "app" && $2 == "stashes"')" ""

echo "================ 22. one side per Drive ================================="
# Its own root, Drives and state, run without the argv recorder: the main
# fixture's runs already put every target through the side test (8. checks
# those calls). The two hosts share one owner table and one set of
# declarations; only SC_ROLE differs.
R2="$T/Github-sides"; mkdir -p "$R2"
mkrepo() {   # mkrepo <dir> [<remote> <url>]...: one commit on main, never fetched
  local d="$1"; shift
  G init -q -b main "$d"; printf 'x\n' > "$d/x.txt"; G -C "$d" add x.txt; G -C "$d" commit -qm x
  while [ $# -gt 1 ]; do G -C "$d" remote add "$1" "$2"; shift 2; done
}
mkrepo "$R2/wrk"       origin https://github.com/acme/wrk.git
mkrepo "$R2/per"       origin git@github.com:me/per.git
mkrepo "$R2/fork"      origin git@github.com:me/fork.git upstream https://github.com/someone-else/fork.git
mkrepo "$R2/both"      origin git@github.com:acme/both.git mine git@github.com:me/both.git
mkrepo "$R2/noremote"
mkrepo "$R2/elsewhere" origin git@gitlab.com:acme/elsewhere.git
# plans.git's shape: a bare repository with history and no remote at all.
G init -q --bare -b main "$R2/plans.git"; G -C "$R2/noremote" push -q "$R2/plans.git" main 2>/dev/null
mkdir -p "$R2/folder" "$R2/notes" "$R2/scratch" "$R2/vendor/bundle/ruby"
printf 'f\n' > "$R2/folder/f.txt"; printf 'n\n' > "$R2/notes/n.txt"; printf 's\n' > "$R2/scratch/s.txt"
printf 'gem\n' > "$R2/vendor/bundle/ruby/gem.rb"
# A linked worktree follows its repository's side, wherever it lives.
G -C "$R2/wrk" worktree add -q "$R2/.wt/wrk-wt" -b wrk-wt 2>/dev/null; printf 'w\n' >> "$R2/.wt/wrk-wt/x.txt"
G -C "$R2/per" worktree add -q "$R2/.wt/per-wt" -b per-wt 2>/dev/null; printf 'p\n' >> "$R2/.wt/per-wt/x.txt"
# notes: an unowned folder declared work. scratch: declared none. per: a
# declaration that contradicts a known owner, which must change nothing.
SIDES='work:notes|none:scratch|work:per'
printf "SC_ROLE='work'\nSC_GIT_OWNERS='personal:me|work:acme'\nSC_GIT_WIP_SIDES='%s'\n" "$SIDES" > "$T/paths-work.env"
sed "s/^SC_ROLE=.*/SC_ROLE='personal'/" "$T/paths-work.env" > "$T/paths-personal.env"
side_run() {   # side_run <work|personal> [args...]: OUT, RC
  local role="$1"; shift
  OUT="$(env SC_PATHS_ENV="$T/paths-$role.env" GIT_WIP_ROOT="$R2" GIT_WIP_DIR="$T/drive-$role" \
    GIT_WIP_STATE_DIR="$T/state-$role" /bin/bash "$GWB" "$@" 2>&1)"; RC=$?
}
side_er() {   # side_er <work|personal>: the real erase-readiness over R2; its report in REP
  env PATH="/usr/bin:/bin" SC_PATHS_ENV="$T/paths-$1.env" GIT_WIP_ROOT="$R2" GIT_WIP_STATE_DIR="$T/state-$1" \
    ERASE_READINESS_STATE="$T/er-$1" /bin/bash "$W/scripts/erase-readiness.sh" > "$T/er-$1.out" 2>&1
  REP="$(cat "$T/er-$1/report.tsv" 2>/dev/null)"
}
row() { printf '%s\n' "$REP" | awk -F'\t' -v k="$1" '$1 == k { print $2 }'; }
side_names() { /bin/ls -1 "$T/drive-$1" 2>/dev/null | cut -c10- | LC_ALL=C sort | tr '\n' ' '; }

side_run work
contains "22. work dry run: a personal repo is skipped, by name and reason" "$OUT" "skip per ($R2/per): not backed up: a personal repo, and this is the work Mac"
contains "22. ... and its linked worktree"                "$OUT" "skip per@per-wt ($R2/.wt/per-wt): not backed up: a personal repo"
contains "22. a fork with a personal origin is personal"  "$OUT" "skip fork ($R2/fork): not backed up: a personal repo"
contains "22. a bare repo with no remote is owner unknown" "$OUT" "skip plans.git ($R2/plans.git): not backed up: owner unknown"
contains "22. remotes on both sides are owner unknown"    "$OUT" "skip both ($R2/both): not backed up: owner unknown"
contains "22. a remote off github.com is owner unknown"   "$OUT" "skip elsewhere ($R2/elsewhere): not backed up: owner unknown"
contains "22. an undeclared plain folder is owner unknown" "$OUT" "skip folder ($R2/folder): not backed up: owner unknown"
contains "22. a none declaration is skipped as such"      "$OUT" "skip scratch ($R2/scratch): not backed up: declared \"none\""
contains "22. the work repo is planned"                   "$OUT" "would write ${DAY}_wrk_branches.bundle"
contains "22. ... whole, and the plan says why"           "$OUT" "2 branches: main wrk-wt (no remote-tracking ref to compare against: the whole history)"
contains "22. the summary counts them"                    "$OUT" "10 not backed up here (3 of the other side, 6 owner unknown, 1 declared none)"
side_run work --apply
is "22. work --apply exits 0" "$RC" "0"
is "22. the work Drive holds the work repo, its worktree and the folder declared work, nothing else" \
   "$(side_names work)" "git-wip-manifest.tsv notes_dir.tar.gz wrk@wrk-wt_worktree.patch wrk_branches.bundle "
contains "22. the log names each skipped target"          "$(cat "$HOME/.cache/system-config/git-wip-backup.log")" "per: not backed up: a personal repo, and this is the work Mac ($R2/per)"
side_er work
contains "22. work report: unknown owners, with the path" "$(row git-unknown)" "not backed up: owner unknown"
for x in "$R2/plans.git (branches)" "$R2/noremote (branches)" "$R2/both (branches)" "$R2/elsewhere (branches)" "$R2/folder (dir)"; do
  contains "22. work report lists $x" "$(row git-unknown)" "$x"
done
contains "22. work report names the personal repos apart" "$(row git-foreign)" "3 personal repo(s) hold git work this work Mac never snapshots"
for x in "per (branches)" "fork (branches)" "per@per-wt (worktree)"; do contains "22. ... $x" "$(row git-foreign)" "$x"; done
is       "22. the snapshotted work side leaves no git row" "$(row git)" ""
lacks    "22. a none declaration is never reported"       "$REP" "scratch"
lacks    "22. nor is the rebuilt vendor folder"           "$REP" "vendor"
lacks    "22. nor the root, which holds no file of its own" "$REP" "(loose)"
contains "22. the screen lists every unknown path"        "$(cat "$T/er-work.out")" "not backed up: owner unknown: $R2/folder (dir)"

side_run personal --apply
is "22. personal --apply exits 0" "$RC" "0"
is "22. the personal Drive holds the personal repos and worktree, nothing of work" \
   "$(side_names personal)" "fork_branches.bundle git-wip-manifest.tsv per@per-wt_worktree.patch per_branches.bundle "
side_er personal
contains "22. personal report names the work repos apart" "$(row git-foreign)" "3 work repo(s) hold git work this personal Mac never snapshots"
for x in "wrk (branches)" "wrk@wrk-wt (worktree)" "notes (dir)"; do contains "22. ... $x" "$(row git-foreign)" "$x"; done
contains "22. personal report: the same unknown owners"   "$(row git-unknown)" "$R2/plans.git (branches)"
is       "22. no git row for the snapshotted personal side" "$(row git)" ""

echo "================ 23. the deny list =================================="
# The names the review's fixture let through and the ones the owner listed
# (2026-10-25): untracked in the work repo, inside the folder declared work,
# and as a changed tracked file in the patch. Each holds a marker line that
# must reach neither Drive nor the log.
# Round 2 (M3) added the fleet's own credential files -- the CRED_FILES rows
# of scripts/lib/credential-files.sh (.boto, .npmrc, .vault-token, anything
# under .workssh/) -- common secret names, and credentials that sit in a known
# directory under an ordinary name (.docker/config.json, .kube/config,
# .ssh/config); the key-file table's .git-credentials, *.jks and *.ovpn are
# held through it rather than retyped. ALLOW proves the directory entries do
# not reach past their directory.
DENY=".env .env.local .env.production .envrc secrets.env terraform.tfstate terraform.tfstate.backup prod.tfvars prod.tfvars.json credentials.json client_secret_123.apps.json token.json svc-service_account.json .aws/credentials .pgpass .netrc server.pem server.key cert.p12 release.keystore id_rsa id_ed25519"
DENY="$DENY .boto .vault-token vault-token .workssh/id .workssh/vault-token .npmrc secrets.yaml secrets.yml secrets.json .secrets secret.txt api.secret application_default_credentials.json gcloud/application_default_credentials.json .config/gcloud/credentials.db .docker/config.json .kube/config kubeconfig-prod .git-credentials .htpasswd release.jks vpn.ovpn service-account-prod.json a/b/secrets.yaml .ssh/config .gnupg/pubring.kbx"
ALLOW=".env.example .env.sample secrets.env.age app.py .docker/Dockerfile kube/config secretary.md"
NOTES_DENY=".env.local credentials.json .aws/credentials .boto .workssh/id a/b/secrets.yaml gcloud/application_default_credentials.json .docker/config.json"
MARK="MARKER-23-DO-NOT-COPY"
mkdir -p "$R2/wrk/vendor"
for f in $DENY; do mkdir -p "$(dirname "$R2/wrk/$f")"; printf '%s\n' "$MARK" > "$R2/wrk/$f"; done
for f in $ALLOW; do mkdir -p "$(dirname "$R2/wrk/$f")"; printf 'fine\n' > "$R2/wrk/$f"; done
printf 'gem\n' > "$R2/wrk/vendor/dep.rb"
for f in $NOTES_DENY; do mkdir -p "$(dirname "$R2/notes/$f")"; printf '%s\n' "$MARK" > "$R2/notes/$f"; done
printf 'v1\n' > "$R2/wrk/main.tfvars"; G -C "$R2/wrk" add -f main.tfvars
mkdir -p "$R2/wrk/config"; printf 'v1\n' > "$R2/wrk/config/secrets.yml"; G -C "$R2/wrk" add -f config/secrets.yml
G -C "$R2/wrk" commit -qm 'tracked tfvars and secrets.yml'
printf '%s\n' "$MARK" > "$R2/wrk/main.tfvars"; printf '%s\n' "$MARK" > "$R2/wrk/config/secrets.yml"
printf 'x2\n' >> "$R2/wrk/x.txt"
side_run work --apply
is "23. exits 0" "$RC" "0"
tl="$(/usr/bin/tar -tzf "$T/drive-work/${DAY}_wrk_untracked.tar.gz" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
# shellcheck disable=SC2086  # one name per word
is "23. the untracked tar holds exactly the allowed names (env templates, age ciphertext, source)" \
   "$tl" "$(printf '%s\n' $ALLOW | LC_ALL=C sort | tr '\n' ' ')"
# shellcheck disable=SC2086
is "23. held.tsv names every denied one, locally" \
   "$(awk -F'\t' '$1 == "wrk" { print $2 }' "$T/state-work/held.tsv" | grep -v -e '^main.tfvars$' -e '^config/secrets.yml$' | LC_ALL=C sort | tr '\n' ' ')" \
   "$(printf '%s\n' $DENY | LC_ALL=C sort | tr '\n' ' ')"
is "23. held.tsv names the changed tracked one too" "$(grep -c "^wrk${TAB}main.tfvars\$" "$T/state-work/held.tsv")" "1"
is "23. ... and the changed tracked secrets.yml"   "$(grep -c "^wrk${TAB}config/secrets.yml\$" "$T/state-work/held.tsv")" "1"
is "23. the declared folder's tar keeps only its ordinary file" \
   "$(/usr/bin/tar -tzf "$T/drive-work/${DAY}_notes_dir.tar.gz" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')" "n.txt "
# shellcheck disable=SC2086
is "23. held.tsv names the declared folder's denied ones" \
   "$(awk -F'\t' '$1 == "notes" { print $2 }' "$T/state-work/held.tsv" | LC_ALL=C sort | tr '\n' ' ')" \
   "$(printf '%s\n' $NOTES_DENY | LC_ALL=C sort | tr '\n' ' ')"
p23="$(cat "$T/drive-work/${DAY}_wrk_worktree.patch" 2>/dev/null)"
contains "23. the patch carries the ordinary change"      "$p23" "+x2"
lacks    "23. and not the changed tracked tfvars"         "$p23" "main.tfvars"
lacks    "23. nor the changed tracked secrets.yml"        "$p23" "secrets.yml"
leak=0
for f in "$T/drive-work"/*; do
  case "$f" in
    *.tar.gz) /usr/bin/tar -xzOf "$f" 2>/dev/null | grep -q "$MARK" && leak=$((leak+1)) ;;
    *) grep -q "$MARK" "$f" && leak=$((leak+1)) ;;
  esac
done
is "23. no denied file's bytes are in any Drive file" "$leak" "0"
LOGF="$HOME/.cache/system-config/git-wip-backup.log"
# shellcheck disable=SC2086
contains "23. the log counts the held files"              "$(cat "$LOGF")" "wrk untracked: held $(printf '%s\n' $DENY | wc -l | tr -d ' ') secret-looking file(s) off Drive: "
for x in .aws/credentials .workssh/id .boto .docker/config.json .kube/config a/b/secrets.yaml; do
  contains "23. ... by name: $x"                          "$(grep 'wrk untracked: held' "$LOGF" | tail -1)" "$x"
done
contains "23. the run's total is logged"                  "$(cat "$LOGF")" "secret-looking file(s) or stash(es) held off Drive (names in held.tsv)"
is       "23. no file contents in the log"                "$(grep -c "$MARK" "$LOGF")" "0"

echo "================ 24. rebuilt folders in the root ========================"
tg="$(cd "$W" && env GIT_WIP_ROOT="$R2" bash -c '. scripts/lib/credentials.sh; . scripts/lib/git-wip.sh; git_wip_targets' | cut -f1)"
lacks "24. ~/Github/vendor is no target at all"           "$tg" "vendor"
lacks "24. a vendor tree inside a repo is not tarred"     "$tl" "vendor"

echo "================ 25. remote URL forms (review round 2, M1) ==============="
# Every form a work remote can take once git and ssh have resolved
# it, alone and beside a personal remote, on both hosts. A form that was
# skipped as unreadable let the personal remote decide: the H1 class.
printf 'Host github-work\n  HostName github.com\n' > "$T/ssh_config"
export GIT_WIP_SSH_CONFIG="$T/ssh_config"
# The classifier itself, one URL at a time (acme is work, me personal).
cls() { (cd "$W" && SC_GIT_OWNERS="${CLS_OWNERS-personal:me|work:acme}" bash -c \
  '. scripts/lib/credentials.sh; . scripts/lib/git-wip.sh; _gw_url_class "$1"' _ "$1"); }
while IFS='|' read -r url want; do
  is "25. $url is $want" "$(cls "$url")" "$want"
done <<'EOF'
git@github.com:acme/x.git|work
git@GitHub.com:Acme/x|work
github.com:acme/x|work
ssh://git@github.com/acme/x|work
ssh://git@ssh.github.com:443/acme/x|work
git+ssh://git@github.com/acme/x|work
https://github.com/acme/x.git|work
https://token@github.com/acme/x|work
https://www.github.com/acme/x|work
HTTPS://GITHUB.COM/ACME/X|work
git://github.com/acme/x|work
git@github-work:acme/x|work
git@github-nowhere:acme/x|unreadable
https://github-work/acme/x|unreadable
git@github.com:me/x|personal
https://github.com/someone-else/x|other
git@gitlab.com:acme/x|unreadable
https://github.com/|unreadable
git@github.com:acme|unreadable
/tmp/somewhere.git|unreadable
file:///tmp/somewhere.git|unreadable
../sibling.git|unreadable
-oProxyCommand=x:acme/x|unreadable
EOF
# A side is a label: the table may hold any number of sides, and a word that
# already means an answer here is never read as one.
is "25. a third side's owner is that side" "$(CLS_OWNERS='personal:me|work:acme|lab7:labco' cls git@github.com:labco/x)" "lab7"
is "25. ... beside the first two, unchanged" "$(CLS_OWNERS='personal:me|work:acme|lab7:labco' cls git@github.com:acme/x)" "work"
is "25. owners are matched whatever their case in the table" "$(CLS_OWNERS='lab7:LabCo' cls git@github.com:labco/x)" "lab7"
is "25. an owner on two sides' lists is unreadable" "$(CLS_OWNERS='personal:me dup|lab7:dup' cls git@github.com:dup/x)" "unreadable"
is "25. ... on three as well" "$(CLS_OWNERS='personal:dup|work:dup|lab7:dup' cls git@github.com:dup/x)" "unreadable"
is "25. the same owner twice on one side is that side" "$(CLS_OWNERS='lab7:dup|lab7:dup x' cls git@github.com:dup/x)" "lab7"
is "25. an owner of no list is other" "$(CLS_OWNERS='lab7:labco' cls git@github.com:acme/x)" "other"
is "25. an empty table: every owner is other" "$(CLS_OWNERS='' cls git@github.com:acme/x)" "other"
is "25. an entry with no side is skipped" "$(CLS_OWNERS=':labco|lab7:labco' cls git@github.com:labco/x)" "lab7"
is "25. ... wherever it stands (the first match would otherwise win)" "$(CLS_OWNERS='lab7:labco|:labco' cls git@github.com:labco/x)" "lab7"
is "25. an entry with no colon is no side: its word is not an owner list" "$(CLS_OWNERS='labco' cls git@github.com:labco/x)" "other"
# The system bash (3.2) under a UTF-8 locale reads a range like [a-z] by
# collation, capitals included; launchd runs these scripts under it.
cls_sys() { (cd "$W" && LC_ALL=en_US.UTF-8 SC_GIT_OWNERS="$CLS_OWNERS" /bin/bash -c \
  '. scripts/lib/credentials.sh; . scripts/lib/git-wip.sh; _gw_url_class "$1"' _ "$1"); }
for w in Lab7 lAB7 wOrk; do
  is "25. under the system bash and a UTF-8 locale \"$w\" cannot name a side either" "$(CLS_OWNERS="$w:labco" cls_sys git@github.com:labco/x)" "unreadable"
done
is "25. ... and a real label still does" "$(CLS_OWNERS='lab7:labco' cls_sys git@github.com:labco/x)" "lab7"
for w in other both unreadable none unknown failed common 9lab Lab7 lab_7; do
  is "25. \"$w\" cannot name a side: its owner is unreadable, never guessed" "$(CLS_OWNERS="$w:labco" cls git@github.com:labco/x)" "unreadable"
done

echo "================ 25b. a Mac of a label of its own (roles R3c) ============"
# Until 2026-12-03 only the roles work and personal passed the gate: a Mac of
# any other label was told its role was not declared and wrote nothing.
RL="$T/Github-labels"; mkdir -p "$RL"
mkrepo "$RL/labrepo" origin git@github.com:labco/labrepo.git
mkrepo "$RL/wrk"     origin git@github.com:acme/wrk.git
mkrepo "$RL/per"     origin git@github.com:me/per.git
mkrepo "$RL/two"     origin git@github.com:acme/two.git mine git@github.com:labco/two.git
mkrepo "$RL/shared"  origin git@github.com:dup/shared.git
mkdir -p "$RL/notes"; printf 'n\n' > "$RL/notes/n.txt"
LOWN='personal:me dup|work:acme|lab7:labco dup'
printf "SC_ROLE='lab7'\nSC_GIT_OWNERS='%s'\nSC_GIT_WIP_SIDES='lab7:notes'\n" "$LOWN" > "$T/paths-lab7.env"
sed "s/^SC_ROLE=.*/SC_ROLE='work'/" "$T/paths-lab7.env" > "$T/paths-lab7-work.env"
label_run() {   # label_run <paths name> [args...]: OUT, RC
  local n="$1"; shift
  OUT="$(env SC_PATHS_ENV="$T/paths-$n.env" GIT_WIP_ROOT="$RL" GIT_WIP_DIR="$T/drive-$n" \
    GIT_WIP_STATE_DIR="$T/state-$n" /bin/bash "$GWB" "$@" 2>&1)"; RC=$?
}
label_names() { /bin/ls -1 "$T/drive-$1" 2>/dev/null | cut -c10- | LC_ALL=C sort | tr '\n' ' '; }
label_run lab7
lacks    "25b. a label of its own is a declared role"           "$OUT" "role is not declared"
contains "25b. its own side's repo is planned"                  "$OUT" "would write ${DAY}_labrepo_branches.bundle"
contains "25b. a work repo is skipped, by its side and the Mac's label" "$OUT" "skip wrk ($RL/wrk): not backed up: a work repo, and this is the lab7 Mac"
contains "25b. and a personal one"                              "$OUT" "skip per ($RL/per): not backed up: a personal repo, and this is the lab7 Mac"
contains "25b. remotes on two sides, one of them its own: owner unknown" "$OUT" "skip two ($RL/two): not backed up: owner unknown"
contains "25b. an owner on two sides' lists: owner unknown"     "$OUT" "skip shared ($RL/shared): not backed up: owner unknown"
lacks    "25b. a folder declared for its side is not skipped"   "$OUT" "skip notes"
label_run lab7 --apply
is "25b. --apply exits 0" "$RC" "0"
case "$(label_names lab7)" in *labrepo*) ok "25b. its Drive holds its own repo" ;; *) bad "25b. its Drive lacks its own repo: $(label_names lab7)" ;; esac
case "$(label_names lab7)" in *notes*) ok "25b. ... and the folder declared for its side" ;; *) bad "25b. the declared folder is not in its Drive: $(label_names lab7)" ;; esac
case "$(label_names lab7)" in *wrk*|*per*|*two*|*shared*) bad "25b. another side's repo reached its Drive: $(label_names lab7)" ;; *) ok "25b. ... and nothing of another side or of no side" ;; esac
label_run lab7-work
contains "25b. on a work Mac the third side's repo is skipped by name" "$OUT" "skip labrepo ($RL/labrepo): not backed up: a lab7 repo, and this is the work Mac"
contains "25b. ... and a folder declared for that side"         "$OUT" "skip notes ($RL/notes): not backed up: a lab7 repo"
contains "25b. ... while its own is planned"                    "$OUT" "would write ${DAY}_wrk_branches.bundle"
# A paths.env older than the owner table is told apart from a table that is
# there and empty (a tree that declares no side).
printf "SC_ROLE='lab7'\n" > "$T/paths-noown.env"
label_run noown
contains "25b. no owner table in paths.env: said so, in a dry run" "$OUT" "paths.env carries no owner table (SC_GIT_OWNERS"
label_run noown --apply
is "25b. ... --apply exits 0" "$RC" "0"
contains "25b. ... --apply says so too" "$OUT" "paths.env carries no owner table (SC_GIT_OWNERS"
lacks    "25b. ... and walks no repo to call it owner unknown" "$(cat "$HOME/.cache/system-config/git-wip-backup.log" 2>/dev/null | tail -5)" "labrepo: not backed up"
is "25b. ... writes nothing" "$(label_names noown)" ""
is "25b. ... and records why" "$(awk -F'\t' '$1 == "STATUS" { print $2 }' "$T/state-noown/last-run.tsv" 2>/dev/null)" "no-owners"
# No credential table, or a damaged one (issue #359): the deny list would be
# short of the declared names, so nothing is written, and the run says so.
printf 'file|Bad Name|.x|600|1\n' > "$T/bad-table"
cp "$T/paths-lab7.env" "$T/paths-lab7ct.env"
for tbl in absent-table bad-table; do
  rm -rf "$T/drive-lab7ct" "$T/state-lab7ct"
  SC_CRED_TABLE="$T/$tbl" label_run lab7ct
  contains "25c. $tbl: said so, in a dry run" "$OUT" "the deny list would be short of the declared credentials"
  SC_CRED_TABLE="$T/$tbl" label_run lab7ct --apply
  is "25c. $tbl: --apply exits 0" "$RC" "0"
  contains "25c. $tbl: --apply says so too" "$OUT" "nothing written: the deny list would be short of the declared credentials"
  is "25c. $tbl: writes nothing" "$(label_names lab7ct)" ""
  is "25c. $tbl: and records why" "$(awk -F'\t' '$1 == "STATUS" { print $2 }' "$T/state-lab7ct/last-run.tsv" 2>/dev/null)" "no-cred-table"
done
# A table with no row is a table: the run goes ahead.
printf '# rendered\ntablepro|0\n' > "$T/empty-table"
rm -rf "$T/drive-lab7ct" "$T/state-lab7ct"
SC_CRED_TABLE="$T/empty-table" label_run lab7ct --apply
case "$(label_names lab7ct)" in *labrepo*) ok "25c. an empty table is not that case: the run writes" ;; *) bad "25c. an empty table stopped the run: $(label_names lab7ct)" ;; esac
# A row of somebody else's choosing is held back by its name, a file in a
# folder by that folder; the deny list is not a list of built-in names.
dl() { (cd "$W" && SC_CRED_TABLE="$1" /bin/bash -c '. scripts/lib/credentials.sh; . scripts/lib/git-wip.sh; printf "%s %s" "$GIT_WIP_DENY_PAT" "$GIT_WIP_DENY_DIR_RE"'); }
printf 'file|lab-key|.labdir/key|600|0\nfile|lab-rc|.labrc|600|1\n' > "$T/lab-table"
contains "25c. a declared file's name is in the deny list"        "$(dl "$T/lab-table")" "|.labrc)"
contains "25c. a declared file in a folder puts the folder in it" "$(dl "$T/lab-table")" '\.labdir)/'
lacks    "25c. a name no table declares is not built in"          "$(dl "$T/lab-table")" "labdir2"
contains "25c. the suite's own table puts its folder there"       "$(dl "$T/cred-table")" '\.workssh)/'
# What a tar would carry. held <table> <path>: yes when the path is kept out.
held() { (cd "$W" && SC_CRED_TABLE="$1" /bin/bash -c '. scripts/lib/credentials.sh; . scripts/lib/git-wip.sh; if _gw_secret_path "$1"; then printf yes; else printf no; fi' _ "$2"); }
# Until 2026-12-03 these two came from the typed credential rows, so every
# Mac held them back; they are the default files of gsutil and the Vault
# CLI, and a tree that declares no row must not lose them.
is "25c. gsutil's default file is held back with no row declaring it"   "$(held "$T/empty-table" proj/.boto)" "yes"
is "25c. ... and the Vault CLI's token file"                            "$(held "$T/empty-table" proj/.vault-token)" "yes"
printf 'file|sp|My Keys/token|600|1\nfile|lab-rc|.labrc|600|0\n' > "$T/space-table"
is "25c. a declared folder with a space holds its files back"           "$(held "$T/space-table" "proj/My Keys/other")" "yes"
is "25c. a declared name is held back at any depth, held or not"        "$(held "$T/space-table" a/b/.labrc)" "yes"
is "25c. ... and the built-in names with it"                            "$(held "$T/space-table" proj/.env)" "yes"
is "25c. ... and an ordinary file is not"                               "$(held "$T/space-table" proj/main.c)" "no"
# A path that would break the patterns never reaches them: the reader
# refuses the table whole and the built-in names stand. Until the review of
# #359 a row holding ")" emptied the basename list for every file.
for p in 'x)' 'a(b' '[x' '.x(/k' '.a+b/k'; do
  printf 'file|odd|%s|600|1\n' "$p" > "$T/odd-table"
  is "25c. a row '$p' is refused: .env is still held back"              "$(held "$T/odd-table" proj/.env)" "yes"
  is "25c. ... and .ssh/config"                                         "$(held "$T/odd-table" proj/.ssh/config)" "yes"
done
printf "SC_ROLE='lab7'\nSC_GIT_OWNERS=''\n" > "$T/paths-empty.env"
label_run empty
lacks    "25b. an empty table is not that case"                 "$OUT" "no owner table"
contains "25b. ... every repo is owner unknown"                 "$OUT" "skip labrepo ($RL/labrepo): not backed up: owner unknown"
printf "SC_GIT_OWNERS='%s'\n" "$LOWN" > "$T/paths-norole.env"
label_run norole
contains "25b. no role at all is still said"                    "$OUT" "this host's role is not declared (SC_ROLE in paths.env)"
# A role that is one of the snapshot's own answers is no role: every
# repository whose owner is unknown would otherwise read as this Mac's own
# and be written (main refused any role but its two names).
mkrepo "$RL/elsewhere" origin git@git.corp.example:team/elsewhere.git
mkrepo "$RL/noremote"
for w in unknown none failed other both unreadable common Lab7; do
  printf "SC_ROLE='%s'\nSC_GIT_OWNERS='%s'\nSC_GIT_WIP_SIDES='none:notes'\n" "$w" "$LOWN" > "$T/paths-role-$w.env"
  label_run "role-$w" --apply
  is "25b. a Mac whose role is \"$w\" writes nothing" "$(label_names "role-$w")" ""
  contains "25b. ... and says the role cannot name a side" "$OUT" "this host's role cannot name a side (SC_ROLE in paths.env"
  is "25b. ... recorded as no role" "$(awk -F'\t' '$1 == "STATUS" { print $2 }' "$T/state-role-$w/last-run.tsv" 2>/dev/null)" "no-role"
done
label_run role-unknown
contains "25b. ... in a dry run too" "$OUT" "this host's role cannot name a side (SC_ROLE in paths.env"
# A remote the parser cannot read makes the owner unknown; the owner's
# declaration settles it, for a side of any label (the rule that let only
# two names through here survived as a mutant).
label_run lab7
contains "25b. a repo on another host is owner unknown until declared" "$OUT" "skip elsewhere ($RL/elsewhere): not backed up: owner unknown"
printf "SC_ROLE='lab7'\nSC_GIT_OWNERS='%s'\nSC_GIT_WIP_SIDES='lab7:notes|lab7:elsewhere'\n" "$LOWN" > "$T/paths-decl.env"
label_run decl
contains "25b. ... declared for this Mac's side, it is planned" "$OUT" "would write ${DAY}_elsewhere_branches.bundle"
sed "s/^SC_ROLE=.*/SC_ROLE='work'/" "$T/paths-decl.env" > "$T/paths-decl-work.env"
label_run decl-work
lacks    "25b. ... and not on a Mac of another side" "$OUT" "would write ${DAY}_elsewhere_branches.bundle"
printf "SC_ROLE='lab7'\nSC_GIT_OWNERS='other:labco|lab7:x'\n" > "$T/paths-word.env"
label_run word
contains "25b. a hand-written side that is an answer word places nothing" "$OUT" "skip labrepo ($RL/labrepo): not backed up: owner unknown"

R3="$T/Github-forms"; mkdir -p "$R3"
mkrepo "$R3/alias"          origin git@github-work:acme/alias.git
mkrepo "$R3/alias-mixed"    origin git@github-work:acme/am.git mine git@github.com:me/am.git
mkrepo "$R3/alias-unmapped" origin git@github-nowhere:acme/au.git
mkrepo "$R3/insteadof"      origin bs:io.git
G -C "$R3/insteadof" config url.git@github.com:acme/.insteadOf bs:
mkrepo "$R3/insteadof-mixed" origin bs:iom.git mine git@github.com:me/iom.git
G -C "$R3/insteadof-mixed" config url.git@github.com:acme/.insteadOf bs:
mkrepo "$R3/port443"        origin ssh://git@ssh.github.com:443/acme/p.git
mkrepo "$R3/port443-mixed"  origin ssh://git@ssh.github.com:443/acme/pm.git mine git@github.com:me/pm.git
mkrepo "$R3/pushurl-mixed"  origin git@github.com:me/pu.git
G -C "$R3/pushurl-mixed" config remote.origin.pushurl git@github.com:acme/pu.git
mkrepo "$R3/two-urls-mixed" origin git@github.com:me/tu.git
G -C "$R3/two-urls-mixed" config --add remote.origin.url https://github.com/acme/tu.git
mkrepo "$R3/case"           origin git@GitHub.com:Acme/case.git
mkrepo "$R3/noowner-mixed"  origin https://github.com/ mine git@github.com:me/no.git
mkrepo "$R3/local-mixed"    origin "$T/remote.git" mine git@github.com:me/lm.git
mkrepo "$R3/fork"           origin git@github.com:me/fork.git upstream https://github.com/someone-else/fork.git
# An unreadable remote beside a personal one: the owner may settle it, but
# only on the side the readable remote already names.
mkrepo "$R3/decl-agrees"    origin git@gitlab.com:acme/da.git mine git@github.com:me/da.git
mkrepo "$R3/decl-contra"    origin git@gitlab.com:acme/dc.git mine git@github.com:me/dc.git
SIDES3='personal:decl-agrees|work:decl-contra'
printf "SC_ROLE='work'\nSC_GIT_OWNERS='personal:me|work:acme'\nSC_GIT_WIP_SIDES='%s'\n" "$SIDES3" > "$T/paths-work3.env"
sed "s/^SC_ROLE=.*/SC_ROLE='personal'/" "$T/paths-work3.env" > "$T/paths-personal3.env"
forms_run() {   # forms_run <work|personal>: a dry run over R3; OUT
  OUT="$(env SC_PATHS_ENV="$T/paths-${1}3.env" GIT_WIP_ROOT="$R3" GIT_WIP_DIR="$T/drive3-$1" \
    GIT_WIP_STATE_DIR="$T/state3-$1" /bin/bash "$GWB" 2>&1)"
}
forms_run work
for r in alias insteadof port443 case; do
  contains "25. work host: $r is work, and planned"        "$OUT" "would write ${DAY}_${r}_branches.bundle"
done
for r in alias-mixed alias-unmapped insteadof-mixed port443-mixed pushurl-mixed two-urls-mixed noowner-mixed local-mixed decl-contra; do
  contains "25. work host: $r is owner unknown"            "$OUT" "skip $r ($R3/$r): not backed up: owner unknown"
done
contains "25. work host: a fork with an upstream of neither list is personal" "$OUT" "skip fork ($R3/fork): not backed up: a personal repo"
contains "25. work host: an agreeing declaration settles an unreadable remote" "$OUT" "skip decl-agrees ($R3/decl-agrees): not backed up: a personal repo"
forms_run personal
for r in alias insteadof port443 case; do
  contains "25. personal host: $r is work, and skipped"    "$OUT" "skip $r ($R3/$r): not backed up: a work repo"
done
for r in alias-mixed alias-unmapped insteadof-mixed port443-mixed pushurl-mixed two-urls-mixed noowner-mixed local-mixed decl-contra; do
  contains "25. personal host: $r is owner unknown"        "$OUT" "skip $r ($R3/$r): not backed up: owner unknown"
done
contains "25. personal host: the fork is planned"         "$OUT" "would write ${DAY}_fork_branches.bundle"
contains "25. personal host: so is the agreeing declaration" "$OUT" "would write ${DAY}_decl-agrees_branches.bundle"
unset GIT_WIP_SSH_CONFIG

echo "================ 26. a failed read is FAILED, never safe (round 2, M4) ===="
# Every producer's failure used to print nothing, which hashed to "-": the
# repo was recorded and reported as holding nothing at risk.
R4="$T/Github-fail"; mkdir -p "$R4"
# Names that are flags to stat or a revision to git diff. Before "--" the
# untracked fingerprint of this repo was "-" (a usage error) and -L dropped
# out silently; a file named HEAD made the worktree diff ambiguous.
mkrepo "$R4/dash" origin git@github.com:acme/dash.git
for f in -C --help -o.txt -L ok.txt HEAD; do printf 'x\n' > "$R4/dash/$f"; done
printf 'changed\n' >> "$R4/dash/x.txt"
# A repo whose unpushed branch loses a commit object after one good snapshot.
G init -q --bare -b main "$T/remote4.git"
G clone -q "$T/remote4.git" "$R4/corrupt" 2>/dev/null
printf 'a\n' > "$R4/corrupt/a.txt"; G -C "$R4/corrupt" add a.txt; G -C "$R4/corrupt" commit -qm a
G -C "$R4/corrupt" push -q origin main 2>/dev/null
G -C "$R4/corrupt" remote set-url origin git@github.com:acme/corrupt.git
G -C "$R4/corrupt" checkout -qb feat
for n in 1 2; do printf '%s\n' "$n" > "$R4/corrupt/f$n.txt"; G -C "$R4/corrupt" add "f$n.txt"; G -C "$R4/corrupt" commit -qm "f$n"; done
# A directory with a .git that git cannot open, and a declared folder with a
# subfolder find cannot read.
mkdir -p "$R4/broken/.git"; printf 'not a config\n' > "$R4/broken/.git/config"; printf 'w\n' > "$R4/broken/work.txt"
mkdir -p "$R4/locked/inner"; printf 'k\n' > "$R4/locked/ok.txt"; printf 'k\n' > "$R4/locked/inner/k.txt"
printf "SC_ROLE='work'\nSC_GIT_OWNERS='personal:me|work:acme'\nSC_GIT_WIP_SIDES='work:locked|work:broken'\n" > "$T/paths4.env"
fail_run() {   # fail_run [args...]: OUT, RC over R4
  OUT="$(env SC_PATHS_ENV="$T/paths4.env" GIT_WIP_ROOT="$R4" GIT_WIP_DIR="$T/drive4" \
    GIT_WIP_STATE_DIR="$T/state4" /bin/bash "$GWB" "$@" 2>&1)"; RC=$?
}
fail_er() {
  env PATH="/usr/bin:/bin" SC_PATHS_ENV="$T/paths4.env" GIT_WIP_ROOT="$R4" GIT_WIP_STATE_DIR="$T/state4" \
    ERASE_READINESS_STATE="$T/er4" /bin/bash "$W/scripts/erase-readiness.sh" > "$T/er4.out" 2>&1
  REP="$(cat "$T/er4/report.tsv" 2>/dev/null)"
}
fail_run --apply
is       "26. the healthy first run: corrupt's branches written" "$(/bin/ls "$T/drive4" | grep -c '_corrupt_branches\.bundle$')" "1"
is       "26. a file named -C, --help, -o.txt or -L is in the tar, beside the others" \
         "$(/usr/bin/tar -tzf "$T/drive4/${DAY}_dash_untracked.tar.gz" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')" "--help -C -L -o.txt HEAD ok.txt "
contains "26. a file named HEAD does not stop the worktree patch" "$(cat "$T/drive4/${DAY}_dash_worktree.patch" 2>/dev/null)" "+changed"
contains "26. the broken repository is FAILED, by path"  "$OUT" "broken -: FAILED: cannot read (git cannot open it as a repository)"
hasnt    "$T/drive4/${DAY}_broken_dir.tar.gz"            "26. and its files are not tarred as a plain folder"
GOOD="$(awk -F'\t' '$1 == "corrupt" && $2 == "branches" { print $3 }' "$T/state4/fingerprints.tsv")"
C1="$(G -C "$R4/corrupt" rev-parse feat~1)"
rm -f "$R4/corrupt/.git/objects/${C1:0:2}/${C1:2}"
printf '3\n' > "$R4/corrupt/f3.txt"   # so the untracked kind still reads fine
chmod 000 "$R4/locked/inner"
fail_run --apply
chmod 755 "$R4/locked/inner"
is       "26. a run with a read failure exits 1"          "$RC" "1"
contains "26. the missing object is FAILED: cannot verify, check by hand" "$OUT" "corrupt branches: FAILED: cannot read (git rev-list failed (a missing object?)) -- cannot verify, check by hand"
contains "26. the unreadable folder is FAILED"            "$OUT" "locked dir: FAILED: cannot read (find failed"
contains "26. the log has the FAILED rows"                "$(cat "$HOME/.cache/system-config/git-wip-backup.log")" "corrupt branches: FAILED: cannot read"
is       "26. the last good fingerprint is kept, not overwritten with -" \
         "$(awk -F'\t' '$1 == "corrupt" && $2 == "branches" { print $3 }' "$T/state4/fingerprints.tsv")" "$GOOD"
contains "26. the manifest carries the FAILED row"        "$(cat "$T/drive4/${DAY}_git-wip-manifest.tsv")" "FAILED: cannot read: git rev-list failed"
is       "26. last-run STATUS failed"                     "$(lastrun "$T/state4" STATUS)" "failed"
chmod 000 "$R4/locked/inner"
fail_er
chmod 755 "$R4/locked/inner"
row4() { printf '%s\n' "$REP" | awk -F'\t' -v k="$1" '$1 == k { print $2 }'; }
contains "26. the report: cannot verify, check by hand"   "$(row4 git-failed)" "could not be read (cannot verify, check by hand)"
contains "26. ... the corrupt repo, kind and reason"      "$(row4 git-failed)" "$R4/corrupt (branches: git rev-list failed (a missing object?))"
contains "26. ... the broken repository"                  "$(row4 git-failed)" "$R4/broken (git cannot open it as a repository)"
contains "26. ... the unreadable folder"                  "$(row4 git-failed)" "$R4/locked (dir: find failed"
lacks    "26. none of them is called snapshotted or safe" "$(row4 git)" "corrupt"
contains "26. the screen lists each path"                 "$(cat "$T/er4.out")" "cannot read: $R4/corrupt (branches:"

echo "================ 27. stashes and unpushed history (round 2, M2) ========="
# A .env captured by `git stash -u` went to Drive inside the stash bundle;
# an unpushed commit adding config/.env did too, without a word.
R5="$T/Github-stash"; mkdir -p "$R5"
G init -q --bare -b main "$T/remote5.git"
G clone -q "$T/remote5.git" "$R5/stashy" 2>/dev/null
printf 'a\n' > "$R5/stashy/a.txt"; G -C "$R5/stashy" add a.txt; G -C "$R5/stashy" commit -qm a
G -C "$R5/stashy" push -q origin main 2>/dev/null
G -C "$R5/stashy" remote set-url origin git@github.com:acme/stashy.git
printf 'ordinary\n' >> "$R5/stashy/a.txt"; G -C "$R5/stashy" stash push -qm 'ordinary'
printf 'MARKER-27-STASH\n' > "$R5/stashy/.env"; G -C "$R5/stashy" stash push -q -u -m 'with env'
# A staged secret is in the stash's index commit, not its worktree diff.
mkdir -p "$R5/stashy/config"; printf 'MARKER-27-INDEX\n' > "$R5/stashy/config/secrets.yml"
G -C "$R5/stashy" add -f config/secrets.yml; rm "$R5/stashy/config/secrets.yml"
G -C "$R5/stashy" stash push -q -m 'staged secret'
ORD="$(G -C "$R5/stashy" rev-parse 'stash@{2}')"
G -C "$R5/stashy" checkout -qb feat
mkdir -p "$R5/stashy/config"; printf 'MARKER-27-COMMIT\n' > "$R5/stashy/config/.env"; G -C "$R5/stashy" add -f config/.env; G -C "$R5/stashy" commit -qm 'add env'
G -C "$R5/stashy" checkout -q main
printf "SC_ROLE='work'\nSC_GIT_OWNERS='personal:me|work:acme'\n" > "$T/paths5.env"
OUT="$(env SC_PATHS_ENV="$T/paths5.env" GIT_WIP_ROOT="$R5" GIT_WIP_DIR="$T/drive5" GIT_WIP_STATE_DIR="$T/state5" \
  GIT_WIP_GIT="$T/bin/git" /bin/bash "$GWB" 2>&1)"
contains "27. dry run: the stash with .env is named, not planned"  "$OUT" "stash@{1} in stashy not backed up: holds secret-looking .env"
contains "27. dry run: the staged secret too"                      "$OUT" "stash@{0} in stashy not backed up: holds secret-looking config/secrets.yml"
contains "27. dry run: the history warning"                        "$OUT" "stashy branches: WARNING: unpushed history holds secret-looking file(s), bundled: config/.env"
# Without the argv recorder: section 8 holds init and update-ref to the main
# fixture's state dir, and the dry run above already recorded these calls.
OUT="$(env SC_PATHS_ENV="$T/paths5.env" GIT_WIP_ROOT="$R5" GIT_WIP_DIR="$T/drive5" GIT_WIP_STATE_DIR="$T/state5" \
  /bin/bash "$GWB" --apply 2>&1)"; RC=$?
is "27. --apply exits 0" "$RC" "0"
G clone -q "$T/remote5.git" "$T/r5" 2>/dev/null
G -C "$T/r5" fetch -q "$T/drive5/${DAY}_stashy_stashes.bundle" 'refs/backup/git-wip/*:refs/backup/git-wip/*' 2>/dev/null
is "27. only the ordinary stash is bundled, under its own number" \
   "$(G -C "$T/r5" for-each-ref --format='%(refname) %(objectname)' refs/backup/)" "refs/backup/git-wip/stash-2 $ORD"
G -C "$T/r5" fetch -q "$T/drive5/${DAY}_stashy_branches.bundle" 'refs/heads/*:refs/heads/*' 2>/dev/null
objs="$(G -C "$T/r5" cat-file --batch-all-objects --batch 2>/dev/null)"
lacks    "27. the stashed .env never reaches the Drive"           "$objs" "MARKER-27-STASH"
lacks    "27. nor the staged secrets.yml"                         "$objs" "MARKER-27-INDEX"
contains "27. the unpushed commit's .env is kept in the branches bundle (the owner's history)" "$objs" "MARKER-27-COMMIT"
is "27. held.tsv names each held stash and its file" \
   "$(awk -F'\t' '$1 == "stashy" { print $2 }' "$T/state5/held.tsv" | LC_ALL=C sort | tr '\n' '|')" "stash@{0}: config/secrets.yml|stash@{1}: .env|"
is "27. history.tsv names the committed .env" "$(cat "$T/state5/history.tsv")" "stashy${TAB}branches${TAB}config/.env"
LOG5="$(cat "$HOME/.cache/system-config/git-wip-backup.log")"
contains "27. the log: stash@{n} in <repo> not backed up"         "$LOG5" "stash@{1} in stashy not backed up: holds secret-looking .env"
contains "27. the log: the history warning row"                   "$LOG5" "stashy branches: WARNING: unpushed history holds secret-looking file(s), bundled into Drive"
for m in MARKER-27-STASH MARKER-27-INDEX MARKER-27-COMMIT; do lacks "27. no $m in the log" "$LOG5" "$m"; done
env PATH="/usr/bin:/bin" SC_PATHS_ENV="$T/paths5.env" GIT_WIP_ROOT="$R5" GIT_WIP_STATE_DIR="$T/state5" \
  ERASE_READINESS_STATE="$T/er5" /bin/bash "$W/scripts/erase-readiness.sh" > "$T/er5.out" 2>&1
REP="$(cat "$T/er5/report.tsv" 2>/dev/null)"
contains "27. the report names the held stashes"                  "$(row git-held)" "stash@{1} in stashy (holds .env)"
contains "27. the report warns about the bundled history"         "$(row git-history)" "stashy branches: config/.env"
is       "27. the snapshotted stashes leave no git row"           "$(row git)" ""

echo "================ 28. a newline or tab in a name (round 2, L5) ==========="
# A repo named "evil<newline>repo" was never planned or reported, and the
# plain folder "evil" was processed under the name "evilrepo" in its place.
R6="$T/Github-names"; mkdir -p "$R6"
NL=$'\n'
mkrepo "$R6/evil${NL}repo" origin git@github.com:acme/evil-repo.git; printf 'u\n' > "$R6/evil${NL}repo/u.txt"
mkrepo "$R6/evil" origin git@github.com:acme/evil.git;               printf 'u\n' > "$R6/evil/u.txt"
mkdir -p "$R6/tab${TAB}dir"; printf 't\n' > "$R6/tab${TAB}dir/t.txt"
mkdir -p "$R6/group"; printf 'g\n' > "$R6/group/g.txt"
mkrepo "$R6/group/n${NL}ested" origin git@github.com:acme/nested.git; printf 'MARKER-28-NESTED\n' > "$R6/group/n${NL}ested/inner.txt"
G -C "$R6/evil" worktree add -q "$R6/.wt/w${NL}t" -b wt-nl 2>/dev/null; printf 'w\n' >> "$R6/.wt/w${NL}t/x.txt"
printf "SC_ROLE='work'\nSC_GIT_OWNERS='personal:me|work:acme'\nSC_GIT_WIP_SIDES='work:group'\n" > "$T/paths6.env"
names_run() {
  OUT="$(env SC_PATHS_ENV="$T/paths6.env" GIT_WIP_ROOT="$R6" GIT_WIP_DIR="$T/drive6" \
    GIT_WIP_STATE_DIR="$T/state6" /bin/bash "$GWB" "$@" 2>&1)"; RC=$?
}
names_run
contains "28. the repo with a newline is FAILED, by its shown path" "$OUT" "evilrepo -: FAILED: cannot read (name not supported: its path holds a newline or tab (rename it))"
contains "28. the folder with a tab too"                        "$OUT" "tabdir -: FAILED: cannot read (name not supported"
contains "28. the nested repo with a newline too"               "$OUT" "group-nested -: FAILED: cannot read (name not supported"
contains "28. the linked worktree with a newline too"           "$OUT" "evil@wt -: FAILED: cannot read (name not supported"
contains "28. the real sibling evil is planned under its own name" "$OUT" "would write ${DAY}_evil_untracked.tar.gz"
names_run --apply
is       "28. --apply exits 1: what cannot be named cannot be saved" "$RC" "1"
is       "28. evil's own untracked tar holds its own file" "$(/usr/bin/tar -tzf "$T/drive6/${DAY}_evil_untracked.tar.gz" 2>/dev/null)" "u.txt"
gt="$(/usr/bin/tar -tzf "$T/drive6/${DAY}_group_dir.tar.gz" 2>/dev/null)"
is       "28. the declared folder's tar keeps only its own file, not the nested repo's" "$gt" "g.txt"
lacks    "28. no nested-repo bytes in it"                       "$(/usr/bin/tar -xzOf "$T/drive6/${DAY}_group_dir.tar.gz" 2>/dev/null)" "MARKER-28-NESTED"
env PATH="/usr/bin:/bin" SC_PATHS_ENV="$T/paths6.env" GIT_WIP_ROOT="$R6" GIT_WIP_STATE_DIR="$T/state6" \
  ERASE_READINESS_STATE="$T/er6" /bin/bash "$W/scripts/erase-readiness.sh" > "$T/er6.out" 2>&1
REP="$(cat "$T/er6/report.tsv" 2>/dev/null)"
contains "28. the report names it: name not supported"          "$(row git-failed)" "$R6/evil?repo (name not supported"
is       "28. the report keeps its shape: one field per column" "$(printf '%s\n' "$REP" | awk -F'\t' 'NR > 1 && NF != 3' | wc -l | tr -d ' ')" "0"

echo "================ 29. repositories inside an untracked tree (round 2, L4)"
# A personal bare repo placed untracked inside a work repo went into the work
# repo's untracked tar: its config, HEAD and objects, 21 files.
R7="$T/Github-nested"; mkdir -p "$R7"
mkrepo "$R7/w" origin git@github.com:acme/w.git
mkdir -p "$R7/w/scratch"; printf 'n\n' > "$R7/w/scratch/notes.txt"
G init -q --bare -b main "$R7/w/scratch/mine.git"
G -C "$R7/w" push -q "$R7/w/scratch/mine.git" main 2>/dev/null
G -C "$R7/w/scratch/mine.git" remote add origin git@github.com:me/mine.git
printf 'MARKER-29-BARE\n' > "$R7/w/scratch/mine.git/description"
# A .git git does not take for one: its files were listed like any others.
mkdir -p "$R7/w/odd/.git"; printf 'MARKER-29-GIT\n' > "$R7/w/odd/.git/config"; printf 'o\n' > "$R7/w/odd/o.txt"
printf "SC_ROLE='work'\nSC_GIT_OWNERS='personal:me|work:acme'\n" > "$T/paths7-work.env"
sed "s/^SC_ROLE=.*/SC_ROLE='personal'/" "$T/paths7-work.env" > "$T/paths7-personal.env"
nested_run() {   # nested_run <work|personal> [args...]
  local role="$1"; shift
  OUT="$(env SC_PATHS_ENV="$T/paths7-$role.env" GIT_WIP_ROOT="$R7" GIT_WIP_DIR="$T/drive7-$role" \
    GIT_WIP_STATE_DIR="$T/state7-$role" /bin/bash "$GWB" "$@" 2>&1)"; RC=$?
}
nested_run work --apply
wt7="$(/usr/bin/tar -tzf "$T/drive7-work/${DAY}_w_untracked.tar.gz" 2>/dev/null)"
is       "29. the work repo's untracked tar holds its own file only" "$wt7" "scratch/notes.txt"
lacks    "29. no nested bare repo bytes in it"            "$(/usr/bin/tar -xzOf "$T/drive7-work/${DAY}_w_untracked.tar.gz" 2>/dev/null)" "MARKER-29-BARE"
lacks    "29. nor the broken .git's"                      "$(/usr/bin/tar -xzOf "$T/drive7-work/${DAY}_w_untracked.tar.gz" 2>/dev/null)" "MARKER-29-GIT"
contains "29. the nested bare repo is its own target, by its own owner" "$(cat "$HOME/.cache/system-config/git-wip-backup.log")" "w-scratch-mine.git: not backed up: a personal repo, and this is the work Mac"
contains "29. the broken .git is FAILED, to check by hand" "$OUT" "w-odd -: FAILED: cannot read (git cannot open it as a repository)"
nested_run personal
contains "29. on the personal host the bare repo is planned" "$OUT" "would write ${DAY}_w-scratch-mine.git_branches.bundle"
contains "29. and the work repo skipped"                  "$OUT" "skip w ($R7/w): not backed up: a work repo"

echo "================ 30. declared keys: normalised, and a stray one named (L6)"
printf "SC_ROLE='work'\nSC_GIT_OWNERS='personal:me|work:acme'\nSC_GIT_WIP_SIDES='work:./notes/|none:./scratch|work:no-such-folder'\n" > "$T/paths-l6.env"
OUT="$(env SC_PATHS_ENV="$T/paths-l6.env" GIT_WIP_ROOT="$R2" GIT_WIP_DIR="$T/drive-l6" GIT_WIP_STATE_DIR="$T/state-l6" /bin/bash "$GWB" 2>&1)"
contains "30. ./notes/ declares notes"                 "$OUT" "would write ${DAY}_notes_dir.tar.gz"
contains "30. ./scratch declares scratch none"         "$OUT" "skip scratch ($R2/scratch): not backed up: declared \"none\""
contains "30. a key naming no target is named"         "$OUT" "warning: sc.eraseReady.gitSides declares \"no-such-folder\", which matches no target"
lacks    "30. a matched key is not"                    "$OUT" "declares \"notes\""

echo "================ 8. every git call was read-only ========================"
# Parse past the global options to the subcommand, then hold it to the
# allowlist in the script's header.
offenders=0 calls=0 urefs=0 inits=0 cfgs=0 logs=0
while IFS= read -r line; do
  calls=$((calls+1))
  IFS=$'\037' read -r -a args <<< "$line"
  i=0 cdir=""
  while [ "$i" -lt "${#args[@]}" ]; do
    case "${args[$i]}" in
      -C) cdir="${args[$((i+1))]:-}"; i=$((i+2)) ;;
      -c|--git-dir|--work-tree|--namespace) i=$((i+2)) ;;
      -*) i=$((i+1)) ;;
      *) break ;;
    esac
  done
  sub="${args[$i]:-}"; next="${args[$((i+1))]:-}"
  # The scratch stash repositories live in the staging dir under $STATE; no
  # ref may be written anywhere else.
  in_state=0; case "$cdir" in "$STATE"/*) in_state=1 ;; esac
  okcall=1
  case "$sub" in
    rev-parse|for-each-ref|rev-list|diff|ls-files|ls-tree|symbolic-ref) ;;
    remote) cfgs=$((cfgs+1)); case "$next" in ''|get-url) ;; *) okcall=0 ;; esac ;;   # the remote URLs, for the side
    stash|worktree) [ "$next" = list ] || okcall=0 ;;
    bundle) case "$next" in create|verify) ;; *) okcall=0 ;; esac ;;
    branch) [ "$next" = --show-current ] || okcall=0 ;;
    log) logs=$((logs+1)) ;;   # the names unpushed history carries (M2)
    init)
      inits=$((inits+1)); target="${args[$((${#args[@]}-1))]}"
      case " ${args[*]} " in *" --bare "*) ;; *) okcall=0 ;; esac
      case "$target" in "$STATE"/*) ;; *) okcall=0 ;; esac ;;
    update-ref)
      urefs=$((urefs+1)); j=$((i+1)); target=""
      while [ "$j" -lt "${#args[@]}" ]; do
        case "${args[$j]}" in -*) j=$((j+1)) ;; *) target="${args[$j]}"; break ;; esac
      done
      [ "$in_state" -eq 1 ] || okcall=0
      case "$target" in refs/backup/git-wip/*) ;; *) okcall=0 ;; esac ;;
    *) okcall=0 ;;
  esac
  if [ "$okcall" -eq 0 ]; then offenders=$((offenders+1)); printf '    offending call: %s\n' "$(printf '%s' "$line" | tr '\037' ' ')"; fi
done < "$GWT_LOG"
[ "$calls" -gt 100 ] && ok "8. the wrapper saw every run's git calls ($calls)" || bad "8. the wrapper saw only $calls git calls"
[ "$urefs" -gt 0 ] && ok "8. update-ref was exercised ($urefs calls)" || bad "8. update-ref never ran"
[ "$inits" -gt 0 ] && ok "8. the scratch stash repo was made ($inits times)" || bad "8. no scratch stash repo was made"
[ "$cfgs" -gt 0 ] && ok "8. the side test read the remote URLs ($cfgs calls)" || bad "8. no git remote call was made"
[ "$logs" -gt 0 ] && ok "8. the unpushed history was read for secret names ($logs calls)" || bad "8. no git log call was made"
is "8. no call outside the read-only allowlist; init and update-ref only in a scratch repo under the state dir" "$offenders" "0"
hasnt "$STATE/staging"/*/stash-repo.* "8. no scratch repo is left behind"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
