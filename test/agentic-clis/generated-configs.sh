#!/usr/bin/env bash
# The generated Codex and Antigravity configs: the right servers, each in its
# OWN native shape, 0600, and written only on a host that DECLARES the tool.
#
# The shapes are the point. codex takes `url` in TOML; agy takes `serverUrl`
# and refuses `url` ("legacy fields like url or httpUrl are not supported",
# antigravity.google/docs/mcp). Copying either into the other produces a file
# the tool reads and silently ignores, so both directions are asserted.
#
# Offline and side-effect-free: the real generator runs against a scratch HOME
# with SECRETS_ENC pointed at the repo's ciphertext and AGE_KEY_FILE pointed at
# nothing, so no real config is touched, nothing is decrypted, and every
# credential in the output is the literal PLACEHOLDER. This suite asserts
# SHAPE and MODE, never a secret's value.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GEN="$W/scripts/generate-mcp-config.sh"
# The registry gates servers by ROLE, so the generator is told the role and
# the host names here are invented: nothing in mcp-registry.json reads them.
PERSONAL_HOST=testhost
WORK_HOST=workhost
role_of() { if [ "$1" = "$PERSONAL_HOST" ]; then echo personal; else echo work; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# Codex's and agy's lead models are not declared anywhere (model-brain.json
# holds selectors, 2026-11-30): `fleet rank` ranks the inventory of what each
# CLI offers, and a scratch HOME has none. This fixture is that inventory, so
# the generator resolves a brain exactly as it does on a real host.
export FLEET_CACHE_DIR="$T/fleet/cache" FLEET_CONFIG_DIR="$T/fleet/config" FLEET_STATE_DIR="$T/fleet/state"
mkdir -p "$FLEET_CACHE_DIR"
cat > "$FLEET_CACHE_DIR/inventory.json" <<'JSON'
{"collected_at": 1, "tools": {
  "claude": {"available": true, "models": []},
  "fm": {"available": false, "models": []},
  "agy": {"available": true, "models": [
    {"id": "gemini-4-neon-high", "family": "gemini-4-neon", "effort": "high", "tier": "frontier"},
    {"id": "gemini-4-neon-low", "family": "gemini-4-neon", "effort": "low", "tier": "frontier"},
    {"id": "gemini-4-argon-low", "family": "gemini-4-argon", "effort": "low", "tier": "large"}]},
  "codex": {"available": true, "models": [
    {"id": "gpt-6-luna", "family": "gpt-6-luna", "efforts": ["low", "medium", "high"], "default_effort": "medium", "tier": "small"},
    {"id": "gpt-5.6-terra", "family": "gpt-5-6-terra", "efforts": ["low", "medium", "high"], "default_effort": "medium", "tier": "unranked"}]}}}
JSON

# The registry every run below renders, one per role as each Mac folds its own
# (test/lib/mcp-registry.sh): the committed one, the layer the role's module
# adds (the personal role's brokers and photo library), and the test layer. `warehouse` (configured through env)
# and `dashboards` (started through a launcher) stand for the servers a host
# adds in a layer of its own, so the off-by-default rule and the launcher
# entries stay covered without a real host's layer.
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
REG="$T/registry.json"; role_registry "$REG" personal
WORK_REG="$T/registry-work.json"; role_registry "$WORK_REG" work
reg_of() { if [ "$1" = "$PERSONAL_HOST" ]; then echo "$REG"; else echo "$WORK_REG"; fi; }

# gen <tag> <host> <codex> <agy>: run the generator against a fresh scratch
# HOME with the two toggles set as given, and echo that HOME.
gen() {
  local tag="$1" host="$2" codex="$3" agy="$4" h="$T/home-$1"
  mkdir -p "$h/.claude"
  printf '{}\n' > "$h/.claude.json"
  HOME="$h" \
    SECRETS_ENC="$W/secrets.env.age" \
    AGE_KEY_FILE="$T/no-such-age-key" \
    SC_PATHS_ENV="$T/no-such-paths.env" \
    SC_CODEX_CLI="$codex" SC_ANTIGRAVITY_CLI="$agy" \
    bash "$GEN" "$host" "$(role_of "$host")" "$(reg_of "$host")" >"$T/gen-$tag.log" 2>&1
  printf '%s' "$h"
}

mode_of() { /usr/bin/stat -f '%Lp' "$1" 2>/dev/null; }

# The local/remote split, derived here INDEPENDENTLY of the generator from the
# registry's own fields (the rule the owner set on PR #108): on by default only
# a stdio server with no env block that is not marked disabled_by_default and
# resolves no secret at launch (a `secret_profile`, 2026-11-30: Prometheus moved
# its password out of env and into mcp-secret-launcher, and is still off).
# The split itself is pinned too, so a registry edit that silently moves a
# credentialed server into the local set fails here rather than at a switch.
LOCAL_RULE='select((.role // $ph) == $ph) | select(.kind == "stdio" and ((.env // {}) | length) == 0 and .disabled_by_default != true and (.secret_profile // null) == null)'
LOCAL_IDS=$(jq -r --arg ph personal ".servers[] | $LOCAL_RULE | .id" "$REG" | sort)
REMOTE_IDS=$(jq -r --arg ph personal ".servers[] | select((.role // \$ph) == \$ph) | .id" "$REG" | sort | comm -23 - <(printf '%s\n' "$LOCAL_IDS"))
[ "$(printf '%s\n' "$LOCAL_IDS" | tr '\n' ' ')" = "apple apple-events claude-safari computer-use context7 safari-cleanroom " ] \
  && ok "split: the local rule selects exactly the non-authenticating local servers" \
  || bad "split: local rule selected [$LOCAL_IDS]"
for n in atlassian growwmcp indmoney GitHub dashboards prometheus warehouse; do
  printf '%s\n' "$REMOTE_IDS" | grep -qx "$n" \
    && ok "split: $n is off by default" || bad "split: $n is not in the off-by-default set"
done

# ── 1. The personal host, both declared ──────────────────────────────────────
H="$(gen on "$PERSONAL_HOST" 1 1)"
CODEX="$H/.codex/config.toml"
AGY="$H/.gemini/config/mcp_config.json"

CU_CLIENT="$H/.codex/computer-use/Codex Computer Use.app/Contents/SharedSupport/SkyComputerUseClient.app/Contents/MacOS/SkyComputerUseClient"
jq -e --arg client "$CU_CLIENT" '.mcpServers["computer-use"] | .command == $client and .args == ["mcp"]' "$AGY" >/dev/null \
  && ok "computer-use: resolves the installed client under the target home" \
  || bad "computer-use: stale app-bundle launcher or unresolved client path"

if [ ! -f "$CODEX" ]; then
  bad "codex: no config.toml was written on a declaring host"
else
  ok "codex: config.toml written"
  [ "$(mode_of "$CODEX")" = "600" ] \
    && ok "codex: config.toml is 0600" \
    || bad "codex: config.toml is $(mode_of "$CODEX"), want 600 -- it carries the GitHub bearer token"
  # The floor survived the concatenation.
  grep -q '^approval_policy = "on-request"$' "$CODEX" \
    && ok "codex: the declared approval policy is in the file" \
    || bad "codex: approval_policy from the base file is missing"
  grep -q '^approvals_reviewer = "auto_review"$' "$CODEX" \
    && ok "codex: eligible approvals use the automatic reviewer" \
    || bad "codex: automatic approval reviewer is missing"
  grep -q '^sandbox_mode = "workspace-write"$' "$CODEX" \
    && ok "codex: the declared sandbox mode is in the file" \
    || bad "codex: sandbox_mode from the base file is missing"
  grep -q '^model = "gpt-6-luna"$' "$CODEX" \
    && ok "codex: the best think model the inventory lists is the lead" \
    || bad "codex: the inventory's best think model is not the lead"
  grep -v '^#' "$CODEX" | grep -q '@model-brain:' \
    && bad "codex: a @model-brain placeholder reached config.toml" \
    || ok "codex: every @model-brain placeholder is filled"
  grep -q '^model_reasoning_summary = "concise"$' "$CODEX" && grep -q '^model_verbosity = "low"$' "$CODEX" \
    && ok "codex: summaries and final output use compact supported settings" \
    || bad "codex: compact output settings are missing"
  grep -A4 '^\[features\]$' "$CODEX" | grep -q '^hooks = true$' \
    && ok "codex: native hooks load for ordinary invocations" \
    || bad "codex: native hooks feature is not enabled"
  grep -q '^default_subagent_model = "gpt-5.6-terra"$' "$CODEX" \
    && ok "codex: unnamed subagents use Terra" \
    || bad "codex: lower-cost subagent default is missing"
  # Codex has no custom status line, so the model and update_plan's progress
  # come from built-in items (2026-09-27). Read from INSIDE the [tui] table
  # (awk, since this suite's PATH may reach only a python without tomllib),
  # so a list that landed in another table would fail here.
  tui_sl=$(awk '/^\[/ { t = ($0 == "[tui]") } t && /^status_line = / { print }' "$CODEX")
  case "$tui_sl" in *'"model-with-reasoning"'*'"task-progress"'*'"thread-title"'*) true ;; *) false ;; esac \
    && ok "codex: [tui].status_line shows the model, update_plan progress and the thread title" \
    || bad "codex: [tui].status_line lacks model-with-reasoning/task-progress/thread-title"
  grep -q '^\[profiles.plan\]$' "$CODEX" && grep -q '^\[profiles.build\]$' "$CODEX" \
    && ok "codex: both named profiles are in the file" \
    || bad "codex: a named profile is missing"
  # Telemetry off, and by the key the BINARY accepts -- a bare
  # `analytics = false` is answered with "invalid type: boolean `false`,
  # expected struct AnalyticsConfigToml" (measured 0.154.0, 2026-09-20).
  grep -q '^\[analytics\]$' "$CODEX" && grep -q '^enabled = false$' "$CODEX" \
    && ok "codex: client analytics are off" \
    || bad "codex: [analytics] enabled = false is missing"
  # Not a bare grep: the base file NAMES danger-full-access in a comment
  # saying why it is absent, and that comment is worth keeping. What must
  # never appear is the SETTING.
  grep -vE '^[[:space:]]*#' "$CODEX" | grep -q 'danger-full-access' \
    && bad "codex: danger-full-access is SET somewhere in the floor" \
    || ok "codex: danger-full-access is never set (only named in a comment)"
  # The servers, in codex's shape.
  for n in atlassian growwmcp indmoney GitHub dashboards; do
    grep -q "^\[mcp_servers\.$n\]$" "$CODEX" \
      && ok "codex/$n: server table present" \
      || bad "codex/$n: server table missing"
  done
  # Codex's native OAuth rejects Groww's mismatched issuer; that table uses the
  # shared stdio proxy. Atlassian joined it on 2026-11-30 (single_sign_in: one
  # ~/.mcp-auth folder signs every client in); INDmoney stays native.
  grep -A2 '^\[mcp_servers.growwmcp\]$' "$CODEX" | grep -q '^command = ' \
    && ok "codex/growwmcp: stdio proxy bypasses broken native discovery" \
    || bad "codex/growwmcp: stdio proxy missing"
  grep -A2 '^\[mcp_servers.atlassian\]$' "$CODEX" | grep -q '^command = ' \
    && grep -A2 '^\[mcp_servers.atlassian\]$' "$CODEX" | grep -q '^args = \["-y",[[:space:]]*"mcp-remote@0.17.2",[[:space:]]*"https://mcp.atlassian.com/v2/mcp"\]$' \
    && ok "codex/atlassian: single sign-in server is the shared mcp-remote stdio entry" \
    || bad "codex/atlassian: not the shared mcp-remote entry"
  grep -A1 '^\[mcp_servers.indmoney\]$' "$CODEX" | grep -q '^url = "https://' \
    && ok "codex/indmoney: an unflagged remote server keeps codex's own key, url" \
    || bad "codex/indmoney: no url key under the server table"
  grep -q 'serverUrl' "$CODEX" \
    && bad "codex: carries agy's serverUrl key -- codex ignores it" \
    || ok "codex: does not carry agy's serverUrl key"
  [ "$(grep -c 'mcp-remote@' "$CODEX")" -eq 3 ] \
    && ok "codex: mcp-remote is Atlassian, Groww and the GitHub proxy" \
    || bad "codex: unexpected mcp-remote bridge count"
  grep -A3 '^\[mcp_servers.GitHub\]$' "$CODEX" | grep -q '^command = ".*/mcp-secret-launcher"$' \
    && ! grep -q 'http_headers' "$CODEX" \
    && ok "codex/GitHub: the launcher entry, no static header" \
    || bad "codex/GitHub: still a static bearer header, or not the launcher"
  # The local/remote split (owner decision on PR #108): exactly the tables
  # outside the local rule carry enabled = false.
  off_codex=$(awk '/^\[mcp_servers\./ {t=$0; sub(/^\[mcp_servers\./, "", t); sub(/\]$/, "", t); next} /^\[/ {t=""} t && /^enabled = false$/ {print t; t=""}' "$CODEX" | sort)
  [ -n "$off_codex" ] && [ "$off_codex" = "$REMOTE_IDS" ] \
    && ok "codex: exactly the non-local servers are enabled = false" \
    || bad "codex: off set [$off_codex] != non-local [$REMOTE_IDS]"
