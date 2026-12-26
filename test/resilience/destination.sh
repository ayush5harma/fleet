#!/usr/bin/env bash
# Where the weekly snapshot lands, by what the host declares
# (SC_RESILIENCE_DEST; until 2026-12-03 by its role):
#   icloud    the iCloud backups root (what the personal role declares: its
#             hive is in Drive, so the backup is in the other provider);
#   drive     this Mac's own Drive (what the work role declares: the account
#             boundary); a repository of another side keeps going to the
#             iCloud root;
#   not said  nothing is written, in no cloud.
# ~/.mcp-auth is left out everywhere, the old iCloud copies stay readable, and a
# snapshot root the agent cannot list still works.
# Scratch everything: SC_PATHS_ENV, HOME and the roots below, no real cloud.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RB="$W/scripts/resilience-backup.sh"
LIB="$W/scripts/lib/resilience.sh"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()  { if [ -e "$1" ]; then ok "$2"; else bad "$2 -- missing $1"; fi; }
hasnt(){ if [ -e "$1" ]; then bad "$2 -- $1 exists"; else ok "$2"; fi; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

PERSONAL="$T/drive-personal/My Drive"; WORK="$T/drive-work/My Drive"
ICLOUD_BK="$T/icloud/Documents/[05] Backups"
mkdir -p "$PERSONAL/[05] Backups/[01] Git WIP" "$WORK/[04] Backups/[01] Git WIP" "$T/home/.claude" "$T/home/.mcp-auth"
mkdir -p "$PERSONAL/[01] Personal/[10] Claude Hive/memory" "$WORK/[01] Work/[06] Claude Hive/memory"
printf 'one\n' > "$PERSONAL/[01] Personal/[10] Claude Hive/memory/a.md"
printf 'two\n' > "$WORK/[01] Work/[06] Claude Hive/memory/b.md"
printf '{}\n' > "$T/home/.claude/settings.json"
printf 'oauth-token\n' > "$T/home/.mcp-auth/t.json"
git init -q -b main "$T/repo"; ( cd "$T/repo" && echo x > f && git add f && git commit -qm one )
# Both repositories are the owner's personal ones, as the real system-config and
# plans history are: what the weekly run may write into a work Drive is judged
# by this (SC_GIT_OWNERS below), never by the host the repository sits on.
git -C "$T/repo" remote add origin git@github.com:me/system-config.git
git init -q --bare -b main "$T/plans.git"; git init -q -b main "$T/plans-work"
( cd "$T/plans-work" && echo p > plan.md && git add plan.md && git commit -qm one && git push -q "$T/plans.git" main )
git --git-dir="$T/plans.git" remote add origin https://github.com/me/plans.git

dest_root() {   # dest_root <declared destination or ""> <git wip dir> <my drive> [resilience dir]; DEST_ROLE names a role
  ( export HOME="$T/home" SC_GIT_WIP_DIR="$2" SC_MY_DRIVE="$3" SC_ICLOUD_BACKUPS="$ICLOUD_BK"
    if [ -n "$1" ]; then export SC_RESILIENCE_DEST="$1"; else unset -v SC_RESILIENCE_DEST; fi
    if [ -n "${DEST_ROLE:-}" ]; then export SC_ROLE="$DEST_ROLE"; else unset -v SC_ROLE; fi
    [ -z "${4:-}" ] || export RESILIENCE_DIR="$4"
    unset -v SC_HIVE_DIR
    # shellcheck disable=SC1090
    . "$LIB"; resilience_dest_root )
}

echo "================ 1. the root follows what the host declares, not its role ================"
WIPW="$WORK/[04] Backups/[01] Git WIP"
is "icloud: the iCloud backups root, though a Drive is mounted and a Git WIP path is declared" \
   "$(dest_root icloud "$PERSONAL/[05] Backups/[01] Git WIP" "$PERSONAL")" "$ICLOUD_BK"
is "icloud with no Drive mounted: still the iCloud root" \
   "$(dest_root icloud "$T/nodrive/My Drive/[05] Backups/[01] Git WIP" "$T/nodrive/My Drive")" "$ICLOUD_BK"
is "icloud with nothing else declared: still the iCloud root" "$(dest_root icloud "" "")" "$ICLOUD_BK"
is "drive: the Drive's Backups area, numbered by the flake" "$(dest_root drive "$WIPW" "$WORK")" "$WORK/[04] Backups"
case "$(dest_root drive "$WIPW" "$WORK")" in *icloud*|*"Mobile Documents"*) bad "drive never answers the iCloud root" ;; *) ok "drive never answers the iCloud root" ;; esac
is "drive: the Backups folder need not exist yet while the Drive is mounted" \
   "$(dest_root drive "$WORK/[09] Backups/[01] Git WIP" "$WORK")" "$WORK/[09] Backups"
