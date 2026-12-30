#!/usr/bin/env bash
# Associative arrays (declare -A) need bash 4+. macOS ships 3.2 at /bin/bash,
# and activation invokes us as `bash install-apps.sh` (shebang ignored), so
# the parent shell can be the old one. Re-exec under the Nix-provided bash
# (or any 4+ available) before anything else evaluates.
#
# A root run (activation) never execs an interpreter or sources a library from
# a place the user can write: not Homebrew's prefix, not a profile named by the
# $USER the caller exported, not $HOME (security audit 15, 2026-12-12). Activation
# hands root the Nix bash, so the re-exec is only a safety net there, and a root
# run that cannot find a root-owned bash stops with one line. Two test seams,
# neither of which a root run honours beyond tightening: INSTALL_APPS_STRICT_PATHS
# applies the root rules to a non-root run, and INSTALL_APPS_FS_ROOT prefixes the
# absolute candidate paths (ignored when root).
_strict=0
{ [ "$(id -u)" = 0 ] || [ -n "${INSTALL_APPS_STRICT_PATHS:-}" ]; } && _strict=1
_fsroot=""
[ "$(id -u)" = 0 ] || _fsroot="${INSTALL_APPS_FS_ROOT:-}"
if [ -z "${INSTALL_APPS_BASH_REEXEC:-}" ] && [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
  export INSTALL_APPS_BASH_REEXEC=1
  _cands=("$_fsroot/run/current-system/sw/bin/bash" "$_fsroot/nix/var/nix/profiles/default/bin/bash")
  if [ "$_strict" = 0 ]; then
    _cands=("$_fsroot/run/current-system/sw/bin/bash" \
            "$_fsroot/etc/profiles/per-user/${USER:-nobody}/bin/bash" \
            "$_fsroot/nix/var/nix/profiles/default/bin/bash" \
            "$_fsroot/opt/homebrew/bin/bash")
  fi
  for _b in "${_cands[@]}"; do
    [ -x "$_b" ] && exec "$_b" "$0" "$@"
  done
  echo "ERROR: install-apps.sh requires bash 4+ (current: ${BASH_VERSION:-unknown})$([ "$_strict" = 1 ] && echo '; as root it uses only the Nix bash')" >&2
  exit 1
fi

# Installs whatever macOS installers (.dmg/.iso/.pkg/.xip/.zip/.mas) the local
# cache holds, records what each one produced, and deletes the installer --
# then reconciles /Applications against the MANIFEST (app-sources.json): an
# app whose manifest entry is gone is uninstalled (trash + a recoverable deep
# clean), and since 2026-09-08 an app the flake never installed is reported or
# uninstalled too. fetch-installers.sh fills the cache from upstream, downloading
# only builds not already installed; this script is the other half.
# Nothing is kept on disk (since 2026-09-06 an installer is fetched fresh).
#
# Records, under /var/db/nix-app-installer/ (root:wheel, 0755) for a root
# run, ${HOME}/.local/state/nix-app-installer/ for a user-shell run (the
# split and the import between them: "WHOSE STATE" below; what every
# installer must pass before root acts on it: scripts/lib/installer-trust.sh):
#   registry/<sha256>        lines = /Applications/<App>.app names produced by
#                            that installer content (SENTINEL_NONE = a PKG that
#                            drops files only under /Library). Content-keyed,
#                            so a re-downloaded identical build is never
#                            reinstalled.
#   installed/<dest>         one per manifest entry that has been installed:
#                            sha=, fingerprint= (the upstream fingerprint the
#                            fetch stamped), app=... lines (or apps=NONE).
#                            fetch-installers reads it to skip a download;
#                            phase 2 reads it to know what a removed manifest
#                            entry owned. uninstall=<json argv> when the entry
#                            declared a vendor uninstaller (below).
#
# Mac App Store entries (resolver "mas", kind .mas -- 2026-09-08): the cache
# file is a one-line marker (mas_id=<id>), not bytes, and the install is
# `mas get` as root. MAS_BIN names the binary (activation passes it; PATH and
# /run/current-system/sw/bin are the fallbacks). install_mas below carries the
# three measured reasons it is shaped that way.
#
# Vendor installers inside a disk image or a zip: a manifest entry may declare
# "run" (the installer .app at the image or archive root), "run_args",
# "run_team_id" (the Developer ID team it must be signed by before it is run
# as root), "produces" (the
# /Applications-relative bundles it leaves behind -- the depth-1 diff below
# cannot see one in a subfolder) and "uninstall". Copying Adobe's
# Install.app to /Applications installs nothing, hence the run.
#
# Phases (in this order):
#   1. Install — SHA every cached installer; install those not yet recorded
#      (or whose recorded apps are missing); write both records; delete the
#      installer and its stamp (--keep leaves them).
#   2. Reconcile — for each installed/<dest> record whose dest is no longer in
#      the manifest for this host, uninstall its apps (unless another kept
#      record vouches for the same app), then drop the record. Records from
#      before this scheme do not exist for apps installed under the old one:
#      those are never uninstalled here (nothing maps them to a manifest
#      entry) -- remove such an app by hand once.
#   3. Unmanaged (2026-09-08) — every /Applications/*.app at depth 1 this
#      flake cannot account for. Six exemptions, each a category no reconcile
#      has any business touching: Apple's own bundles (a com.apple.* bundle
#      id), anything a record or a manifest entry's "produces" owns, the
#      host's "leave" list, anything Jamf installed (a com.jamf* receipt --
#      two managers fighting over one app is how upgrade loops start), and
#      since 2026-09-12 anything the App Store installed (a
#      Contents/_MASReceipt) or any iOS / Mac Catalyst bundle (UIDeviceFamily
#      -- what Eider's installer leaves, which installers.md has always said
#      this phase does not touch). The last two are named once, marked under
#      <state>/unmanaged/owned/ and then silent.
#      What happens to the rest is the MANIFEST's top-level "unmanaged" key,
#      documented in app-sources.json's own _comment: mode "report" (the
#      default, and what an absent key means) prints them and changes nothing;
#      "uninstall" trashes them through phase 2's path.
#      Four guards on that, because this is the one phase that can remove an
#      app nobody named (2026-09-08). (a) TWO STRIKES, A DAY APART: an app is
#      uninstalled only on a switch that finds it unmanaged at least
#      UNMANAGED_GRACE seconds (default 86400) after the first one did -- the
#      first prints it and stamps <state>/unmanaged/seen/<App>.app, and a stamp
#      is dropped again the moment the app stops being a candidate. The clock
#      is the 2026-09-12 half: without it the second strike could be the second
#      switch of the same minute, or xcode-signin's own install-apps call.
#      (b) NO LOOP: an app that comes back after this flake removed it
#      (<state>/unmanaged/removed/<App>.app) is left alone for good --
#      something else installs it, and two managers taking
#      turns is worse than either outcome. (c) A RUNNING app is skipped, never
#      killed. (d) NEVER rm -rf: an unmanaged app that cannot reach the Trash
#      stays exactly where it is.
#
# Phase 1 runs before phase 2 so a version bump never briefly uninstalls.
# Phases 2 and 3 share one set of fail-safes: --no-uninstall, an unreadable
# manifest, or a single broken installer disables both.
#
# Uninstall is recoverable on purpose: the bundle and, since 2026-09-08, its
# ancillary state are MOVED to ~/.Trash rather than deleted, so a mistaken
# sweep is 30 days of Finder "Put Back" away. uninstall_app and
# cleanup_bundle_state below carry what that covers and why.
# Since 2026-12-13 a root run does that as the user (trash_move), cleans system-
# wide state (/Library, launchctl system/...) only for an app a record
# installed, and moves nothing keyed by a bundle id another installed app also
# carries; it writes under the user's home only through user_run.
#
# The cache is local disk, but the dataless/unreadable guards from the iCloud
# era stay: a file with no local bytes is BROKEN, skipped, never read (a
# dataless read blocks forever -- 2026-08-25). See has_local_bytes() in scripts/lib/fs.sh.
#
# Usage:
#   install-apps.sh [--dry-run] [--no-uninstall] [--keep] --manifest <json> [--host <name>] <cache-root>
#   install-apps.sh --adopt --manifest <json> [--host <name>] <old-tree-root>
#
# Flags:
#   --manifest <f>   app-sources.json; required (phase 2 is manifest-driven).
#   --host <name>    which <host>/ entries apply; default SC_HOST (paths.env),
#                    then HostName.
#   --dry-run        Print what would be installed/uninstalled; change nothing.
#   --no-uninstall   Skip phases 2 AND 3 (both uninstall paths).
#   --keep           Do not delete an installer after installing it.
#   --adopt          One-time migration from the iCloud tree: for every file
#                    there whose content the registry already records as
#                    installed, write the installed/<dest> record (fingerprint
#                    from the tree's .stamps) so the first fetch under the new
#                    scheme downloads nothing that is already current. Installs
#                    nothing, deletes nothing.

set -uo pipefail

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
if [ ! -d "$_LIBDIR" ]; then
  # The user's clone is theirs to rewrite, so a root run never sources from it.
  if [ "${_strict:-0}" = 1 ]; then
    echo "install-apps: $_LIBDIR is missing; a root run does not fall back to a library under \$HOME" >&2
    exit 1
  fi
  _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"
fi
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# jq reads ~/.jq by itself, and a file there can redefine jq's own functions.
# Activation hands a root run the user's HOME, so without this a file the user
# can write would answer every question root asks of the manifest and of its own
# records, which uninstall command to run among them (security review, 2026-12-26).
# /var/empty is macOS's own: root's, and empty.
if [ "$_strict" = 1 ]; then jq() { HOME=/var/empty command jq "$@"; }; fi
unset _strict _fsroot _cands _b
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/installers.sh"
# The authenticity and staging rules every vendor installer passes before
# root acts on it. Without it nothing may install, so a missing lib stops the
# run instead of quietly skipping the checks.
# shellcheck disable=SC1091
. "$_LIBDIR/installer-trust.sh" || { echo "install-apps: $_LIBDIR/installer-trust.sh is missing; nothing installed" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
# stamp_age, for phase 3's grace period.
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# The switch-ancestry lib is sourced lazily (resolve_switch_ancestry), so its
# path is kept after _LIBDIR goes.
SWITCH_ANCESTRY_LIB_PATH="$_LIBDIR/switch-ancestry.sh"
unset _LIBDIR

DRY_RUN=0
NO_UNINSTALL=0
KEEP=0
ADOPT=0
MANIFEST=""
HOST=""
ROOTS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run)      DRY_RUN=1; shift ;;
    --no-uninstall) NO_UNINSTALL=1; shift ;;
    --keep)         KEEP=1; shift ;;
    --adopt)        ADOPT=1; shift ;;
    --manifest)     [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "install-apps: --manifest needs a value" >&2; exit 2; }; MANIFEST="${2:-}"; shift 2 ;;
    --host)         [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "install-apps: --host needs a value" >&2; exit 2; }; HOST="${2:-}"; shift 2 ;;
    --help|-h)      awk '/^# Installs whatever/ { p = 1 } p && !/^#/ { exit } p { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --*)            echo "Unknown flag: $1" >&2; exit 2 ;;
    *)              ROOTS+=("$1"); shift ;;
  esac
done

if [ "${#ROOTS[@]}" -lt 1 ] || [ -z "$MANIFEST" ]; then
  echo "Usage: install-apps.sh [--dry-run] [--no-uninstall] [--keep] [--adopt] --manifest <json> [--host <name>] <cache-root>" >&2
  exit 2
fi
# The same merged manifest fetch-installers.sh reads (merge_manifest_layers,
# scripts/lib/installers.sh), so custom entries install, reconcile and
# uninstall exactly like curated ones.
MERGED_MANIFEST=""
if [ -f "$MANIFEST" ]; then
  merge_manifest_layers || exit 1
  [ -z "$MERGED_MANIFEST" ] || trap 'rm -f "$MERGED_MANIFEST"' EXIT
fi
if [ -z "$HOST" ]; then
  sc_load_paths
  HOST="$(sc_host)"
fi
INSTALLER_DIRS=()
for r in "${ROOTS[@]}"; do INSTALLER_DIRS+=("$r/common" "$r/$HOST"); done

# WHOSE STATE (security review r3, H1, 2026-12-05). A root run (activation)
# keeps its records in a root-owned directory: until then it used the user's
# ~/.local/state copy and chowned it back to the user after every run, so any
# process of the user could write an installed/<dest> record whose
# "uninstall=" argv root then ran, or whose "app=" path root moved or deleted.
# The user's copy is now only an input: import_user_records below reads it
# for entries the manifest still lists, through the same validation, and never
# takes an uninstall command from it. A user-shell run keeps its own copy, as
# before, and runs no vendor uninstaller at all (phase 2).
USER_STATE_DIR="${HOME}/.local/state/nix-app-installer"
if [ "$(id -u)" = 0 ]; then
  ROOT_STATE=1
  STATE_DIR="${INSTALL_APPS_ROOT_STATE:-/var/db/nix-app-installer}"
  umask 022
  if [ -L "$STATE_DIR" ]; then
    echo "install-apps: $STATE_DIR is a symlink; refusing to keep root's records there" >&2
    exit 1
  fi
else
  ROOT_STATE=0
  STATE_DIR="$USER_STATE_DIR"
fi
REGISTRY_DIR="${STATE_DIR}/registry"
LEGACY_DB="${STATE_DIR}/installed"
SHA_CACHE="${STATE_DIR}/sha-cache"
SENTINEL_NONE="__NONE__"

INSTALLED_DIR="${STATE_DIR}/installed"
# Phase 3's memory (2026-09-08), one file per app name:
#   unmanaged/seen/<App>.app     a previous run found it unmanaged and said so
#   unmanaged/removed/<App>.app  this flake trashed it once, on that date
# Both hold a date and live in $STATE_DIR: root's own in a root run, the
# user's in a user-shell run (WHOSE STATE above).
UNMANAGED_DIR="${STATE_DIR}/unmanaged"
UNMANAGED_SEEN="${UNMANAGED_DIR}/seen"
UNMANAGED_REMOVED="${UNMANAGED_DIR}/removed"
# unmanaged/owned/<App>.app: named once as belonging to the App Store or to
# Eider's installer, and never a candidate for removal. Its OWN directory
# (2026-09-12, fresh-context review): sharing seen/ would have made "already
# said so" indistinguishable from "strike one", so an app that stopped
# matching the owner test -- a receipt removed, a re-signed bundle -- would
# skip the announcement and be trashed on the next switch.
UNMANAGED_OWNED="${UNMANAGED_DIR}/owned"
# How old the seen-stamp must be before phase 3 may act on it (2026-09-12).
# "Two strikes" had no time component, so the second strike could be the
# second switch of the same day -- or `xcode-signin`'s own install-apps call
# minutes later. Overridable so a test does not have to wait a day.
UNMANAGED_GRACE="${UNMANAGED_GRACE:-86400}"
mkdir -p "$REGISTRY_DIR" "$INSTALLED_DIR" "$UNMANAGED_SEEN" "$UNMANAGED_REMOVED" "$UNMANAGED_OWNED"

