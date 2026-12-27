#!/usr/bin/env bash
# Generates MCP server configs for Claude Code (both identities) and,
# on the hosts that declare them (sc.features.codexCli / .antigravityCli), the
# OpenAI Codex CLI and the Antigravity CLI -- plus those two tools' declared
# SETTINGS floors, which live in the same files as their MCP entries for codex
# (one config.toml) and in a file of its own for agy.
#
# Two different ownership contracts, and the difference is deliberate:
#   - a file only this flake writes is written WHOLE (the MCP configs, and
#     codex's config.toml apart from the project-trust tables carried over)
#   - a file the TOOL also writes is MERGED key by key, ours winning
#     (agy's settings.json -- the TUI puts the human's own preferences there)
#
# One source of truth, three native shapes, and the shapes genuinely differ --
# each was measured against its own binary on 2026-09-20 rather than copied
# from a neighbour: Claude Code takes {"type":"http","url":...}, agy takes
# `serverUrl` and REFUSES `url` ("legacy fields like url or httpUrl are not
# supported", antigravity.google/docs/mcp), and codex takes `url` in TOML. The
# Antigravity configs were deleted
# rather than written from 2026-08-30 until that date; a host that does not
# declare the feature still has them deleted.
#
# No generated file carries a credential (2026-11-30). The GitHub token and the
# Prometheus login used to be decrypted here and written into the files of every
# client; both servers now start through scripts/mcp-secret-launcher.sh,
# which reads secrets.env.age when the server starts, as mcp-grafana-launcher.sh
# always has. So this script no longer reads secrets at all, a rotation is
# `secrets-edit` alone, and test/mcp/generated-config.sh plants credentials in a
# scratch secrets file and asserts none reaches a generated file.
#
# To edit secrets:  secrets-edit
# To re-run:        mcp-refresh

set -uo pipefail

# --help first (2026-12-27): it used to be taken for a hostname and
# the command simply ran. Every argument is read, because the shell alias
# passes this Mac's name first.
for _a in "$@"; do
  case "$_a" in
    -h|--help) cat <<'EOF'
Usage: generate-mcp-config [<hostname> [<role> [<registry.json>]]]      (alias: mcp-refresh)

Writes the MCP server lists for Claude Code and, where they are on, Codex and
agy, with those two tools' declared settings. Without arguments it takes this
Mac's name and the registry the last switch installed.
EOF
      exit 0 ;;
    -*) echo "generate-mcp-config: unknown flag: $_a (try --help)" >&2; exit 2 ;;
  esac
done
unset _a

# ── Resolve scripts/lib/*.sh from any deploy location ─────────────────────────
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")")" && pwd)"
_LIBDIR="$SCRIPT_DIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/claude-mcp-off.sh
. "$_LIBDIR/claude-mcp-off.sh"
# shellcheck source=lib/mcp-pins.sh
. "$_LIBDIR/mcp-pins.sh"
unset _LIBDIR

# Activation runs us under sudo with a sparse PATH; seed the standard locations.
sc_seed_path

# Host gating: activation.nix passes the nix-darwin hostname as $1, for a
# server the registry pins to one Mac (`host`; the committed registry pins
# none since 2026-12-03). A run without it falls back to scutil/hostname.
# HostName first: nix-darwin pins it from networking.hostName, while macOS
# renames LocalHostName on a Bonjour collision ("<name>-2"), which would drop
# every host-pinned server from a direct invocation.
HOSTNAME_ARG="${1:-$(sc_host)}"
# Role gating: a server may also be declared for one ROLE (`role` in the
# registry), which says "Macs of this label only" without naming a Mac. No
# committed entry carries one (a role's own servers are a registry layer its
# module adds); the gate is there for a file that wants it. The activation and the mcp-refresh alias pass it as $2;
# a bare run takes SC_ROLE from paths.env further down. With neither, no
# role-gated server is rendered: one that belongs to the personal side must
# never appear on a Mac that cannot say it is one.
ROLE_ARG="${2:-}"
# Which registry: a host may get servers on top of the shared file
# (sc.mcp.registryLayers; the fold is Nix's, hosts/common/mcp-registry.nix),
# so the activation and the mcp-refresh alias pass the folded file as $3.
REGISTRY_ARG="${3:-}"

# ── Resolve secrets helper from any deploy location ──────────────────────────
# Only for its SECRETS_ENC default, which the legacy-layout registry lookup below
# falls back to. This script reads no secret.
for candidate in \
  "$SCRIPT_DIR/lib/secrets.sh" \
  "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/lib/secrets.sh" \
  "${SC_SYSTEM_REPO:-}/scripts/lib/secrets.sh"
do
  if [ -f "$candidate" ]; then
    # shellcheck disable=SC1090
    . "$candidate"
    break
  fi
done

if ! declare -F secrets_load >/dev/null 2>&1; then
  echo "ERROR: generate-mcp-config: cannot locate scripts/lib/secrets.sh" >&2
  exit 1
fi

# ── Paths ─────────────────────────────────────────────────────────────────────
# Script and declarative inputs must come from the SAME flake revision on a
# switch. SECRETS_ENC is intentionally independent: it points at the owner's
# ciphertext in the canonical checkout, which may be older than this switch.
SYSTEM_CONFIG_DIR="$(dirname "$SCRIPT_DIR")"
# A standalone copied script has no adjacent registry; use the canonical
# checkout only in that legacy layout.
[ -f "$SYSTEM_CONFIG_DIR/mcp-registry.json" ] || SYSTEM_CONFIG_DIR="$(dirname "$SECRETS_ENC")"
# A run with fewer arguments (mcp-remote-latest.sh, pending's command, a run
# by hand) reads the folded file the last switch linked into this home; only
# with neither is it the shared file beside this script. A file that was named
# either way and cannot be read is NOT replaced by the shared one: the gate
# below ends the run, because the shared file alone would rewrite every
# client's config without this host's own servers. -L: a link whose store path
# was collected is still a registry that was named.
HOME_REGISTRY="${HOME}/.config/system-config/mcp-registry.json"
if [ -n "$REGISTRY_ARG" ]; then
  REGISTRY_FILE="$REGISTRY_ARG"
elif [ -e "$HOME_REGISTRY" ] || [ -L "$HOME_REGISTRY" ]; then
  REGISTRY_FILE="$HOME_REGISTRY"
else
  REGISTRY_FILE="$SYSTEM_CONFIG_DIR/mcp-registry.json"
fi
TOOLBOX="${HOME}/.local/bin/toolbox"

