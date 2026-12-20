#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export TEST_ROOT="$T"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); printf 'FAIL: %s\n' "$1" >&2; }
# check <name> <command...>: passes when the command succeeds
check() { local n="$1"; shift; if "$@"; then ok; else bad "$n"; fi; }

# Measured 2026-10-15: the supplied Parallels Install.app exited 19; the
# published cask copies the signed product and runs its inittool. Mock only
# mount, privilege and product initialization; exercise staging and pinning.
cat > "$T/mockroot" <<'SH'
#!/bin/bash
case "$1" in
  /usr/sbin/chown) exit 0 ;;
  /usr/bin/env)
    # The product's rename (perl, last two arguments: source, destination).
    # Real root is not stopped by a bundle's deny-delete ACE and the ACE travels
    # with the renamed bundle; this stand-in "root" is the test user, so it lifts
    # the ACE for the rename and puts it back on the destination.
    src="${*: -2:1}"; dst="${*: -1}"; acl=0
    if /bin/ls -lde "$src" 2>/dev/null | grep -q 'deny delete'; then
      acl=1; /bin/chmod -a 'group:admin deny delete' "$src"
    fi
    "$@" || { [ "$acl" -eq 0 ] || /bin/chmod +a 'group:admin deny delete' "$src"; exit 1; }
    [ "$acl" -eq 0 ] || /bin/chmod +a 'group:admin deny delete' "$dst"
    exit 0 ;;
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
attach_line="$(grep '^attach ' "$T/hdiutil.log")"
image_path="${attach_line##* }"
if [[ "$image_path" != /private/var/tmp/install-apps-image.*.dmg ]] \
   || [ "$image_path" = "$T/source.dmg" ] \
   || [ "$(cat "$T/run-path")" != '/Volumes/Test Vendor/Parallels Desktop.app|Parallels Desktop.app|4C6364ACXT' ] \
   || [ -e "$(dirname "$image_path")" ] \
   || ! grep -q '^detach ' "$T/hdiutil.log"; then
  bad "signed product did not use a pinned staged DMG volume, or cleanup failed"
else ok; fi

PIN="$(printf '0%.0s' {1..64})"
: > "$T/hdiutil.log"
if install_dmg "$T/source.dmg" > "$T/bad-out" \
   || [ -s "$T/hdiutil.log" ] \
   || ! grep -q 'differs from its pinned SHA-256' "$T/bad-out"; then
  bad "wrong SHA-256 reached the mount or product initializer"
else ok; fi

PIN="$(/usr/bin/shasum -a 256 "$T/source.dmg")"; PIN="${PIN%% *}"
FAIL_PRODUCT=1
: > "$T/hdiutil.log"
if install_dmg "$T/source.dmg" > "$T/failed-product-out" \
   || ! grep -q '^detach ' "$T/hdiutil.log"; then
  bad "failed product initialization reported success or left the image mounted"
else ok; fi

# The product's own install_signed_product_app, lifted from the script (the
# stand-in above is dropped), with the one hard-coded location it writes
# (/Applications) pointed at a scratch directory. Its codesign calls go through
# bounded_capture, stood in here (nothing in this suite is signed); everything
# else it does, the ACL included, is the real code on real files. Before
# 2026-12-13 this suite applied its own `chmod +a` and called
# `/usr/bin/python3 os.rename` and so tested macOS, not the product.
fn() { awk -v n="$2" '$0 == n "() {" { p = 1 } p { print } p && $0 == "}" { exit }' "$1"; }
body="$(fn "$ROOT/scripts/install-apps.sh" install_signed_product_app)"
seam='installed="/Applications/$app_name"'
case "$body" in
  *"$seam"*) ;;
  *) printf 'FAIL: install_signed_product_app no longer sets %s: update this suite\n' "$seam" >&2; exit 1 ;;
