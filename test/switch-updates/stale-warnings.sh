#!/usr/bin/env bash
# What a `nix-switch --no-update` run says about being behind. A Mac switched
# only with --no-update was observed on 2026-12-22 a Determinate Nix release
# behind, with no line saying so. The summary carries two warnings, and only on
# --no-update: the nixpkgs pin last moved more than 7 days ago, and a newer
# release is named by `determinate-nixd version`. SC_SWITCH_STALE_DAYS changes
# the days; 0 turns both off.
#
# The first half drives scripts/lib/switch-stale.sh alone; the second runs the
# real nix-switch against a scratch checkout whose build fails (no system in
# the flake), so the summary is drawn and nothing is ever activated. Offline:
# determinate-nixd is a stub (NIX_SWITCH_DETERMINATE_NIXD), sudo is the fake
# one, and no paths.env of this Mac is read. Every "says nothing" case has a
# twin that warns, so a check that never fires cannot pass.
#
# shellcheck disable=SC1090,SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$T"
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

# commit_days_ago <repo> <days> <message>: commit what is staged, dated <days>
# days and one minute back.
commit_days_ago() {
  local when; when="$(( $(date +%s) - $2 * 86400 - 60 )) +0000"
  GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git -C "$1" commit -q -m "$3"
}
# write_lock <dir> <nixpkgs rev> <other input's rev>
write_lock() {
  printf '{"nodes":{"nixpkgs":{"locked":{"rev":"%s"}},"other":{"locked":{"rev":"%s"}},"root":{"inputs":{"nixpkgs":"nixpkgs","other":"other"}}},"root":"root","version":7}\n' \
    "$2" "$3" >"$1/flake.lock"
}
PIN_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa PIN_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
# lock_repo <dir> <days>: a checkout whose nixpkgs pin was committed then.
lock_repo() {
  git init -q --initial-branch=main "$1"
  write_lock "$1" "$PIN_A" 1111
  git -C "$1" add flake.lock
  commit_days_ago "$1" "$2" lock
}
# touched_days_ago <file> <days>: set its modification time.
touched_days_ago() {
  touch -m -t "$(date -r "$(( $(date +%s) - $2 * 86400 - 60 ))" +%Y%m%d%H%M.%S)" "$1"
}
# nixd <name> <installed> <latest> [body]: a determinate-nixd that answers
# `version` in the shape 3.24.3 printed on 2026-12-22, then runs <body>.
nixd() {
  local f="$T/$1"
  {
    printf '#!/bin/sh\necho "$*" >>"%s.calls"\n' "$f"
    printf 'echo "Determinate Nixd daemon version: %s"\n' "$2"
    printf 'echo "Determinate Nixd client version: %s"\n' "$2"
    [ -z "$3" ] || printf 'echo "Latest version: %s"\n' "$3"
    printf '%s\n' "${4:-exit 0}"
  } >"$f"
  chmod +x "$f"; printf '%s' "$f"
}

# unit <function> <arg...>: what it put in the summary's warnings.
unit() {
  local d; d="$(mktemp -d "$T/sum.XXXXXX")"
  (
    SUM_DIR="$d" TMPDIR="$T"
    . "$W/scripts/lib/switch-ui.sh"; . "$W/scripts/lib/proc.sh"; . "$W/scripts/lib/switch-stale.sh"
    "$@"
  ) 2>&1
  cat "$d/warnings" 2>/dev/null
}