fi

if [ ! -f "$AGY" ]; then
  bad "agy: no mcp_config.json was written on a declaring host"
else
  ok "agy: mcp_config.json written"
  jq -e . "$AGY" >/dev/null 2>&1 \
    && ok "agy: config is valid JSON" || bad "agy: config is not valid JSON"
  # 0600 is the point, not a detail: `agy mcp add` writes this file 0644
  # (measured), and a world-readable file holding GH_TOKEN is exactly what was
  # deleted from this fleet on 2026-08-30.
  [ "$(mode_of "$AGY")" = "600" ] \
    && ok "agy: mcp_config.json is 0600" \
    || bad "agy: mcp_config.json is $(mode_of "$AGY"), want 600"
  # agy 1.2.11 spawned entries marked "disabled": true (2026-09-26), so the
  # default file holds ONLY the local servers, and none carries the flag.
  [ "$(jq -r '.mcpServers | keys[]' "$AGY" | sort)" = "$LOCAL_IDS" ] \
    && ok "agy: default mcp_config.json holds exactly the local servers" \
    || bad "agy: default mcp_config.json is not exactly the local set"
  jq -e '[.mcpServers[] | has("disabled")] | any | not' "$AGY" >/dev/null 2>&1 \
    && ok "agy: default config carries no disabled entries" \
    || bad "agy: default config still relies on disabled"
fi

# The per-session catalog carries the servers in agy's own shape.
AGYCAT_DIR="$H/.config/system-config/mcp/agy"
AGY="$AGYCAT_DIR/all.json"
if [ ! -f "$AGY" ]; then
  bad "agy: no session catalog was written on a declaring host"