esac
APPS_DIR="$T/Applications"; mkdir -p "$APPS_DIR"
# shellcheck disable=SC2016  # the replacement is code for eval, expanded there
eval "${body//"$seam"/'installed="$APPS_DIR/$app_name"'}"
bounded_capture() {  # bounded_capture <secs> <step> <out> <cmd...>: codesign answers as a valid Apple-anchored product
  local out="$3"; shift 3
  case "$*" in
    *"codesign --verify"*) return "${CODESIGN_RC:-0}" ;;
    *"codesign -dv"*) printf 'TeamIdentifier=4C6364ACXT\n' > "$out"; return 0 ;;
  esac
  return 1
}
# The vendor's volume: an app whose inittool reports, from inside the run, what an
# admin's process could do to the bundle at that moment.
VOL="$T/vol/Parallels Desktop.app"
mkdir -p "$VOL/Contents/MacOS"
cat > "$VOL/Contents/MacOS/inittool" <<'SH'
#!/bin/sh
b="${0%/Contents/MacOS/inittool}"
/bin/ls -lde "$b" > "$TEST_ROOT/inittool.acl"
/bin/mv "$b" "$b.swapped" 2>/dev/null; echo "mv=$?" > "$TEST_ROOT/inittool.rc"
/usr/bin/touch "$b/vendor-output"; echo "touch=$?" >> "$TEST_ROOT/inittool.rc"
[ ! -d "$b.swapped" ] || /bin/mv "$b.swapped" "$b"
exit 0
SH
printf '#!/bin/sh\nexit 0\n' > "$VOL/Contents/MacOS/prlctl"
chmod +x "$VOL/Contents/MacOS/inittool" "$VOL/Contents/MacOS/prlctl"
leak0="$( { /bin/ls -d /private/var/tmp/install-apps-product.* 2>/dev/null || true; } | wc -l | tr -d ' ')"
INSTALLER_PREFIX=("$T/mockroot")
install_signed_product_app "$VOL" 'Parallels Desktop.app' 4C6364ACXT > "$T/product-out" 2>&1; rc=$?
check "the product install succeeds on a verified, complete app" test "$rc" -eq 0
check "the app is placed at its destination" test -x "$APPS_DIR/Parallels Desktop.app/Contents/MacOS/inittool"
check "while inittool ran, the bundle carried the admin deny-delete ACL" grep -q 'deny delete' "$T/inittool.acl"
check "and an admin's rename of the bundle was refused" grep -qx 'mv=1' "$T/inittool.rc"
check "yet the vendor could still write inside the bundle" grep -qx 'touch=0' "$T/inittool.rc"
check "afterwards the temporary ACL is gone" sh -c '/bin/ls -lde "$1" >/dev/null 2>&1 && ! /bin/ls -lde "$1" | grep -q "deny delete"' _ "$APPS_DIR/Parallels Desktop.app"
check "and the app can be moved again" /bin/mv "$APPS_DIR/Parallels Desktop.app" "$APPS_DIR/Moved.app" 2>/dev/null
leak1="$( { /bin/ls -d /private/var/tmp/install-apps-product.* 2>/dev/null || true; } | wc -l | tr -d ' ')"
check "no root staging directory is left behind" test "$leak1" = "$leak0"
rm -rf "$APPS_DIR/Moved.app"
# A product that fails the Apple-anchored check is never placed.
CODESIGN_RC=1 install_signed_product_app "$VOL" 'Parallels Desktop.app' 4C6364ACXT > "$T/unsigned-out" 2>&1; rc=$?
check "a product that fails the signature check is refused" test "$rc" -ne 0
check "and nothing is placed" test ! -e "$APPS_DIR/Parallels Desktop.app"

# exact_rename_app (the product's, perl's rename(2)): never nests into an existing bundle.
mkdir -p "$T/source.app" "$T/occupied.app"
touch "$T/occupied.app/attacker-file"
# shellcheck disable=SC2034  # read by exact_rename_app
INSTALLER_PREFIX=()
if exact_rename_app "$T/source.app" "$T/occupied.app" 2>/dev/null || [ -d "$T/occupied.app/source.app" ]; then
  bad "exact-destination rename nested into an existing bundle"
else ok; fi
check "and the source stays where it was" test -d "$T/source.app"
mkdir -p "$T/empty.app"
check "onto an empty directory it replaces it" exact_rename_app "$T/source.app" "$T/empty.app"
check "without nesting" test ! -e "$T/empty.app/source.app"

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
  bad "incomplete product discarded previous bundle"
else ok; fi
touch "$T/apps/Parallels Desktop.app/Contents/MacOS/prlctl"
chmod +x "$T/apps/Parallels Desktop.app/Contents/MacOS/prlctl"
if ! product_initialized "$T/apps/Parallels Desktop.app" \
   || ! rollback_signed_product_app "$T/apps/Parallels Desktop.app" \
       "$T/backup/previous-Parallels Desktop.app" "$T/backup/failed-Parallels Desktop.app" > "$T/rollback-out" \
   || [ ! -f "$T/apps/Parallels Desktop.app/old-marker" ] \
   || [ ! -f "$T/backup/failed-Parallels Desktop.app/new-marker" ]; then
  bad "failed initialization did not restore old bundle and retain failed new one"
else ok; fi
mkdir -p "$T/success-backup"
if ! finish_signed_product_app "$T/apps/Parallels Desktop.app" "$T/success-backup" \
   || [ -d "$T/success-backup" ] || [ ! -d "$T/backup/failed-Parallels Desktop.app" ]; then
  bad "complete product did not permit backup cleanup"
else ok; fi

# A TERM-ignoring helper must not hold up the vendor exit result. This uses
# a shell built-in loop so KILL cannot leave a sleep child behind in the test.
# The helper says when its trap is set (a file), and we wait for that, bounded.
bash -c 'trap "" TERM; : > "$1"; while :; do :; done' _ "$T/hb-ready" &
heartbeat_pid=$!
for _ in $(seq 1 200); do [ -e "$T/hb-ready" ] && break; /bin/sleep 0.05; done
kill -TERM "$heartbeat_pid"
if ! kill -0 "$heartbeat_pid" 2>/dev/null; then
  bad "heartbeat fixture did not ignore TERM"
else
  start=$SECONDS
  stop_vendor_heartbeat "$heartbeat_pid"
  if kill -0 "$heartbeat_pid" 2>/dev/null || [ $((SECONDS - start)) -gt 2 ]; then
    bad "TERM-ignoring heartbeat blocked vendor result"
  else ok; fi
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
