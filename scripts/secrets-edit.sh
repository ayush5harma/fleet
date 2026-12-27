#!/usr/bin/env bash
# Decrypt secrets.env.age, open in $EDITOR, then re-encrypt with the same recipient.
#
# - Plaintext is written into a private directory from `mktemp -d` (0700,
#   under $TMPDIR, which macOS makes per-user), never iCloud. It is DISK, not
#   tmpfs (macOS has none by default), hence the overwrite on delete. Until
#   2026-09-19 it was the predictable /private/tmp/secrets.env.$$ in a
#   world-writable directory, where another account could pre-plant a
#   symlink at the `.new` name.
# - On every exit path (success, failure, INT/TERM/HUP) secrets.env and its
#   .new are overwritten and removed, then the whole directory is removed.
#   Anything else an editor leaves in that directory (a backup or swap file)
#   is removed but not overwritten, and nvim keeps its swap files in its own
#   state directory, outside this one.
# - If secrets.env.age is missing, starts from secrets.env.example.
#
# Run:  secrets-edit                      interactive edit
#       secrets-edit --set KEY=VALUE ...  non-interactive: replace (or append)
#                                         the given keys, then re-encrypt. For
#                                         scripts that learn a value on their
#                                         own (drive-viewer-deploy stores the
#                                         viewer /exec URL). A VALUE is stored
#                                         literally, like a hand edit -- the
#                                         loader never evals the file.
#       secrets-edit --set-stdin KEY      the same for one key whose value is
#                                         the FIRST LINE of stdin (trailing
#                                         newline stripped), so a secret never
#                                         reaches argv, which every user can
#                                         read through ps (`selective-vpn key`
#                                         stores the NordLynx key this way).
#       secrets-edit --set-stdin-lines    several keys at once: every non-blank
#                                         stdin line is KEY=VALUE, all applied
#                                         and the file re-encrypted ONCE. For
#                                         `sync-credentials --capture`, which
#                                         stores whole credential files as
#                                         base64, so neither a name's value
#                                         nor a batch of them reaches argv.
#                                         Nothing is applied if one line is
#                                         not KEY=VALUE or has no value, and
#                                         the refusal names the line number,
#                                         never its content.

set -uo pipefail

usage() {
  cat <<'EOF'
Usage: secrets-edit                      open the secrets in $EDITOR, then encrypt them again
       secrets-edit --set KEY=VALUE ...  set the given keys
       secrets-edit --set-stdin KEY      set one key to the first line of stdin
       secrets-edit --set-stdin-lines    set every KEY=VALUE line of stdin

EDITOR may carry flags ("code --wait"); quote a path in it that has a space.
A value given to --set is visible to every user of this Mac through ps while it
runs; --set-stdin keeps it off the command line.
EOF
}
case "${1:-}" in
  ""|--set|--set-stdin|--set-stdin-lines) ;;
  -h|--help) usage; exit 0 ;;
  *) echo "secrets-edit: unknown argument: $1" >&2; usage >&2; exit 2 ;;
esac

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh itself.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_LIBDIR="$SCRIPT_DIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# lib/secrets.sh resolves ICLOUD_ROOT / AGE_KEY_FILE / SECRETS_ENC with the
# same ~/Github-first, iCloud-fallback probe this script used to carry
# itself; SECRETS_ENC still honours a pre-set override (the lib checks
# `${SECRETS_ENC:-}` before probing), which is how the --set path below is
# tested against a scratch copy.
# shellcheck disable=SC1091
. "$_LIBDIR/secrets.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/checkout-layout.sh"
unset _LIBDIR

sc_seed_path

KEY_FILE="$AGE_KEY_FILE"
REPO_DIR="$(dirname "$SECRETS_ENC")"
SECRETS_EXAMPLE="$REPO_DIR/secrets.env.example"
# A flake of your own has no example of its own: fleet's starts the file.
[ -f "$SECRETS_EXAMPLE" ] || SECRETS_EXAMPLE="$(sc_fleet_file secrets.env.example "$REPO_DIR")"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/secrets-edit.XXXXXX")" || {
  echo "ERROR: could not create a private temporary directory" >&2; exit 1; }
chmod 700 "$WORK_DIR"
PLAIN="$WORK_DIR/secrets.env"

