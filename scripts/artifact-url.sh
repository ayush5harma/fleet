#!/usr/bin/env bash
# Shareable URL for an artifact exported to this host's Drive artifacts tree.
#
# Drive will not render an .html — opening one shows source or downloads it —
# so scripts/drive-html-viewer.gs (an Apps Script web app, deployed once per
# Google account) does the rendering. This helper composes its links:
#
#   artifact-url                the index URL, the every-page picker URL
#                               (?view=all), and the 10 newest artifacts
#   artifact-url <file>         one artifact's URL; <file> may be an absolute
#                               path, a path relative to the artifacts root
#                               (project/x.html), or a bare filename (searched)
#   artifact-url <path in Drive>  any .html/.md in EITHER account's My Drive,
#                               outside the artifacts root too (2026-09-19:
#                               the master plan in the personal Drive's
#                               [01] Personal/[06] Plans). The link is the
#                               viewer's `?path=/<from My Drive>` form, and it
#                               goes through the viewer of the account the
#                               FILE lives in, whichever Mac asks: a viewer
#                               can only read its own account's Drive.
#
# The viewer base URL is per Google account and comes from secrets.env.age:
#   DRIVE_VIEWER_URL_WORK       the declared work account's /exec URL
#   DRIVE_VIEWER_URL_PERSONAL   any other account's /exec URL
# (env DRIVE_VIEWER_URL overrides both). Deploy the web app once per account —
# steps in drive-html-viewer.gs's header — then store the URL via secrets-edit.
# The /exec URL is a capability (anyone holding it can request renders of the
# artifacts tree), which is why it lives in secrets and not in paths.env.
#
# SIGNED LINKS (2026-09-27). Once the account has a signing key in secrets
# (drive-viewer-keys generate), every link is the viewer's signed form,
# "<exec>?id=<Drive file id>&s=<signature>" (scripts/lib/viewer-sign.sh),
# because the signed viewer refuses ?path= and unsigned ?id= to anyone it
# cannot name. The id is the file's com.google.drivefs.item-id#S xattr, so:
#   exit 3  the file has no Drive id yet (just copied, not synced): no link;
#           artifacts-reconcile writes it on a later switch
#   exit 4  a Markdown file: the signed viewer serves only .html
# A signed link also works on a viewer not yet redeployed with signing (it
# ignores &s=), so links can be signed as soon as the key exists.
#   artifact-url --picker [hours]  the every-page picker, "?view=all&t=<owner
#                               token>": a token minted from the owner key,
#                               good for <hours> (default 12, at most 168),
#                               so the key itself never lands in a URL,
#                               browser history or a tab listing. Printed only
#                               when asked for by name, and for the owner:
#                               an agent must not run it, since its output
#                               would land in a transcript the archive keeps.

set -uo pipefail
PICKER=0 PICKER_HOURS=12
if [ "${1:-}" = --picker ]; then
  PICKER=1; shift
  if [ -n "${1:-}" ]; then
    [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 168 ] \
      || { echo "artifact-url: --picker takes hours, 1 to 168" >&2; exit 2; }
    PICKER_HOURS="$1"; shift
  fi
fi

# Deployed as a symlink into the scripts store tree, so lib/ resolves off the
# link target; a repo checkout resolves via dirname alone. _LIBDIR is NOT
# unset here: the secrets probe below needs it, and only then.
_LIBDIR="$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
[ -f "$_LIBDIR/paths.sh" ] && . "$_LIBDIR/paths.sh"

sc_load_paths