is "drive: an unmounted Drive falls to a real local directory" \
   "$(dest_root drive "$T/nodrive/My Drive/[04] Backups/[01] Git WIP" "$T/nodrive/My Drive")" "$T/home/.local/state/resilience-backup"
is "drive: no declared Git WIP path falls to the local directory too" \
   "$(dest_root drive "" "$WORK")" "$T/home/.local/state/resilience-backup"
# The role decides nothing here (until 2026-12-03 `work` meant the Drive and
# every other label, or none, the iCloud root).
for r in personal work lab7 ""; do
  is "icloud on a Mac of role '${r:-none}': the iCloud root" "$(DEST_ROLE="$r" dest_root icloud "$WIPW" "$WORK")" "$ICLOUD_BK"
  is "drive on a Mac of role '${r:-none}': its Drive" "$(DEST_ROLE="$r" dest_root drive "$WIPW" "$WORK")" "$WORK/[04] Backups"
  # A paths.env that does not say is neither cloud: on a Mac an employer owns,
  # the iCloud root is the personal Apple account.
  is "nothing declared on a Mac of role '${r:-none}': a local directory, no cloud guessed" "$(DEST_ROLE="$r" dest_root "" "$WIPW" "$WORK")" "$T/home/.local/state/resilience-backup"
  is "a word that is no destination, role '${r:-none}': the same" "$(DEST_ROLE="$r" dest_root dropbox "$WIPW" "$WORK")" "$T/home/.local/state/resilience-backup"
  is "RESILIENCE_DIR still wins (role '${r:-none}')" "$(DEST_ROLE="$r" dest_root "" "$WIPW" "$WORK" "$T/elsewhere")" "$T/elsewhere"
done
is "RESILIENCE_DIR wins over a declaration too" "$(dest_root drive "$WIPW" "$WORK" "$T/elsewhere")" "$T/elsewhere"
is "the legacy root is the same iCloud root" \
   "$( export SC_ICLOUD_BACKUPS="$ICLOUD_BK"
       # shellcheck disable=SC1090
       . "$LIB"; resilience_legacy_root )" "$ICLOUD_BK"

# A snapshot the previous generation left in the shared iCloud, five days old:
# inside the retention window. One for each host the scenarios use.
LEGACY_SNAP="$(date -v-5d '+%Y-%m-%d_000000')"
for h in ScratchHost PersonalHost; do
  mkdir -p "$ICLOUD_BK/$h/$LEGACY_SNAP"
  printf 'old hive\n' > "$ICLOUD_BK/$h/$LEGACY_SNAP/claude-hive.tgz"
  printf 'old signin\n' > "$ICLOUD_BK/$h/$LEGACY_SNAP/mcp-auth.tgz"
  touch -t "$(date -v-5d '+%Y%m%d0000')" "$ICLOUD_BK/$h/$LEGACY_SNAP"
done
snap_sum() { ( cd "$1" && find . -type f | sort | xargs /sbin/md5 -r | /usr/bin/cksum ); }
scratch_snap_before="$(snap_sum "$ICLOUD_BK/ScratchHost/$LEGACY_SNAP")"
personal_snap_before="$(snap_sum "$ICLOUD_BK/PersonalHost/$LEGACY_SNAP")"

