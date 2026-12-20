#!/usr/bin/env bash
# The `pending` item for a Mac where Claude Code is set up but the program is
# not there: sc.features.claudeCode on, and tools-update (the only thing in
# this flake that installs it) off or not yet run. The `recommended` preset is
# exactly that Mac. Runs the REAL pending-setup.sh with a scratch HOME, a
# scratch paths.env (SC_PATHS_ENV) and PENDING_CLAUDE_BIN, so the answer never
# depends on what this Mac has installed or which toggles it has.
#
#   bash test/pending/claude-missing.sh
# out is read inside the check strings.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PS="$W/scripts/pending-setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

mkdir -p "$T/home" "$T/bin"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/claude"; chmod +x "$T/bin/claude"
ENVF="$T/paths.env"

# pend <features off> <PENDING_CLAUDE_BIN value>: the other seams point the
# checks that would ask this Mac something (the privacy database, tailscaled,
# the agent screens app) at files that do not exist.
pend() {
  printf "SC_FEATURES_OFF='%s'\n" "$1" > "$ENVF"
  HOME="$T/home" SC_PATHS_ENV="$ENVF" PENDING_CLAUDE_BIN="$2" \
    PENDING_AGENTIC_SCREENS_APP="$T/absent.app" PENDING_TCC_DB="$T/absent.db" \
    PENDING_AGENT_SCREEN_VERDICT="$T/absent.tsv" PENDING_AGENTIC_SCREENS_RESULT="$T/absent.result" \
    PENDING_TAILSCALED_PLIST="$T/absent.plist" bash "$PS" 2>&1
}
missing() { grep -q "Claude Code is set up but not installed" <<<"$1"; }

echo "1. claudeCode on, no program"
out=$(pend "toolsUpdate nixGc" "")
check "toolsUpdate off: the item is there" 'missing "$out"'
check "... it names the toggle that would install it" 'grep -q "sc.features.toolsUpdate is off" <<<"$out"'
check "... and offers no installer piped into a shell" '! grep -A1 "Claude Code is set up but not installed" <<<"$out" | grep -Eq "curl|[|] *(ba)?sh"'
out=$(pend "nixGc" "")
check "toolsUpdate on: the item points at tools-update" 'missing "$out" && grep -A1 "not installed yet" <<<"$out" | grep -q "[$] tools-update"'
out=$(pend "toolsUpdate" "$T/bin/gone")
check "a named program that is not there counts as missing" 'missing "$out"'

echo "2. no item"
out=$(pend "toolsUpdate" "$T/bin/claude")
check "the program is there: no item" '! missing "$out"'
out=$(pend "claudeCode toolsUpdate" "")
check "claudeCode off: no item" '! missing "$out"'
mkdir -p "$T/home/.local/bin"; cp "$T/bin/claude" "$T/home/.local/bin/claude"
out=$(pend "toolsUpdate" "")
check "not on PATH but in ~/.local/bin: no item" '! missing "$out"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
