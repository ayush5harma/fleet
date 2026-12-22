#!/usr/bin/env bash
# scripts/mcp-remote-latest.sh against a scratch HOME, a stub npm and a stub
# generator: which version ends up in the cache, when the configs are
# regenerated, and that no answer, a garbled one or an older one changes
# nothing. Then the generator's own reading of that cache, through the real
# generate-mcp-config.sh in a scratch HOME (no network: it only reads the file).
#
#   bash test/mcp/mcp-remote-latest.sh
# Variables set here are read inside the check strings.
# shellcheck disable=SC2034
set -uo pipefail

W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# The registry gates servers by ROLE, so the generator is told the role and
# the host names here are invented: nothing in mcp-registry.json reads them.
PERSONAL_HOST=testhost
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

FLOOR="$(sed -n 's/^MCP_REMOTE="mcp-remote@\(.*\)"$/\1/p' "$W/scripts/generate-mcp-config.sh" | head -n 1)"
check "the generator's floor line is a plain x.y.z" 'printf "%s" "$FLOOR" | grep -Eq "^[0-9]+\.[0-9]+\.[0-9]+$"'
# A version above and one below the floor, whatever the floor is.
MAJOR="${FLOOR%%.*}"; ABOVE="$((MAJOR + 1)).0.0"; ABOVE2="$((MAJOR + 1)).0.1"; BELOW="0.0.1"

