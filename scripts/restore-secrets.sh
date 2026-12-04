#!/usr/bin/env bash
# Decrypts secrets.env.age and restores the on-disk artifacts that downstream
# tools expect: ~/.kube/config, and this host's two Claude Code login
# snapshots (below). Idempotent — safe to run repeatedly.
#
#   restore-secrets           restore (home-manager activation, every switch)
#   restore-secrets --check   decrypt and record the outcome only, and name
#                             which of this host's Claude login snapshots the
#                             file holds (the preActivation gate,
#                             hosts/common/activation.nix)
#
# A failed read is one of two things (lib/secrets.sh, secrets_failure_kind):
# the key is not usable here yet (missing, not delivered by iCloud, or here
# but not openable), which exits 0 and leaves a record for `pending`; or the
# key or the file is wrong (age reports no matching identity, or cannot parse
# either), which is a loud error and a non-zero exit. Plaintext is decrypted
# into shell variables by lib/secrets.sh (parsed line by line, never eval'd)
# and never written to disk except as the artifact itself.
#
# SC_SECRETS_GATE=off turns that non-zero exit into a warning. It is the
# escape hatch for the preActivation gate, which runs under `env -i`, so the
# root block sets it from a root-owned file, SC_SECRETS_GATE_FILE (hosts/
# common/activation.nix): one bad key in iCloud would otherwise stop every
# switch, and every rollback to a generation with the gate, on both Macs.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/paths.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/secrets.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/claude-auth.sh"

CHECK=0
case "${1:-}" in
  --check) CHECK=1 ;;
  "") ;;
  *) echo "usage: restore-secrets [--check]" >&2; exit 2 ;;
esac

sc_seed_path
# SC_HOST names this host's login snapshots; one in the environment wins over
# paths.env (the tests hand theirs in), and scutil answers without either.
_env_host="${SC_HOST:-}"
sc_load_paths
SC_HOST="${_env_host:-${SC_HOST:-}}"
unset _env_host
HOSTKEY="$(claude_auth_hostkey "$(sc_host)")"

GATE_FILE="${SC_SECRETS_GATE_FILE:-/var/db/system-config/secrets-gate.off}"
# No file at all is a repository that keeps no secrets (a flake made from
# template/starter/ starts that way), so there is nothing to restore and
# nothing to wait for: `pending` says how to start one. -e and -L, so an
# iCloud-evicted or dangling file is still a read that failed, not "none".
if [ ! -e "$SECRETS_ENC" ] && [ ! -L "$SECRETS_ENC" ]; then
  echo "  restore-secrets: no secrets.env.age in $(dirname "$SECRETS_ENC"): nothing to restore (secrets-init starts one)"
  secrets_record_none
  exit 0
fi
secrets_load; rc=$?
secrets_record "$rc"
if [ "$rc" -ne 0 ]; then
  if [ "$(secrets_failure_kind "$rc")" = unavailable ]; then
    echo "  restore-secrets: secrets.env.age not readable yet (rc=$rc: the key or the ciphertext is not on this Mac yet, iCloud has not delivered the key, or the key cannot be opened) — skipping; \`pending\` lists it"
    exit 0
  fi
  if [ "$CHECK" -eq 1 ] && [ "${SC_SECRETS_GATE:-on}" = off ]; then
    echo "  WARNING: restore-secrets: secrets.env.age did not decrypt (rc=$rc), and the secrets gate is OFF, so the switch goes on; run secrets-doctor, then remove the override: sudo rm $GATE_FILE" >&2
    exit 0
  fi
  echo "  ERROR: restore-secrets: secrets.env.age did not decrypt (rc=$rc: 4 = the age key here does not match the file, 9 = the key or the file is damaged, 5 = it decrypted to nothing, 3 = no age binary); run secrets-doctor" >&2
  [ "$CHECK" -eq 1 ] && echo "  To switch or roll back anyway while it is fixed: sudo touch $GATE_FILE" >&2
  exit "$rc"
fi

# ── Claude Code login snapshots (2026-10-26) ────────────────────────────────
# CLAUDE_TOKEN_<HOSTKEY>_CLAUDE and _CLAUDE_EXTENDED (scripts/lib/
# claude-auth.sh): base64 of a JSON snapshot of the identity's Keychain item
# and its profile's .oauthAccount, captured by the owner with `claude-auth
# --capture`. Only THIS host's pair is decoded to disk, each to its own 0600
# file in a 0700 directory, where `claude-auth --restore` (claude-launch,
# bootstrap) imports one for a logged-out identity. Activation never writes
# the Keychain itself: it is not reliably inside the user's GUI security
# session. Both Macs share one age identity and can decrypt each other's
# snapshots; the separation is the name and this host-only write. A file
# whose secret is unset is removed. A read that failed never gets here (the
# exits above), so an unavailable key leaves the files as they were. The
# value goes from a shell variable through printf (a builtin) and base64 into
# a temp file in the same directory, then mv: never argv, never output.
claude_auth_report() {  # one line, names only
  local ident name line=""
  for ident in "${CLAUDE_AUTH_IDENTITIES[@]}"; do
    name="$(claude_auth_secret "$HOSTKEY" "$ident")"
    if [ -n "${!name-}" ]; then line="${line:+$line, }$name present"
    else line="${line:+$line, }$name absent"; fi
  done
  echo "  claude login snapshots for this host: $line"
}

