#!/usr/bin/env bash
# The weekly run when its destination cannot be written (finding 9, 2026-11-30).
# The snapshot now lands in this host's own Drive, and it is not proven that a
# launchd job can CREATE files in a Drive folder (it cannot list or read one).
# So every artefact is built and judged locally, published by a write-only copy
# whose result is confirmed by size, and when publishing fails it is KEPT: staged
# under ~/.local/state, one line logged, the run exits non-zero, and the next run
# that can write there (the switch's --hive-only pass does) publishes it.
# Scratch everything: SC_PATHS_ENV, HOME and the roots below, no real cloud.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RB="$W/scripts/resilience-backup.sh"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()  { if [ -e "$1" ]; then ok "$2"; else bad "$2 -- missing $1"; fi; }
hasnt(){ if [ -e "$1" ]; then bad "$2 -- $1 exists"; else ok "$2"; fi; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

SNAPS="$T/snaps"; UNPUB="$T/home/.local/state/system-config/resilience-backup/unpublished"
LOG="$T/home/.cache/system-config/resilience-backup.log"
mkdir -p "$SNAPS" "$T/home/.claude"
printf '{}\n' > "$T/home/.claude/settings.json"
git init -q -b main "$T/repo"; ( cd "$T/repo" && echo x > f && git add f && git commit -qm one )
git -C "$T/repo" remote add origin git@github.com:me/system-config.git
cat > "$T/paths.env" <<EOF
SC_HOST='ScratchHost'
SC_ROLE='personal'
SC_SYSTEM_REPO='$T/repo'
SC_PLANS_GIT_DIR='$T/no.git'
SC_GIT_OWNERS='personal:me|work:acme'
SC_CREDENTIALS_DIR='$T/icloud/Credentials'
SC_ICLOUD_BACKUPS='$T/legacy'
EOF
# run [args]: the script's output with the scratch root masked; its exit status is in $RC.
run() {
  HOME="$T/home" SC_PATHS_ENV="$T/paths.env" RESILIENCE_DIR="$SNAPS" bash "$RB" "$@" > "$T/run.raw" 2>&1; RC=$?
  sed "s#$T#<T>#g" "$T/run.raw"
}
size() { /usr/bin/stat -f %z "$1" 2>/dev/null || echo missing; }

if [ "$(id -u)" = 0 ]; then echo "  SKIP  root can write anywhere"; printf 'unpublished.sh: 0 passed, 0 failed\n'; exit 77; fi

echo "================ 1. a destination that cannot be written: the artefacts stay staged ================"
mkdir -p "$SNAPS/ScratchHost"; chmod 555 "$SNAPS/ScratchHost"   # the snapshot folder cannot be created
run > "$T/run.out"; out="$(cat "$T/run.out")"
is "the run exits non-zero" "$RC" "1"
case "$out" in *"FAILED: publishing system-config.bundle"*) ok "one line names the artefact that could not be published" ;; *) bad "one line names the artefact (got: $out)" ;; esac
is "that line is logged once" "$(printf '%s\n' "$out" | grep -c 'FAILED: publishing system-config.bundle')" "1"
case "$out" in *"resilience-backup: FAILED (unpublished)"*) ok "the verdict is the parenthesised form pending leaves to the doctor" ;; *) bad "the verdict (got: $out)" ;; esac
staged="$(find "$UNPUB" -name system-config.bundle | head -1)"
has "$staged" "the bundle is kept under the state folder"
has "$(find "$UNPUB" -name claude-settings.tgz | head -1)" "and so is the settings tar"
d="$(dirname "$staged")"
case "$(cat "$d/DEST")" in "$SNAPS/ScratchHost/"*) ok "the staging folder records where each artefact belongs" ;; *) bad "DEST names the snapshot (got: $(cat "$d/DEST"))" ;; esac
git bundle verify "$staged" >/dev/null 2>&1 && ok "the staged bundle verifies" || bad "the staged bundle verifies"
is "nothing was written into the unwritable folder" "$(find "$SNAPS" -type f | wc -l | tr -d ' ')" "0"
hasnt "$T/home/.cache/system-config/resilience-stage" "the throwaway staging folder is still removed"
want_size="$(size "$staged")"; want_dest="$(cat "$d/DEST")"
chmod 755 "$SNAPS/ScratchHost"

echo "================ 2. the switch's --hive-only pass publishes them ================"
n_staged="$(find "$UNPUB" -type f ! -name DEST | wc -l | tr -d ' ')"
run --hive-only > "$T/run.out"
is "the pass exits 0" "$RC" "0"
is "the artefact is at its destination, with its size" "$(size "$want_dest/system-config.bundle")" "$want_size"
has "$want_dest/claude-settings.tgz" "and the settings tar"
is "the staging folder is empty afterwards" "$(find "$UNPUB" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
git bundle verify "$want_dest/system-config.bundle" >/dev/null 2>&1 && ok "the published bundle verifies" || bad "the published bundle verifies"
case "$(cat "$LOG")" in *"published $n_staged staged artefact(s)"*) ok "the log says what was published" ;; *) bad "the log says what was published ($n_staged expected; got: $(grep -c . "$LOG") lines)" ;; esac

echo "================ 3. a staged artefact never overwrites a newer one ================"
# A later run published the same artefact into the same snapshot by itself; a
# staged copy older than the file already there is dropped, not copied over it.
mkdir -p "$UNPUB/k-stale"; printf 'stale\n' > "$UNPUB/k-stale/system-config.bundle"; printf '%s\n' "$want_dest" > "$UNPUB/k-stale/DEST"
touch -t 200001010000 "$UNPUB/k-stale/system-config.bundle"
run --hive-only >/dev/null
is "the published file is untouched" "$(size "$want_dest/system-config.bundle")" "$want_size"
hasnt "$UNPUB/k-stale" "and the stale staged copy is gone"

echo "================ 4. a publish that cannot finish leaves the staged copy in place ================"
rm -rf "$UNPUB"; mkdir -p "$UNPUB/k-wait" "$T/ro"; printf 'wait\n' > "$UNPUB/k-wait/system-config.bundle"
printf '%s\n' "$T/ro/ScratchHost/snap" > "$UNPUB/k-wait/DEST"; chmod 555 "$T/ro"
run --hive-only >/dev/null
has "$UNPUB/k-wait/system-config.bundle" "still staged while the destination cannot be created"
chmod 755 "$T/ro"

echo
printf 'unpublished.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
