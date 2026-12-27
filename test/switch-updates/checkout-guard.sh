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
# chosen. No real switch, no sudo, no network, no read of the system profile.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; SKIPPED=0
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
# A closure whose activate names a store copy that EXISTS (any source tree in
# the store will do; the real system profile is never read, 2026-12-13).
real_pf=""
for f in /nix/store/????????????????????????????????-*/scripts/etc-preflight.sh; do
  [ -f "$f" ] && { real_pf="$f"; break; }
done
if [ -n "$real_pf" ]; then
  printf 'bash %s\n' "$real_pf" >"$T/sys/activate"
  is "a closure naming an existing store copy yields it" "$(store_preflight "$T/sys")" "$real_pf"
else
  echo "  SKIP  no source tree in /nix/store carries scripts/etc-preflight.sh: the positive case did not run"; SKIPPED=1
fi
body=$(awk '/^write_root_block\(\) \{/,/^\}/' "$NS")
saysnt "the root block never runs the checkout's preflight" "$body" 'REPO/scripts/etc-preflight.sh'

echo "================ 6. the dialog's one-shot grant: its rule, its expiry, its check ==="
# The dialog path of run_root_block, run for real with stand-ins: a stub
# osascript that carries out the `do shell script` text it is given (the
# AppleScript string reassembled into shell, with the grant directory, the
# rule checker and root's install pointed at a scratch tree, because
# nix-switch.sh has no seam for them: a SC_SUDOERS_DIR and a SC_VISUDO would
# run the text as written), a stub rule checker that validates the rule's
# grammar, and the stub sudo of root-block-owned.sh. Nothing here is root and
# nothing touches the real system.
# shellcheck disable=SC2034,SC2178  # read by the functions lifted from nix-switch below (G was the git array: done with)
LOG="$T/switch.log" REPO="$T" HOST=test VERBOSE=1 RD='' R='' Y='' D='' G='' C='' B=''
# shellcheck disable=SC2034
STEP=0 TOTAL=5 ROOT_STEPS=2 UPDATE=0 GUI=0 SWITCH_ANCESTRY=''
# shellcheck disable=SC2034
ROOT_BLOCK="$T/user-block" SUDO="$T/sudo"; : >"$LOG"
DEST=/var/root/nix-switch-root.sh
SD="$T/grants"; GRANT="$SD/zz-nix-switch-once"; HIDDEN="$SD/.zz-nix-switch-once.new"
cat >"$SUDO" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>"$T/sudo.calls"
while [ "\${1:-}" = "-n" ] || [ "\${1:-}" = "-H" ]; do shift; done
case "\${1:-}" in
  /bin/bash) printf '%s\n' "\$2" >"$T/ran"; printf '@@ rc=0\n' ;;
  *) exit 64 ;;
esac
EOF
chmod +x "$SUDO"
# The stub checker: records whether the final grant file existed at the time of
# the check, and accepts only the rule this driver writes.
cat >"$T/checker" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >"$T/checker.calls"
[ -e "$GRANT" ] && echo final-existed >>"$T/checker.calls"
[ ! -e "$T/checker-refuses" ] || exit 1
f="\${2:?}"
grep -Eq '^[a-z_][a-z0-9_.-]* ALL=\(root\) NOTAFTER=[0-9]{14}Z NOPASSWD: /bin/bash /var/root/nix-switch-root\.sh\$' "\$f"
EOF
chmod +x "$T/checker"
awk '/^write_root_block\(\) \{/ {p=1} p {print} p && /^\}/ {exit}' "$NS" >"$T/fns2.sh"
awk '/^run_root_block\(\) \{/ {p=1} p {print} p && /^\}/ {exit}' "$NS" >>"$T/fns2.sh"
# shellcheck disable=SC1091
. "$T/fns2.sh"
render() { cat >>"$LOG"; }
sudo_auth() { return 0; }
sudo_keepalive_stop() { :; }
done_line() { :; }
need_gui() { [ "$GUI" -eq 1 ]; }
osascript() {
  local -a e=() av=()
  while [ $# -gt 0 ]; do
    if [ "$1" = "-e" ]; then e+=("$2"); shift 2; else av+=("$1"); shift; fi
  done
  printf '%s\n' "${av[@]}" >"$T/osa.argv"
  local line="" x cmd n
  for x in "${e[@]}"; do case "$x" in "do shell script "*) line="$x" ;; esac; done
  [ -n "$line" ] || return 1
  cmd="${line#do shell script \"}"; cmd="${cmd% with administrator privileges}"; cmd="${cmd%\"}"
  # (the block's own path, item 2, is the one argument moved into the scratch tree)
  for n in 1 2 3 4 5; do
    x="${av[$((n-1))]:-}"; [ "$n" -ne 2 ] || x="$T/root-copy"
    cmd="${cmd//\" & quoted form of item $n of argv & \"/$(printf '%q' "$x")}"
  done
  cmd="${cmd//\\\"/\"}"
  # Root's paths, moved into the scratch tree.
  cmd="${cmd//\/etc\/sudoers.d/$SD}"; cmd="${cmd//\/usr\/sbin\/visudo/$T/checker}"
  cmd="${cmd//\/usr\/bin\/install -m 0700 -o root -g wheel/\/usr\/bin\/install -m 0700}"
  cmd="${cmd//\/private\/tmp\/nix-switch-root.sh/$T/legacy-block}"
  printf '%s\n' "$cmd" >"$T/osa.cmd"
  sleep "${DIALOG_OPEN_FOR:-0}"   # the owner is away while the dialog is up
  bash -c "$cmd" 2>>"$LOG"
}
reset2() { rm -rf "$SD" "$T/sudo.calls" "$T/ran" "$T/root-copy" "$T/checker.calls" "$T/checker-refuses" "$T/osa.argv" "$T/osa.cmd" "$T/legacy-block"; mkdir -p "$SD"; : >"$LOG"; }

