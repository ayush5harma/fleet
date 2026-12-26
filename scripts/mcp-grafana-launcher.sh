#!/usr/bin/env bash
# Launcher for mcp-grafana.
#
# Why a launcher: MCP hosts spawn servers from generated JSON configs. Baking
# the Grafana token into those configs means every rotation needs a config
# regen (mcp-refresh) AND the secret sits in five files. This launcher resolves
# the token AT LAUNCH TIME instead, so the generated configs carry no secret
# and a rotation is just `secrets-edit` (next MCP reconnect picks it up).
#
# What the registry entry that starts this script puts in its env:
#   GRAFANA_URL         which Grafana. Required: there is no default.
#   VAULT_ADDR          which Vault, when the token may come from one.
#   GRAFANA_TOKEN_HINT  one line of advice printed when Grafana rejects the
#                       stored token (who rotates it, where the current one is).
#
# Token resolution order:
#   1. Vault — only when GRAFANA_VAULT_PATH is set (in secrets.env.age or the
#      environment), VAULT_ADDR is set and `vault` auth works; rotation then
#      becomes fully automatic. An unreachable path warns on stderr at every
#      MCP launch, so set the path only once `vault login` works. Optional:
#      GRAFANA_VAULT_FIELD (default "token").
#   2. GRAFANA_SERVICE_ACCOUNT_TOKEN from secrets.env.age — the static
#      fallback. GRAFANA_TOKEN_EXPIRY (YYYY-MM-DD, optional) warns on stderr
#      when the stored token is past its expiry.
#
# Secrets are decrypted in-memory by lib/secrets.sh — never eval'd, never on disk.

set -uo pipefail

# scripts/lib comes from the REAL path of this script. ~/.local/bin/<name> is a
# link into the current generation's tree, with lib/ beside its target. The folder
# the link sits in, and a checkout under $HOME, are trees an edit or a sync can
# change, and whatever is sourced here runs in the process that decrypts the
# token, so neither is searched: with no lib beside the real path the launch
# stops.
_REAL="$(/usr/bin/readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
_LIBDIR="$(cd "$(dirname "$_REAL")" && pwd)/lib"
if [ ! -f "$_LIBDIR/paths.sh" ] || [ ! -f "$_LIBDIR/proc.sh" ] || [ ! -f "$_LIBDIR/secrets.sh" ]; then
  echo "mcp-grafana-launcher: cannot locate scripts/lib beside $_REAL; run nix-switch." >&2
  exit 1
fi
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"

# MCP hosts launched from the Dock (IntelliJ) have a sparse PATH; seed the
# standard locations so age/vault/mcp-grafana resolve.
sc_seed_path

# mcp-grafana comes from Nix (packages.nix); PATH above already puts the Nix
# profiles ahead of ~/.local/bin, so `command -v` prefers it over any leftover
# hand install. No explicit ~/.local/bin fallback: it would only ever fire when
# the Nix package is gone, and silently exec'ing an unversioned hand install
# (which may predate the v0.15.2 VictoriaLogs support) hides exactly the "run
# nix-switch" diagnosis printed below.
MCP_GRAFANA="$(command -v mcp-grafana 2>/dev/null || true)"
if [ -z "$MCP_GRAFANA" ]; then
  echo "mcp-grafana-launcher: mcp-grafana binary not found on PATH." >&2
  echo "  It ships from Nix (hosts/common/packages.nix) — run nix-switch." >&2
  exit 1
fi

# Which Grafana is the registry entry's to say, in its env: this script names
# no deployment and has no default, so a launch that was told nothing stops
# here, before a token is decrypted or anything is contacted.
if [ -z "${GRAFANA_URL:-}" ]; then
  echo "mcp-grafana-launcher: GRAFANA_URL is not set." >&2
  echo "  The registry entry that starts this launcher names the address in its env;" >&2
  echo "  add it there and run mcp-refresh." >&2
  exit 1