# ── installed/<dest> records ────────────────────────────────────────────────
# rec_path (scripts/lib/installers.sh) — shared with fetch-installers.sh,
# which reads the records this writes.
# The stamp sits in the user's cache, so a root run reads it like the installer
# beside it (2026-12-13, second security review): a regular file only, opened
# with the user's rights, under the read bound, first line only. Root's own
# `cat` followed a link planted there to a file only root may read, and its
# first line became fingerprint= in a world-readable record.
stamp_read() {   # stamp_read <root> <dest>: the fetch's upstream fingerprint, if readable
  local f="$1/.stamps/${2//\//__}" out
  local -a cmd=(/bin/cat -- "$f")
  { [ -L "$f" ] || [ ! -f "$f" ]; } && return 0
  has_local_bytes "$f" || return 0
  if [ "$ROOT_STATE" -eq 1 ]; then
    [[ "$HOME_OWNER" =~ ^[0-9]+$ ]] && [ "$HOME_OWNER" != 0 ] || return 0
    cmd=(/usr/bin/sudo -n -u "#$HOME_OWNER" -- "${cmd[@]}")
  fi
  out=$(mktemp) || return 0
  bounded_capture "${INSTALLER_READ_TIMEOUT:-10}" 0.1 "$out" "${cmd[@]}" && head -n 1 "$out"
  rm -f "$out"
  return 0
}
# manifest_field <dest> <jq expr>: a field of that cache file's manifest
# entry, raw; empty when the entry or the field is absent.
manifest_field() {
  jq -r --arg d "$1" "(.apps[\$d] | $2) // empty" "$MANIFEST" 2>/dev/null
}
RECORD_APPIDS=0   # never from the environment: only finish_installed raises it, per call
# record_installed <dest> <sha> <fingerprint> [app ...]
# RECORD_APPIDS=1 (only the call that follows a real install sets it) also
# writes "appid=<bundle id><TAB><app>" for each app, read from the bundle this
# run has just put in place. Phase 2 cleans system-wide state only for that
# recorded id (2026-12-13, second security review): the Info.plist on disk at
# removal time is whatever sits under the name by then, and /Applications is
# admin-writable. Any other call (a re-record, an import, --adopt) keeps the
# appid lines root's existing record already has and adds none.
record_installed() {
  local dest="$1" sha="$2" fp="$3"; shift 3
  local f un a aid appids=""; f=$(rec_path "$dest")
  if [ "${RECORD_APPIDS:-0}" = 1 ]; then
    for a in "$@"; do
      aid=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APPS_ROOT/$a/Contents/Info.plist" 2>/dev/null) || continue
      safe_bundle_id "$aid" && appids+="appid=$aid"$'\t'"$a"$'\n'
    done
  elif [ -f "$f" ] && [ ! -L "$f" ]; then
    appids=$(sed -n '/^appid=/p' "$f" 2>/dev/null)
    [ -z "$appids" ] || appids+=$'\n'
  fi
  # Installed again: what the Trash once refused of it is no longer news.
  for a in "$@"; do trash_refused_set "$a" no; done
  # The uninstall argv is copied into the record because phase 2 runs when
  # the manifest entry -- and with it the declaration -- is already gone.
  # Always from the manifest (the store), never from another record.
  un=$(manifest_field "$dest" '(.uninstall | select(type == "array" and length > 0) | tojson)')
  # The fingerprint comes from a stamp in the user's cache: one line, no
  # control characters, so it cannot add an app= or uninstall= line to a
  # record root acts on.
  fp=$(printf '%s' "$fp" | head -n 1 | tr -d '[:cntrl:]')
  {
    printf 'sha=%s\n' "$sha"
    printf 'fingerprint=%s\n' "$fp"
    if [ "$#" -eq 0 ]; then printf 'apps=NONE\n'; else printf 'app=%s\n' "$@"; fi
    printf '%s' "$appids"
    # `if`, not `[ -n "$un" ] && printf`: the AND-list's false status is the
    # GROUP's status, so for every entry without an "uninstall" key (all but
    # Adobe's) the `&& mv` below never ran and the record was left behind as
    # <dest>.tmp -- which is why installed/ was empty on a Mac that had
    # installed everything, and why phase 3 needs "produces" as its second
    # source of ownership (found 2026-09-08 while testing that phase).
    if [ -n "$un" ]; then printf 'uninstall=%s\n' "$un"; fi
  } > "$f.tmp" && mv -f "$f.tmp" "$f"
}
rec_appid() {   # rec_appid <record-file> <app>: the bundle id recorded when it was installed, or nothing
  awk -F'\t' -v a="$2" 'index($0, "appid=") == 1 && $2 == a { print substr($1, 7); exit }' "$1" 2>/dev/null
}
rec_apps() {   # rec_apps <record-file>: the app names it lists (none for NONE)
  local a
  while IFS= read -r a; do
    if safe_app_rel "$a"; then printf '%s\n' "$a"
    else echo "  WARNING: ignoring an app name that is not a bundle under $APPS_ROOT in $(basename "$1")" >&2; fi
  done < <(sed -n 's/^app=//p' "$1" 2>/dev/null)
}
# import_user_records: a root run's one door from the user's records into its
# own (H1). Only for an entry the manifest STILL lists, so nothing imported can
# make phase 2 uninstall anything on this run; and the imported record names
# the entry's declared "produces" when it has the key (the manifest is the
# store's, so those names are trusted), else the user record's app names that
# pass safe_app_rel -- marked apps_from=user, so they protect the apps (phase
# 3 ownership) but never authorise phase 2 to remove them. Its uninstall argv
# is the manifest's (record_installed), never the user's. A user record newer
# than root's is imported again, so a user-shell `install-apps` (xcode-signin)
# is not reinstalled by the next switch. The sha is accepted only as 64 hex
# digits; it is bookkeeping either way (rule 2 re-checks any pinned bytes).
# Every read of the user's tree goes through user_run: with the user's rights,
# a planted link reaches nothing the user could not read already.
import_user_records() {
  local d uf rf body sha fp apps=() a from_user
  [ "$ROOT_STATE" -eq 1 ] || return 0
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    uf="$USER_STATE_DIR/installed/${d//\//__}"
    rf=$(rec_path "$d")
    [ ! -f "$rf" ] || [ "$uf" -nt "$rf" ] || continue
    body=$(user_run /bin/cat -- "$uf" 2>/dev/null) || continue
    [ -n "$body" ] || continue
    sha=$(printf '%s\n' "$body" | sed -n 's/^sha=//p' | head -1)
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || sha=imported
    fp=$(printf '%s\n' "$body" | sed -n 's/^fingerprint=//p' | head -1)
    apps=(); from_user=0
    if [ "$(manifest_field "$d" 'has("produces")')" = "true" ]; then
      while IFS= read -r a; do safe_app_rel "$a" && apps+=("$a"); done < <(manifest_field "$d" '.produces[]?')
    else
      while IFS= read -r a; do safe_app_rel "$a" && apps+=("$a"); done < <(printf '%s\n' "$body" | sed -n 's/^app=//p')
      from_user=1
    fi
    record_installed "$d" "$sha" "$fp" ${apps[@]+"${apps[@]}"}
    if [ "$from_user" -eq 1 ] && [ "${#apps[@]}" -gt 0 ]; then
      printf 'apps_from=user\n' >> "$rf"
    fi
    echo "  imported the user-side record of $d into root's"
  done < <(manifest_dests)
  # Phase 3's protective markers come along too (removed/: never take back an
  # app something else reinstalls; owned/: the App Store's or an iOS app's).
  # Both can only stop a removal, so a forged one costs nothing. seen/ is not
  # imported: a forged old stamp would skip a strike, so the clock restarts.
  local kind n
  for kind in removed owned; do
    while IFS= read -r n; do
      case "$n" in .*|*/*|'') continue ;; *.app) ;; *) continue ;; esac
      [ -e "$UNMANAGED_DIR/$kind/$n" ] && continue
      user_run /usr/bin/head -n 1 -- "$USER_STATE_DIR/unmanaged/$kind/$n" 2>/dev/null \
        | tr -d '[:cntrl:]' > "$UNMANAGED_DIR/$kind/$n" 2>/dev/null || true
    done < <(user_run /bin/ls -1 -- "$USER_STATE_DIR/unmanaged/$kind" 2>/dev/null)
  done
}
# A skipped entry (sc.apps.skip; merge_manifest_layers lists it in .skipped)
# counts as expected: its record stays and its app is never trashed.
manifest_dests() {
  jq -r '(.apps | keys[]), (.skipped // [])[]' "$MANIFEST" 2>/dev/null | grep -E "^(common|$HOST)/" || true
}
# Every bundle those entries declare they produce -- phase 3's ownership test
# alongside the installed/ records, so an app the manifest names is safe even
# on a Mac that has no record for it yet (2026-09-08).
manifest_produces() {
  jq -r --arg h "$HOST" '
    .apps | to_entries[]
    | select((.key | startswith("common/")) or (.key | startswith($h + "/")))
    | .value.produces[]?' "$MANIFEST" 2>/dev/null
}
# The manifest's top-level "unmanaged" key (a sibling of "apps"): what phase 3
# does on this host, and the bundles it never touches. An absent key reads as
# mode "report" with an empty leave list, so adding the phase changes nothing
# until a host opts in.
unmanaged_mode() {
  jq -r --arg h "$HOST" '.unmanaged[$h].mode // "report"' "$MANIFEST" 2>/dev/null
}
unmanaged_leave() {
  jq -r --arg h "$HOST" \
    '((.unmanaged.common.leave // []) + (.unmanaged[$h].leave // []))[]' "$MANIFEST" 2>/dev/null
}

# arm64 / x86_64: the tokens vendors embed in installer filenames, which is
# what is_wrong_arch matches against.
HOST_ARCH="$(/usr/bin/uname -m)"

# installer(8) must run as root; activation already does (euid 0), a user
# shell needs sudo here instead. Do NOT run `sudo install-apps` -- it's a
# shell alias (hosts/common/home/shell.nix), not a binary on PATH, so sudo
# can't find it; just run `install-apps` and the script escalates only the
# PKG installs. hdiutil/cp into /Applications need no escalation.
INSTALLER_PREFIX=()
if [ "$(id -u)" != 0 ]; then
  INSTALLER_PREFIX=(sudo)
fi

# Prime the sudo credential once, before any installer(8) call, so a multi-PKG
# run authenticates a single time instead of per package. sudo asks the Apple
# Watch, then Touch ID, then the password (hosts/common/sudo.nix writes
# /etc/pam.d/sudo_local), so this surfaces whichever of those this Mac offers,
# the password alone while that file is removed or over SSH. Done
# outside the installer pipe so the prompt isn't swallowed by `2>&1 | sed`.
# No-op when already root or when the timestamp is still cached.
ensure_sudo() {
  [ "${#INSTALLER_PREFIX[@]}" -eq 0 ] && return 0   # running as root already
  # sc.features.phoneApproval keeps no ticket (timestamp_timeout=0): priming
  # would ask once for nothing, and each command below asks for itself.
  [ ! -e "${SUDO_FORGETS_RULE:-/etc/sudoers.d/zz-fleet-phone-approve}" ] || return 0
  sudo -n true 2>/dev/null && return 0              # credential still cached
  echo "    Administrator rights required for this install — authenticate (Touch ID):"
  sudo -v || { echo "    ERROR: sudo authentication failed" >&2; return 1; }
}

# Run installer(8) on a PKG, escalating to root when needed, with output
# indented to match surrounding log lines. Returns installer's own exit code
# (not sed's), so a failed install is reported as a failure.
run_installer() {
  ensure_sudo || return 1
  "${INSTALLER_PREFIX[@]}" installer -pkg "$1" -target / 2>&1 | sed 's/^/    /'
  return "${PIPESTATUS[0]}"
}

# xar_metadata <pkg> <member regex> <dir>: unpack into <dir> just the small XML
# members a pkg describes itself in. Named members only, never `xar -xf <pkg>`
# whole: the Payload is hundreds of MB and nothing here reads it. A pkg that
# carries none is not an error -- both callers treat "no identifiers" as
# "nothing to do".
xar_metadata() {
  local pkg="$1" re="$2" dir="$3" members
  members=$(/usr/bin/xar -tf "$pkg" 2>/dev/null | grep -E "$re") || true
  [ -n "$members" ] || return 0
  # shellcheck disable=SC2086  # member paths are vendor-controlled, space-free
  ( cd "$dir" && /usr/bin/xar -xf "$pkg" $members 2>/dev/null ) || true
}

# Clear orphaned receipts before a PKG install: when an app is removed
# out-of-band (or trashed by our own reconcile, which doesn't forget
# receipts), the receipt lingers and installer(8) treats the next install as
# an "upgrade" over files that no longer exist, aborting with "error
# extracting files" (observed with Zoom: receipt us.zoom.pkg.videomeeting
# present, app gone). Forgetting it makes pkg reinstalls self-healing;
# receipts whose app is still present are left alone.
#
# Identifiers come from PackageInfo/Distribution only (small XML members —
# the multi-hundred-MB Payload is never extracted); only --forget escalates.
forget_orphaned_receipts() {
  local pkg="$1"
  command -v /usr/sbin/pkgutil >/dev/null 2>&1 || return 0
  local tmp; tmp=$(mktemp -d) || return 0
  xar_metadata "$pkg" '(^|/)(PackageInfo|Distribution)$' "$tmp"

  local ids
  ids=$( { grep -rhoE 'identifier="[^"]+"'  "$tmp" 2>/dev/null | sed -E 's/identifier="([^"]+)"/\1/'; \
           grep -rhoE 'pkg-ref id="[^"]+"'  "$tmp" 2>/dev/null | sed -E 's/pkg-ref id="([^"]+)"/\1/'; } \
         | sort -u )
  rm -rf "$tmp"

  local id
  while IFS= read -r id; do
    [ -z "$id" ] && continue
    # The ids are the pkg author's text and reach pkgutil as root.
    safe_bundle_id "$id" || { printf '    WARNING: package id %q in %s is not a plain id; skipped\n' "$id" "$(basename "$pkg")"; continue; }
    local info
    info=$(/usr/sbin/pkgutil --pkg-info "$id" 2>/dev/null) || continue   # no receipt → nothing to clear

    # Only act on app-bearing components: find the receipt's top-level .app and
    # check whether it still exists. Non-app components (frameworks, launchd
    # plists under /Library) are left untouched.
    local appdir
    appdir=$(/usr/sbin/pkgutil --files "$id" --only-dirs 2>/dev/null | grep -E '\.app$' | head -1)
    [ -z "$appdir" ] && continue

    local vol loc apppath
    vol=$(printf '%s\n' "$info" | awk -F': ' '/^volume:/{print $2}')
    loc=$(printf '%s\n' "$info" | awk -F': ' '/^location:/{print $2}')
    apppath=$(printf '%s/%s/%s' "$vol" "$loc" "$appdir" | sed 's#/\{2,\}#/#g')

    if [ ! -e "$apppath" ]; then
      echo "    Clearing orphaned receipt $id (its $(basename "$appdir") is gone) to force a clean install"
      [ "$DRY_RUN" -eq 1 ] && continue
      ensure_sudo || continue
      "${INSTALLER_PREFIX[@]}" pkgutil --forget "$id" 2>&1 | sed 's/^/      /'
    fi
  done <<< "$ids"
}

# Decide whether an installer filename targets a different CPU arch than the
# host. Vendors often ship one DMG carrying both an arm64 and an x86_64 PKG;
# we install only the matching slice. A filename mentioning neither token (or
# both) is treated as universal/arch-agnostic and always kept.
is_wrong_arch() {
  local name; name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  local has_arm=0 has_x86=0
  case "$name" in *arm64*|*aarch64*) has_arm=1 ;; esac
  case "$name" in *x86_64*|*x86-64*|*amd64*) has_x86=1 ;; esac
  [ "$has_arm" = "$has_x86" ] && return 1   # no token, or both → keep
  if [ "$HOST_ARCH" = "arm64" ]; then
    [ "$has_x86" = 1 ] && return 0
  else
    [ "$has_arm" = 1 ] && return 0
  fi
  return 1
}

# When run as root (activation passes HOME=userHome but euid stays 0), capture
# the user uid so we can chown back anything we drop in their home (registry
# files, trashed apps). Empty when invoked as the user directly.
HOME_OWNER=""
if [ "$(id -u)" = 0 ] && [ -d "$HOME" ]; then
  HOME_OWNER=$(/usr/bin/stat -f %u "$HOME" 2>/dev/null || echo "")
  # Root's records are root's (WHOSE STATE above): nothing here hands them to
  # the user any more, where three chowns used to.
fi
# user_run <cmd...>: a root run reads and deletes in the user's own install
# state ($USER_STATE_DIR) with the user's rights, never its own: that tree is
# the user's to rearrange, and a symlinked installed/ would otherwise point a
# root `rm -f` loop at /Library/LaunchDaemons (fresh-context review,
# 2026-12-05). A root run that cannot name the user touches none of it.
user_run() {
  if [ "$ROOT_STATE" -eq 0 ]; then "$@"; return; fi
  [[ "$HOME_OWNER" =~ ^[0-9]+$ ]] && [ "$HOME_OWNER" != 0 ] || return 1
  /usr/bin/sudo -n -u "#$HOME_OWNER" -- "$@"
}

# ── Legacy registry migration ───────────────────────────────────────────────
# Old format was a single file with "<sha>  <basename>" lines. We didn't track
# app names then, so each legacy entry becomes SENTINEL_NONE — the SHA alone
# is trusted (no app-list verification). Renamed to .bak rather than deleted
# so the user can audit if anything looks off.
if [ -f "$LEGACY_DB" ] && [ ! -d "$LEGACY_DB" ]; then
  echo "  Migrating legacy install registry → $REGISTRY_DIR/"
  while IFS=' ' read -r sha _; do
    [ -z "$sha" ] && continue
    if [ ! -f "$REGISTRY_DIR/$sha" ]; then
      echo "$SENTINEL_NONE" > "$REGISTRY_DIR/$sha"
    fi
  done < "$LEGACY_DB"
  mv "$LEGACY_DB" "${LEGACY_DB}.bak"
fi

# ── SHA cache ───────────────────────────────────────────────────────────────
# Hashing 12 GB of installers (Xcode alone is 2.2 GB → 7 s) on every rebuild
# is wasteful when nothing changed. Cache keyed by (path, mtime, size) — any
# content change advances mtime, so stale entries can't be served.
# Format: pipe-separated rows; `|` is rare-to-impossible in macOS .dmg names.
# hash_file <file>: the sha256 of a regular file in the user's cache, read with
# the USER's rights and under a bound (2026-12-13, security review L1). The
# cache is the user's: a root `shasum` on a name in it followed a symlink to a
# file only root may read and put its hash in the world-readable sha-cache, and
# a FIFO planted there held the activation open for ever. Now a symlink or
# anything that is not a regular file is refused, a root run drops to the
# cache's owner for the read (so a link reaches only what that user can read),
# and the read is bounded (INSTALLER_HASH_TIMEOUT, default 1800 s: 2 GB takes
# about 7 s). Prints the hex digest; any failure prints nothing and returns 1.
hash_file() {
  local f="$1" out rc sha
  local -a cmd=(/usr/bin/shasum -a 256 -- "$f")
  { [ -L "$f" ] || [ ! -f "$f" ]; } && return 1
  if [ "$ROOT_STATE" -eq 1 ]; then
    [[ "$HOME_OWNER" =~ ^[0-9]+$ ]] && [ "$HOME_OWNER" != 0 ] || return 1
    cmd=(/usr/bin/sudo -n -u "#$HOME_OWNER" -- "${cmd[@]}")
  fi
  out=$(mktemp) || return 1
  bounded_capture "${INSTALLER_HASH_TIMEOUT:-1800}" 0.5 "$out" "${cmd[@]}"; rc=$?
  sha=$(/usr/bin/awk 'NR == 1 { print $1; exit }' "$out" 2>/dev/null)
  rm -f "$out"
  [ "$rc" -eq 0 ] && [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$sha"
}
cached_sha() {
  local file="$1"
  local mtime size
  # Before any cache row is served too: the row is keyed by what stat says of
  # the link's target.
  { [ -L "$file" ] || [ ! -f "$file" ]; } && return 1
  mtime=$(/usr/bin/stat -f %m "$file" 2>/dev/null) || { hash_file "$file"; return; }
  size=$(/usr/bin/stat -f %z "$file" 2>/dev/null)

  if [ -f "$SHA_CACHE" ]; then
    local hit
    hit=$(awk -F'|' -v p="$file" -v m="$mtime" -v s="$size" \
      '$1==p && $2==m && $3==s {print $4; exit}' "$SHA_CACHE")
    if [ -n "$hit" ]; then
      printf '%s\n' "$hit"
      return 0
    fi
  fi

  local sha
  sha=$(hash_file "$file") || return 1
  # Rewritten through a temp + mv: a torn cache row would serve a wrong sha.
  local tmp; tmp=$(mktemp "${SHA_CACHE}.XXXXXX")
  if [ -f "$SHA_CACHE" ]; then
    awk -F'|' -v p="$file" '$1 != p' "$SHA_CACHE" > "$tmp"
  fi
  printf '%s|%s|%s|%s\n' "$file" "$mtime" "$size" "$sha" >> "$tmp"
  mv "$tmp" "$SHA_CACHE"
  printf '%s\n' "$sha"
}

# ── Registry helpers ────────────────────────────────────────────────────────
is_recorded() {
  local sha="$1"
  local marker="$REGISTRY_DIR/$sha"
  [ -f "$marker" ] || return 1
  local app
  while IFS= read -r app; do
    [ -z "$app" ] && continue
    [ "$app" = "$SENTINEL_NONE" ] && return 0   # legacy: trust SHA alone
    [ -d "/Applications/$app" ] || return 1     # app missing → re-install
  done < "$marker"
  return 0
}

# registry_apps <sha>: the /Applications bundles that registry entry names,
# without the blank lines and without SENTINEL_NONE -- which is a marker
# meaning "this installer produced no bundle", never a bundle. Every reader
# but is_recorded (which treats it as "trust the SHA alone") wants exactly
# this list; an absent entry is an empty one.
registry_apps() {
  local f="$REGISTRY_DIR/$1" app
  [ -f "$f" ] || return 0
  while IFS= read -r app; do
    [ -n "$app" ] && [ "$app" != "$SENTINEL_NONE" ] && safe_app_rel "$app" && printf '%s\n' "$app"
  done < "$f"
  return 0
}

# record_install <sha> <app1> [<app2> ...]
record_install() {
  local sha="$1"; shift
  if [ "$#" -eq 0 ]; then
    echo "$SENTINEL_NONE" > "$REGISTRY_DIR/$sha"
  else
    printf '%s\n' "$@" > "$REGISTRY_DIR/$sha"
  fi
}

# ── /Applications diff helper ───────────────────────────────────────────────
# What an installer newly put in /Applications, or refreshed: the mtimes
# before and after it ran. Tab-separated, because app names hold spaces.
declare -a INSTALLED_APPS=()
# The manifest dest of the installer being processed (common/X.dmg or
# <host>/X.dmg), so the per-format installers can read its entry.
CURRENT_DEST=""

# `-exec ... {} +`, not `\;`: one stat for the whole list instead of one per
# bundle. Measured 2026-09-20 over the 30 bundles in /Applications here, and
# this runs TWICE per installer: 70 ms -> 7 ms a snapshot.
snapshot_apps() {
  /usr/bin/find "$APPS_ROOT" -maxdepth 1 -name '*.app' -exec /usr/bin/stat -f '%N	%m' {} + \
    | sort > "$1"
}

run_with_app_diff() {
  local before after
  before=$(mktemp)
  after=$(mktemp)
  snapshot_apps "$before"

  "$@"
  local rc=$?

  snapshot_apps "$after"

  # The before-snapshot read once into a map, rather than an awk over the file
  # per bundle in the after-snapshot (30 more processes, same measurement).
  local -A mtime_before=()
  local path mtime
  while IFS=$'\t' read -r path mtime; do
    [ -n "$path" ] && mtime_before["$path"]="$mtime"
  done < "$before"

  INSTALLED_APPS=()
  while IFS=$'\t' read -r path mtime; do
    [ -z "$path" ] && continue
    if [ -z "${mtime_before[$path]:-}" ] || [ "$mtime" -gt "${mtime_before[$path]}" ]; then
      INSTALLED_APPS+=("${path##*/}")
    fi
  done < "$after"

  rm -f "$before" "$after"
  return $rc
}

# bounded_capture <secs> <poll-secs> <outfile> <command...>
# A wall-clock bound that KEEPS the output. macOS ships no timeout(1);
# run_bounded (scripts/lib/proc.sh) is the shared bound but sends stdout to
# /dev/null, and both callers here need what the command said (`mas` reports
# its progress and its "not signed in" refusal there, pkgutil its receipt).
# Returns the command's own status, or 124 when it had to be killed.
# <poll-secs> may be fractional (the tick count is computed the way
# dev_capture does it): the pkgutil probes run once per unowned app and a 1 s
# floor would cost a switch half a minute of sleeping, while a 900 s mas
# install has no reason to be polled more often than every 2 s.
# A run that is cancelled takes the command with it: started in the
# background, the command never sees the terminal's interrupt (measured
# 2026-12-31: three cancelled switches left three `mas get` behind). The
# handler then sends itself the same signal with the default action back, so
# this shell still DIES of it: an `exit` would be a plain failure to the
# caller, and activation would warn and carry on past a Ctrl-C.
# BOUNDED_BEAT=<what is awaited>, set for one call, prints a line every
# BOUNDED_BEAT_SECS (60), so a long silent wait is not read as a hang.
bounded_capture() {
  local secs="$1" poll="${2:-1}" out="$3"; shift 3
  local pid n=0 max beat=0 every="${BOUNDED_BEAT_SECS:-60}" sig
  max="$(awk -v s="$secs" -v p="$poll" 'BEGIN { printf "%d", (p > 0 ? s / p : s) }')"
  [ -z "${BOUNDED_BEAT:-}" ] || beat="$(awk -v e="$every" -v p="$poll" 'BEGIN { printf "%d", (p > 0 ? e / p : e) }')"
  "$@" >"$out" 2>&1 </dev/null &
  pid=$!
  for sig in INT TERM HUP; do
    # shellcheck disable=SC2064  # the pid is this call's, fixed when the trap is set
    trap "kill -9 $pid 2>/dev/null; trap - $sig; kill -$sig \$BASHPID" "$sig"
  done
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$n" -ge "$max" ]; then
      kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; trap - INT TERM HUP; return 124
    fi
    sleep "$poll"; n=$((n + 1))
    if [ "$beat" -gt 0 ] && [ $((n % beat)) -eq 0 ]; then
      echo "    still waiting for $BOUNDED_BEAT ($((n / beat * every)) s)"
    fi
  done
  trap - INT TERM HUP
  wait "$pid"
}

# seal_check <bundle-path>: verify the code seal of a bundle we just copied
# into /Applications, and repair the one way it breaks here.
# Measured 2026-09-08 on TablePro: a zip repacked with `ditto -c -k` and no
# --norsrc carries each item's metadata as an in-place AppleDouble member, and
# /usr/bin/unzip writes those back as real "._Contents" / "._<Name>" files
# INSIDE the bundle -- codesign then reports "a sealed resource is missing or
# invalid" and Gatekeeper calls the app damaged. `dot_clean -m` folds those
# sidecars back into xattrs, which restores the seal. Both halves are fixed at
# the source too (fetch-installers repacks with --norsrc, install_zip extracts
# with ditto), so this is the net for anything that slips through.
# NEVER fails an install: an unsigned app is normal, and a seal we cannot
# repair is a warning the user can act on, not a reason to leave the app out.
# Bounded on both verifies: codesign --deep walks every nested binary, which
# on a large bundle is minutes, and an activation may not hang on it. A call
# that had to be killed says so and stops there -- an unfinished verify is
# not evidence of a broken seal, so it must not trigger a repair.
seal_check() {
  local path="$1" name out rc first
  name="$(basename "$path")"
  [ -x /usr/bin/codesign ] || return 0
  out=$(mktemp) || return 0
  bounded_capture 300 0.2 "$out" /usr/bin/codesign --verify --deep --strict "$path"
  rc=$?
  if [ "$rc" -eq 0 ]; then rm -f "$out"; return 0; fi
  if [ "$rc" -eq 124 ]; then
    echo "    seal unverified for $name (codesign did not finish in 300 s)"
    rm -f "$out"; return 0
  fi
  if grep -q "not signed at all" "$out"; then rm -f "$out"; return 0; fi
  first="$(head -1 "$out")"
  /usr/sbin/dot_clean -m "$path" 2>/dev/null || true
  bounded_capture 300 0.2 "$out" /usr/bin/codesign --verify --deep --strict "$path"
  rc=$?
  rm -f "$out"
  if [ "$rc" -eq 0 ]; then
    echo "    seal repaired (AppleDouble sidecars removed): $name"
    return 0
  fi
  if [ "$rc" -eq 124 ]; then
    echo "    seal unverified for $name (codesign did not finish in 300 s)"
    return 0
  fi
  echo "    WARNING: code seal invalid for $name (Gatekeeper will report it damaged): $first"
  return 0
}