run_role() {   # run_role <role or ""> <my drive> <hive> <wip> [args...]: the full script, no RESILIENCE_DIR; RUN_HOST names the host, RUN_DEST the declared destination (none when empty), RUN_OWNERS the owner table
  local role="$1" drive="$2" hive="$3" wip="$4" destline=""; shift 4
  [ -z "${RUN_DEST:-}" ] || destline="SC_RESILIENCE_DEST='$RUN_DEST'"
  cat > "$T/paths-run.env" <<EOF
$destline
SC_HOST='${RUN_HOST:-ScratchHost}'
SC_ROLE='$role'
SC_MY_DRIVE='$drive'
SC_HIVE_DIR='$hive'
SC_GIT_WIP_DIR='$wip'
SC_ICLOUD_BACKUPS='$ICLOUD_BK'
SC_SYSTEM_REPO='$T/repo'
SC_PLANS_GIT_DIR='$T/plans.git'
SC_GIT_OWNERS='${RUN_OWNERS:-personal:me|work:acme}'
SC_CREDENTIALS_DIR='$T/icloud/[90] System/Credentials'
EOF
  HOME="$T/home" SC_PATHS_ENV="$T/paths-run.env" bash "$RB" "$@" 2>&1 | sed "s#$T#<T>#g"
}
newest_in() { /bin/ls -1dt "$1/${2:-ScratchHost}"/*/ 2>/dev/null | head -1 | sed 's#/$##'; }
run_personal() { RUN_DEST=icloud RUN_HOST=PersonalHost run_role personal "$PERSONAL" "$PERSONAL/[01] Personal/[10] Claude Hive" "$PERSONAL/[05] Backups/[01] Git WIP" "$@"; }
run_work() { RUN_DEST=drive run_role work "$WORK" "$WORK/[01] Work/[06] Claude Hive" "$WORK/[04] Backups/[01] Git WIP" "$@"; }

echo "================ 1b. whose a repository is follows the label, not two names ================"
# resilience_repo_is_own is the question the weekly bundles ask before a
# repository goes to this Mac's own Drive. A Mac of a label of the user's own
# has a side like any other (2026-12-03): before, only two names could own.
git init -q -b main "$T/labrepo"; git -C "$T/labrepo" remote add origin git@github.com:labco/rig.git
own() {   # own <role or ""> <owner table> <repo|bare> <path>
  ( export HOME="$T/home" SC_GIT_OWNERS="$2"
    if [ -n "$1" ]; then export SC_ROLE="$1"; else unset -v SC_ROLE; fi
    unset -v SC_GIT_WIP_SIDES
    # shellcheck disable=SC1090
    . "$LIB"; if resilience_repo_is_own "$3" "$4"; then printf yes; else printf no; fi )
}
TABLE='personal:me|work:acme|lab7:labco'
is "a lab7 Mac owns the repository of its side's owner"   "$(own lab7 "$TABLE" repo "$T/labrepo")" "yes"
is "... and not a personal one"                           "$(own lab7 "$TABLE" repo "$T/repo")" "no"
is "... nor the personal bare repository"                 "$(own lab7 "$TABLE" bare "$T/plans.git")" "no"
is "a work Mac does not own the lab7 repository"          "$(own work "$TABLE" repo "$T/labrepo")" "no"
is "a personal Mac still owns its own"                    "$(own personal "$TABLE" repo "$T/repo")" "yes"
is "with no lab7 side in the table, its owner is nobody's" "$(own lab7 'personal:me|work:acme' repo "$T/labrepo")" "no"
is "an owner on two sides is nobody's"                    "$(own lab7 'personal:me|work:labco|lab7:labco' repo "$T/labrepo")" "no"
is "a Mac with no role owns nothing"                      "$(own "" "$TABLE" repo "$T/labrepo")" "no"
# A role that is one of the side question's own answers owns nothing: a
# repository whose owner is unknown would otherwise be this Mac's own.
git init -q -b main "$T/norepo"
is "a repository with no remote is of unknown owner (control)" "$(own lab7 "$TABLE" repo "$T/norepo")" "no"
for w in unknown none failed; do
  is "a Mac whose role is \"$w\" does not own it" "$(own "$w" "$TABLE" repo "$T/norepo")" "no"
done

echo "================ 2. a personal-role run lands in the iCloud root, as before ================"
out="$(run_personal)"
D="$(newest_in "$ICLOUD_BK" PersonalHost)"
case "$D" in "$ICLOUD_BK/PersonalHost/"*) ok "the snapshot is under the iCloud root, for this host" ;; *) bad "the snapshot is under the iCloud root (got: $D)" ;; esac
has "$D/claude-hive.tgz"      "the hive tar is in the iCloud snapshot (the other provider from the hive)"
has "$D/system-config.bundle" "the repo bundle is there"
has "$D/claude-settings.tgz"  "the settings tar is there"
has "$D/plans.bundle"         "and the plans history: every bundle lands in the one folder"
hasnt "$D/mcp-auth.tgz"       "no sign-in archive, though ~/.mcp-auth exists"
is "nothing in the snapshot names .mcp-auth" "$(for f in "$D"/*.tgz; do /usr/bin/tar -tzf "$f"; done | /usr/bin/grep -c 'mcp-auth')" "0"
is "the personal Drive is never written (the hive's second copy is not in its provider)" "$(find "$PERSONAL/[05] Backups" -type f | wc -l | tr -d ' ')" "0"
is "the work Drive is never written" "$(find "$WORK/[04] Backups" -type f | wc -l | tr -d ' ')" "0"
is "the older iCloud snapshot is untouched" "$(snap_sum "$ICLOUD_BK/PersonalHost/$LEGACY_SNAP")" "$personal_snap_before"
case "$out" in *"older snapshots for PersonalHost are still at"*) bad "no 'old copies' note: the iCloud root is the destination (got: $out)" ;; *) ok "no 'old copies' note: the iCloud root is the destination" ;; esac
case "$out" in *"pruned old legacy"*|*"legacy snapshot older"*) bad "the separate legacy prune does not run on the personal role" ;; *) ok "the separate legacy prune does not run on the personal role" ;; esac
case "$out" in *"resilience-backup: OK"*) ok "the verdict is OK" ;; *) bad "the verdict is OK (got: $out)" ;; esac
hasnt "$T/home/.cache/system-config/resilience-stage" "the local staging directory is removed"
is "no hidden temp is left in the snapshot" "$(find "$D" -name '.*' -type f | wc -l | tr -d ' ')" "0"

echo "================ 3. a work-role run lands in the work Drive ================"
out="$(run_work)"
D="$(newest_in "$WORK/[04] Backups")"
has "$D/claude-hive.tgz"      "the hive tar is in the work Drive's Backups"
hasnt "$D/mcp-auth.tgz"       "no sign-in archive there either"
# THE RULE (PR #222's git_wip_side): only this role's repositories go to this
# role's cloud. system-config (which carries both Macs' encrypted secrets) and the
# plans history belong to the personal owner, so a work-role run keeps them out of
# the work Drive and bundles them where they went before the snapshot moved into
# the Drive: the legacy backup root, the personal iCloud.
hasnt "$D/system-config.bundle" "a personal repository is NOT bundled into the work Drive"
hasnt "$D/plans.bundle"         "nor is the personal plans history"
LD="$ICLOUD_BK/ScratchHost/$(basename "$D")"
has "$LD/system-config.bundle"  "it is bundled into the legacy root, under the same snapshot name"
has "$LD/plans.bundle"          "and so is the plans history"
git bundle verify "$LD/system-config.bundle" >/dev/null 2>&1 && ok "the legacy bundle verifies" || bad "the legacy bundle verifies"
is "the work Drive holds no git history at all" "$(find "$WORK/[04] Backups" -name '*.bundle' | wc -l | tr -d ' ')" "0"
is "the personal Drive is still never written" "$(find "$PERSONAL/[05] Backups" -type f | wc -l | tr -d ' ')" "0"
is "the older iCloud snapshot is untouched" "$(snap_sum "$ICLOUD_BK/ScratchHost/$LEGACY_SNAP")" "$scratch_snap_before"

echo "================ 3b. a repository whose owner is not declared stays out of the Drive too ================"
git -C "$T/repo" remote set-url origin /some/local/path
sleep 1
out="$(run_work)"
D="$(newest_in "$WORK/[04] Backups")"
hasnt "$D/system-config.bundle" "an unreadable remote: not in the work Drive"
has "$ICLOUD_BK/ScratchHost/$(basename "$D")/system-config.bundle" "and not lost: bundled into the legacy root"
git -C "$T/repo" remote set-url origin git@github.com:acme/system-config.git
sleep 1
out="$(run_work)"
D="$(newest_in "$WORK/[04] Backups")"
has "$D/system-config.bundle" "a work-owned repository IS bundled into the work Drive"
hasnt "$D/plans.bundle"       "while the personal plans history still is not"
git -C "$T/repo" remote set-url origin git@github.com:me/system-config.git

echo "================ 3b. settings kept as a plain folder: a dated copy, never in a work Drive"
mv "$T/repo" "$T/repo.git-one"; mkdir -p "$T/repo/hosts"; echo '{ }' > "$T/repo/flake.nix"; echo x > "$T/repo/hosts/h"
sleep 1; out="$(run_work)"
D="$(newest_in "$WORK/[04] Backups")"
hasnt "$D/settings.tgz" "a work Mac does not put them in the work Drive"
has "$ICLOUD_BK/ScratchHost/$(basename "$D")/settings.tgz" "they stay in iCloud, under the same snapshot name"
is "the copy holds the folder" "$(tar tzf "$ICLOUD_BK/ScratchHost/$(basename "$D")/settings.tgz" 2>/dev/null | grep -c -E '^repo/(flake.nix|hosts/h)$')" "2"
sleep 1; out="$(run_personal)"
has "$(newest_in "$ICLOUD_BK" PersonalHost)/settings.tgz" "a personal Mac keeps them in its own snapshot"
rm -rf "$T/repo"; mv "$T/repo.git-one" "$T/repo"

echo "================ 4. a snapshot root the agent cannot list still gets its snapshot ================"
# Execute-only: a path inside can be created and stat'ed, the folder cannot be
# listed -- the launchd agent's view of a Drive folder. Nothing may be read back.
if [ "$(id -u)" != 0 ]; then
  sleep 1   # snapshots are named to the second
  work_snaps="$(/bin/ls -1d "$WORK/[04] Backups/ScratchHost"/*/ | wc -l | tr -d ' ')"
  chmod 311 "$WORK/[04] Backups/ScratchHost"
  out="$(run_work)"
  chmod 755 "$WORK/[04] Backups/ScratchHost"
  case "$out" in *"resilience-backup: OK"*) ok "the weekly run is OK with an unlistable snapshot root" ;; *) bad "the weekly run is OK with an unlistable snapshot root (got: $out)" ;; esac
  is "one more snapshot was written" "$(/bin/ls -1d "$WORK/[04] Backups/ScratchHost"/*/ | wc -l | tr -d ' ')" "$((work_snaps + 1))"
  D="$(newest_in "$WORK/[04] Backups")"
  has "$ICLOUD_BK/ScratchHost/$(basename "$D")/system-config.bundle" "its bundle is published (to the legacy root: it is a personal repository)"
  has "$D/claude-settings.tgz"  "its settings tar is published"