fi
# A value that is no address (a placeholder nobody resolved, a bare host name)
# would fail the preflight as "could not reach", which only warns, and the
# server would start aimed at nothing.
case "$GRAFANA_URL" in
  http://?*|https://?*) ;;
  *)
    echo "mcp-grafana-launcher: GRAFANA_URL is not an http(s) address: $GRAFANA_URL" >&2
    echo "  Correct it in the registry entry's env and run mcp-refresh." >&2
    exit 1 ;;
esac
export GRAFANA_URL

# ── Secrets helper ───────────────────────────────────────────────────────────
# From the same real-path lib as above (see the top of this file). An agy
# profile starts its MCP servers with HOME set to the profile's folder, which
# holds neither the clone nor the iCloud key, so secrets.sh's HOME-based
# defaults would point into it and the token would never be found. The declared
# paths (SC_AGE_KEY, SC_SYSTEM_REPO) do not depend on HOME, and agy-profile
# exports the real home for the rest.
sc_load_paths
_REAL_HOME="${AGY_PROFILE_REAL_HOME:-$HOME}"
: "${ICLOUD_ROOT:=$_REAL_HOME/Library/Mobile Documents/com~apple~CloudDocs}"
: "${SECRETS_ENC:=${SC_SYSTEM_REPO:+$SC_SYSTEM_REPO/secrets.env.age}}"
# shellcheck disable=SC1091
. "$_LIBDIR/secrets.sh"
# No guessed checkout (2026-12-13): the environment, then paths.env (loaded
# above), then the checkout this lib sits in, which secrets.sh derives; with
# none of them the launch stops here, not on a missing file in the real home.
case "$SECRETS_ENC" in "("*) echo "mcp-grafana-launcher: cannot find the checkout that holds secrets.env.age (set SC_SYSTEM_REPO or run nix-switch so paths.env names it)" >&2; exit 1 ;; esac
unset _LIBDIR _REAL _REAL_HOME

if ! declare -F secrets_load >/dev/null 2>&1; then
  # Without this the failure is misreported below as "no Grafana token
  # available", sending you to secrets-edit for a secret that is already there.
  echo "mcp-grafana-launcher: cannot locate scripts/lib/secrets.sh — is the config repo synced?" >&2
  exit 1
fi

# Initialize expected vars so `set -u` doesn't bite when secrets are absent.
GRAFANA_SERVICE_ACCOUNT_TOKEN="${GRAFANA_SERVICE_ACCOUNT_TOKEN:-}"
GRAFANA_VAULT_PATH="${GRAFANA_VAULT_PATH:-}"
GRAFANA_VAULT_FIELD="${GRAFANA_VAULT_FIELD:-token}"
GRAFANA_TOKEN_EXPIRY="${GRAFANA_TOKEN_EXPIRY:-}"

# Load ONLY the Grafana keys into this shell. secrets_load exports EVERY key in
# secrets.env.age (GH_TOKEN, ES_*, PROM_*, the AWS keys, KUBECONFIG_B64) and
# this script ends in `exec mcp-grafana`, so loading it here would hand a
# third-party binary the entire secret set — readable via `ps -E` and inherited
# by anything it spawns. Confine the load to a subshell and carry back only the
# four values this launcher actually uses.
#
# The four values are sliced back out with parameter expansion, NOT `read
# <<<`: bash backs a here-string with a real file in $TMPDIR (verified — the
# fd is a regular file, not a pipe), which would put the decrypted token on
# disk and break the same "never on disk" invariant that made lib/secrets.sh
# refuse process substitution. The trailing "." sentinel keeps command
# substitution's trailing-newline stripping from eating an empty last field.
_grafana_secrets="$(
  SECRETS_AGE_KEY_FETCH_TIMEOUT=15 secrets_load || true
  printf '%s\n%s\n%s\n%s\n.\n' \
    "${GRAFANA_SERVICE_ACCOUNT_TOKEN:-}" \
    "${GRAFANA_VAULT_PATH:-}" \
    "${GRAFANA_VAULT_FIELD:-token}" \
    "${GRAFANA_TOKEN_EXPIRY:-}"
)"
_rest="$_grafana_secrets"
_s_token="${_rest%%$'\n'*}";       _rest="${_rest#*$'\n'}"
_s_vault_path="${_rest%%$'\n'*}";  _rest="${_rest#*$'\n'}"
_s_vault_field="${_rest%%$'\n'*}"; _rest="${_rest#*$'\n'}"
_s_expiry="${_rest%%$'\n'*}"
[ -n "$_s_token" ]       && GRAFANA_SERVICE_ACCOUNT_TOKEN="$_s_token"
[ -n "$_s_vault_path" ]  && GRAFANA_VAULT_PATH="$_s_vault_path"
[ -n "$_s_vault_field" ] && GRAFANA_VAULT_FIELD="$_s_vault_field"
[ -n "$_s_expiry" ]      && GRAFANA_TOKEN_EXPIRY="$_s_expiry"
unset _grafana_secrets _rest _s_token _s_vault_path _s_vault_field _s_expiry

