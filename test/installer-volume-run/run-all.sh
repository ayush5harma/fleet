#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export TEST_ROOT="$T"

# Measured 2026-10-15: the supplied Parallels Install.app exited 19; the
# published cask copies the signed product and runs its inittool. Mock only
# mount, privilege and product initialization; exercise staging and pinning.
cat > "$T/mockroot" <<'SH'
#!/bin/bash
case "$1" in
  /usr/sbin/chown) exit 0 ;;
  hdiutil)
    shift
    printf '%s %s\n' "$1" "${*:2}" >> "$TEST_ROOT/hdiutil.log"
    if [ "$1" = attach ]; then printf 'disk99\tApple_HFS\t/Volumes/Test Vendor\n'; fi
    exit 0 ;;
  *) exec "$@" ;;
esac
SH
chmod +x "$T/mockroot"
printf 'test disk image bytes\n' > "$T/source.dmg"
PIN="$(/usr/bin/shasum -a 256 "$T/source.dmg")"; PIN="${PIN%% *}"
# shellcheck disable=SC2034  # The sourced production functions read these globals.
CURRENT_DEST='testhost/TestVendor.dmg'
# shellcheck disable=SC2034  # The sourced production functions read these globals.
INSTALLER_PREFIX=("$T/mockroot")
manifest_field() {
  case "$2" in
    .inittool_init) printf 'true\n' ;;
    .sha256) printf '%s\n' "$PIN" ;;
    .install_team_id) printf '4C6364ACXT\n' ;;
    .install_app) printf 'Parallels Desktop.app\n' ;;
    .run) : ;;
    .embedded_pkg) : ;;
  esac
}
ensure_sudo() { return 0; }
install_signed_product_app() {
  printf '%s|%s|%s\n' "$1" "$2" "$3" > "$T/run-path"
  [ "${FAIL_PRODUCT:-0}" -eq 0 ]
}

# Source only the two functions under test; the full script also performs
# system reconciliation when loaded, which this fixture must never start.
# shellcheck disable=SC1090
. <(awk '/^install_dmg\(\) \{/{p=1} p{print} /^\}/{if(p)exit}' "$ROOT/scripts/install-apps.sh")
# shellcheck disable=SC1090
. <(awk '/^detach_image\(\) \{/{p=1} p{print} /^\}/{if(p)exit}' "$ROOT/scripts/install-apps.sh")
# shellcheck disable=SC1090
. <(awk '/^stop_vendor_heartbeat\(\) \{/{p=1} p{print} /^\}/{if(p)exit}' "$ROOT/scripts/install-apps.sh")
# shellcheck disable=SC1090
. <(awk '/^exact_rename_app\(\) \{/{p=1} p{print} /^\}/{if(p)exit}' "$ROOT/scripts/install-apps.sh")
# shellcheck disable=SC1090
. <(awk '/^rollback_signed_product_app\(\) \{/{p=1} p{print} /^\}/{if(p)exit}' "$ROOT/scripts/install-apps.sh")
# shellcheck disable=SC1090
. <(awk '/^product_initialized\(\) \{/{p=1} p{print} /^\}/{if(p)exit}' "$ROOT/scripts/install-apps.sh")
# shellcheck disable=SC1090
. <(awk '/^finish_signed_product_app\(\) \{/{p=1} p{print} /^\}/{if(p)exit}' "$ROOT/scripts/install-apps.sh")

install_dmg "$T/source.dmg" > "$T/out"
attach_line="$(rg '^attach ' "$T/hdiutil.log")"
image_path="${attach_line##* }"
if [[ "$image_path" != /private/var/tmp/install-apps-image.*.dmg ]] \
   || [ "$image_path" = "$T/source.dmg" ] \
   || [ "$(cat "$T/run-path")" != '/Volumes/Test Vendor/Parallels Desktop.app|Parallels Desktop.app|4C6364ACXT' ] \
   || [ -e "$(dirname "$image_path")" ] \
   || ! rg -q '^detach ' "$T/hdiutil.log"; then
  printf 'FAIL: signed product did not use a pinned staged DMG volume, or cleanup failed\n' >&2
  exit 1
fi

PIN="$(printf '0%.0s' {1..64})"
: > "$T/hdiutil.log"
if install_dmg "$T/source.dmg" > "$T/bad-out" \
   || [ -s "$T/hdiutil.log" ] \
   || ! rg -q 'differs from its pinned SHA-256' "$T/bad-out"; then
  printf 'FAIL: wrong SHA-256 reached the mount or product initializer\n' >&2
  exit 1
fi

