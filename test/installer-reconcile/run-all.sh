#!/usr/bin/env bash
# A manifest format migration must not uninstall an app when its replacement
# source is temporarily absent (Reveal zip -> dmg, measured 2026-09-22).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home/.local/state/nix-app-installer/installed" "$T/cache/common"

cat > "$T/manifest.json" <<'EOF'
{
  "apps": {
    "common/Reveal.dmg": {
      "path": "~/Library/Mobile Documents/com~apple~CloudDocs/Custom Apps/Common/Reveal.dmg",
      "produces": ["Reveal.app"]
    }
  },
  "unmanaged": { "common": { "leave": [] }, "testhost": { "mode": "report", "leave": [] } }
}
EOF
cat > "$T/home/.local/state/nix-app-installer/installed/common__Reveal.zip" <<'EOF'
sha=old-zip-content
fingerprint=old-appcast
app=Reveal.app
EOF

HOME="$T/home" bash "$ROOT/scripts/install-apps.sh" --dry-run \
  --manifest "$T/manifest.json" --host testhost "$T/cache" > "$T/out"

grep -Fq 'keep Reveal.app — vouched-for by another entry' "$T/out"
! grep -Fq '[dry-run] would trash: Reveal.app' "$T/out"
printf '2 passed, 0 failed\n'

# The switch must never remove the app it runs in.
bash "$ROOT/test/installer-reconcile/switch-ancestry.sh"

# A dropped entry keeps an app the leave list names.
bash "$ROOT/test/installer-reconcile/leave.sh"