else
  [ "$(mode_of "$AGYCAT_DIR")" = "700" ] && [ "$(mode_of "$AGYCAT_DIR/GitHub.json")" = "600" ] \
    && ok "agy catalog: directory 0700, files 0600" \
    || bad "agy catalog: modes $(mode_of "$AGYCAT_DIR")/$(mode_of "$AGYCAT_DIR/GitHub.json"), want 700/600"
  jq -e '.mcpServers | keys == ["atlassian"]' "$AGYCAT_DIR/atlassian.json" >/dev/null 2>&1 \
    && ok "agy catalog: a per-server file holds exactly that server" \
    || bad "agy catalog: atlassian.json does not hold exactly atlassian"
  jq -e '[.mcpServers[] | has("disabled")] | any | not' "$AGY" >/dev/null 2>&1 \
    && ok "agy catalog: entries carry no disabled flag (the session merge enables them)" \
    || bad "agy catalog: an entry still carries disabled"
  for n in atlassian growwmcp indmoney GitHub dashboards; do
    jq -e --arg n "$n" '.mcpServers[$n]' "$AGY" >/dev/null 2>&1 \
      && ok "agy/$n: present" || bad "agy/$n: missing"
  done
  for n in atlassian growwmcp indmoney; do
    jq -e --arg n "$n" '.mcpServers[$n] | .command and (.args | any(test("mcp-remote"))) and (has("serverUrl") | not)' "$AGY" >/dev/null 2>&1 \
      && ok "agy/$n: stdio OAuth proxy uses shared mcp-remote cache" \
      || bad "agy/$n: missing stdio OAuth proxy"
  done
  jq -e '.mcpServers.GitHub | (.command | endswith("/mcp-secret-launcher")) and .args[0] == "github" and (has("serverUrl") | not)' "$AGY" >/dev/null 2>&1 \
    && ok "agy/GitHub: the launcher entry, so no token is in the file" \
    || bad "agy/GitHub: not the launcher entry"
  jq -e '[.mcpServers[] | has("url") or has("type")] | any' "$AGY" >/dev/null 2>&1 \
    && bad "agy: carries Claude Code's url/type keys -- agy ignores both" \
    || ok "agy: does not carry Claude Code's url/type keys"
  jq -e '[.mcpServers[] | has("headers")] | any | not' "$AGY" >/dev/null 2>&1 \
    && ok "agy: no entry carries a static header" \
    || bad "agy: an entry still carries a static header"
  jq -e '.mcpServers.dashboards.command' "$AGY" >/dev/null 2>&1 \
    && ok "agy/dashboards: stdio through the launcher, so no token is in the file" \
    || bad "agy/dashboards: not a stdio server"
  jq -e '.mcpServers.atlassian.args[-1] == "https://mcp.atlassian.com/v2/mcp" and .mcpServers.growwmcp.args[2] == "https://mcp.groww.in/mcp" and .mcpServers.indmoney.args[-1] == "https://mcp.indmoney.com/mcp"' "$AGY" >/dev/null 2>&1 \
    && ok "agy: OAuth proxy URLs retain their shared cache keys" \
    || bad "agy: OAuth proxy URL/cache spelling changed"
fi

AGY_SETTINGS="$H/.gemini/antigravity-cli/settings.json"
# A scratch HOME has no agy log, so model-brain keeps the best candidate the
# inventory fixture above ranks -- never the alias agy once mapped to Flash,
# which is what the floor declared until 2026-09-26.
AGY_WANT=gemini-4-neon-high
if jq -e --arg m "$AGY_WANT" '.model == $m' "$AGY_SETTINGS" >/dev/null 2>&1; then
  ok "agy: the ranking's first unretired candidate is the lead model ($AGY_WANT)"
else
  bad "agy: lead model is not the resolved brain $AGY_WANT (got $(jq -r .model "$AGY_SETTINGS" 2>/dev/null))"
fi
jq -e '.model != "gemini-3.1-pro-high"' "$AGY_SETTINGS" >/dev/null 2>&1 \
  && ok "agy: the retired Flash-aliased id is not written" \
  || bad "agy: the retired gemini-3.1-pro-high is still the lead"
if jq -e '.statusLine.command == "~/.local/bin/agy-statusline"' "$AGY_SETTINGS" >/dev/null 2>&1; then
  ok "agy: the status line is agy-statusline (plan bar + elapsed)"
else
  bad "agy: status line is not agy-statusline"
fi
# agy-statusline must keep feeding Usage Meter's quota bridge, or the meter's
# agy row goes quiet with nothing saying why.
grep -q 'agy-usage-statusline' "$W/scripts/agy-statusline.sh" \
  && ok "agy: agy-statusline still runs the Usage Meter quota bridge" \
  || bad "agy: agy-statusline dropped agy-usage-statusline"
jq -e 'has("_comment_statusLine") | not' "$AGY_SETTINGS" >/dev/null 2>&1 \
  && ok "agy: the floor's documentation key is not merged" \
  || bad "agy: _comment_statusLine reached settings.json"

# Claude Code (2026-09-27): both identities' .claude.json list EVERY server
# and keep the off ones off per project (disabledMcpServers, written by the
# generator and claude-launch; test/mcp/off-servers-listed.sh proves that
# half). ~/.claude/.mcp.json is project scope and keeps only the local
# servers; computer-use is Codex's own plugin and never reaches Claude.
CC_LOCAL=$(printf '%s\n' "$LOCAL_IDS" | grep -vx computer-use)
[ "$(jq -r '.mcpServers | keys[]' "$H/.claude/.mcp.json" | sort)" = "$CC_LOCAL" ] \
  && ok "claude code: .claude/.mcp.json holds exactly the local servers" \
  || bad "claude code: .claude/.mcp.json is not exactly the local set"
CC_CAT="$H/.config/system-config/mcp/claude"
for f in "$H/.claude.json" "$H/.claude-personal/.claude.json"; do
  [ "$(jq -c '.mcpServers | keys' "$f")" = "$(jq -c '.mcpServers | keys' "$CC_CAT/all.json")" ] \
    && ok "claude code: $(basename "$(dirname "$f")")/$(basename "$f") lists every server" \
    || bad "claude code: $f does not list the whole catalog"
done
jq -e '.mcpServers | has("atlassian-mcp-server") and has("claude-safari") and has("GitHub") and (has("computer-use") | not)' "$CC_CAT/all.json" >/dev/null 2>&1 \
  && ok "claude catalog: all.json carries the registry under Claude's names" \
  || bad "claude catalog: all.json is missing servers or carries computer-use"
jq -e '.mcpServers["atlassian-mcp-server"] | .type == "stdio" and (.args | any(startswith("mcp-remote@")))' "$CC_CAT/atlassian.json" >/dev/null 2>&1 \
  && ok "claude catalog: atlassian.json is the shared mcp-remote entry (single sign-in), under the same name" \
  || bad "claude catalog: atlassian.json is not the shared mcp-remote entry"
jq -e '.mcpServers["atlassian-mcp-server"].args[-1] == "https://mcp.atlassian.com/v2/mcp"' "$CC_CAT/atlassian.json" >/dev/null 2>&1 \
  && ok "claude catalog: atlassian.json points at the v2 endpoint (v1 is removed 2027-03-01)" \
  || bad "claude catalog: atlassian.json is not on https://mcp.atlassian.com/v2/mcp"
jq -e '.mcpServers.indmoney | .type == "http" and .url == "https://mcp.indmoney.com/mcp"' "$CC_CAT/indmoney.json" >/dev/null 2>&1 \
  && ok "claude catalog: an unflagged remote server stays a native http entry" \
  || bad "claude catalog: indmoney.json is not the native remote entry"
# Pinned scopes (2026-12-25): without them Claude Code asks for whatever the
# server advertises today, with the client it registered earlier.
jq -e '.mcpServers.indmoney.oauth == {scopes: "portfolio:read market:read"}' "$CC_CAT/indmoney.json" >/dev/null 2>&1 \
  && ok "claude catalog: indmoney.json pins the read scopes and nothing else" \
  || bad "claude catalog: indmoney.json does not pin its scopes"
# Groww takes one local return address, http://localhost:52155/oauth/callback,
# and Claude Code's own client always answers on /callback (2026-12-25).
jq -e '.mcpServers.growwmcp | .type == "stdio" and (has("url") | not)
    and .args == ["-y", "mcp-remote@0.17.2", "https://mcp.groww.in/mcp", "52155", "--skip-issuer-metadata-validation", "--auth-timeout", "300"] and (.env | has("MCP_REMOTE_CONFIG_DIR"))' "$CC_CAT/growwmcp.json" >/dev/null 2>&1 \
  && ok "claude catalog: growwmcp.json is the mcp-remote entry on Groww's fixed port, in the shared folder" \
  || bad "claude catalog: growwmcp.json is not the mcp-remote entry on port 52155"

# ── 2. The work host: nothing at all ─────────────────────────────────────────
H2="$(gen off "$WORK_HOST" 0 0)"
[ -f "$H2/.codex/config.toml" ] \
  && bad "work host: a codex config was written on a host that declares none" \
  || ok "work host: no codex config"
[ -f "$H2/.gemini/config/mcp_config.json" ] \
  && bad "work host: an agy config was written on a host that declares none" \
  || ok "work host: no agy config"
# Named here, not derived from the registry: the three personal-side servers.
for id in growwmcp indmoney google-photos; do
  [ ! -e "$H2/.config/system-config/mcp/claude/$id.json" ] \
    && ok "work host: no $id catalog" || bad "work host: a $id catalog was written"
done
[ -f "$H2/.config/system-config/mcp/claude/context7.json" ] \
  && ok "work host: the ungated catalogs are there" || bad "work host: no catalogs at all"
