#!/usr/bin/env bash
# Round-3 security review H5, the version half: the npx/uvx-started MCP servers
# were named `<package>@latest`, so every server start ran whatever the registry
# served that moment. They now name an exact version, resolved at a switch and
# recorded (scripts/mcp-pins-latest.sh, scripts/lib/mcp-pins.sh), on the rule
# mcp-remote already follows. Offline: stub npm, stub curl (PyPI), stub
# generator, scratch HOME; then the real generator reading the records.
#
#   bash test/mcp/mcp-pins.sh
# Variables set here are read inside the check strings.
# shellcheck disable=SC2034
set -uo pipefail

W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PERSONAL_HOST=testhost
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

FLOORS="$W/mcp-package-floors.json"
floor_of() { jq -r --arg p "$1" '.packages[$p].floor' "$FLOORS"; }
APPLE_FLOOR="$(floor_of apple-mcp)"; EVENTS_FLOOR="$(floor_of mcp-server-apple-events)"
C7_FLOOR="$(floor_of '@upstash/context7-mcp')"; PROM_FLOOR="$(floor_of prometheus-mcp-server)"

echo "0. the floors file"
# jq programs are kept in variables so no check string has to carry their quoting.
Q_BAD_FLOOR='[.packages[] | .floor | select(test("^[0-9]+[.][0-9]+[.][0-9]+$") | not)] | length'
Q_BAD_ENTRY='[.packages[] | select(((.var | test("^[a-z][a-z0-9_]*$")) and (.registry == "npm" or .registry == "pypi")) | not)] | length'
Q_PLACEHOLDERS='[.servers[].args[]? | select(type == "string" and test("^[$][a-z0-9_]+_mcp$")) | ltrimstr("$")] | unique | .[]'
check "every floor is a plain x.y.z" '[ "$(jq -r "$Q_BAD_FLOOR" "$FLOORS")" = 0 ]'
check "every package has a var and a known registry" '[ "$(jq -r "$Q_BAD_ENTRY" "$FLOORS")" = 0 ]'
check "no registry file names @latest" '! grep -n "@latest" "$W/mcp-registry.json" "$W/hosts/roles/"*.mcp-registry.json >/dev/null 2>&1'
missing=""
for v in $(jq -r "$Q_PLACEHOLDERS" "$W/mcp-registry.json"); do
  jq -e --arg v "$v" '[.packages[] | select(.var == $v)] | length > 0' "$FLOORS" >/dev/null || missing="$missing $v"
done
check "every package placeholder the registry uses has a floor" '[ -z "$missing" ]'
check "and the registry does use some" '[ -n "$(jq -r "$Q_PLACEHOLDERS" "$W/mcp-registry.json")" ]'