CLAUDE_MCP="${HOME}/.claude/.mcp.json"
CLAUDE_JSON="${HOME}/.claude.json"
# Second Claude Code identity (the personal account via the `claude` alias,
# CLAUDE_CONFIG_DIR=~/.claude-personal) needs its own copy of the merged
# server set — it reads MCP from its own .claude.json, not .mcp.json, and
# that file can't be symlinked to the default one (it also carries oauthAccount).
CLAUDE_PERSONAL_JSON="${HOME}/.claude-personal/.claude.json"
# Copilot CLI/IntelliJ configs are no longer generated (dropped 2026-08-22)
# since their last copies inline live secrets; retired below.
# Zed was managed until 2026-12-01; the settings file this script wrote for it is
# only retired now (retire_stale_configs).
ZED_SETTINGS="${HOME}/.config/zed/settings.json"
# Antigravity CLI. Retired fleet-wide 2026-08-30 and re-adopted on the hosts
# that DECLARE it on 2026-09-20 (sc.features.antigravityCli -> SC_ANTIGRAVITY_CLI
# below): where the toggle is off these are still deleted, which is what keeps
# the 2026-08-30 reason intact -- a leftover copy of either file parked a live
# GH_TOKEN and a Prometheus password outside the secrets-edit rotation. The
# legacy path is retired on EVERY host, declared or not: agy 1.2.7 reads
# config/mcp_config.json (measured) and nothing reads the old one.
AGY_MCP="${HOME}/.gemini/config/mcp_config.json"
AGY_MCP_LEGACY="${HOME}/.gemini/antigravity-cli/mcp.json"
# agy's own settings floor. THE PATH IS antigravity-cli/, not ~/.gemini/
# settings.json: measured 2026-09-20 off agy 1.2.7, whose builtin
# documentation says "The CLI is configured via
# ~/.gemini/antigravity-cli/settings.json" and whose changelog strings call it
# "global settings". Unlike the MCP config beside it this file is NOT ours to
# own -- the TUI writes the human's own preferences into it -- so the merge
# takes only the keys agy-settings.base.json declares.
AGY_SETTINGS="${HOME}/.gemini/antigravity-cli/settings.json"
AGY_SETTINGS_BASE="${SYSTEM_CONFIG_DIR}/agy-settings.base.json"
# The per-session enable files (write_catalog, below).
MCP_CATALOG_DIR="${HOME}/.config/system-config/mcp"
# OpenAI Codex CLI (sc.features.codexCli -> SC_CODEX_CLI). ONE file carries
# both the settings floor and the MCP servers, so this generator writes the
# whole of it: codex-config.base.toml verbatim, then a generated
# [mcp_servers.*] block. TOML tables are order-independent, so appending is a
# valid merge and needs no TOML writer -- the base file deliberately declares
# no [mcp_servers.*] table of its own.
CODEX_CONFIG="${HOME}/.codex/config.toml"
CODEX_BASE="${SYSTEM_CONFIG_DIR}/codex-config.base.toml"
# Which model each tool thinks with is model-brain.json's, resolved per host by
# scripts/model-brain.sh (2026-09-26). For codex and agy that resolver only
# READS files the tools already wrote -- the codex catalog, agy's log -- and
# never runs either tool, so calling it here adds no network and no OAuth. The
# ranking and the resolver come from this same flake revision.
model_brain() { MODEL_BRAIN_FILE="$SYSTEM_CONFIG_DIR/model-brain.json" bash "$SYSTEM_CONFIG_DIR/scripts/model-brain.sh" "$@" </dev/null; }
# Written when the credential guard below refuses to rewrite config.toml, and
# removed by the next run that does write it. That refusal is permanent until
# a human moves the file aside, so it belongs in `pending` and not in one line
# of switch scroll -- the same shape, and for the same reason, as
# SECRETS_MISSING_MARKER above.
CODEX_STUCK_MARKER="$HOME/.cache/system-config/codex-config.not-written"

# Registry validity is a generation gate: a partial server set must not replace
# a previously working config.
if ! jq -e '.servers | type == "array"' "$REGISTRY_FILE" >/dev/null 2>&1; then
  echo "  ERROR: invalid MCP registry: $REGISTRY_FILE" >&2
  exit 1
fi
# Said on every run: with three places it can come from, a config that lacks a
# server is otherwise a guess.
echo "  Registry: $REGISTRY_FILE"

# ── Retire configs that hold a token nothing rotates any more ───────────────
# Each is a copy outside the secrets-edit -> mcp-refresh rotation:
#   - the LEGACY agy path, on every host: agy 1.2.7 reads config/
#     mcp_config.json and nothing reads antigravity-cli/mcp.json, whose
#     leftover inlined a live GH_TOKEN and a Prometheus password
#   - agy's config and catalog where sc.features.antigravityCli is off
#   - the Codex config where sc.features.codexCli is off, only if this
#     generator wrote it (its header): a human's config.toml carries no such
#     marker, and ~/.codex/auth.json, the sign-in, is never touched
#   - the Copilot CLI and IntelliJ configs, not generated since 2026-08-22;
#     recreate by hand if Copilot ever returns
#   - Zed's settings.json, which held every MCP command path and the sign-in
#     folder, but only a file this script wrote: see retire_zed_settings
# Zed is no longer installed or configured by this flake, so the settings.json
# an earlier switch wrote is a stale copy nothing regenerates. It is recognised
# by its content, not its name, because Zed itself and the owner also write that
# path: the generated file always carried `context_servers` entries in the shape
# this script rendered ({command:{path,args,env}, enabled}) over a base layer
# that auto-installed the Fleet theme extension. A file that does not parse as
# JSON (Zed's own settings are JSONC) or lacks either mark is left alone and
# named, and the rest of ~/.config/zed is never touched.
retire_zed_settings() {
  [ -f "$ZED_SETTINGS" ] || return 0
  if jq -e '(.context_servers | type == "object" and length > 0
             and all(.[]; (.command.path | type == "string") and (.enabled | type == "boolean")))
            and (.auto_install_extensions["fleet-themes"] == true)' \
       "$ZED_SETTINGS" >/dev/null 2>&1; then
    rm -f "$ZED_SETTINGS" \
      && echo "  removed the generated Zed settings (Zed is no longer managed): $ZED_SETTINGS"
    rmdir "$(dirname "$ZED_SETTINGS")" 2>/dev/null || true
  else
    echo "  NOTE: $ZED_SETTINGS is not the file this script generated -- left alone (delete it by hand if Zed is gone)"
  fi
}
retire_stale_configs() {
  local f
  for f in "$AGY_MCP_LEGACY" "${HOME}/.copilot/mcp-config.json" \
           "${HOME}/.config/github-copilot/intellij/mcp.json"; do
    if [ -f "$f" ]; then rm -f "$f" && echo "  removed a retired MCP config (stale inlined secrets): $f"; fi
  done
  if [ "${SC_ANTIGRAVITY_CLI:-0}" != "1" ]; then
    if [ -f "$AGY_MCP" ]; then
      rm -f "$AGY_MCP" \
        && echo "  removed the Antigravity MCP config (sc.features.antigravityCli is off): $AGY_MCP"
    fi
    rm -rf "${MCP_CATALOG_DIR:?}/agy"
  fi
  if [ "${SC_CODEX_CLI:-0}" != "1" ] && [ -f "$CODEX_CONFIG" ] \
     && head -1 "$CODEX_CONFIG" | grep -qF "generate-mcp-config.sh"; then
    rm -f "$CODEX_CONFIG" \
      && echo "  removed the generated Codex config (sc.features.codexCli is off): $CODEX_CONFIG"
  fi
  retire_zed_settings
}
# Called below, right after sc_load_paths: it reads SC_CODEX_CLI and
# SC_ANTIGRAVITY_CLI, which come from paths.env, and until 2026-10-26 it ran
# BEFORE that file was loaded. With neither exported by the caller -- every
# switch, every mcp-refresh -- both features read as off, so each run deleted
# ~/.codex/config.toml and agy's mcp_config.json and only rewrote them further
# down. When the Codex rewrite then failed (a model-ranking miss), the personal Mac was
# left with no config.toml at all.

# The marker an earlier version of this script left when it wrote PLACEHOLDER
# credentials (a fresh Mac, before age was reachable). Nothing writes it now, so
# a copy left by an earlier run is removed rather than left for `pending` to
# report for ever.
rm -f "$HOME/.cache/system-config/mcp-config.secrets-missing" 2>/dev/null