fi

echo "================ 5. the switch's --hive-only pass prunes past the window ================"
# Work role: the Drive's own folder.
for d in 2026-10-01_000000 2026-10-08_000000 2026-10-15_000000; do
  mkdir -p "$WORK/[04] Backups/ScratchHost/$d"
  touch -t "$(echo "${d%%_*}" | tr -d '-')0000" "$WORK/[04] Backups/ScratchHost/$d"
done
printf 'three\n' > "$WORK/[01] Work/[06] Claude Hive/memory/c.md"
RESILIENCE_KEEP=2 run_work --hive-only >/dev/null
is "work: only the newest two snapshots remain" "$(/bin/ls -1d "$WORK/[04] Backups/ScratchHost"/*/ | wc -l | tr -d ' ')" "2"
has "$(newest_in "$WORK/[04] Backups")/claude-hive.tgz" "and the newest still holds the hive"
# Personal role: the legacy root IS the destination, so the ordinary retention is
# the only one. Old snapshots older than eight weeks stay while there are fewer
# than KEEP of them (what the run just wrote is never pruned for its age), and the
# newest KEEP stay when there are more.
for age in 90 60 40; do
  n="$(date -v-"$age"d '+%Y-%m-%d_000000')"
  mkdir -p "$ICLOUD_BK/PersonalHost/$n"; printf 'old signin\n' > "$ICLOUD_BK/PersonalHost/$n/mcp-auth.tgz"
  touch -t "$(date -v-"$age"d '+%Y%m%d0000')" "$ICLOUD_BK/PersonalHost/$n"
