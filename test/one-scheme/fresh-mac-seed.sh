#!/usr/bin/env bash
# fresh-mac-vm prepare, against a scratch state directory: does the seed it
# builds carry the iCloud layout the flake now declares? No VM is created or
# touched -- prepare only writes the seed and its seed.env.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
FRESH_MAC_VM_STATE="$T/state" FRESH_MAC_VM_LOG="$T/log" \
  bash "$W/scripts/fresh-mac-vm.sh" prepare --age-key test --ssh-key deploy 2>&1 | tail -8
echo "--- the seed's layout ---"
find "$T/state/seed" | sed "s#$T/state/seed#<seed>#" | sort
echo "--- modes ---"
find "$T/state/seed" -type f -exec /usr/bin/stat -f '%A %N' {} + | sed "s#$T/state/seed#<seed>#" | sort
echo "--- directory modes ---"
find "$T/state/seed" -type d -exec /usr/bin/stat -f '%A %N' {} + | sed "s#$T/state/seed#<seed>#" | sort
