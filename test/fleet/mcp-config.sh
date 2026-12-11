#!/usr/bin/env bash
#
# `fleet mcp-config`: the per-session MCP file for Claude Code and agy, and the
# `-c` override lines for Codex. Offline: the catalogs it merges are the ones the
# REAL generator writes into a scratch HOME (no secret is read: the generator
# reads none), so what is asserted is the whole chain from registry to session file.
#
#   bash test/fleet/mcp-config.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
GEN="$REPO/scripts/generate-mcp-config.sh"
REAL_HOME="$HOME"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
# A registry may gate a server by role, so this suite says which role it is;
# the host name is invented, since no entry names one. No shipped entry carries
# a gate (a role's servers are its layer, 2026-12-03), so the registry rendered
# and read here is what a personal Mac folds with a gate put on one server:
# without it the "other role" cases below would pass because the id does not
# exist, whatever the gate's code does.
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="" FLEET_HOST=testhost FLEET_ROLE=personal
mkdir -p "$W/config"
# shellcheck source=test/lib/mcp-registry.sh
. "$REPO/test/lib/mcp-registry.sh"
layered_registry "$W/folded.json" "$REPO/hosts/roles/personal.mcp-registry.json"
jq '(.servers[] | select(.id == "indmoney")).role = "personal"' "$W/folded.json" > "$W/config/mcp-registry.json"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
mcfg() { python3 "$FLEET" mcp-config "$@" 2>"$W/stderr"; }
mode_of() { /usr/bin/stat -f '%Lp' "$1" 2>/dev/null; }

# The generator writes the catalogs the command merges; both clients declared.
H="$W/home"
mkdir -p "$H/.claude"; printf '{}\n' > "$H/.claude.json"
HOME="$H" SECRETS_ENC="$REPO/secrets.env.age" SC_PATHS_ENV="$W/no-such-paths.env" \
  SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 bash "$GEN" testhost personal "$W/config/mcp-registry.json" > "$W/gen.log" 2>&1
export FLEET_MCP_CATALOG_DIR="$H/.config/system-config/mcp"
[ -f "$FLEET_MCP_CATALOG_DIR/claude/atlassian.json" ] && ok "setup: the generator wrote the catalogs" || { bad "setup: no catalogs (see gen.log)"; sed 's/^/    /' "$W/gen.log"; }
CC="$FLEET_MCP_CATALOG_DIR/claude"

# ── claude ────────────────────────────────────────────────────────────────────
mcfg --client claude --servers atlassian,context7 --out "$W/c1.json"; is "claude: exits 0" "$?" "0"
is "claude: the file holds exactly the chosen servers, under Claude's names" "$(jq -c '.mcpServers | keys' "$W/c1.json")" '["atlassian-mcp-server","context7"]'
is "claude: each entry is the catalog's own" "$(jq -cS '.mcpServers' "$W/c1.json")" \
  "$(jq -cSs '.[0].mcpServers * .[1].mcpServers' "$CC/atlassian.json" "$CC/context7.json")"
is "claude: the file is private" "$(mode_of "$W/c1.json")" "600"
is "claude: Atlassian is the shared mcp-remote stdio entry, name unchanged" \
  "$(jq -c '.mcpServers["atlassian-mcp-server"] | [.type, .args[1], (.env.MCP_REMOTE_CONFIG_DIR | startswith("/"))]' "$W/c1.json")" '["stdio","mcp-remote@0.17.2",true]'