done
sleep 1
out="$(run_personal)"
S_NEW="$(newest_in "$ICLOUD_BK" PersonalHost)"
is "personal: snapshots over eight weeks old stay under KEEP (ordinary retention only)" "$(find "$ICLOUD_BK/PersonalHost" -name mcp-auth.tgz | wc -l | tr -d ' ')" "4"
has "$S_NEW/claude-hive.tgz" "and the snapshot just written is there, whole"
case "$out" in *"pruned"*) bad "nothing is pruned with fewer than KEEP snapshots (got: $out)" ;; *) ok "nothing is pruned with fewer than KEEP snapshots" ;; esac
sleep 1
printf 'four\n' > "$PERSONAL/[01] Personal/[10] Claude Hive/memory/d.md"
RESILIENCE_KEEP=2 run_personal --hive-only >/dev/null
is "personal: KEEP=2 leaves the newest two in the iCloud root" "$(/bin/ls -1d "$ICLOUD_BK/PersonalHost"/*/ | wc -l | tr -d ' ')" "2"
has "$S_NEW/claude-hive.tgz" "the snapshot the run wrote is one of them"
is "the personal Drive is still never written" "$(find "$PERSONAL/[05] Backups" -type f | wc -l | tr -d ' ')" "0"

echo "================ 6. a work host's legacy folder keeps ageing out (finding 3) ================"
# The pre-2026-11-30 snapshots in the shared iCloud hold mcp-auth.tgz, the OAuth
# sign-ins that must not live in a cloud. On the work role the weekly run no
# longer writes a snapshot there every week (only the other side's bundles), so
# count alone would keep the old ones for ever. This host's own folder is pruned
# by the window it always had: the newest KEEP snapshots, and nothing older than
# KEEP weeks. Another host's folder is never touched.
rm -rf "$ICLOUD_BK/ScratchHost" "$ICLOUD_BK/OtherHost"
mkdir -p "$ICLOUD_BK/ScratchHost" "$ICLOUD_BK/OtherHost"
for age in 90 60 40 5; do
  n="$(date -v-"$age"d '+%Y-%m-%d_000000')"
  mkdir -p "$ICLOUD_BK/ScratchHost/$n"; printf 'old signin\n' > "$ICLOUD_BK/ScratchHost/$n/mcp-auth.tgz"
  touch -t "$(date -v-"$age"d '+%Y%m%d0000')" "$ICLOUD_BK/ScratchHost/$n"
