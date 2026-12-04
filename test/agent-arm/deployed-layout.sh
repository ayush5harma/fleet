#!/usr/bin/env bash
# agent-arm must find model-brain when both are deployed WITHOUT the .sh
# extension (~/.local/bin), not only beside it in the repo. Measured
# 2026-09-27: a sibling-only lookup of model-brain.sh made every tier empty.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"
PASS=0; FAIL=0
check() { local n="$1"; shift; if "$@"; then PASS=$((PASS+1)); echo "  PASS  $n"; else FAIL=$((FAIL+1)); echo "  FAIL  $n"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cp "$ROOT/scripts/agent-arm.sh" "$T/agent-arm"; cp "$ROOT/scripts/model-brain.sh" "$T/model-brain"
cp "$ROOT/model-brain.json" "$T/" 2>/dev/null || true
chmod +x "$T/agent-arm" "$T/model-brain"
# Deployed, fleet is the dispatcher linked beside them (it finds its library
# through the link's real path) and codex's tiers come from its inventory; a
# fixture stands in for it, so the result does not depend on this host's codex.
ln -s "$ROOT/scripts/fleet.py" "$T/fleet"
mkdir -p "$T/fleet-cache"; cp "$ROOT/test/model-brain/inventory.json" "$T/fleet-cache/inventory.json"
export FLEET_CACHE_DIR="$T/fleet-cache" FLEET_CONFIG_DIR="$T/fleet-config" FLEET_STATE_DIR="$T/fleet-state"
out="$(PATH="$T:/usr/bin:/bin:$PATH" bash "$T/agent-arm" --list 2>&1)"
check "no missing-resolver error" test -z "$(grep -F 'No such file' <<<"$out")"
check "claude tiers resolved" grep -qE '^claude\s+available\s+explore=[a-z]' <<<"$out"
# `available` is `command -v codex` on PATH (agent-arm.sh `available()`), not
# paths.env: the work Mac declares no Codex and reports `codex missing` (as of
# 2026-10-07 it did, and this check failed there), the personal Mac reports `available`.
# Either way the tiers must still resolve, which is what a broken resolver
# loses, so the status is the one the host's own PATH implies and the tiers
# are asserted in both. The stub run below pins `available` on every host.
ARM_PATH="$T:/usr/bin:/bin:$PATH"
want=missing; PATH="$ARM_PATH" command -v codex >/dev/null 2>&1 && want=available
check "codex tiers resolved ($want on this host)" grep -qE "^codex\s+$want\s+explore=[a-z]" <<<"$out"
mkdir -p "$T/stub"; printf '#!/bin/sh\nexit 0\n' > "$T/stub/codex"; chmod +x "$T/stub/codex"
out="$(PATH="$T/stub:$ARM_PATH" bash "$T/agent-arm" --list 2>&1)"
check "codex is available, with tiers, once a codex is on PATH" grep -qE '^codex\s+available\s+explore=[a-z]' <<<"$out"
echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