echo "================ 1. the age of the nixpkgs pin ==========================="
MOVED="the nixpkgs pin in flake.lock last moved"
lock_repo "$T/old" 30
is "30 days: a warning"      "$(unit stale_lock_warning "$T/old")" "$MOVED 30 days ago; a plain nix-switch updates it"
lock_repo "$T/eight" 8
says "8 days: a warning"     "$(unit stale_lock_warning "$T/eight")" "8 days ago"
lock_repo "$T/seven" 7
is "7 days: nothing"         "$(unit stale_lock_warning "$T/seven")" ""
lock_repo "$T/fresh" 0
is "today: nothing"          "$(unit stale_lock_warning "$T/fresh")" ""
printf 'x\n' >"$T/old/other"; git -C "$T/old" add other; git -C "$T/old" commit -q -m other
says "a later commit of another file does not hide it" "$(unit stale_lock_warning "$T/old")" "30 days ago"
lock_repo "$T/oneinput" 30
write_lock "$T/oneinput" "$PIN_A" 2222
git -C "$T/oneinput" commit -q -m "another input alone" flake.lock
says "a one-input relock does not reset the age" "$(unit stale_lock_warning "$T/oneinput")" "30 days ago"
write_lock "$T/oneinput" "$PIN_B" 2222
git -C "$T/oneinput" commit -q -m "nixpkgs moved" flake.lock
is "a relock that moves nixpkgs does" "$(unit stale_lock_warning "$T/oneinput")" ""
lock_repo "$T/dirty" 30
write_lock "$T/dirty" "$PIN_A" 3333; touched_days_ago "$T/dirty/flake.lock" 12
says "an uncommitted relock: the file's own age" "$(unit stale_lock_warning "$T/dirty")" "12 days ago"
write_lock "$T/dirty" "$PIN_B" 3333
is "an uncommitted relock made today: nothing" "$(unit stale_lock_warning "$T/dirty")" ""
mkdir -p "$T/nogit"; cp "$T/old/flake.lock" "$T/nogit/"; touched_days_ago "$T/nogit/flake.lock" 30
is "no git history: nothing" "$(unit stale_lock_warning "$T/nogit")" ""
git init -q --initial-branch=main "$T/unborn"; cp "$T/nogit/flake.lock" "$T/unborn/"; touched_days_ago "$T/unborn/flake.lock" 30
git -C "$T/unborn" add flake.lock
is "a repository with no commit: nothing" "$(unit stale_lock_warning "$T/unborn")" ""
lock_repo "$T/days" 5
says "SC_SWITCH_STALE_DAYS lowers the line" "$(SC_SWITCH_STALE_DAYS=3 unit stale_lock_warning "$T/days")" "5 days ago"
is "and raises it"                    "$(SC_SWITCH_STALE_DAYS=40 unit stale_lock_warning "$T/old")" ""
is "0 turns the lock line off"        "$(SC_SWITCH_STALE_DAYS=0 unit stale_lock_warning "$T/old")" ""
says "what is not a number means 7"   "$(SC_SWITCH_STALE_DAYS=soon unit stale_lock_warning "$T/old")" "30 days ago"

echo "================ 2. the Determinate Nix release =========================="
up() { NIX_SWITCH_DETERMINATE_NIXD="$1" unit stale_nix_warning; }
is "a newer release: both versions and the way" "$(up "$(nixd newer 3.24.3 3.25.0)")" \
  "Determinate Nix 3.24.3 is installed and 3.25.0 is out; a plain nix-switch upgrades it"
is "it asked for the version and nothing else"  "$(cat "$T/newer.calls")" "version"
says "compared as numbers, not text"            "$(up "$(nixd tens 3.9.0 3.10.0)")" "3.10.0 is out"
is "the same release: nothing"                  "$(up "$(nixd same 3.25.0 3.25.0)")" ""
is "installed past the advised one: nothing"    "$(up "$(nixd ahead 3.25.1 3.25.0)")" ""
is "offline, no latest line: nothing"           "$(up "$(nixd offline 3.24.3 '')")" ""
is "a failing query: nothing"                   "$(up "$(nixd failing 3.24.3 3.25.0 'exit 1')")" ""
is "no determinate-nixd there: nothing"         "$(up "$T/absent")" ""
is "SC_SWITCH_STALE_DAYS=0 turns this line off too" "$(SC_SWITCH_STALE_DAYS=0 up "$(nixd off 3.24.3 3.25.0)")" ""
is "and does not ask"                           "$(cat "$T/off.calls" 2>/dev/null)" ""
# Exit 0 with neither version readable: a changed format would otherwise end
# the check for good with nothing to show it.
NOTUNDERSTOOD="determinate-nixd version: output not understood, so its release was not checked"
is "exit 0, neither version readable: says so"  "$(up "$(nixd v326 v3.26.0 v3.27.0)")" "$NOTUNDERSTOOD"
is "the same output with a failing exit: nothing" "$(up "$(nixd v326f v3.26.0 v3.27.0 'exit 1')")" ""
# The whole answer is printed before the hang, so only the bound and the exit
# status can keep it out of the summary.
start=$SECONDS
out="$(up "$(nixd hang 3.24.3 3.25.0 'sleep 60')")"
took=$((SECONDS - start))
is "a hanging query: nothing" "$out" ""
if [ "$took" -ge 4 ] && [ "$took" -le 20 ]; then ok "cut at the 5 s bound (${took}s)"; else bad "the hanging query took ${took}s, want about 5"; fi

