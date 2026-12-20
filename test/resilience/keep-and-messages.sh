#!/usr/bin/env bash
# Two refusals in scripts/resilience-backup.sh (review, 2026-12-13), by running
# the real script in a scratch world:
#   1. RESILIENCE_KEEP must be an integer of at least 1, checked before
#      anything is written: 0 used to prune every snapshot, the one this run
#      had just written included.
#   2. `--messages` finds messages-backup.sh the way the other scripts find the
#      checkout (the environment, then paths.env) and says so in one line when
#      neither knows; it used to exec "/scripts/messages-backup.sh" (exit 127).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RB="${RB_SCRIPT:-$W/scripts/resilience-backup.sh}"   # RB_SCRIPT: another copy, to see the cases fail
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

# A Mac with a Drive of its own, a hive and two old snapshots.
DRIVE="$T/drive/My Drive"
mkdir -p "$DRIVE/[01] Work/[06] Claude Hive/memory" "$DRIVE/[04] Backups/[01] Git WIP" "$T/home"
printf 'one\n' > "$DRIVE/[01] Work/[06] Claude Hive/memory/a.md"
for d in 2026-11-01_000000 2026-11-08_000000; do
  mkdir -p "$DRIVE/[04] Backups/KeepHost/$d"; printf 'old\n' > "$DRIVE/[04] Backups/KeepHost/$d/claude-hive.tgz"
done
cat > "$T/paths.env" <<ENV
SC_RESILIENCE_DEST='drive'
SC_HOST='KeepHost'
SC_ROLE='work'
SC_MY_DRIVE='$DRIVE'
SC_HIVE_DIR='$DRIVE/[01] Work/[06] Claude Hive'
SC_GIT_WIP_DIR='$DRIVE/[04] Backups/[01] Git WIP'
ENV
snaps() { /bin/ls -1d "$DRIVE/[04] Backups/KeepHost"/*/ 2>/dev/null | wc -l | tr -d ' '; }
keep_run() {   # keep_run <RESILIENCE_KEEP>
  HOME="$T/home" SC_PATHS_ENV="$T/paths.env" RESILIENCE_KEEP="$1" bash "$RB" --hive-only 2>&1; echo "rc=$?"
}

echo "== 1. a retention that is not an integer of at least 1 is refused before anything is written =="
for k in 0 00 abc -3 1.5 "2 3" 1000000000; do
  before="$(snaps)"
  out="$(keep_run "$k")"
  says "KEEP='$k': refused with the reason" "$out" "RESILIENCE_KEEP must be an integer of at least 1"
  says "KEEP='$k': exit 2" "$out" "rc=2"
  is "KEEP='$k': every snapshot is still there" "$(snaps)" "$before"
  [ ! -e "$T/home/.cache" ] && ok "KEEP='$k': nothing written under HOME" || bad "KEEP='$k': HOME now holds $(find "$T/home" | head -3 | tr '\n' ' ')"
done

echo "== 2. a valid retention still runs (leading zero read as decimal) =="
out="$(keep_run 08)"
case "$out" in *"must be an integer"*) bad "KEEP=08 was refused: $out" ;; *) ok "KEEP=08 is accepted" ;; esac
sleep 1   # snapshots are named to the second
printf 'two\n' > "$DRIVE/[01] Work/[06] Claude Hive/memory/b.md"
out="$(keep_run 1)"
is "KEEP=1 leaves the newest snapshot, not none" "$(snaps)" "1"

echo "== 3. --messages: the checkout comes from the environment, then paths.env =="
# A copy of the script and its lib with no messages-backup.sh beside it.
mkdir -p "$T/bare"; cp -R "$W/scripts/lib" "$T/bare/lib"; cp "$RB" "$T/bare/resilience-backup.sh"
mkdir -p "$T/checkout/scripts"
printf '#!/usr/bin/env bash\necho "MESSAGES-BACKUP RAN"\n' > "$T/checkout/scripts/messages-backup.sh"
out="$(HOME="$T/home" SC_PATHS_ENV="$T/none.env" env -u SC_SYSTEM_REPO bash "$T/bare/resilience-backup.sh" --messages 2>&1; echo "rc=$?")"
says "neither knows: one clear line" "$out" "cannot find messages-backup.sh (set SC_SYSTEM_REPO"
says "and exit 1, not 127" "$out" "rc=1"
printf "SC_SYSTEM_REPO='%s'\n" "$T/checkout" > "$T/checkout.env"
out="$(HOME="$T/home" SC_PATHS_ENV="$T/checkout.env" env -u SC_SYSTEM_REPO bash "$T/bare/resilience-backup.sh" --messages 2>&1; echo "rc=$?")"
says "paths.env names it: the script runs" "$out" "MESSAGES-BACKUP RAN"
out="$(HOME="$T/home" SC_PATHS_ENV="$T/none.env" SC_SYSTEM_REPO="$T/checkout" bash "$T/bare/resilience-backup.sh" --messages 2>&1; echo "rc=$?")"
says "the environment names it: the script runs" "$out" "MESSAGES-BACKUP RAN"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
