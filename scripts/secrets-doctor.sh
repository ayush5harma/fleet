#!/usr/bin/env bash
# Health check for the secrets pipeline. Reports:
#   - whether the age key is present and readable
#   - whether secrets.env.age is present and decryptable
#   - which variables fleet reads are populated vs blank
#   - whether the files made from them are there
#
# A blank variable is reported and does not fail the check (2026-12-27): the
# guide says to leave out what you do not use, and a reader who did exactly
# that got a failed health check. For the same reason a file is checked only
# where its variable has a value and this Mac's toggles write it.
#
# Run:  secrets-doctor

set -uo pipefail

case "${1:-}" in
  "") ;;
  -h|--help) echo "Usage: secrets-doctor    check the age key, the encrypted file, its variables and what is made from them; changes nothing"; exit 0 ;;
  *) echo "secrets-doctor: unknown argument: $1 (it takes none)" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_LIBDIR="$SCRIPT_DIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
unset _LIBDIR

sc_seed_path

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
  echo "FAIL: secrets-doctor: cannot locate scripts/lib/secrets.sh"
  exit 1
fi

ok=1
warn() { ok=0; printf '  ✗ %s\n' "$*"; }
pass() { printf '  ✓ %s\n' "$*"; }
note() { printf '  - %s\n' "$*"; }

# Report on one downstream artifact: check_artifact <path> <fix-hint> [test-op]
#
# The label abbreviates $HOME to "~" at RUNTIME. Writing "~/.kube/config" as a
# literal would be a lie — a tilde inside quotes is not expanded (SC2088) — so
# the real path is tested and only the display string is shortened.
# A `case` rather than a dynamic `[ "$op" ... ]`: the latter is valid bash but
# unparseable by shellcheck, and a lint gate you have to argue with is useless.
check_artifact() {
  local path="$1" hint="$2" op="${3:-file}" label present=1
  label="${path/#"$HOME"/\~}"
  case "$op" in
    -x) [ -x "$path" ] || present=0 ;;
    *)  [ -f "$path" ] || present=0 ;;
  esac
  if [ "$present" -eq 1 ]; then pass "$label"; else warn "$label ($hint)"; fi
}

echo "Secrets pipeline health check"
echo "============================="

echo ""
echo "[1/4] Files"
if [ -f "$AGE_KEY_FILE" ]; then
  pass "age key:        $AGE_KEY_FILE"
  if [ "$(/usr/bin/stat -f %A "$AGE_KEY_FILE" 2>/dev/null)" != "600" ]; then
    warn "age key permissions: expected 600, got $(/usr/bin/stat -f %A "$AGE_KEY_FILE" 2>/dev/null)"
  fi
else
  warn "age key:        $AGE_KEY_FILE (missing)"
fi
if [ -f "$SECRETS_ENC" ]; then
  pass "secrets.env.age: $SECRETS_ENC"
else
  warn "secrets.env.age: $SECRETS_ENC (missing — run secrets-init)"
fi

echo ""
echo "[2/4] Decryption"
# secrets_load's stderr is its own one-line reason (age's text is classified
# inside it, never printed), so it is shown rather than guessed at here.
dec_rc=0
SECRETS_AGE_KEY_FETCH_TIMEOUT=15 secrets_load || dec_rc=$?
if [ "$dec_rc" -eq 0 ]; then
  pass "decrypted successfully"
else
  warn "decryption failed (rc=$dec_rc, $(secrets_failure_kind "$dec_rc"); the line above says why)"
fi

echo ""
echo "[3/4] Variables"
expected=(
  ES_URL ES_USERNAME ES_PASSWORD
  PROM_URL PROM_USERNAME PROM_PASSWORD
  GH_TOKEN
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
  KUBECONFIG_B64
)
blank=0
for var in "${expected[@]}"; do
  val="${!var:-}"
  if [ -n "$val" ]; then
    pass "$var (${#val} chars)"
  else
    blank=$((blank + 1)); note "$var (blank)"
  fi
done
[ "$blank" -eq 0 ] || echo "  Blank is right for what you do not use; secrets-edit sets the rest."

echo ""
echo "[4/4] Downstream artifacts"
if [ -n "${KUBECONFIG_B64:-}" ]; then
  check_artifact "$HOME/.kube/config"                   "run nix-switch to restore"
else
  note "the kubeconfig: no KUBECONFIG_B64 to restore it from"
fi
SC_FEATURES_OFF="${SC_FEATURES_OFF:-$(sc_load_paths; printf '%s' "${SC_FEATURES_OFF:-}")}"
if sc_feature_off cloudClis; then
  note "the AWS configuration: sc.features.cloudClis is off on this Mac"
else
  check_artifact "$HOME/.aws/config"                      "managed by home-manager"
  check_artifact "$HOME/.local/bin/aws-credential-process" "run nix-switch" -x
fi
if sc_feature_off mcpConfigs; then
  note "the MCP configuration: sc.features.mcpConfigs is off on this Mac"
else
  check_artifact "$HOME/.claude/.mcp.json"              "run mcp-refresh"
fi

echo ""
if [ "$ok" -eq 1 ]; then
  echo "All checks passed."
  exit 0
else
  echo "Some checks failed — see ✗ items above."
  exit 1
fi