# Grafana MCP: generated configs invoke the LAUNCHER (resolves the service
# account token at run time, no secret baked in), not the raw binary.
MCP_GRAFANA_LAUNCHER="${HOME}/.local/bin/mcp-grafana-launcher"
# The same for every other server that needs a credential (GitHub, Prometheus):
# `mcp-secret-launcher <profile> -- <command> ...` reads the secrets when the
# server starts, so no generated file below holds one.
MCP_SECRET_LAUNCHER="${HOME}/.local/bin/mcp-secret-launcher"
# The third-party Google Photos server starts through its own launcher (the
# account and the session live outside the repo and the launcher refuses to
# start without them); see scripts/mcp-google-photos-launcher.sh.
MCP_GOOGLE_PHOTOS_LAUNCHER="${HOME}/.local/bin/mcp-google-photos-launcher"
# mcp-remote's sign-in folder, ABSOLUTE and the real home's (2026-11-30). Every
# mcp-remote entry of every client names it in MCP_REMOTE_CONFIG_DIR (0.1.x
# and 0.17.2 both read that variable; unset, they use ~/.mcp-auth of the HOME
# they were started with). A client started with another
# HOME, an agy profile, would otherwise sign in to its own folder.
MCP_AUTH_DIR="${HOME}/.mcp-auth"

# mcp-remote version. Since 2026-09-20 this is the version of the single
# sign-in proxy entry (`proxied` below) and of the agy and Codex stdio
# overrides, NOT Claude Code's OAuth path: Claude Code registers the OAuth
# servers natively (see the NATIVE REMOTE block below).
#
# The line below is the FLOOR and it must keep this exact shape:
# mcp-remote-latest.sh, pending-setup.sh and fleetlib/mcp_registry.py read the
# version off it. Since 2026-12-02 the version the configs name is npm's newest
# release, which mcp-remote-latest.sh (tools-update, every plain switch) writes
# to ~/.cache/system-config/mcp-remote-version; it is taken only when it is a
# plain x.y.z at or above the floor, so a garbled or older answer changes
# nothing and a Mac that has never asked renders the floor. growwmcp names the
# same version and keeps its FIXED callback port (its own 0.1.18 pin went that
# day: since 0.2 sign-ins live in one `mcp-remote-v1` folder, not one per
# version, so a version move no longer costs a consent).
MCP_REMOTE="mcp-remote@0.17.2"
_mr_floor="${MCP_REMOTE#mcp-remote@}"
_mr_seen="$(head -n 1 "$HOME/.cache/system-config/mcp-remote-version" 2>/dev/null || true)"
if printf '%s' "$_mr_seen" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' \
   && [ "$(printf '%s\n%s\n' "$_mr_floor" "$_mr_seen" | sort -V | tail -n 1)" = "$_mr_seen" ]; then
  MCP_REMOTE="mcp-remote@$_mr_seen"
fi
unset _mr_floor _mr_seen

# The npx/uvx-started servers' packages, each at an EXACT version (round-3
# security review H5; they used to be `<package>@latest`, fetched and run at
# every server start). The version is the one mcp-pins-latest.sh recorded at the
# last switch, when it is a plain x.y.z at or above the floor in
# mcp-package-floors.json, else the floor (scripts/lib/mcp-pins.sh). The result
# is {"$apple_mcp": "apple-mcp@1.0.0", ...}: the registry placeholders the
# resolver below fills. A floors file that cannot be read ends the run: a config
# naming a placeholder nobody resolved would start no server in any client.
MCP_PINS_JSON="$(mcp_pins_json "$SYSTEM_CONFIG_DIR/mcp-package-floors.json")" || {
  echo "  ERROR: cannot resolve the MCP package versions from $SYSTEM_CONFIG_DIR/mcp-package-floors.json" >&2
  exit 1
}

# ── The three OAuth servers, as NATIVE remote entries for Claude Code ────────
# Measured 2026-09-20, which is why this changed. Under mcp-remote EVERY
# Claude Code process on this Mac -- interactive sessions, every `claude -p` a
# script or a subagent runs, every `claude --bg` task -- spawns its own
# mcp-remote child, and mcp-remote opens the browser ITSELF, unattended, the
# moment its cached token cannot be refreshed. Nobody completes a page that
# appears behind a headless run, so the next process opens another: that day's
# agents made 86 separate MCP connections for these three servers and left 9
# tabs on mcp.atlassian.com and 1 on indmoney.com in Safari.
#
# Claude Code's own remote-MCP client does not behave that way: an
# unauthenticated native server is reported as "needs authentication" and the
# OAuth is only ever started by a human running /mcp in an interactive
# session. Claude Code holds and refreshes the tokens itself, and every
# process -- headless ones included -- reuses them. Proved the same day in a
# scratch config: `claude -p --strict-mcp-config --mcp-config` naming all
# three unauthenticated native servers answered "needs authorization" for
# each, with Safari's tab count 5 before and 5 after and no mcp-remote process
# spawned.
#
# All three already speak streamable HTTP and answer an unauthenticated POST
# with a 401 + WWW-Authenticate, which is the discovery the native client
# needs -- mcp-remote was only ever proxying them (Groww is the exception found
# on 2026-12-25, below). Its second wrinkle:
# https://mcp.groww.in/mcp answers 307 to the TRAILING-SLASH form, so
# the native entry names /mcp/ directly rather than relying on a POST redirect
# being followed with its body intact. Atlassian is on /v2/mcp for every
# client since 2026-11-30 (Atlassian removes /v1/mcp on 2027-03-01); that move
# started each client's grant and each mcp-remote cache cold, so each
# re-authorises once. The agy and Codex Groww entries keep the slashless URL on
# purpose: the md5 of the URL IS the mcp-remote cache key, so
# changing it there would strand that cached grant.
#
# Groww left this list on 2026-12-25: its native sign-in cannot succeed. Groww
# answers every client registration with one fixed client, whose only local
# return address is http://localhost:52155/oauth/callback, whatever address was
# asked for. Claude Code always answers on /callback (its callbackPort moves the
# port, not the path), so the consent page ends in "Invalid redirect URL".
# mcp-remote on port 52155 is that address exactly, so the registry gives
# Claude Code the entry Codex and agy already had, and one consent serves all
# three. It stays off by default, so a session starts it only where it was
# enabled; there, an expired grant can open a browser page.
#
# All three entries carry --skip-issuer-metadata-validation. api.groww.in serves
# metadata whose issuer is https://groww.in, and mcp-remote refuses that: the
# move to 0.17.2 on 2026-12-02 had cut Groww off in Codex and agy unnoticed
# (measured with 0.19.0: "expected https://api.groww.in/, received
# https://groww.in"). --authorization-server, which keeps the check, has nothing
# to name: https://groww.in answers 404 for the document. The flag drops that one
# comparison for Groww alone; PKCE, state and TLS stay. --auth-timeout 300: the
# default 30 seconds is shorter than a login with a one-time code.
#
# INDmoney pins its scopes (`oauth.scopes`, the same day). Unpinned, Claude Code
# asks for every scope the server advertises today with the client it registered
# before; INDmoney had added scopes since, and refused the sign-in ("Client was
# not registered with scope market:read"). The pinned two are the read ones, and
# what INDmoney gives a client that names none. A registration older than the
# pin is cleared once per login with `claude mcp logout indmoney`.
ATLASSIAN_MCP_URL="https://mcp.atlassian.com/v2/mcp"
INDMONEY_MCP_URL="https://mcp.indmoney.com/mcp"
GROWW_MCP_URL="https://mcp.groww.in/mcp/"

