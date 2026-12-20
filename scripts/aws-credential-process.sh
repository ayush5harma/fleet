#!/usr/bin/env bash
# AWS credential_process: returns AWS keys as JSON from secrets.env.age.
#
# Wired in via ~/.aws/config:
#   credential_process = ~/.local/bin/aws-credential-process
#
# The source of truth is secrets.env.age in the repo clone, decrypted with the
# age key iCloud syncs — so a fresh Mac has working AWS creds the moment the
# clone and the iCloud login exist, with no separate credentials file to carry.
# To update:  secrets-edit  →  set AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY  →  save.

set -uo pipefail

# Ensure age is reachable when invoked from GUI apps or sandboxed environments
# that don't inherit the user's shell PATH.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:/nix/var/nix/profiles/default/bin:$HOME/.nix-profile/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# When deployed via Home Manager, the symlink target's parent contains lib/.
# When run from the repo, scripts/lib/ is alongside us. Try both.
# Neither is a guess: the checkout is the environment's SC_SYSTEM_REPO, then
# paths.env's (2026-12-13); with neither, the one line below.
_sc_r="${SC_SYSTEM_REPO:-}"
[ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
for candidate in \
  "$SCRIPT_DIR/lib/secrets.sh" \
  "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/lib/secrets.sh" \
  "${_sc_r:+$_sc_r/scripts/lib/secrets.sh}"
do
  if [ -n "$candidate" ] && [ -f "$candidate" ]; then
    # shellcheck disable=SC1090
    . "$candidate"
    break
  fi
done

if ! declare -F secrets_load >/dev/null 2>&1; then
  echo "ERROR: aws-credential-process: cannot locate scripts/lib/secrets.sh (set SC_SYSTEM_REPO or run it from the checkout)" >&2
  exit 1
fi

if ! secrets_load; then
  cat >&2 <<EOF
ERROR: aws-credential-process: failed to load secrets from $SECRETS_ENC
  Bootstrap with:  secrets-init
  Or edit directly: secrets-edit
EOF
  exit 1
fi

if [ -z "${AWS_ACCESS_KEY_ID:-}" ] || [ -z "${AWS_SECRET_ACCESS_KEY:-}" ]; then
  cat >&2 <<EOF
ERROR: aws-credential-process: AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY are blank in secrets.env.age
  Run:  secrets-edit
EOF
  exit 1
fi

jq -n \
  --arg kid    "$AWS_ACCESS_KEY_ID" \
  --arg secret "$AWS_SECRET_ACCESS_KEY" \
  '{Version: 1, AccessKeyId: $kid, SecretAccessKey: $secret}'
