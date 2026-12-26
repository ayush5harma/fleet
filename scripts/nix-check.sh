#!/usr/bin/env bash
# nix-check: evaluate what this flake declares, before a switch builds it.
#
#   nix-check [nix options]
#
# The flake is the one the shell is in. When the declared clone is a flake of
# your own and the shell is in no flake, or in a project's own (one that does
# not call mkFleet), it is the declared one, as for nix-switch.
#
# In fleet or a fork: `nix flake check --no-build`, then the lint and
# public-tree checks are built (the two commands the shell alias ran until
# 2026-12-26, with any options given to the second, as the alias gave them).
#
# In a flake of your own (2026-12-26): it exports no checks of fleet's, and
# `nix flake check` does not evaluate darwinConfigurations, so every host is
# evaluated here by name. A lint or public-tree check the flake declares
# itself is built; one it does not declare is skipped and said.
set -uo pipefail

# shellcheck source=lib/checkout-layout.sh
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/checkout-layout.sh" \
  || { echo "nix-check: scripts/lib/checkout-layout.sh is missing beside this script" >&2; exit 1; }

case "${1:-}" in
  -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
esac

dir="$PWD"
while [ -n "$dir" ] && [ ! -f "$dir/flake.nix" ]; do dir="${dir%/*}"; done
declared="$(sc_declared_repo)"
if sc_own_flake "$declared" \
   && { [ -z "$dir" ] || { ! sc_fleet_tree "$dir" && ! grep -q mkFleet "$dir/flake.nix"; }; }; then
  dir="$declared"
fi

if ! sc_own_flake "$dir"; then
  nix flake check --no-build \
    && nix build .#checks.aarch64-darwin.lint .#checks.aarch64-darwin.public-tree --no-link "$@"
  exit
fi

[ -e "$dir/.git" ] || sc_cloud_reads_on "$0" "$@"
cd "$dir" || exit 1
echo "nix-check: $dir is a flake of your own"
# A folder in iCloud Drive (owner.nix cloud.config): iCloud may have evicted
# any file of it, and nix then fails with "Resource deadlock avoided".
if [ ! -e "$dir/.git" ]; then
  # shellcheck source=lib/fs.sh
  . "$SC_OWN_SCRIPTS/lib/fs.sh" || exit 1
  cloud_fetch_tree "$dir" 60 \
    || { echo "nix-check: FAILED: iCloud has not delivered every file of $dir (above); let it sync, then run nix-check again" >&2; exit 1; }
fi
nix flake check --no-build "$@" || { echo "nix-check: FAILED: nix flake check (above); fix it and run nix-check again" >&2; exit 1; }

hosts="$(nix eval --json .#darwinConfigurations --apply builtins.attrNames "$@" | jq -r '.[]')" \
  || { echo "nix-check: FAILED: the hosts could not be listed; run: nix eval .#darwinConfigurations --apply builtins.attrNames" >&2; exit 1; }
[ -n "$hosts" ] || { echo "nix-check: FAILED: this flake declares no host; add one to registry.nix" >&2; exit 1; }
failed=""
for h in $hosts; do
  if nix eval --raw ".#darwinConfigurations.$h.system.drvPath" "$@" >/dev/null; then
    echo "nix-check: $h evaluates"
  else
    echo "nix-check: FAILED: $h does not evaluate; run: nix eval --show-trace .#darwinConfigurations.$h.system.drvPath" >&2
    failed=1
  fi
done

# A flake with no checks output at all answers this with an error.
have="$(nix eval --json .#checks.aarch64-darwin --apply builtins.attrNames 2>/dev/null | jq -r '.[]' 2>/dev/null)" || have=""
build=() skipped=""
for c in lint public-tree; do
  case $'\n'"$have"$'\n' in
    *$'\n'"$c"$'\n'*) build+=(".#checks.aarch64-darwin.$c") ;;
    *) skipped="${skipped:+$skipped and }$c" ;;
  esac
done
[ -z "$skipped" ] || echo "nix-check: skipped: no $skipped check in this flake (fleet checks its own scripts)"
if [ "${#build[@]}" -gt 0 ]; then
  nix build "${build[@]}" --no-link "$@" || { echo "nix-check: FAILED: ${build[*]}" >&2; failed=1; }
fi
[ -z "$failed" ]