jq -e '.mcpServers | has("atlassian-mcp-server") | not' "$H2/.claude/.mcp.json" >/dev/null 2>&1 \
  && ok "work host: disabled Atlassian is omitted from Claude Code config" \
  || bad "work host: disabled Atlassian was generated"

# computer-use is declared on both Macs (2026-12-01: no `host` gate), but it is
# Codex's own client and the work Mac declares neither Codex nor agy, so no
# client file may carry it there: an entry pointing at a client binary that is
# not installed would render as a dead server.
jq -e '.servers[] | select(.id == "computer-use") | has("host") | not' "$W/mcp-registry.json" >/dev/null 2>&1 \
  && ok "computer-use: declared on every host (no host gate)" \
  || bad "computer-use: the registry still restricts it to one host"
if grep -rqF 'computer-use' "$H2" 2>/dev/null || grep -rqF 'SkyComputerUseClient' "$H2" 2>/dev/null; then
  bad "work host: computer-use reached a generated file"
else
  ok "work host: no generated file carries computer-use"
fi

# ── 3. Turning a declared host OFF cleans up what it wrote ───────────────────
# The agy config always goes (it holds a token nothing will rotate any more).
# The codex config goes only when THIS generator wrote it -- a config.toml a
# human wrote for a codex they installed themselves carries no marker line and
# must survive.
H3="$T/home-flip"
mkdir -p "$H3/.claude"; printf '{}\n' > "$H3/.claude.json"
run_flip() {
  HOME="$H3" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
    SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI="$1" SC_ANTIGRAVITY_CLI="$2" \
    bash "$GEN" "$PERSONAL_HOST" personal "$REG" >>"$T/gen-flip.log" 2>&1
}
run_flip 1 1
run_flip 0 0
[ -f "$H3/.gemini/config/mcp_config.json" ] \
  && bad "flip: the agy config survived the toggle going off" \
  || ok "flip: the agy config is removed when the toggle goes off"
[ -d "$H3/.config/system-config/mcp/agy" ] \
  && bad "flip: the agy session catalog survived the toggle going off" \
  || ok "flip: the agy session catalog is removed when the toggle goes off"
[ -f "$H3/.codex/config.toml" ] \
  && bad "flip: the generated codex config survived the toggle going off" \
  || ok "flip: the generated codex config is removed when the toggle goes off"

printf '%s\n' "--- a hand-written codex config is never removed ---"
mkdir -p "$H3/.codex"
printf 'model = "mine"\n' > "$H3/.codex/config.toml"
run_flip 0 0
grep -q '^model = "mine"$' "$H3/.codex/config.toml" 2>/dev/null \
  && ok "flip: a config.toml without the generator's marker is left alone" \
  || bad "flip: a hand-written config.toml was removed"

# ── 4. An existing config that looks like it holds a credential ──────────────
# Measured 2026-09-20: an interrupted `codex mcp login atlassian` left
# config.toml byte-for-byte unchanged, so regenerating throws no grant away --
# but where a COMPLETED grant lands was not observable without an account, so
# the writer refuses rather than assumes.
H4="$T/home-cred"
mkdir -p "$H4/.claude" "$H4/.codex"; printf '{}\n' > "$H4/.claude.json"
printf 'refresh_token = "zzz"\n' > "$H4/.codex/config.toml"
HOME="$H4" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
  SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=0 \
  bash "$GEN" "$PERSONAL_HOST" personal "$REG" >"$T/gen-cred.log" 2>&1
grep -q '^refresh_token = "zzz"$' "$H4/.codex/config.toml" \
  && ok "codex: a config.toml with credential-shaped keys is not clobbered" \
  || bad "codex: a config.toml holding a credential was overwritten"
grep -q 'credential-shaped keys' "$T/gen-cred.log" \
  && ok "codex: and the run says so rather than being silent" \
  || bad "codex: the refusal was silent"
# That refusal is PERMANENT until a human acts, so one line of switch scroll is
# not enough notice (PR #65 review): it leaves a marker `pending` reads.
[ -s "$H4/.cache/system-config/codex-config.not-written" ] \
  && ok "codex: the refusal leaves a marker for pending to report" \
  || bad "codex: the refusal left no marker, so it is invisible after the switch"
# client_id joined the guard in the same review: a completed `codex mcp login`
# persists an OAuth client registration, and if it lands here that is the key.
printf 'client_id = "abc"\n' > "$H4/.codex/config.toml"
HOME="$H4" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
  SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=0 \
  bash "$GEN" "$PERSONAL_HOST" personal "$REG" >>"$T/gen-cred.log" 2>&1
grep -q '^client_id = "abc"$' "$H4/.codex/config.toml" \
  && ok "codex: client_id is treated as credential-shaped too" \
  || bad "codex: a config.toml holding an OAuth client_id was overwritten"

# ── 6. codex's own [projects.*] trust tables survive a regeneration ──────────
# This file is shared state: codex records a directory's trust in it. A
# generator that owned the whole file would silently un-trust every repository
# the owner had approved, on every switch (PR #65 review).
H5="$T/home-trust"
mkdir -p "$H5/.claude" "$H5/.codex"; printf '{}\n' > "$H5/.claude.json"
gen_trust() {
  HOME="$H5" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
    SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=0 \
    bash "$GEN" "$PERSONAL_HOST" personal "$REG" >>"$T/gen-trust.log" 2>&1
}
gen_trust
cat >> "$H5/.codex/config.toml" <<'TOML'

[projects."/Users/someone/Github/thing"]
trust_level = "trusted"
TOML
gen_trust
grep -q '^\[projects."/Users/someone/Github/thing"\]$' "$H5/.codex/config.toml" \
  && ok "codex: a [projects.*] table written by the tool survives a regeneration" \
  || bad "codex: regenerating dropped the project trust codex had recorded"
grep -q '^trust_level = "trusted"$' "$H5/.codex/config.toml" \
  && ok "codex: and so does its body" \
  || bad "codex: the [projects.*] header survived but its body did not"
# Carried ONCE, not compounded on every switch.
gen_trust; gen_trust
[ "$(grep -c '^\[projects."/Users/someone/Github/thing"\]$' "$H5/.codex/config.toml")" = "1" ] \
  && ok "codex: the carried table is not duplicated by later switches" \
  || bad "codex: the carried table is accumulating on every run"
# And the floor is still there beside it.
  grep -q '^approval_policy = "on-request"$' "$H5/.codex/config.toml" \
  && ok "codex: the floor survives the carry-over" \
  || bad "codex: carrying the project table lost the floor"

# ── 6b. agy's settings floor: ours win, the human's survive ─────────────────
# This file is NOT ours to own -- the TUI writes the human's own preferences
# into it -- so the contract is claude.nix's for ~/.claude/settings.json:
# merge key by key with the base winning, never replace the file.
AGYSET="$H/.gemini/antigravity-cli/settings.json"
if [ ! -f "$AGYSET" ]; then
  bad "agy: no settings.json was written on a declaring host"
else
  ok "agy: settings.json written"
  [ "$(mode_of "$AGYSET")" = "600" ] \
    && ok "agy: settings.json is 0600" \
    || bad "agy: settings.json is $(mode_of "$AGYSET"), want 600"
  # enableTelemetry is deliberately ABSENT (2026-09-21). Measured: agy drops
  # it whether set true or false -- the only documented key that does not
  # round-trip in either direction -- so declaring it would be a floor that
  # looks applied and is not. `pending` states the limitation instead.
  jq -e 'has("enableTelemetry")' "$AGYSET" >/dev/null 2>&1 \
    && bad "agy: enableTelemetry is declared again -- agy discards it in both directions" \
    || ok "agy: enableTelemetry is deliberately not declared"
  jq -e '.showFeedbackSurvey == false' "$AGYSET" >/dev/null 2>&1 \
    && ok "agy: the periodic feedback survey is off" \
    || bad "agy: showFeedbackSurvey is not false"
  jq -e '.toolPermission == "always-proceed" and .enableTerminalSandbox == false' "$AGYSET" >/dev/null 2>&1 \
    && ok "agy: sandboxed commands proceed automatically" \
    || bad "agy: toolPermission is not declared"
  jq -e '.allowNonWorkspaceAccess == false' "$AGYSET" >/dev/null 2>&1 \
    && ok "agy: the agent's file tools stay inside the workspace" \
    || bad "agy: allowNonWorkspaceAccess is not false"
  # Every _comment* key, not just _comment: the base file documents itself in
  # place and JSON has no inline comments, so a stray documentation key must
  # never reach the settings agy reads.
  jq -e '[keys[] | select(startswith("_comment"))] | length > 0' "$AGYSET" >/dev/null 2>&1 \
    && bad "agy: a _comment* key leaked into the settings: $(jq -r '[keys[]|select(startswith("_comment"))]|join(", ")' "$AGYSET")" \
    || ok "agy: every _comment* key is stripped from the merged settings"
  # MCP allow syntax is verified; no blanket terminal allow or shell deny is added.
  jq -e '(.permissions | has("deny") or has("ask"))' "$AGYSET" >/dev/null 2>&1 \
    && bad "agy: an unproven shell permission rule was declared" \
    || ok "agy: no unproven shell permission rule"
