#!/usr/bin/env bash
# Launcher for an MCP server that needs a credential: resolves it when the
# server STARTS, so no generated client config carries it.
#
#   mcp-secret-launcher <profile> -- <command> [args...]
#
# The generated configs for GitHub and Prometheus used to inline the token and
# the password into the files of every client (Claude's two logins, Codex's
# config.toml and agy's mcp_config.json, plus the per-session catalogs). Rotation then needed a config regeneration, and every
# one of those files was a copy outside the secrets-edit rotation. This is the
# pattern mcp-grafana-launcher.sh already used, made generic: the registry names
# a profile, the profile names which secrets the child gets and under what
# names, and the rotation is `secrets-edit` alone.
#
# The secret reaches the child only through its ENVIRONMENT (export is a shell
# builtin; no process ever has it as an argument, which `ps` would show to every
# process of this user). The GitHub entry spells its header
# `Authorization:Bearer ${GH_TOKEN}` and mcp-remote expands that from its own
# environment, so the command line holds the variable's name and never its value.
#
# Only the profile's own secrets are handed over. secrets_load exports EVERY key
# in secrets.env.age (AWS keys, the kubeconfig, the other tokens), and this
# script ends in `exec` of a third-party program, so the load is confined to a
# subshell and the few values wanted are sliced out of its output, the same
# shape and for the same reason as mcp-grafana-launcher.sh.
#
# Profiles (keep in step with `secretProfiles` in checks/mcp-registry.nix):
#   github      GH_TOKEN                                  -> GH_TOKEN
#   prometheus  PROM_URL, PROM_USERNAME, PROM_PASSWORD    -> PROMETHEUS_URL,
#               PROMETHEUS_USERNAME, PROMETHEUS_PASSWORD
#
# A value already in the environment is a fallback for a Mac whose age key is
# not readable, never an override: the secrets file wins, so a rotation takes
# effect at the next server start whatever a shell exported earlier.
#
# A secret a profile REQUIRES and cannot find ends the launch with one line on
# stderr and status 1. A stdio server that starts with an empty token shows as
# "Connected" in every client and fails later as an unexplained 401, which is
# the trap the Grafana launcher's preflight exists for.

set -uo pipefail

usage() {
  echo "usage: mcp-secret-launcher <profile> -- <command> [args...]" >&2
  exit 2
}

[ "$#" -ge 3 ] && [ "${2:-}" = "--" ] || usage
PROFILE="$1"
shift 2

# FROM names are read from secrets.env.age, TO names are exported to the child,
# position for position. REQUIRED is how many leading entries must be non-empty.
case "$PROFILE" in
  github)
    FROM="GH_TOKEN"
    TO="GH_TOKEN"
    REQUIRED=1
    ;;
  prometheus)
    FROM="PROM_URL PROM_USERNAME PROM_PASSWORD"
    TO="PROMETHEUS_URL PROMETHEUS_USERNAME PROMETHEUS_PASSWORD"
    REQUIRED=1
    ;;
  *)
    echo "mcp-secret-launcher: unknown profile: $PROFILE" >&2
    exit 2
    ;;
esac

# scripts/lib comes from the REAL path of this script. ~/.local/bin/<name> is a
# link into the current generation's tree, with lib/ beside its target. The folder
# the link sits in, and a checkout under $HOME, are trees an edit or a sync can
# change, and whatever is sourced here runs in the process that decrypts the
# secrets, so neither is searched: with no lib beside the real path the launch
# stops.
_REAL="$(/usr/bin/readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
_LIBDIR="$(cd "$(dirname "$_REAL")" && pwd)/lib"
if [ ! -f "$_LIBDIR/paths.sh" ] || [ ! -f "$_LIBDIR/secrets.sh" ]; then
  echo "mcp-secret-launcher: cannot locate scripts/lib beside $_REAL; run nix-switch." >&2
  exit 1
fi
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"

# MCP hosts launched from the Dock have a sparse PATH; seed the standard
# locations so age and the command resolve.
sc_seed_path

# An agy profile starts its MCP servers with HOME set to the profile's folder,
# which holds neither the clone nor the iCloud key, so secrets.sh's HOME-based
# defaults would point into it and the server would fail with "no value". The
# declared paths (SC_AGE_KEY, SC_SYSTEM_REPO) do not depend on HOME, and
# agy-profile exports the real home for the rest.
sc_load_paths
_REAL_HOME="${AGY_PROFILE_REAL_HOME:-$HOME}"
: "${ICLOUD_ROOT:=$_REAL_HOME/Library/Mobile Documents/com~apple~CloudDocs}"
: "${SECRETS_ENC:=${SC_SYSTEM_REPO:+$SC_SYSTEM_REPO/secrets.env.age}}"
# shellcheck disable=SC1091
. "$_LIBDIR/secrets.sh"
# No guessed checkout (2026-12-13): the environment, then paths.env (loaded
# above), then the checkout this lib sits in, which secrets.sh derives; with
# none of them the launch stops here, not on a missing file in the real home.
case "$SECRETS_ENC" in "("*) echo "mcp-secret-launcher: cannot find the checkout that holds secrets.env.age (set SC_SYSTEM_REPO or run nix-switch so paths.env names it)" >&2; exit 1 ;; esac
unset _LIBDIR _REAL _REAL_HOME

if ! declare -F secrets_load >/dev/null 2>&1; then
  echo "mcp-secret-launcher: cannot locate scripts/lib/secrets.sh; is the config repo synced?" >&2
  exit 1
fi

# One value per line, then a "." line so command substitution cannot strip an
# empty last field. Sliced back out with parameter expansion and not `read <<<`:
# bash backs a here-string with a real file in $TMPDIR, which would put the
# decrypted value on disk and break the "never on disk" rule lib/secrets.sh keeps.
_secrets_out="$(
  SECRETS_AGE_KEY_FETCH_TIMEOUT=15 secrets_load || true
  for _n in $FROM; do
    printf '%s\n' "${!_n:-}"
  done
  printf '.\n'
)"

_rest="$_secrets_out"
_i=0
for _to in $TO; do
  _value="${_rest%%$'\n'*}"
  _rest="${_rest#*$'\n'}"
  # The environment's own value stays unless the secrets file had one.
  if [ -n "$_value" ]; then
    export "$_to=$_value"
  fi
  _i=$((_i + 1))
  if [ "$_i" -le "$REQUIRED" ] && [ -z "${!_to:-}" ]; then
    echo "mcp-secret-launcher: no value for $_to (profile $PROFILE)." >&2
    echo "  Add it with secrets-edit (the key is named ${FROM%% *}) and restart the MCP client." >&2
    exit 1
  fi
done
unset _secrets_out _rest _value _i _n _to

exec "$@"