mcfg --client claude --servers "" --out "$W/c2.json"; is "claude: an empty list exits 0" "$?" "0"
is "claude: an empty list is exactly {\"mcpServers\":{}}" "$(tr -d '\n' < "$W/c2.json")" '{"mcpServers":{}}'
mcfg --client claude --servers atlassian,atlassian --out "$W/c3.json"; is "claude: a repeated id is one entry" "$(jq '.mcpServers | length' "$W/c3.json")" "1"
mcfg --client claude --servers GitHub --out "$W/c4.json"
is "claude: GitHub carries the launcher and no token" "$(jq -c '.mcpServers.GitHub | [(.command | endswith("mcp-secret-launcher")), .args[0], (tostring | test("Bearer [A-Za-z0-9_]{20,}") | not)]' "$W/c4.json")" '[true,"github",true]'
rm -f "$W/c5.json"; mcfg --client claude --servers context7,nosuch,alsonot --out "$W/c5.json"; is "claude: an unknown id is status 2" "$?" "2"
case "$(cat "$W/stderr")" in *nosuch*alsonot*) ok "claude: the error names every unknown id" ;; *) bad "claude: the error names every unknown id ($(cat "$W/stderr"))" ;; esac
[ ! -e "$W/c5.json" ] && ok "claude: nothing is written on an error" || bad "claude: a file was written on an error"
mcfg --client claude --servers computer-use --out "$W/c6.json"; is "claude: a server Claude never gets is unknown there" "$?" "2"
mcfg --client claude --servers all --out "$W/c7.json"; is "claude: 'all' is not a server id" "$?" "2"
mcfg --client claude --servers ../agy/atlassian --out "$W/c8.json"; is "claude: a path is not a server id" "$?" "2"
mcfg --client claude --servers context7 >/dev/null 2>&1; is "claude: --out is required" "$?" "2"
mcfg --client nosuch --servers context7 --out "$W/x.json" >/dev/null 2>&1; is "an unknown client is a usage error" "$?" "2"

# ── claude: the delegate subagents (issue #378) ──────────────────────────────
# A server the session was started without is one subagent away: --agents-out
# writes, for `claude --agents`, each server that declares an `agent` and is
# not among --servers, with the catalog's own entry inline.
mcfg --client claude --servers atlassian --out "$W/d1.json" --agents-out "$W/d1.agents.json"; is "delegates: exits 0 beside the session file" "$?" "0"
is "delegates: the session file is what it was" "$(jq -c '.mcpServers | keys' "$W/d1.json")" '["atlassian-mcp-server"]'
is "delegates: the browser is offered when the session does not load it" "$(jq -c 'keys' "$W/d1.agents.json")" '["browser"]'
is "delegates: it carries the catalog's own entry inline, under Claude's name" \
  "$(jq -cS '.browser.mcpServers' "$W/d1.agents.json")" "$(jq -cS '[.mcpServers]' "$CC/claude-safari.json")"
is "delegates: its tools are the server's own and no others (it reads untrusted pages, so no file tool)" "$(jq -c '.browser.tools' "$W/d1.agents.json")" '["mcp__claude-safari__*"]'
mkdir -p "$W/toolagent"; jq '(.servers[] | select(.id == "claude-safari")).agent.tools = ["Read", "", 7]' "$W/config/mcp-registry.json" > "$W/toolagent/mcp-registry.json"
FLEET_CONFIG_DIR="$W/toolagent" mcfg --client claude --servers "" --agents-out "$W/d1b.agents.json"
is "delegates: tools a registry entry names follow the server's own" "$(jq -c '.browser.tools' "$W/d1b.agents.json")" '["mcp__claude-safari__*","Read"]'
is "delegates: description, prompt and model are the registry's" \
  "$(jq -c '[.browser.description, .browser.prompt, .browser.model]' "$W/d1.agents.json")" "$(jq -c '.servers[] | select(.id == "claude-safari") | .agent | [.description, .prompt, .model]' "$W/config/mcp-registry.json")"