# ── Per-format installers ───────────────────────────────────────────────────
# The directory a drag-install lands in. A parameter with the production
# default purely so the staging, swap and leftover logic can be exercised
# against a scratch root without root (test/installer-copy-apps); install_xip
# shares it. Nothing sets it in production.
APPS_ROOT="${APPS_ROOT:-/Applications}"

# copy_apps <dir> <maxdepth>: the drag-install both the disk-image and the zip
# path perform. Returns 0 when it copied at least one bundle, 1 when <dir>
# holds none at that depth (the caller descends a level), and 2 when one was
# found but could not be installed -- which the caller must NOT treat as "none
# here": descending would copy the same bundle again, or run a stray .pkg
# (PR #213 review M2).
copy_apps() {
  local dir="$1" depth="$2" app app_name stage rc=1 swap_rc
  while IFS= read -r -d '' app; do
    app_name="$(basename "$app")"
    # Authenticated before a byte reaches /Applications (installer-trust.sh,
    # rule 1); a refusal is "found but not installed", like a failed copy.
    trust_app_gate "$app" || return 2
    if [ -d "$APPS_ROOT/$app_name" ]; then
      echo "    Already in $APPS_ROOT: $app_name — refreshing"
    else
      echo "    Copying $app_name → $APPS_ROOT/"
    fi
    # Stage beside the target and swap, never delete-then-copy: a copy that
    # died half way (disk full, a killed switch) used to leave no app at all
    # (review finding L8, issue #200).
    stage="$APPS_ROOT/.${app_name}.incoming.$$"
    rm -rf "$stage"
    STAGED_VERIFIED=0
    if ! cp -R "$app" "$stage" || ! staged_bundle_ok "$app" "$stage" \
       || ! trust_app_strip_sideband "$stage"; then
      echo "    ERROR: could not install $app_name; the previous copy (if any) is untouched"
      rm -rf "$stage"
      return 2
    fi
    swap_into_place "$stage" "$APPS_ROOT/$app_name"; swap_rc=$?
    if [ "$swap_rc" -ne 0 ]; then
      rm -rf "$stage"
      [ "$swap_rc" -eq 3 ] || echo "    ERROR: could not move $app_name into place; the previous copy (if any) is untouched"
      return 2
    fi
    # staged_bundle_ok already verified these exact bytes' signature; the
    # deep check and its AppleDouble repair are for a copy nobody verified.
    [ "$STAGED_VERIFIED" -eq 1 ] || seal_check "$APPS_ROOT/$app_name"
    rc=0
  done < <(/usr/bin/find "$dir" -maxdepth "$depth" -name '*.app' -print0 2>/dev/null)
  return "$rc"
}

# staged_bundle_ok <source .app> <staged copy>: the copy is a whole bundle of
# the same app -- its Info.plist names the source's bundle id and version --
# and, when the source carries a valid signature, the copy's still verifies
# (STAGED_VERIFIED=1 then).
STAGED_VERIFIED=0
staged_bundle_ok() {
  local src="$1" stage="$2" k want got out rc
  for k in CFBundleIdentifier CFBundleShortVersionString; do
    want=$(/usr/libexec/PlistBuddy -c "Print :$k" "$src/Contents/Info.plist" 2>/dev/null || true)
    got=$(/usr/libexec/PlistBuddy -c "Print :$k" "$stage/Contents/Info.plist" 2>/dev/null || true)
    if [ "$want" != "$got" ]; then
      echo "    ERROR: staged copy of $(basename "$src") has $k '$got', expected '$want'"
      return 1
    fi
  done
  [ -x /usr/bin/codesign ] || return 0
  /usr/bin/codesign --verify "$src" >/dev/null 2>&1 || return 0
  out=$(mktemp) || return 0
  bounded_capture 300 0.2 "$out" /usr/bin/codesign --verify "$stage"
  rc=$?
  # 124 is the bound firing: an unfinished verify is not evidence of a broken
  # copy (the seal_check reasoning), so only a real refusal fails the stage.
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then
    echo "    ERROR: staged copy of $(basename "$src") fails codesign --verify: $(head -1 "$out")"
    rm -f "$out"; return 1
  fi
  [ "$rc" -eq 0 ] && STAGED_VERIFIED=1
  rm -f "$out"
  return 0
}

# swap_into_place <staged> <target>: two renames inside one directory (one
# volume), so the target is a complete old bundle or a complete new one at
# every instant but the gap between them, and a failed second rename puts the
# old one back. The old copy is deleted only once the new one is in place.
# Returns 1 when nothing changed, 3 when the old copy could not be put back
# (it is then left, whole, at the printed .old name, and the next run's
# sweep_staging_leftovers restores it).
swap_into_place() {
  local stage="$1" target="$2" old=""
  if [ -e "$target" ]; then
    old="$(dirname "$target")/.$(basename "$target").old.$$"
    rm -rf "$old"
    mv "$target" "$old" || return 1
  fi
  if ! mv "$stage" "$target"; then
    [ -n "$old" ] || return 1
    mv "$old" "$target" && return 1
    echo "    ERROR: $(basename "$target") is not in place; the previous copy is at $old (the next run restores it)"
    return 3
  fi
  [ -z "$old" ] || rm -rf "$old"
  return 0
}

# sweep_staging_leftovers: what a killed run leaves in $APPS_ROOT --
# .<App>.app.incoming.<pid> (a half copy) and .<App>.app.old.<pid> (the
# previous bundle, mid-swap or mid-delete; a 12 GB Xcode one is real disk,
# and LaunchServices can register it as a second copy of the bundle id).
# Only those exact names, only when <pid> is not a live process, and only
# when untouched since before this run began; an .old whose target is
# missing is the app itself and is moved back, never deleted
# (PR #213 review M3).
sweep_staging_leftovers() {
  local d base kind pid app target
  for d in "$APPS_ROOT"/.*.app.incoming.* "$APPS_ROOT"/.*.app.old.*; do
    [ -d "$d" ] || continue
    base="${d##*/}"; pid="${base##*.}"
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    case "$base" in
      .*.app.incoming."$pid") kind=incoming; app="${base#.}"; app="${app%.incoming.$pid}" ;;
      .*.app.old."$pid")      kind=old;      app="${base#.}"; app="${app%.old.$pid}" ;;
      *) continue ;;
    esac
    [ "$pid" = "$$" ] && continue
    /bin/ps -p "$pid" >/dev/null 2>&1 && continue
    [ "$(/usr/bin/stat -f %m "$d" 2>/dev/null || echo "$RUN_START")" -lt "$RUN_START" ] || continue
    target="$APPS_ROOT/$app"
    if [ "$kind" = old ] && [ ! -e "$target" ]; then
      if mv "$d" "$target"; then echo "  Restored $app from an interrupted swap ($base)"
      else echo "  WARNING: $app is missing and its previous copy could not be moved back from $d"; fi
      continue
    fi
    if rm -rf "$d" 2>/dev/null; then echo "  Removed a leftover from an interrupted install: $base"
    else echo "  WARNING: could not remove the leftover $d"; fi
  done
}

# run_vendor_app <installer .app>: RUN the vendor installer a manifest entry
# declares ("run", "run_args") instead of copying it. Shared by the disk-image
# path (Adobe) and the zip path (2026-10-07). Root, like a pkg (a
# user shell escalates through ensure_sudo; on failure the source stays cached
# for the next switch). It prints nothing while it works, so a heartbeat says
# the switch is not hung. An entry that declares "run_team_id" is only run
# when the app is validly signed by that Developer ID team, verified and run
# from root-owned bytes: the installer is fetched over the network and then
# executed as root, so the signature is the one thing standing between a
# swapped download and root.
stop_vendor_heartbeat() {
  local heartbeat_pid="$1"
  # Measured 2026-10-15 under AppleScript administrator authentication: TERM
  # left this owned background subshell alive after Install.app exited, and
  # wait blocked the entire installer until its PID was killed. KILL targets
  # only the heartbeat we just started; it never targets a vendor process.
  kill -KILL "$heartbeat_pid" 2>/dev/null || true
  wait "$heartbeat_pid" 2>/dev/null || true
}

run_vendor_app() {
  local app_path="$1" run_app exe="" rc=1 hb=0 want got a stage="" out
  run_app="$(basename "$app_path")"
  if [ -d "$app_path" ]; then
    exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app_path/Contents/Info.plist" 2>/dev/null || true)
    exe="$app_path/Contents/MacOS/${exe:-${run_app%.app}}"
  fi
  if [ -z "$exe" ] || [ ! -x "$exe" ]; then
    echo "    ERROR: declared installer app not found: $run_app"
    return 1
  fi
  # run_team_id, else the entry's team_id (installer-trust.sh). Since
  # 2026-12-05 an entry with neither is never run: trust_policy refuses it
  # before this, and the check here keeps that true for any other caller.
  want=$(trust_role_team "$CURRENT_DEST" run_team_id)
  if [ -z "$want" ]; then
    echo "    ERROR: $run_app: no Developer ID team declared for a vendor installer that runs as root; not running it"
    return 1
  fi
  if [ -n "$want" ]; then
    # Verify and run the SAME bytes, and make them unwritable by the user:
    # from a user shell the extracted app sits in a user-owned temp dir, and
    # any process running as that user could swap the executable between the
    # check and the sudo exec. So escalate first, copy the app into a
    # root-owned directory,
    # and do both the check and the run there. The source stays world-readable
    # so the bounded verify runs unprivileged and can be killed on a timeout.
    ensure_sudo || return 1
    stage=$("${INSTALLER_PREFIX[@]}" /usr/bin/mktemp -d /private/var/tmp/install-apps.XXXXXX 2>/dev/null) || stage=""
    if [ -z "$stage" ]; then
      echo "    ERROR: could not create a root-owned staging directory; not running $run_app as root"
      return 1
    fi
    if ! stage_vendor_payload "$app_path" "$stage" 2>/dev/null \
       || ! "${INSTALLER_PREFIX[@]}" /usr/sbin/chown -R root:wheel "$stage" \
       || ! "${INSTALLER_PREFIX[@]}" /bin/chmod -R go-w "$stage" \
       || ! "${INSTALLER_PREFIX[@]}" /bin/chmod 755 "$stage"; then
      echo "    ERROR: could not stage $run_app under root; not running it as root"
      "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
      return 1
    fi
    app_path="$stage/$run_app"
    exe="${stage}/${run_app}/Contents/MacOS/${exe##*/}"
    # The designated requirement, not just a valid seal: a self-signed cert
    # NAMED "Developer ID Application: Logitech Inc. (<team>)" passes a bare
    # `codesign --verify`. This one demands an Apple-anchored chain whose
    # leaf certificate's OU is the team. Bounded like seal_check: an unfinished
    # verify is a refusal here, because the alternative is running unverified
    # code as root.
    out=$(mktemp) || { "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"; echo "    ERROR: mktemp failed"; return 1; }
    bounded_capture 300 0.2 "$out" /usr/bin/codesign --verify --deep --strict \
      -R="anchor apple generic and certificate leaf[subject.OU] = \"$want\"" "$app_path"
    rc=$?
    rm -f "$out"
    if [ "$rc" -ne 0 ]; then
      if [ "$rc" -eq 124 ]; then
        echo "    ERROR: $run_app signature check did not finish in 300 s; not running it as root"
      else
        echo "    ERROR: $run_app failed code-signature verification (valid seal, Apple-anchored, team $want); not running it as root"
      fi
      "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
      return 1
    fi
    out=$(mktemp) || { "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"; echo "    ERROR: mktemp failed"; return 1; }
    bounded_capture 60 0.2 "$out" /usr/bin/codesign -dv --verbose=2 "$app_path" || true
    got=$(sed -n 's/^TeamIdentifier=//p' "$out" | head -1)
    rm -f "$out"
    if [ "$got" != "$want" ]; then
      echo "    ERROR: $run_app is signed by team '${got:-none}', expected $want; not running it as root"
      "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
      return 1
    fi
    echo "    Signature verified: $run_app, Developer ID team $got"
  fi
  local -a run_args=()
  while IFS= read -r a; do [ -n "$a" ] && run_args+=("$a"); done < <(manifest_field "$CURRENT_DEST" '.run_args[]?')
  echo "    Running vendor installer as root: $run_app ${run_args[*]:-}"
  ensure_sudo || { [ -z "$stage" ] || "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"; return 1; }
  (
    start=$(date +%s)
    while :; do
      sleep 30; e=$(( $(date +%s) - start ))
      printf '    %s still running — %dm%02ds\n' "$run_app" $((e / 60)) $((e % 60))
    done
  ) &
  hb=$!
  "${INSTALLER_PREFIX[@]}" "$exe" ${run_args[@]+"${run_args[@]}"} </dev/null 2>&1 | sed 's/^/    /'
  rc="${PIPESTATUS[0]}"
  stop_vendor_heartbeat "$hb"
  [ "$rc" -eq 0 ] || echo "    ERROR: vendor installer exited $rc"
  [ -z "$stage" ] || "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
  return "$rc"
}

# The Parallels cask's supported unattended flow copies the product bundle,
# then runs its own inittool as root. Keep a previous bundle until init succeeds.
#
# The rename must be rename(2) itself: BSD mv would move the source INTO a
# directory an administrator created at the destination, and `mv -n` and
# `mv -f` do the same, so no mv form is equal. It was a /usr/bin/python3 call
# until 2026-12-12 (audit 15): on a Mac without the Command Line Tools that is
# a stub that opens an install dialog, and it loads the invoking user's site
# configuration as root. perl's rename is the same syscall; /usr/bin/perl is a
# real, SIP-protected binary with no stub, and `env -i` leaves it no
# PERL5OPT/PERL5LIB, so with no `use` in the program it reads no file but the
# program text. (The Nix profile carries no python3 to pin instead.)
exact_rename_app() {
  "${INSTALLER_PREFIX[@]}" /usr/bin/env -i /usr/bin/perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$1" "$2"
}

rollback_signed_product_app() {
  local installed="$1" old="$2" failed="$3"
  if [ -d "$installed" ] && ! exact_rename_app "$installed" "$failed"; then
    echo "    ERROR: could not retain failed bundle at $failed; previous bundle remains at $old"
    return 1
  fi
  if [ -d "$old" ]; then
    if ! exact_rename_app "$old" "$installed" || [ ! -d "$installed" ]; then
      echo "    ERROR: previous bundle could not be restored and remains at $old"
      return 1
    fi
    echo "    Previous app bundle restored; vendor system changes are not rolled back"
  else
    echo "    No previous app bundle to restore"
  fi
  [ ! -d "$failed" ] || echo "    Failed product bundle retained at $failed"
  return 0
}

product_initialized() {
  local app="$1"
  [ -d "$app" ] && [ -x "$app/Contents/MacOS/inittool" ] \
    && [ -x "$app/Contents/MacOS/prlctl" ]
}

finish_signed_product_app() {
  product_initialized "$1" || return 1
  "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$2"
}

install_signed_product_app() {
  local source="$1" app_name="$2" team="$3" stage="" staged installed old failed out="" got rc=0
  if [ "$app_name" != 'Parallels Desktop.app' ] || [ "$team" != '4C6364ACXT' ] || [ ! -d "$source" ]; then
    echo "    ERROR: signed product bundle or signing team is missing"
    return 1
  fi
  installed="/Applications/$app_name"
  # Measured 2026-10-15: Parallels services remain under its bundle after the
  # GUI exits. Refuse replacement for a live client or running VM, not those
  # persistent services. A failed VM query is an unsafe state, so fail closed.
  if [ -d "$installed" ]; then
    if ps -Ao comm= | /usr/bin/grep -F "$installed/Contents/MacOS/prl_client_app" >/dev/null; then
      echo "    ERROR: Parallels client is running; close it before replacing the app"
      return 1
    fi
    if [ ! -x "$installed/Contents/MacOS/prlctl" ]; then
      echo "    ERROR: cannot check Parallels VM state before replacing the app"
      return 1
    fi
    out=$(mktemp) || return 1
    # Activation runs as root, but this old bundle has not been verified. The
    # read-only VM query must run as the HOME owner, never with root privileges.
    if [ "$(id -u)" -eq 0 ]; then
      if [[ ! "$HOME_OWNER" =~ ^[0-9]+$ ]] || [ "$HOME_OWNER" -eq 0 ]; then
        rm -f "$out"
        echo "    ERROR: cannot identify a non-root user for the Parallels VM query"
        return 1
      fi
      bounded_capture 60 0.2 "$out" /usr/bin/sudo -n -u "#$HOME_OWNER" \
        "$installed/Contents/MacOS/prlctl" list --json
    else
      bounded_capture 60 0.2 "$out" "$installed/Contents/MacOS/prlctl" list --json
    fi
    rc=$?
    if [ "$rc" -ne 0 ] || ! jq -e 'type == "array" and length == 0' "$out" >/dev/null 2>&1; then
      rm -f "$out"
      echo "    ERROR: running VMs or unknown Parallels VM state; keeping the installed app"
      return 1
    fi
    rm -f "$out"
  fi
  ensure_sudo || return 1
  stage=$("${INSTALLER_PREFIX[@]}" /usr/bin/mktemp -d /private/var/tmp/install-apps-product.XXXXXX 2>/dev/null) || stage=""
  if [ -z "$stage" ]; then echo "    ERROR: could not stage product app as root"; return 1; fi
  staged="$stage/$app_name"; old="$stage/previous-$app_name"; failed="$stage/failed-$app_name"
  if ! "${INSTALLER_PREFIX[@]}" /usr/bin/ditto "$source" "$staged" \
     || ! "${INSTALLER_PREFIX[@]}" /usr/sbin/chown -R root:wheel "$stage" \
     || ! "${INSTALLER_PREFIX[@]}" /bin/chmod -R go-w "$stage" \
     || ! "${INSTALLER_PREFIX[@]}" /bin/chmod 755 "$stage" \
     || ! "${INSTALLER_PREFIX[@]}" /usr/bin/chflags nohidden "$staged"; then
    echo "    ERROR: could not secure the staged product app"
    "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
    return 1
  fi
  "${INSTALLER_PREFIX[@]}" /usr/bin/xattr -d com.apple.FinderInfo "$staged" 2>/dev/null || true
  # Measured 2026-10-15: /Applications is root:admin 0775. A deny-delete ACL
  # on this root-owned bundle travels with the rename, so an admin process
  # cannot swap the verified app while its fixed inittool is run as root.
  if ! "${INSTALLER_PREFIX[@]}" /bin/chmod +a 'group:admin deny delete' "$staged"; then
    echo "    ERROR: could not protect the staged app from replacement"
    "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
    return 1
  fi
  out=$(mktemp) || {
    "${INSTALLER_PREFIX[@]}" /bin/chmod -a 'group:admin deny delete' "$staged" 2>/dev/null || true
    "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
    return 1
  }
  bounded_capture 300 0.2 "$out" /usr/bin/codesign --verify --deep \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$staged"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    rm -f "$out"
    echo "    ERROR: product app failed Apple-anchored Developer ID team $team verification"
    "${INSTALLER_PREFIX[@]}" /bin/chmod -a 'group:admin deny delete' "$staged" 2>/dev/null || true
    "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
    return 1
  fi
  bounded_capture 60 0.2 "$out" /usr/bin/codesign -dv --verbose=2 "$staged"
  rc=$?
  got=$(sed -n 's/^TeamIdentifier=//p' "$out" | head -1)
  rm -f "$out"
  if [ "$rc" -ne 0 ] || [ "$got" != "$team" ] || [ ! -x "$staged/Contents/MacOS/inittool" ]; then
    echo "    ERROR: signed product has wrong team or no executable inittool"
    "${INSTALLER_PREFIX[@]}" /bin/chmod -a 'group:admin deny delete' "$staged" 2>/dev/null || true
    "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
    return 1
  fi
  echo "    Signature verified: $app_name, Developer ID team $team"
  if [ -d "$installed" ]; then
    if ! "${INSTALLER_PREFIX[@]}" /bin/mv "$installed" "$old"; then
      echo "    ERROR: could not preserve the previous product app"
      "${INSTALLER_PREFIX[@]}" /bin/chmod -a 'group:admin deny delete' "$staged" 2>/dev/null || true
      "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
      return 1
    fi
  fi
  # rename(2) never nests into an admin-created destination directory; BSD
  # mv would, even though the source bundle itself has a deny-delete ACL.
  if ! exact_rename_app "$staged" "$installed"; then
    if [ -d "$old" ] && ! exact_rename_app "$old" "$installed"; then
      echo "    ERROR: previous bundle could not be restored; retained at $old"
      return 1
    fi
    echo "    ERROR: could not place the signed product app"
    "${INSTALLER_PREFIX[@]}" /bin/chmod -a 'group:admin deny delete' "$staged" 2>/dev/null || true
    "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$stage"
    return 1
  fi
  echo "    Initializing signed product as root: $app_name"
  "${INSTALLER_PREFIX[@]}" "$installed/Contents/MacOS/inittool" init </dev/null 2>&1 | sed 's/^/    /'
  rc="${PIPESTATUS[0]}"
  if [ "$rc" -eq 0 ] && ! product_initialized "$installed"; then
    echo "    ERROR: product initialization returned success without its required executables"
    rc=1
  fi
  if [ -d "$installed" ] && ! "${INSTALLER_PREFIX[@]}" /bin/chmod -a 'group:admin deny delete' "$installed"; then
    echo "    ERROR: could not remove the temporary app protection"
    rc=1
  fi
  if [ "$rc" -ne 0 ]; then
    echo "    ERROR: product initialization or verification failed ($rc)"
    rollback_signed_product_app "$installed" "$old" "$failed" || return 1
    return 1
  fi
  if ! finish_signed_product_app "$installed" "$stage"; then
    echo "    ERROR: initialized product is incomplete or previous bundle cleanup failed; backup remains at $old if present"
    return 1
  fi
  return 0
}

