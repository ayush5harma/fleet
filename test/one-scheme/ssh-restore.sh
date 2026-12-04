#!/usr/bin/env bash
# sync-ssh-keys source resolution, with a scratch HOME per layout so the
# script's own iCloud root is the scratch one. The flake passes the DECLARED
# new path; the retired root folder must still be found when the migrating
# switch has not run yet.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
IC='Library/Mobile Documents/com~apple~CloudDocs'

seed() {  # seed <case> <relative SSH dir under the iCloud root, or "">
  local h="$T/$1"
  mkdir -p "$h/.ssh"
  if [ -n "${2:-}" ]; then
    mkdir -p "$h/$IC/$2"
    ssh-keygen -q -t ed25519 -N '' -f "$h/$IC/$2/id_ed25519"
    printf 'github.com ssh-ed25519 AAAA\n' > "$h/$IC/$2/known_hosts"
  fi
  printf '%s' "$h"
}

run() {  # run <label> <home> <arg the flake would pass>
  printf '%-28s ' "$1"
  HOME="$2" bash "$W/scripts/sync-ssh-keys.sh" --check "$3" 2>&1 | head -3 | sed "s#$2#<home>#g" | tr '\n' '|'
  echo
}

NEWP='Documents/[90] System/SSH'
h_new="$(seed new-only "$NEWP")"
h_old="$(seed old-only 'SSH')"
h_none="$(seed no-folder '')"

run "new path only"  "$h_new"  "$h_new/$IC/$NEWP"
run "retired root only" "$h_old" "$h_old/$IC/$NEWP"
run "neither"        "$h_none" "$h_none/$IC/$NEWP"

echo
echo "-- a real sync (not --check) into each scratch home --"
for c in new-only old-only; do
  printf '%-28s ' "$c"
  HOME="$T/$c" bash "$W/scripts/sync-ssh-keys.sh" "$T/$c/$IC/$NEWP" 2>&1 | tr '\n' '|'
  printf ' => ~/.ssh: %s\n' "$(ls -1 "$T/$c/.ssh" | tr '\n' ' ')"
done