# ── 1. Vault (automatic rotation), at the address the entry names ────────────
# No default address: the `vault` CLI's own is a server on this Mac, and a
# deployment's Vault is the registry entry's to name, like its Grafana.
if [ -n "$GRAFANA_VAULT_PATH" ] && command -v vault >/dev/null 2>&1; then
  if [ -z "${VAULT_ADDR:-}" ]; then
    echo "mcp-grafana-launcher: GRAFANA_VAULT_PATH is set but VAULT_ADDR is not (the registry entry's env names it) — using the secrets.env.age token" >&2
  else
    export VAULT_ADDR
    vault_token="$(vault kv get -field="$GRAFANA_VAULT_FIELD" "$GRAFANA_VAULT_PATH" 2>/dev/null || true)"
    if [ -n "$vault_token" ]; then
      GRAFANA_SERVICE_ACCOUNT_TOKEN="$vault_token"
    else
      echo "mcp-grafana-launcher: vault read failed for $GRAFANA_VAULT_PATH — falling back to secrets.env.age token" >&2
    fi
  fi
fi

# ── 2. Static token from secrets.env.age ─────────────────────────────────────
if [ -z "$GRAFANA_SERVICE_ACCOUNT_TOKEN" ]; then
  echo "mcp-grafana-launcher: no Grafana token available." >&2
  echo "  Add GRAFANA_SERVICE_ACCOUNT_TOKEN via secrets-edit, or set GRAFANA_VAULT_PATH." >&2
  exit 1
fi

# Expiry nudge (fallback token only — vault tokens are presumed fresh).
if [ -n "$GRAFANA_TOKEN_EXPIRY" ] && [ -z "${vault_token:-}" ]; then
  today="$(date +%Y-%m-%d)"
  if [ "$today" \> "$GRAFANA_TOKEN_EXPIRY" ]; then
    echo "mcp-grafana-launcher: WARNING — stored token expired $GRAFANA_TOKEN_EXPIRY; rotate via secrets-edit or set GRAFANA_VAULT_PATH" >&2
  fi
fi

# ── Preflight: prove the token is ACCEPTED, not merely present ───────────────
# The trap this exists for: a stdio MCP server that launches shows as
# "Connected" in every client even when the token is expired — no call has
# reached Grafana yet — and the breakage then surfaces as an unexplained 401 on
# each query instead of a config error. GRAFANA_TOKEN_EXPIRY only helps when
# someone remembered to record the date; this asks Grafana.
#
# Only an outright REJECTION (401) is fatal. Everything else starts the server:
#   - a network failure (no VPN, Grafana down) must not make the server
#     unusable where it previously would have run;
#   - 403 means authenticated-but-forbidden on THIS endpoint, not a bad token.
#     A read-only service account is commonly denied some endpoints, and an
#     auth proxy in front of Grafana could add more, so treating 403 as
#     "expired" would kill a perfectly working server with a wrong diagnosis.
# Note curl must not write to stdout — that stream is the MCP protocol.
#
# Cost control. This runs on EVERY server spawn, in every client (measured
# 1.1-2.2 s over a VPN, dominated by the TLS handshake), and the token it
# checks is rotated rarely — so the verdict is cached per token for 12 h, and
# the connect phase is bounded separately from the total: a Grafana reachable
# only over a VPN has a private address, so with the VPN down the SYN is
# blackholed rather than refused and a bare --max-time would burn its whole
# budget every launch.
preflight_stamp=""
if command -v curl >/dev/null 2>&1; then
  _tok_hash="$(printf '%s' "$GRAFANA_SERVICE_ACCOUNT_TOKEN" \
    | /usr/bin/shasum -a 256 2>/dev/null | cut -c1-16)"
  [ -n "$_tok_hash" ] && preflight_stamp="$HOME/.cache/system-config/grafana-preflight.$_tok_hash"