# Handles any hdiutil-mountable disk image — .dmg and .iso alike. macOS mounts
# an ISO9660/UDF image exactly like a DMG (a /Volumes mount point with the app
# or embedded pkg inside), so the attach/find/detach flow is format-agnostic.
install_dmg() {
  local dmg="$1"
  local label; label="$(basename "$dmg")"; label="${label%.*}"
  echo "  Installing from disk image: $label"

  local mount_point image_stage="" image="$dmg" image_root=false expected actual
  # Measured 2026-10-15: the supplied Parallels image matched the published
  # cask hash; its Install.app --install exited 19. Mount pinned root-owned
  # bytes read-only before copying and initializing only the product app.
  if [ "$(manifest_field "$CURRENT_DEST" '.inittool_init')" = true ]; then
    expected=$(manifest_field "$CURRENT_DEST" '.sha256')
    if [[ ! "$expected" =~ ^[0-9a-fA-F]{64}$ ]] \
       || [ -z "$(manifest_field "$CURRENT_DEST" '.install_team_id')" ] \
       || [ -z "$(manifest_field "$CURRENT_DEST" '.install_app')" ] \
       || [ -n "$(manifest_field "$CURRENT_DEST" '.run')" ] \
       || [ -n "$(manifest_field "$CURRENT_DEST" '.embedded_pkg')" ]; then
      echo "    ERROR: product initialization requires a pinned SHA-256 and signed product app"
      return 1
    fi
    if ! ensure_sudo; then
      return 1
    fi
    image_stage=$("${INSTALLER_PREFIX[@]}" /usr/bin/mktemp -d /private/var/tmp/install-apps-image.XXXXXX 2>/dev/null) || image_stage=""
    if [ -z "$image_stage" ]; then
      echo "    ERROR: could not create root-owned image staging directory"
      return 1
    fi
    image="$image_stage/$(basename "$dmg")"
    if ! "${INSTALLER_PREFIX[@]}" /usr/bin/ditto "$dmg" "$image" \
       || ! "${INSTALLER_PREFIX[@]}" /usr/sbin/chown -R root:wheel "$image_stage" \
       || ! "${INSTALLER_PREFIX[@]}" /bin/chmod -R go-w "$image_stage" \
       || ! "${INSTALLER_PREFIX[@]}" /bin/chmod 755 "$image_stage"; then
      echo "    ERROR: could not secure the staged disk image"
      "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$image_stage"
      return 1
    fi
    actual=$(/usr/bin/shasum -a 256 "$image" 2>/dev/null)
    actual="${actual%% *}"
    if [ "${actual,,}" != "${expected,,}" ]; then
      echo "    ERROR: staged disk image differs from its pinned SHA-256; not initializing its product"
      "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$image_stage"
      return 1
    fi
    image_root=true
  fi
  # An image installer-trust staged under root (rule 2) is attached and
  # detached by root as well, so its mount cannot be swapped by the user
  # between the checks below and the copy or install that follows them.
  [ -z "${TRUST_STAGE_DIR:-}" ] || image_root=true
  local -a attach_prefix=()
  [ "$image_root" != true ] || attach_prefix=("${INSTALLER_PREFIX[@]}")
  mount_point=$("${attach_prefix[@]}" hdiutil attach -readonly -nobrowse -noverify -noautoopen "$image" 2>/dev/null \
    | grep '/Volumes/' | tail -1 | awk -F'\t' '{print $NF}')

  if [ -z "$mount_point" ]; then
    echo "    ERROR: Failed to mount $dmg"
    [ -z "$image_stage" ] || "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$image_stage"
    return 1
  fi

  local embedded_pkg; embedded_pkg=$(manifest_field "$CURRENT_DEST" '.embedded_pkg')
  if [ -n "$embedded_pkg" ]; then
    local pkg_path="$mount_point/$embedded_pkg" pkg_team rc=0
    pkg_team=$(trust_role_team "$CURRENT_DEST" pkg_team_id)
    case "$embedded_pkg" in
      /*|*..*|'') echo "    ERROR: invalid embedded package path"; detach_image "$mount_point" "$image_root"; return 1 ;;
    esac
    if [[ ! "$pkg_team" =~ ^[A-Z0-9]{10}$ ]]; then
      echo "    ERROR: embedded package needs a ten-character signing team ID"
      detach_image "$mount_point" "$image_root"
      return 1
    fi
    if [ ! -f "$pkg_path" ]; then
      echo "    ERROR: declared embedded package not found: $embedded_pkg"
      detach_image "$mount_point" "$image_root"
      return 1
    fi
    # Signature, team and Gatekeeper (installer-trust.sh); staged under root
    # first when the image was mounted by the user.
    if ! trust_embedded_pkg "$pkg_path" "$([ "$image_root" = true ] && echo 1 || echo 0)"; then
      trust_unstage_extra
      detach_image "$mount_point" "$image_root"
      return 1
    fi
    echo "    Installing signed embedded package: $embedded_pkg"
    run_installer "$TRUST_EMBEDDED" || rc=$?
    trust_unstage_extra
    detach_image "$mount_point" "$image_root"
    return "$rc"
  fi

  if [ "$(manifest_field "$CURRENT_DEST" '.inittool_init')" = true ]; then
    local app_name team rc=0
    app_name=$(manifest_field "$CURRENT_DEST" '.install_app')
    team=$(manifest_field "$CURRENT_DEST" '.install_team_id')
    install_signed_product_app "$mount_point/$app_name" "$app_name" "$team" || rc=$?
    if detach_image "$mount_point" "$image_root"; then
      [ -z "$image_stage" ] || "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$image_stage"
    else
      echo "    ERROR: staged product image remains mounted at $mount_point; leaving its root-owned source intact"
      rc=1
    fi
    return "$rc"
  fi

  # A vendor installer app the manifest declares is RUN, not copied -- see
  # run_vendor_app. On failure the image stays cached for the next switch.
  local run_app; run_app=$(manifest_field "$CURRENT_DEST" '.run')
  if [ -n "$run_app" ]; then
    local rc=0
    run_vendor_app "$mount_point/$run_app" || rc=$?
    if detach_image "$mount_point" "$image_root"; then
      [ -z "$image_stage" ] || "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$image_stage"
    else
      echo "    ERROR: staged vendor image remains mounted at $mount_point; leaving its root-owned source intact"
      rc=1
    fi
    return "$rc"
  fi

  # Install the DMG's payload, preferring the volume root: subfolders hold
  # helpers that must not be mistaken for the product (macFUSE ships "Install
  # macFUSE.pkg" at root but also "Extras/Uninstaller.app" + "Extras/macFUSE
  # X.pkg" -- searching at any depth would copy the Uninstaller instead). Scan
  # root first, descend one level only if it holds nothing.
  #
  # pkg_rc tracks whether the PKG install actually succeeded; `found` only
  # means "there was something to install", so a failed installer(8) run
  # propagates non-zero instead of being recorded as installed (OpenVPN once
  # recorded a bogus __NONE__ marker after its embedded PKG failed).
  local found=0 pkg_rc=0 depth
  local copy_rc
  for depth in 1 2; do
    copy_rc=0; copy_apps "$mount_point" "$depth" || copy_rc=$?
    if [ "$copy_rc" -eq 0 ]; then found=1; break; fi
    # Found but not installed: copy_apps said why; no second copy, no pkg.
    if [ "$copy_rc" -eq 2 ]; then detach_image "$mount_point" "$image_root"; return 1; fi

    while IFS= read -r -d '' pkg; do
      if is_wrong_arch "$pkg"; then
        echo "    Skipping embedded PKG (built for other arch, host is $HOST_ARCH): $(basename "$pkg")"
        continue
      fi
      echo "    Found embedded PKG: $(basename "$pkg")"
      found=1
      # Every pkg in an image is authenticated on its own (installer-trust.sh):
      # this loop used to install whatever *.pkg the volume held, as root.
      if ! trust_embedded_pkg "$pkg" "$([ "$image_root" = true ] && echo 1 || echo 0)"; then
        pkg_rc=1
        continue
      fi
      forget_orphaned_receipts "$TRUST_EMBEDDED"
      if ! run_installer "$TRUST_EMBEDDED"; then
        echo "    ERROR: embedded PKG install failed: $(basename "$pkg")"
        pkg_rc=1
      fi
    done < <(/usr/bin/find "$mount_point" -maxdepth "$depth" -name '*.pkg' -print0 2>/dev/null)
    [ "$found" -eq 1 ] && break
  done

  trust_unstage_extra
  detach_image "$mount_point" "$image_root"

  if [ "$found" -eq 0 ]; then
    echo "    WARNING: no .app or .pkg found in $dmg"
    return 1
  fi
  return "$pkg_rc"
}

# A vendor installer can leave a helper with its cwd on the volume; force
# the second attempt rather than leave a stale mount behind every switch.
detach_image() {
  local -a detach_prefix=()
  [ "${2:-false}" != true ] || detach_prefix=("${INSTALLER_PREFIX[@]}")
  "${detach_prefix[@]}" hdiutil detach "$1" -quiet 2>/dev/null \
    || "${detach_prefix[@]}" hdiutil detach "$1" -force -quiet 2>/dev/null \
    || { [ "${2:-false}" != true ]; }
}

# ── "Already current" short-circuit for PKGs ────────────────────────────────
# installer(8) has no idempotent path: a pkg matching an existing receipt is
# rerun as an "upgrade", and some vendors' scripts (Zoom's) then exit non-zero
# when the app is unchanged/running, so it's marked failed and retried on
# EVERY rebuild -- worse, a self-updating app can drift newer than our cached
# pkg, making that reinstall a pointless downgrade attempt. Avoided by reading
# receipts first: current if every component has a receipt >= the pkg's
# version and its .app bundle(s) are present.

# Emit "<identifier> <version>" per component <pkg-info>. Reads only the small
# PackageInfo XML members (never the Payload). The space in ' version="' keeps it
# from matching format-version="...".
pkg_components() {
  local pkg="$1" tmp
  tmp=$(mktemp -d) || return 0
  xar_metadata "$pkg" '(^|/)PackageInfo$' "$tmp"
  local f line id ver
  while IFS= read -r -d '' f; do
    line=$(grep -m1 '<pkg-info' "$f" 2>/dev/null) || continue
    id=$(printf '%s' "$line"  | sed -nE 's/.*identifier="([^"]+)".*/\1/p')
    ver=$(printf '%s' "$line" | sed -nE 's/.* version="([^"]+)".*/\1/p')
    [ -n "$id" ] && [ -n "$ver" ] && printf '%s %s\n' "$id" "$ver"
  done < <(/usr/bin/find "$tmp" -name PackageInfo -print0 2>/dev/null)
  rm -rf "$tmp"
}

# Basenames of the top-level .app(s) a pkg's components own, per their receipts.
# pkgutil --files lists paths relative to each receipt's install-location, so a
# top-level bundle has no slash (or sits directly under Applications/); nested
# helper .apps inside the bundle carry deeper paths and are excluded.
pkg_app_names() {
  local pkg="$1" id _v
  while read -r id _v; do
    [ -z "$id" ] && continue
    /usr/sbin/pkgutil --files "$id" --only-dirs 2>/dev/null \
      | grep -E '^[^/]+\.app$|^Applications/[^/]+\.app$'
  done < <(pkg_components "$pkg") | sed -E 's#.*/##' | sort -u
}

# True when every component already has a receipt at version >= the pkg's and
# each owned .app exists. Conservative: a missing receipt, an older receipt, an
# unreadable pkg, or a missing app all return false so the normal install runs.
pkg_already_satisfied() {
  local pkg="$1"
  command -v /usr/sbin/pkgutil >/dev/null 2>&1 || return 1
  local found=0 id ver inst newest
  while read -r id ver; do
    [ -z "$id" ] && continue
    found=1
    inst=$(/usr/sbin/pkgutil --pkg-info "$id" 2>/dev/null | awk -F': ' '/^version:/{print $2}')
    [ -z "$inst" ] && return 1                          # component never installed
    newest=$(printf '%s\n%s\n' "$ver" "$inst" | sort -V | tail -1)
    [ "$newest" = "$inst" ] || return 1                 # installed older -> let upgrade run
  done < <(pkg_components "$pkg")
  [ "$found" -eq 1 ] || return 1                        # couldn't parse any component
  local app
  while IFS= read -r app; do
    [ -z "$app" ] && continue
    [ -d "/Applications/$app" ] || return 1             # receipt present but app gone
  done < <(pkg_app_names "$pkg")
  return 0
}

install_pkg() {
  local pkg="$1"
  if is_wrong_arch "$pkg"; then
    echo "  Skipping PKG (built for other arch, host is $HOST_ARCH): $(basename "$pkg")"
    return 0
  fi
  echo "  Installing PKG: $(basename "$pkg" .pkg)"
  forget_orphaned_receipts "$pkg"
  run_installer "$pkg"
}

# human_kb <kilobytes>: the coarsest unit that does not truncate to zero --
# integer GB printed "0 GB free, about 0 GB needed" on the short-volume test
# (2026-09-12), which is exactly the number the message exists to give.
human_kb() {
  awk -v k="$1" 'BEGIN {
    if      (k >= 1048576) printf "%.1f GB", k / 1048576
    else if (k >= 1024)    printf "%d MB", k / 1024
    else                   printf "%d KB", k
  }'
}

# Apple's signed-archive format. xip --expand verifies the signature and
# unpacks in cwd. Xcode is the ONLY xip this installs: an archive can carry
# anything, and a generic "move whatever it expanded to into /Applications"
# branch would give this script a power no manifest entry asks for.
#
# The cwd is a staging directory (see below for where), not the apps folder
# itself, because an expand straight into the destination is not atomic and
# both halves of that were measured. xip will not overwrite: with an Xcode.app
# already present on 2026-09-10 it wrote "Xcode 1.app" beside it (the registry
# record from that run lists both bundles). And an expand that stops half way
# -- a killed switch, a full disk -- leaves a PARTIAL bundle under the FINAL
# name, which fetch-installers' ProductBuildVersion check can then read as a
# current Xcode and never re-download. Staging apart and moving the finished
# bundle in keeps the apps folder holding only the old bundle or the whole new
# one, and a failure leaves the old one exactly as it was. Until 2026-12-12 the
# staging directory was $APPS_ROOT/.xcode-expand.<pid> so that the final `mv`
# was a same-volume rename; it moved to root's own directory under
# /private/var/tmp (same volume on both Macs, so still a rename) because an
# administrator can write to /Applications while root expands. The ~30 GB is
# still moved, not copied.
#
# APPS_ROOT (defined with copy_apps) and XIP_BIN are parameters with
# production defaults purely so this body can be exercised: a synthetic xip
# cannot be expanded (xip refuses an archive Apple did not sign), so the only
# way to run the replace-and-verify logic at all is a stub expander against a
# scratch root. Nothing sets them in production.
XIP_BIN="${XIP_BIN:-/usr/bin/xip}"
# The expander for an Apple Encrypted Archive (macOS 27.3 has it; see
# archive_is_aea). Chosen by the file's first bytes below. It takes no output
# argument; that it writes into the cwd, as xip does, is NOT yet measured on
# a real archive, and if it writes anywhere else the complete-bundle check
# after it fails and nothing is installed.
AEA_BIN="${AEA_BIN:-/usr/bin/archiveutil}"
# xip(1) refuses an archive Apple did not sign before it writes a byte.
# Whether `archiveutil extractXcodeAEA` does is not measured, and this runs as
# root on a file from a cache the user can write. So an .aea is untrusted until
# proved otherwise, and since 2026-12-12 an .xip is treated the same way
# (security audit 13: it was expanded under $APPS_ROOT and installed on xip's
# word alone). Both go through three steps. The archive is expanded in a
# directory of root's own under /private/var/tmp, never under $APPS_ROOT:
# /Applications is writable by the admin group, so a staging directory there
# could be swapped for a link before the expand or for another bundle after
# the check. The expanded tree is given to root and made unwritable by anyone
# else, because an archive carries an owner and a mode per file and a code
# signature seals neither. And the bundle must satisfy Xcode's own designated
# requirement before it is moved into place (xcode_gate_bundle). A refused
# archive is remembered by size and mtime, so it is not expanded again at every
# switch. No version floor is applied: the manifest's Xcode entry carries no
# minimum version to compare against.
XCODE_REQUIREMENT='identifier "com.apple.dt.Xcode" and anchor apple'
XCODE_CODESIGN="${XCODE_CODESIGN:-/usr/bin/codesign}"
XCODE_VERIFY_SECS="${XCODE_VERIFY_SECS:-600}"   # the installed 27C47 passes in 16 s
# The name says AEA for the commit that added it; it stages every Xcode archive.
XCODE_AEA_STAGE_ROOT="${XCODE_AEA_STAGE_ROOT:-/private/var/tmp}"

# xcode_gate_bundle <staging dir> <archive fingerprint> <refused-record file>:
# the checks an expanded Xcode.app passes before it replaces the installed one,
# for an .xip and an .aea alike. Returns 1 with an ERROR line when it is not
# acceptable; the caller removes the staging directory.
xcode_gate_bundle() {
  local tmp="$1" fp="$2" refused="$3" sig_out sig_rc=0
  # The bundle itself must be a directory. codesign follows a link, so an
  # archive holding one symlink named Xcode.app, pointing at a genuine Xcode
  # the user owns, would pass every check below and be moved into place as
  # a link to something the user can edit (measured: verify returns 0).
  if [ -L "$tmp/Xcode.app" ] || [ ! -d "$tmp/Xcode.app" ]; then
    echo "    ERROR: the expanded Xcode.app is not a directory of its own — $APPS_ROOT unchanged"
    return 1
  fi
  # Owner first, then modes and ACLs: no write bit for anyone else, no
  # access-control entry an archive may carry per file, and no setuid or
  # setgid bit at all, since a genuine Xcode file marked setuid in the
  # archive would otherwise become a setuid-root one here.
  # The system's own chown and chmod, by path (2026-12-20): activation's PATH
  # has the Nix profile first, where chmod is GNU's and has no -N, so a real
  # switch failed here and installed no Xcode. The test ran with /bin first.
  if ! { { [ "$(id -u)" -ne 0 ] || /usr/sbin/chown -hR root:wheel "$tmp/Xcode.app"; } \
         && /bin/chmod -R go-w,a-s "$tmp/Xcode.app" && /bin/chmod -R -N "$tmp/Xcode.app"; }; then
    echo "    ERROR: could not take ownership of the expanded bundle — $APPS_ROOT unchanged"
    return 1
  fi
  sig_out="$(mktemp -t xcode-verify.XXXXXX)" || return 1
  echo "    Verifying the expanded bundle is Apple's Xcode (codesign, several minutes)"
  bounded_capture "$XCODE_VERIFY_SECS" 2 "$sig_out" "$XCODE_CODESIGN" --verify --deep --strict \
    -R="$XCODE_REQUIREMENT" "$tmp/Xcode.app" || sig_rc=$?
  if [ "$sig_rc" -ne 0 ]; then
    if [ "$sig_rc" -eq 124 ]; then echo "    ERROR: the signature check did not finish in ${XCODE_VERIFY_SECS}s — $APPS_ROOT unchanged"
    else
      echo "    ERROR: the expanded bundle is not signed as Apple's Xcode — $APPS_ROOT unchanged"
      [ -z "$fp" ] || printf '%s\n' "$fp" > "$refused" 2>/dev/null || true
    fi
    sed 's/^/      /' "$sig_out" 2>/dev/null | tail -5
    rm -f "$sig_out"
    return 1
  fi
  rm -f "$sig_out" "$refused"
  return 0
}

# xip_stage <archive> <dir>: a root-owned copy of the Xcode archive inside <dir>
# (a directory only the caller can enter), printed on stdout. The cache the
# archive sits in is the user's: until 2026-12-13 root looked at four bytes of
# it to choose the expander and then ran that expander on bytes the user could
# still change (security review M2), so the .xip was exempt from the staging
# every other kind gets. A clone (`cp -c`, copy-on-write, no space and no
# time for 2 GB) is tried first; `-R -P` so a link at the source is copied AS a
# link and refused below, never followed. Where a clone is not possible (another
# volume) the bytes are read with the user's rights and written by root
# (trust_read_as_user, as trust_copy_in does), after a free-space check. The
# copy is root's, mode 0600, in a directory nobody else can enter.
XIP_CP="${XIP_CP:-/bin/cp}"
xip_stage() {
  local src="$1" d="$2" dst kb free_kb prc
  dst="$d/$(basename "$src")"
  if [ -L "$src" ] || [ ! -f "$src" ]; then
    echo "    ERROR: $(basename "$src") in the cache is not a regular file; not staged" >&2
    return 1
  fi
  if "$XIP_CP" -c -R -P "$src" "$dst" 2>/dev/null && [ -f "$dst" ] && [ ! -L "$dst" ]; then
    :
  else
    rm -rf "$dst"
    kb=$(( $(/usr/bin/stat -f %z "$src" 2>/dev/null || echo 0) / 1024 + 1 ))
    free_kb=$(df -k "$d" 2>/dev/null | awk 'NR == 2 { print $4 }')
    case "$free_kb" in ''|*[!0-9]*) free_kb=0 ;; esac
    if [ "$free_kb" -gt 0 ] && [ "$free_kb" -lt "$kb" ]; then
      echo "    ERROR: not enough free space to stage the archive ($(human_kb "$free_kb") free under $d, about $(human_kb "$kb") needed; a copy-on-write clone was not possible) — nothing expanded" >&2
      return 1
    fi
    trust_read_as_user "$src" | { umask 077; /bin/cat > "$dst"; }
    prc=("${PIPESTATUS[@]}")
    if [ "${prc[0]}" -ne 0 ] || [ "${prc[1]}" -ne 0 ] || [ ! -f "$dst" ] || [ -L "$dst" ]; then
      echo "    ERROR: could not stage $(basename "$src") under root" >&2
      rm -rf "$dst"
      return 1
    fi
  fi
  # A clone can carry the source's owner: root's and private before anything
  # else looks at it. The directory is closed to everyone else already.
  if ! { chmod 0600 "$dst" && { [ "$(id -u)" -ne 0 ] || chown -h root:wheel "$dst"; }; }; then
    echo "    ERROR: could not secure the staged $(basename "$src")" >&2
    return 1
  fi
  printf '%s\n' "$dst"
}