fi

# The human's own keys survive, and ours still win over a conflicting one.
AGYH="$T/home-agyset"
mkdir -p "$AGYH/.claude" "$AGYH/.gemini/antigravity-cli"
printf '{}\n' > "$AGYH/.claude.json"
cat > "$AGYH/.gemini/antigravity-cli/settings.json" <<'JSON'
{
  "colorScheme": "tokyo night",
  "editorMode": "vim",
  "toolPermission": "always-proceed",
  "model": "gemini-3.8-flash-low"
}
JSON
gen_agyset() {
  HOME="$AGYH" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
    SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=0 SC_ANTIGRAVITY_CLI=1 \
    bash "$GEN" "$PERSONAL_HOST" personal "$REG" >>"$T/gen-agyset.log" 2>&1
}
gen_agyset
S2="$AGYH/.gemini/antigravity-cli/settings.json"
jq -e '.colorScheme == "tokyo night" and .editorMode == "vim"' "$S2" >/dev/null 2>&1 \
  && ok "agy: the human's own preferences survive the merge untouched" \
  || bad "agy: the merge clobbered preferences the TUI wrote"
# The value worth undoing: a TUI flip to always-proceed on a Mac holding
# every credential the flake manages.
jq -e '.toolPermission == "always-proceed" and .enableTerminalSandbox == false' "$S2" >/dev/null 2>&1 \
  && ok "agy: the bounded automatic posture wins over always-proceed" \
  || bad "agy: the file's toolPermission=always-proceed survived the floor"
jq -e --arg m "$AGY_WANT" '.model == $m' "$S2" >/dev/null 2>&1 \
  && ok "agy: the resolved brain wins over a TUI model change" \
  || bad "agy: the TUI model displaced the flagship floor"

# Idempotent: a second run over an already-merged file changes nothing.
before="$(/usr/bin/stat -f '%m %z' "$S2")"
gen_agyset
after="$(/usr/bin/stat -f '%m %z' "$S2")"
[ "$before" = "$after" ] \
  && ok "agy: a second switch does not rewrite an unchanged settings.json" \
  || bad "agy: settings.json was rewritten with no change ($before -> $after)"

# An unparseable file is LEFT ALONE, not rebuilt: the tool may have been
# mid-write, which is claude.nix's rule for the same situation.
printf '{ not json' > "$S2"
gen_agyset
grep -q 'not json' "$S2" \
  && ok "agy: an unparseable settings.json is left untouched" \
  || bad "agy: an unparseable settings.json was replaced"

# ── 7. An unchanged file still gets its MODE asserted ────────────────────────
# `agy mcp add` writes mcp_config.json 0644, and the content it writes can be
# byte-identical to ours -- so a cmp-equal run must still fix the mode or the
# 0600 lasts only until the tool rewrites the file itself (PR #65 review).
chmod 644 "$H/.gemini/config/mcp_config.json"
chmod 644 "$H/.codex/config.toml"
HOME="$H" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
  SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 \
  bash "$GEN" "$PERSONAL_HOST" personal "$REG" >>"$T/gen-mode.log" 2>&1
[ "$(mode_of "$H/.gemini/config/mcp_config.json")" = "600" ] \
  && ok "agy: a 0644 file with identical content is restored to 0600" \
  || bad "agy: an unchanged file kept mode $(mode_of "$H/.gemini/config/mcp_config.json")"
[ "$(mode_of "$H/.codex/config.toml")" = "600" ] \
  && ok "codex: a 0644 file with identical content is restored to 0600" \
  || bad "codex: an unchanged file kept mode $(mode_of "$H/.codex/config.toml")"

# ── 5. No generated file holds a credential ─────────────────────────────────
# The old form of this section ran with the age key unreachable and checked for
# PLACEHOLDER, which says nothing about a Mac whose key is reachable. Now a
# readable secrets file full of credential-shaped values is planted, the real
# generator runs against it with both tools declared, and not one value, shape
# or credential variable name may land in any file under the scratch HOME:
# Claude's two logins, the codex and agy configs, and every catalog file.
# shellcheck source=../mcp/plant-secrets.sh
. "$W/test/mcp/plant-secrets.sh"
if plant_secrets "$T/plant"; then
  HP="$T/home-plant"
  mkdir -p "$HP/.claude" "$HP/.claude-personal"; printf '{}\n' > "$HP/.claude.json"
  HOME="$HP" SECRETS_ENC="$T/plant/secrets.env.age" AGE_KEY_FILE="$T/plant/key.txt" \
    SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 \
    bash "$GEN" "$PERSONAL_HOST" personal "$REG" >"$T/gen-plant.log" 2>&1
  [ -s "$HP/.codex/config.toml" ] && [ -s "$HP/.gemini/config/mcp_config.json" ] \
    && ok "planted secrets: the generator ran and wrote both configs" \
    || bad "planted secrets: the generator did not write the configs (see gen-plant.log)"
  leaks="$(credential_leaks "$HP")"
  [ -z "$leaks" ] \
    && ok "no generated file holds a credential, though a readable secrets file held them all" \
    || bad "a credential reached a generated file: $(printf '%s' "$leaks" | tr '\n' ';')"
else
  printf '  SKIP  age is not on PATH, so no credential could be planted\n'
fi

# ── 8. THE SAME OUTCOME UNDER EVERY BASH ON THIS MACHINE ────────────────────
# This section exists because of generation 79 (2026-09-21). The agy settings
# floor was merged with 93 assertions green and did not work on the real Mac:
# the switch printed "jq: Bad JSON in --slurpfile b /dev/fd/63: Could not open
# /dev/fd/63: Bad file descriptor" and left the file at `{}` with telemetry at
# Google's default. The suite was not asserting the wrong THING -- it checked
# the file's content, which is right -- it was running the generator under the
# harness's own bash 5.3, the one interpreter under which that code worked.
# Measured that day with the failing shape in isolation: bash 5.3.15 OK, bash
# 3.2.57 (/bin/bash, present on every macOS) the error above, verbatim.
#
# Which interpreter a switch gives this script is not something the flake
# states -- `activation.nix` runs `sudo -H -u <user> bash <script>`, a BARE
# bash resolved against sudo's own PATH -- so the generator must produce the
# same result under any of them, and the only way to know that is to run it
# under each. A suite that tests one interpreter cannot see this class of bug
# at all, which is the finding worth keeping.
BASHES=""
for cand in /bin/bash /run/current-system/sw/bin/bash "$(command -v bash 2>/dev/null)"; do
  [ -n "$cand" ] && [ -x "$cand" ] || continue
  real="$(/usr/bin/readlink -f "$cand" 2>/dev/null || printf '%s' "$cand")"
  case " $BASHES " in *" $real "*) continue ;; esac
  BASHES="$BASHES $real"
done
n_bash=0
for b in $BASHES; do n_bash=$((n_bash+1)); done
# Deliberately a FAILURE and not a skip: degrading silently to one interpreter
# is precisely how generation 79 shipped.
[ "$n_bash" -ge 2 ] \
  && ok "found $n_bash distinct bash interpreters to test against" \
  || bad "only $n_bash bash interpreter found -- this section cannot catch an interpreter-dependent bug"