fi
# Fresh cached PASS for this exact token? Skip the round trip entirely.
preflight_cached=0
if [ -n "$preflight_stamp" ] && [ -f "$preflight_stamp" ]; then
  _stamp_age=$(stamp_age "$preflight_stamp")
  [ "$_stamp_age" -lt 43200 ] && preflight_cached=1
fi

if [ "$preflight_cached" -eq 0 ] && command -v curl >/dev/null 2>&1; then
  # The header goes in on stdin: an argument is in `ps` for every account here.
  preflight_code="$(printf 'Authorization: Bearer %s\n' "$GRAFANA_SERVICE_ACCOUNT_TOKEN" \
    | curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 6 \
        -H @- "${GRAFANA_URL%/}/api/user" 2>/dev/null)"
  preflight_exit=$?
  if [ "$preflight_exit" -ne 0 ]; then
    echo "mcp-grafana-launcher: WARNING — could not reach ${GRAFANA_URL} to verify the token (VPN down?); starting anyway." >&2
  elif [ "$preflight_code" = "401" ]; then
    echo "mcp-grafana-launcher: Grafana rejected the token (HTTP 401)." >&2
    # Blame the source that actually supplied the token — prescribing the
    # static-token runbook for a stale VAULT value sends the operator to
    # rotate the wrong credential while every launch keeps reading vault.
    if [ -n "${vault_token:-}" ]; then
      echo "  The rejected token came from Vault ($GRAFANA_VAULT_PATH) — the value THERE is stale." >&2
      echo "  Update that Vault path (or unset GRAFANA_VAULT_PATH to fall back to secrets.env.age)," >&2
      echo "  then restart the MCP client." >&2
    else
      echo "  The token is present but not valid — usually expired." >&2
      # What to do about it differs per deployment (who rotates the token,
      # where the current one is kept), so the registry entry carries that.
      [ -n "${GRAFANA_TOKEN_HINT:-}" ] && echo "  $GRAFANA_TOKEN_HINT" >&2
      echo "  Then: secrets-edit -> set GRAFANA_SERVICE_ACCOUNT_TOKEN and GRAFANA_TOKEN_EXPIRY," >&2
      echo "  and restart the MCP client." >&2
    fi
    exit 1
  elif [ "$preflight_code" = "403" ]; then
    echo "mcp-grafana-launcher: WARNING — Grafana returned 403 on /api/user (authenticated but not authorized for that endpoint, not an expired token); starting anyway." >&2
    # 403 proves the token authenticates, which is all the cache asserts —
    # without stamping it, a token that steadily 403s here re-paid the 1-2 s
    # TLS round trip on every server spawn and the cache never engaged.
    if [ -n "$preflight_stamp" ]; then
      mkdir -p "$(dirname "$preflight_stamp")" 2>/dev/null || true
      : > "$preflight_stamp" 2>/dev/null || true
    fi
  elif [ "$preflight_code" = "200" ] && [ -n "$preflight_stamp" ]; then
    mkdir -p "$(dirname "$preflight_stamp")" 2>/dev/null || true
    : > "$preflight_stamp" 2>/dev/null || true
  fi
fi

# The hint is advice for the message above, not configuration for the server.
unset GRAFANA_TOKEN_HINT
export GRAFANA_SERVICE_ACCOUNT_TOKEN
exec "$MCP_GRAFANA" "$@"
