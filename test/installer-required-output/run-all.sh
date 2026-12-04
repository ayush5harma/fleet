#!/usr/bin/env bash
# The installer libraries are bash 4+ (install-apps runs under the Nix bash).
# Under /bin/bash 3.2 an empty "${INSTALLER_PREFIX[@]}" is unbound and the
# suite exited 0 without running its check, so it runs under the Nix bash or
# fails (review round 2 nit).
if [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  for b in /run/current-system/sw/bin/bash "/etc/profiles/per-user/${USER:-$(id -un)}/bin/bash" /nix/var/nix/profiles/default/bin/bash; do
    [ -x "$b" ] && exec "$b" "$0" "$@"
  done
  printf 'FAIL: needs bash 4 or later; this is %s\n' "$BASH_VERSION" >&2
  exit 1
fi
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

# A vendor installer app is staged alone: never a sibling bundle from the
# same image. (The "produces" check this suite also covered moved into
# install-apps.sh itself, where a missing declared bundle now fails every
# entry: test/installer-copy-apps, case 8.)
. "$ROOT/scripts/lib/installers.sh"

mkdir -p "$T/image/Install.app" "$T/image/Product.app" "$T/stage-app"
INSTALLER_PREFIX=()
stage_vendor_payload "$T/image/Install.app" "$T/stage-app"
if [ ! -d "$T/stage-app/Install.app" ] || [ -e "$T/stage-app/Product.app" ]; then
  printf 'FAIL: vendor-app staging included an unrelated sibling\n' >&2
  exit 1
fi

printf '1 passed, 0 failed\n'