root="${SC_ARTIFACTS_DIR:-}"
# The account whose viewer renders the link: this host's own, unless the file
# asked about lives in the other account's My Drive (below).
acct="${SC_DRIVE_ACCOUNT:-}"
# A file outside the artifacts root but inside a My Drive: resolved to its
# path from that My Drive's root and to the account named by the mount it
# sits in. Parsing the path the caller handed over is not discovering an
# account (the glob "One Google account per machine" forbids); it only reads
# which mount the file already is in.
abs_rel="" resolved=""
if [ "$#" -gt 0 ] && [ -f "$1" ]; then
  resolved="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)/$(basename "$1")"
  _abs="$resolved"
  case "$_abs" in
    "${root:-/nonexistent}"/*) ;;
    */Library/CloudStorage/GoogleDrive-*/"My Drive"/*)
      _rest="${_abs#*/Library/CloudStorage/GoogleDrive-}"
      acct="${_rest%%/*}"
      abs_rel="/${_rest#*/My Drive/}"
      ;;
  esac
  unset _abs _rest
fi

if [ -z "$abs_rel" ] && { [ -z "$root" ] || [ ! -d "$root" ]; }; then
  echo "artifact-url: artifacts root not present (SC_ARTIFACTS_DIR='${root:-unset}' — is this host's Drive mounted?)" >&2
  exit 1
fi

command -v jq >/dev/null 2>&1 || { echo "artifact-url: jq not found on PATH" >&2; exit 1; }

base="${DRIVE_VIEWER_URL:-}"
if [ -z "$base" ]; then
  # Sourced only on this path: it decrypts secrets.env.age, which every other
  # invocation has no business doing.
  # shellcheck disable=SC1091
  [ -f "$_LIBDIR/secrets.sh" ] && . "$_LIBDIR/secrets.sh"
  case "$(sc_account_kind "$acct")" in
    work) key="DRIVE_VIEWER_URL_WORK" ;;
    *)    key="DRIVE_VIEWER_URL_PERSONAL" ;;
  esac
  if declare -F secrets_get >/dev/null 2>&1; then
    base=$(secrets_get "$key" 2>/dev/null || true)
  fi
  if [ -z "$base" ]; then
    {
      echo "artifact-url: no viewer URL for this account ($key not in secrets.env.age)."
      # No apostrophe in the fallback text: inside "${var:-word}" bash parses
      # a single quote as QUOTING even within double quotes, and the rest of
      # the file gets swallowed ("unexpected EOF looking for matching quote").
      echo "  One-time setup for ${acct:-this account}:  drive-viewer-deploy"
      echo "  (deploys scripts/drive-html-viewer.gs through clasp and stores $key)"
    } >&2
    exit 1
  fi
fi

enc() { jq -rn --arg s "$1" '$s|@uri'; }

# The signing key, when this account has one (see SIGNED LINKS above). The
# override is for tests; the value is never printed.
# shellcheck disable=SC1091
[ -f "$_LIBDIR/viewer-sign.sh" ] && . "$_LIBDIR/viewer-sign.sh"
kind="$(sc_account_kind "$acct")"
signkey="" ownerkey=""
if declare -F viewer_key_names >/dev/null 2>&1; then
  read -r _sname _oname <<< "$(viewer_key_names "$kind")"
  signkey="${DRIVE_VIEWER_SIGNING_KEY_OVERRIDE:-}"
  ownerkey="${DRIVE_VIEWER_OWNER_KEY_OVERRIDE:-}"
  if [ -z "$signkey" ] || { [ "$PICKER" -eq 1 ] && [ -z "$ownerkey" ]; }; then
    # shellcheck disable=SC1091
    [ -f "$_LIBDIR/secrets.sh" ] && . "$_LIBDIR/secrets.sh"
    if declare -F secrets_get >/dev/null 2>&1; then
      [ -n "$signkey" ] || signkey="$(secrets_get "$_sname" 2>/dev/null || true)"
      [ "$PICKER" -eq 0 ] || [ -n "$ownerkey" ] || ownerkey="$(secrets_get "$_oname" 2>/dev/null || true)"
    fi
  fi
  viewer_key_ok "$signkey" || signkey=""
  viewer_key_ok "$ownerkey" || ownerkey=""
  unset _sname _oname
fi