install_xip() {
  local xip="$1" expander=("$XIP_BIN" --expand) staged srcd
  echo "  Expanding XIP: $(basename "$xip" .xip)"

  case "$(basename "$xip" | tr '[:upper:]' '[:lower:]')" in
    *xcode*) ;;
    *) echo "    ERROR: only Xcode xips are supported (nothing else in the manifest is one)"; return 1 ;;
  esac

  # Sweep what an older version of this function left under $APPS_ROOT: it
  # staged an .xip there, named after its pid, so a switch killed mid-expand
  # leaked up to 30 GB for good. Nothing stages there any more. A literal glob:
  # no-op when nothing matches, and it can only ever match this script's own
  # prefix.
  rm -rf "$APPS_ROOT"/.xcode-expand.* 2>/dev/null

  # Free space, before anything is unpacked: the expanded bundle is roughly
  # the size of the one already installed, and it has to coexist with it until
  # the final mv. A short volume is the other way the old "partial bundle under
  # the final name" state was reached.
  local need_kb free_kb
  need_kb=$(du -sk "$APPS_ROOT/Xcode.app" 2>/dev/null | cut -f1)
  case "$need_kb" in ''|*[!0-9]*) need_kb=0 ;; esac
  if [ "$need_kb" -gt 0 ]; then
    free_kb=$(df -k "$APPS_ROOT" 2>/dev/null | awk 'NR == 2 { print $4 }')
    case "$free_kb" in ''|*[!0-9]*) free_kb=0 ;; esac
    if [ "$free_kb" -gt 0 ] && [ "$free_kb" -lt "$need_kb" ]; then
      echo "    ERROR: not enough free space to expand ($(human_kb "$free_kb") free, about $(human_kb "$need_kb") needed) — nothing expanded"
      return 1
    fi
  fi

  local tmp archive_fp="" refused="$STATE_DIR/xcode-aea.refused"
  # A killed run's directory here is ours by owner; nobody else's is touched.
  find "$XCODE_AEA_STAGE_ROOT" -maxdepth 1 -type d -name 'xcode-expand.*' -user "$(id -u)" -exec rm -rf {} + 2>/dev/null
  archive_fp="$(/usr/bin/stat -f '%z|%m' "$xip" 2>/dev/null)"
  if [ -n "$archive_fp" ] && [ "$(cat "$refused" 2>/dev/null)" = "$archive_fp" ]; then
    echo "    ERROR: this archive already failed the signature check and is not expanded again — delete $xip to fetch a new one"
    return 1
  fi
  # The archive is copied into a directory of root's own and only that copy
  # is looked at and expanded (xip_stage); the refusal record above stays
  # keyed on the cached file's size and mtime.
  if ! srcd="$(mktemp -d "$XCODE_AEA_STAGE_ROOT/xcode-expand.XXXXXX")"; then
    echo "    ERROR: could not create a staging directory under $XCODE_AEA_STAGE_ROOT"
    return 1
  fi
  if ! staged="$(xip_stage "$xip" "$srcd")"; then
    rm -rf "$srcd"
    return 1
  fi
  if archive_is_aea "$staged"; then expander=("$AEA_BIN" extractXcodeAEA); fi
  if ! tmp="$(mktemp -d "$XCODE_AEA_STAGE_ROOT/xcode-expand.XXXXXX")"; then
    echo "    ERROR: could not create a staging directory under $XCODE_AEA_STAGE_ROOT"
    rm -rf "$srcd"
    return 1
  fi

  # xip(1) prints NOTHING until finished, and a ~2 GB Xcode takes many minutes
  # -- reported as a hung activation on 2026-08-25 while it was quietly working
  # at 38% CPU. xip has no progress option, so report it ourselves: the .app
  # growing in the staging directory IS the progress. Percentage needs a total
  # xip can't give us, so the previous build's size is the estimate when an
  # existing Xcode.app is present (capped at 99% so a larger build never
  # prints nonsense), else a plain size + elapsed readout.
  local expected_kb="$need_kb" expected_h="" progress_pid=0 rc=0
  # Render the baseline with du -sh rather than integer-dividing to GB:
  # kb/1024/1024 truncates, so anything under 1 GB printed as "~0G".
  expected_h=$(du -sh "$APPS_ROOT/Xcode.app" 2>/dev/null | cut -f1 | tr -d ' ')

  (
    start=$(date +%s)
    while :; do
      sleep 20
      newapp=$(/usr/bin/find "$tmp" -maxdepth 1 -name '*.app' 2>/dev/null | head -1)
      [ -n "$newapp" ] || continue
      kb=$(du -sk "$newapp" 2>/dev/null | cut -f1) || continue
      [ -n "$kb" ] || continue
      elapsed=$(( $(date +%s) - start ))
      if [ "$expected_kb" -gt 0 ]; then
        pct=$(( kb * 100 / expected_kb )); [ "$pct" -gt 99 ] && pct=99
        printf '    expanding %s: %s of ~%s (%s%%) — %dm%02ds\n' \
          "$(basename "$newapp")" "$(du -sh "$newapp" 2>/dev/null | cut -f1 | tr -d ' ')" \
          "${expected_h:-?}" "$pct" $((elapsed / 60)) $((elapsed % 60))
      else
        printf '    expanding %s: %s so far — %dm%02ds\n' \
          "$(basename "$newapp")" "$(du -sh "$newapp" 2>/dev/null | cut -f1 | tr -d ' ')" \
          $((elapsed / 60)) $((elapsed % 60))
      fi
    done
  ) &
  progress_pid=$!

  # `exit "${PIPESTATUS[0]}"` so the subshell reports XIP's status, not sed's —
  # without it a failed expansion was masked by the always-successful pager.
  (cd "$tmp" && "${expander[@]}" "$staged" 2>&1 | sed 's/^/    /'; exit "${PIPESTATUS[0]}") || rc=1

  kill "$progress_pid" 2>/dev/null
  wait "$progress_pid" 2>/dev/null

  if [ "$rc" -ne 0 ]; then
    rm -rf "$tmp" "$srcd"
    echo "    ERROR: failed to expand $xip with ${expander[*]} ($APPS_ROOT unchanged)"
    return 1
  fi

  # Xcode betas expand as "Xcode-beta.app"; normalise INSIDE the staging
  # directory, so the one `mv` below is everything $APPS_ROOT sees. The name is
  # what xcode-select, Spotlight and the fetch's build check read, and
  # run_with_app_diff snapshots /Applications after this returns, so the
  # registry records the final name automatically.
  if [ -d "$tmp/Xcode-beta.app" ] && [ ! -d "$tmp/Xcode.app" ]; then
    mv "$tmp/Xcode-beta.app" "$tmp/Xcode.app"
  fi
  # A complete Xcode has both plists; version.plist is the one carrying
  # ProductBuildVersion, which is exactly what a later fetch reads to decide
  # the installed build is current. Refusing to install a bundle without it is
  # what keeps a truncated expand from being mistaken for a real Xcode.
  if [ ! -f "$tmp/Xcode.app/Contents/Info.plist" ] || [ ! -f "$tmp/Xcode.app/Contents/version.plist" ]; then
    echo "    ERROR: the expanded bundle is not a complete Xcode (Contents/Info.plist + version.plist missing) — $APPS_ROOT unchanged"
    rm -rf "$tmp" "$srcd"
    return 1
  fi
  if ! xcode_gate_bundle "$tmp" "$archive_fp" "$refused"; then
    rm -rf "$tmp" "$srcd"
    return 1
  fi
  echo "    Installing Xcode.app (replacing any previous one)"
  if ! swap_into_place "$tmp/Xcode.app" "${APPS_ROOT:?}/Xcode.app"; then
    echo "    ERROR: could not move the expanded Xcode into $APPS_ROOT; the previous one (if any) is in place"
    rm -rf "$tmp" "$srcd"
    return 1
  fi
  rm -rf "$tmp" "$srcd"
  # The developer directory is NOT set from here: this function runs inside
  # run_with_app_diff's /Applications snapshot window, which for Xcode is tens
  # of minutes, and anything xcodebuild's first launch (or Keystone, or MAU)
  # touched meanwhile would be recorded as produced by this installer and
  # become trashable later. The post-loop call does it once, after the window
  # closes (2026-09-12, fresh-context review).
  return 0
}

# The developer directory, the licence and the first-launch tasks (2026-09-12).
# Nothing in this repo ran xcode-select or xcodebuild before (git grep: no
# call site anywhere), and bootstrap.sh installs the Command Line Tools first
# -- so on a fresh Mac `xcode-select -p` keeps naming
# /Library/Developer/CommandLineTools after Xcode is installed, `xcrun --find
# safari-web-extension-converter` fails forever, and tools-update.sh skips the
# Claude for Safari build with a message ("open Xcode once") that does not
# name the actual remedy. Called after an Xcode install, and once per run for
# a Mac that already has Xcode but is still pointed at the CLT.
#
# Root never executes anything from the Xcode bundle (2026-12-13, security
# review H3): /Applications is root:admin 0775, so an admin-user process can
# rename Xcode.app aside and put its own in its place, and /usr/bin/xcodebuild
# and `xcode-select -s` run or select whatever sits there -- a check before
# the call is a race, not a guard. This function therefore never runs
# xcodebuild or xcode-select -s as root. The status check needs no privileges
# and runs as the user (a root run drops to the home's owner); when the
# developer directory or the first-launch gate needs root, it prints the
# exact `sudo` line for the owner to run once, which is what a user shell
# always did. It changes nothing and cannot fail a switch.
XCODE_XCODEBUILD="${XCODE_XCODEBUILD:-/usr/bin/xcodebuild}"
XCODE_SELECT="${XCODE_SELECT:-/usr/bin/xcode-select}"
xcode_first_launch_clean() {
  local -a as_user=()
  if [ "$(id -u)" = 0 ]; then
    [[ "$HOME_OWNER" =~ ^[0-9]+$ ]] && [ "$HOME_OWNER" != 0 ] || return 1
    as_user=(/usr/bin/sudo -n -u "#$HOME_OWNER" --)
  fi
  run_bounded 60 ${as_user[@]+"${as_user[@]}"} "$XCODE_XCODEBUILD" -checkFirstLaunchStatus
}
xcode_prepare_developer_dir() {
  local dev="${APPS_ROOT:-/Applications}/Xcode.app/Contents/Developer" cur
  [ -d "$dev" ] || return 0
  cur=$("$XCODE_SELECT" -p 2>/dev/null || true)
  # Already selected AND past both first-run gates: nothing to do.
  if [ "$cur" = "$dev" ] && xcode_first_launch_clean; then
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] would tell the owner to point the developer directory at $dev (now: ${cur:-unset}), accept the licence and run the first-launch tasks"
    return 0
  fi
  if [ "$cur" = "$dev" ]; then echo "  Xcode: its licence or first-launch tasks are not done. Run once:"
  else echo "  Xcode: the developer directory is ${cur:-unset}. Run once:"; fi
  echo "    sudo xcode-select -s $dev && sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch"
  return 0
}

# A .zip distributing a .app bundle (TablePro was one until it moved to its
# dmg on 2026-10-25; a vendor that ships only a zip still is).
# Extract to a temp dir and copy the top-level .app(s) into /Applications — the
# same drag-install path as install_dmg. macOS "__MACOSX" cruft never matches
# *.app at depth 1, so the real bundle is the one picked.
#
# `ditto -xk`, not `unzip` (2026-09-08): a zip made on macOS stores each item's
# metadata as an AppleDouble member, either in place ("._<name>", which is what
# `ditto -c -k` without --norsrc writes) or under "__MACOSX/". unzip writes
# those out as REAL files inside the bundle, which breaks its code seal and
# makes Gatekeeper report the app as damaged (TablePro); ditto merges them back
# into xattrs where they belong, which is also how Homebrew Cask unpacks a zip.
install_zip() {
  local zip="$1"
  echo "  Installing from zip: $(basename "$zip" .zip)"
  local tmp; tmp=$(mktemp -d) || { echo "    ERROR: mktemp failed"; return 1; }
  if ! /usr/bin/ditto -xk "$zip" "$tmp" 2>/dev/null; then
    echo "    ERROR: failed to extract $zip"; rm -rf "$tmp"; return 1
  fi
  # A zip whose payload is a vendor installer app is RUN, not
  # copied, exactly like the disk-image case.
  local run_app; run_app=$(manifest_field "$CURRENT_DEST" '.run')
  if [ -n "$run_app" ]; then
    local rc=0
    run_vendor_app "$tmp/$run_app" || rc=$?
    rm -rf "$tmp"
    return "$rc"
  fi
  local found=0 depth
  local copy_rc
  for depth in 1 2; do
    copy_rc=0; copy_apps "$tmp" "$depth" || copy_rc=$?
    if [ "$copy_rc" -eq 0 ]; then found=1; break; fi
    if [ "$copy_rc" -eq 2 ]; then rm -rf "$tmp"; return 1; fi
  done
  rm -rf "$tmp"
  if [ "$found" -eq 0 ]; then
    echo "    WARNING: no .app found in $zip"; return 1
  fi
  return 0
}

# A Mac App Store entry (kind .mas). The cached "installer" is the one-line
# marker fetch-installers left (mas_id=<id>); the bytes come from the Store.
# See the header for the whole shape. Three things are load-bearing here.
# (1) `mas get`, not `mas install`: get acquires AND installs a free app,
#     which is what a fresh Mac needs; install only works for an app the
#     account has already got (mas 7.0.0, measured 2026-09-08).
# (2) It runs AS ROOT, exactly like installer(8) -- mas says so itself
#     ("Requires root privileges to get apps") and resolves the console
#     user's App Store session on its own, so no launchctl asuser dance.
# (3) Its output is the only place a missing sign-in appears, so the run is
#     bounded WITH its output kept (bounded_capture), never run_bounded.
# A run with no session returns non-zero on purpose: Phase 1 then keeps the
# marker in the cache, so the next switch retries once the user has signed in.
APPSTORE_SESSION_MARKER="$HOME/.cache/system-config/appstore-session.missing"
# The marker names the bundles an App Store entry is waiting to install. An
# entry that has left the manifest since (removed, or skipped with
# sc.apps.skip) can never clear it by installing, so `pending` would name it
# for good: the names no App Store entry of this Mac produces any more are
# dropped, and the marker with the last of them. Read and written as the
# user, whose file it is (see install_mas). A manifest that cannot be read
# changes nothing.
appstore_marker_prune() {
  local wanted had keep
  had=$(user_run /bin/cat -- "$APPSTORE_SESSION_MARKER" 2>/dev/null) || return 0
  wanted=$(jq -r --arg h "$HOST" '.apps | to_entries[]
      | select((.key | startswith("common/")) or (.key | startswith($h + "/")))
      | select(.value.resolver == "mas") | .value.produces[]?' "$MANIFEST" 2>/dev/null) || return 0
  keep=$(printf '%s\n' "$had" | grep -Fx -f <(printf '%s\n' "$wanted") 2>/dev/null || true)
  [ -n "$wanted" ] || keep=""
  if [ -z "$keep" ]; then
    user_run /bin/rm -f -- "$APPSTORE_SESSION_MARKER" 2>/dev/null || true
  elif [ "$keep" != "$had" ]; then
    user_run /bin/sh -c 'printf "%s\n" "$1" > "$2"' sh "$keep" "$APPSTORE_SESSION_MARKER" 2>/dev/null || true
  fi
}
install_mas() {
  local marker="$1" id mas out rc bundles
  id=$(sed -n 's/^mas_id=//p' "$marker" 2>/dev/null | head -1 | tr -d '[:space:]')
  case "$id" in
    ""|*[!0-9]*) echo "    ERROR: no numeric mas_id in $(basename "$marker")"; return 1 ;;
  esac
  # The marker sits in the user's cache and root acts on it: only the id the
  # manifest declares for this entry is ever fetched (security review r3, H1).
  local want_id; want_id=$(manifest_field "$CURRENT_DEST" '.mas_id')
  if [ "$id" != "$want_id" ]; then
    echo "    ERROR: $(basename "$marker") names App Store id $id, the manifest ${want_id:-none}; not installed"
    return 1
  fi
  echo "  Installing from the Mac App Store: id $id"

  mas=""
  if [ -n "${MAS_BIN:-}" ] && [ -x "${MAS_BIN}" ]; then
    mas="$MAS_BIN"
  elif command -v mas >/dev/null 2>&1; then
    mas="$(command -v mas)"
  elif [ -x /run/current-system/sw/bin/mas ]; then
    mas=/run/current-system/sw/bin/mas
  fi
  if [ -z "$mas" ]; then
    echo "    ERROR: mas CLI not found (hosts/common/packages.nix installs it; activation passes MAS_BIN)"
    return 1
  fi

  ensure_sudo || return 1
  out=$(mktemp) || { echo "    ERROR: mktemp failed"; return 1; }

  # The Store answers through windows of its own (a password, Touch ID) or
  # not at all, and `mas` prints nothing while it waits: on 2026-12-31 every
  # switch sat here for the whole bound, which read as a hang at the sudo
  # prompt. So the wait is announced and counted aloud.
  local wait="${MAS_WAIT_SECS:-900}" waiting=0
  echo "    Waiting for the App Store, up to $wait s. If it opens a window (Apple Account password, Touch ID), answer it there; this step is not waiting for sudo."

  # A root activation has no sudo parent, but mas 7 still resolves the App
  # Store session through SUDO_UID (measured on the personal Mac, 2026-09-22). Supply
  # the logged-in console user only for that case; interactive sudo sets it.
  # SUDO_GID too: mas 7's dropRoot() reads both and refuses without the gid
  # ("Failed to get sudo gid", every switch of the freshly bootstrapped work
  # Mac on 2026-10-26, so Apple Configurator never installed).
  local -a mas_env=()
  local console_uid console_gid
  if [ "$(id -u)" -eq 0 ] && [ -z "${SUDO_UID:-}" ]; then
    console_uid=$(/usr/bin/stat -f %u /dev/console 2>/dev/null || true)
    case "$console_uid" in
      ''|*[!0-9]*|0) ;;
      *) console_gid=$(/usr/bin/id -g "$console_uid" 2>/dev/null || true)
         case "$console_gid" in ''|*[!0-9]*) console_gid=20 ;; esac   # 20: staff
         mas_env=(/usr/bin/env "SUDO_UID=$console_uid" "SUDO_GID=$console_gid") ;;
    esac
  fi
  BOUNDED_BEAT="the App Store" bounded_capture "$wait" 2 "$out" "${INSTALLER_PREFIX[@]}" "${mas_env[@]}" "$mas" get "$id"
  rc=$?
  sed 's/^/    /' "$out"

  # "already installed" is the Store telling us there is nothing to do.
  if [ "$rc" -ne 0 ] && grep -qi 'already installed' "$out"; then
    rc=0
  fi
  if [ "$rc" -eq 124 ]; then
    echo "    ERROR: the App Store did not answer in $wait s. Get the app in the App Store once, or leave it out with sc.apps.skip; then nix-switch (pending names this)"
    waiting=1
  # The Store's refusals in every spelling mas 7 has used for them.
  elif [ "$rc" -ne 0 ] && grep -qiE 'not signed in|no apple account|apple account|sign in|no account|not logged in' "$out"; then
    echo "    App Store sign-in needed: open the App Store, sign in, then nix-switch (pending names this)"
    waiting=1
  fi
  if [ "$waiting" -ne 0 ]; then
    # Record WHICH apps are waiting on the owner, for pending-setup.
    bundles=$(manifest_field "$CURRENT_DEST" '.produces[]?')
    # Activation runs us as root with HOME=userHome, and the directory and the
    # marker are the user's: they are written BY the user (user_run), so root
    # never creates, writes or chowns a name the user can turn into a symlink
    # (2026-12-13, security review H1: `chown` without -h followed one and
    # handed the target to the user). The result is the user's file, which
    # is what `pending` (a user shell) needs to clear it.
    user_run /bin/sh -c 'mkdir -p "$(dirname "$2")" && printf "%s\n" "$1" > "$2"' \
      sh "$bundles" "$APPSTORE_SESSION_MARKER" 2>/dev/null || true
    rm -f "$out"
    return 1
  fi
  rm -f "$out"
  [ "$rc" -eq 0 ] && { user_run /bin/rm -f -- "$APPSTORE_SESSION_MARKER" 2>/dev/null || true; }
  return "$rc"
}

# app_processes <bundle-path>: the pids whose EXECUTABLE lives inside this
# bundle. Measured 2026-09-08, and the reason this is not `pgrep -f`: pgrep
# matches a process's ARGUMENTS, which macOS 27 will not hand over for a
# hardened, notarised app -- a running hardened app (pid 2802, same uid) was
# invisible to `pgrep -f /Applications/<App>.app/Contents/MacOS/` while
# `ps -Ao comm=` listed it, and pgrep matched five WRONG processes instead
# (MCP children whose PATH merely mentioned the bundle). `ps -Ao comm=`
# prints the executable path, so this is a FIXED-STRING prefix test: no
# regex, and so no metacharacter in an app name ("zoom.us.app") to escape.
app_processes() {
  local path="$1" pid rest
  while read -r pid rest; do
    case "$rest" in "$path/Contents/MacOS/"*) printf '%s\n' "$pid" ;; esac
  done < <(ps -Ao pid=,comm= 2>/dev/null)
}
app_running() { [ -n "$(app_processes "$1")" ]; }

# Set to 1 around phase 3's call only: an app THIS FLAKE NEVER INSTALLED may
# be moved to the Trash but never deleted, so a failed move leaves it alone.
UNMANAGED_UNINSTALL=0