done
mkdir -p "$ICLOUD_BK/OtherHost/$(date -v-90d '+%Y-%m-%d_000000')"
printf 'theirs\n' > "$ICLOUD_BK/OtherHost/$(date -v-90d '+%Y-%m-%d_000000')/mcp-auth.tgz"
sleep 1
run_work >/dev/null
is "snapshots older than eight weeks are gone (90 days and 60 days)" "$(find "$ICLOUD_BK/ScratchHost" -name mcp-auth.tgz | wc -l | tr -d ' ')" "2"
hasnt "$ICLOUD_BK/ScratchHost/$(date -v-90d '+%Y-%m-%d_000000')" "the 90-day-old snapshot is pruned"
hasnt "$ICLOUD_BK/ScratchHost/$(date -v-60d '+%Y-%m-%d_000000')" "the 60-day-old snapshot is pruned"
has "$ICLOUD_BK/ScratchHost/$(date -v-40d '+%Y-%m-%d_000000')" "a 40-day-old snapshot is inside the window and stays"
has "$ICLOUD_BK/OtherHost/$(date -v-90d '+%Y-%m-%d_000000')/mcp-auth.tgz" "another host's folder is never touched"
has "$(newest_in "$ICLOUD_BK")/system-config.bundle" "and the bundle this run wrote there is not pruned"
# The newest-KEEP rule as well, through the switch's own pass (which prunes after
# it packs, so the hive has to have changed).
sleep 1
printf 'five\n' > "$WORK/[01] Work/[06] Claude Hive/memory/e.md"
RESILIENCE_KEEP=1 run_work --hive-only >/dev/null
is "KEEP=1: only the newest legacy snapshot is left, pruned by the --hive-only pass too" "$(/bin/ls -1d "$ICLOUD_BK/ScratchHost"/*/ | wc -l | tr -d ' ')" "1"
has "$(newest_in "$ICLOUD_BK")/system-config.bundle" "and it is the one with the other side's bundles"
is "the work Drive's own snapshots are pruned by the same pass, as before" "$(/bin/ls -1d "$WORK/[04] Backups/ScratchHost"/*/ | wc -l | tr -d ' ')" "1"