if [ "$PICKER" -eq 1 ]; then
  if [ -n "$ownerkey" ]; then
    tok="$(viewer_owner_token "$ownerkey" "$(( $(/bin/date +%s) + PICKER_HOURS * 3600 ))")" \
      || { ownerkey=""; echo "artifact-url: could not mint an owner token" >&2; exit 1; }
    ownerkey=""
    printf '%s?view=all&t=%s\n' "$base" "$tok"
    echo "artifact-url: the link opens the picker for ${PICKER_HOURS} h" >&2
  else
    echo "artifact-url: no owner key for this account; the picker opens only for an owner Google names:" >&2
    printf '%s?view=all\n' "$base"
  fi
  exit 0
fi

# link_for <file> <path for ?path=>: the file's link, or an exit status that
# says why there is none (3: no Drive id yet, 4: Markdown under signing).
link_for() {
  local f="$1" p="$2" id
  if [ -z "$signkey" ]; then
    printf '%s?path=%s\n' "$base" "$(enc "$p")"; return 0
  fi
  case "$f" in
    *.[hH][tT][mM][lL]|*.[hH][tT][mM]) ;;
    *) return 4 ;;
  esac
  id="$(/usr/bin/xattr -p 'com.google.drivefs.item-id#S' "$f" 2>/dev/null || true)"
  [[ "$id" =~ ^[A-Za-z0-9_-]{10,200}$ ]] || return 3
  viewer_signed_url "$base" "$signkey" "$id" && echo
}
why() {   # why <status> <what>: one line on stderr for a link that cannot be made
  case "$1" in
    3) echo "artifact-url: $2 has no Drive id yet (not synced); its signed link comes on a later run" >&2 ;;
    4) echo "artifact-url: $2 is not .html; the signed viewer serves only pages" >&2 ;;
  esac
}

if [ "$#" -eq 0 ]; then
  if [ -n "$signkey" ]; then
    # Both need the owner key under signing, which is a secret of its own.
    echo "index and all pages: artifact-url --picker (a link good for 12 h, minted from the owner key)"
  else
    echo "index: $base"
    # Every .html in the account's Drive in one drop-down (owner only; the
    # viewer's ?view=all, 2026-09-27).
    echo "all pages: $base?view=all"
  fi
  echo
  # Newest 10 exported artifacts by mtime. Metadata only — never reads bytes,
  # so an iCloud/Drive-evicted file lists fine.
  find "$root" -type f \( -name '*.html' -o -name '*.md' \) -print0 2>/dev/null \
    | xargs -0 /usr/bin/stat -f '%m|%N' 2>/dev/null | sort -t'|' -rn | head -10 \
    | while IFS='|' read -r _ f; do
        rel="${f#"$root"/}"
        l="$(link_for "$f" "$rel")"; rc=$?
        case "$rc" in
          0) printf '%s\n  %s\n' "$rel" "$l" ;;
          3) printf '%s\n  (no Drive id yet)\n' "$rel" ;;
          *) printf '%s\n  (not served by the signed viewer)\n' "$rel" ;;
        esac
      done
  exit 0
fi

if [ -n "$abs_rel" ]; then
  link_for "$resolved" "$abs_rel"; rc=$?
  why "$rc" "$1"; exit "$rc"
fi

arg="$1"
rel=""
if [ -f "$arg" ]; then
  # Through the resolved path, so ~/Artifacts/x.html (the Finder anchor, a
  # symlink to the root) counts as under the root.
  case "$resolved" in
    "$root"/*) rel="${resolved#"$root"/}" ;;
    *) echo "artifact-url: $arg is not under the artifacts root ($root)" >&2; exit 1 ;;
  esac
elif [ -f "$root/$arg" ]; then
  rel="$arg"
else
  match=$(find "$root" -type f -name "$arg" -print 2>/dev/null | head -1)
  [ -n "$match" ] && rel="${match#"$root"/}"
fi
if [ -z "$rel" ]; then
  echo "artifact-url: no artifact matching '$arg' under $root" >&2
  exit 1
fi
link_for "$root/$rel" "$rel"; rc=$?
why "$rc" "$rel"
exit "$rc"
