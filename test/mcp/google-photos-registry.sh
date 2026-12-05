#!/usr/bin/env bash
# The registry entry and the settings floor for the third-party Google Photos
# server: declared in the personal role's layer only, off by default, never attached to an
# unattended run, stdio with no HTTP or sign-in setting anywhere in what is
# generated, the five destructive or exfiltrating tools denied in Claude's
# floor, and the ask list left empty as the floor's policy says.
#
# Offline: the real generator runs against a scratch HOME. The security review
# behind these conditions is the owner's; this suite only holds the flake to
# them.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GEN="$W/scripts/generate-mcp-config.sh"
LAYER="$W/hosts/roles/personal.mcp-registry.json"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# What a personal Mac folds: the shared file and its role's layer. A work Mac
# folds no such layer, so its registry here is the shared file.
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
REG="$T/registry-personal.json"; layered_registry "$REG" "$LAYER"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { [ "$2" = "$3" ] && ok "$1" || bad "$1 (want '$3', got '$2')"; }
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export FLEET_CACHE_DIR="$T/fleet/cache" FLEET_CONFIG_DIR="$T/fleet/config" FLEET_STATE_DIR="$T/fleet/state"
mkdir -p "$FLEET_CACHE_DIR"

ENTRY="$(jq -c '.servers[] | select(.id == "google-photos") | del(.after)' "$LAYER")"
[ -n "$ENTRY" ] && ok "the personal role's layer declares google-photos" || { bad "no google-photos entry"; printf '0 passed, 1 failed\n'; exit 1; }
is "and a personal Mac's fold holds that entry, unchanged" "$(jq -c '.servers[] | select(.id == "google-photos")' "$REG")" "$ENTRY"
q() { printf '%s' "$ENTRY" | jq -r "$1"; }

echo "---- the entry ----"
# Personal Macs only, said by where it is declared: the shared file every Mac
# folds does not have it, and the entry itself names no host and needs no gate.
is "the shared registry does not declare it" "$(jq -c '[.servers[] | select(.id == "google-photos")] | length' "$W/mcp-registry.json")" "0"
# (What each real Mac folds is pinned by id in test/host-registry/mcp-registry-layers.sh.)
grep -v '^[[:space:]]*#' "$W/hosts/roles/personal.nix" | grep -q 'registryLayers.*personal\.mcp-registry\.json' \
  && ok "the personal role's module is what adds the layer" || bad "hosts/roles/personal.nix does not add the layer"
others="$(grep -rl --include='*.nix' 'personal\.mcp-registry\.json' "$W/hosts" "$W/flake.nix" 2>/dev/null | grep -v '/hosts/roles/personal\.nix$')"
[ -z "$others" ] && ok "and no other role, host or shared module names it" || bad "the layer is also named in: $others"
is "the entry names no host" "$(q 'has("host")')" "false"
is "and carries no role gate: a Mac has it by folding the layer" "$(q 'has("role")')" "false"
is "stdio" "$(q .kind)" "stdio"
is "never attached to an unattended run" "$(q .headless)" "false"
is "never auto-approved" "$(q .disabled_by_default)" "true"
is "started through its own launcher" "$(q .command)" '$google_photos_launcher'
is "with --transport stdio and nothing else" "$(q '.args | join(" ")')" "--transport stdio"
is "the only env is the write budget" "$(q '.env | keys | join(",")')" "PHOTOS_DAILY_WRITE_BUDGET"
is "and it is 20" "$(q .env.PHOTOS_DAILY_WRITE_BUDGET)" "20"
is "task words name Google Photos albums" "$(q '.signals.keywords | join(",")')" "google photos album,google photos albums"
for v in PHOTOS_PUBLIC_URL PHOTOS_LOGIN_URL PHOTOS_LOGIN_TOKEN MCP_BEARER_TOKEN PHOTOS_CONNECTIONS_ISSUER PHOTOS_DEFAULT_LOGIN_URL; do
  printf '%s' "$ENTRY" | grep -q "$v" && bad "the registry entry mentions $v" || ok "the registry entry does not mention $v"
done
printf '%s' "$ENTRY" | grep -qi '@' && bad "the registry entry holds something address-shaped" || ok "no account address in the entry"

echo "---- generated ----"
gen() {  # gen <tag> <role> <codex> <agy>
  local h="$T/home-$1"
  mkdir -p "$h/.claude"; printf '{}\n' > "$h/.claude.json"
  HOME="$h" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-key" SC_PATHS_ENV="$T/no-paths" \
    SC_CODEX_CLI="$3" SC_ANTIGRAVITY_CLI="$4" bash "$GEN" testhost "$2" "$([ "$2" = personal ] && printf '%s' "$REG" || printf '%s' "$W/mcp-registry.json")" >"$T/gen-$1.log" 2>&1
  printf '%s' "$h"
}
H="$(gen personal personal 1 1)"
CAT="$H/.config/system-config/mcp"
E="$(jq -c '.mcpServers["google-photos"]' "$CAT/claude/google-photos.json" 2>/dev/null)"
[ -n "$E" ] && [ "$E" != "null" ] && ok "Claude catalog: google-photos.json is written" || bad "Claude catalog: no google-photos entry"
is "Claude: the command is the launcher under ~/.local/bin" "$(printf '%s' "$E" | jq -r '.command')" "$H/.local/bin/mcp-google-photos-launcher"
is "Claude: stdio with --transport stdio only" "$(printf '%s' "$E" | jq -c '[.type, .args]')" '["stdio",["--transport","stdio"]]'
is "Claude: the entry's env is the budget alone" "$(printf '%s' "$E" | jq -c '.env')" '{"PHOTOS_DAILY_WRITE_BUDGET":"20"}'
for f in "$CAT/claude/google-photos.json" "$CAT/claude/all.json" "$CAT/agy/google-photos.json" "$CAT/agy/all.json" "$H/.codex/config.toml"; do
  if grep -qE 'PHOTOS_PUBLIC_URL|PHOTOS_LOGIN|PHOTOS_CONNECTIONS|MCP_BEARER_TOKEN|PHOTOS_TRUSTED_ACCOUNT_HEADER|GOOGLE_PHOTOS_EXPECTED_EMAIL|PHOTOS_SESSION_DIR' "$f" 2>/dev/null; then
    bad "$(basename "$f"): carries a HTTP, sign-in, bearer or account setting"
  else
    ok "$(basename "$f"): no HTTP, sign-in, bearer, account or session setting"
  fi
