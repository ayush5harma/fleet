#!/usr/bin/env bash
# Round-3 security review H5, the approval half: every tool of apple, apple-events,
# claude-safari, safari-cleanroom and computer-use used to be pre-approved
# (Claude `mcp__<id>__*`, Codex default_tools_approval_mode = "approve", agy
# `mcp(<id>/*)`), so a page or message read through one could act through another
# with no prompt. A server that names `allow_tools` in the registry is now
# approved by tool name only, an empty list approves none, and the others ask.
#
#   bash test/mcp/allow-tools.sh
# The generator half is offline (scratch HOME, no network); the Claude half
# evaluates the real flake's home activation for a personal Mac, the role that
# turns on the servers narrowed here (test/lib/two-macs.sh).
# shellcheck disable=SC2034
set -uo pipefail

W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# run-all.sh seeds a PATH without the default Nix profile, where nix itself lives.
export PATH="$PATH:/nix/var/nix/profiles/default/bin"
PERSONAL_HOST=testhost
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

REGISTRY="$W/mcp-registry.json"
echo "0. the registry"
check "apple, safari-cleanroom and computer-use approve no tool" \
  '[ "$(jq -c "[.servers[] | select(.id == \"apple\" or .id == \"safari-cleanroom\" or .id == \"computer-use\") | .allow_tools] " "$REGISTRY")" = "[[],[],[]]" ]'
check "claude-safari approves exactly the bridge's three read-only tools" \
  '[ "$(jq -c ".servers[] | select(.id == \"claude-safari\") | .allow_tools" "$REGISTRY")" = "[\"claude_safari_tabs\",\"claude_safari_read\",\"claude_safari_screenshot\"]" ]'
check "apple-events approves only the one read-only tool" \
  '[ "$(jq -c ".servers[] | select(.id == \"apple-events\") | .allow_tools" "$REGISTRY")" = "[\"calendar_calendars\"]" ]'
check "every server that narrows its approval says why" \
  '[ "$(jq -r "[.servers[] | select(has(\"allow_tools\") and ((.allow_basis // \"\") == \"\"))] | length" "$REGISTRY")" = 0 ]'
check "context7 keeps the server-wide rule and says why" \
  '[ "$(jq -r ".servers[] | select(.id == \"context7\") | (has(\"allow_tools\") | not) and ((.allow_basis // \"\") != \"\")" "$REGISTRY")" = true ]'

# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
layered_registry "$T/registry-personal.json" "$W/hosts/roles/personal.mcp-registry.json"
H="$T/home"; mkdir -p "$H/.claude" "$H/.gemini/antigravity-cli"; printf '{}\n' > "$H/.claude.json"
HOME="$H" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" SC_PATHS_ENV="$T/no-such-paths.env" \
  SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 bash "$W/scripts/generate-mcp-config.sh" "$PERSONAL_HOST" personal "$T/registry-personal.json" >"$T/gen.log" 2>&1
AGY="$H/.gemini/antigravity-cli/settings.json"
CODEX="$H/.codex/config.toml"
agy_allow() { jq -r '.permissions.allow[] | select(startswith("mcp("))' "$AGY"; }

echo "1. agy: mcp(server/tool) rules"
check "the generator ran and wrote agy's settings" '[ -f "$AGY" ]'
check "claude-safari: its three read-only tools by name" \
  'agy_allow | grep -qx "mcp(claude-safari/claude_safari_tabs)" && agy_allow | grep -qx "mcp(claude-safari/claude_safari_read)" && agy_allow | grep -qx "mcp(claude-safari/claude_safari_screenshot)"'
check "claude-safari: no server-wide rule and no acting tool" \
  '! agy_allow | grep -qE "^mcp\(claude-safari/(\*|claude_safari_(navigate|click|fill|eval|upload))\)$"'
check "apple-events: calendar_calendars only" \
  'agy_allow | grep -qx "mcp(apple-events/calendar_calendars)" && [ "$(agy_allow | grep -c "^mcp(apple-events/")" = 1 ]'
check "apple, safari-cleanroom and computer-use: no rule at all" \
  '! agy_allow | grep -qE "^mcp\((apple|safari-cleanroom|computer-use)/"'
