#!/usr/bin/env bash
# Offline contract for scripts/switch-warm.sh, against a stub `nix` and a stub
# model-brain (SWITCH_WARM_NIX, SWITCH_WARM_BRAIN): each warm-up runs the very
# command the switch would run later, is bounded, never runs twice at once,
# and --detach leaves the caller at once while the build finishes alone. The
# prebuild builds only a HEAD that differs from the rev the switch built in
# flake.lock alone, and only with /nix above the GC floor (a stub df,
# NIX_GC_DF, so the real disk never decides).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SUT="${SWITCH_WARM_SUT:-$W/scripts/switch-warm.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }
wait_for() {   # wait_for <file> <pattern> <secs>
  local n=0
  while [ "$n" -lt $(( $3 * 10 )) ]; do
    grep -q "$2" "$1" 2>/dev/null && return 0
    sleep 0.1; n=$((n + 1))
  done
  return 1
}

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/repo" "$T/home"
echo '{ outputs = _: { }; }' >"$T/repo/flake.nix"
export HOME="$T/home" SWITCH_WARM_DIR="$T/state"
g() { git -C "$T/repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g init -q && g add flake.nix && g commit -qm init || { echo "could not make the scratch git repo"; exit 1; }
# BUILT is the rev the switch built; HEAD is its relock commit on top.
BUILT="$(g rev-parse HEAD)"
echo '{ "version": 7 }' >"$T/repo/flake.lock"
g add flake.lock && g commit -qm relock || { echo "could not make the relock commit"; exit 1; }
# 20 GiB free unless a case says otherwise (df -k prints KiB).
cat >"$T/df" <<'STUB'
#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
[ "${DF_KB:-}" = none ] && exit 1
echo "/dev/disk3s7 100000000 1 ${DF_KB:-20971520} 1% /nix"
STUB
chmod +x "$T/df"
export NIX_GC_DF="$T/df"

# --- brain -------------------------------------------------------------------
cat >"$T/brain.sh" <<'STUB'
printf '%s|%s|%s\n' "$*" "$PATH" "${CLAUDE_CONFIG_DIR-unset}" >>"$BRAIN_LOG"
[ "$1" = claude-bound ] && { echo "${BRAIN_BOUND:-}"; exit 0; }
sleep "${BRAIN_SLEEP:-0}"
echo '{"model":"x"}'
STUB
export SWITCH_WARM_BRAIN="$T/brain.sh" BRAIN_LOG="$T/brain.calls"
CLAUDE_CONFIG_DIR="$T/home/.claude-personal" bash "$SUT" brain; rc=$?
is "brain exits with model-brain's status" "$rc" "0"
call="$(grep '^claude-settings|' "$T/brain.calls")"
has "brain asks for exactly what claudeSettingsBase asks for" "$call" "claude-settings|"
has "brain puts ~/.local/bin on PATH, as activation does" "$call" "$HOME/.local/bin"
has "brain drops an inherited CLAUDE_CONFIG_DIR, as activation has none" "$call" "|unset"
has "brain asks model-brain for its worst case first" "$(head -1 "$T/brain.calls")" "claude-bound|"
s=$SECONDS
BRAIN_SLEEP=30 SWITCH_WARM_BRAIN_TIMEOUT=1 bash "$SUT" brain; rc=$?
took=$((SECONDS - s))
is "a hung probe is cut at the bound (124)" "$rc" "124"
if [ "$took" -le 4 ]; then ok "and quickly (${took}s)"; else bad "and quickly (${took}s)"; fi
s=$SECONDS
BRAIN_SLEEP=30 BRAIN_BOUND=1 bash "$SUT" brain; rc=$?
took=$((SECONDS - s))
is "with no bound set, model-brain's claude-bound is the bound" "$rc" "124"
if [ "$took" -le 4 ]; then ok "and it holds (${took}s)"; else bad "and it holds (${took}s)"; fi

# --- prebuild ----------------------------------------------------------------
cat >"$T/nix" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "$*" "$PWD" >>"$NIX_LOG"
[ -z "${NIX_TTY:-}" ] || ps -o tt= -p $$ >"$NIX_TTY"
sleep "${NIX_SLEEP:-0}"
echo "built (stub)"
exit "${NIX_RC:-0}"
STUB
chmod +x "$T/nix"
export SWITCH_WARM_NIX="$T/nix" NIX_LOG="$T/nix.calls"

bash "$SUT" prebuild "$T/repo" my-host "$BUILT" >/dev/null; rc=$?
is "prebuild exits 0 on a good build" "$rc" "0"
is "prebuild runs the switch's own build in the repo, rooted by its own out-link" "$(cat "$T/nix.calls")" \
  "build --out-link $T/state/prebuild-result .#darwinConfigurations.my-host.system|$T/repo"
has "prebuild logs the outcome" "$(cat "$T/state/prebuild.log")" "prebuild my-host of $T/repo: rc=0"
has "prebuild keeps the build's own output" "$(cat "$T/state/prebuild.log")" "built (stub)"

NIX_RC=1 bash "$SUT" prebuild "$T/repo" my-host "$BUILT"; rc=$?
is "a failed build is reported in the status" "$rc" "1"

# A tree edited after the caller's check is not built.
: >"$T/nix.calls"
echo '# edit' >>"$T/repo/flake.nix"
bash "$SUT" prebuild "$T/repo" my-host "$BUILT" >/dev/null; rc=$?
is "a dirty tree exits 0" "$rc" "0"
is "and builds nothing" "$(wc -l <"$T/nix.calls" | tr -d ' ')" "0"
has "and logs why" "$(tail -1 "$T/state/prebuild.log")" "skipped, the tree is not clean"
g checkout -q -- flake.nix
echo scratch >"$T/repo/untracked.txt"
bash "$SUT" prebuild "$T/repo" my-host "$BUILT" >/dev/null
is "an untracked file (not in the flake) does not stop it" "$(wc -l <"$T/nix.calls" | tr -d ' ')" "1"
rm -f "$T/repo/untracked.txt"

# Only the build this is for: HEAD moved by flake.lock alone.
: >"$T/nix.calls"
out="$(bash "$SUT" prebuild "$T/repo" my-host "$(g rev-parse HEAD)")"; rc=$?
is "HEAD still at the built rev: exit 0" "$rc" "0"
has "and says why on the switch's output" "$out" "not prebuilding my-host: HEAD is still the rev the switch built"
echo 'code' >"$T/repo/module.nix"; g add module.nix && g commit -qm "code from origin"
out="$(bash "$SUT" prebuild "$T/repo" my-host "$BUILT")"; rc=$?
is "a HEAD that brings code as well as the lock: exit 0" "$rc" "0"
is "and builds nothing" "$(wc -l <"$T/nix.calls" | tr -d ' ')" "0"
has "and says why" "$out" "HEAD changes more than flake.lock since ${BUILT:0:12}"
has "in the log too" "$(tail -1 "$T/state/prebuild.log")" "skipped, HEAD changes more than flake.lock"
g reset -q --hard HEAD~1

# Only with /nix above the floor lib/nix-gc.sh keeps (10 GiB).
out="$(DF_KB=5242880 bash "$SUT" prebuild "$T/repo" my-host "$BUILT")"; rc=$?
is "/nix under the floor: exit 0" "$rc" "0"
is "and builds nothing" "$(wc -l <"$T/nix.calls" | tr -d ' ')" "0"
has "and names both numbers" "$out" "5.0 GiB free on /nix, under the 10.0 GiB floor"
has "in the log too" "$(tail -1 "$T/state/prebuild.log")" "skipped, 5.0 GiB free on /nix, under the 10.0 GiB floor"
out="$(DF_KB=none bash "$SUT" prebuild "$T/repo" my-host "$BUILT")"
is "free space unknown: builds nothing" "$(wc -l <"$T/nix.calls" | tr -d ' ')" "0"
has "and says so" "$out" "free space on /nix is unknown"
out="$(DF_KB=5242880 bash "$SUT" prebuild --detach "$T/repo" my-host "$BUILT")"
has "--detach checks before it detaches" "$out" "under the 10.0 GiB floor"
hasnt "and starts no background build" "$out" "in the background"

# One at a time.
: >"$T/nix.calls"
NIX_SLEEP=3 bash "$SUT" prebuild "$T/repo" my-host "$BUILT" >/dev/null & first=$!
wait_for "$T/nix.calls" my-host 5 || true
out="$(bash "$SUT" prebuild "$T/repo" my-host "$BUILT")"
has "a second prebuild while one runs does not start another" "$out" "already running"
wait "$first"
is "only one build ran" "$(wc -l <"$T/nix.calls" | tr -d ' ')" "1"

# --detach returns at once; the build finishes on its own (2-4 s: the bound
# polls every 2 s). The log starts empty, so the wait below cannot match the
# 3 s build above.
: >"$T/nix.calls"; : >"$T/state/prebuild.log"
s=$SECONDS
out="$(NIX_SLEEP=2 bash "$SUT" prebuild --detach "$T/repo" my-host "$BUILT")"
took=$((SECONDS - s))
if [ "$took" -le 1 ]; then ok "--detach returns at once (${took}s)"; else bad "--detach returns at once (${took}s)"; fi
has "--detach says where the log is" "$out" "prebuild.log"
if wait_for "$T/state/prebuild.log" "rc=0 in [0-9]*s" 10; then ok "the detached build completed and logged"; else bad "the detached build completed and logged"; fi

# --detach drops the terminal too: sudo's ticket from the switch's root block
# is per tty (review round 2, L3). `script` gives the caller a pty, and the
# caller stays until the build has looked: when it exits, its session loses
# the terminal and every process in it would read "??" anyway.
rm -f "$T/nix.tty" "$T/caller.tty"; : >"$T/state/prebuild.log"
NIX_TTY="$T/nix.tty" script -q /dev/null bash -c 'ps -o tt= -p $$ >"$1"; bash "$2" prebuild --detach "$3" my-host "$4" >/dev/null
  n=0; while [ ! -s "$5" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done' \
  _ "$T/caller.tty" "$SUT" "$T/repo" "$BUILT" "$T/nix.tty" </dev/null >/dev/null 2>&1
caller_tty="$(tr -d ' ' <"$T/caller.tty" 2>/dev/null)"
case "$caller_tty" in ''|'??') bad "script gave the caller no terminal ('$caller_tty'), so this proves nothing" ;;
  *) ok "the caller has a terminal ($caller_tty)" ;; esac