# ---- the stubs -------------------------------------------------------------
BIN="$T/bin"; mkdir -p "$BIN"
cat >"$BIN/npm" <<'STUB'
#!/usr/bin/env bash
printf 'npm %s\n' "$*" >> "$STUB/calls"
[ "$1 $3" = "view version" ] || exit 64
[ ! -e "$STUB/npm-hangs" ] || exec sleep 30
f="$STUB/npm-$(printf '%s' "$2" | tr '/@' '__')"
[ -f "$f" ] || exit 1
cat "$f"
STUB
cat >"$BIN/curl" <<'STUB'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >> "$STUB/calls"
url=""; for a in "$@"; do case "$a" in https://*) url="$a" ;; esac; done
pkg="${url#https://pypi.org/pypi/}"; pkg="${pkg%/json}"
f="$STUB/pypi-$pkg"
[ -f "$f" ] || exit 22
printf '{"info":{"version":"%s"}}\n' "$(cat "$f")"
STUB
cat >"$BIN/generator" <<'STUB'
#!/usr/bin/env bash
printf 'generate %s\n' "$*" >> "$STUB/calls"
[ ! -e "$STUB/generate-fails" ]
STUB
chmod +x "$BIN"/*

fresh() { rm -rf "${T:?}/home" "${T:?}/stub"; mkdir -p "$T/home" "$T/stub"; export STUB="$T/stub"; : > "$STUB/calls"; }
answer() { printf '%s\n' "$2" > "$STUB/$1"; }   # answer npm-apple-mcp 9.0.0
run() {
  OUT="$(HOME="$T/home" MP_NPM="$BIN/npm" MP_CURL="$BIN/curl" MP_GENERATOR="$BIN/generator" bash "$W/scripts/mcp-pins-latest.sh" "$@" 2>&1)"; RC=$?
}
rec() { head -n 1 "$T/home/.cache/system-config/mcp-pin-$1" 2>/dev/null; }
gens() { grep -c '^generate' "$STUB/calls"; }
bump() { printf '%s' "$1" | awk -F. '{ printf "%d.%d.%d", $1+1, $2, $3 }'; }
ABOVE_APPLE="$(bump "$APPLE_FLOOR")"; ABOVE_EVENTS="$(bump "$EVENTS_FLOOR")"
ABOVE_C7="$(bump "$C7_FLOOR")"; ABOVE_PROM="$(bump "$PROM_FLOOR")"

echo "1. newer releases are recorded, one generator run for all of them"
fresh
answer npm-apple-mcp "$ABOVE_APPLE"; answer npm-mcp-server-apple-events "$ABOVE_EVENTS"
answer npm-_upstash_context7-mcp "$ABOVE_C7"; answer pypi-prometheus-mcp-server "$ABOVE_PROM"
run testhost
check "exit 0" '[ "$RC" = 0 ]'
check "each registry was asked once" \
  '[ "$(grep -c "^npm view " "$STUB/calls")" = 3 ] && [ "$(grep -c "^curl .*pypi.org/pypi/prometheus-mcp-server/json" "$STUB/calls")" = 1 ]'
check "each package has its own record" \
  '[ "$(rec apple-mcp)" = "$ABOVE_APPLE" ] && [ "$(rec mcp-server-apple-events)" = "$ABOVE_EVENTS" ] && [ "$(rec _upstash_context7-mcp)" = "$ABOVE_C7" ] && [ "$(rec prometheus-mcp-server)" = "$ABOVE_PROM" ]'
check "the configs were regenerated ONCE, for the host given" '[ "$(gens)" = 1 ] && grep -q "^generate testhost$" "$STUB/calls"'
check "it says what moved" 'grep -q "apple-mcp $APPLE_FLOOR -> $ABOVE_APPLE" <<<"$OUT"'
run testhost
check "the same answers again: current, nothing regenerated" '[ "$(gens)" = 1 ] && grep -q "already current" <<<"$OUT"'
check "and a current run warns about nothing" '! grep -q WARNING <<<"$OUT"'

echo "2. nothing to trust"
fresh; answer npm-apple-mcp "$ABOVE_APPLE"; run
check "no answer for the others: they stay at the floor, the one answered moves" \
  '[ "$(rec apple-mcp)" = "$ABOVE_APPLE" ] && [ ! -e "$T/home/.cache/system-config/mcp-pin-mcp-server-apple-events" ] && grep -q "gave no usable version" <<<"$OUT"'
check "one warning names every package left behind, for the switch summary (2026-12-22)" \
  '[ "$(grep -c WARNING <<<"$OUT")" = 1 ] && grep -q "WARNING: mcp pins: .*prometheus-mcp-server" <<<"$OUT" && ! grep WARNING <<<"$OUT" | grep -q apple-mcp'
: > "$T/behind"; TU_BEHIND_FILE="$T/behind" run
check "under tools-update they are one name in its not-updated line" \
  '[ "$(cat "$T/behind")" = "mcp pins" ] && ! grep -q WARNING <<<"$OUT"'
fresh; answer npm-apple-mcp '<html>503</html>'; run
check "a garbled answer changes nothing" '[ ! -e "$T/home/.cache/system-config/mcp-pin-apple-mcp" ] && [ "$(gens)" = 0 ]'
fresh; answer npm-apple-mcp "$(bump "$APPLE_FLOOR")-beta.1"; run
check "a pre-release is not a version" '[ ! -e "$T/home/.cache/system-config/mcp-pin-apple-mcp" ] && [ "$(gens)" = 0 ]'
fresh; answer npm-apple-mcp "0.0.1"; run
check "an answer below the floor is ignored and never recorded" \
  '[ ! -e "$T/home/.cache/system-config/mcp-pin-apple-mcp" ] && [ "$(gens)" = 0 ] && grep -q "older than the floor" <<<"$OUT"'
fresh; touch "$STUB/npm-hangs"; answer pypi-prometheus-mcp-server "$ABOVE_PROM"; t0=$(date +%s)
OUT="$(HOME="$T/home" MP_NPM="$BIN/npm" MP_CURL="$BIN/curl" MP_GENERATOR="$BIN/generator" MP_TIMEOUT=2 bash "$W/scripts/mcp-pins-latest.sh" 2>&1)"; RC=$?
check "an npm that hangs is stopped at the bound, per package, and PyPI is still asked" \
  '[ "$RC" = 0 ] && [ $(( $(date +%s) - t0 )) -lt 25 ] && [ -z "$(rec apple-mcp)" ] && [ "$(rec prometheus-mcp-server)" = "$ABOVE_PROM" ]'
check "no temporary file is left" '! ls "$T/home/.cache/system-config" | grep -q "tmp"'
fresh
OUT="$(HOME="$T/home" MP_NPM="$T/none" MP_CURL="$T/none" MP_GENERATOR="$BIN/generator" bash "$W/scripts/mcp-pins-latest.sh" 2>&1)"; RC=$?
check "no npm and no curl: exit 0, every package says it stays" '[ "$RC" = 0 ] && [ "$(grep -c "gave no usable version" <<<"$OUT")" = 4 ]'
fresh; answer npm-apple-mcp "$ABOVE_APPLE"; touch "$STUB/generate-fails"; run
check "a generator that fails is reported, never fatal, and the version is still recorded" \
  '[ "$RC" = 0 ] && [ "$(rec apple-mcp)" = "$ABOVE_APPLE" ] && grep -q "WARNING: .*regenerating the MCP configs failed" <<<"$OUT"'
fresh; answer npm-apple-mcp "$APPLE_FLOOR"; run
check "the floor itself: recorded for the reader, nothing regenerated" '[ "$(rec apple-mcp)" = "$APPLE_FLOOR" ] && [ "$(gens)" = 0 ]'

echo "3. the real generator reads the records"
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
layered_registry "$T/registry-personal.json" "$W/hosts/roles/personal.mcp-registry.json"
gen() {   # <tag> [package=value]...: the real generator in a scratch HOME; echoes that HOME
  local tag="$1" kv; shift
  local h="$T/gen-$tag"; mkdir -p "$h/.claude" "$h/.cache/system-config"; printf '{}\n' > "$h/.claude.json"
  for kv in "$@"; do printf '%s\n' "${kv#*=}" > "$h/.cache/system-config/mcp-pin-${kv%%=*}"; done
  HOME="$h" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" SC_PATHS_ENV="$T/no-such-paths.env" \
    SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 bash "$W/scripts/generate-mcp-config.sh" "$PERSONAL_HOST" personal "$T/registry-personal.json" >"$T/gen-$tag.log" 2>&1
  printf '%s' "$h"
}
# What each client's catalog names for one server: the args of its entry.
args_of() { jq -c --arg s "$2" '.mcpServers[$s].args' "$1/.config/system-config/mcp/claude/$2.json"; }
h="$(gen none)"
check "no record: apple-mcp names the floor" '[ "$(args_of "$h" apple)" = "[\"-y\",\"apple-mcp@$APPLE_FLOOR\"]" ]'
check "no record: apple-events, context7 and prometheus name their floors" \
  '[ "$(args_of "$h" apple-events)" = "[\"-y\",\"mcp-server-apple-events@$EVENTS_FLOOR\"]" ] && [ "$(args_of "$h" context7)" = "[\"-y\",\"@upstash/context7-mcp@$C7_FLOOR\"]" ] && jq -e ".mcpServers.prometheus.args | index(\"prometheus-mcp-server@$PROM_FLOOR\")" "$h/.config/system-config/mcp/claude/prometheus.json" >/dev/null'
check "no generated file of any client names @latest" '! grep -rIl "@latest" "$h" >/dev/null 2>&1'
h="$(gen above "apple-mcp=$ABOVE_APPLE" "_upstash_context7-mcp=$ABOVE_C7" "prometheus-mcp-server=$ABOVE_PROM")"
check "a recorded newer version is named, in Claude's, Codex's and agy's files" \
  '[ "$(args_of "$h" apple)" = "[\"-y\",\"apple-mcp@$ABOVE_APPLE\"]" ] && grep -q "apple-mcp@$ABOVE_APPLE" "$h/.codex/config.toml" && grep -q "context7-mcp@$ABOVE_C7" "$h/.config/system-config/mcp/agy/context7.json"'
check "a package with no record keeps its floor beside one that has" '[ "$(args_of "$h" apple-events)" = "[\"-y\",\"mcp-server-apple-events@$EVENTS_FLOOR\"]" ]'
check "the prometheus launcher line names the recorded uvx version" \
  'jq -e ".mcpServers.prometheus.args | index(\"prometheus-mcp-server@$ABOVE_PROM\")" "$h/.config/system-config/mcp/claude/prometheus.json" >/dev/null'
h="$(gen below "apple-mcp=0.0.1")"
check "a record below the floor: the floor" '[ "$(args_of "$h" apple)" = "[\"-y\",\"apple-mcp@$APPLE_FLOOR\"]" ]'
h="$(gen junk 'apple-mcp=latest; rm -rf /')"
check "a record that is not a version: the floor" '[ "$(args_of "$h" apple)" = "[\"-y\",\"apple-mcp@$APPLE_FLOOR\"]" ]'
h="$(gen pre "apple-mcp=$(bump "$APPLE_FLOOR")-rc.1")"
check "a pre-release record: the floor" '[ "$(args_of "$h" apple)" = "[\"-y\",\"apple-mcp@$APPLE_FLOOR\"]" ]'
PLACEHOLDER_RE='"[$][a-z0-9_]+_mcp"'
check "the generator names no unresolved package placeholder in any generated file" \
  '! grep -rIlE "$PLACEHOLDER_RE" "$h/.config/system-config/mcp" "$h/.claude" "$h/.codex" >/dev/null 2>&1'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
