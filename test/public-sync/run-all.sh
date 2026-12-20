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
# The public handle the script commits as: no account is written into the
# script (2026-12-13), so the suite names an invented one, and its noreply
# address is what must reach the commit. Section 9 takes it from the remote.
HANDLE=testhandle
export PUBLIC_COMMIT_NAME="$HANDLE"
NOREPLY="$HANDLE@users.noreply.github.com"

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
is   "authored by the noreply address"  "$(G -C "$BARE" log -1 --format='%an <%ae>' sync/one)" "$HANDLE <$NOREPLY>"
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
     "$NOREPLY $NOREPLY"

echo "================ 7. a rename-only export is a change: one removed, one added, pushed"
# Main now holds sync/one's tree; the export is that tree with one file moved.
# git reports a move as R100, which the counters used to miss: "already current".
MAIN_TREE="$T/main-tree"; mkdir -p "$MAIN_TREE"; G -C "$BARE" archive main | tar -x -C "$MAIN_TREE"
EXR="$T/export-rename"; cp -R "$MAIN_TREE" "$EXR"; mv "$EXR/added.txt" "$EXR/moved.txt"
out="$(PUBLIC_SYNC_EXPORT_DIR="$EXR" bash "$S" --remote "$BARE" --no-pr --branch sync/rename 2>&1)"; rc=$?
is   "exits 0"                          "$rc" "0"
says "counts the move as add + remove"  "$out" "1 added, 0 changed, 1 removed"
is   "the branch was pushed"            "$(G -C "$BARE" rev-list --count main..sync/rename 2>/dev/null)" "1"
files="$(G -C "$BARE" ls-tree -r --name-only sync/rename 2>/dev/null | sort | tr '\n' ' ')"
is   "the pushed tree has the new name only" "$files" ".gitignore config docs/a.md kept.txt moved.txt "

echo "================ 8. a hostile global git configuration does not reach the commit"
# Run WITHOUT this suite's own GIT_CONFIG_GLOBAL=/dev/null: the script must
# isolate its commit from the caller's configuration itself. The config sets a
# private identity, signing that cannot succeed, a hooks directory whose hook
# leaves a marker, and autocrlf, which would rewrite the exported bytes.
HOSTILE="$T/hostile.gitconfig"; HOOKS="$T/hostile-hooks"; mkdir -p "$HOOKS"
printf '#!/bin/sh\ntouch "%s/hook-ran"\nexit 1\n' "$T" > "$HOOKS/pre-commit"; chmod +x "$HOOKS/pre-commit"
cp "$HOOKS/pre-commit" "$HOOKS/commit-msg"; cp "$HOOKS/pre-commit" "$HOOKS/pre-push"
cat > "$HOSTILE" <<CFG
[user]
	name = Private Person
	email = private@acmecorp.test
[commit]
	gpgsign = true
	template = $T/does-not-exist
[gpg]
	program = /usr/bin/false
[core]
	hooksPath = $HOOKS
	autocrlf = true
CFG
EXH="$T/export-hostile"; cp -R "$MAIN_TREE" "$EXH"; printf 'a\r\nb\r\n' > "$EXH/crlf.txt"
out="$(env -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_NOSYSTEM HOME="$T/nohome" GIT_CONFIG_GLOBAL="$HOSTILE" \
        PUBLIC_SYNC_EXPORT_DIR="$EXH" bash "$S" --remote "$BARE" --no-pr --branch sync/hostile 2>&1)"; rc=$?
is   "exits 0"                          "$rc" "0"
is   "the public identity, not the caller's" "$(G -C "$BARE" log -1 --format='%an <%ae> %cn <%ce>' sync/hostile 2>/dev/null)" \
     "$HANDLE <$NOREPLY> $HANDLE <$NOREPLY>"
is   "no signature requested"           "$(G -C "$BARE" log -1 --format=%G? sync/hostile 2>/dev/null)" "N"
is   "no hook ran"                      "$([ -e "$T/hook-ran" ] && echo ran || echo none)" "none"
is   "the exported bytes are committed unchanged (CRLF kept)" \
     "$(G -C "$BARE" show sync/hostile:crlf.txt 2>/dev/null | od -An -c | tr -s ' ' | sed 's/ *$//')" " a \\r \\n b \\r \\n"

echo "================ 9. the handle comes from PUBLIC_COMMIT_NAME, else the remote's owner part"
unset PUBLIC_COMMIT_NAME
mkdir -p "$T/derived-owner"; G clone -q --bare "$BARE" "$T/derived-owner/public.git"
out="$(PUBLIC_SYNC_EXPORT_DIR="$EX" bash "$S" --remote "$T/derived-owner/public.git" --no-pr --branch sync/derived 2>&1)"; rc=$?
is   "exits 0"                          "$rc" "0"
is   "authored by the remote's owner part" "$(G -C "$T/derived-owner/public.git" log -1 --format='%an <%ae>' sync/derived)" \
     "derived-owner <derived-owner@users.noreply.github.com>"
out="$(PUBLIC_SYNC_EXPORT_DIR="$EX" PUBLIC_COMMIT_NAME=named bash "$S" --remote "$T/derived-owner/public.git" --no-pr --branch sync/named 2>&1)"
is   "PUBLIC_COMMIT_NAME wins over it"  "$(G -C "$T/derived-owner/public.git" log -1 --format='%an' sync/named)" "named"
out="$(PUBLIC_SYNC_EXPORT_DIR="$EX" bash "$S" --remote single --no-pr --branch sync/none 2>&1)"; rc=$?
is   "a remote with no owner part and no handle: exit 2" "$rc" "2"
says "and it says what to set"          "$out" "set PUBLIC_COMMIT_NAME"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
