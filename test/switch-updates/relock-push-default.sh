#!/usr/bin/env bash
# relock-commit does not publish by default (review, 2026-12-13): an adopter's
# first switch on a fork commits flake.lock locally and stops. Pushing needs
# SC_RELOCK_PUSH=1 in paths.env (or the environment) or --push, and --no-push
# beats both. Scratch repositories and a scratch bare origin; HOME and
# paths.env are scratch too, so nothing here reads this Mac's own.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RC="${RC_SCRIPT:-$W/scripts/relock-commit.sh}"   # RC_SCRIPT: another copy, to see the cases fail
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
mkdir -p "$T/home"

# mkrepo <name>: a repository on main with a bare origin it is level with and
# a flake.lock that has moved since.
mkrepo() {
  local d="$T/$1"
  git init -q --initial-branch=main "$d" >/dev/null 2>&1
  git -C "$d" config user.name Test; git -C "$d" config user.email test@example.invalid
  git -C "$d" config commit.gpgsign false
  printf '{ "nodes": { "root": {} }, "version": 7 }\n' > "$d/flake.lock"
  git -C "$d" add flake.lock; git -C "$d" commit -q -m base
  git init -q --bare "$T/$1.git" >/dev/null 2>&1
  git -C "$d" remote add origin "$T/$1.git"; git -C "$d" push -q origin main >/dev/null 2>&1
  printf '{ "nodes": { "root": {}, "moved": {} }, "version": 7 }\n' > "$d/flake.lock"
  printf '%s\n' "$d"
}
# run <repo> <paths.env content, or - for none> [env assignments before the command] -- [args]
go() {
  local d=$1 pe=$2; shift 2
  local envs=()
  while [ "$1" != "--" ]; do envs+=("$1"); shift; done; shift
  if [ "$pe" = - ]; then rm -f "$T/paths.env"; else printf '%s\n' "$pe" >"$T/paths.env"; fi
  env -u SC_RELOCK_PUSH ${envs[@]+"${envs[@]}"} HOME="$T/home" SC_PATHS_ENV="$T/paths.env" \
    bash "$RC" --repo "$d" "$@" 2>&1
}
origin_head() { git -C "$T/$1.git" rev-parse refs/heads/main; }
local_head()  { git -C "$T/$1" rev-parse HEAD; }
committed()   { [ "$(git -C "$T/$1" log -1 --format=%s)" != base ]; }

echo "== P1. no paths.env, no flags: committed locally, not pushed, and it says how to turn it on =="
d="$(mkrepo p1)"; base="$(origin_head p1)"
out="$(go "$d" - -- )"
committed p1 && ok "the relock is committed" || bad "no commit"
is "origin did not move" "$(origin_head p1)" "$base"
says "the line says how" "$out" "SC_RELOCK_PUSH=1 in paths.env or --push"

echo "== P2. SC_RELOCK_PUSH=1 in paths.env: pushed =="
d="$(mkrepo p2)"
out="$(go "$d" "SC_RELOCK_PUSH='1'" -- )"
is "origin has the relock" "$(origin_head p2)" "$(local_head p2)"
says "and it says so" "$out" "pushed to origin/main"

echo "== P3. SC_RELOCK_PUSH=0 in paths.env: not pushed =="
d="$(mkrepo p3)"; base="$(origin_head p3)"
go "$d" "SC_RELOCK_PUSH='0'" -- >/dev/null
is "origin did not move" "$(origin_head p3)" "$base"

echo "== P4. --push with nothing in paths.env: pushed =="
d="$(mkrepo p4)"
go "$d" - -- --push >/dev/null
is "origin has the relock" "$(origin_head p4)" "$(local_head p4)"

echo "== P5. --no-push beats paths.env and --push, in either order =="
d="$(mkrepo p5)"; base="$(origin_head p5)"
out="$(go "$d" "SC_RELOCK_PUSH='1'" -- --no-push)"
is "paths.env on, --no-push: origin did not move" "$(origin_head p5)" "$base"
says "named as --no-push" "$out" "not pushed (--no-push)"
d="$(mkrepo p5b)"; base="$(origin_head p5b)"
go "$d" - -- --push --no-push >/dev/null
is "--push --no-push: origin did not move" "$(origin_head p5b)" "$base"
d="$(mkrepo p5c)"; base="$(origin_head p5c)"
go "$d" - -- --no-push --push >/dev/null
is "--no-push --push: origin did not move" "$(origin_head p5c)" "$base"

echo "== P6. the environment wins over paths.env =="
d="$(mkrepo p6)"; base="$(origin_head p6)"
go "$d" "SC_RELOCK_PUSH='1'" SC_RELOCK_PUSH=0 -- >/dev/null
is "env 0 over file 1: origin did not move" "$(origin_head p6)" "$base"
d="$(mkrepo p6b)"
go "$d" "SC_RELOCK_PUSH='0'" SC_RELOCK_PUSH=1 -- >/dev/null
is "env 1 over file 0: pushed" "$(origin_head p6b)" "$(local_head p6b)"

echo "== P7. --dry-run reports the default truthfully =="
d="$(mkrepo p7)"
out="$(go "$d" - -- --dry-run)"
says "it would NOT push, and why" "$out" "would NOT push (pushing is off"
d="$(mkrepo p7b)"
out="$(go "$d" "SC_RELOCK_PUSH='1'" -- --dry-run)"
says "with it on, it would push" "$out" "would push it to origin/main"

echo "== P8. an unchanged lock does not retry an earlier unpushed relock by default =="
d="$(mkrepo p8)"
go "$d" - -- >/dev/null          # committed, not pushed
base="$(origin_head p8)"
out="$(go "$d" - -- )"
is "origin still did not move" "$(origin_head p8)" "$base"
go "$d" - -- --push >/dev/null
is "with --push the earlier relock goes out" "$(origin_head p8)" "$(local_head p8)"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