for b in $BASHES; do
  bver="$("$b" -c 'echo $BASH_VERSION' 2>/dev/null)"
  BH="$T/home-bash-$(printf '%s' "$bver" | tr -c 'A-Za-z0-9' '_')"
  rm -rf "$BH"
  mkdir -p "$BH/.claude" "$BH/.gemini/antigravity-cli"
  printf '{}\n' > "$BH/.claude.json"
  # A pre-existing file with the human's own key AND a conflicting value for
  # one of ours, so this proves the merge rather than a fresh write.
  printf '{"colorScheme":"tokyo night","toolPermission":"always-proceed"}\n' \
    > "$BH/.gemini/antigravity-cli/settings.json"
  bout="$(HOME="$BH" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
    SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 \
    "$b" "$GEN" "$PERSONAL_HOST" personal 2>&1)"
  bf="$BH/.gemini/antigravity-cli/settings.json"

  printf '%s' "$bout" | grep -q 'Bad file descriptor' \
    && bad "bash $bver: the /dev/fd process-substitution failure is back" \
    || ok "bash $bver: no file-descriptor failure"
  printf '%s' "$bout" | grep -q 'could NOT be written' \
    && bad "bash $bver: the generator reported a config it could not write" \
    || ok "bash $bver: every config was written"
  jq -e '.toolPermission == "always-proceed" and .enableTerminalSandbox == false and .showFeedbackSurvey == false' "$bf" >/dev/null 2>&1 \
    && ok "bash $bver: the floor is IN FORCE (the flipped posture was reset)" \
    || bad "bash $bver: toolPermission is $(jq -r '.toolPermission // "absent"' "$bf" 2>/dev/null) -- the floor did not apply"
  jq -e '.colorScheme == "tokyo night"' "$bf" >/dev/null 2>&1 \
    && ok "bash $bver: the human's own key survived the merge" \
    || bad "bash $bver: the pre-existing user key was lost"
  [ "$(mode_of "$bf")" = "600" ] \
    && ok "bash $bver: settings.json is 0600" \
    || bad "bash $bver: settings.json is $(mode_of "$bf"), want 600"
  # The other two files the same run writes, so an interpreter-dependent
  # failure anywhere in this generator shows up here too.
  [ -s "$BH/.codex/config.toml" ] && grep -q '^approval_policy' "$BH/.codex/config.toml" \
    && ok "bash $bver: codex config.toml carries its floor" \
    || bad "bash $bver: codex config.toml is missing or empty"
  jq -e '.mcpServers.atlassian.command' "$BH/.config/system-config/mcp/agy/all.json" >/dev/null 2>&1 \
    && ok "bash $bver: agy session catalog is complete" \
    || bad "bash $bver: agy session catalog is missing or incomplete"
done

# Every eligible registry server reaches every client exactly once: in the
# default config for Codex (marked off), and in the per-session
# catalog for Claude and agy, whose default configs are empty.
REGISTRY="$REG"
for client in claude agy codex; do
  case "$client" in
    claude) actual=$(jq -r '.mcpServers | keys[]' "$T/home-on/.config/system-config/mcp/claude/all.json" | sort) ;;
    agy) actual=$(jq -r '.mcpServers | keys[]' "$T/home-on/.config/system-config/mcp/agy/all.json" | sort) ;;
    codex) actual=$(sed -n 's/^\[mcp_servers\.\([^]]*\)\]$/\1/p' "$T/home-on/.codex/config.toml" | grep -v '\.tools\.' | sort) ;;
  esac
  expected=$(jq -r --arg client "$client" --arg ph personal '.servers[] | select((.role // $ph) == $ph) | select($client != "claude" or .id != "computer-use") | (.names[$client] // .id)' "$REGISTRY" | sort)
  [ "$actual" = "$expected" ] \
    && ok "$client: every eligible registry server appears exactly once" \
    || bad "$client: generated server set differs from registry"
done
jq -e '.mcpServers | has("computer-use") | not' "$T/home-on/.config/system-config/mcp/claude/all.json" >/dev/null 2>&1 \
  && ok "claude: reserved computer-use server is omitted" \
  || bad "claude: reserved computer-use server reached Claude doctor"
# The registry's default is approve; a server may name its own (google-photos
# asks, since its album writes are not read-only).
# 2026-12-05 (round-3 review H5): an approve server that names allow_tools is
# prompt by default, with an approve table per allowed tool (test/mcp/allow-tools.sh).
codex_approve_want=$(jq '[.servers[] | select((.approval // $d) == "approve" and (has("allow_tools") | not))] | length' --arg d "$(jq -r '.policy.approval' "$REGISTRY")" "$REGISTRY")
codex_prompt_want=$(jq '[.servers[] | select(.approval == "prompt" or ((.approval // $d) == "approve" and has("allow_tools")))] | length' --arg d "$(jq -r '.policy.approval' "$REGISTRY")" "$REGISTRY")
[ "$(grep -c '^default_tools_approval_mode = "approve"$' "$T/home-on/.codex/config.toml")" = "$codex_approve_want" ] \
  && [ "$(grep -c '^default_tools_approval_mode = "prompt"$' "$T/home-on/.codex/config.toml")" = "$codex_prompt_want" ] \
  && ok "codex: registry approval policy reaches every server" \
  || bad "codex: registry approval policy did not reach every server"
jq -e '.mcpServers.atlassian.args[-1] == "https://mcp.atlassian.com/v2/mcp"' "$T/home-on/.config/system-config/mcp/agy/all.json" >/dev/null 2>&1 \
  && ok "agy: Atlassian proxy is on the v2 endpoint" \
  || bad "agy: Atlassian proxy is not on the v2 endpoint"
grep -A5 '^\[mcp_servers.growwmcp\]$' "$T/home-on/.codex/config.toml" | grep -q 'command = ' \
  && grep -A5 '^\[mcp_servers.growwmcp\]$' "$T/home-on/.codex/config.toml" | grep -Eq 'args = \["-y",[[:space:]]*"mcp-remote@0.17.2",[[:space:]]*"https://mcp.groww.in/mcp",[[:space:]]*"52155",[[:space:]]*"--skip-issuer-metadata-validation",[[:space:]]*"--auth-timeout",[[:space:]]*"300"\]' \
  && ok "codex: Groww uses the shared proxy cache instead of broken native OAuth" \
  || bad "codex: Groww proxy override missing"
jq -e '.mcpServers.growwmcp.args == ["-y", "mcp-remote@0.17.2", "https://mcp.groww.in/mcp", "52155", "--skip-issuer-metadata-validation", "--auth-timeout", "300"]' \
  "$T/home-on/.config/system-config/mcp/agy/all.json" >/dev/null 2>&1 \
  && ok "Groww proxy launches without an npm install prompt in agy" \
  || bad "Groww proxy npm flags or cache URL drifted"
jq -e --arg script "$W/scripts/agy-mcp-compat.js" \
  '.mcpServers.atlassian.args[0] == $script and .mcpServers.atlassian.args[2] == "-y"' \
  "$T/home-on/.config/system-config/mcp/agy/all.json" >/dev/null 2>&1 \
  && ok "agy: Atlassian uses the discovery compatibility wrapper" \
  || bad "agy: Atlassian discovery wrapper missing"
for n in atlassian growwmcp indmoney; do
  jq -e --arg n "$n" '.mcpServers | has($n) | not' "$T/home-on/.gemini/config/mcp_config.json" >/dev/null 2>&1 \
    && ok "agy/$n: absent from the default config" || bad "agy/$n: present in the default config"
  grep -A8 "^\\[mcp_servers\\.$n\\]$" "$T/home-on/.codex/config.toml" | grep -q '^enabled = false$' \
    && ok "codex/$n: disabled by default" || bad "codex/$n: not disabled by default"
done
python3 "$W/test/agentic-clis/agy-mcp-compat.py" \
  && ok "agy: discovery rejection permits initialize and tools/list" \
  || bad "agy: discovery wrapper breaks the MCP handshake"