echo "================ 7. nothing declared: the run refuses, and no cloud is written ================"
# A paths.env older than SC_RESILIENCE_DEST. Whatever the role, the run must
# not fall to the iCloud root (the personal Apple account, on a Mac an
# employer owns) nor to a Drive (the hive's own provider, on the other).
# An artefact an earlier run could not publish waits in the staging folder with
# a DEST file. The refusal must come before the run drains it: a run that does
# not know its own destination publishes nothing, a staged copy included.
UNPUB_S="$T/home/.local/state/system-config/resilience-backup/unpublished"
mkdir -p "$UNPUB_S/k-seed" "$T/seeddest"
printf 'staged\n' > "$UNPUB_S/k-seed/system-config.bundle"
printf '%s\n' "$T/seeddest" > "$UNPUB_S/k-seed/DEST"
# <role>|<what paths.env says>: nothing at all, or a word that is no
# destination (the two words are matched exactly, so a capital is no match).
for c in 'work|' 'personal|' '|' 'work|Drive' 'work|dropbox' 'personal|ICLOUD' 'lab7|local'; do
  r="${c%%|*}"; said="${c#*|}"
  files_before="$(find "$ICLOUD_BK" "$WORK" "$PERSONAL" -type f | wc -l | tr -d ' ')"
  out="$(RUN_HOST=NoDestHost RUN_DEST="$said" run_role "$r" "$WORK" "$WORK/[01] Work/[06] Claude Hive" "$WORK/[04] Backups/[01] Git WIP")"
  case "$out" in *"does not say where this host's weekly snapshot goes (SC_RESILIENCE_DEST"*) ok "role '${r:-none}', '${said:-nothing}' declared: the run says what is missing" ;; *) bad "role '${r:-none}', '${said:-nothing}' declared: the run says what is missing (got: $out)" ;; esac
  case "$out" in *"resilience-backup: REFUSED"*) ok "... as a refusal" ;; *) bad "... as a refusal (got: $out)" ;; esac
  # Neither verdict: erase-readiness and pending count a verdict line as a run.
  case "$out" in *"resilience-backup: OK"*|*"resilience-backup: FAILED"*) bad "... and with no verdict, which would read as a run (got: $out)" ;; *) ok "... and with no verdict, which would read as a run" ;; esac
  is "... no file is written into the iCloud root or either Drive" "$(find "$ICLOUD_BK" "$WORK" "$PERSONAL" -type f | wc -l | tr -d ' ')" "$files_before"
  is "... nor a snapshot folder for this host anywhere" "$(find "$ICLOUD_BK" "$WORK" "$PERSONAL" "$T/home/.local/state" -path '*NoDestHost*' 2>/dev/null | wc -l | tr -d ' ')" "0"
done
has "$UNPUB_S/k-seed/system-config.bundle" "a refused run leaves what an earlier run staged where it is"
is "... and publishes none of it" "$(find "$T/seeddest" -type f | wc -l | tr -d ' ')" "0"
# The switch's pass refuses under its own name, so its line is not read as the
# weekly run's.
out="$(RUN_HOST=NoDestHost RUN_DEST='' run_role work "$WORK" "$WORK/[01] Work/[06] Claude Hive" "$WORK/[04] Backups/[01] Git WIP" --hive-only)"
case "$out" in *"resilience-backup --hive-only: REFUSED"*) ok "the switch's --hive-only pass refuses under its own name" ;; *) bad "the switch's --hive-only pass refuses under its own name (got: $out)" ;; esac
case "$out" in *"resilience-backup: "*) bad "... and writes no line in the weekly run's form (got: $out)" ;; *) ok "... and writes no line in the weekly run's form" ;; esac
is "... and no snapshot folder either" "$(find "$ICLOUD_BK" "$WORK" "$PERSONAL" "$T/home/.local/state" -path '*NoDestHost*' 2>/dev/null | wc -l | tr -d ' ')" "0"
# `pending` is what tells the owner: it reads the same declaration, not the log.
pend() { env HOME="$T/home" SC_PATHS_ENV="$T/paths-run.env" "$@" bash "$W/scripts/pending-setup.sh" 2>&1; }
PITEM="paths.env does not say where this host's weekly snapshot goes"
out="$(pend)"
case "$out" in *"$PITEM"*) ok "pending names the missing declaration" ;; *) bad "pending names the missing declaration -- no such item in its output" ;; esac
case "$(printf '%s\n' "$out" | grep -A1 -F "$PITEM" | tail -1)" in *'$ nix-switch'*) ok "... with a switch as what fixes it" ;; *) bad "... with a switch as what fixes it" ;; esac
out="$(pend RESILIENCE_DIR="$T/own-dest")"
case "$out" in *"$PITEM"*) bad "an operator's own destination needs no declaration, so pending says nothing of it" ;; *) ok "an operator's own destination needs no declaration, so pending says nothing of it" ;; esac
printf "SC_RESILIENCE_DEST='dropbox'\n" >> "$T/paths-run.env"
case "$(pend)" in *"$PITEM"*) ok "a word that is no destination: pending names it too" ;; *) bad "a word that is no destination: pending names it too" ;; esac
printf "SC_RESILIENCE_DEST='drive'\n" >> "$T/paths-run.env"
case "$(pend)" in *"$PITEM"*) bad "with a destination declared pending says nothing of it" ;; *) ok "with a destination declared pending says nothing of it" ;; esac
# The same staged artefact, and a run that has a destination: it is published,
# so the two cases on it above can fail.
RUN_HOST=SeedHost RUN_DEST=icloud run_role personal "$PERSONAL" "$PERSONAL/[01] Personal/[10] Claude Hive" "$PERSONAL/[05] Backups/[01] Git WIP" >/dev/null
has "$T/seeddest/system-config.bundle" "(a run with a destination publishes the staged artefact, so the cases above are real)"

