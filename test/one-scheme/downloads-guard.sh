#!/usr/bin/env bash
# downloads-to-drive must refuse, loudly, when it cannot make its plan file.
# An empty $PLAN once left every `: > "$PLAN"`, `done < "$PLAN"` and `grep -c
# ... "$PLAN"` failing with "line N: : No such file or directory" (the
# signature in downloads-sweep.launchd.log) while the sweep moved nothing and
# said nothing. What made mktemp fail that day was not reproduced, so this
# pins the guard, not a cause: whatever the reason, the pass stops and the
# log carries mktemp's own words.
# DOWNLOADS_MKTEMP stands in for the mktemp binary so both failure shapes
# (a non-zero exit, and a zero exit with an empty answer) can be produced in
# scratch. No cloud is touched: every source and the destination are
# env-overridden under a scratch HOME.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DL="$W/scripts/downloads-to-drive.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# A launchd-like world: nothing from the caller's environment but HOME and the
# system PATH.
world() {   # world <name>: a fresh scratch tree with one settled file in the inbox
  local w="$T/$1"
  mkdir -p "$w/inbox" "$w/desktop" "$w/drive/Downloads" "$w/home"
  : > "$w/inbox/report.pdf"
  touch -t 202601010000 "$w/inbox/report.pdf"
}
run() {     # run <name> <mode> [VAR=value ...]: the script under that world
  local w="$T/$1" mode="$2"; shift 2
  /usr/bin/env -i HOME="$w/home" PATH=/usr/bin:/bin:/usr/sbin:/sbin "$@" \
    DOWNLOADS_INBOX="$w/inbox" DOWNLOADS_DESKTOP_DIR="$w/desktop" DOWNLOADS_ICLOUD_FILING=0 \
    DOWNLOADS_DRIVE_DIR="$w/drive/Downloads" SC_PATHS_ENV=/nonexistent \
    /bin/bash "$DL" "$mode" > "$w/out" 2> "$w/err"
}

# the two stand-ins for a mktemp that cannot make the file
printf '#!/bin/sh\necho "mktemp: too few X'"'"'s in template" >&2\nexit 1\n' > "$T/mktemp-fails"
printf '#!/bin/sh\nexit 0\n' > "$T/mktemp-empty"
chmod +x "$T/mktemp-fails" "$T/mktemp-empty"

echo "================ control: a working mktemp sweeps the file ================"
world ctl
run ctl --sweep
is "the sweep exits 0" "$?" "0"
is "report.pdf reached the Drive folder" "$(ls "$T/ctl/drive/Downloads")" "report.pdf"
is "the log has no complaint" "$(grep -c 'plan file' "$T/ctl/home/.cache/system-config/downloads-sweep.log")" "0"

for stub in mktemp-fails mktemp-empty; do
  echo
  echo "================ $stub, the agent's mode (--sweep) ================"
  world "$stub-sweep"
  run "$stub-sweep" --sweep DOWNLOADS_MKTEMP="$T/$stub"
  is "the agent still exits 0 (launchd must not respawn-loop on it)" "$?" "0"
  is "nothing is moved" "$(ls "$T/$stub-sweep/inbox")" "report.pdf"
  if grep -q 'could not create its plan file' "$T/$stub-sweep/home/.cache/system-config/downloads-sweep.log" 2>/dev/null
  then ok "the log says why the sweep did nothing"; else bad "no 'could not create its plan file' line in the log"; fi
  # The lock is a symlink to a bare pid, which never resolves: `-e` alone is
  # false for a leaked lock too, so `-L` is the half that can fail.
  L="$T/$stub-sweep/home/.cache/system-config/downloads-sweep.lock"
  if [ ! -e "$L" ] && [ ! -L "$L" ]
  then ok "the single-flight lock is released"; else bad "the lock was left behind"; fi
  case "$stub" in mktemp-fails) said="too few X's" ;; *) said="said 'nothing'" ;; esac
  if grep -qF "$said" "$T/$stub-sweep/home/.cache/system-config/downloads-sweep.log" 2>/dev/null
  then ok "the log carries mktemp's own words ($said)"; else bad "mktemp's words ($said) are not in the log"; fi
  is "no 'No such file' noise from an empty path" "$(grep -c 'No such file' "$T/$stub-sweep/err")" "0"

  echo
  echo "================ $stub, a human's --apply ================"
  world "$stub-apply"
  run "$stub-apply" --apply DOWNLOADS_MKTEMP="$T/$stub"
  is "--apply exits 1" "$?" "1"
  if grep -q 'could not create its plan file' "$T/$stub-apply/out"
  then ok "--apply says why on the terminal"; else bad "no explanation on stdout"; fi
  is "nothing is moved" "$(ls "$T/$stub-apply/inbox")" "report.pdf"
done

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
