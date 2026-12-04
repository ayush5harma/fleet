#!/usr/bin/env bash
# Tests scripts/public-sync.sh against a local bare repository standing in for
# the public one. The export itself is tested in test/public-export; here a
# prepared tree is handed in through PUBLIC_SYNC_EXPORT_DIR (the script's
# test hook), so no nix and no network are needed.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/public-sync.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
is()   { if [ "$2" = "$3" ]; then echo "  PASS  $1"; PASS=$((PASS+1)); else echo "  FAIL  $1 (want '$3', got '$2')"; FAIL=$((FAIL+1)); fi; }
says() { case "$2" in *"$3"*) echo "  PASS  $1"; PASS=$((PASS+1)) ;; *) echo "  FAIL  $1 (no '$3' in: $(printf '%s' "$2" | tail -3))"; FAIL=$((FAIL+1)) ;; esac; }

# Every git call here ignores the caller's configuration, as the script must.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
G() { git -c user.name=t -c user.email=t@example.com "$@"; }

# The public repository: a bare repo whose main has one commit.
BARE="$T/public.git"; G init -q --bare -b main "$BARE"
SEED="$T/seed"; G init -q -b main "$SEED"
printf 'old\n' > "$SEED/kept.txt"; printf 'gone\n' > "$SEED/removed.txt"
G -C "$SEED" add -A; G -C "$SEED" commit -q -m "fleet: initial public release"
G -C "$SEED" push -q "$BARE" main

# The new export: kept.txt changed, removed.txt gone, a new file, a file its
# own .gitignore would hide, and a nested one.
EX="$T/export"; mkdir -p "$EX/docs"
printf 'new\n' > "$EX/kept.txt"; printf 'added\n' > "$EX/added.txt"
printf 'config\n' > "$EX/.gitignore"; printf 'ignored but checked\n' > "$EX/config"
printf 'doc\n' > "$EX/docs/a.md"

run() { out="$(PUBLIC_SYNC_EXPORT_DIR="$EX" GIT_AUTHOR_EMAIL=private@acmecorp.test TZ=Asia/Kolkata \
          bash "$S" --remote "$BARE" --no-pr "$@" 2>&1)"; rc=$?; }

echo "================ 1. a changed export becomes one commit on a new branch"
run --branch sync/one
is   "exits 0"                          "$rc" "0"
says "names the branch"                 "$out" "sync/one"
is   "main is untouched"                "$(G -C "$BARE" rev-list --count main)" "1"
is   "the branch is one commit ahead"   "$(G -C "$BARE" rev-list --count main..sync/one)" "1"
files="$(G -C "$BARE" ls-tree -r --name-only sync/one | sort | tr '\n' ' ')"
is   "the branch's tree is the export, ignored file included" "$files" ".gitignore added.txt config docs/a.md kept.txt "
is   "a changed file has the new content" "$(G -C "$BARE" show sync/one:kept.txt)" "new"
is   "authored by the noreply address"  "$(G -C "$BARE" log -1 --format='%an <%ae>' sync/one)" "ayush5harma <ayush5harma@users.noreply.github.com>"
is   "dated in UTC"                     "$(G -C "$BARE" log -1 --format=%ad --date=format:%z sync/one)" "+0000"
is   "the parent is public main"        "$(G -C "$BARE" rev-parse sync/one^)" "$(G -C "$BARE" rev-parse main)"
says "the message names what changed"   "$(G -C "$BARE" log -1 --format=%B sync/one)" "4 added, 1 changed, 1 removed"

echo "================ 2. nothing changed: no commit, no branch"
FRESH="$T/fresh"; G clone -q "$BARE" "$FRESH"; G -C "$FRESH" checkout -q sync/one
G -C "$FRESH" push -q origin sync/one:main
run --branch sync/two
is   "exits 0"                          "$rc" "0"
says "says it is current"               "$out" "already current"
is   "no branch was pushed"             "$(G -C "$BARE" branch --list sync/two)" ""

echo "================ 3. an existing branch name is refused, never overwritten"
printf 'newer\n' > "$EX/kept.txt"
run --branch sync/one
is   "exits 2"                          "$rc" "2"
says "says why"                         "$out" "already exists"

echo "================ 4. --dry-run shows the change and pushes nothing"
run --branch sync/three --dry-run
is   "exits 0"                          "$rc" "0"
says "shows the count"                  "$out" "0 added, 1 changed, 0 removed"
is   "nothing pushed"                   "$(G -C "$BARE" branch --list sync/three)" ""

echo "================ 5. a failed export stops before anything is touched"
out="$(PUBLIC_SYNC_EXPORT_DIR="$T/nonexistent" bash "$S" --remote "$BARE" --no-pr --branch sync/four 2>&1)"; rc=$?
is   "exits non-zero"                   "$([ "$rc" -ne 0 ] && echo yes)" "yes"
is   "nothing pushed"                   "$(G -C "$BARE" branch --list sync/four)" ""

echo "================ 6. the caller's identity never reaches the commit"
run --branch sync/five
is   "exits 0"                          "$rc" "0"
is   "no private address in the commit" "$(G -C "$BARE" log -1 --format='%ae %ce' sync/five)" \
     "ayush5harma@users.noreply.github.com ayush5harma@users.noreply.github.com"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
