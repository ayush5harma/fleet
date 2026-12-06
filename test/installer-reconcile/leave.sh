#!/usr/bin/env bash
# An entry dropped from the manifest must not uninstall an app the host's
# leave list names (common or the host's own): "leave" means hands off on
# both uninstall paths, the reconcile (phase 2) as well as the unmanaged
# sweep (phase 3). Added when an app's upstream vanished (2026-12-06) and the
# owner wanted the installed copy kept while the flake stops fetching it.
# The control is an app on no leave list, which the same run still trashes.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
I="$T/home/.local/state/nix-app-installer/installed"
mkdir -p "$I" "$T/cache/common"

cat > "$T/manifest.json" <<'J'
{
  "apps": {},
  "unmanaged": {
    "common": { "leave": ["Kept.app"] },
    "testhost": { "mode": "report", "leave": ["HostKept.app"] }
  }
}
J
# A scratch /Applications (APPS_ROOT), so the run never looks at the real one.
for a in Kept HostKept Gone; do
  printf 'sha=%s\nfingerprint=x\napp=%s.app\n' "$a" "$a" > "$I/common__$a.dmg"
  mkdir -p "$T/apps/$a.app/Contents"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.example.%s</string></dict></plist>\n' \
    "$a" > "$T/apps/$a.app/Contents/Info.plist"
done

APPS_ROOT="$T/apps" HOME="$T/home" bash "$ROOT/scripts/install-apps.sh" --dry-run \
  --manifest "$T/manifest.json" --host testhost "$T/cache" > "$T/out" 2>&1

pass=0; fail=0
check() { if "$@"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $*"; fi; }
check grep -Fq "keep Kept.app — on this host's leave list" "$T/out"
check grep -Fq "keep HostKept.app — on this host's leave list" "$T/out"
check bash -c '! grep -Fq "would trash: Kept.app" "$1"' _ "$T/out"
check bash -c '! grep -Fq "would trash: HostKept.app" "$1"' _ "$T/out"
check grep -Fq '[dry-run] would trash: Gone.app' "$T/out"
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || { cat "$T/out"; exit 1; }