is "delegates: the file is private" "$(mode_of "$W/d1.agents.json")" "600"
mcfg --client claude --servers atlassian,claude-safari --agents-out "$W/d2.agents.json"; is "delegates: --out is not needed with --agents-out" "$?" "0"
is "delegates: a server the session loads needs no delegate" "$(tr -d '\n' < "$W/d2.agents.json")" '{}'
mcfg --client claude --servers "" --agents-out "$W/d3.agents.json"; is "delegates: an empty list offers every delegate" "$(jq -c 'keys' "$W/d3.agents.json")" '["browser"]'
FLEET_MCP_CATALOG_DIR="$W/no-catalogs" mcfg --client claude --servers "" --agents-out "$W/d4.agents.json"
is "delegates: a host with no entry for the server offers none" "$(tr -d '\n' < "$W/d4.agents.json")" '{}'
rm -f "$W/d5.agents.json"; mcfg --client claude --servers nosuch --agents-out "$W/d5.agents.json"; is "delegates: an unknown id is still status 2" "$?" "2"
[ ! -e "$W/d5.agents.json" ] && ok "delegates: and nothing is written" || bad "delegates: a file was written on an error"
mcfg --client agy --servers context7 --out "$W/ws/a.json" --agents-out "$W/d6.agents.json" >/dev/null 2>&1; is "delegates: only Claude Code takes them" "$?" "2"
mkdir -p "$W/badagent"; jq '(.servers[] | select(.id == "claude-safari")).agent = {"name": "browser", "description": ""}' "$W/config/mcp-registry.json" > "$W/badagent/mcp-registry.json"
FLEET_CONFIG_DIR="$W/badagent" mcfg --client claude --servers "" --agents-out "$W/d7.agents.json"
is "delegates: an agent without a description and a prompt is not offered" "$(tr -d '\n' < "$W/d7.agents.json")" '{}'

# The one definition of where a catalog is read from also answers whether there
# is one (`fleet profile` reports no catalog as open, which keeps a strict list
# from hiding servers the person added by hand).
has_cat() { FLEET_MCP_CATALOG_DIR="$1" PYTHONPATH="$REPO/scripts/lib" python3 -c 'import sys; from fleetlib import cmd_mcp_config as m; print(m.has_catalog(sys.argv[1]))' "$2"; }
is "catalog: the generator's claude catalog is one" "$(has_cat "$FLEET_MCP_CATALOG_DIR" claude)" "True"
is "catalog: and its agy one" "$(has_cat "$FLEET_MCP_CATALOG_DIR" agy)" "True"
is "catalog: a folder that does not exist is none" "$(has_cat "$W/no-catalogs" claude)" "False"
mkdir -p "$W/only-all/claude"; printf '{"mcpServers":{}}\n' > "$W/only-all/claude/all.json"
is "catalog: all.json alone is none (no server was generated)" "$(has_cat "$W/only-all" claude)" "False"
is "catalog: another client's is not this client's" "$(has_cat "$W/only-all" agy)" "False"
FLEET_MCP_CATALOG_DIR="$W/only-all" mcfg --client claude --servers "" --agents-out "$W/d8.agents.json"
is "delegates: with no catalog there is nothing to carry, so none are offered" "$(tr -d '\n' < "$W/d8.agents.json")" '{}'

# ── agy ───────────────────────────────────────────────────────────────────────
mcfg --client agy --servers prometheus,GitHub --out "$W/ws/.agents/mcp_config.json"; is "agy: exits 0 and makes the workspace folder" "$?" "0"
is "agy: the file holds the chosen servers in agy's shape" "$(jq -c '.mcpServers | keys' "$W/ws/.agents/mcp_config.json")" '["GitHub","prometheus"]'
is "agy: entries are the catalog's own (command and args, no url or type)" \
  "$(jq -c '[.mcpServers[] | (has("command") and (has("url") | not) and (has("type") | not))] | all' "$W/ws/.agents/mcp_config.json")" "true"
is "agy: the file is private" "$(mode_of "$W/ws/.agents/mcp_config.json")" "600"
mcfg --client agy --servers atlassian --out "$W/ws/atl.json"
is "agy: Atlassian keeps the discovery wrapper and the sign-in folder" \
  "$(jq -c '.mcpServers.atlassian | [(.args[0] | endswith("agy-mcp-compat.js")), (.env.MCP_REMOTE_CONFIG_DIR | startswith("/"))]' "$W/ws/atl.json")" '[true,true]'