is "the detached build has none" "$(tr -d ' ' <"$T/nix.tty" 2>/dev/null)" "??"
wait_for "$T/state/prebuild.log" "rc=0 in [0-9]*s" 10 || true

# Arguments are checked before anything runs.
bash "$SUT" prebuild "$T/repo" 'bad host;rm' "$BUILT" >/dev/null 2>&1; is "a host name with shell characters is refused" "$?" "2"
bash "$SUT" prebuild "$T/home" my-host "$BUILT" >/dev/null 2>&1; is "a directory without flake.nix is refused" "$?" "2"
bash "$SUT" prebuild "$T/repo" my-host --output=x >/dev/null 2>&1; is "a built rev that is not a commit id is refused" "$?" "2"
bash "$SUT" prebuild "$T/repo" my-host >/dev/null 2>&1; is "a missing built rev is refused" "$?" "2"
bash "$SUT" nonsense >/dev/null 2>&1; is "an unknown subcommand is refused" "$?" "2"

# The detach's perl one-liner, lifted from the real script (#207): setsid
# fails (EPERM) for a caller that is already a process group leader, and the
# command must then still start. Measured 2026-12-20: the perl macOS ships
# reports that failure as -1, not undef, so the `//` fallback never fires;
# that is harmless, since a failing caller already leads its own group, and
# what this pins is that the command runs for both callers: an ordinary one
# (a background job of this shell, never a leader) and a leader.
prog="$(sed -n "s#^.*/usr/bin/perl -e '\\(use POSIX.*\\)' .*#\\1#p" "$SUT" | head -n 1)"
case "$prog" in *"POSIX::setsid() // setpgrp(0, 0)"*) ok "lifted the detach one-liner from the script" ;;
  *) bad "could not lift the detach one-liner from the script (got '$prog')" ;; esac
probe='echo "ran $$ $(ps -o pgid= -p $$ | tr -d " ")"'
out="$(/usr/bin/perl -e "$prog" sh -c "$probe" 2>&1)"
set -- $out
is "an ordinary caller: the command runs, leading a group of its own" "$1 $2" "ran $3"
# A leader: the outer perl leads its group and execs into the one-liner, so
# the same pid reaches it as a group leader.
is "fixture: setsid alone fails for a group leader" \
  "$(/usr/bin/perl -MPOSIX -e 'setpgrp(0, 0); my $s = POSIX::setsid(); print defined($s) && $s != -1 ? "worked" : "failed"')" "failed"
out="$(/usr/bin/perl -e 'setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127' /usr/bin/perl -e "$prog" sh -c "$probe" 2>&1)"
set -- $out
is "a group leader: the fallback still runs the command" "$1 $2" "ran $3"

echo
echo "switch-warm: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