check "context7 keeps its server-wide rule" 'agy_allow | grep -qxF "mcp(context7/*)"'
check "no rule of the old shape for a server that narrows" '! agy_allow | grep -qE "^mcp\((claude-safari|apple|apple-events|safari-cleanroom|computer-use)/\*\)$"'

echo "2. codex: prompt by default, approve per tool"
table() { awk -v want="[mcp_servers.$1]" '$0 == want { on = 1; next } /^\[/ { on = 0 } on' "$CODEX"; }
check "apple: prompt, and no tool table approves anything" \
  'table apple | grep -qx "default_tools_approval_mode = \"prompt\"" && ! grep -q "^\[mcp_servers.apple.tools" "$CODEX"'
check "claude-safari: prompt by default and an approve table for each of the three tools" \
  'table claude-safari | grep -qx "default_tools_approval_mode = \"prompt\"" && [ "$(grep -c "^\[mcp_servers.claude-safari.tools\." "$CODEX")" = 3 ] && [ "$(table claude-safari.tools.\"claude_safari_read\" | grep -c "approval_mode = \"approve\"")" = 1 ]'
check "apple-events: prompt, one approve table (calendar_calendars)" \
  'table apple-events | grep -qx "default_tools_approval_mode = \"prompt\"" && grep -qx "\[mcp_servers.apple-events.tools.\"calendar_calendars\"\]" "$CODEX"'
check "context7 keeps default_tools_approval_mode = approve and no tool tables" \
  'table context7 | grep -qx "default_tools_approval_mode = \"approve\"" && ! grep -q "^\[mcp_servers.context7.tools" "$CODEX"'
check "computer-use and safari-cleanroom: prompt, no approve table" \
  'table computer-use | grep -qx "default_tools_approval_mode = \"prompt\"" && table safari-cleanroom | grep -qx "default_tools_approval_mode = \"prompt\"" && ! grep -qE "^\[mcp_servers.(computer-use|safari-cleanroom).tools" "$CODEX"'
check "a server whose own approval is already prompt is unchanged (google-photos)" \
  'table google-photos | grep -qx "default_tools_approval_mode = \"prompt\""'
if command -v codex >/dev/null 2>&1; then
  CH="$T/codex-home"; mkdir -p "$CH"; cp "$CODEX" "$CH/config.toml"
  check "codex itself parses the generated file (codex mcp list)" 'CODEX_HOME="$CH" timeout 60 codex mcp list >"$T/codex-list.out" 2>&1 && grep -q "claude-safari" "$T/codex-list.out"'
else
  ok "codex is not installed here: its parse of the file was not exercised"
fi

echo "3. claude: the allow rules the switch merges"
# The home-manager activation text carries the list as JSON; evaluated for the
# personal Mac from the real flake, so a reader that still builds `mcp__<id>__*`
# for every server would be seen here.
# shellcheck source=test/lib/two-macs.sh
. "$W/test/lib/two-macs.sh"
two_macs "$T/flake" || exit 1
# shellcheck disable=SC1091
. "$T/flake/test/lib/hosts.sh"
ACT=$(nix eval --raw "path:$T/flake#darwinConfigurations.\"$REG_PERSONAL\".config.home-manager.users.\"$REG_USER\".home.activation" \
  --apply 'a: builtins.concatStringsSep "\n" (map (n: a.${n}.data) (builtins.attrNames a))' 2>"$T/nix.err")
check "the activation text evaluated" '[ -n "$ACT" ]'
has() { grep -qF -- "\"$1\"" <<<"$ACT"; }
check "claude-safari: its three read-only tools" \
  'has mcp__claude-safari__claude_safari_tabs && has mcp__claude-safari__claude_safari_read && has mcp__claude-safari__claude_safari_screenshot'
check "claude-safari: no server-wide rule, no acting tool" \
  '! has "mcp__claude-safari__*" && ! has mcp__claude-safari__claude_safari_navigate && ! has mcp__claude-safari__claude_safari_eval && ! has mcp__claude-safari__claude_safari_click'
check "apple-events: calendar_calendars, nothing server-wide" 'has mcp__apple-events__calendar_calendars && ! has "mcp__apple-events__*"'
check "apple, safari-cleanroom, computer-use: no rule" \
  '! grep -qE "mcp__(apple|safari-cleanroom|computer-use)__" <<<"$ACT"'
check "context7 keeps mcp__context7__*" 'has "mcp__context7__*"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