# resolve_switch_ancestry: fills SC_SWITCH_ANCESTRY once. Order: the variable
# nix-switch exported (unchanged behaviour when present), else nix-switch's
# state file when fresh and its pid is alive, else this process's own ancestry
# (sudo's parent chain still reaches a terminal the switch was typed into). A
# lost variable used to disable the guard silently. SC_SWITCH_ANCESTRY_FILE and
# SC_SWITCH_ANCESTRY_LIB are seams for test/installer-reconcile/switch-ancestry.sh.
SWITCH_ANCESTRY_RESOLVED=0
resolve_switch_ancestry() {
  [ "$SWITCH_ANCESTRY_RESOLVED" = 0 ] || return 0
  SWITCH_ANCESTRY_RESOLVED=1
  [ -z "${SC_SWITCH_ANCESTRY:-}" ] || return 0
  # shellcheck disable=SC1090
  . "${SC_SWITCH_ANCESTRY_LIB:-$SWITCH_ANCESTRY_LIB_PATH}" 2>/dev/null || return 0
  SC_SWITCH_ANCESTRY="$(sc_switch_ancestry_state_read "${SC_SWITCH_ANCESTRY_FILE:-$HOME/.cache/system-config/switch-ancestry}" 2>/dev/null)" || SC_SWITCH_ANCESTRY=""
  [ -n "$SC_SWITCH_ANCESTRY" ] || SC_SWITCH_ANCESTRY="$(sc_switch_ancestry 2>/dev/null | paste -sd '|' -)"
  return 0
}

# switch_descends_from <bundle path> <bundle id>: is this the app the running
# switch was started from? nix-switch reads the process ancestry and the
# environment on the user side (scripts/lib/switch-ancestry.sh) and passes
# them through the root block as SC_SWITCH_ANCESTRY, entries `path:<bundle>`
# or `id:<bundle id>` joined by `|`. Empty (the boot-time activation daemon, a
# hand run of this script) matches nothing, which is the behaviour before the
# guard existed.
switch_descends_from() {
  local entry IFS='|'
  resolve_switch_ancestry
  [ -n "${SC_SWITCH_ANCESTRY:-}" ] || return 1
  for entry in $SC_SWITCH_ANCESTRY; do
    case "$entry" in
      "path:$1") return 0 ;;
      "id:$2")   [ -n "$2" ] && return 0 ;;
    esac
  done
  return 1
}

# The apps a switch declined to remove because it was running inside them, one
# bundle name per line; pending-setup turns each still-installed one into "run
# the switch from Terminal.app to finish". The marker is the user's file: a
# root run writes and rewrites it AS THE USER (user_run), never itself and never
# with a chown, so a symlink planted at the directory or the marker reaches
# only what the user could already reach (2026-12-13, security review H1).
SWITCH_HOST_APP_MARKER="$HOME/.cache/system-config/switch-host-app.pending"
switch_host_app_note() {   # switch_host_app_note <App.app>
  user_run /bin/sh -c 'mkdir -p "$(dirname "$2")" && { /usr/bin/grep -qxF "$1" "$2" 2>/dev/null || printf "%s\n" "$1" >> "$2"; }' \
    sh "$1" "$SWITCH_HOST_APP_MARKER" 2>/dev/null || true
}
switch_host_app_clear() {  # switch_host_app_clear <App.app>
  user_run /bin/sh -c 'f=$2; [ -f "$f" ] || exit 0
    /usr/bin/grep -vxF "$1" "$f" > "$f.tmp" 2>/dev/null
    if [ -s "$f.tmp" ]; then mv -f "$f.tmp" "$f"; else rm -f "$f.tmp" "$f"; fi' \
    sh "$1" "$SWITCH_HOST_APP_MARKER" 2>/dev/null || true
}

# safe_bundle_id <id>: a bundle identifier (or package id) is plain text, but
# it comes from an Info.plist or a PackageInfo inside a download, so it is a
# path component, a find -name glob, a launchd label and a pkgutil argument for
# a root run only after this accepts it. A value such as "../../x" or "*" would
# otherwise make root move the wrong things (security audit 7, 2026-12-12).
# Letters, digits, dot, hyphen and underscore, starting with a letter or digit,
# and no ".." anywhere: the starting character also keeps it from reading as an
# option to pkgutil. LC_ALL=C because a UTF-8 locale lets [A-Za-z] match more.
safe_bundle_id() {
  local LC_ALL=C
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && [[ "$1" != *..* ]]
}