cleanup() {
  local f
  for f in "$PLAIN" "$PLAIN.new" "$WORK_DIR/updates"; do
    # Best-effort secure delete — overwrites blocks before unlinking.
    [ -f "$f" ] && { /bin/rm -P "$f" 2>/dev/null || rm -f "$f"; }
  done
  rm -rf "$WORK_DIR"
  # ciphertext only, left by an interrupted re-encrypt
  [ -n "${ENC_TMP:-}" ] && rm -f "$ENC_TMP"
}
# EXIT does the work; the signal traps only turn a signal into an exit, so
# the script stops there instead of carrying on after the handler.
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if ! command -v age >/dev/null 2>&1; then
  echo "ERROR: age not found in PATH. Try: nix-shell -p age" >&2
  exit 1
fi

if [ ! -f "$KEY_FILE" ]; then
  echo "ERROR: age key missing at $KEY_FILE" >&2
  echo "  Run:  bash $(sc_fleet_scripts "$REPO_DIR")/secrets-init.sh" >&2
  exit 1
fi

# Tighten umask so the plaintext is never group/world-readable
umask 077

if [ -f "$SECRETS_ENC" ]; then
  echo "Decrypting $SECRETS_ENC..."
  # Checked since 2026-12-27: with a key that does not open it, the editor used
  # to start on an empty file, and what was saved there was encrypted to that
  # other key over the only copy, with "Done" and exit 0.
  age --decrypt --identity "$KEY_FILE" -o "$PLAIN" "$SECRETS_ENC" || {
    echo "ERROR: the key at $KEY_FILE does not open $SECRETS_ENC; nothing was changed (secrets-doctor checks both)" >&2
    exit 1; }
elif [ -f "$SECRETS_EXAMPLE" ]; then
  echo "secrets.env.age missing — starting from secrets.env.example"
  cat "$SECRETS_EXAMPLE" >"$PLAIN"   # not cp: a store copy is read-only, and cp keeps that
else
  echo "ERROR: neither $SECRETS_ENC nor $SECRETS_EXAMPLE exists" >&2
  exit 1
fi

# Hash before edit; re-encrypt only if user changed something
PRE_HASH=$(shasum -a 256 "$PLAIN" | awk '{print $1}')

# Every mode writes its KEY=VALUE lines to UPDATES (in the private WORK_DIR,
# overwritten on exit like the plaintext) and apply_updates merges them in
# one awk pass: the first line of each key is replaced in place, a new key is
# appended, and a key given twice takes its last value. Values reach awk as a
# FILE: the environment it used to carry them in counts against ARG_MAX
# (1 MiB on macOS), which a credential zip in base64 exceeds, and argv is
# readable by every user through ps. BSD awk takes a multi-megabyte line
# (measured 2026-10-26: a 4 MB value merged in 0.24 s).
UPDATES="$WORK_DIR/updates"
: > "$UPDATES"

valid_key() {
  case "$1" in
    ''|[0-9]*|*[!A-Za-z0-9_]*) return 1 ;;
  esac
  return 0
}

queue_key() {  # queue_key KEY VALUE
  valid_key "$1" || { echo "ERROR: '$1' is not a KEY name (letters, digits, _)" >&2; exit 2; }
  printf '%s=%s\n' "$1" "$2" >> "$UPDATES"
}

apply_updates() {
  [ -s "$UPDATES" ] || return 0
  awk '
    FNR == NR {
      if ($0 ~ /^[[:space:]]*$/) next
      i = index($0, "="); k = substr($0, 1, i - 1)
      if (!(k in v)) order[++n] = k
      v[k] = $0
      next
    }
    {
      i = index($0, "="); k = (i > 1) ? substr($0, 1, i - 1) : ""
      if (k != "" && (k in v) && !(k in done)) { print v[k]; done[k] = 1; next }
      print
    }
    END { for (j = 1; j <= n; j++) if (!(order[j] in done)) print v[order[j]] }
  ' "$UPDATES" "$PLAIN" > "$PLAIN.new" && mv -f "$PLAIN.new" "$PLAIN" || {
    echo "ERROR: could not apply the change" >&2; exit 1; }
  awk '/^[[:space:]]*$/ { next } { k = substr($0, 1, index($0, "=") - 1); if (!(k in s)) { s[k] = 1; print "  set " k } }' "$UPDATES"
}

