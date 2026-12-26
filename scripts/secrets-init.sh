#!/usr/bin/env bash
# Bootstrap secrets.env.age and the age identity key.
#
# Idempotent — safe to run multiple times. On a fresh Mac with iCloud signed in:
#   - if age-key.txt is already in iCloud Drive, reuse it
#   - if secrets.env.age is already in iCloud Drive, reuse it
#   - otherwise, generate a new key and seed an encrypted file
#
# Reads any existing values from macOS Keychain (legacy locations) and from
# secrets.env.example to seed the encrypted file. Plaintext is held only in
# /private/tmp and shredded on exit.
#
# Run:  bash scripts/secrets-init.sh

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/checkout-layout.sh"
unset _LIBDIR

sc_seed_path

ICLOUD="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
# The key lives in the iCloud tree's machine-owned area since 2026-09-19
# (Documents/[90] System); the retired iCloud-root path is still REUSED when
# it is what this Mac has, so a repo init before that Mac's migrating switch
# never mints a second identity. New key -> new path, always. The path is the
# one the owner declared (owner.nix `cloud.system`), read from paths.env: a
# login shell exports neither variable.
SYSTEM_DIR="${SC_ICLOUD_SYSTEM:-$(sc_paths_value SC_ICLOUD_SYSTEM)}"
KEY_FILE="${SC_AGE_KEY:-$(sc_paths_value SC_AGE_KEY)}"
KEY_FILE="${KEY_FILE:-${SYSTEM_DIR:-$ICLOUD/Documents/[90] System}/age-key.txt}"
[ -f "$KEY_FILE" ] || { [ -f "$ICLOUD/age-key.txt" ] && KEY_FILE="$ICLOUD/age-key.txt"; }
# Repo location: the checkout on both hosts (private
# GitHub remote). Until 2026-09-19 this still defaulted to the retired
# <iCloud>/Configuration/system-config copy and only then probed the clone,
# so on a Mac with no clone it seeded secrets into a folder nothing reads.
# The key stays in iCloud on BOTH hosts — a different service from the
# ciphertext.
REPO_DIR="${SC_SYSTEM_REPO:-}"
if [ -z "$REPO_DIR" ]; then
  # Run from a checkout (not the read-only store copy): its parent holds flake.nix.
  REPO_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/.." 2>/dev/null && pwd)" || REPO_DIR=""
  case "$REPO_DIR" in /nix/store/*) REPO_DIR="" ;; esac
  # The command in ~/.local/bin is a copy with no checkout around it, and a
  # login shell does not export SC_SYSTEM_REPO: paths.env names it.
  [ -f "$REPO_DIR/flake.nix" ] || REPO_DIR="$(sc_paths_value SC_SYSTEM_REPO)"
  [ -f "$REPO_DIR/flake.nix" ] || { echo "ERROR: secrets-init: cannot find the checkout (set SC_SYSTEM_REPO)" >&2; exit 1; }
fi
SECRETS_ENC="$REPO_DIR/secrets.env.age"
SECRETS_EXAMPLE="$REPO_DIR/secrets.env.example"
# A flake of your own has no example of its own: fleet's starts the file.
[ -f "$SECRETS_EXAMPLE" ] || SECRETS_EXAMPLE="$(sc_fleet_file secrets.env.example "$REPO_DIR")"
PLAIN="/private/tmp/secrets-init.$$"
ENC_TMP="$SECRETS_ENC.new.$$"

cleanup() {
  if [ -f "$PLAIN" ]; then
    /bin/rm -P "$PLAIN" 2>/dev/null || rm -f "$PLAIN"
  fi
  rm -f "$ENC_TMP"
}
die() { echo "ERROR: secrets-init: $*" >&2; exit 1; }
trap cleanup EXIT INT TERM

if ! command -v age >/dev/null 2>&1; then
  echo "ERROR: age not found in PATH. Install via nix or: nix-shell -p age" >&2
  exit 1
fi

# ── Key ──────────────────────────────────────────────────────────────────────
# A new key cannot open a file made with another one. Until 2026-12-26 this
# minted one anyway, ignored the failed decrypt, and wrote whatever it had
# imported over the only copy of the secrets, with "Done" and exit 0.
if [ ! -f "$KEY_FILE" ] && [ -e "$SECRETS_ENC" ]; then
  die "$SECRETS_ENC exists, but its key is not at $KEY_FILE; nothing was changed.
  If the key is in iCloud Drive, let it sync and run this again. If it is kept
  somewhere else, set SC_AGE_KEY to its full path. Only if the key is lost for good:
  move $SECRETS_ENC away, and this starts a new, empty one."
fi
if [ ! -f "$KEY_FILE" ]; then
  mkdir -p "$(dirname "$KEY_FILE")"
  echo "Generating age identity key → $KEY_FILE"
  # Said before the file exists (2026-12-20, security review): the default
  # path is in iCloud Drive, and nothing told whoever ran this what that means.
  case "$KEY_FILE" in
    "$ICLOUD"/*)
      echo "  This is a plain file in iCloud Drive (mode 600, no passphrase). It decrypts"
      echo "  every secret in secrets.env.age, and anyone who can sign in to your Apple"
      echo "  Account, or any program running as you, can read it. To keep it elsewhere,"
      echo "  before you store a secret with this key: delete the file this run writes"
      echo "  and run secrets-init again with SC_AGE_KEY set to a full path"
      echo "  (docs/secrets.md says how, and what a switch then skips)."
      ;;
  esac
  umask 077
  age-keygen -o "$KEY_FILE" || die "age-keygen could not write $KEY_FILE"
  chmod 600 "$KEY_FILE"
  case "$KEY_FILE" in
    "$ICLOUD"/*)
      echo "  Key generated. iCloud Drive will sync it to other Macs on this Apple ID."
      echo "  Do NOT commit it. Do NOT move it out of iCloud Drive."
      ;;
    *)
      echo "  Key generated outside iCloud Drive: nothing syncs it, so copy it to your"
      echo "  other Macs yourself. Do NOT commit it, and keep a backup."
      ;;
  esac
else
  echo "Reusing existing age key: $KEY_FILE"
  chmod 600 "$KEY_FILE" 2>/dev/null || true
fi

PUBLIC_KEY=$(age-keygen -y "$KEY_FILE") && [ -n "$PUBLIC_KEY" ] \
  || die "$KEY_FILE could not be read as an age key (is iCloud still downloading it?); nothing was changed"
echo "Public recipient: $PUBLIC_KEY"

# ── Seed plaintext from existing sources ─────────────────────────────────────
umask 077
MIGRATE_LEGACY=0
if [ -f "$SECRETS_ENC" ]; then
  echo "Existing $SECRETS_ENC found — decrypting to use as base..."
  age --decrypt --identity "$KEY_FILE" -o "$PLAIN" "$SECRETS_ENC" \
    || die "the key at $KEY_FILE does not open $SECRETS_ENC; nothing was changed (secrets-doctor checks both)"
  MIGRATE_LEGACY=1   # may contain old printf %q quoting; normalized below
elif [ -f "$SECRETS_EXAMPLE" ]; then
  cat "$SECRETS_EXAMPLE" >"$PLAIN"   # not cp: a store copy is read-only, and cp keeps that
else
  : > "$PLAIN"
fi

# Helper: read from Keychain (silently empty on miss)
kc() { security find-generic-password -s "$1" -a "$2" -w 2>/dev/null || echo ""; }

# Helper: set or update KEY=VALUE in $PLAIN (preserves position, blanks, comments)
# Values are stored LITERALLY (dotenv style) — no printf %q. The loader
# (scripts/lib/secrets.sh) reads them verbatim and never evals, so quoting is
# neither needed nor wanted. The value is passed to awk via the environment
# (ENVIRON), not -v, because awk's -v processes C backslash escapes and would
# mangle a value containing a literal backslash; ENVIRON is byte-exact.
upsert() {
  local var="$1" val="$2"
  # Keep values single-line — the parser is line-oriented. base64 callers
  # already strip newlines; this is a belt-and-braces guard.
  val="${val//$'\n'/}"
  local tmp; tmp=$(mktemp "/private/tmp/secrets-upsert.$$.XXXXXX")
  if [ -f "$PLAIN" ]; then
    # `val` goes through the environment (ENVIRON) rather than -v so awk never
    # interprets backslashes in the secret; the key is safe as -v.
    val="$val" awk -v k="$var" '
      $0 ~ ("^(export[ \t]+)?" k "=") { print k "=" ENVIRON["val"]; seen=1; next }
      { print }
      END { if (!seen) print k "=" ENVIRON["val"] }
    ' "$PLAIN" > "$tmp"
  else
    printf '%s=%s\n' "$var" "$val" > "$tmp"
  fi
  mv "$tmp" "$PLAIN"
}

# One-time migration: files written before the loader dropped eval stored values
# printf %q-quoted (e.g. a password "p w" as `p\ w`). Rewrite every value to its
# literal form so the eval-free loader reads it correctly.
#
# Two guarantees (this used to eval each value, which re-mangled — or worse,
# EXECUTED $(...) inside — already-literal values on every re-run):
#   1. NO eval, ever: the two shapes printf %q emits ($'...' ANSI-C quoting,
#      backslash-escaping) are decoded structurally. Nothing here can execute
#      value content.
#   2. Truly one-time: a normalized file gets a format-marker comment as its
#      first line and is never transformed again. The marker lives IN the file,
#      so it travels with secrets.env.age to the other Mac — re-running
#      secrets-init anywhere is a real no-op.
FORMAT_MARKER='# secrets-format: literal-v2 (values are verbatim; loader never evals)'
decode_q() {
  local v="$1"
  case "$v" in
    \$\'*\')
      v="${v#\$\'}"; v="${v%\'}"
      v="${v//\\\'/\'}"
      v="$(printf '%b' "$v")"
      ;;
    *\\*)
      v="$(printf '%s' "$v" | sed -E 's/\\(.)/\1/g')"
      ;;
  esac
  printf '%s' "$v"
}
normalize_plain() {
  [ -f "$PLAIN" ] || return 0
  head -n 1 "$PLAIN" 2>/dev/null | grep -qF 'secrets-format: literal-v2' && return 0
  local tmp; tmp=$(mktemp "/private/tmp/secrets-normalize.$$.XXXXXX")
  printf '%s\n' "$FORMAT_MARKER" > "$tmp"
  local line key val decoded
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) printf '%s\n' "$line" >> "$tmp"; continue ;;
    esac
    case "$line" in
      [A-Za-z_]*=*) ;;
      *) printf '%s\n' "$line" >> "$tmp"; continue ;;
    esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in *[!A-Za-z0-9_]*) printf '%s\n' "$line" >> "$tmp"; continue ;; esac
    decoded="$(decode_q "$val")"
    decoded="${decoded//$'\n'/}"
    printf '%s=%s\n' "$key" "$decoded" >> "$tmp"
  done < "$PLAIN"
  mv "$tmp" "$PLAIN"
}

# Normalize legacy %q-quoted content to literal BEFORE any raw upsert runs (a
# raw value with spaces/$ must not be fed back through the decoder). Marker-
# gated no-op for files already migrated.
if [ "$MIGRATE_LEGACY" -eq 1 ]; then
  normalize_plain
fi

# ── Load any pre-existing Keychain values into the new file ──────────────────
echo ""
echo "Importing values from macOS Keychain (where present)..."
declare -a found_vars=()

import_kc() {
  local var="$1" service="$2" account="$3"
  local v; v=$(kc "$service" "$account")
  if [ -n "$v" ]; then
    upsert "$var" "$v"
    found_vars+=("$var")
  fi
}

import_kc ES_URL              mcp-elasticsearch url
import_kc ES_USERNAME         mcp-elasticsearch username
import_kc ES_PASSWORD         mcp-elasticsearch password
import_kc PROM_URL            mcp-prometheus    url
import_kc PROM_USERNAME       mcp-prometheus    username
import_kc PROM_PASSWORD       mcp-prometheus    password
import_kc GH_TOKEN            mcp-github        token
import_kc AWS_ACCESS_KEY_ID   aws-credentials   access-key-id
import_kc AWS_SECRET_ACCESS_KEY aws-credentials secret-access-key
import_kc KUBECONFIG_B64      kubeconfig        config

if [ "${#found_vars[@]}" -gt 0 ]; then
  echo "  Imported: ${found_vars[*]}"
else
  echo "  No legacy Keychain values found — proceeding with example template."
fi

# Also try ~/.kube/config if KUBECONFIG_B64 is still empty
if ! grep -qE '^KUBECONFIG_B64=[^[:space:]]+' "$PLAIN" && [ -f "$HOME/.kube/config" ]; then
  echo "  Importing ~/.kube/config → KUBECONFIG_B64"
  # tr -d '\n' keeps it one line even under a GNU base64 that wraps at 76 cols.
  upsert KUBECONFIG_B64 "$(base64 < "$HOME/.kube/config" | tr -d '\n')"
fi

# ── Encrypt ──────────────────────────────────────────────────────────────────
echo ""
echo "Encrypting → $SECRETS_ENC..."
# Beside the old file and renamed over it, as secrets-edit does: a failed or
# killed run leaves the old one whole.
age --encrypt --recipient "$PUBLIC_KEY" -o "$ENC_TMP" "$PLAIN" || die "age could not encrypt; $SECRETS_ENC is unchanged"
chmod "$( [ -f "$SECRETS_ENC" ] && /usr/bin/stat -f '%Lp' "$SECRETS_ENC" 2>/dev/null || echo 644 )" "$ENC_TMP"
mv -f "$ENC_TMP" "$SECRETS_ENC" || die "could not replace $SECRETS_ENC"

echo ""
echo "Done. Next steps:"
echo "  1. secrets-edit          # fill in any blanks"
echo "  2. nix-switch            # apply (regenerates MCP configs, restores ~/.kube/config)"
echo "  3. secrets-doctor        # verify everything works"
echo ""
echo "Note: $SECRETS_ENC is safe to commit (encrypted). The key at"
echo "      $KEY_FILE is NOT — keep it in iCloud Drive only."