# agy permits registry MCP tools while retaining human shell rules and deny/ask.
AGY_POLICY_HOME="$T/home-agy-policy"
mkdir -p "$AGY_POLICY_HOME/.claude" "$AGY_POLICY_HOME/.gemini/antigravity-cli"
printf '{}\n' > "$AGY_POLICY_HOME/.claude.json"
cat > "$AGY_POLICY_HOME/.gemini/antigravity-cli/settings.json" <<'JSON'
{"permissions":{"allow":["command(git status)","mcp(retired/*)"],"deny":["command(rm -rf)"],"ask":["command(git push)"]}}
JSON
HOME="$AGY_POLICY_HOME" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
  SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=0 SC_ANTIGRAVITY_CLI=1 \
  bash "$GEN" "$PERSONAL_HOST" personal "$REG" >"$T/gen-agy-policy.log" 2>&1
AGY_POLICY="$AGY_POLICY_HOME/.gemini/antigravity-cli/settings.json"
expected=$(jq -c --arg ph personal '[.servers[] | select((.role // $ph) == $ph) | select(.disabled_by_default != true and (.approval // "approve") == "approve") | (.names.agy // .id) as $n | (if has("allow_tools") then .allow_tools[] | "mcp(" + $n + "/" + . + ")" else "mcp(" + $n + "/*)" end)] | sort' "$REGISTRY")
actual=$(jq -c '[.permissions.allow[] | select(startswith("mcp("))] | sort' "$AGY_POLICY")
[ "$actual" = "$expected" ] \
  && ok "agy: exact host-eligible registry MCP allow set" \
  || bad "agy: MCP allow set differs from registry"
jq -e '.permissions.allow | index("command(git status)")' "$AGY_POLICY" >/dev/null 2>&1 \
  && ok "agy: human non-MCP allow survives" || bad "agy: human non-MCP allow lost"
jq -e '.permissions.deny == ["command(rm -rf)"] and .permissions.ask == ["command(git push)"]' "$AGY_POLICY" >/dev/null 2>&1 \
  && ok "agy: deny and ask survive" || bad "agy: deny or ask lost"
AGY_WORK_HOME="$(gen agy-work "$WORK_HOST" 0 1)"
expected=$(jq -c --arg ph work '[.servers[] | select((.role // $ph) == $ph) | select(.disabled_by_default != true and (.approval // "approve") == "approve") | (.names.agy // .id) as $n | (if has("allow_tools") then .allow_tools[] | "mcp(" + $n + "/" + . + ")" else "mcp(" + $n + "/*)" end)] | sort' "$WORK_REG")
actual=$(jq -c '[.permissions.allow[] | select(startswith("mcp("))] | sort' \
  "$AGY_WORK_HOME/.gemini/antigravity-cli/settings.json")
[ "$actual" = "$expected" ] && ! grep -q -e growwmcp -e indmoney "$AGY_WORK_HOME/.gemini/antigravity-cli/settings.json" \
  && ok "agy: work host excludes finance servers" \
  || bad "agy: work host MCP allow host gate failed"

# A switch can run a symlinked generator from a flake store revision while
# SECRETS_ENC points at a different checkout. Registry/base inputs follow the
# script's source tree, not the ciphertext path.
SOURCE_HOME="$T/home-source"
mkdir -p "$SOURCE_HOME/.claude" "$T/other-checkout"
printf '{}\n' > "$SOURCE_HOME/.claude.json"
ln -s "$GEN" "$T/generate-mcp-link"
HOME="$SOURCE_HOME" SECRETS_ENC="$T/other-checkout/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
  SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 \
  bash "$T/generate-mcp-link" "$PERSONAL_HOST" personal >"$T/gen-source.log" 2>&1
[ -s "$SOURCE_HOME/.codex/config.toml" ] \
  && jq -e '.mcpServers.context7' "$SOURCE_HOME/.config/system-config/mcp/agy/all.json" >/dev/null 2>&1 \
  && ok "source: symlinked generator loads registry and bases beside its source" \
  || bad "source: generator followed secret checkout or lost registry/base inputs"

# The two toggles reach a real switch and `mcp-refresh` through paths.env ONLY;
# nothing exports them. Until 2026-10-26 retire_stale_configs ran before that
# file was loaded, read both as off, and deleted the Codex and agy configs on
# every run (the personal Mac lost ~/.codex/config.toml when the rewrite then failed).
# Every case above exports them, which is why none of them could see it.
PE_HOME="$T/home-paths-env-only"
mkdir -p "$PE_HOME/.claude" "$PE_HOME/.codex" "$PE_HOME/.gemini/config"
printf '{}\n' > "$PE_HOME/.claude.json"
printf "SC_CODEX_CLI='1'\nSC_ANTIGRAVITY_CLI='1'\n" > "$T/paths-env-only.env"
gen_pe() {
  HOME="$PE_HOME" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
    SC_PATHS_ENV="$T/paths-env-only.env" \
    env -u SC_CODEX_CLI -u SC_ANTIGRAVITY_CLI bash "$GEN" "$PERSONAL_HOST" personal "$REG" >"$T/gen-paths-env-only.log" 2>&1
}
gen_pe
[ -s "$PE_HOME/.codex/config.toml" ] && ok "paths.env only: the Codex config is written" \
  || bad "paths.env only: no Codex config (the toggles were read before paths.env)"
gen_pe
grep -q 'is off)' "$T/gen-paths-env-only.log" \
  && bad "paths.env only: a second run retired a config of an enabled feature" \
  || ok "paths.env only: a second run retires nothing of an enabled feature"
[ -s "$PE_HOME/.codex/config.toml" ] && [ -s "$PE_HOME/.gemini/config/mcp_config.json" ] \
  && ok "paths.env only: both configs survive a second run" \
  || bad "paths.env only: a config was lost on the second run"