echo "================ 3. through the real nix-switch =========================="
NIXBIN="$(command -v nix || echo /nix/var/nix/profiles/default/bin/nix)"
if [ ! -x "$NIXBIN" ]; then
  echo "  SKIP  nix is not on PATH -- the whole-run half needs it"
  printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
  [ "$FAIL" -eq 0 ] && exit 77
  exit 1
fi
R="$T/repo"; mkdir -p "$R/hosts/common" "$R/scripts/lib" "$T/home"
cp "$W"/scripts/lib/*.sh "$R/scripts/lib/"
cp "$W/scripts/etc-preflight.sh" "$R/scripts/"
printf '{ outputs = _: { }; }\n' >"$R/flake.nix"
lock_repo "$R" 30
git -C "$R" add -A; git -C "$R" commit -q -m base
printf 'SC_SYSTEM_REPO=%q\nSC_HOST=testhost\n' "$R" >"$T/paths.env"
printf 'min-free = 0\n' >"$T/nix.conf"
STUB="$(nixd switch 3.24.3 3.25.0)"
# `nix flake update` is a recorder: the plain run reaches it, and no suite of
# this change runs the real one. Every other nix call is the real one.
switch_() {
  (export NIXBIN UPDLOG="$T/flake.updates"
   nix() { if [ "${1:-} ${2:-}" = "flake update" ]; then echo update >>"$UPDLOG"; else "$NIXBIN" "$@"; fi; }
   export -f nix
   cd "$R" && env -u SC_SYSTEM_REPO -u SC_HOST -u SC_SWITCH_EXEC -u SC_SWITCH_SYNCED \
    HOME="$T/home" SC_PATHS_ENV="$T/paths.env" SC_CACHE_PUSH_ENV="$T/none" NIX_SWITCH_DAEMON_CONF="$T/nix.conf" \
    NIX_SWITCH_SUDO="$W/test/switch-updates/fixtures/fake-sudo" NIX_GC_FLOOR_BYTES=0 \
    NIX_SWITCH_DETERMINATE_NIXD="$STUB" NIX_CONFIG="substituters =" bash "$NS" "$@" 2>&1 </dev/null)
}
summary() { printf '%s\n' "$1" | sed -n '/== Summary ==/,$p'; }

out="$(switch_ --no-update)"
says "--no-update: the summary is drawn"    "$out" "== Summary =="
says "--no-update: the lock's age is in it" "$(summary "$out")" "! $MOVED 30 days ago"
says "--no-update: the newer release is in it" "$(summary "$out")" "! Determinate Nix 3.24.3 is installed and 3.25.0 is out"
rm -f "$T/switch.calls"
out="$(switch_)"
says   "plain run: the summary is drawn"    "$out" "== Summary =="
is     "plain run: it did update (the stub)" "$(cat "$T/flake.updates" 2>/dev/null)" "update"
saysnt "plain run: nothing about the lock"  "$out" "pin in flake.lock"
saysnt "plain run: nothing about a release" "$out" "is out"
is     "plain run: the version is not even asked for" "$(cat "$T/switch.calls" 2>/dev/null)" ""
out="$(switch_ --no-update --dry-run)"
says "--dry-run previews"                   "$out" "dry run"
is   "--dry-run: the version is not asked for" "$(cat "$T/switch.calls" 2>/dev/null)" ""

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
