#!/usr/bin/env bash
# drive-viewer-keys: the two keys behind the Drive HTML Viewer's signed links
# (2026-09-27; scripts/drive-html-viewer.gs, "SIGNED LINKS").
#
#   drive-viewer-keys [--personal|--work] status     which keys exist (never their values)
#   drive-viewer-keys [--personal|--work] generate   make the missing ones, once
#   drive-viewer-keys [--personal|--work] rotate [signing|owner|both]
#                                                    replace them (default: signing)
#   drive-viewer-keys [--personal|--work] copy signing|owner
#                                                    manual fallback only: put one
#                                                    on the clipboard for the Apps
#                                                    Script editor; it is never
#                                                    printed, and the clipboard is
#                                                    cleared after 90 s
#   drive-viewer-keys steps                          the owner's setup, in order
#
# THE TWO KEYS. The SIGNING key (DRIVE_VIEWER_SIGNING_KEY, `openssl rand -hex
# 32`) signs one file id per link; html-sidecars, artifact-url and the picker
# use it. The OWNER key (DRIVE_VIEWER_OWNER_KEY, `openssl rand -hex 24`) opens
# the every-page picker, `?view=all&k=<owner key>`, which lists file names
# from the whole Drive and hands out a signed link for each. They are
# separate so the one that ends up in every sidecar in the Drive is not the
# one that lists the Drive. The work account's names carry a _WORK suffix
# (scripts/lib/viewer-sign.sh, viewer_key_names) and are unused until
# generated.
#
# WHERE THEY LIVE. In secrets.env.age, through `secrets-edit --set-stdin`, so a
# value never reaches argv (which every process of this user can read through
# ps) and never a file of its own; and in the Apps Script project itself,
# which `drive-viewer-deploy --redeploy` reaches: it renders both keys into a
# generated Keys.gs in its local staging directory for the one `clasp push`
# and deletes it after, because clasp has no command for script properties,
# the Apps Script API has no endpoint for them, and `clasp run` needs the
# project bound to a GCP project of the owner's own (since 2026-09-27; before
# that the owner pasted both into Project Settings > Script properties, and a
# property pasted that way is still read when no rendered key is there). The
# same redeploy proves by effect that the pushed key is the stored one (a
# signed link served, an unsigned one refused) and only then records signing
# as live. `copy` stays for pasting a key by hand; nothing requires it.
#
# ROTATION. A new signing key invalidates every link signed with the old one
# the moment `drive-viewer-deploy --redeploy` deploys it (a rendered key beats
# a stale script property). The next html-sidecars run (every
# nix-switch, or `html-sidecars --apply`) rewrites every sidecar whose link it
# recognises; `artifacts-reconcile --apply` and the SessionEnd hook write new
# ones signed with the new key. A rotated owner key only changes the picker
# link (`artifact-url --picker`).
#
# NEVER PRINTS A KEY. Output names keys and states, never a value; the
# clipboard is the only place a value leaves this script. Exit 0 on success,
# 1 when a step failed or is still missing, 2 on a usage error.
set -uo pipefail

HERE="$(cd "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")" && pwd)"
_LIBDIR="$HERE/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/viewer-sign.sh
. "$_LIBDIR/viewer-sign.sh"
LIBDIR="$_LIBDIR"
unset _LIBDIR
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:$PATH"
sc_load_paths

SECRETS_EDIT="${DRIVE_VIEWER_SECRETS_EDIT:-}"
if [ -z "$SECRETS_EDIT" ]; then
  for c in "$HERE/secrets-edit.sh" "$HOME/.local/bin/secrets-edit" "${SC_SYSTEM_REPO:-}/scripts/secrets-edit.sh"; do
    [ -f "$c" ] && { SECRETS_EDIT="$c"; break; }
  done
fi

kind=""
while [ $# -gt 0 ]; do
  case "$1" in
    --personal) kind=personal; shift ;;
    --work)     kind=work; shift ;;
    -h|--help)  awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) break ;;
  esac