PIN="$(/usr/bin/shasum -a 256 "$T/source.dmg")"; PIN="${PIN%% *}"
FAIL_PRODUCT=1
: > "$T/hdiutil.log"
if install_dmg "$T/source.dmg" > "$T/failed-product-out" \
   || ! rg -q '^detach ' "$T/hdiutil.log"; then
  printf 'FAIL: failed product initialization reported success or left the image mounted\n' >&2
  exit 1
fi

# /Applications is admin-writable on the personal Mac. The temporary product ACL must
# deny an admin's rename without preventing ordinary writes inside the app.
mkdir -p "$T/Protected.app"
chmod +a 'group:admin deny delete' "$T/Protected.app"
if mv "$T/Protected.app" "$T/Replaced.app" 2>/dev/null \
   || ! touch "$T/Protected.app/vendor-output"; then
  printf 'FAIL: temporary product ACL did not protect the app entry\n' >&2
  exit 1
fi
chmod -a 'group:admin deny delete' "$T/Protected.app"
if ! mv "$T/Protected.app" "$T/Replaced.app"; then
  printf 'FAIL: temporary product ACL could not be removed\n' >&2
  exit 1
fi

mkdir -p "$T/source.app" "$T/occupied.app"
touch "$T/occupied.app/attacker-file"
if /usr/bin/python3 -c 'import os,sys; os.rename(sys.argv[1],sys.argv[2])' \
     "$T/source.app" "$T/occupied.app" 2>/dev/null \
   || [ -d "$T/occupied.app/source.app" ]; then
  printf 'FAIL: exact-destination rename nested into an existing bundle\n' >&2
  exit 1
fi

mkdir -p "$T/apps/Parallels Desktop.app/Contents/MacOS" "$T/backup/previous-Parallels Desktop.app"
touch "$T/apps/Parallels Desktop.app/new-marker" "$T/backup/previous-Parallels Desktop.app/old-marker"
mkdir -p "$T/backup/previous-Parallels Desktop.app/Contents/MacOS"
touch "$T/backup/previous-Parallels Desktop.app/Contents/MacOS/inittool" \
  "$T/backup/previous-Parallels Desktop.app/Contents/MacOS/prlctl"
chmod +x "$T/backup/previous-Parallels Desktop.app/Contents/MacOS/inittool" \
  "$T/backup/previous-Parallels Desktop.app/Contents/MacOS/prlctl"
touch "$T/apps/Parallels Desktop.app/Contents/MacOS/inittool"
chmod +x "$T/apps/Parallels Desktop.app/Contents/MacOS/inittool"
if product_initialized "$T/apps/Parallels Desktop.app" \
   || finish_signed_product_app "$T/apps/Parallels Desktop.app" "$T/backup"; then
  printf 'FAIL: incomplete product discarded previous bundle\n' >&2
  exit 1
fi
touch "$T/apps/Parallels Desktop.app/Contents/MacOS/prlctl"
chmod +x "$T/apps/Parallels Desktop.app/Contents/MacOS/prlctl"
if ! product_initialized "$T/apps/Parallels Desktop.app" \
   || ! rollback_signed_product_app "$T/apps/Parallels Desktop.app" \
       "$T/backup/previous-Parallels Desktop.app" "$T/backup/failed-Parallels Desktop.app" > "$T/rollback-out" \
   || [ ! -f "$T/apps/Parallels Desktop.app/old-marker" ] \
   || [ ! -f "$T/backup/failed-Parallels Desktop.app/new-marker" ]; then
  printf 'FAIL: failed initialization did not restore old bundle and retain failed new one\n' >&2
  exit 1
fi
mkdir -p "$T/success-backup"
if ! finish_signed_product_app "$T/apps/Parallels Desktop.app" "$T/success-backup" \
   || [ -d "$T/success-backup" ] || [ ! -d "$T/backup/failed-Parallels Desktop.app" ]; then
  printf 'FAIL: complete product did not permit backup cleanup\n' >&2
  exit 1
fi

# A TERM-ignoring helper must not hold up the vendor exit result. This uses
# a shell built-in loop so KILL cannot leave a sleep child behind in the test.
bash -c 'trap "" TERM; while :; do :; done' &
heartbeat_pid=$!
sleep 0.1
kill -TERM "$heartbeat_pid"
if ! kill -0 "$heartbeat_pid" 2>/dev/null; then
  printf 'FAIL: heartbeat fixture did not ignore TERM\n' >&2
  exit 1
fi
start=$SECONDS
stop_vendor_heartbeat "$heartbeat_pid"
if kill -0 "$heartbeat_pid" 2>/dev/null || [ $((SECONDS - start)) -gt 2 ]; then
  printf 'FAIL: TERM-ignoring heartbeat blocked vendor result\n' >&2
  exit 1
fi

printf '9 passed, 0 failed\n'
