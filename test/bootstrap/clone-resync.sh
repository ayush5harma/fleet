#!/usr/bin/env bash
# bootstrap.sh's repo-clone step on a RE-RUN, offline: an existing clone must
# be fast-forwarded from origin/main when that is safe, so a bootstrap re-run
# after a failed first switch builds the fix that landed on main meanwhile
# (2026-10-26: the clone kept a vendor archive pin the vendor had deleted, and a
# re-run rebuilt the same stale tree). The functions are lifted out of the
# script verbatim and run against a scratch bare origin and clone; the sync
# itself is the clone's own scripts/self-sync.sh, as on a real Mac.
#
#   bash test/bootstrap/clone-resync.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BS="$W/scripts/bootstrap.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }

lift() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$BS"; }
{
  echo 'say() { printf "%s\n" "$*"; }; hdr() { printf "== %s ==\n" "$*"; }'
  echo 'ok() { printf "  [done] %s\n" "$*"; }'
  for f in git_c checkout_ref sync_clone flake_bundle await_bundle materialise clone_from step_clone; do lift "$f"; done
} > "$T/lib.sh"
for f in git_c checkout_ref sync_clone step_clone; do
  grep -q "^$f() {" "$T/lib.sh" && ok "lifted $f" || bad "lifted $f"
done

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }

# An origin carrying the real self-sync.sh and the lib it sources.
SEED="$T/seed"; mkdir -p "$SEED/scripts/lib"
cp "$W/scripts/self-sync.sh" "$SEED/scripts/"
cp "$W/scripts/lib/proc.sh" "$SEED/scripts/lib/"
echo 1 > "$SEED/pin"
g -C "$SEED" init -q && g -C "$SEED" add -A && g -C "$SEED" commit -qm one
g clone -q --bare "$SEED" "$T/origin.git"
g -C "$SEED" remote add origin "$T/origin.git"

push_fix() {   # a new commit on origin/main, as the fix landing upstream
  echo "$1" > "$SEED/pin"; g -C "$SEED" commit -qam "$1"; g -C "$SEED" push -q origin main
}
run_clone() {  # run_clone <ref>: step_clone against the scratch clone
  # shellcheck disable=SC2034  # read by the lifted functions
  ( REPO="$T/repo" REPO_URL="$T/origin.git" REF="$1"
    REPO_DIR=Github/repo ICLOUD_SYSTEM="$T/icloud/Documents/[90] System" SECRETS_GRACE=0
    # shellcheck source=/dev/null
    . "$T/lib.sh"; step_clone ) 2>&1
}
head_of() { git -C "$T/repo" rev-parse --short HEAD; }
origin_main() { git -C "$T/origin.git" rev-parse --short main; }

echo "== first run clones =="
out=$(run_clone "")
says "a fresh run clones" "$out" "cloned to"
is "the clone is at origin/main" "$(head_of)" "$(origin_main)"

echo "== a re-run after the fix landed fast-forwards =="
push_fix two
out=$(run_clone "")
says "the re-run says it fast-forwarded" "$out" "checkout: fast-forwarded main"
is "the clone is at the new origin/main" "$(head_of)" "$(origin_main)"
is "the fixed file is in the tree" "$(cat "$T/repo/pin")" "two"

echo "== a re-run with nothing new is a no-op =="
out=$(run_clone "")
says "it reports current" "$out" "main is current with origin/main"

echo "== local edits are never touched =="
push_fix three
echo local > "$T/repo/pin"
out=$(run_clone "")
says "a dirty tree is built as it is, with a warning" "$out" "tracked file(s) changed"
is "the edit survives" "$(cat "$T/repo/pin")" "local"
git -C "$T/repo" checkout -q -- pin

echo "== a diverged main is left alone =="
echo mine > "$T/repo/other"; git -C "$T/repo" add other
git -C "$T/repo" -c commit.gpgsign=false commit -qm mine
before=$(head_of)
out=$(run_clone "")
says "it says main has diverged" "$out" "diverged"
is "the local commit is still HEAD" "$(head_of)" "$before"
git -C "$T/repo" reset -q --hard origin/main

echo "== BOOTSTRAP_REF keeps its own path =="
push_fix four
git -C "$T/repo" fetch -q origin
git -C "$T/repo" reset -q --hard HEAD~1
out=$(run_clone main)
says "BOOTSTRAP_REF checks out the ref" "$out" "checked out main"
case "$out" in *"checkout: "*) bad "self-sync does not also run under BOOTSTRAP_REF" ;; *) ok "self-sync does not also run under BOOTSTRAP_REF" ;; esac
is "the ref's tip is checked out" "$(head_of)" "$(origin_main)"

echo
printf '%d pass, %d fail\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