# trash_move <src> <dest>: move one item into the user's Trash, 0 when it moved.
# A non-root run is the user and just moves it; so is a root run whose home is
# root's own. Any other root run never creates, writes or chowns a name under
# ~/.Trash itself (2026-12-13, security review L2: the user can point ~/.Trash,
# or a name in it, anywhere, and the old `chown -R` followed it): the directory
# is made and the item is moved AS THE USER (user_run), which covers everything
# the user owns.
#
# The user decides when that move fails (a symlinked parent, an ACL), so what
# root does next is narrow (second review, same day; the first version let a
# failed user move steer root's own):
#   - never for an item under the home: it moves as the user or stays;
#   - only for a name that is not a link, in a directory whose path holds no
#     link (~/Library/Logs pointed at /Library/LaunchDaemons sent root's move
#     to a system file);
#   - the item goes into a fresh directory of root's own, and is handed to the
#     user only if everything in it is root's and no file in it has a second
#     name: `chown -h` stops at a symlink, not at a hard link, and a tree the
#     user built can hold a hard link to a root file;
#   - write bits for group and other and every ACL then come off and the
#     look is made again, so nothing can be added between it and the chown;
#   - then the item first, the still-closed directory last and without -R, and
#     the user moves it into the Trash;
#   - a refused item is put back by rename(2) itself, which replaces a link
#     placed at the old name and never moves into a directory put there (every
#     mv form does one or the other). A put-back that fails leaves the item in
#     root's directory and says where;
#   - once the hand-over has begun nothing is put back: the directory is the
#     user's by then, and root would be renaming the user's choice into place.
#     A user move that fails after it leaves the item there and says where.
trash_move() {
  local src="$1" dest="$2" tdir parent phys bad own="${IT_STAGE_UID:-0}"
  if [ "$(id -u)" != 0 ] || [ "$HOME_OWNER" = 0 ]; then
    mkdir -p "$(dirname "$dest")" 2>/dev/null && mv "$src" "$dest" 2>/dev/null
    return
  fi
  user_run /bin/mkdir -p -- "$(dirname "$dest")" 2>/dev/null || return 1
  user_run /bin/mv -- "$src" "$dest" 2>/dev/null && return 0
  [[ "$HOME_OWNER" =~ ^[0-9]+$ ]] || return 1
  case "$src" in "$HOME"/*) return 1 ;; esac
  [ ! -L "$src" ] || return 1
  parent=$(dirname "$src")
  phys=$(cd -P -- "$parent" 2>/dev/null && pwd -P) || return 1
  [ "$phys" = "$parent" ] || [ "$phys" = "/private$parent" ] || return 1
  tdir=$(mktemp -d "${IT_STAGE_PARENT:-/private/var/tmp}/install-apps-trash.XXXXXX" 2>/dev/null) || return 1
  if ! mv "$src" "$tdir/item" 2>/dev/null; then
    rmdir "$tdir" 2>/dev/null
    return 1
  fi
  # Two looks. The first refuses what must never be handed over (not root's, or
  # a file with a second name: chown -h stops at a symlink, not at a hard
  # link). Then group and other write and every ACL come off, so that from
  # here nobody but root can add a name anywhere in the tree (a directory
  # descriptor opened earlier does not help: the write check is made at the
  # call), and the second look is the one the chown relies on.
  stage_bad() { find "$tdir/item" \( ! -user "$own" -o \( -type f -links +1 \) \) -print 2>/dev/null | head -n 1; }
  bad=$(stage_bad)
  if [ -z "$bad" ] && [ ! -L "$tdir/item" ]; then
    if /bin/chmod -R go-w "$tdir/item" 2>/dev/null && /bin/chmod -R -N "$tdir/item" 2>/dev/null; then
      bad=$(stage_bad)
    else
      bad="$tdir/item"
    fi
  fi
  if [ -n "$bad" ] || [ -L "$tdir/item" ]; then
    # Refused: nothing was chowned and the stage is still root's alone (0700),
    # so what is renamed back is what was taken. rename(2) itself: every mv
    # form follows a link, or nests into a directory, planted at the old name.
    if /usr/bin/env -i /usr/bin/perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$tdir/item" "$src" 2>/dev/null; then
      # rmdir, never rm -rf: nothing here deletes an item.
      rmdir "$tdir" 2>/dev/null
    else
      echo "    WARNING: $(basename "$src") could not be moved to the Trash or put back; it is at $tdir/item" >&2
    fi
    return 1
  fi
  # From the first chown on, the item and then the stage belong to the user,
  # and so does whatever sits under those names afterwards: root renames
  # nothing back out of it (second security review, delta pass: a put-back
  # after the hand-over let the user choose what root put into /Library).
  if chown -hR "$HOME_OWNER" "$tdir/item" 2>/dev/null && chown "$HOME_OWNER" "$tdir" 2>/dev/null \
     && user_run /bin/mv -- "$tdir/item" "$dest" 2>/dev/null; then
    rmdir "$tdir" 2>/dev/null
    return 0
  fi
  echo "    WARNING: $(basename "$src") was taken out of place but could not be moved to the Trash; it was left at $tdir/item" >&2
  return 1
}

# ── Uninstall (Trash + recoverable deep clean) ──────────────────────────────
# Apps go to ~/.Trash (recoverable for 30 days) rather than rm -rf, so an
# accidental sweep can be undone via Finder, and since 2026-09-08 the app's
# ancillary state goes to the Trash beside it instead of being deleted. Every
# path is an EXACT match on the bundle ID or the app name — never broad user
# folders like "Documents" or "Group Containers/group.*".
# trash_refused <app>: it would not go to the Trash at an earlier switch.
trash_refused() { /usr/bin/grep -qxF -- "$1" "${STATE_DIR:-/nonexistent}/trash-refused" 2>/dev/null; }
# trash_refused_set <app> yes|no
trash_refused_set() {
  local f="${STATE_DIR:-/nonexistent}/trash-refused"
  if [ "$2" = yes ]; then trash_refused "$1" || printf '%s\n' "$1" >> "$f" 2>/dev/null || true
  elif trash_refused "$1"; then
    /usr/bin/grep -vxF -- "$1" "$f" > "$f.tmp" 2>/dev/null
    if [ -s "$f.tmp" ]; then mv -f "$f.tmp" "$f"; else rm -f "$f.tmp" "$f"; fi
  fi
}

# uninstall_app <app> [<bundle id the install record holds for it>]
# (the opening line stays bare: test/installer-bundle-id lifts it by that text)
uninstall_app() {
  local app="$1" rec_bid="${2:-}"
  local path="$APPS_ROOT/$app"
  # The name came from a record: it must be a bundle path inside $APPS_ROOT
  # with no symlink on the way, or a move, chown or rm -rf below could reach
  # outside it (security review r3, H1).
  if ! safe_app_rel "$app" || ! app_path_unlinked "$app"; then
    echo "    refusing to remove '$app': not a plain bundle path under $APPS_ROOT"
    return 1
  fi
  if [ ! -d "$path" ]; then
    echo "    (already gone) $app"
    [ "$DRY_RUN" -eq 1 ] || { switch_host_app_clear "$app"; trash_refused_set "$app" no; }
    return 0
  fi

  local bundle_id=""
  if [ -f "$path/Contents/Info.plist" ]; then
    bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$path/Contents/Info.plist" 2>/dev/null || echo "")
  fi
  # The plist is the vendor's, and for an unmanaged app anyone's. An id that is
  # not plain is never used as a path, glob, label or argument below: the
  # bundle still goes to the Trash, its state is left where it is.
  if [ -n "$bundle_id" ] && ! safe_bundle_id "$bundle_id"; then
    printf '    WARNING: %s: bundle identifier %q is not a plain reverse-DNS id; its preferences and other state are left alone\n' "$app" "$bundle_id"
    bundle_id=""
  fi
  # basename: a vendor installer's bundle can sit in a subfolder (Utilities/
  # Adobe Creative Cloud/ACC/Creative Cloud.app); the Trash gets the bundle.
  local base; base=$(basename "${app%.app}")
  # System-wide state (/Library daemons, helpers, preferences, launchctl
  # bootout system/...) is cleaned only for an app this installer installed,
  # and only under the bundle id its install record holds (phase 2 passes it).
  # The id in the bundle on disk is the bundle's own claim: the unmanaged
  # sweep (phase 3) has nothing else, and in phase 2 an administrator's process
  # can have put another bundle under the recorded name since. Either way a
  # planted app naming another vendor's daemon would otherwise remove that
  # daemon (2026-12-13, security review H2 and its second pass). A record from
  # before appid= was written holds no id, so its app's system-wide state is
  # left alone too.
  local sys_ok=0
  [ "$UNMANAGED_UNINSTALL" -eq 0 ] && [ -n "$rec_bid" ] && [ "$rec_bid" = "$bundle_id" ] && sys_ok=1

  # The receipts this bundle belongs to, read BEFORE it moves -- pkgutil
  # answers from the path on disk. Apple's and Jamf's are never ours to forget.
  local -a pkgids=()
  local id
  while IFS= read -r id; do
    [ -z "$id" ] && continue
    case "$id" in com.apple.*|com.jamf*) continue ;; esac
    # A receipt id is a package author's text and goes to `pkgutil --forget`
    # as root: only a plain one is.
    safe_bundle_id "$id" || { printf '    WARNING: %s: package receipt %q is not a plain id; it is not forgotten\n' "$app" "$id"; continue; }
    pkgids+=("$id")
  done < <(bundle_pkgids "$path")

  # Never quit or trash the app this switch is running in: the TERM/KILL below
  # would end the switch mid-activation (Ghostty removed by a switch started in
  # Ghostty, 2026-12-01). Return 3 so a caller keeps the install record and the
  # next switch retries; the marker makes `pending` say where to run it.
  if switch_descends_from "$path" "$bundle_id"; then
    echo "    $app: this switch was started from it -- not quitting or trashing it; run the switch from Terminal.app to finish (record kept)"
    [ "$DRY_RUN" -eq 1 ] || switch_host_app_note "$app"
    return 3
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    echo "    [dry-run] would trash: $app  (bundle: ${bundle_id:-unknown})"
    [ "${#pkgids[@]}" -gt 0 ] && echo "    [dry-run] would forget receipt(s): ${pkgids[*]}"
    [ -n "$bundle_id" ] && cleanup_bundle_state "$bundle_id" "$base" "$path" "$sys_ok"
    return 0
  fi

  # Quit it first: a running app rewrites its preferences as it dies and its
  # helpers keep the bundle open, which turns the move into a half-trashed
  # app. TERM, two seconds, then KILL whatever is left; best effort, and
  # nothing here may fail an uninstall. Phase 3 never reaches this -- it skips
  # a running app instead of killing it.
  local pids pids_quit=""
  pids="$(app_processes "$path")"
  # Quit for a removal once, not at every switch: some bundles never move
  # (trash_move refuses one with a hard link in it), and each switch would
  # have killed the app under somebody who had opened it again (2026-12-27).
  if [ -n "$pids" ] && trash_refused "$app"; then
    echo "    $app is running, and it would not go to the Trash before: left alone. Quit it and move it there yourself"
    return 4
  fi
  if [ -n "$pids" ]; then
    # shellcheck disable=SC2086  # deliberate word splitting: a pid list
    kill $pids 2>/dev/null || true
    pids_quit=1
    sleep 2
    pids="$(app_processes "$path")"
    # shellcheck disable=SC2086
    [ -n "$pids" ] && { kill -9 $pids 2>/dev/null || true; }
  fi

  local stamp
  stamp=$(date +%Y%m%d_%H%M%S)
  local trash="${HOME}/.Trash/${base}.app.${stamp}"
  # trash_move hands a root-owned bundle to the user on the way in, so
  # Finder's "Put Back" does not prompt for admin.
  if trash_move "$path" "$trash"; then
    echo "    Trashed $app → ~/.Trash/$(basename "$trash")"
  else
    # Never deleted outright. A move that failed leaves the app exactly as it
    # was -- no state swept, no removed-stamp, and Phase 2 keeps the record --
    # so the next switch simply tries again. Until 2026-12-27 an app this flake
    # had installed was then removed with `rm -rf` as root, which nobody can
    # put back and which the guides do not say.
    echo "    could not move $app to Trash; left in place${pids_quit:+, but it was quit} (move it there yourself, or let the next switch try again)"
    trash_refused_set "$app" yes
    return 4
  fi

  switch_host_app_clear "$app"; trash_refused_set "$app" no
  if [ -n "$bundle_id" ]; then
    cleanup_bundle_state "$bundle_id" "$base" "$path" "$sys_ok"
  fi

  # Forget the receipts last. A receipt whose files are gone makes the next
  # install of that pkg an "upgrade" over nothing and installer(8) aborts with
  # "error extracting files" -- the same trap forget_orphaned_receipts clears
  # on the way in, closed here on the way out (2026-09-08).
  if [ "${#pkgids[@]}" -gt 0 ] && { [ "${#INSTALLER_PREFIX[@]}" -eq 0 ] || ensure_sudo; }; then
    for id in "${pkgids[@]}"; do
      if "${INSTALLER_PREFIX[@]}" /usr/sbin/pkgutil --forget "$id" >/dev/null 2>&1; then
        echo "      forgot package receipt $id"
      fi
    done
  fi
}

# bundle_pkgids <bundle-path>: the package receipts that own this bundle, one
# id per line. Must be called BEFORE the bundle moves. Bounded: the first
# pkgutil call against a cold receipt database can take seconds, and a killed
# call must answer "nothing" rather than hang a switch. It RETURNS 124 in that
# case, which is the one outcome jamf_installed must tell apart from a clean
# "no receipt".
bundle_pkgids() {
  local path="$1" out rc
  [ -x /usr/sbin/pkgutil ] && [ -f "$path/Contents/Info.plist" ] || return 1
  out=$(mktemp) || return 1
  bounded_capture 20 0.1 "$out" /usr/sbin/pkgutil --file-info "$path/Contents/Info.plist"
  rc=$?
  [ "$rc" -ne 124 ] && sed -n 's/^pkgid: //p' "$out"
  rm -f "$out"
  return "$rc"
}

# run_uninstaller <json argv>: the vendor's silent uninstaller the record
# carries (Adobe: "Creative Cloud Uninstaller" -u). Root, like the install.
# An uninstaller that is no longer on disk is nothing to run (return 0: the
# bundles are then handled as leftovers); one that runs and fails returns
# its status, and the caller keeps the record so the next run retries.
# (vendor_uninstall, below, is what the removal of an entry calls)
run_uninstaller() {
  local -a argv=()
  local a
  while IFS= read -r a; do argv+=("$a"); done < <(printf '%s' "$1" | jq -r '.[]' 2>/dev/null)
  [ "${#argv[@]}" -gt 0 ] || { echo "    (unreadable uninstall record; skipping it)"; return 0; }
  [ -x "${argv[0]}" ] || { echo "    (vendor uninstaller already gone: ${argv[0]})"; return 0; }
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "    [dry-run] would run vendor uninstaller: ${argv[*]}"; return 0
  fi
  echo "    Running vendor uninstaller as root: ${argv[*]}"
  ensure_sudo || return 1
  "${INSTALLER_PREFIX[@]}" "${argv[@]}" </dev/null 2>&1 | sed 's/^/      /'
  return "${PIPESTATUS[0]}"
}

# vendor_uninstall <record>: its uninstaller, once. A record outlives the run
# when an app of it would not go (uninstall_app's 3 and 4), and the uninstaller
# would then have run as root at every switch. The mark is in the record, which
# a new install of the same entry rewrites (record_installed), so a later
# removal runs it again (2026-12-27).
vendor_uninstall() {
  local rec="$1" un
  un=$(sed -n 's/^uninstall=//p' "$rec" | head -1)
  [ -n "$un" ] || return 0
  grep -qx 'uninstalled=1' "$rec" 2>/dev/null && return 0
  run_uninstaller "$un" || return 1
  [ "$DRY_RUN" -eq 1 ] || printf 'uninstalled=1\n' >> "$rec"
}

# The bundle ids of the apps installed at depth 1 in /Applications, built
# once and only when something asks, each with the bundle paths that carry it
# (newline-separated). cleanup_bundle_state's finds below are
# DOT-ANCHORED prefix matches (<bid>.*.plist, <bid>.*), which is right for a
# product's own children (com.vendor.app.helper) but wrong for a SIBLING
# product whose identifier merely extends this one -- if a match's stem is
# itself an installed app's identifier, that file is the other app's. The
# paths matter since 2026-12-13: two bundles can carry ONE id (a planted app
# copying another vendor's), and then the id's state is not this app's to move.
declare -A OTHER_BUNDLE_IDS=()
OTHER_BUNDLE_IDS_BUILT=0
other_bundle_ids() {
  [ "$OTHER_BUNDLE_IDS_BUILT" -eq 1 ] && return 0
  OTHER_BUNDLE_IDS_BUILT=1
  local a i
  while IFS= read -r -d '' a; do
    i=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$a/Contents/Info.plist" 2>/dev/null || true)
    [ -n "$i" ] && OTHER_BUNDLE_IDS["$i"]="${OTHER_BUNDLE_IDS[$i]:+${OTHER_BUNDLE_IDS[$i]}$'\n'}$a"
  done < <(/usr/bin/find "$APPS_ROOT" -maxdepth 1 -type d -name '*.app' -print0 2>/dev/null)
  return 0
}
# CLEANUP_APP_PATH: the bundle cleanup_bundle_state is running for, so it is
# not counted as "another" carrier of its own id (in a dry run it is still in
# /Applications).
CLEANUP_APP_PATH=""
# id_carried_elsewhere <id>: another installed bundle, one that is still there
# and is not the one being removed, carries this exact bundle id. Prints the
# first such bundle's name.
id_carried_elsewhere() {
  local p
  other_bundle_ids
  while IFS= read -r p; do
    [ -n "$p" ] && [ "$p" != "$CLEANUP_APP_PATH" ] && [ -d "$p" ] || continue
    basename "$p"; return 0
  done <<< "${OTHER_BUNDLE_IDS[$1]:-}"
  return 1
}
# owned_by_other_app <path> <this bundle id>: the file's stem (its basename
# without a .plist suffix) is another installed app's identifier, or a child
# of one (com.vendor.other.helper belongs to com.vendor.other, not to us).
# The bundle being removed is excluded from the comparison: in a dry run it
# is still in /Applications, and its own children must read the same either
# way. Where two installed ids nest, the SHORTER one wins and a file is left
# behind -- the safe direction: an orphaned preference file is harmless,
# taking another app's is not. A stem equal to this very id is ours only when
# no other installed bundle carries the id (it used to read as always ours).
owned_by_other_app() {
  local stem; stem="$(basename "$1")"; stem="${stem%.plist}"
  [ "$stem" = "$2" ] && { id_carried_elsewhere "$2" >/dev/null; return; }
  other_bundle_ids
  local id
  for id in "${!OTHER_BUNDLE_IDS[@]}"; do
    [ "$id" = "$2" ] && continue
    [ "$stem" = "$id" ] && return 0
    case "$stem" in "$id".*) return 0 ;; esac
  done
  return 1
}

# trash_state_item <path>: move ONE ancillary item into the state folder the
# caller opened ($STATE_TRASH_DIR), keeping its own location -- relative to
# $HOME for the user's files, to / for system ones. Counts in $STATE_MOVED.
STATE_TRASH_DIR=""
STATE_MOVED=0
trash_state_item() {
  local src="$1" rel dest n=1
  [ -e "$src" ] || return 0
  [ -n "$STATE_TRASH_DIR" ] || return 0
  case "$src" in
    "$HOME"/*) rel="${src#"$HOME"/}" ;;
    /*)        rel="${src#/}" ;;
    *)         return 0 ;;
  esac
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "      [dry-run] would move $src"
    STATE_MOVED=$((STATE_MOVED + 1)); return 0
  fi
  dest="$STATE_TRASH_DIR/$rel"
  # A home item and a system item can share a relative path (Library/
  # Application Support/<bid> exists under both roots): never let the second
  # mv land INSIDE the first.
  while [ -e "$dest" ]; do dest="$STATE_TRASH_DIR/$rel.$n"; n=$((n + 1)); done
  # trash_move or nothing: a failed move leaves the item where it is and
  # counts nothing. There is deliberately no rm fallback anywhere in this path.
  trash_move "$src" "$dest" && STATE_MOVED=$((STATE_MOVED + 1))
  return 0
}

# cleanup_bundle_state <bundle-id> <app name without .app> [<bundle path> [<system ok: 1|0>]]
# The app's ancillary state, MOVED into ~/.Trash/<Name> state.<stamp>/ rather
# than deleted (2026-09-08), mirroring where each item came from -- so the deep
# clean is exactly as recoverable as the bundle trashed beside it, and a user
# who wanted their preferences back drags one folder out of the Trash.
#
# Every entry is an EXACT match on the bundle id or the app name: never a
# prefix glob, which reaches a neighbouring bundle sharing the prefix
# (com.apple.example.* matching com.apple.exampleother). The launchd,
# Preferences and helper-tool shapes are found by name instead, dot-anchored
# (<bid>.plist, <bid>.*.plist, <bid>.*); a sibling product's child id -- a
# stem that is itself an installed app's identifier -- is skipped. A name under 3 characters is too generic to key files off, so the
# name-shaped paths are skipped there; the bundle id keys the rest.
cleanup_bundle_state() {
  local bid="$1" name="${2:-}" sys_ok="${4:-0}" other
  CLEANUP_APP_PATH="${3:-}"
  [ -n "$bid" ] || return 0
  # The one place the id becomes paths and globs: refused here whatever the
  # caller did, so a later caller cannot reach it with a raw plist value.
  if ! safe_bundle_id "$bid"; then
    printf '    WARNING: %s: bundle identifier %q is not a plain reverse-DNS id; its state is left alone\n' "${name:-unnamed app}" "$bid"
    return 0
  fi
  [ "${#name}" -ge 3 ] || name=""
  # Two bundles carrying one id: the state keyed by it serves both, and the
  # id is a claim an app makes about itself, so it is nobody's to clean
  # while another bundle still makes it (2026-12-13, security review H2).
  other_bundle_ids   # in this shell, so the scan is cached: a $( ) would lose it
  if other=$(id_carried_elsewhere "$bid"); then
    echo "      left alone: all state keyed by $bid -- $other, still installed, carries the same bundle id"
    return 0
  fi
  [ "$sys_ok" = 1 ] || { [ "$(id -u)" != 0 ] || echo "      left alone: system-wide state for $bid (launchd jobs and helpers under /Library, /Library preferences and support files) -- no install record of this flake holds that bundle id for this app, and the id in the bundle itself does not authorise touching them"; }

  local stamp
  stamp=$(date +%Y%m%d_%H%M%S)
  STATE_TRASH_DIR="${HOME}/.Trash/${name:-$bid} state.${stamp}"
  STATE_MOVED=0

  local p
  for p in \
    "$HOME/Library/Application Support/$bid" \
    "$HOME/Library/Caches/$bid" \
    "$HOME/Library/Preferences/$bid.plist" \
    "$HOME/Library/Saved Application State/$bid.savedState" \
    "$HOME/Library/HTTPStorages/$bid" \
    "$HOME/Library/HTTPStorages/$bid.binarycookies" \
    "$HOME/Library/Cookies/$bid.binarycookies" \
    "$HOME/Library/Containers/$bid" \
    "$HOME/Library/Group Containers/$bid" \
    "$HOME/Library/Application Scripts/$bid" \
    "$HOME/Library/WebKit/$bid" \
    "$HOME/Library/Logs/$bid"
  do
    trash_state_item "$p"
  done
  if [ -n "$name" ]; then
    # Name-keyed state: the vendors that write "Application Support/<App>"
    # instead of the bundle id, and a browser's installed web apps
    # ("<Name> Apps.localized" -- Chromium's, and every Chromium fork's).
    for p in \
      "$HOME/Library/Application Support/$name" \
      "$HOME/Library/Caches/$name" \
      "$HOME/Library/Logs/$name" \
      "$HOME/Applications/$name Apps.localized"
    do
      trash_state_item "$p"
    done
  fi

  # Preferences also holds per-scope siblings (<bid>.<suffix>.plist, e.g. a
  # helper's or a sandbox scope's). Found by name, dot-anchored, never a
  # ${bid}* glob -- and a sibling product's child id is skipped.
  local f
  if [ -d "$HOME/Library/Preferences" ]; then
    while IFS= read -r f; do
      owned_by_other_app "$f" "$bid" && continue
      trash_state_item "$f"
    done < <(/usr/bin/find "$HOME/Library/Preferences" -maxdepth 1 -name "${bid}.*.plist" 2>/dev/null)
  fi

  # launchd: unload before moving, or a live daemon respawns the helper we are
  # about to trash. The system domains are root's, so they are only touched
  # when we ARE root; bootout is best effort in every case.
  local d label uid
  uid="${HOME_OWNER:-$(id -u)}"
  for d in "$HOME/Library/LaunchAgents" /Library/LaunchAgents /Library/LaunchDaemons; do
    [ -d "$d" ] || continue
    case "$d" in /Library/*) { [ "$(id -u)" = 0 ] && [ "$sys_ok" = 1 ]; } || continue ;; esac
    while IFS= read -r f; do
      [ -e "$f" ] || continue
      owned_by_other_app "$f" "$bid" && continue
      label="$(basename "$f" .plist)"
      if [ "$DRY_RUN" -eq 0 ]; then
        case "$d" in
          /Library/*) launchctl bootout "system/$label" >/dev/null 2>&1 || true ;;
          *)          launchctl bootout "gui/$uid/$label" >/dev/null 2>&1 || true ;;
        esac
      fi
      trash_state_item "$f"
    done < <(/usr/bin/find "$d" -maxdepth 1 \
                \( -name "${bid}.plist" -o -name "${bid}.*.plist" \) 2>/dev/null)
  done

  # System-wide state, root only (a user shell has no business there and
  # would only collect permission errors) and only for an app a record says
  # this installer installed (sys_ok).
  if [ "$(id -u)" = 0 ] && [ "$sys_ok" = 1 ]; then
    for p in \
      "/Library/Application Support/$bid" \
      "/Library/Preferences/$bid.plist" \
      "/Library/PrivilegedHelperTools/$bid"
    do
      trash_state_item "$p"
    done
    [ -n "$name" ] && trash_state_item "/Library/Application Support/$name"
    # A privileged helper is named <bid> or <bid>.<something>: found by
    # name, dot-anchored, never a ${bid}* glob -- and a sibling product's
    # child id is skipped.
    if [ -d /Library/PrivilegedHelperTools ]; then
      while IFS= read -r f; do
        owned_by_other_app "$f" "$bid" && continue
        trash_state_item "$f"
      done < <(/usr/bin/find /Library/PrivilegedHelperTools -maxdepth 1 -name "${bid}.*" 2>/dev/null)
    fi
  fi

  if [ "$STATE_MOVED" -gt 0 ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "      [dry-run] would move $STATE_MOVED ancillary item(s) for $bid to ~/.Trash/$(basename "$STATE_TRASH_DIR")"
    else
      # Items root had to move arrive owned by the user (trash_move), so
      # Finder's "Put Back" does not prompt for an admin.
      echo "      moved $STATE_MOVED ancillary item(s) for $bid to ~/.Trash/$(basename "$STATE_TRASH_DIR")"
    fi
  fi
  STATE_TRASH_DIR=""
}

# jamf_installed <bundle-path>: does a Jamf package own this bundle? MDM-
# managed apps are out of scope for every phase here -- two managers fighting
# over one app is how upgrade loops start. A KILLED pkgutil call answers YES:
# an unanswered question must never read as "not managed".
# The test is any pkgid CONTAINING "jamf", case-insensitively: this Mac holds
# com.jamf.protect.pkg, com.jamf.appinstallers.*, com.jamfsoftware.* AND
# org.JamfRemoteAssist.1.4.1, and an anchored com\.jamf missed the last two.
# Measured 2026-09-08: of the apps an employer's device-management and
# endpoint-protection tooling installs here, only one resolves to a Jamf pkgid
# through --file-info at all (the others, and Slack and zoom.us, return no
# pkgid), so the leave list -- not this check -- is what protects those.
# A here-string, never `printf ... | grep -q`: `set -o pipefail` is on, and a
# pipeline reports the RIGHTMOST non-zero status, so grep exiting 0 on its
# first match while printf still had bytes to write would report printf's
# SIGPIPE (141) and this would answer "not Jamf" for a Jamf app -- the one
# direction this test may never fail in. Measured 2026-09-20: with the match
# on the first of 200k lines the pipe returns 141, the here-string 0.
jamf_installed() {
  local ids rc
  ids=$(bundle_pkgids "$1"); rc=$?
  [ "$rc" -eq 124 ] && return 0
  grep -qi jamf <<<"$ids"
}

# mas_installed <bundle-path>: the App Store put it there. Every Store
# download carries a Contents/_MASReceipt/receipt, so the test is the file's
# existence -- no network, no `mas list`, and true for an app bought under any
# Apple ID. The Store owns the app AND its updates, exactly the "two managers"
# case jamf_installed exists for; the manifest's own mas entries are owned
# through their record or their produces long before this is reached
# (2026-09-12).
mas_installed() { [ -e "$1/Contents/_MASReceipt/receipt" ]; }

# ios_app <bundle-path>: an iOS or MAC CATALYST bundle -- installed by
# Eider's installer (which appends 6 to UIDeviceFamily for the Mac idiom),
# dragged in as an iPhone/iPad app, or shipped as a Catalyst app, all of which
# carry UIDeviceFamily where a native AppKit bundle does not. The wider match
# is deliberate: none of them has an installed/ record, and installers.md has
# promised since 2026-09-06 that the reconcile never touches one; until
# 2026-09-12 phase 3 would have trashed it on the second switch.
ios_app() {
  local plist="$1/Contents/Info.plist"
  [ -f "$plist" ] || plist="$1/Info.plist"        # a flat iOS bundle, as PlayCover-style installs leave it
  [ -f "$plist" ] || return 1
  /usr/libexec/PlistBuddy -c 'Print :UIDeviceFamily' "$plist" >/dev/null 2>&1
}

# dur_h <seconds>: the coarsest whole unit, for the grace-period messages
# (24h by default, but a test passes UNMANAGED_GRACE=60 and "0h" would read
# as "now").
dur_h() {
  local s="$1"
  if   [ "$s" -ge 3600 ]; then printf '%dh\n' $((s / 3600))
  elif [ "$s" -ge 60 ];   then printf '%dm\n' $((s / 60))
  else                         printf '%ds\n' "$s"
  fi
}

# ── Build EXPECTED_SHA: sha → installer-path for everything on disk ─────────
# Fail-safe: a present-but-empty or unreadable installer is BROKEN, not absent
# (a truncated cloud copy -- Drive FileProvider once silently wrote a 0-byte
# Dia.dmg -- must never read as "the user removed this installer", which is
# exactly how reconcile once uninstalled a working app). Broken files are
# skipped for install AND disable the uninstall phase for this run.
#
# A dataless installer is never READ here -- that is has_local_bytes()'s job,
# metadata only (scripts/lib/fs.sh has the 2026-08-25 measurement).

# Safety net for every OTHER way a read can wedge (network volume, I/O stall):
# read one byte under a hard timeout. macOS has no timeout(1), so run the read
# in the background and reap it. Returns non-zero if it did not finish in time,
# which the caller treats as BROKEN — the same fail-safe as an unreadable file.
readable_first_byte() {
  local f=$1 pid i deadline
  head -c 1 "$f" >/dev/null 2>&1 &
  pid=$!
  # Poll at 100ms, not 1s: a healthy installer resolves on the first tick, so
  # this stays effectively instant across a tree of them instead of adding a
  # second per file to every activation.
  deadline=$(( ${INSTALLER_READ_TIMEOUT:-10} * 10 ))
  for ((i = 0; i < deadline; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid"
      return $?
    fi
    sleep 0.1
  done
  kill -9 "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 1
}

declare -A EXPECTED_SHA=()
declare -A DEST_OF=()     # sha -> manifest dest (common/X.dmg or <host>/X.pkg)
declare -A ROOT_OF=()     # sha -> the cache root the file sits under
count_broken=0
count_dataless=0
# The entries sc.apps.skip took out of the manifest (merge_manifest_layers
# lists them in .skipped). An installer one of them left in the cache --
# fetched, or queued, before the app was skipped -- is not this run's: its
# entry is gone, so installing it could only be refused, which failed the
# step on every switch (measured 2026-12-31 on a queued App Store marker).
declare -A SKIPPED_DEST=()
while IFS= read -r dest; do
  [ -n "$dest" ] && SKIPPED_DEST["$dest"]=1
done < <(jq -r '(.skipped // [])[]' "$MANIFEST" 2>/dev/null)

for dir in "${INSTALLER_DIRS[@]}"; do
  [ -d "$dir" ] || continue   # a cache subtree that has never been written is normal
  # An .ipa is no installer of this script's since 2026-12-27 (IOS_APPS_NOTE):
  # one an earlier version cached is said once and removed, with the user's
  # rights like every other cache removal, so it does not sit there for good.
  for file in "$dir"/*.ipa; do
    [ -f "$file" ] || [ -L "$file" ] || continue
    echo "  NOTE: $(basename "$file"): $IOS_APPS_NOTE; removed from the cache"
    [ "$DRY_RUN" -eq 1 ] || user_run /bin/rm -f -- "$file" 2>/dev/null || true
  done
  # *.mas is a ~20-byte marker, not a download: it passes the guards below on
  # its merits (it has local bytes, it is non-empty, its first byte reads) and
  # there is no minimum size here -- the 1 MB "implausibly small" floor lives
  # in fetch-installers' verify_download, which a mas entry never goes through.
  for file in "$dir"/*.dmg "$dir"/*.iso "$dir"/*.pkg "$dir"/*.xip "$dir"/*.zip "$dir"/*.mas; do
    [ -f "$file" ] || continue
    dest="$(basename "$dir")/$(basename "$file")"
    if [ -n "${SKIPPED_DEST[$dest]:-}" ]; then
      # --keep and --adopt delete nothing, here as everywhere else.
      if [ "$DRY_RUN" -eq 1 ]; then
        echo "  NOTE: $(basename "$file"): its app is skipped (sc.apps.skip); would be removed from the cache"
      elif [ "$KEEP" -eq 1 ] || [ "$ADOPT" -eq 1 ]; then
        echo "  NOTE: $(basename "$file"): its app is skipped (sc.apps.skip); left in the cache"
      elif user_run /bin/rm -f -- "$file" "$(dirname "$dir")/.stamps/${dest//\//__}" 2>/dev/null; then
        echo "  NOTE: $(basename "$file"): its app is skipped (sc.apps.skip); removed from the cache"
      else
        echo "  NOTE: $(basename "$file"): its app is skipped (sc.apps.skip); could not be removed from the cache"
      fi
      continue
    fi
    # Metadata-only check FIRST: never let a dataless file reach a read.
    if ! has_local_bytes "$file"; then
      echo "  WARNING: installer has no local bytes (dataless) — treating as BROKEN: $file"
      count_broken=$((count_broken + 1))
      count_dataless=$((count_dataless + 1))
      continue
    fi
    # Zero logical size, or first byte unreadable/stalled (I/O error, wedged
    # network volume) → broken. The read is bounded; see readable_first_byte.
    if [ ! -s "$file" ] || ! readable_first_byte "$file"; then
      echo "  WARNING: installer unreadable or empty — treating as BROKEN: $file"
      count_broken=$((count_broken + 1))
      continue
    fi
    # A symlink is refused outright (never followed), and the hash is taken
    # with the cache owner's rights under a bound: see hash_file.
    if ! sha=$(cached_sha "$file"); then
      echo "  WARNING: installer is a link, not a regular file, or could not be hashed in time — treating as BROKEN: $file"
      count_broken=$((count_broken + 1))
      continue
    fi
    EXPECTED_SHA["$sha"]="$file"
    DEST_OF["$sha"]="$(basename "$dir")/$(basename "$file")"
    ROOT_OF["$sha"]="$(dirname "$dir")"
  done
done

if [ "$count_dataless" -gt 0 ]; then
  echo "  NOTE: $count_dataless installer(s) had no local bytes and were NOT read; re-fetch: update-apps"
fi
# The fail-safe the comment above promises, wired (audit 2026-09-07 found it
# documented but absent): a broken download is a run whose view of the
# world is incomplete, so nothing is uninstalled until a clean run.
if [ "$count_broken" -gt 0 ] && [ "$NO_UNINSTALL" -eq 0 ]; then
  echo "  NOTE: $count_broken broken installer(s) — the uninstall phase is skipped this run"
  NO_UNINSTALL=1
fi

# ── --adopt: one-time migration from the iCloud tree ────────────────────────
# Writes installed/<dest> for every tree file whose content the registry
# already records as installed, with the tree's own stamp as the fingerprint,
# so the first fetch under the cache scheme sees "installed and current" and
# downloads nothing that is already there. Installs nothing, deletes nothing.
if [ "$ADOPT" -eq 1 ]; then
  adopted=0
  for sha in "${!EXPECTED_SHA[@]}"; do
    dest="${DEST_OF[$sha]}"
    if is_recorded "$sha"; then
      fp=$(stamp_read "${ROOT_OF[$sha]}" "$dest")
      mapfile -t apps < <(registry_apps "$sha")
      if [ "$DRY_RUN" -eq 1 ]; then
        echo "  [dry-run] would adopt $dest (fingerprint ${fp:-none}; apps: ${apps[*]:-none})"
      else
        record_installed "$dest" "$sha" "$fp" "${apps[@]}"
        echo "  adopted $dest (fingerprint ${fp:-none}; apps: ${apps[*]:-none})"
      fi
      adopted=$((adopted + 1))
    else
      echo "  not adopted (never installed from this content): $dest"
    fi
  done
  echo "install-apps: $adopted record(s) adopted."
  exit 0
fi

# Root's records start from the user's for the entries still listed (H1;
# import_user_records has the rules). The first root run after 2026-12-05
# migrates this way; later ones pick up what a user-shell run installed.
[ "$DRY_RUN" -eq 1 ] || import_user_records

# ── Phase 1: install / refresh ──────────────────────────────────────────────
RUN_START="$(/bin/date +%s)"
[ "$DRY_RUN" -eq 1 ] || sweep_staging_leftovers
count_installed=0
count_skipped=0
count_failed=0

# finish_installed <sha> <file>: write the installed/<dest> record from the
# registry entry plus the fetch's stamp, then remove the installer and stamp
# -- the cache is temporary by design. --keep and --dry-run leave the file.
finish_installed() {
  local sha="$1" file="$2" dest="${DEST_OF[$1]}" root="${ROOT_OF[$1]}" fp apps=()
  fp=$(stamp_read "$root" "$dest")
  mapfile -t apps < <(registry_apps "$sha")
  # $3 = fresh: this run installed the bundles, so their ids are recorded.
  RECORD_APPIDS=$([ "${3:-}" = fresh ] && echo 1 || echo 0) record_installed "$dest" "$sha" "$fp" "${apps[@]}"
  if [ "$KEEP" -eq 0 ]; then
    # The cache is the user's: removed with the user's rights (user_run), so a
    # link planted at the cache directory reaches only what the user could
    # already delete (2026-12-13, same sweep as the markers).
    user_run /bin/rm -f -- "$file" "$root/.stamps/${dest//\//__}" 2>/dev/null
    echo "    recorded $dest; installer removed from the cache"
  fi
}

[ "$DRY_RUN" -eq 1 ] || appstore_marker_prune

for sha in "${!EXPECTED_SHA[@]}"; do
  file="${EXPECTED_SHA[$sha]}"
  CURRENT_DEST="${DEST_OF[$sha]}"

  if is_recorded "$sha"; then
    # Same content as something already installed (a re-download of the
    # build that is in /Applications): nothing to run, just the record.
    count_skipped=$((count_skipped + 1))
    [ "$DRY_RUN" -eq 1 ] || finish_installed "$sha" "$file"
    continue
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    if trust_policy "$CURRENT_DEST" "$file" >/dev/null; then
      echo "  [dry-run] would install: $(basename "$file")"
      count_installed=$((count_installed + 1))
    else
      echo "  [dry-run] would refuse: $(basename "$file") (no valid \"team_id\", \"sha256\" or \"trust\" to authenticate it)"
      count_failed=$((count_failed + 1))
    fi
    continue
  fi

  rc=0
  if ! trust_prepare "$CURRENT_DEST" "$file"; then
    # Refused by installer-trust.sh (no way to authenticate it, a failed
    # signature or pin, or no root-owned copy): counted failed, kept cached.
    rc=1
  elif [[ "$file" == *.pkg ]] && pkg_already_satisfied "$TRUST_FILE"; then
    # Skip a pkg already installed at >= its version — see pkg_already_satisfied.
    # Record the apps it owns (not SENTINEL_NONE) so Phase 2 reconcile still
    # knows what to uninstall if the installer is later removed. Read from the
    # verified, staged copy: the bundle names it yields become root's record,
    # and a pkg in the user's cache could name any receipt (fresh-context
    # review, 2026-12-05).
    echo "  Already current (receipt satisfies its version) — skipping reinstall: $(basename "$file" .pkg)"
    INSTALLED_APPS=()
    while IFS= read -r pkgapp; do
      [ -n "$pkgapp" ] && INSTALLED_APPS+=("$pkgapp")
    done < <(pkg_app_names "$TRUST_FILE")
    trust_unstage
  else
    # TRUST_FILE is the root-owned copy when one was staged, else the cache
    # file itself; the cache file is what finish_installed removes.
    case "$TRUST_FILE" in
      *.dmg|*.iso) run_with_app_diff install_dmg "$TRUST_FILE"; rc=$? ;;
      *.zip)       run_with_app_diff install_zip "$TRUST_FILE"; rc=$? ;;
      *.xip)       run_with_app_diff install_xip "$TRUST_FILE"; rc=$? ;;
      *.mas)       run_with_app_diff install_mas "$TRUST_FILE"; rc=$? ;;
      *.pkg)       run_with_app_diff install_pkg "$TRUST_FILE"; rc=$? ;;
    esac
    trust_unstage
  fi

  if [ "$rc" -eq 0 ]; then
    # A vendor installer's bundles sit where the depth-1 diff never looks;
    # the entry's "produces" list names them. Present ones are recorded; a
    # declared path that is missing fails the install for every entry. It was
    # a warning unless the entry opted in with "verify_produces", so an
    # installer that exited 0 without its app was recorded as done (review
    # finding L5, issue #200).
    missing_produces=0
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      if [ -d "$APPS_ROOT/$p" ]; then
        INSTALLED_APPS+=("$p")
      else
        echo "    ERROR: declared bundle not found after install: $APPS_ROOT/$p"
        missing_produces=1
      fi
    done < <(manifest_field "$CURRENT_DEST" '.produces[]?')
    if [ "$missing_produces" -eq 1 ]; then
      echo "    installer remains cached for a later run"
      count_failed=$((count_failed + 1))
      NO_UNINSTALL=1
      continue
    fi
    # Dedupe before recording: a drag-install dmg that ALSO declares
    # "produces" names the same bundle twice (the depth-1 diff saw it appear,
    # the declaration names it again), and every later reader -- is_recorded,
    # the reconcile, KEEP_APPS -- would carry the duplicate.
    if [ "${#INSTALLED_APPS[@]}" -gt 1 ]; then
      declare -A seen_app=()
      uniq_apps=()
      for a in "${INSTALLED_APPS[@]}"; do
        [ -n "${seen_app[$a]:-}" ] && continue
        seen_app["$a"]=1
        uniq_apps+=("$a")
      done
      INSTALLED_APPS=("${uniq_apps[@]}")
      unset seen_app uniq_apps a
    fi
    # Pass each app name as a separate arg, or zero args (SENTINEL_NONE) if
    # the installer produced nothing under /Applications.
    if [ "${#INSTALLED_APPS[@]}" -gt 0 ]; then
      record_install "$sha" "${INSTALLED_APPS[@]}"
    else
      record_install "$sha"
    fi
    finish_installed "$sha" "$file" fresh
    count_installed=$((count_installed + 1))
  else
    count_failed=$((count_failed + 1))
    NO_UNINSTALL=1
    echo "    kept in the cache for the next run: $(basename "$file")"
  fi
done

# Xcode may have been installed by an earlier run (or by hand) while the
# developer directory still names the Command Line Tools bootstrap.sh installs
# first -- a fresh Mac's silent trap until 2026-09-12. Costs an `xcode-select
# -p` and a first-launch status check when there is nothing to do.
xcode_prepare_developer_dir

# ── Phase 2: reconcile against the manifest ─────────────────────────────────
# A record whose dest left the manifest is an orphan; the header has the
# shape. The manifest must be READABLE for any of it to run: an unreadable
# manifest is a reason to change nothing, never to uninstall everything.
count_uninstalled=0
count_orphan_kept=0

declare -A EXPECTED_DEST=()
manifest_ok=0
if [ -f "$MANIFEST" ] && jq -e '.apps | type == "object"' "$MANIFEST" >/dev/null 2>&1; then
  manifest_ok=1
  while IFS= read -r d; do [ -n "$d" ] && EXPECTED_DEST["$d"]=1; done < <(manifest_dests)
fi
if [ "$manifest_ok" -eq 0 ] && [ "$NO_UNINSTALL" -eq 0 ]; then
  echo "  WARNING: manifest unreadable ($MANIFEST) — skipping the uninstall phase."
  NO_UNINSTALL=1
fi

# KEEP_APPS: everything a still-listed record or a cached installer owns.
# Built unconditionally, because phase 3 asks it the same question phase 2
# does -- "is this app one of ours?" -- and must be able to ask it on a run
# where there is nothing to reconcile.
declare -A KEEP_APPS=()
# A declared bundle stays protected even before its current installer has been
# fetched. This makes a manifest key/format migration safe through an offline
# or iCloud-evicted run (Reveal zip -> dmg, measured 2026-09-22).
for dest in "${!EXPECTED_DEST[@]}"; do
  while IFS= read -r app; do [ -n "$app" ] && KEEP_APPS["$app"]=1; done \
    < <(manifest_field "$dest" '.produces[]?')
done
for rec in "$INSTALLED_DIR"/*; do
  [ -f "$rec" ] || continue
  case "$rec" in *.tmp) continue ;; esac   # a partial write, never a record
  dest="$(basename "$rec")"; dest="${dest//__//}"
  [ -n "${EXPECTED_DEST[$dest]:-}" ] || continue
  while IFS= read -r app; do [ -n "$app" ] && KEEP_APPS["$app"]=1; done < <(rec_apps "$rec")
done
for sha in "${!EXPECTED_SHA[@]}"; do
  while IFS= read -r app; do KEEP_APPS["$app"]=1; done < <(registry_apps "$sha")
done

# LEAVE_APPS: the host's leave list (common + its own). Both uninstall paths
# honour it: phase 3 never sweeps these bundles, and phase 2 keeps one whose
# manifest entry was dropped and lets its record go, so the app stays as an
# unmanaged one the flake no longer fetches (2026-12-06: an upstream that
# vanished, with the installed copy wanted).
declare -A LEAVE_APPS=()
while IFS= read -r p; do [ -n "$p" ] && LEAVE_APPS["$p"]=1; done < <(unmanaged_leave)

if [ "$NO_UNINSTALL" -eq 0 ]; then
  for rec in "$INSTALLED_DIR"/*; do
    [ -f "$rec" ] || continue
    # A <dest>.tmp is a partial write (or one the pre-2026-09-08
    # record_installed never renamed), NOT a record of a removed entry: read
    # as one it would uninstall a perfectly good app on the next switch.
    case "$rec" in *.tmp) continue ;; esac
    dest="$(basename "$rec")"; dest="${dest//__//}"
    [ -n "${EXPECTED_DEST[$dest]:-}" ] && continue   # still in the manifest
    apps=()
    while IFS= read -r app; do [ -n "$app" ] && apps+=("$app"); done < <(rec_apps "$rec")
    echo "  No longer in the manifest: $dest"
    # An iOS app the `.ipa` kind installed before 2026-12-27. Taking the entry
    # out is what the change asks of its owner, not a wish to lose the app:
    # the record goes, the app stays, and phase 3 leaves it alone as an iOS
    # bundle (ios_app).
    case "$dest" in *.ipa)
      echo "    iOS apps are Eider's now (${apps[*]:-no bundle recorded}): nothing removed; record dropped"
      if [ "$DRY_RUN" -eq 0 ]; then
        rm -f "$rec"
        [ "$ROOT_STATE" -eq 0 ] || user_run /bin/rm -f -- "$USER_STATE_DIR/installed/$(basename "$rec")" 2>/dev/null || true
      fi
      continue ;;
    esac
    # A vendor uninstaller recorded at install time runs first (Adobe's
    # desktop app is daemons and a Utilities tree, not one bundle); the
    # bundles below are then leftovers. A failing uninstaller keeps the
    # record so the app is never half-removed.
    un=$(sed -n 's/^uninstall=//p' "$rec" | head -1)
    # Only a root run, from root's own record, runs one (H1): a user-shell
    # run's records are the user's to write, and the argv would run through
    # sudo. It leaves the whole entry to the next switch instead.
    if [ -n "$un" ] && [ "$ROOT_STATE" -eq 0 ]; then
      echo "    its vendor uninstaller runs as root at the next switch, from root's record; record kept"
      continue
    fi
    if ! vendor_uninstall "$rec"; then
      echo "    WARNING: vendor uninstaller failed — record kept; uninstall by hand and re-run"
      continue
    fi
    # Names a root run took from a user-writable record (import_user_records,
    # an entry with no "produces") protect their apps but never remove them.
    if [ "$ROOT_STATE" -eq 1 ] && grep -qx 'apps_from=user' "$rec" 2>/dev/null; then
      echo "    its apps were named by a user-writable record: nothing removed (remove them by hand)"
      if [ "$DRY_RUN" -eq 0 ]; then
        rm -f "$rec"
        user_run /bin/rm -f -- "$USER_STATE_DIR/installed/$(basename "$rec")" 2>/dev/null || true
      fi
      continue
    fi
    deferred=0
    for app in "${apps[@]}"; do
      if [ -n "${KEEP_APPS[$app]:-}" ]; then
        echo "    keep $app — vouched-for by another entry"
        count_orphan_kept=$((count_orphan_kept + 1))
      elif [ -n "${LEAVE_APPS[$app]:-}" ]; then
        echo "    keep $app — on this host's leave list"
        count_orphan_kept=$((count_orphan_kept + 1))
      else
        urc=0; uninstall_app "$app" "$(rec_appid "$rec" "$app")" || urc=$?
        # 3 = the switch runs inside this app, 4 = it would not go to the
        # Trash: keep the record, retry next time.
        case "$urc" in 3|4) deferred=1 ;; *) count_uninstalled=$((count_uninstalled + 1)) ;; esac
      fi
    done
    if [ "$DRY_RUN" -eq 0 ] && [ "$deferred" -eq 0 ]; then
      rm -f "$rec"
      # The user's twin of a record root just acted on is stale now. Deleted
      # with the user's rights (user_run): the directory is the user's.
      [ "$ROOT_STATE" -eq 0 ] || user_run /bin/rm -f -- "$USER_STATE_DIR/installed/$(basename "$rec")" 2>/dev/null || true
    fi
  done
  # A user-side record for an entry the manifest no longer lists, with no
  # record of root's: root never acts on it (it could have been written by
  # anything running as the user). Said once and dropped; the app stays. The
  # listing and the delete run as the user (user_run): a symlinked installed/
  # must not become a root `rm -f` over another directory (fresh-context
  # review, 2026-12-05).
  if [ "$ROOT_STATE" -eq 1 ]; then
    while IFS= read -r n; do
      case "$n" in .*|*/*|''|*.tmp) continue ;; esac
      dest="${n//__//}"
      [ -n "${EXPECTED_DEST[$dest]:-}" ] && continue
      [ -e "$INSTALLED_DIR/$n" ] && continue
      echo "  NOTE: $dest left the manifest, but only a user-writable record says what it installed: nothing removed (remove its app by hand)"
      [ "$DRY_RUN" -eq 1 ] || user_run /bin/rm -f -- "$USER_STATE_DIR/installed/$n" 2>/dev/null || true
    done < <(user_run /bin/ls -1 -- "$USER_STATE_DIR/installed" 2>/dev/null)
  fi