reset2; write_root_block /nix/store/fake-system
DIALOG_OPEN_FOR=3; opened="$(date -u +%s)"
GUI=1; run_root_block >/dev/null 2>&1; rc=$?; GUI=0
DIALOG_OPEN_FOR=0; after="$(date -u +%s)"
is   "the dialog run succeeds"                            "$rc" 0
rule="$(cat "$GRANT" 2>/dev/null)"
want_re="^$(id -un) ALL=\\(root\\) NOTAFTER=[0-9]{14}Z NOPASSWD: /bin/bash /var/root/nix-switch-root\\.sh\$"
if printf '%s\n' "$rule" | grep -Eq "$want_re"; then ok "the rule names this user, root, and exactly /bin/bash on the root-owned block"; else bad "the rule text is not the expected one: '$rule'"; fi
stamp="${rule#*NOTAFTER=}"; stamp="${stamp%% *}"
exp="$(date -u -j -f %Y%m%d%H%M%SZ "$stamp" +%s 2>/dev/null || echo 0)"
# Counted from the approval: a stamp taken before the dialog opened would be at
# most opened + 15 min, and this dialog was up for 3 s (2026-12-27).
if [ "$exp" -ge $((opened + 3 + 15*60)) ] && [ "$exp" -le $((after + 15*60)) ]; then ok "it expires 15 minutes after the approval, not after the dialog opened (NOTAFTER $stamp)"; else bad "NOTAFTER is not 15 minutes after the approval (got $stamp = $exp, dialog opened $opened, approved by $after)"; fi
is   "the rule is checked in its dotted file, not the final one" "$(head -1 "$T/checker.calls" | sed "s#$SD#SD#")" "-cqf SD/.zz-nix-switch-once.new"
saysnt "and the final grant did not yet exist when it was" "$(cat "$T/checker.calls")" "final-existed"
if [ -s "$GRANT" ] && [ ! -e "$HIDDEN" ]; then ok "the grant is moved into place only afterwards (no dotted leftover)"; else bad "grant missing or dotted file left behind"; fi
saysnt "and what is passed to the dialog carries no stamp of its own" "$(cat "$T/osa.argv")" "NOTAFTER=2"
is   "the block is then run through sudo, as the grant allows" "$(cat "$T/ran" 2>/dev/null)" "$DEST"

echo "-- a rule the check refuses never becomes the grant"
reset2; write_root_block /nix/store/fake-system
echo stale >"$GRANT"; : >"$T/checker-refuses"
GUI=1; run_root_block >/dev/null 2>&1; rc=$?; GUI=0
if [ "$rc" -ne 0 ]; then ok "the switch fails"; else bad "a refused rule did not fail the switch"; fi
if [ ! -e "$GRANT" ]; then ok "no grant is left (the stale one was cleared first, the new one never moved in)"; else bad "a grant file exists after the check refused: $(cat "$GRANT")"; fi
if [ ! -e "$T/ran" ]; then ok "and root ran nothing"; else bad "root ran after the dialog failed"; fi

echo "-- a block whose digest does not match gets no grant at all"
reset2; write_root_block /nix/store/fake-system
# shellcheck disable=SC2034  # read by run_root_block
ROOT_BLOCK_SHA="$(printf '0%.0s' {1..64})"
GUI=1; run_root_block >/dev/null 2>&1; rc=$?; GUI=0
if [ "$rc" -ne 0 ] && [ ! -e "$GRANT" ] && [ ! -e "$HIDDEN" ] && [ ! -e "$T/ran" ] && [ ! -e "$T/checker.calls" ]; then
  ok "refused before the rule check, no rule written, nothing run"
else bad "a mismatched block got as far as a grant or a run"; fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
[ "$SKIPPED" -eq 0 ] || exit 77
