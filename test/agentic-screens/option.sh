#!/usr/bin/env bash
# sc.agenticScreens.repo reaches the scripts: Nix renders it into the paths
# file as SC_AGENTIC_SCREENS_REPO, which scripts/agentic-screens-install.sh
# reads (install.sh section 14 holds that half).
#
# WHY (2026-12-28). The installer derived the repository's owner from the
# owner file's repoUrl. Settings kept as plain files in a cloud folder have no
# repoUrl, so on such a Mac every update was skipped with "no repository to
# build from" and the only way out was an environment variable nobody sets
# for a scheduled job.
#
# Needs nix (it evaluates the real flake); exits 77 without it.
# RC and OUT are read inside the strings check evaluates.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); echo "  PASS  $1"; else FAIL=$((FAIL + 1)); echo "  FAIL  $1"; fi; }

command -v nix >/dev/null 2>&1 || PATH="/nix/var/nix/profiles/default/bin:$PATH"
command -v nix >/dev/null 2>&1 || { echo "SKIP  nix is not installed"; exit 77; }
# shellcheck source=test/lib/hosts.sh
. "$W/test/lib/hosts.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# paths_env <module text>: the paths file of a declared host with that module.
paths_env() {
  nix eval --raw "git+file://$W#darwinConfigurations.$REG_ANY" --apply \
    "c: (c.extendModules { modules = [ $1 ]; }).config.environment.etc.\"system-config/paths.env\".text" 2>"$T/err"
}

echo "1. unset: the paths file says nothing"
OUT="$(paths_env '{ }')"; RC=$?
check "the flake evaluates" '[ "$RC" = 0 ]'
check "no SC_AGENTIC_SCREENS_REPO line" '! grep -q "^SC_AGENTIC_SCREENS_REPO=" <<<"$OUT"'

echo "2. set: one line, the declared value"
OUT="$(paths_env '{ sc.agenticScreens.repo = "example-owner/agentic-screens"; }')"; RC=$?
check "the flake evaluates" '[ "$RC" = 0 ]'
check "the line carries owner/name in single quotes" \
  "[ \"\$(grep -c \"^SC_AGENTIC_SCREENS_REPO='example-owner/agentic-screens'\$\" <<<\"\$OUT\")\" = 1 ]"

echo "3. a value that is not owner/name is refused at evaluation"
for bad in '"just-a-name"' '"owner/name with space"' "\"owner/na'me\"" '"https://example.org/owner/name.git"'; do
  OUT="$(paths_env "{ sc.agenticScreens.repo = $bad; }")"; RC=$?
  check "refused: $bad" '[ "$RC" != 0 ] && grep -q "agenticScreens.repo" "$T/err"'
done

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
