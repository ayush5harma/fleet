#!/usr/bin/env bash
# Signed links for the Drive HTML Viewer (scripts/drive-html-viewer.gs), the
# shell half. Source via:  . "$(dirname "$0")/lib/viewer-sign.sh"
#
# WHY SIGNED. The personal viewer stays "anyone with the link" (the owner's
# decision, 2026-09-27), and an anonymous viewer that answered ?id=<any id>
# let one leaked link read every file in the account. A signed link names ONE
# file: `<exec>?id=<fileId>&s=<sig>`, where
#
#   sig = base64url( HMAC-SHA256(key, "v1:" + fileId) ), first 22 characters
#
# (132 bits). The viewer recomputes it with Utilities.computeHmacSha256Signature
# from the key drive-viewer-deploy rendered into its push (or, failing that,
# a script property of the same name) and serves nothing else to an
# anonymous visitor. test/drive-viewer/ holds the two implementations to the
# same vectors, and this one to RFC 4231.
#
# WHY HMAC IS SPELLED OUT HERE. `openssl dgst -hmac <key>` and
# `openssl mac -macopt key:<key>` both take the key on the command line, which
# every process of this user can read through ps (the GitHub MCP token leaked
# exactly that way, .claude/rules/claude-code.md 2026-09-07). So the two
# SHA-256 passes of RFC 2104 are run here with the key only ever inside this
# shell: the padded, XORed key blocks are written by bash's printf BUILTIN
# (never an exec) into openssl's stdin.
#
# KEY SHAPE. drive-viewer-keys generates `openssl rand -hex 32`: 64 ASCII
# characters, exactly SHA-256's block size, so the key is used as is (RFC
# 2104's hash-the-long-key step never applies). viewer_sig accepts only
# [A-Za-z0-9_-]{32,64}: one byte per character, and nothing printf could read
# as a format directive.

VIEWER_SIG_VERSION=v1
VIEWER_SIG_CHARS=22

# _viewer_pad <key> <byte>: the key XOR byte, zero-padded to 64 bytes, as a
# printf format of \xHH escapes (no %, so it is safe as a format string).
_viewer_pad() {
  local key="$1" x="$2" i c out="" n=${#1}
  for ((i = 0; i < 64; i++)); do
    if [ "$i" -lt "$n" ]; then printf -v c '%d' "'${key:i:1}"; else c=0; fi
    printf -v c '\\x%02x' $(( c ^ x ))
    out+="$c"
  done
  printf '%s' "$out"
}

# _viewer_hmac_hex <key> <message>: HMAC-SHA256 as lowercase hex. The key must
# be at most 64 single-byte characters (the caller checks); -v stops od
# collapsing repeated lines into "*".
_viewer_hmac_hex() {
  local ipad opad inner
  ipad="$(_viewer_pad "$1" 54)"   # 0x36
  opad="$(_viewer_pad "$1" 92)"   # 0x5c
  # shellcheck disable=SC2059  # the formats are \xHH escapes built above
  inner="$( { printf "$ipad"; printf '%s' "$2"; } | openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n')"
  [ ${#inner} -eq 64 ] || return 1
  # shellcheck disable=SC2059
  { printf "$opad"; printf "$(printf '%s' "$inner" | sed 's/../\\x&/g')"; } \
    | openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n'
}

# viewer_key_ok <key>: the shape a signing or owner key must have.
viewer_key_ok() { [[ "${1:-}" =~ ^[A-Za-z0-9_-]{32,64}$ ]]; }

# _viewer_b64_22 <key> <message>: base64url(HMAC-SHA256), first 22 characters.
_viewer_b64_22() {
  local hex b64
  hex="$(_viewer_hmac_hex "$1" "$2")" || return 1
  [ ${#hex} -eq 64 ] || return 1
  # shellcheck disable=SC2059
  b64="$(printf "$(printf '%s' "$hex" | sed 's/../\\x&/g')" | openssl enc -base64 -A | tr '+/' '-_')"
  [ ${#b64} -ge "$VIEWER_SIG_CHARS" ] || return 1
  printf '%s' "${b64:0:$VIEWER_SIG_CHARS}"
}

# viewer_sig <key> <fileId>: the 22-character signature, or exit 1 (and
# nothing printed) for a key or id of the wrong shape.
viewer_sig() {
  local key="${1:-}" id="${2:-}"
  viewer_key_ok "$key" || return 1
  [[ "$id" =~ ^[A-Za-z0-9_-]{10,200}$ ]] || return 1
  _viewer_b64_22 "$key" "$VIEWER_SIG_VERSION:$id"
}

# viewer_owner_token <owner key> <expiry, epoch seconds>: the picker's
# "?t=" value, "<expiry>.<sig>" with sig over "pk1:<expiry>" (the viewer's
# ownerTokenOk_; it refuses one more than seven days ahead). The owner key
# itself never goes into a URL: a URL lands in browser history and in any
# tab listing an agent reads (the security review of 2026-09-27).
viewer_owner_token() {
  local key="${1:-}" exp="${2:-}" s
  viewer_key_ok "$key" || return 1
  [[ "$exp" =~ ^[0-9]{10}$ ]] || return 1
  s="$(_viewer_b64_22 "$key" "pk1:$exp")" || return 1
  printf '%s.%s' "$exp" "$s"
}

# viewer_signed_url <exec URL> <key> <fileId>: the whole link.
viewer_signed_url() {
  local s
  s="$(viewer_sig "$2" "$3")" || return 1
  printf '%s?id=%s&s=%s' "$1" "$3" "$s"
}

# viewer_key_names <personal|work>: the two secret names for an account, as
# "<signing> <owner>". The personal names are the ones the owner chose; the
# work account's carry a suffix and are unused until someone generates them.
viewer_key_names() {
  case "${1:-}" in
    work) printf 'DRIVE_VIEWER_SIGNING_KEY_WORK DRIVE_VIEWER_OWNER_KEY_WORK' ;;
    *)    printf 'DRIVE_VIEWER_SIGNING_KEY DRIVE_VIEWER_OWNER_KEY' ;;
  esac
}
