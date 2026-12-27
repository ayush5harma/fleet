#!/usr/bin/env bash
# Bootstrap secrets.env.age and the age identity key.
#
# Idempotent — safe to run multiple times. On a fresh Mac with iCloud signed in:
#   - if age-key.txt is already in iCloud Drive, reuse it
#   - if secrets.env.age is already in iCloud Drive, reuse it
#   - otherwise, generate a new key and seed an encrypted file
#
# Starts the encrypted file from secrets.env.example, then fills BLANK keys
# from this Mac: logins fleet itself once kept in the macOS Keychain, and
# ~/.kube/config. A key that already has a value is never replaced (until
# 2026-12-27 a re-run put an old Keychain token over a newer one). Plaintext is
# held only in a private directory from `mktemp -d` and removed on every exit.
#
# Run:  secrets-init          (or: bash scripts/secrets-init.sh)

set -uo pipefail

usage() {
  cat <<'EOF'
Usage: secrets-init

Creates the age key and secrets.env.age, or reuses the ones that exist. It
fills only blank keys, from this Mac's Keychain (the entries fleet itself used
to write) and from ~/.kube/config, and names each one it took. Read the result
with secrets-edit before you commit it.

  SC_AGE_KEY=<path>       keep the key somewhere other than iCloud Drive
  SC_SYSTEM_REPO=<path>   the flake that gets secrets.env.age
EOF
}
case "${1:-}" in
  "") ;;
  -h|--help) usage; exit 0 ;;
  *) echo "secrets-init: unknown argument: $1" >&2; usage >&2; exit 2 ;;
esac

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
die() { echo "ERROR: secrets-init: $*" >&2; exit 1; }
# A private directory, as in secrets-edit: until 2026-12-27 the plaintext was
# the predictable /private/tmp/secrets-init.$$, where another account could
# leave a file or a symlink of its own first.
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/secrets-init.XXXXXX")" || die "could not create a private temporary directory"
chmod 700 "$WORK_DIR"
PLAIN="$WORK_DIR/secrets.env"
ENC_TMP="$SECRETS_ENC.new.$$"

cleanup() {
  local f
  for f in "$WORK_DIR"/*; do
    [ -f "$f" ] && { /bin/rm -P "$f" 2>/dev/null || rm -f "$f"; }
  done
  rm -rf "$WORK_DIR"
  rm -f "$ENC_TMP"
}
# EXIT does the work; a signal only becomes an exit. Until 2026-12-27 cleanup
# itself was the INT trap: it removed the plaintext and RETURNED, so after
# Ctrl-C the run went on, rebuilt the file from what it had yet to import and
# encrypted that over the only copy of the secrets.
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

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
  local var="$1" val="$2" tmp
  # Keep values single-line — the parser is line-oriented. base64 callers
  # already strip newlines; this is a belt-and-braces guard.
  val="${val//$'\n'/}"
  tmp=$(mktemp "$WORK_DIR/upsert.XXXXXX") || die "could not write to $WORK_DIR"
  [ -f "$PLAIN" ] || : > "$PLAIN"
  # The line reaches awk as a FILE, as in secrets-edit, so awk never reads
  # backslashes in it and no size limit applies. It went through the
  # environment until 2026-12-27: a kubeconfig over about 750 KB is past the
  # 1 MiB macOS allows there, awk did not start, and its empty output was
  # encrypted over every secret with "Done" and exit 0.
  { printf '%s=%s\n' "$var" "$val" > "$WORK_DIR/line" && awk -v k="$var" '
      FNR == NR { line = $0; next }
      $0 ~ ("^(export[ \t]+)?" k "=") { print line; seen=1; next }
      { print }
      END { if (!seen) print line }
    ' "$WORK_DIR/line" "$PLAIN" > "$tmp" && mv -f "$tmp" "$PLAIN"
  } || die "could not add $var; nothing was changed"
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
      v="$(printf '%b' "$v")" || return 1
      ;;
    *\\*)
      v="$(printf '%s' "$v" | sed -E 's/\\(.)/\1/g')" || return 1
      ;;
  esac
  printf '%s' "$v"
}
normalize_plain() {
  [ -f "$PLAIN" ] || return 0
  head -n 1 "$PLAIN" 2>/dev/null | grep -qF 'secrets-format: literal-v2' && return 0
  local tmp; tmp=$(mktemp "$WORK_DIR/normalize.XXXXXX") || die "could not write to $WORK_DIR"
  local line key val decoded
  # One redirection for the whole loop, checked once: a full disk must not
  # leave half a file to encrypt (2026-12-27).
  {
  printf '%s\n' "$FORMAT_MARKER" &&
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) printf '%s\n' "$line" || return 1; continue ;;
    esac
    case "$line" in
      [A-Za-z_]*=*) ;;
      *) printf '%s\n' "$line" || return 1; continue ;;
    esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in *[!A-Za-z0-9_]*) printf '%s\n' "$line" || return 1; continue ;; esac
    decoded="$(decode_q "$val")" || return 1
    decoded="${decoded//$'\n'/}"
    printf '%s=%s\n' "$key" "$decoded" || return 1
  done < "$PLAIN"
  } > "$tmp" || return 1
  mv -f "$tmp" "$PLAIN"
}

# Normalize legacy %q-quoted content to literal BEFORE any raw upsert runs (a
# raw value with spaces/$ must not be fed back through the decoder). Marker-
# gated no-op for files already migrated.
if [ "$MIGRATE_LEGACY" -eq 1 ]; then
  normalize_plain || die "could not rewrite the values to the current format; nothing was changed"
fi

# ── Fill blank keys from the Keychain entries fleet once wrote ───────────────
echo ""
echo "Filling blank keys from the macOS Keychain (where present)..."
declare -a found_vars=()

has_value() { grep -qE "^(export[[:space:]]+)?$1=.*[^[:space:]]" "$PLAIN"; }
import_kc() {
  local var="$1" service="$2" account="$3"
  has_value "$var" && return 0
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
  echo "  Nothing to take from it."
fi

# Also try ~/.kube/config if KUBECONFIG_B64 is still empty
if ! has_value KUBECONFIG_B64 && [ -f "$HOME/.kube/config" ]; then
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
echo "  1. secrets-edit          # read what is in it, and fill in what you use"
echo "  2. nix-switch            # apply (regenerates MCP configs, restores ~/.kube/config)"
echo "  3. secrets-doctor        # verify everything works"
echo ""
echo "Note: $SECRETS_ENC is safe to commit (encrypted). The key at"
echo "      $KEY_FILE is NOT — keep it in iCloud Drive only."