BIN="$T/bin"; mkdir -p "$BIN"
cat >"$BIN/npm" <<'STUB'
#!/usr/bin/env bash
printf 'npm %s\n' "$*" >> "$STUB/calls"
[ "$1 $2 $3" = "view mcp-remote version" ] || exit 64
[ ! -e "$STUB/npm-hangs" ] || exec sleep 30
[ -f "$STUB/answer" ] || exit 1
cat "$STUB/answer"
STUB
cat >"$BIN/generator" <<'STUB'
#!/usr/bin/env bash
MCP_REMOTE="mcp-remote@FLOOR"
printf 'generate %s\n' "$*" >> "$STUB/calls"
[ ! -e "$STUB/generate-fails" ]
STUB
sed -i '' "s/FLOOR/$FLOOR/" "$BIN/generator"
chmod +x "$BIN"/*

fresh() { rm -rf "${T:?}/home" "${T:?}/stub"; mkdir -p "$T/home" "$T/stub"; export STUB="$T/stub"; : > "$STUB/calls"; }
run() {
  OUT="$(HOME="$T/home" MR_NPM="$BIN/npm" MR_GENERATOR="$BIN/generator" bash "$W/scripts/mcp-remote-latest.sh" "$@" 2>&1)"; RC=$?
}
CACHE="$T/home/.cache/system-config/mcp-remote-version"
gens() { grep -c '^generate' "$STUB/calls"; }

echo "1. a newer release"
fresh; echo "$ABOVE" > "$STUB/answer"; run testhost
check "exit 0, and the registry was asked once" '[ "$RC" = 0 ] && [ "$(grep -c "^npm view mcp-remote version$" "$STUB/calls")" = 1 ]'
check "the cache holds the newer version" '[ "$(cat "$CACHE")" = "$ABOVE" ]'
check "the configs were regenerated once, for the host given" '[ "$(gens)" = 1 ] && grep -q "^generate testhost$" "$STUB/calls"'
check "it says what moved" 'grep -q "mcp-remote $FLOOR -> $ABOVE" <<<"$OUT"'
run testhost
check "the same answer again: current, nothing regenerated" '[ "$RC" = 0 ] && [ "$(gens)" = 1 ] && grep -q "already current" <<<"$OUT"'
check "and a current run warns about nothing" '! grep -q WARNING <<<"$OUT"'
echo "$ABOVE2" > "$STUB/answer"; run
check "the next release moves it again, and no host is passed on when none was given" \
  '[ "$(cat "$CACHE")" = "$ABOVE2" ] && [ "$(gens)" = 2 ] && [ "$(grep "^generate" "$STUB/calls" | tail -1)" = "generate " ]'

echo "2. nothing to trust"
rm -f "$STUB/answer"; run
check "no answer: the cache and the configs stay" '[ "$RC" = 0 ] && [ "$(cat "$CACHE")" = "$ABOVE2" ] && [ "$(gens)" = 2 ] && grep -q "gave no version" <<<"$OUT"'
check "it is a warning naming mcp-remote, for the switch summary (2026-12-22)" 'grep -q "WARNING: mcp-remote .*gave no version" <<<"$OUT"'
: > "$T/behind"; TU_BEHIND_FILE="$T/behind" run
check "under tools-update it is a name in the one not-updated line" \
  '[ "$(cat "$T/behind")" = mcp-remote ] && grep -q "gave no version" <<<"$OUT" && ! grep -q WARNING <<<"$OUT"'
printf '<html>503</html>\n' > "$STUB/answer"; run
check "a garbled answer changes nothing" '[ "$(cat "$CACHE")" = "$ABOVE2" ] && [ "$(gens)" = 2 ]'
echo "$((MAJOR + 2)).0.0-beta.1" > "$STUB/answer"; run
check "a pre-release is not a version" '[ "$(cat "$CACHE")" = "$ABOVE2" ] && [ "$(gens)" = 2 ]'
fresh; echo "$BELOW" > "$STUB/answer"; run
check "an answer below the floor is ignored and never cached" '[ "$RC" = 0 ] && [ ! -e "$CACHE" ] && [ "$(gens)" = 0 ] && grep -q "older than the floor" <<<"$OUT"'
fresh; touch "$STUB/npm-hangs"; t0=$(date +%s)
OUT="$(HOME="$T/home" MR_NPM="$BIN/npm" MR_GENERATOR="$BIN/generator" MR_TIMEOUT=2 bash "$W/scripts/mcp-remote-latest.sh" 2>&1)"; RC=$?
check "an npm that hangs is stopped at the bound" '[ "$RC" = 0 ] && [ $(( $(date +%s) - t0 )) -lt 15 ] && [ ! -e "$CACHE" ]'
check "no temporary file is left" '[ -z "$(ls -A "$T/home/.cache/system-config" 2>/dev/null)" ]'
fresh
OUT="$(HOME="$T/home" MR_NPM="$T/no-such-npm" MR_GENERATOR="$BIN/generator" bash "$W/scripts/mcp-remote-latest.sh" 2>&1)"; RC=$?
check "no npm: exit 0 and said so" '[ "$RC" = 0 ] && grep -q "WARNING: mcp-remote .*npm is not installed" <<<"$OUT"'

echo "3. the floor itself, and a failing generator"
fresh; echo "$FLOOR" > "$STUB/answer"; run
check "the floor is current: cached for the readers, nothing regenerated" '[ "$(cat "$CACHE")" = "$FLOOR" ] && [ "$(gens)" = 0 ] && grep -q "already current" <<<"$OUT"'
fresh; echo "$ABOVE" > "$STUB/answer"; touch "$STUB/generate-fails"; run
check "a generator that fails is reported, never fatal, and the version is still recorded" \
  '[ "$RC" = 0 ] && [ "$(cat "$CACHE")" = "$ABOVE" ] && grep -q "WARNING: .*regenerating the MCP configs failed" <<<"$OUT"'

echo "4. the real generator reads the cache"
# Rendered from what a personal Mac folds (the shared registry and its role's
# layer): Groww, whose entry carries a fixed callback port, lives in that layer.
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
layered_registry "$T/registry-personal.json" "$W/hosts/roles/personal.mcp-registry.json"
gen() {   # <tag> [cached version]: the real generator in a scratch HOME; echoes that HOME
  local h="$T/gen-$1"; mkdir -p "$h/.claude" "$h/.cache/system-config"; printf '{}\n' > "$h/.claude.json"
  [ -z "${2:-}" ] || printf '%s\n' "$2" > "$h/.cache/system-config/mcp-remote-version"
  HOME="$h" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" SC_PATHS_ENV="$T/no-such-paths.env" \
    SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 bash "$W/scripts/generate-mcp-config.sh" "$PERSONAL_HOST" personal "$T/registry-personal.json" >"$T/gen-$1.log" 2>&1
  printf '%s' "$h"
}
named() { grep -o 'mcp-remote@[^"]*' "$1/.codex/config.toml" | sort -u | tr '\n' ' '; }
h="$(gen none)";        check "no cache: every entry names the floor"            '[ "$(named "$h")" = "mcp-remote@$FLOOR " ]'
h="$(gen above "$ABOVE")"; check "a newer cached version: every entry names it"  '[ "$(named "$h")" = "mcp-remote@$ABOVE " ]'
h="$(gen below "$BELOW")"; check "a cached version below the floor: the floor"   '[ "$(named "$h")" = "mcp-remote@$FLOOR " ]'
h="$(gen junk "latest; rm -rf /")"; check "a cache that is not a version: the floor" '[ "$(named "$h")" = "mcp-remote@$FLOOR " ]'
check "growwmcp keeps its fixed callback port beside the shared version" \
  'grep -A5 "^\[mcp_servers.growwmcp\]$" "$T/gen-above/.codex/config.toml" | grep -Eq "\"mcp-remote@$ABOVE\",[[:space:]]*\"https://mcp.groww.in/mcp\",[[:space:]]*\"52155\""'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