mcfg --client agy --servers "" --out "$W/ws/empty.json"; is "agy: an empty list is {\"mcpServers\":{}}" "$(tr -d '\n' < "$W/ws/empty.json")" '{"mcpServers":{}}'
mcfg --client agy --servers nosuch --out "$W/ws/bad.json"; is "agy: an unknown id is status 2" "$?" "2"
FLEET_MCP_CATALOG_DIR="$W/no-catalogs" mcfg --client agy --servers context7 --out "$W/ws/none.json"; is "agy: a host with no agy catalog says every id is unknown" "$?" "2"

# ── codex ─────────────────────────────────────────────────────────────────────
out="$(mcfg --client codex --servers atlassian,context7)"; is "codex: exits 0" "$?" "0"
registry_ids="$(jq -r --arg r personal '.servers[] | select((.role // $r) == $r) | .id' "$W/config/mcp-registry.json" | wc -l | tr -d ' ')"
is "codex: one line per server this host knows" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "$registry_ids"
is "codex: a chosen server is true" "$(printf '%s\n' "$out" | grep -c '^mcp_servers\.\(atlassian\|context7\)\.enabled=true$')" "2"
is "codex: every other server is false, so unneeded local ones go off too" "$(printf '%s\n' "$out" | grep -c '\.enabled=false$')" "$((registry_ids - 2))"
case "$out" in *'mcp_servers.GitHub.enabled=false'*) ok "codex: names are the registry's own spelling" ;; *) bad "codex: names are the registry's own spelling" ;; esac
out="$(mcfg --client codex --servers "")"; is "codex: an empty list turns everything off" "$(printf '%s\n' "$out" | grep -c '\.enabled=true$')" "0"
mcfg --client codex --servers nosuch >/dev/null; is "codex: an unknown id is status 2" "$?" "2"
case "$(cat "$W/stderr")" in *nosuch*) ok "codex: and the error names it" ;; *) bad "codex: and the error names it" ;; esac
mcfg --client codex --servers indmoney >/dev/null; is "codex: a server gated to this Mac's role is known" "$?" "0"
FLEET_ROLE=work mcfg --client codex --servers indmoney >/dev/null; is "codex: a server for the other role is unknown here" "$?" "2"
FLEET_ROLE="" mcfg --client codex --servers indmoney >/dev/null; is "codex: and unknown on a Mac that declares no role" "$?" "2"
FLEET_ROLE=work mcfg --client codex --servers computer-use >/dev/null; is "codex: computer-use has no gate, so a work Mac knows it" "$?" "0"
mcfg --client codex --servers context7 --out "$W/codex.txt" >/dev/null; is "codex: --out also writes the lines" "$(grep -c '^mcp_servers\.' "$W/codex.txt")" "$registry_ids"
# A name that is not a bare TOML key is quoted.
mkdir -p "$W/oddconf"; printf '{"servers":[{"id":"odd","names":{"codex":"odd name"},"kind":"stdio","command":"x"}]}\n' > "$W/oddconf/mcp-registry.json"
is "codex: a name with a space is a quoted key" "$(FLEET_CONFIG_DIR="$W/oddconf" mcfg --client codex --servers odd)" 'mcp_servers."odd name".enabled=true'

# The lines are what `codex -c` accepts: the generated config.toml plus these
# overrides must list the chosen servers enabled and the rest not.
CODEX="$REAL_HOME/.local/bin/codex"
if [ -x "$CODEX" ]; then
  mkdir -p "$W/codex-home" "$W/codex-h"; cp "$H/.codex/config.toml" "$W/codex-home/config.toml"
  args=(); while IFS= read -r line; do args+=(-c "$line"); done < <(mcfg --client codex --servers atlassian,context7)
  HOME="$W/codex-h" CODEX_HOME="$W/codex-home" timeout 30 "$CODEX" "${args[@]}" mcp list --json > "$W/codex.json" 2>"$W/codex.err"
  is "codex: the real binary, given the lines, enables exactly the chosen servers" \
    "$(jq -c '[.[] | select(.enabled) | .name] | sort' "$W/codex.json" 2>/dev/null)" '["atlassian","context7"]'
else
  printf 'SKIP  codex is not installed at %s\n' "$CODEX"
fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