# Resolve an interpreter to a STABLE absolute path. MCP hosts launched from the
# Dock don't inherit the shell/systemPath PATH, so a
# bare "npx"/"uvx" command silently fails to spawn there. Prefer the nix-darwin
# system/profile symlinks (repointed on every switch, GC-stable) over a raw
# /nix/store path; fall back to the bare name so nothing regresses if absent.
resolve_bin() {
  local name="$1" c
  for c in \
    "/run/current-system/sw/bin/$name" \
    "/etc/profiles/per-user/$USER/bin/$name" \
    "$HOME/.nix-profile/bin/$name"; do
    [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
  done
  command -v "$name" 2>/dev/null || printf '%s\n' "$name"
}
NPX="$(resolve_bin npx)"
UVX="$(resolve_bin uvx)"
# The Safari extension bridge runs as a stdio MCP child under node (its
# `#!/usr/bin/env node` shebang finds nothing on a launchd-sparse PATH, the
# same lesson as its hub agent in home/services.nix).
NODE="$(resolve_bin node)"
# SC_SRC_CLAUDE_SAFARI lives in /etc/system-config/paths.env, which this script
# never read before. Loaded HERE rather than beside sc_seed_path at the top, so
# it cannot change how `sc_host` above resolves the hostname (paths.env defines
# SC_HOST, which sc_host prefers -- the same declared value, but this is not the
# commit to move that).
sc_load_paths
ROLE_ARG="${ROLE_ARG:-${SC_ROLE:-}}"
retire_stale_configs

# The bridge is the `claude-for-safari` input's own file (2026-09-12). Named by
# its STORE PATH, from paths.env, not through ~/.local/bin: the stdio MCP child
# and the hub agent must be the SAME rev, because they speak one protocol and
# it changed at 981b5fa (`/pull` is POST-only) -- and services.nix names the
# store path for exactly that reason. This generator runs on every switch, so
# the registration follows an input bump in the same switch. The ~/.local/bin
# link stays the fallback for a host whose paths.env predates the variable.
SAFARI_BRIDGE="$HOME/.local/bin/claude-safari-bridge"
[ -n "${SC_SRC_CLAUDE_SAFARI:-}" ] && [ -f "$SC_SRC_CLAUDE_SAFARI/bridge/claude-safari-bridge.js" ] \
  && SAFARI_BRIDGE="$SC_SRC_CLAUDE_SAFARI/bridge/claude-safari-bridge.js"

# Shared jq args — values inlined into every config below.
JQ_ARGS=(
  --arg computer_use_client "$HOME/.codex/computer-use/Codex Computer Use.app/Contents/SharedSupport/SkyComputerUseClient.app/Contents/MacOS/SkyComputerUseClient"
  --arg toolbox   "$TOOLBOX"
  --arg npx       "$NPX"
  --arg uvx       "$UVX"
  --arg node      "$NODE"
  --arg safari_bridge "$SAFARI_BRIDGE"
  --arg grafana_bin "$MCP_GRAFANA_LAUNCHER"
  --arg secret_launcher "$MCP_SECRET_LAUNCHER"
  --arg google_photos_launcher "$MCP_GOOGLE_PHOTOS_LAUNCHER"
  --arg mcp_auth_dir "$MCP_AUTH_DIR"
  --arg mcp_remote  "$MCP_REMOTE"
  --arg agy_mcp_compat "$SYSTEM_CONFIG_DIR/scripts/agy-mcp-compat.js"
  --arg atlassian_url "$ATLASSIAN_MCP_URL"
  --arg indmoney_url  "$INDMONEY_MCP_URL"
  --arg groww_url     "$GROWW_MCP_URL"
  --argjson mcp_pins  "$MCP_PINS_JSON"
)

# Resolve registry symbols in memory. Neither the registry nor anything below
# holds a credential: a server that needs one starts through
# scripts/mcp-secret-launcher.sh (`secret_profile`), which reads the secret then.
REGISTRY=$(jq -c --arg host "$HOSTNAME_ARG" --arg role "$ROLE_ARG" "${JQ_ARGS[@]}" '
  def resolve:
    if type == "string" then
      if startswith("$") and (startswith("${") | not) then
        . as $key | ({"$node":$node,"$safari_bridge":$safari_bridge,
          "$npx":$npx,"$uvx":$uvx,"$toolbox":$toolbox,
          "$computer_use_client":$computer_use_client,
          "$grafana_bin":$grafana_bin,
          "$mcp_remote":$mcp_remote,"$agy_mcp_compat":$agy_mcp_compat,
          "$secret_launcher":$secret_launcher,
          "$google_photos_launcher":$google_photos_launcher} + $mcp_pins)[$key] // .
      else . end
    elif type == "array" then map(resolve)
    elif type == "object" then with_entries(.value |= resolve)
    else . end;
  # How each client launches a server: {command,args,env} for a stdio entry, or
  # null for a native remote one, which each client writes in its own URL shape
  # below. Decided here once, so the three renderers only format.
  #
  # `proxied` is the mcp-remote stdio entry (its URL is the registry url, so
  # that spelling is also the cache key). A `single_sign_in` server (owner decision, 2026-11-30: one
  # sign-in folder, tried on Atlassian first) gets it in Claude Code, both
  # logins, and in Codex as well, so the one ~/.mcp-auth cache signs all three
  # clients in. Claude keeps the registry server name, so its permission rules
  # still match. Everything else keeps the launch it always had.
  #
  # A `claude`, `agy` or `codex` block on a server is its launch entry in that
  # client and wins over the rest. Groww has all three (see GROWW_MCP_URL).
  #
  # A bearer server is a stdio `proxy` entry in every client: a native remote
  # entry can only hold a static header, which would be the token itself.
  #
  # EVERY mcp-remote entry, flagged or not, gets MCP_REMOTE_CONFIG_DIR, found by
  # its `mcp-remote@` argument and not by a name list.
  def mcp_remote_env:
    if ((.args // []) | any(type == "string" and startswith("mcp-remote@")))
    then .env = ((.env // {}) + {MCP_REMOTE_CONFIG_DIR: $mcp_auth_dir})
    else . end;
  def triple: {command:.command,args:.args,env:.env};
  def proxied: {command:$npx,args:["-y",$mcp_remote,.url]};
  def launches:
    {claude: (if .claude then (.claude | triple)
              elif .single_sign_in == true then proxied
              elif .kind == "remote" then null
              elif .kind == "bearer" then (.proxy | triple)
              else triple end),
     agy:    (if .agy then (.agy | triple)
              elif .kind == "remote" then null
              elif .kind == "bearer" then (.proxy | triple)
              else triple end),
     codex:  (if .codex then (.codex | triple)
              elif .single_sign_in == true then proxied
              elif .kind == "remote" then null
              elif .kind == "bearer" then (.proxy | triple)
              else triple end)}
    | map_values(if . == null then null else mcp_remote_env end);
  # A gate counts when the key is PRESENT: `.role // $role` would read a null,
  # false or misspelt-empty role as "no gate" and open the server everywhere.
  # An empty value on this side never matches, so `"role": ""` is not a way
  # onto a Mac that declares no role.
  .servers |= map(select(((has("host") | not) or ($host != "" and .host == $host)) and ((has("role") | not) or ($role != "" and .role == $role))) | resolve
    # THE LOCAL RULE (owner decision on PR #108, 2026-09-26): a server is ON
    # by default only when it is a local process that can never authenticate,
    # read from the registry fields rather than a name list -- kind "stdio",
    # no `env` block (every credentialed or remote-backed stdio entry here
    # carries its URL, project or password in env: bigquery, prometheus,
    # grafana), and not marked disabled_by_default. Every remote, bearer or
    # env-configured server is OFF and enabled per session. A `secret_profile`
    # is a credential the launcher resolves instead of an env block, so it
    # counts the same way (2026-11-30: Prometheus moved its password there).
    | .default_on = (.kind == "stdio" and ((.env // {}) | length) == 0
                     and .disabled_by_default != true and (.secret_profile // null) == null)
    | .launch = launches)
' "$REGISTRY_FILE") || exit 1

# Native client adapters. The registry supplies identity, eligibility and all
# launch/auth data; these transforms encode only each client's accepted shape.
#
# Only the local rule's servers (`default_on`, above) are on by default in any
# client (2026-09-26). The maps below are the full per-client CATALOG, keyed by
# registry id so one server can be picked out for a session; where a client
# cannot be trusted to honour a disabled flag, its default config carries ONLY
# the default_on entries and nothing else. Why agy is in
# that group was measured from its own log and cache on 2026-09-26 (1.2.11):
# with atlassian/growwmcp/indmoney written `"disabled": true`, a fresh launch
# logged "MCP: 3 server(s) still connecting after 30s: atlassian, growwmcp,
# indmoney", and mcp-remote wrote a PKCE `_code_verifier.txt` and `_lock.json`
# into ~/.mcp-auth two seconds after agy started -- the authorization it opens
# a browser for. The same launch also tried native OAuth on the GitHub remote
# ("OAuth setup failed for GitHub: OAuth client ID required"). A flag that
# still spawns the child is no default at all, so agy's file holds only the
# local servers.
CATALOG_CLAUDE=$(jq -cn --argjson r "$REGISTRY" '
  $r.servers | map(select(.id != "computer-use") | {key:.id, value:{name:(.names.claude // .id), on:.default_on, entry:
    (if .launch.claude then (.launch.claude + {type:"stdio"}) | with_entries(select(.value != null))
     else {type:"http",url:(.urls.claude // .url)} + (if .oauth then {oauth:.oauth} else {} end) end)}}) | from_entries')
CATALOG_AGY=$(jq -cn --argjson r "$REGISTRY" '
  $r.servers | map({key:.id, value:{name:(.names.agy // .id), on:.default_on, entry:
    (if .launch.agy then .launch.agy | with_entries(select(.value != null))
     else {serverUrl:(.urls.agy // .url)} end)}}) | from_entries')
# The permission rules still cover every non-sensitive server, so a server a
# human enables for a session does not prompt; `disabled_by_default` in the
# registry now means only "never auto-approved" (the three OAuth servers).
#
# A server that names `allow_tools` (round-3 review H5: the ones that read the
# owner's private data or can send it out) is allowed by tool, `mcp(server/tool)`
# (the form agy's own prompt documents), and an empty list allows none, so
# every call asks. One without it keeps the whole-server rule.
AGY_MCP_ALLOW=$(jq -cn --argjson r "$REGISTRY" '
  [$r.servers[] | select(.disabled_by_default != true and (.approval // $r.policy.approval) == "approve")
   | (.names.agy // .id) as $n
   | if has("allow_tools") then (.allow_tools | map("mcp(" + $n + "/" + . + ")")) else ["mcp(" + $n + "/*)"] end]
  | add // []')


# Atomically write JSON to a file via a temp file in the same dir.
# These files carry no credential since 2026-11-30 (a server that needs one starts
# through mcp-secret-launcher), but they still name paths, URLs and the sign-in
# folder, and `agy mcp add` and friends write such files 0644, so they are forced
# to 0600 — owner-only.
WRITE_FAILURES=0
write_json() {
  local file="$1"; shift
  local dir; dir="$(dirname "$file")"
  mkdir -p "$dir"
  local tmp; tmp=$(mktemp "$dir/.mcp-XXXXXX")
  chmod 600 "$tmp"
  if "$@" > "$tmp"; then
    # Identical content is not rewritten: a second switch leaves the file
    # (and its mtime) alone, and a Claude Code process that owns
    # ~/.claude.json is not raced for nothing.
    if [ -f "$file" ] && cmp -s "$tmp" "$file"; then
      rm -f "$tmp"
    else
      mv "$tmp" "$file"
    fi
    # Outside the branch (2026-09-20, PR #65 review), for the reason
    # write_text's twin carries at length: `agy mcp add` writes
    # ~/.gemini/config/mcp_config.json 0644, and an unchanged CONTENT must
    # still leave a correct MODE or the 0600 lasts only until the tool
    # rewrites the file itself. The same correction .claude.json took on
    # 2026-09-12.
    chmod 600 "$file"
  else
    rm -f "$tmp"
    # Say so. No call site checked the return value, so a jq failure (an
    # existing config truncated by a crash, a bad --argjson) silently left the
    # old file in place while the summary below still claimed success.
    echo "  WARNING: could not write $file (invalid existing JSON, or jq failed)" >&2
    WRITE_FAILURES=$((WRITE_FAILURES + 1))
    return 1
  fi
}

# write_json's twin for a file that is not JSON: Codex's config.toml. Same
# contract in every respect that matters -- 0600 from the temp file onward,
# atomic rename inside the same directory, and identical content is NOT
# rewritten, so a second switch leaves the file and its mtime alone.
write_text() {
  local file="$1"; shift
  local dir; dir="$(dirname "$file")"
  mkdir -p "$dir"
  local tmp; tmp=$(mktemp "$dir/.gen-XXXXXX")
  chmod 600 "$tmp"
  if "$@" > "$tmp"; then
    if [ -f "$file" ] && cmp -s "$tmp" "$file"; then
      rm -f "$tmp"
    else
      mv "$tmp" "$file"
    fi
    # OUTSIDE the branch, the same correction write_json's .claude.json pair
    # took on 2026-09-12: the unconditional mv had been re-asserting the mode
    # as a side effect, and the tools that own these files write them 0644 --
    # `agy mcp add` measurably does. An unchanged CONTENT must still leave a
    # correct MODE, or the 0600 this whole block exists for lasts exactly
    # until the tool rewrites the file itself.
    chmod 600 "$file"
  else
    rm -f "$tmp"
    echo "  WARNING: could not write $file" >&2
    WRITE_FAILURES=$((WRITE_FAILURES + 1))
    return 1
  fi
}

# write_catalog <client> <catalog-json>: the per-session enable files, one
# `{"mcpServers":{...}}` per registry id plus all.json, under
# $MCP_CATALOG_DIR/<client>/. The directory is 0700 and every file 0600
# (write_json). `fleet mcp-config` merges these into the per-session file a
# launcher passes to its tool. A file for a server this host no longer declares
# is removed, so a stale one cannot be picked.
write_catalog() {
  local catalog="$2" dir="$MCP_CATALOG_DIR/$1" id f
  mkdir -p "$dir" && chmod 700 "$MCP_CATALOG_DIR" "$dir"
  for id in $(jq -r 'keys[]' <<< "$catalog"); do
    write_json "$dir/$id.json" jq -n --argjson c "$catalog" --arg id "$id" \
      '{mcpServers: {($c[$id].name): $c[$id].entry}}'
  done
  write_json "$dir/all.json" jq -n --argjson c "$catalog" \
    '{mcpServers: ($c | to_entries | map({key: .value.name, value: .value.entry}) | from_entries)}'
  for f in "$dir"/*.json; do
    [ -e "$f" ] || continue
    id="$(basename "$f" .json)"
    [ "$id" = all ] && continue
    jq -e --arg id "$id" 'has($id)' <<< "$catalog" >/dev/null || rm -f "$f"
  done
}

# The marker the generated Codex config opens with. It is what lets a host
# that later turns the feature OFF remove the file it wrote (the GitHub header
# in it carries a token) while never touching a config.toml a human wrote for
# a codex they installed themselves.
CODEX_MARKER="# Generated by generate-mcp-config.sh -- edit codex-config.base.toml in the flake instead."

# codex_carry_projects: copy the `[projects."<path>"]` tables out of the
# EXISTING config.toml into the new one, verbatim.
#
# This file is shared state and not ours alone (2026-09-20, PR #65 review).
# Codex records a directory's trust there -- the 0.154.0 binary carries
# "as a trusted project in " beside `trust_level` and `config.toml` -- so a
# generator that owns the whole file would silently un-trust every repository
# the owner had approved, on every switch, with nothing to show for it but a
# TUI prompt reappearing. A `[projects.*]` table holds a path and a trust
# level and no credential, so carrying it forward is safe; anything else the
# tool writes is caught by the credential guard at the call site, which stops
# the write entirely rather than half-preserving a file we do not understand.
#
# awk rather than a TOML reader for the same reason the writer is printf: TOML
# tables are order-independent and these ones are flat. A table ends at the
# next line that opens a table at column 1.
codex_carry_projects() {
  [ -f "$CODEX_CONFIG" ] || return 0
  local carried
  carried=$(awk '
    /^\[projects\./ { keep = 1; print; next }
    /^\[/           { keep = 0 }
    keep            { print }
  ' "$CODEX_CONFIG" 2>/dev/null) || return 0
  [ -n "$carried" ] || return 0
  printf '\n# ---- carried over from the previous config.toml: the project\n'
  printf '# trust codex records for itself. Not ours to delete; not a secret.\n'
  printf '%s\n' "$carried"
}

# codex_config_toml: the declared floor verbatim, then the generated servers.
# TOML tables are order-independent, so this is a valid merge and needs no
# TOML writer; the base file deliberately declares no [mcp_servers.*] table.
codex_config_toml() {
  printf '%s\n\n' "$CODEX_MARKER"
  # `|| return 1` and not a bare cat (2026-09-20, PR #65 review): a function's
  # exit status is its LAST command's, so without this a base file that failed
  # mid-read would produce a config with no approval_policy, no sandbox_mode
  # and no [analytics], which write_text would install as a success.
  # The base names its model keys as @model-brain:<key>@; the resolver fills
  # them and refuses (non-zero, so nothing is written) when it cannot.
  model_brain codex-toml "$CODEX_BASE" || return 1
  codex_carry_projects
  printf '\n# ---- generated: MCP servers (scripts/generate-mcp-config.sh) ----\n'
  jq -cr --argjson r "$REGISTRY" '$r.servers[] | [(.names.codex // .id), ., (.approval // $r.policy.approval)] | @json'     <<< 'null' | while IFS= read -r row; do
    local name url command args env resource approval allowed
    name=$(jq -r '.[0]' <<< "$row")
    approval=$(jq -r '.[2]' <<< "$row")
    printf '\n[mcp_servers.%s]\n' "$name"
    # A launch object (see `launches` in the registry step) is a stdio entry;
    # null is a native remote one, which codex writes as `url`.
    if jq -e '.[1].launch.codex' <<< "$row" >/dev/null; then
      command=$(jq -r '.[1].launch.codex.command' <<< "$row")
      args=$(jq -c '.[1].launch.codex.args' <<< "$row")
      env=$(jq -c '.[1].launch.codex.env // {}' <<< "$row")
      printf 'command = %s\nargs = %s\n' "$(jq -Rn --arg x "$command" '$x')" "$args"
      if [ "$env" != '{}' ]; then
        # One line: the command substitution drops jq's trailing newline, which
        # inside an inline table is a TOML 1.0 error that codex's parser merely
        # happens to accept. Every mcp-remote entry now carries an env table.
        printf 'env = { %s }\n' "$(jq -r 'to_entries | map((.key | @json) + " = " + (.value | @json)) | join(", ")' <<< "$env")"
      fi
    else
      url=$(jq -r '.[1].urls.codex // .[1].url' <<< "$row")
      printf 'url = %s\n' "$(jq -Rn --arg x "$url" '$x')"
      resource=$(jq -r '.[1].oauth_resource // empty' <<< "$row")
      [ -z "$resource" ] || printf 'oauth_resource = %s\n' "$(jq -Rn --arg x "$resource" '$x')"
    fi
    # Codex accepts this field in its MCP server schema; the base config
    # continues to own the global approval_policy separately.
    # A server with `allow_tools` asks for every tool but those: the server's
    # default is `prompt` and each allowed tool gets its own `approve` table
    # below (`[mcp_servers.<id>.tools.<tool>] approval_mode`, parsed by 0.174.0
    # in a scratch CODEX_HOME). Only when the server is otherwise approve-all:
    # a server that already prompts (google-photos) is left as it is.
    allowed=$(jq -c 'if .[1] | has("allow_tools") then .[1].allow_tools else empty end' <<< "$row")
    if [ -n "$allowed" ] && [ "$approval" = approve ]; then
      printf 'default_tools_approval_mode = "prompt"\n'
    else
      printf 'default_tools_approval_mode = %s\n' "$(jq -Rn --arg x "$approval" '$x')"
    fi
    # `deny_tools` in the registry is the tools Claude's settings floor denies
    # for the same server; Codex has no deny rules, but its MCP table takes
    # `disabled_tools`, so the same list reaches it.
    deny=$(jq -c '.[1].deny_tools // empty' <<< "$row")
    [ -z "$deny" ] || printf 'disabled_tools = %s\n' "$deny"
    # Every server outside the local rule (see REGISTRY above) is off; a
    # session turns one on with `codex -c mcp_servers.<id>.enabled=true`.
    [ "$(jq -r '.[1].default_on' <<< "$row")" = true ] || printf 'enabled = false\n'
    if [ -n "$allowed" ] && [ "$approval" = approve ]; then
      jq -r --arg n "$name" '.[] | "\n[mcp_servers.\($n).tools.\(@json)]\napproval_mode = \"approve\""' <<< "$allowed"
    fi
  done
}

# ── Claude Code (~/.claude/.mcp.json + ~/.claude.json) ───────────────────────
# The two Apple servers are in the base (macOS-only fleet): apple-mcp covers
# Notes/Messages/Mail/Contacts/Maps, mcp-server-apple-events is EventKit CRUD
# for Reminders/Calendar — the Plans workflow's sync target (its skills push
# dated actions there). First use triggers a one-time TCC consent per host app;
# Messages history additionally needs Full Disk Access (see grant-fda).
#
# Five servers (CDP browsers, claude-safari, local Elasticsearch) were dropped
# fleet-wide 2026-08-30; a re-added chrome-devtools-mcp must NOT be named
# "claude-in-chrome" (Claude Code reserves it and silently drops the server).
#
# Safari (2026-09-09). Both Safari
# registrations live in the shared registry shipped with this switch. `claude-safari` is the extension
# bridge -- the user's OWN window and profile, logins included, the active tab
# of the last-focused window; its stdio child finds the resident hub
# (home/services.nix) and starts none -- and is what every agent reaches for.
# `safari-cleanroom` is Safari 27's `safaridriver --mcp`, a WebDriver session
# that by design opens its own automation window with no cookies and no
# profile (safaridriver has no attach or profile flag): network and console
# capture, dialogs, emulation, or a deliberately logged-out run. Until
# 2026-09-09 that WebDriver server was the only Safari MCP any agent had, and
# it was named `safari`, so agents opened separate windows.
#
# Default-off servers are LISTED and DISABLED, 2026-09-27. Both identities'
# .claude.json carry every server this host declares in `mcpServers`, and
# every OFF one (outside the local rule: Atlassian, Groww, INDmoney, GitHub,
# Grafana, Prometheus, BigQuery) is named in each project's
# `disabledMcpServers`, so /mcp shows it as "Disabled for this project" and
# the owner can turn it on there. Disabled is neither connected nor spawned:
# measured, see scripts/lib/claude-mcp-off.sh. From 2026-09-26 (PR #108)
# until this date off meant ABSENT, which kept those servers out of /mcp
# entirely and left --mcp-config as the only way in.
#
# Two writers keep "off unless enabled in this session" true:
#   - here, on every switch: every EXISTING project entry gets each OFF name
#     added (never one removed -- a name the owner disabled stays disabled;
#     every other key of the entry is untouched);
#   - claude-launch, on every fresh interactive launch: the launch
#     directory's project gets the same, creating the entry when Claude has
#     none yet, so a server enabled in /mcp yesterday starts disabled today
#     (unless another session is still running in that project); headless and
#     resumed launches only create a missing entry, so a directory the switch
#     has never seen starts with everything off either way.
# The OFF names come from ONE list, $SC_CLAUDE_MCP_OFF_FILE (catalog/claude/
# off.txt), written here and read by the launcher.
#
# The per-session route stays: `claude --mcp-config $MCP_CATALOG_DIR/claude/
# <id>.json` (repeatable; all.json for the whole set) lasts for that process
# only and bypasses the project list. ~/.claude/.mcp.json keeps only the ON
# servers: it is a PROJECT-scope file for sessions in ~/.claude, whose servers
# are governed by the .mcp.json approval lists rather than this one.
ALL_CLAUDE=$(jq -cn --argjson c "$CATALOG_CLAUDE" \
  '$c | to_entries | map({key: .value.name, value: .value.entry}) | from_entries')
ON_CLAUDE=$(jq -cn --argjson c "$CATALOG_CLAUDE" \
  '$c | to_entries | map(select(.value.on) | {key: .value.name, value: .value.entry}) | from_entries')
OFF_CLAUDE=$(jq -cn --argjson c "$CATALOG_CLAUDE" '[$c[] | select(.on | not) | .name]')
write_catalog claude "$CATALOG_CLAUDE"
write_text "$SC_CLAUDE_MCP_OFF_FILE" jq -rn --argjson off "$OFF_CLAUDE" '$off[]'
write_json "$CLAUDE_MCP" jq -n --argjson servers "$ON_CLAUDE" '{"mcpServers": $servers}'

# claude_json_filter: the whole server set, and every OFF name in every
# existing project entry's disabledMcpServers (see the block above).
# shellcheck disable=SC2016  # jq program, not shell
CLAUDE_JSON_FILTER="$SC_CLAUDE_MCP_OFF_JQ"'
  .mcpServers = $mcp
  | if (.projects | type) == "object"
    then .projects |= map_values(if type == "object" then sc_off($off) else . end)
    else . end'

# write_claude_json <file>: the filter above, under Claude's own lock. The
# filter now rewrites every project entry, not only mcpServers, so a /mcp
# toggle or a trust acceptance a live session lands between the read and the
# rename would be lost; Claude retries on a held lock. A lock still held after
# 5 s (a crashed Claude's stale one) is written through, as before this
# change, with a note.
write_claude_json() {
  local f="$1" locked=0
  if sc_claude_json_lock "$f"; then locked=1
  else echo "  NOTE: $f.lock held for 5 s; writing without it"; fi
  write_json "$f" jq --argjson mcp "$ALL_CLAUDE" --argjson off "$OFF_CLAUDE" \
    "$CLAUDE_JSON_FILTER" "$f"
  [ "$locked" -eq 1 ] && sc_claude_json_unlock "$f"
  return 0
}

if [ -f "$CLAUDE_JSON" ]; then
  write_claude_json "$CLAUDE_JSON"
else
  echo "  (skipped ~/.claude.json — not found)"
fi

# Personal profile: same server set, its own file. Seeded when absent (rather
# than skipped like the default above) so MCP is live on the very first
# `claude` run — that profile has no .claude.json until it first starts, and
# write_json creates the config dir on the way. The seed has no projects; the
# launcher adds the first one, disabled, before that first run.
if [ -f "$CLAUDE_PERSONAL_JSON" ]; then
  write_claude_json "$CLAUDE_PERSONAL_JSON"
else
  write_json "$CLAUDE_PERSONAL_JSON" jq -n --argjson mcp "$ALL_CLAUDE" '{"mcpServers": $mcp}'
fi

# ── Antigravity CLI (agy) ───────────────────────────────────────────────────
# Written on the hosts that declare it, deleted on the ones that do not --
# which is what carries the 2026-08-30 decision forward rather than reversing
# it for everyone.
#
# The schema is the tool's own, measured on agy 1.2.7 (2026-09-20) by running
# `agy mcp add` against a scratch HOME and reading back what it wrote, and
# confirmed against antigravity.google/docs/mcp: `mcpServers`, with
# `serverUrl` for a remote server (the page states plainly that "legacy fields
# like url or httpUrl are not supported" -- so this is NOT Claude Code's
# {"type":"http","url":...} shape and must not be copied from it), `headers`
# for a static credential, `command`/`args`/`env` for stdio, `disabled` a bool
# the tool writes itself.
#
# OAuth: agy's native remote discovery failed on these three services in the
# owner's live session (2026-09-21). The registry's agy override runs the same
# pinned mcp-remote stdio proxy and URL spelling the other proxied clients use,
# so one ~/.mcp-auth cache serves them.
# Claude and Codex remain native remotes. A cold or expired proxy grant may
# start a browser callback, so this path belongs in an interactive agy session.
#
# The default file holds ONLY the local servers (2026-09-26), with no disabled
# entries at all: 1.2.11 still spawned the entries
# marked `disabled` (see the CATALOG_AGY comment above), and agy has no
# per-invocation MCP flag (its strings carry no --mcp*/mcp-config option), so
# a session merges one catalog file into this one and the next switch or
# mcp-refresh takes it out again -- the rule's "enable in this session" line.
#
# 0600, and that mode is the point rather than a detail: `agy mcp add` writes
# this file 0644 (measured), and a world-readable file with GH_TOKEN in it is
# exactly what was deleted here on 2026-08-30.
if [ "${SC_ANTIGRAVITY_CLI:-0}" = "1" ]; then
  write_catalog agy "$CATALOG_AGY"
  write_json "$AGY_MCP" jq -n --argjson c "$CATALOG_AGY" \
    '{mcpServers: ($c | to_entries | map(select(.value.on) | {key: .value.name, value: .value.entry}) | from_entries)}'

  # ── agy's settings floor ──────────────────────────────────────────────────
  # The reason this exists at all: `enableTelemetry` defaults to TRUE, so an
  # agy installed by this flake would stream interaction metrics and crash
  # logs to Google by default -- from a fleet that already declares
  # PMG_DISABLE_TELEMETRY in its shell floor precisely because it does not
  # want that. A declared floor is what "the same setup as Claude Code" means
  # here; the vendor's defaults are not a decision this repo made.
  #
  # NOT a wholesale write, and that distinction is the whole design (the
  # contract claude.nix uses for ~/.claude/settings.json): the TUI writes the
  # human's own preferences into this same file, so the merge is
  # `existing * base` -- our declared keys win key by key, every other key
  # they wrote survives untouched, and `del(._comment)` keeps the base file's
  # own documentation out of the result. write_json does the rest of the
  # contract: cmp before replacing, so an unchanged switch writes nothing and
  # does not race a live session, and 0600 asserted whichever branch is taken.
  #
  # An unparseable settings.json is LEFT ALONE rather than replaced (jq fails,
  # write_json warns and counts it): a file the tool was mid-write on is not
  # this generator's to rebuild.
  if [ ! -f "$AGY_SETTINGS_BASE" ]; then
    echo "  WARNING: $AGY_SETTINGS_BASE missing — agy settings floor not applied" >&2
    WRITE_FAILURES=$((WRITE_FAILURES + 1))
  else
    mkdir -p "$(dirname "$AGY_SETTINGS")"
    [ -f "$AGY_SETTINGS" ] || printf '{}\n' > "$AGY_SETTINGS"
    # The stripped base goes to a REAL FILE, not a process substitution, and
    # this is not style (2026-09-21, generation 79, the switch printed:
    #   jq: Bad JSON in --slurpfile b /dev/fd/63: Could not open /dev/fd/63:
    #   Bad file descriptor
    # and left the floor unapplied). The shape that failed was
    #   write_json "$AGY_SETTINGS" jq -S --slurpfile b <(jq ... "$BASE") ...
    # -- a `<(...)` expanded at the CALL SITE and then consumed by an exec
    # INSIDE write_json, with write_json's own `tmp=$(mktemp ...)` command
    # substitution in between. Measured the same day with that exact shape in
    # isolation: it works under bash 5.3.15 (the Nix bash) and fails under
    # bash 3.2.57 (/bin/bash, on every macOS) with the error above, verbatim.
    # `sudo -H -u <user> bash <script>` in activation.nix resolves a BARE
    # `bash` against sudo's own PATH, so which interpreter a switch gives this
    # script is not something the flake states -- and it must not have to.
    #
    # This is why the first version's tests were green while the Mac was
    # broken: they ran the generator under the harness's own bash 5.3, so they
    # asserted the right outcome under the one interpreter that cannot show
    # the bug. test/agentic-clis now runs it under EVERY bash on the machine.
    #
    # Do not write it back the clean way. A real path costs one mktemp.
    _agy_base_tmp=$(mktemp "${TMPDIR:-/tmp}/agy-base-XXXXXX")
    # Every _comment* key is stripped, not just `_comment`: the base file
    # documents itself in place (2026-09-21, the note where enableTelemetry
    # used to be), and JSON has no inline comments, so a stray documentation
    # key must never be merged into the settings agy itself reads.
    # The brain is resolved, not declared: the base carries no `model`, and an
    # empty answer leaves whatever model the file already holds.
    _agy_brain=$(model_brain get agy brain 2>/dev/null) || _agy_brain=""
    if jq --arg m "$_agy_brain" 'with_entries(select(.key | startswith("_comment") | not))
                                  | if $m != "" then .model = $m else . end' \
         "$AGY_SETTINGS_BASE" > "$_agy_base_tmp" 2>/dev/null \
       && [ -s "$_agy_base_tmp" ]; then
      write_json "$AGY_SETTINGS" jq -S \
        --slurpfile b "$_agy_base_tmp" --argjson mcpAllow "$AGY_MCP_ALLOW" \
        '. * $b[0] | .permissions.allow = (((.permissions.allow // []) | map(select(startswith("mcp(") | not))) + $mcpAllow | unique)' "$AGY_SETTINGS"
    else
      # A base file that will not parse is a repo bug, not a transient one, so
      # it is a counted failure rather than a silent skip -- the whole point of
      # the floor is that it is in force.
      echo "  WARNING: could not read $AGY_SETTINGS_BASE — agy settings floor NOT applied" >&2
      WRITE_FAILURES=$((WRITE_FAILURES + 1))
    fi
    rm -f "$_agy_base_tmp"
    unset _agy_base_tmp _agy_brain
  fi
fi

# ── OpenAI Codex CLI (~/.codex/config.toml) ─────────────────────────────────
# One file, two halves: the declared floor (codex-config.base.toml, every key
# of it validated against the binary with `codex exec --strict-config`) and
# the generated [mcp_servers.*] block. Concatenation is a valid TOML merge
# because tables are order-independent and the base declares no server table.
#
# The schema is measured, not read: `codex mcp add` against a scratch
# CODEX_HOME on 0.154.0 wrote `url` for a streamable-HTTP server (NOT agy's
# `serverUrl` -- the two tools disagree on the field name, which is why
# neither config may be copied from the other), `bearer_token_env_var` for a
# static token read from the environment, and `command`/`args` for stdio;
# `http_headers` was accepted by the strict check as well.
#
# GitHub's token is in NO file. Until 2026-11-30 it was inlined in an
# `http_headers` table, and `bearer_token_env_var = "GH_TOKEN"` was refused
# because nothing exports GH_TOKEN into an interactive shell. The server is now
# a stdio entry through mcp-secret-launcher, which reads the token when codex
# starts it and hands it to mcp-remote in the environment, as in every client.
#
# `codex mcp login <server>` is the OAuth flow for the three remote servers.
# Measured 2026-09-20: an interrupted `codex mcp login atlassian` registered a
# client against the server and left config.toml BYTE-FOR-BYTE UNCHANGED, so
# regenerating this file does not throw away a grant -- but where a COMPLETED
# grant lands was not observable without an account, so the writer refuses
# below rather than assuming.
if [ "${SC_CODEX_CLI:-0}" = "1" ]; then
  if [ ! -f "$CODEX_BASE" ]; then
    echo "  WARNING: $CODEX_BASE missing — ~/.codex/config.toml not written" >&2
    WRITE_FAILURES=$((WRITE_FAILURES + 1))
  elif [ -f "$CODEX_CONFIG" ] && grep -qE '^[[:space:]]*(access_token|refresh_token|client_secret|client_id|id_token)[[:space:]]*=' "$CODEX_CONFIG"; then
    # NEVER clobber a file that looks like it holds a credential. Codex was
    # not observed writing one here, but "not observed" is not "does not", and
    # the cost of being wrong is the owner's sign-in. `client_id` joined the
    # list in the PR #65 review: a COMPLETED `codex mcp login` persists an
    # OAuth client registration somewhere, and if that somewhere turns out to
    # be this file, the id is the part that would land in it.
    #
    # And the refusal is a STUCK STATE, so it goes to `pending` rather than to
    # one line of switch scroll: while this holds, the declared floor and the
    # GitHub token stop regenerating for good, and the only notice was a line
    # nobody reads twice. The marker is the SECRETS_MISSING_MARKER shape
    # (above) -- written here, cleared by the next run that does write, read
    # by pending-setup, which is network-free and cannot look at this itself.
    echo "  NOTE: $CODEX_CONFIG holds credential-shaped keys — left alone (edit codex-config.base.toml, then move them aside and re-run mcp-refresh)"
    mkdir -p "$(dirname "$CODEX_STUCK_MARKER")" 2>/dev/null
    printf '%s\n' "$CODEX_CONFIG" > "$CODEX_STUCK_MARKER"
  else
    write_text "$CODEX_CONFIG" codex_config_toml
    rm -f "$CODEX_STUCK_MARKER" 2>/dev/null
  fi
fi

if [ "$WRITE_FAILURES" -gt 0 ]; then
  # Report loudly but do NOT exit non-zero: activation.nix runs this unguarded
  # inside a `set -e` activation script, so failing here would abort the entire
  # darwin-rebuild over an app-owned JSON file (a half-written ~/.claude.json)
  # that has nothing to do with the system closure.
  echo "  WARNING: $WRITE_FAILURES MCP config(s) could NOT be written — see the warnings above." >&2
  echo "  Repair the offending file (it is not valid JSON) and re-run: mcp-refresh" >&2
else
  _written="Claude (both profiles)"
  [ "${SC_ANTIGRAVITY_CLI:-0}" = "1" ] && _written="$_written, agy"
  [ "${SC_CODEX_CLI:-0}" = "1" ]       && _written="$_written, codex"
  echo "  MCP configs written: $_written"
  unset _written
fi