fi

# ── Phase 3: reconcile UNMANAGED apps ───────────────────────────────────────
# Everything at depth 1 in /Applications this flake cannot account for
# (2026-09-08). The exemptions, the two App-Store/iOS owners added on
# 2026-09-12 and the four guards on removal are in the header; each is
# enforced inline below. Runs under phase 2's fail-safes: --no-uninstall, an
# unreadable manifest and a broken installer all skip it.
count_unmanaged=0
if [ "$NO_UNINSTALL" -eq 0 ]; then
  # The bundles the manifest itself claims. Records alone are not enough:
  # installed/ is written by an install, so a Mac whose apps predate the
  # record scheme (or whose entry has not been fetched yet) has none, and
  # every flake-managed app would read as unmanaged.
  declare -A MANAGED_APPS=()
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    # A produces path with a subfolder names a bundle somewhere else
    # (Utilities/.../Creative Cloud.app) and can never be the depth-1 app.
    case "$p" in */*) continue ;; esac
    MANAGED_APPS["$p"]=1
  done < <(manifest_produces)

  um_mode="$(unmanaged_mode)"
  case "$um_mode" in uninstall|report) ;; *) um_mode="report" ;; esac

  # Ownership must be COMPLETE before anything is trashed. An entry with
  # neither an installed/<dest> record nor a declared "produces" (an empty
  # list counts as declared: "this one owns no bundle") leaves phase 3 unable
  # to say which app is that entry's, and the app would read as unmanaged.
  # One such entry downgrades the whole run to report.
  um_unknown=""
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    [ -f "$(rec_path "$d")" ] && continue
    [ "$(manifest_field "$d" 'has("produces")')" = "true" ] && continue
    um_unknown="${um_unknown:+$um_unknown, }$d"
  done < <(manifest_dests)
  if [ -n "$um_unknown" ]; then
    echo "  NOTE: unmanaged reconcile reports only: ownership unknown for $um_unknown (no install record and no \"produces\")"
    um_mode="report"
  fi

  declare -A UM_CANDIDATE=()
  while IFS= read -r -d '' appdir; do
    app="$(basename "$appdir")"
    bid=""
    [ -f "$appdir/Contents/Info.plist" ] && \
      bid=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$appdir/Contents/Info.plist" 2>/dev/null || echo "")
    case "$bid" in com.apple.*) continue ;; esac        # Apple's own, incl. the Safari stub
    [ -n "${KEEP_APPS[$app]:-}" ] && continue           # a record or a cached installer owns it
    [ -n "${MANAGED_APPS[$app]:-}" ] && continue        # a manifest entry declares it
    [ -n "${LEAVE_APPS[$app]:-}" ] && continue          # the manifest says leave it alone
    jamf_installed "$appdir" && continue                # MDM's, not ours
    # Everything past here is unmanaged. Marked as a candidate first, so the
    # sweep below keeps its seen-stamp whatever the outcome of this run.
    UM_CANDIDATE["$app"]=1

    # Two more owners no reconcile may take an app from (2026-09-12), both
    # NAMED ONCE and then left alone for good -- unlike the reports below they
    # are not a pending action, so repeating them at every switch would be
    # noise. The marker is unmanaged/owned/<App>.app, deliberately NOT the
    # seen-stamp: seen/ means "strike one, the clock is running", and an app
    # that stops matching the owner test (a receipt gone, a re-signed bundle)
    # must start from a fresh announcement, not from a stamp that already
    # counts as its warning.
    #   - the App Store (a Contents/_MASReceipt): the Store installs and
    #     updates it, and the leave list cannot be expected to list every app
    #     bought on either Mac.
    #   - an iOS or Mac Catalyst bundle (UIDeviceFamily): what
    #     Eider's installer leaves, and what Apple's own iPhone-app wrapper
    #     and any Catalyst app carry. Deliberately wide: installers.md has
    #     promised since 2026-09-06 that these are never touched here, and a
    #     Catalyst app is the same kind of hand-installed bundle.
    um_owner=""
    mas_installed "$appdir" && um_owner="the App Store (_MASReceipt)"
    [ -z "$um_owner" ] && ios_app "$appdir" && um_owner="an iOS or Mac Catalyst bundle (UIDeviceFamily), installed by Eider or Apple's iPhone-app wrapper"
    if [ -n "$um_owner" ]; then
      if [ ! -f "$UNMANAGED_OWNED/$app" ]; then
        echo "  unmanaged: $app is $um_owner -- left alone, always"
        if [ "$DRY_RUN" -eq 0 ]; then
          mkdir -p "$UNMANAGED_OWNED" 2>/dev/null
          date '+%Y-%m-%d %H:%M:%S' > "$UNMANAGED_OWNED/$app" 2>/dev/null || true
        fi
      fi
      continue
    fi
    # Not owned (any more): drop a stale owned-marker so the next change of
    # ownership is announced again.
    [ "$DRY_RUN" -eq 0 ] && rm -f "$UNMANAGED_OWNED/$app" 2>/dev/null

    # It came back after this flake removed it: something else installs it
    # (an MDM policy, a login item, another package). Taking it away again
    # every switch is a fight neither side wins, so this is final.
    if [ -f "$UNMANAGED_REMOVED/$app" ]; then
      echo "  unmanaged: $app came back after this flake removed it on $(head -1 "$UNMANAGED_REMOVED/$app" 2>/dev/null) -- something else manages it; left alone (add it to unmanaged.$HOST.leave, or delete $UNMANAGED_REMOVED/$app to try again)"
      continue
    fi

    if [ "$um_mode" != "uninstall" ]; then
      echo "  unmanaged (not installed by this flake; would uninstall in mode \"uninstall\"): $app"
      continue
    fi

    # Running: skipped, never killed. Phase 2 quits an app it is entitled to
    # remove; this phase acts on a rule, not on a record, so a user working
    # in the app decides, not the switch.
    if app_running "$appdir"; then
      echo "  unmanaged: $app is running -- skipped; quit it and switch again"
      continue
    fi

    # Two strikes: the first switch that meets it only says so.
    if [ ! -f "$UNMANAGED_SEEN/$app" ]; then
      echo "  unmanaged (not installed by this flake): $app -- uninstalled after $(dur_h "$UNMANAGED_GRACE") unless added to unmanaged.$HOST.leave"
      if [ "$DRY_RUN" -eq 0 ]; then
        mkdir -p "$UNMANAGED_SEEN" 2>/dev/null
        date '+%Y-%m-%d %H:%M:%S' > "$UNMANAGED_SEEN/$app" 2>/dev/null || true
      fi
      continue
    fi

    # ...and the strikes must be a DAY apart, not two runs apart (2026-09-12).
    # The stamp carried no time component, so the second strike could be the
    # second switch of the same minute -- and `xcode-signin` runs install-apps
    # itself, which on a fresh Mac made "announced one switch ahead" mean
    # "announced two minutes ahead" for a hand-installed password manager or a
    # local-testing agent. A day is long enough for a human to read the first
    # switch's output and add the app to the leave list.
    um_age=$(stamp_age "$UNMANAGED_SEEN/$app")
    if [ "$um_age" -lt "$UNMANAGED_GRACE" ]; then
      echo "  unmanaged: $app -- seen $(dur_h "$um_age") ago; uninstalled after $(dur_h "$UNMANAGED_GRACE") unless added to unmanaged.$HOST.leave"
      continue
    fi

    echo "  Unmanaged (not installed by this flake): $app"
    UNMANAGED_UNINSTALL=1
    uninstall_app "$app"; urc=$?
    UNMANAGED_UNINSTALL=0
    if [ "$urc" -eq 0 ]; then
      count_unmanaged=$((count_unmanaged + 1))
      if [ "$DRY_RUN" -eq 0 ]; then
        mkdir -p "$UNMANAGED_REMOVED" 2>/dev/null
        date '+%Y-%m-%d %H:%M:%S' > "$UNMANAGED_REMOVED/$app" 2>/dev/null || true
        rm -f "$UNMANAGED_SEEN/$app" 2>/dev/null
      fi
    fi
    # -type d, so a symlinked "app" in /Applications is never a candidate.
  done < <(/usr/bin/find /Applications -maxdepth 1 -type d -name '*.app' -print0 2>/dev/null)

  # Stamps must not accumulate: an app that stopped being a candidate -- put
  # on a leave list, adopted by a manifest entry, or simply gone -- starts
  # again from the first sighting if it ever comes back. Both marker kinds,
  # for the same reason.
  if [ "$DRY_RUN" -eq 0 ]; then
    for d in "$UNMANAGED_SEEN" "$UNMANAGED_OWNED"; do
      [ -d "$d" ] || continue
      for f in "$d"/*; do
        [ -f "$f" ] || continue
        [ -n "${UM_CANDIDATE[$(basename "$f")]:-}" ] || rm -f "$f"
      done
    done
  fi
fi

# Root's state is not handed to the user any more (WHOSE STATE, near the
# top): a root run writes only /var/db/nix-app-installer, a user run only its
# own ~/.local/state copy.

# ── Summary ─────────────────────────────────────────────────────────────────
prefix=""
[ "$DRY_RUN" -eq 1 ] && prefix="[dry-run] "
echo "${prefix}install-apps: $count_installed installed, $count_skipped already present, $count_failed failed, $count_uninstalled uninstalled, $count_orphan_kept orphan-kept-by-other, $count_unmanaged unmanaged uninstalled."

# Non-zero when anything failed, so a caller (activation, xcode-signin) can
# tell; activation still never aborts on it (review finding L5, issue #200).
exit "$((count_failed > 0))"
