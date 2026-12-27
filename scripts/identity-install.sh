#!/usr/bin/env bash
# identity-install [--check] [SRC]: put each identity app this Mac declares
# (sc.identities; built by hosts/common/identity-apps.nix) in
# /Applications/Fleet, signed with this Mac's local identity.
#
#   identity-install           install or update what changed; say what was done
#   identity-install --check   change nothing; a line per app, exit 1 when one
#                              is missing, out of date or not signed by this Mac
#
# SRC is the built apps' folder; without it, SC_IDENTITIES_SRC of paths.env.
# A switch runs this as the user (hosts/common/home/activation.nix), because
# the signing key is in the login keychain.
#
# WHY A COPY, AND WHY SIGNED HERE. macOS privacy keeps a grant under the app's
# bundle id together with its signature's requirement. The Nix store cannot
# hold that signature: a build has no keychain, and an ad hoc one has the
# cdhash as its requirement, so every rebuild would orphan the grants
# (scripts/lib/local-codesign.sh, measured 2026-09-26). The local identity
# gives `identifier "<bundle id>" and certificate leaf = H"..."`, the same for
# every build, so a grant made once holds.
#
# NEVER AD HOC, AND NEVER SILENTLY. Without the identity (a locked keychain,
# a session over ssh, a dialog nobody answered) nothing is installed and what
# was there stays as it was, with a WARNING line saying so. An app that got
# an ad hoc signature would take grants that die with the next build.
#
# AN INSTALLED APP WHOSE CONTENT DID NOT CHANGE IS NOT TOUCHED. Each built app
# carries Contents/Resources/build-digest, a digest of its own files; where
# the installed copy carries the same one and still verifies under this Mac's
# identity, nothing is copied or signed. So most switches do nothing here.
#
# AN APP THAT IS REPLACED IS MOVED ASIDE, NOT DELETED. The tmux server may be
# running inside the old copy and is never restarted from here. The old
# bundle goes to <root>/.replaced/, where the running process keeps its file
# and, having the same bundle id and certificate, the requirement its grants
# were made under (NOT MEASURED: that macOS goes on honouring a grant for a
# process whose bundle moved). A copy there is removed once the Mac has
# restarted since: nothing can still run from it. The same for an app whose
# identity was renamed or taken out of sc.identities.
#
# SIGNED WITH THE HARDENED RUNTIME, so that the loader ignores DYLD_* for the
# app itself (helpers/identity-host.c removes them for what it hosts).
#
# WHEN THE CERTIFICATE IS NOT THE ONE THE OLD COPY HAD (this Mac's signing
# identity was made again, or the old copy was not ours), the new app has
# another requirement, and macOS kept the grants under the old one: the rows
# still say allowed and every read is refused. That is said in so many words,
# and what the scripts remembered about the app's grants is forgotten.
#
# THE FOLDER MUST BE THE USER'S OWN. A link, or a folder another user owns,
# could be made to hold a different app under the same name; nothing is
# installed there.
#
# Exit: 0 everything declared is installed and current (or signing is
# deferred to bootstrap's second switch, which is by design); 75 something
# could not be signed and was left as it was; 1 a copy or move failed.
#
# Seams for test/identities (HOME is the other; the LCS_* ones of
# scripts/lib/local-codesign.sh apply): SC_IDENTITIES_SRC, SC_IDENTITY_APP_ROOT,
# IDENTITY_LSREGISTER (the LaunchServices tool, empty for none),
# IDENTITY_BOOT_EPOCH (when this Mac last started).
set -uo pipefail

check=0; src_arg=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help)
      echo "Usage: identity-install [--check] [SRC]"
      echo "  Installs the identity apps this Mac declares into /Applications/Fleet, signed"
      echo "  with this Mac's local identity. --check changes nothing and exits 1 when one"
      echo "  is missing or out of date."
      exit 0 ;;
    --check) check=1 ;;
    -*) echo "identity-install: unknown argument: $1" >&2; exit 2 ;;
    *) [ -z "$src_arg" ] || { echo "identity-install: one source folder at most" >&2; exit 2; }
       src_arg="$1" ;;
  esac
  shift
done

_SCRIPTDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
_LIBDIR="$_SCRIPTDIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/local-codesign.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/identity.sh"
unset _LIBDIR

# shellcheck disable=SC2034  # read by sc_identities_src (lib/identity.sh)
[ -z "$src_arg" ] || SC_IDENTITIES_SRC="$src_arg"
SRC="$(sc_identities_src)"
ROOT="$(sc_identity_root)"
ASIDE="$ROOT/.replaced"
LSREGISTER="${IDENTITY_LSREGISTER-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
TAB="$(printf '\t')"
STATE="$(sc_identity_state_dir)"

say() { printf '  %s\n' "$*"; }

if [ -z "$SRC" ] || [ ! -r "$SRC/identities.tsv" ]; then
  say "Identity apps: none declared on this Mac (sc.features.identities is off)"
  exit 0
fi