if [ "${1:-}" = "--set" ]; then
  shift
  [ "$#" -gt 0 ] || { echo "usage: secrets-edit --set KEY=VALUE [KEY=VALUE ...]" >&2; exit 2; }
  for kv in "$@"; do
    case "$kv" in *=*) ;; *) echo "ERROR: --set takes KEY=VALUE; nothing was changed" >&2; exit 2 ;; esac
    queue_key "${kv%%=*}" "${kv#*=}"
  done
  apply_updates
elif [ "${1:-}" = "--set-stdin" ]; then
  [ "$#" -eq 2 ] || { echo "usage: secrets-edit --set-stdin KEY  (value = first line of stdin)" >&2; exit 2; }
  # `read -r` takes the first line without its newline; a final line with no
  # newline still counts (read fails but fills the variable). An empty value
  # is refused: it would silently blank the key.
  stdin_value=""
  IFS= read -r stdin_value || true
  [ -n "$stdin_value" ] || { echo "ERROR: nothing on stdin for $2" >&2; exit 2; }
  queue_key "$2" "$stdin_value"
  unset stdin_value
  apply_updates
elif [ "${1:-}" = "--set-stdin-lines" ]; then
  [ "$#" -eq 1 ] || { echo "usage: secrets-edit --set-stdin-lines  (stdin: KEY=VALUE lines)" >&2; exit 2; }
  # cat, not a `read` loop: bash's read takes a pipe one byte per system
  # call, and a credential zip is a megabyte of base64. Neither tool sees a
  # value in its arguments. Every line is checked before anything is merged.
  cat > "$UPDATES" || { echo "ERROR: could not read stdin" >&2; exit 1; }
  bad="$(awk '
    /^[[:space:]]*$/ { next }
    { i = index($0, "="); k = substr($0, 1, i - 1)
      if (i < 2 || i == length($0) || k !~ /^[A-Za-z_][A-Za-z0-9_]*$/) { print NR; exit } }
  ' "$UPDATES")"
  [ -z "$bad" ] || { echo "ERROR: stdin line $bad is not KEY=VALUE with a value -- nothing was changed" >&2; exit 2; }
  grep -q '[^[:space:]]' "$UPDATES" || { echo "ERROR: no KEY=VALUE lines on stdin" >&2; exit 2; }
  apply_updates
else
  # Through sh, as git does it, so that EDITOR="code --wait" works. An editor
  # that failed, or was left with :cq, means "do not keep this"; its status was
  # ignored until 2026-12-27, and a truncated file went over the only copy.
  sh -c "${EDITOR:-nvim} \"\$1\"" secrets-edit "$PLAIN" || {
    echo "ERROR: the editor (${EDITOR:-nvim}) did not finish normally; nothing was changed" >&2; exit 1; }
fi

# However it came about, an empty file is never what somebody meant to keep.
grep -q '[^[:space:]]' "$PLAIN" || {
  echo "ERROR: the edited file is empty; nothing was changed" >&2; exit 1; }

POST_HASH=$(shasum -a 256 "$PLAIN" | awk '{print $1}')
if [ "$PRE_HASH" = "$POST_HASH" ] && [ -f "$SECRETS_ENC" ]; then
  echo "No changes — skipping re-encrypt."
  exit 0
fi

echo "Re-encrypting → $SECRETS_ENC..."
PUBLIC_KEY=$(age-keygen -y "$KEY_FILE")
# Into a temp file beside it, then a rename (PR #230 review): a capture now
# writes megabytes, and an interrupted in-place write left a truncated file
# that the next switch's secrets gate reads as damaged. The temp file holds
# ciphertext only; its mode follows the file it replaces.
ENC_TMP="$(mktemp "$REPO_DIR/.secrets.env.age.XXXXXX")" || { echo "ERROR: could not create a temp file in $REPO_DIR" >&2; exit 1; }
if ! age --encrypt --recipient "$PUBLIC_KEY" -o "$ENC_TMP" "$PLAIN"; then
  rm -f "$ENC_TMP"; echo "ERROR: age could not encrypt; $SECRETS_ENC is unchanged" >&2; exit 1
fi
chmod "$( [ -f "$SECRETS_ENC" ] && /usr/bin/stat -f '%Lp' "$SECRETS_ENC" 2>/dev/null || echo 644 )" "$ENC_TMP"
mv -f "$ENC_TMP" "$SECRETS_ENC" || { rm -f "$ENC_TMP"; echo "ERROR: could not replace $SECRETS_ENC" >&2; exit 1; }
echo "Done. Run 'nix-switch' to apply (or 'mcp-refresh' for MCP only)."