echo "================ 8. a Mac of a label of its own, and a host that overrides its role ================"
# The destination is the declaration's; whose a repository is stays the
# sides' question (the owner table), for any label.
run_lab() {   # run_lab <host> <destination> <owner table>
  RUN_HOST="$1" RUN_DEST="$2" RUN_OWNERS="$3" run_role lab7 "$WORK" "$WORK/[01] Work/[06] Claude Hive" "$WORK/[04] Backups/[01] Git WIP"
}
out="$(run_lab LabHostA drive 'personal:me|work:acme')"
D="$(newest_in "$WORK/[04] Backups" LabHostA)"
has "$D/claude-hive.tgz"        "lab7 with drive: the hive tar is in its Drive"
hasnt "$D/system-config.bundle" "... a repository of another side is not bundled into it"
has "$ICLOUD_BK/LabHostA/$(basename "$D")/system-config.bundle" "... it is in the legacy root, as on any Mac whose destination is a Drive"
out="$(run_lab LabHostB drive 'lab7:me|work:acme')"
D="$(newest_in "$WORK/[04] Backups" LabHostB)"
has "$D/system-config.bundle"   "lab7 with drive, the repository its own side's: bundled into its Drive"
has "$D/plans.bundle"           "... the plans history too"
is "... and nothing for this host in the iCloud root" "$(find "$ICLOUD_BK" -path '*LabHostB*' | wc -l | tr -d ' ')" "0"
out="$(run_lab LabHostC icloud 'personal:me|work:acme')"
D="$(newest_in "$ICLOUD_BK" LabHostC)"
has "$D/claude-hive.tgz"        "lab7 with icloud: the snapshot is in the iCloud root"
has "$D/system-config.bundle"   "... with every bundle in it"
is "... and nothing for this host in the Drive" "$(find "$WORK" -path '*LabHostC*' | wc -l | tr -d ' ')" "0"
case "$out" in *"resilience-backup: OK"*) ok "... the verdict is OK" ;; *) bad "... the verdict is OK (got: $out)" ;; esac
out="$(RUN_HOST=OverHost RUN_DEST=icloud run_role work "$WORK" "$WORK/[01] Work/[06] Claude Hive" "$WORK/[04] Backups/[01] Git WIP")"
D="$(newest_in "$ICLOUD_BK" OverHost)"
has "$D/claude-hive.tgz"        "a work-role host that declares icloud lands in the iCloud root"
is "... and writes nothing into its Drive" "$(find "$WORK" -path '*OverHost*' | wc -l | tr -d ' ')" "0"
out="$(RUN_HOST=OverHostP RUN_DEST=drive run_role personal "$PERSONAL" "$PERSONAL/[01] Personal/[10] Claude Hive" "$PERSONAL/[05] Backups/[01] Git WIP")"
D="$(newest_in "$PERSONAL/[05] Backups" OverHostP)"
has "$D/claude-hive.tgz"        "a personal-role host that declares drive lands in its Drive"
has "$D/system-config.bundle"   "... with its own side's repository"

echo
printf 'destination.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