if [ -L "$ROOT" ]; then
  say "WARNING: Identity apps: $ROOT is a link -- nothing installed: whoever controls where it leads could put another app under the same name and grants"
  exit 1
fi
if [ -e "$ROOT" ] && { [ ! -d "$ROOT" ] || [ ! -O "$ROOT" ]; }; then
  say "WARNING: Identity apps: $ROOT is not a folder, or belongs to another user -- nothing installed: an app there could be swapped for another under the same name and grants"
  exit 1
fi

# LaunchServices is told where an app is (so System Settings finds its name
# and icon by bundle id) and that a copy moved aside is not one to offer.
ls_register() {   # ls_register <-f|-u> <app>
  [ -n "$LSREGISTER" ] && [ -x "$LSREGISTER" ] || return 0
  "$LSREGISTER" "$1" "$2" >/dev/null 2>&1 || true
}

# The identity is looked up once, and only when something needs it: a Mac
# where every app is current never asks the keychain to make one.
sha1=""; sha1_asked=0
have_identity() {
  [ "$sha1_asked" = 1 ] || { sha1_asked=1; lcs_sandbox_ok >/dev/null 2>&1 && sha1="$(lcs_identity_sha1)"; }
  [ -n "$sha1" ]
}

# current <built app> <installed app> <bundle id>
current() {
  [ -d "$2" ] || return 1
  cmp -s "$1/Contents/Resources/build-digest" "$2/Contents/Resources/build-digest" || return 1
  have_identity && lcs_signed_with "$2" "$3" "$sha1"
}

# aside <app>: out of the way without deleting it, for a process that may
# still run from it. The name starts with when, which is what the clean-up
# below reads.
ASIDE_TO=""
aside() {
  ASIDE_TO="$ASIDE/$(/bin/date +%s).$$.$(basename "$1")"
  mkdir -p "$ASIDE" || return 1
  mv "$1" "$ASIDE_TO" || return 1
  ls_register -u "$ASIDE_TO"
}

# req_of <app>: the requirement its signature gives it, which is what macOS
# keeps a grant under beside the bundle id. Nothing for an app with none.
req_of() {
  local out line
  out="$("$LCS_CODESIGN" -d -r- "$1" 2>/dev/null)" || return 0
  while IFS= read -r line; do
    case "$line" in "designated => "*) printf '%s\n' "$line"; return 0 ;; esac
  done <<EOF
$out
EOF
  return 0
}

# forget <key>: what the scripts remembered about an app that is no longer
# the one it was remembered of (lib/identity.sh writes these).
forget() {   # forget <key> [grants]
  rm -f "$STATE/$1.runs" "$STATE/$1.unusable" 2>/dev/null
  [ "${2:-}" = grants ] || return 0
  rm -f "$STATE/$1.granted" "$STATE/$1.folders" 2>/dev/null
  [ "$1" != claude ] || rm -f "$STATE/claude-ready" 2>/dev/null
  return 0
}

