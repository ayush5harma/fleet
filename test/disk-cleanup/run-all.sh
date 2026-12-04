#!/usr/bin/env bash
# Proves the cleanup allowlist with an isolated cache; it never points at HOME.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
HOME="$TMP/home"
CACHE="$HOME/.cache/system-config"
mkdir -p "$CACHE/src" "$CACHE/installers/common"

old_src="$CACHE/src/example-0123456789abcdefghijklmnopqrstuv"
fresh_src="$CACHE/src/fresh-0123456789abcdefghijklmnopqrstuv"
locked_src="$CACHE/src/locked-0123456789abcdefghijklmnopqrstuv"
current_src="$CACHE/src/current-zyxwvutsrqponmlkjihgfedcba987654"
mkdir -p "$old_src" "$fresh_src" "$locked_src" "$current_src"
printf old >"$old_src/payload"
printf fresh >"$fresh_src/payload"
printf locked >"$locked_src/payload"
printf current >"$current_src/payload"
ln -s 99999 "$locked_src.lock"
for source in "$old_src" "$fresh_src" "$locked_src" "$current_src"; do
  printf '/nix/store/%s-source\n' "${source##*-}" > "$source/.sc-src-origin"
done
unmarked_src="$CACHE/src/unmarked-0123456789abcdefghijklmnopqrstuv"
mismatch_src="$CACHE/src/mismatch-0123456789abcdefghijklmnopqrstuv"
mkdir -p "$unmarked_src" "$mismatch_src"
printf '/nix/store/wrong-source\n' > "$mismatch_src/.sc-src-origin"
touch -t 202601010000 "$unmarked_src" "$mismatch_src"
touch -t 202601010000 "$old_src" "$locked_src" "$current_src"
cat >"$TMP/paths.env" <<'EOF'
SC_SRC_USAGE_METER='/nix/store/zyxwvutsrqponmlkjihgfedcba987654-source'
EOF

old_transfer="$CACHE/installers/common/.fetch-old"
fresh_transfer="$CACHE/installers/common/.fetch-fresh"
finished="$CACHE/installers/common/Keep.dmg"
printf old >"$old_transfer"; printf fresh >"$fresh_transfer"; printf keep >"$finished"
touch -t 202601010000 "$old_transfer"

run() { HOME="$HOME" DISK_CLEANUP_CACHE="$CACHE" DISK_CLEANUP_LOG="$TMP/cleanup.log" DISK_CLEANUP_PATHS_ENV="$TMP/paths.env" DISK_CLEANUP_SKIP_PACKAGE_CACHES=1 bash "$ROOT/scripts/disk-cleanup.sh" "$@"; }
assert_exists() { [ -e "$1" ] || [ -L "$1" ] || { echo "FAIL: expected $1" >&2; exit 1; }; }
assert_missing() { [ ! -e "$1" ] && [ ! -L "$1" ] || { echo "FAIL: expected removal of $1" >&2; exit 1; }; }

run --dry-run
assert_exists "$old_src"
assert_exists "$old_transfer"

HOME="$HOME" DISK_CLEANUP_CACHE="$CACHE" DISK_CLEANUP_LOG="$TMP/no-paths.log" DISK_CLEANUP_PATHS_ENV="$TMP/missing.env" DISK_CLEANUP_SKIP_PACKAGE_CACHES=1 bash "$ROOT/scripts/disk-cleanup.sh" --apply
assert_exists "$old_src"
run --apply
assert_missing "$old_src"
assert_missing "$old_transfer"
assert_exists "$fresh_src"
assert_exists "$locked_src"
assert_exists "$current_src"
assert_exists "$unmarked_src"
assert_exists "$mismatch_src"
assert_exists "$fresh_transfer"
assert_exists "$finished"

ln -s "$CACHE" "$TMP/symlinked-cache"
if HOME="$HOME" DISK_CLEANUP_CACHE="$TMP/symlinked-cache" DISK_CLEANUP_LOG="$TMP/nope.log" DISK_CLEANUP_SKIP_PACKAGE_CACHES=1 bash "$ROOT/scripts/disk-cleanup.sh" --apply >/dev/null 2>&1; then
  echo "FAIL: symlinked cache root was accepted" >&2; exit 1
fi

mv "$HOME/.cache" "$HOME/cloud-cache"
ln -s "$HOME/cloud-cache" "$HOME/.cache"
if run --apply >/dev/null 2>&1; then
  echo "FAIL: symlinked cache ancestor was accepted" >&2; exit 1
fi
assert_exists "$finished"
rm "$HOME/.cache"
mv "$HOME/cloud-cache" "$HOME/.cache"

mkdir -p "$TMP/bin"
printf '#!/bin/sh\nexit 42\n' >"$TMP/bin/uv"
chmod +x "$TMP/bin/uv"
printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/npm"
chmod +x "$TMP/bin/npm"
failed_transfer="$CACHE/installers/common/.fetch-failed-vendor"
printf old >"$failed_transfer"; touch -t 202601010000 "$failed_transfer"
HOME="$HOME" DISK_CLEANUP_CACHE="$CACHE" DISK_CLEANUP_LOG="$TMP/failure.log" DISK_CLEANUP_PATHS_ENV="$TMP/paths.env" DISK_CLEANUP_UV_BIN="$TMP/bin/uv" DISK_CLEANUP_NPM_BIN="$TMP/bin/npm" bash "$ROOT/scripts/disk-cleanup.sh" --apply
assert_missing "$failed_transfer"
grep -q 'uv cache prune returned 42; continuing' "$TMP/failure.log" || { echo "FAIL: vendor failure was not recorded" >&2; exit 1; }
echo "disk-cleanup: ok"