# snapshot_ok <file>: a JSON object naming a service, an account and a secret.
snapshot_ok() {
  [ -s "$1" ] || return 1
  command -v jq >/dev/null 2>&1 || return 0
  jq -e 'type == "object" and (.service | type) == "string" and (.account | type) == "string" and (.secret | type) == "string"' "$1" >/dev/null 2>&1
}

restore_claude_auth() {
  local ident name file dir tmp rc=0
  dir="$(claude_auth_dir)"
  for ident in "${CLAUDE_AUTH_IDENTITIES[@]}"; do
    name="$(claude_auth_secret "$HOSTKEY" "$ident")"
    file="$dir/$ident.json"
    if [ -z "${!name-}" ]; then
      if [ -e "$file" ] || [ -L "$file" ]; then
        rm -f "$file" && echo "  claude-auth: removed $ident.json ($name is not in secrets.env.age)"
      fi
      continue
    fi
    if [ -L "$dir" ] || { [ -e "$dir" ] && [ ! -d "$dir" ]; }; then
      echo "  WARNING: $dir is not a plain directory -- Claude login snapshots not written" >&2
      return 1
    fi
    ( umask 077; mkdir -p "$dir" ) && chmod 700 "$dir" \
      || { echo "  WARNING: could not create $dir -- $ident.json not written" >&2; rc=1; continue; }
    if ! tmp="$( umask 077; mktemp "$dir/.$ident.json.XXXXXX" 2>/dev/null )"; then
      echo "  WARNING: could not create a temp file in $dir -- $ident.json not written" >&2; rc=1; continue
    fi
    if ! { printf '%s' "${!name}" | base64 --decode > "$tmp" 2>/dev/null && snapshot_ok "$tmp"; }; then
      rm -f "$tmp"
      echo "  WARNING: $name is not a Claude login snapshot (base64 of a JSON object) -- $ident.json left as it was" >&2
      rc=1; continue
    fi
    if [ -f "$file" ] && [ ! -L "$file" ] && cmp -s "$tmp" "$file"; then
      rm -f "$tmp"; chmod 600 "$file" 2>/dev/null
      continue
    fi
    if chmod 600 "$tmp" && mv -f "$tmp" "$file"; then
      echo "  claude-auth: wrote $ident.json from $name"
    else
      rm -f "$tmp"
      echo "  WARNING: could not write $file" >&2; rc=1
    fi
  done
  return "$rc"
}

if [ "$CHECK" -eq 1 ]; then
  [ "${SC_SECRETS_GATE:-on}" = off ] && \
    echo "  NOTE: the secrets gate is off but the key decrypts again: sudo rm $GATE_FILE"
  claude_auth_report
  exit 0
fi

restore_claude_auth; auth_rc=$?

# ── Kubeconfig ──────────────────────────────────────────────────────────────
# Identical content is left alone (a second switch changes nothing, mtime
# included). A different local file is kept as config.pre-restore (one
# generation, 0600) before the secrets copy replaces it, so a `kubectl config`
# edit made since the last secrets-edit is recoverable. The new file is
# written to a temp file in the same directory and renamed into place.
restore_kubeconfig() {
  if [ -z "${KUBECONFIG_B64:-}" ]; then
    echo "  kubeconfig: KUBECONFIG_B64 unset in secrets.env.age — skipping"
    return 0
  fi
  KUBE_DIR="$HOME/.kube"
  KUBE_FILE="$KUBE_DIR/config"
  umask 077
  mkdir -p "$KUBE_DIR"
  tmp="$(mktemp "$KUBE_DIR/.config.XXXXXX")" || { echo "  WARNING: could not create a temp file in $KUBE_DIR — kubeconfig not written" >&2; return 1; }
  if ! printf '%s' "$KUBECONFIG_B64" | base64 --decode > "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    echo "  WARNING: KUBECONFIG_B64 is not valid base64 — kubeconfig not written" >&2
    return 1
  fi
  if [ -f "$KUBE_FILE" ] && cmp -s "$tmp" "$KUBE_FILE"; then
    rm -f "$tmp"
    return 0
  fi
  if [ -f "$KUBE_FILE" ]; then
    # install -m: the copy is 0600 from its creation, not after a chmod.
    if ! install -m 600 "$KUBE_FILE" "$KUBE_FILE.pre-restore"; then
      rm -f "$tmp"
      echo "  WARNING: could not back up ~/.kube/config — left unchanged" >&2
      return 1
    fi
    echo "  ~/.kube/config differs from secrets.env.age — previous copy kept as ~/.kube/config.pre-restore"
  fi
  chmod 600 "$tmp"
  if ! mv -f "$tmp" "$KUBE_FILE"; then
    rm -f "$tmp"
    echo "  WARNING: could not replace ~/.kube/config" >&2
    return 1
  fi
  echo "  Restored ~/.kube/config from secrets.env.age"
}
restore_kubeconfig; kube_rc=$?
[ "$kube_rc" -eq 0 ] || exit "$kube_rc"
exit "$auth_rc"