rc=0; stale=0; n=0; same=0; names=""; keys=""
rows="$(cat "$SRC/identities.tsv")"
while IFS="$TAB" read -r key id _ name; do
  [ -n "$key" ] && [ -n "$id" ] && [ -n "$name" ] || continue
  n=$((n + 1)); names="$names$name.app$TAB"; keys="$keys $key"
  built="$SRC/Applications/$name.app"
  app="$ROOT/$name.app"
  if current "$built" "$app" "$id"; then
    # A switch that changes nothing says so in one line, below.
    same=$((same + 1))
    [ "$check" = 0 ] || say "$name: installed and current"
    continue
  fi
  if [ "$check" = 1 ]; then
    stale=1
    if [ -d "$app" ]; then say "$name: installed, but not the current build or not signed by this Mac"
    else say "$name: not installed"
    fi
    continue
  fi
  [ -d "$built" ] || { say "WARNING: Identity app $name: $built is not there -- skipped"; rc=1; continue; }

  # A fresh Mac's first switch: bootstrap's second switch signs, once the
  # keys are usable, so no keychain dialog can hold this one.
  if lcs_deferred; then
    say "Identity apps: signing is deferred to bootstrap's second switch -- skipped"
    exit 0
  fi
  if [ -z "$sha1" ]; then
    sha1="$(lcs_ensure_identity)"; sha1_asked=1
  fi
  if [ -z "$sha1" ]; then
    say "WARNING: Identity apps: no local signing identity (a locked keychain, or a session over ssh?) -- nothing installed; what was there stays. An ad hoc app would lose its grants at the next build."
    exit 75
  fi

  mkdir -p "$ROOT" || { say "WARNING: Identity app $name: cannot create $ROOT"; exit 1; }
  # Staged under its own name: codesign and its heads-up line name the bundle
  # they are given, and the folder beside it is on the same volume for the
  # rename below.
  staging="$ROOT/.staging.$$"
  stage="$staging/$name.app"
  rm -rf "$staging"
  # The store's files are read-only, and a signature is written into the bundle.
  if ! { mkdir -p "$staging" && /usr/bin/ditto "$built" "$stage" && chmod -R u+w "$stage"; }; then
    rm -rf "$staging"; say "WARNING: Identity app $name: could not copy it into $ROOT"; rc=1; continue
  fi
  lcs_sign "$stage" "$id" "$sha1" --options runtime
  sign_rc=$?
  if [ "$sign_rc" -eq 0 ] && ! lcs_signed_with "$stage" "$id" "$sha1"; then sign_rc=1; fi
  if [ "$sign_rc" -ne 0 ]; then
    rm -rf "$staging"
    case "$sign_rc" in
      75) say "Identity apps: signing is deferred to bootstrap's second switch -- skipped"; exit 0 ;;
      # One unanswered dialog is enough: the other apps would wait as long each.
      124) say "WARNING: Identity app $name: signing waited on a keychain dialog nobody answered -- nothing installed; the next switch tries again"; exit 75 ;;
      *) say "WARNING: Identity app $name: signing with this Mac's identity failed -- not installed; what was there stays"; [ "$rc" = 1 ] || rc=75; continue ;;
    esac
  fi
  was=0; old_req=""
  if [ -d "$app" ]; then
    was=1; old_req="$(req_of "$app")"
    aside "$app" || { rm -rf "$staging"; say "WARNING: Identity app $name: could not move the old copy aside"; rc=1; continue; }
  fi
  if ! mv "$stage" "$app"; then
    rm -rf "$staging"
    # Not left without an app: the copy that was moved aside goes back.
    if [ "$was" = 1 ] && [ ! -e "$app" ] && mv "$ASIDE_TO" "$app"; then
      ls_register -f "$app"
      say "WARNING: Identity app $name: could not move the new copy into place -- the copy that was there is back in place"
    else
      say "WARNING: Identity app $name: could not move the new copy into place$([ "$was" = 0 ] || echo "; the copy that was there is in $ASIDE")"
    fi
    rc=1; continue
  fi
  rmdir "$staging" 2>/dev/null || true
  ls_register -f "$app"
  if [ "$was" = 1 ] && [ -n "$old_req" ] && [ "$old_req" = "$(req_of "$app")" ]; then
    forget "$key"
    say "Identity app $name updated in $ROOT (same bundle id and signing requirement, which is what a grant is kept under; a tmux server or job running inside the old copy keeps it until it ends)"
  elif [ "$was" = 1 ]; then
    forget "$key" grants
    say "WARNING: Identity app $name updated in $ROOT, signed with ANOTHER certificate than the copy it replaces$([ -n "$old_req" ] || echo " (which had no signature of this Mac's)"): macOS keeps a grant under the old signature, so every grant to $name has to be made again -- privacy grant $key"
  else
    forget "$key" grants
    say "Identity app $name installed in $ROOT -- it holds no privacy grant yet: run \`privacy grant\`"
  fi
done <<EOF
$rows
EOF

if [ "$check" = 1 ]; then
  [ "$n" -gt 0 ] || say "no identity is declared"
  exit "$stale"
fi
[ "$same" -eq 0 ] || say "Identity apps: $same of $n already current in $ROOT"

# An app of ours that sc.identities no longer names (a rename, a key taken
# out): moved aside like a replaced one, so two apps never share a bundle id
# in the folder. Only bundles that carry a build-digest are ours to move.
if [ -d "$ROOT" ]; then
  for old in "$ROOT"/*.app; do
    [ -f "$old/Contents/Resources/build-digest" ] || continue
    case "$TAB$names" in *"$TAB$(basename "$old")$TAB"*) continue ;; esac
    if aside "$old"; then say "Identity app $(basename "$old" .app) is no longer declared -- moved to $ASIDE"
    else say "WARNING: Identity app $(basename "$old" .app) is no longer declared and could not be moved aside"; rc=1
    fi
  done
fi

# Copies moved aside before this Mac last started: no process is left in them.
if [ -d "$ASIDE" ]; then
  boot="${IDENTITY_BOOT_EPOCH:-$(/usr/sbin/sysctl -n kern.boottime 2>/dev/null | sed -nE 's/^\{ sec = ([0-9]+),.*/\1/p')}"
  case "$boot" in ''|*[!0-9]*) boot=0 ;; esac
  for old in "$ASIDE"/*.app; do
    [ -d "$old" ] || continue
    when="$(basename "$old")"; when="${when%%.*}"
    case "$when" in ''|*[!0-9]*) continue ;; esac
    [ "$when" -lt "$boot" ] && rm -rf "$old"
  done
  rmdir "$ASIDE" 2>/dev/null || true
fi

# Whether Claude Code sessions in a pane may start inside their app is read
# from the privacy database, which a pane often cannot read; a switch usually
# can, so the answer is written down here for the launches that cannot
# (sc_identity_claude_ready in lib/identity.sh). The same for whether each app
# holds what its jobs need (sc_identity_granted), which a launchd job asks.
sc_identity_claude_ready || true
for key in $keys; do sc_identity_granted "$key" || true; done
exit "$rc"
