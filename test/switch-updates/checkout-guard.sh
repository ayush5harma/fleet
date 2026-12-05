#!/usr/bin/env bash
# Which checkout nix-switch will run, and what its root block runs (security
# review r3, M2 and M3, 2026-12-05):
#
#   * a checkout that is NOT a worktree of the declared clone (SC_SYSTEM_REPO)
#     is refused with exit 2 before any of its code runs, unless
#     --this-checkout says so; a worktree of the declared clone, a
#     subdirectory of one, and a directory outside any checkout are taken as
#     before; with no declared clone (a fresh Mac) the checkout is taken;
#   * the root block's preflight is the closure's own /nix/store copy, never
#     the checkout's user-writable scripts/etc-preflight.sh.
#
# Scratch git repositories stand in for the clone, its worktree and a fork;
# each carries a stub scripts/nix-switch.sh that only names itself, so the
# driver's re-exec into "the checkout's own driver" shows which checkout was
# chosen. No real switch, no sudo, no network; the real
# /run/current-system/activate is only read.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

G=(git -c user.name=test -c user.email=owner@example.com -c init.defaultBranch=main -c commit.gpgsign=false)
mkrepo() {   # mkrepo <dir>: a repository that looks like this one, with a stub driver
  mkdir -p "$1/hosts/common" "$1/scripts"
  : >"$1/flake.nix"; : >"$1/hosts/common/.keep"
  cat >"$1/scripts/nix-switch.sh" <<'STUB'
#!/usr/bin/env bash
echo "DRIVER $(cd "$(dirname "$0")/.." && pwd -P) $*"
STUB
  "${G[@]}" -C "$1" init -q && "${G[@]}" -C "$1" add -A && "${G[@]}" -C "$1" commit -qm init
}
mkrepo "$T/clone"
"${G[@]}" -C "$T/clone" worktree add -q "$T/wt" -b task 2>/dev/null
mkrepo "$T/fork"
mkdir -p "$T/fork/sub" "$T/plain" "$T/home"
printf 'SC_SYSTEM_REPO=%s\n' "$T/clone" >"$T/paths.env"
: >"$T/empty.env"
CLONE=$(cd "$T/clone" && pwd -P); WT=$(cd "$T/wt" && pwd -P); FORK=$(cd "$T/fork" && pwd -P)

run() {   # run <dir> <paths.env> [args]: the real driver, started from <dir>
  local d="$1" env="$2"; shift 2
  (cd "$d" && env -u SC_SYSTEM_REPO -u SC_SWITCH_EXEC HOME="$T/home" SC_PATHS_ENV="$env" bash "$NS" "$@" 2>&1)
}

echo "================ 1. a foreign checkout is refused =========================="
out=$(run "$T/fork" "$T/paths.env" --dry-run); rc=$?
is     "exit 2"                                  "$rc" 2
says   "it names the declared clone"             "$out" "is not a worktree of the declared clone"
says   "it names the flag"                       "$out" "nix-switch --this-checkout"
saysnt "none of the fork's code ran"             "$out" "DRIVER"
out=$(run "$T/fork/sub" "$T/paths.env" --dry-run); rc=$?
is     "from a subdirectory too"                 "$rc" 2

echo "================ 2. --this-checkout takes it =============================="
out=$(run "$T/fork" "$T/paths.env" --this-checkout --dry-run); rc=$?
says   "the fork's driver runs"                  "$out" "DRIVER $FORK --this-checkout --dry-run"

echo "================ 3. the declared clone's worktrees are taken as before ======"
out=$(run "$T/wt" "$T/paths.env" --dry-run)
says   "a worktree's own driver runs"            "$out" "DRIVER $WT --dry-run"
out=$(run "$T/clone" "$T/paths.env" --dry-run)
says   "the clone itself"                        "$out" "DRIVER $CLONE --dry-run"
out=$(run "$T/plain" "$T/paths.env" --dry-run)
says   "outside any checkout: the declared clone" "$out" "DRIVER $CLONE --dry-run"

echo "================ 4. nothing declared yet (a fresh Mac) ====================="
out=$(run "$T/fork" "$T/empty.env" --dry-run)
says   "the checkout is taken"                   "$out" "DRIVER $FORK --dry-run"

echo "================ 5. the root block's preflight is the store copy ==========="
# shellcheck disable=SC1090  # the function, lifted from the driver
. <(awk '/^store_preflight\(\) \{/,/^\}/' "$NS")
mkdir -p "$T/sys"
printf '#!/bin/sh\nbash %s/scripts/etc-preflight.sh\n' "$W" >"$T/sys/activate"
is     "a checkout path in activate is not taken" "$(store_preflight "$T/sys")" ""
printf 'bash /nix/store/%s-source/scripts/etc-preflight.sh\n' "$(printf 'a%.0s' {1..32})" >"$T/sys/activate"
is     "a store path that does not exist is not taken" "$(store_preflight "$T/sys")" ""
if [ -r /run/current-system/activate ] && grep -q '/scripts/etc-preflight\.sh' /run/current-system/activate; then
  p=$(store_preflight /run/current-system)
  case "$p" in /nix/store/*/scripts/etc-preflight.sh) ok "this Mac's closure names its store copy" ;; *) bad "this Mac's closure names its store copy (got '$p')" ;; esac
else
  echo "  SKIP  this Mac's closure: no activate script naming etc-preflight"
fi
body=$(awk '/^write_root_block\(\) \{/,/^\}/' "$NS")
saysnt "the root block never runs the checkout's preflight" "$body" 'REPO/scripts/etc-preflight.sh'
grant=$(grep -F 'zz-nix-switch-once.new' "$NS")
says   "the one-shot grant is checked by visudo before it is used" "$grant" "visudo -cqf /etc/sudoers.d/.zz-nix-switch-once.new"
says   "and expires on its own"                  "$(grep -F 'NOPASSWD: /bin/bash $block' "$NS")" 'NOTAFTER=$notafter'

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