done
grep -q '^google-photos$' "$CAT/claude/off.txt" 2>/dev/null && ok "Claude: listed and disabled per project (off.txt)" || bad "Claude: google-photos is not on the off list"
jq -e '.mcpServers | has("google-photos") | not' "$H/.claude/.mcp.json" >/dev/null 2>&1 && ok "Claude: not in the default .mcp.json" || bad "Claude: on by default"
jq -e '.mcpServers | has("google-photos") | not' "$H/.gemini/config/mcp_config.json" >/dev/null 2>&1 && ok "agy: not in the default file" || bad "agy: on by default"
jq -e '.mcpServers["google-photos"].args == ["--transport","stdio"]' "$CAT/agy/google-photos.json" >/dev/null 2>&1 && ok "agy: the catalog entry is stdio only" || bad "agy: catalog entry wrong"
awk '/^\[mcp_servers\.google-photos\]$/{f=1;next} /^\[/{f=0} f' "$H/.codex/config.toml" > "$T/codex-section"
grep -q '^enabled = false$' "$T/codex-section" && ok "Codex: declared and disabled" || bad "Codex: not disabled"
grep -q '^args = \["--transport","stdio"\]$' "$T/codex-section" && ok "Codex: --transport stdio and nothing else" || bad "Codex: args are not --transport stdio"
# 2026-12-01 review: Codex renders approve for every server by default, which
# would let the album write tools run unasked once the owner enables the server.
# Codex's AppToolApproval enum is auto | prompt | approve (read from the binary).
is "Codex: the server's tools ask first" "$(sed -n 's/^default_tools_approval_mode = //p' "$T/codex-section")" '"prompt"'
# 2026-12-05 (round-3 review H5): a server that names allow_tools is prompt too,
# with an approve table per allowed tool; test/mcp/allow-tools.sh pins which. What
# this line guards is that no server is on any mode but approve or prompt.
is "Codex: every other server is approve or prompt, never an unknown mode" "$(awk '/^\[mcp_servers\./{s=$0} /^default_tools_approval_mode/{print s" "$0}' "$H/.codex/config.toml" | grep -v 'google-photos' | sed 's/.* //' | sort -u | tr '\n' ' ')" '"approve" "prompt" '
is "Codex: the denied tools are disabled_tools too" "$(sed -n 's/^disabled_tools = //p' "$T/codex-section")" \
  '["photos_upload","photos_upload_link","photos_download","photos_album_delete","photos_delete"]'

H2="$(gen work work 0 0)"
if grep -rqF 'google-photos' "$H2" 2>/dev/null; then bad "work host: a generated file names google-photos"; else ok "work host: no generated file names google-photos"; fi

echo "---- the settings floor ----"
FLOOR="$W/claude-settings.base.json"
for tool in photos_upload photos_upload_link photos_download photos_album_delete photos_delete; do
  jq -e --arg r "mcp__google-photos__$tool" '.permissions.deny | index($r)' "$FLOOR" >/dev/null 2>&1 \
    && ok "denied: mcp__google-photos__$tool" || bad "not denied: mcp__google-photos__$tool"
done
is "the floor denies exactly the registry's deny_tools" \
  "$(jq -c '[.permissions.deny[] | select(startswith("mcp__google-photos__")) | ltrimstr("mcp__google-photos__")] | sort' "$FLOOR")" \
  "$(q '.deny_tools | sort | tojson')"
is "no other google-photos tool is denied" "$(jq -r '[.permissions.deny[] | select(startswith("mcp__google-photos__"))] | length' "$FLOOR")" "5"
is "the ask list is still empty (the floor's policy)" "$(jq -r '.permissions.ask | length' "$FLOOR")" "0"
printf '%s' "$(jq -r '.permissions.deny[]' "$FLOOR")" | grep -q 'mcp__google-photos__\*' && bad "the whole server is denied by a wildcard" || ok "no wildcard deny, so the read tools stay usable once enabled"

echo "---- deployment ----"
grep -q '".local/bin/mcp-google-photos-launcher".*mcp-google-photos-launcher.sh' "$W/hosts/common/home/scripts.nix" \
  && ok "scripts.nix deploys the launcher" || bad "the launcher is not deployed"
grep -q 'google-photos-mcp-install.sh' "$W/scripts/tools-update.sh" && ok "tools-update.sh runs the installer" || bad "the installer is not called"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