done
cmd="${1:-status}"; [ $# -gt 0 ] && shift
if [ -z "$kind" ]; then
  kind="$(sc_account_kind "${SC_DRIVE_ACCOUNT:-}")"
fi
read -r SIGN_NAME OWNER_NAME <<< "$(viewer_key_names "$kind")"

say() { printf '%s\n' "$*"; }

# get <NAME>: the stored value, into the variable GOT (never printed).
get() {
  GOT=""
  # shellcheck source=lib/secrets.sh
  [ -f "$LIBDIR/secrets.sh" ] && . "$LIBDIR/secrets.sh"
  declare -F secrets_get >/dev/null 2>&1 || return 1
  GOT="$(secrets_get "$1" 2>/dev/null || true)"
}

# store <NAME> <hex bytes>: a fresh key, generated and stored without ever
# being an argument of any process.
store() {
  local name="$1" bytes="$2" v
  [ -n "$SECRETS_EDIT" ] || { say "   secrets-edit not found -- cannot store $name"; return 1; }
  v="$(openssl rand -hex "$bytes")" || { say "   openssl rand failed"; return 1; }
  viewer_key_ok "$v" || { v=""; say "   openssl rand gave a value of the wrong shape"; return 1; }
  if printf '%s\n' "$v" | bash "$SECRETS_EDIT" --set-stdin "$name" >/dev/null 2>&1; then
    v=""
    get "$name"
    if viewer_key_ok "$GOT"; then GOT=""; say "   $name: generated and stored in secrets.env.age"; return 0; fi
    GOT=""
  fi
  v=""
  say "   $name: could not be stored (secrets-edit failed)"
  return 1
}

state_of() {   # state_of <NAME> -> present | malformed | absent
  get "$1"
  if [ -z "$GOT" ]; then printf absent
  elif viewer_key_ok "$GOT"; then printf present
  else printf malformed
  fi
  GOT=""
}

steps() {
  cat <<STEPS
The owner's setup for signed links ($kind account), in order:
  1. drive-viewer-deploy --login --$kind
       once per Mac: the browser consent for clasp, signed in as this account
       (the one human step; everything below a session can run)
  2. drive-viewer-keys --$kind generate
       makes $SIGN_NAME and $OWNER_NAME and stores them in secrets.env.age
  3. drive-viewer-deploy --$kind --redeploy
       retires every web-app deployment but the stored one, pushes the viewer
       with signing on and both keys rendered into the push (Keys.gs, deleted
       after it), proves an unsigned link is refused and a signed one served,
       and records that for html-sidecars and pending
  4. nix-switch   (or: html-sidecars --apply)
       writes the signed sidecars and rewrites the old unsigned ones
  5. git add secrets.env.age && git commit, so the other Mac signs with the
     same key

No paste in the Apps Script editor is needed: the redeploy delivers the keys,
and a rotation is rotate + step 3 + step 4. \`copy signing|owner\` remains for
pasting a key into Project Settings > Script properties by hand; a pasted
property is used only when no rendered key is there. Universal Clipboard may
send a copied key to the iPhone or iPad, and a clipboard-history app keeps
its own copy. Links are withdrawn one at a time through the
DRIVE_VIEWER_REVOKED_IDS script property (file ids, any separator); rotate
revokes them all.
STEPS
}

case "$cmd" in
  status)
    s="$(state_of "$SIGN_NAME")"; o="$(state_of "$OWNER_NAME")"
    say "drive-viewer-keys ($kind): $SIGN_NAME $s, $OWNER_NAME $o"
    [ "$s" = present ] && [ "$o" = present ] && exit 0
    say "  next: drive-viewer-keys --$kind generate   (drive-viewer-keys steps for the rest)"
    exit 1 ;;
  generate)
    rc=0; made=0
    for pair in "$SIGN_NAME:32" "$OWNER_NAME:24"; do
      name="${pair%%:*}"; st="$(state_of "$name")"
      case "$st" in
        present) say "   $name: already there -- left alone (rotate replaces it)" ;;
        malformed) say "   $name: present but not a key of the accepted shape -- rotate replaces it"; rc=1 ;;
        *) if store "$name" "${pair##*:}"; then made=$((made + 1)); else rc=1; fi ;;
      esac
    done
    if [ "$made" -gt 0 ]; then
      say ""; say "Next, push them with the viewer (no paste in the editor):"
      say "  drive-viewer-deploy --$kind --redeploy   -- 'drive-viewer-keys steps' has the whole list"
    fi
    exit "$rc" ;;
  rotate)
    which="${1:-signing}"; rc=0
    case "$which" in
      signing) list="$SIGN_NAME:32" ;;
      owner)   list="$OWNER_NAME:24" ;;
      both)    list="$SIGN_NAME:32 $OWNER_NAME:24" ;;
      *) say "drive-viewer-keys: rotate signing|owner|both, not '$which'" >&2; exit 2 ;;
    esac
    for pair in $list; do store "${pair%%:*}" "${pair##*:}" || rc=1; done
    say ""
    say "Every link signed with the old key stops working once the redeploy deploys the new one:"
    say "  drive-viewer-deploy --$kind --redeploy   (pushes the new key, proves it and records it)"
    say "  html-sidecars --apply                    (rewrites every sidecar it recognises)"
    exit "$rc" ;;
  copy)
    which="${1:-}"
    case "$which" in
      signing) name="$SIGN_NAME"; prop=DRIVE_VIEWER_SIGNING_KEY ;;
      owner)   name="$OWNER_NAME"; prop=DRIVE_VIEWER_OWNER_KEY ;;
      *) say "drive-viewer-keys: copy signing|owner" >&2; exit 2 ;;
    esac
    # The clipboard tools are seams, so a test never touches the real one.
    PBCOPY="${DRIVE_VIEWER_PBCOPY:-pbcopy}"; PBPASTE="${DRIVE_VIEWER_PBPASTE:-pbpaste}"
    command -v "$PBCOPY" >/dev/null 2>&1 || { say "drive-viewer-keys: pbcopy is not available here"; exit 1; }
    get "$name"
    if ! viewer_key_ok "$GOT"; then GOT=""; say "drive-viewer-keys: $name is not in secrets.env.age -- drive-viewer-keys --$kind generate first"; exit 1; fi
    printf '%s' "$GOT" | "$PBCOPY" || { GOT=""; say "drive-viewer-keys: pbcopy failed"; exit 1; }
    # Cleared after 90 s, but only if it still holds this value: a clipboard
    # the owner has since used for something else is left alone. The value
    # stays in this detached subshell's memory until then, never on disk.
    ( sleep "${DRIVE_VIEWER_CLIP_SECS:-90}"
      [ "$("$PBPASTE" 2>/dev/null)" = "$GOT" ] && printf '' | "$PBCOPY" ) >/dev/null 2>&1 </dev/null &
    disown 2>/dev/null || true
    GOT=""
    say "drive-viewer-keys: $name is on the clipboard (not shown; cleared in ${DRIVE_VIEWER_CLIP_SECS:-90} s)."
    # The viewer reads one property name whichever account it serves
    # (drive-html-viewer.gs, SIGNING_KEY_PROP); only the secrets carry _WORK.
    say "  Paste it as the value of the script property named $prop (only needed by hand:"
    say "  drive-viewer-deploy --$kind --redeploy pushes it without a paste):"
    say "  script.google.com > Drive HTML Viewer > Project Settings > Script properties."
    exit 0 ;;
  steps) steps; exit 0 ;;
  *) say "drive-viewer-keys: unknown command '$cmd' (see --help)" >&2; exit 2 ;;
esac