# ── 9. Single sign-in (2026-11-30): one ~/.mcp-auth for every client ────────
# The owner's "option A", tried on Atlassian first: a registry server flagged
# `single_sign_in` gets the SAME mcp-remote stdio entry in Claude Code (both
# logins) and Codex that agy always had, and EVERY mcp-remote entry of
# every client names the real home's sign-in folder, ABSOLUTE, so an agy profile
# started with another HOME shares it. Unflagged servers are unchanged.
SSI_HOME="$T/home-on"
AUTH="$SSI_HOME/.mcp-auth"
SSI_CC="$SSI_HOME/.claude.json"; SSI_CP="$SSI_HOME/.claude-personal/.claude.json"
SSI_AGY="$SSI_HOME/.config/system-config/mcp/agy/all.json"
SSI_CODEX="$SSI_HOME/.codex/config.toml"
case "$AUTH" in /*) ok "single sign-in: the folder under test is an absolute path" ;; *) bad "single sign-in: scratch HOME is not absolute" ;; esac

for f in "$SSI_CC" "$SSI_CP"; do
  who="$(basename "$(dirname "$f")")"
  jq -e --arg d "$AUTH" '.mcpServers["atlassian-mcp-server"]
      | .type == "stdio" and (.command | endswith("/npx")) and .args == ["-y","mcp-remote@0.17.2","https://mcp.atlassian.com/v2/mcp"]
        and .env == {MCP_REMOTE_CONFIG_DIR: $d}' "$f" >/dev/null 2>&1 \
    && ok "single sign-in: $who logs in through the shared mcp-remote entry, under the unchanged name" \
    || bad "single sign-in: $who has no shared mcp-remote entry for Atlassian"
  jq -e '.mcpServers.indmoney | .type == "http" and (has("command") | not)' "$f" >/dev/null 2>&1 \
    && ok "unflagged: $who keeps INDmoney a native remote entry" \
    || bad "unflagged: $who changed INDmoney"
  jq -e '(.mcpServers.context7.args[1] | test("^@upstash/context7-mcp@[0-9]+[.][0-9]+[.][0-9]+$")) and .mcpServers.context7 == {"command": .mcpServers.context7.command, "args": ["-y", (.mcpServers.context7.args[1])], "type": "stdio"}' "$f" >/dev/null 2>&1 \
    && ok "unflagged: $who keeps a local stdio server exactly as it was (no env added)" \
    || bad "unflagged: $who changed a local stdio server"
done
jq -e --arg d "$AUTH" '.mcpServers.atlassian | .env == {MCP_REMOTE_CONFIG_DIR: $d} and (.args | any(startswith("mcp-remote@")))' "$SSI_AGY" >/dev/null 2>&1 \
  && ok "single sign-in: agy's Atlassian entry names the shared folder in its own env" || bad "single sign-in: agy's Atlassian entry lacks the folder"
grep -A4 '^\[mcp_servers.atlassian\]$' "$SSI_CODEX" | grep -qF "env = { \"MCP_REMOTE_CONFIG_DIR\" = \"$AUTH\" }" \
  && ok "single sign-in: Codex's Atlassian entry names the shared folder (one-line inline table)" \
  || bad "single sign-in: Codex's Atlassian entry lacks the folder"

# Every mcp-remote entry of every client, flagged or not, GitHub's included.
missing="$(
  for f in "$SSI_CC" "$SSI_CP"; do jq -r --arg d "$AUTH" --arg f "$f" '.mcpServers | to_entries[] | select(.value.args // [] | any(type == "string" and startswith("mcp-remote@"))) | select(.value.env.MCP_REMOTE_CONFIG_DIR != $d) | $f + ":" + .key' "$f"; done
  jq -r --arg d "$AUTH" '.mcpServers | to_entries[] | select(.value.args // [] | any(type == "string" and startswith("mcp-remote@"))) | select(.value.env.MCP_REMOTE_CONFIG_DIR != $d) | "agy:" + .key' "$SSI_AGY"
  awk -v d="$AUTH" '
    function flush() { if (name != "" && args ~ /mcp-remote@/ && index(env, "\"MCP_REMOTE_CONFIG_DIR\" = \"" d "\"") == 0) print "codex:" name }
    /^\[/ { flush(); name = ""; args = ""; env = ""; if ($0 ~ /^\[mcp_servers\.[^.]*\]$/) { name = $0; sub(/^\[mcp_servers\./, "", name); sub(/\]$/, "", name) } next }
    name != "" && /^args = / { args = $0 }
    name != "" && /^env = /  { env = $0 }
    END { flush() }' "$SSI_CODEX"
)"
[ -z "$missing" ] \
  && ok "every mcp-remote entry of every client names the absolute shared folder" \
  || bad "mcp-remote entries without the shared folder: $(printf '%s' "$missing" | tr '\n' ' ')"
count="$(jq -r '[.mcpServers[] | select(.args // [] | any(type == "string" and startswith("mcp-remote@")))] | length' "$SSI_CC")"
[ "$count" -ge 2 ] && ok "single sign-in: the scan saw the mcp-remote entries it is meant to cover ($count in Claude)" \
  || bad "single sign-in: the scan found only $count mcp-remote entries in Claude, so it proves nothing"

# An entry with no mcp-remote in it gets no folder variable, and its env is the
# registry entry's own, value for value: the generator knows no address.
jq -e '.mcpServers.dashboards.env == {GRAFANA_URL: "https://dash.example.com/", VAULT_ADDR: "https://vault.example.com"} and (.mcpServers.context7 | has("env") | not)' "$SSI_CC" >/dev/null 2>&1 \
  && ok "unflagged: servers that are not mcp-remote entries carry no sign-in folder" \
  || bad "unflagged: a non-mcp-remote entry changed its env"

# The flag is the registry's, not a name list: flag INDmoney on a copy of the
# registry and the generator gives it the shared entry in Claude and Codex too.
FLAGDIR="$T/flagged"; mkdir -p "$FLAGDIR"
cp -R "$W/scripts" "$FLAGDIR/scripts"; cp "$W/mcp-registry.json" "$W/mcp-package-floors.json" "$W/codex-config.base.toml" "$W/agy-settings.base.json" "$W/model-brain.json" "$FLAGDIR/" 2>/dev/null
jq '(.servers[] | select(.id == "indmoney")) += {single_sign_in: true}' "$REG" > "$FLAGDIR/mcp-registry.json"
FH="$T/home-flagged"; mkdir -p "$FH/.claude"; printf '{}\n' > "$FH/.claude.json"
HOME="$FH" SECRETS_ENC="$W/secrets.env.age" SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 \
  bash "$FLAGDIR/scripts/generate-mcp-config.sh" "$PERSONAL_HOST" personal >"$T/gen-flagged.log" 2>&1
jq -e '.mcpServers.indmoney | .type == "stdio" and .args == ["-y","mcp-remote@0.17.2","https://mcp.indmoney.com/mcp"]' "$FH/.claude.json" >/dev/null 2>&1 \
  && grep -A2 '^\[mcp_servers.indmoney\]$' "$FH/.codex/config.toml" | grep -q '^command = ' \
  && ok "the flag drives it: a newly flagged server gets the shared entry in Claude Code and Codex" \
  || bad "the flag drives it: INDmoney did not follow its single_sign_in flag"

# ── 10. Zed is retired, and only the file this script wrote ────────────────
# Zed left the fleet on 2026-12-01. A Mac that switched before then still has
# the settings.json the generator wrote; it is removed, a settings file the owner
# wrote (or Zed rewrote as JSONC) is not, and nothing else under ~/.config/zed is.
retire_gen() {
  HOME="$1" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-such-age-key" \
    SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=0 SC_ANTIGRAVITY_CLI=0 \
    bash "$GEN" "$PERSONAL_HOST" personal "$REG" >"$T/gen-$2.log" 2>&1
}
ZH="$T/home-zed-generated"; mkdir -p "$ZH/.claude" "$ZH/.config/zed/themes"; printf '{}\n' > "$ZH/.claude.json"
printf '{"theme":"Fleet Dark","auto_install_extensions":{"fleet-themes":true},"context_servers":{"context7":{"command":{"path":"/x/npx","args":["-y","y"]},"enabled":true}}}\n' > "$ZH/.config/zed/settings.json"
printf '[]\n' > "$ZH/.config/zed/keymap.json"; printf '{}\n' > "$ZH/.config/zed/themes/mine.json"
retire_gen "$ZH" zed-generated
[ ! -e "$ZH/.config/zed/settings.json" ] \
  && ok "zed: the settings.json this generator wrote is removed" \
  || bad "zed: the generated settings.json is still there"
[ -f "$ZH/.config/zed/keymap.json" ] && [ -f "$ZH/.config/zed/themes/mine.json" ] \
  && ok "zed: the owner's other files under ~/.config/zed are untouched" \
  || bad "zed: something else under ~/.config/zed was removed"
grep -q 'removed the generated Zed settings' "$T/gen-zed-generated.log" \
  && ok "zed: the removal is announced" || bad "zed: the removal was silent"
retire_gen "$ZH" zed-generated-2
grep -q 'Zed' "$T/gen-zed-generated-2.log" \
  && bad "zed: a second run still talks about Zed" || ok "zed: a second run is silent about it"

ZO="$T/home-zed-own"; mkdir -p "$ZO/.claude" "$ZO/.config/zed"; printf '{}\n' > "$ZO/.claude.json"
printf '{"theme":"One Dark","vim_mode":true}\n' > "$ZO/.config/zed/settings.json"
retire_gen "$ZO" zed-own
[ "$(cat "$ZO/.config/zed/settings.json")" = '{"theme":"One Dark","vim_mode":true}' ] \
  && ok "zed: a settings.json the generator did not write is left alone" \
  || bad "zed: a hand-written settings.json was changed or removed"
grep -q 'left alone' "$T/gen-zed-own.log" \
  && ok "zed: and the generator says it left it" || bad "zed: a left-alone file went unmentioned"

ZJ="$T/home-zed-jsonc"; mkdir -p "$ZJ/.claude" "$ZJ/.config/zed"; printf '{}\n' > "$ZJ/.claude.json"
printf '// Zed settings\n{"auto_install_extensions":{"fleet-themes":true},"context_servers":{}}\n' > "$ZJ/.config/zed/settings.json"
retire_gen "$ZJ" zed-jsonc
[ -f "$ZJ/.config/zed/settings.json" ] \
  && ok "zed: a JSONC file (Zed's own format) is not mistaken for the generated one" \
  || bad "zed: a JSONC settings file was removed"

ZN="$T/home-zed-none"; mkdir -p "$ZN/.claude"; printf '{}\n' > "$ZN/.claude.json"
retire_gen "$ZN" zed-none
[ ! -e "$ZN/.config/zed" ] \
  && ok "zed: a Mac that never had Zed gets no ~/.config/zed" \
  || bad "zed: the generator created ~/.config/zed"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
