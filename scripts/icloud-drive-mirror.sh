#!/usr/bin/env bash
# One-way mirror of the small, useful filing folders from iCloud Drive into
# this host's OWN Google Drive, under the same [NN] names. It is one-way
# (two sync engines over one set of files cause conflict loops and doubled
# storage), large files are excluded (they belong in Drive alone), and there is
# an account-safety gate below (personal iCloud must never reach a
# corporate Drive — belt-and-braces beside the launchd gate on sc.features.icloudMirror).
#
# Additive by default (never deletes from Drive). Dry run by default.
#
#   icloud-drive-mirror.sh [--apply] [--max-size BYTES] [--delete]
#
# Defaults: --max-size 104857600 (100 MB). --delete propagates iCloud deletions
# to the Drive mirror (rsync --delete) — off by default.

set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
# shellcheck source=lib/credentials.sh
. "$_LIBDIR/credentials.sh"
# area_named: the one "the area whose name after the [NN] prefix is X" lookup,
# shared with filing-system and filing-sweep.
# shellcheck source=lib/filing.sh
. "$_LIBDIR/filing.sh"
unset _LIBDIR

sc_load_paths

APPLY=0
MAX_SIZE=104857600            # 100 MB
DO_DELETE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --apply)    APPLY=1; shift ;;
    --max-size) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "icloud-drive-mirror: --max-size needs a value" >&2; exit 2; }; MAX_SIZE="$2"; shift 2 ;;
    --delete)   DO_DELETE=1; shift ;;
    -h|--help)  awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *)          echo "unknown flag: $1" >&2; exit 2 ;;
  esac
done

export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:/nix/var/nix/profiles/default/bin:$HOME/.nix-profile/bin:$PATH"

LOG="$HOME/.cache/system-config/icloud-drive-mirror.log"
log_init "$LOG"
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG"; }

SRC="${SC_ICLOUD:-}/Documents"
DEST="${SC_MY_DRIVE:-}"

[ -n "${SC_ICLOUD:-}" ] && [ -d "$SRC" ] || { log "iCloud Documents not present ($SRC) — skipping"; exit 0; }
[ -n "${SC_MY_DRIVE:-}" ] && [ -d "$DEST" ] || { log "own Drive not mounted ($DEST) — skipping"; exit 0; }

# Account-safety gate: never mirror personal iCloud docs into the work Drive.
# Four refusals, because any single one is a typo away from copying personal
# files into an employer's account. The first is the setting that also
# creates the agent, so it guards a hand run and a stale file, not a wrong
# option; the second is a declaration of its own, and the last two are facts
# about the accounts:
#   - the declaration: this Mac's configuration turns the mirror on
#     (SC_ICLOUD_MIRROR, from sc.features.icloudMirror; the agent exists only
#     there), so off, or a paths.env that does not say, is a no. The Mac's
#     label decides nothing: until 2026-12-03 this leg asked for the role
#     `personal`, which a label of the user's own could never be;
#   - the Mac is not one an employer manages: SC_MDM_PROFILE is rendered
#     where sc.features.mdmEnrollment is on (the work role's module), and
#     such a Mac is refused whatever else it declares. This is what the role
#     `work` used to answer, and the one refusal that sees an employer
#     address other than the declared one. The build refuses the two options
#     together as well (hosts/common/sc.nix);
#   - the account paths.env names: the declared work account
#     (SC_WORK_ACCOUNT), or either side unknown, is a no. An undeclared work
#     account cannot be told from a personal one;
#   - the mount the destination really is in: Google Drive's folder carries
#     its account's address, and that address decides whatever paths.env
#     calls the folder.
_dest_real="$(cd "$DEST" 2>/dev/null && pwd -P)" || _dest_real=""
_dest_acct=""
case "$_dest_real" in
  */Library/CloudStorage/GoogleDrive-*)
    _dest_acct="${_dest_real#*/Library/CloudStorage/GoogleDrive-}"; _dest_acct="${_dest_acct%%/*}" ;;
esac
_why=""
if [ -z "${SC_ICLOUD_MIRROR:-}" ]; then
  _why="paths.env does not say whether this host declares the mirror (it is older than this script: switch first)"
elif [ "$SC_ICLOUD_MIRROR" != 1 ]; then
  _why="this host does not declare the mirror (sc.features.icloudMirror is off)"
elif [ -n "${SC_MDM_PROFILE:-}" ]; then
  _why="this host is declared as one an employer manages (sc.features.mdmEnrollment)"
elif [ -z "${SC_DRIVE_ACCOUNT:-}" ] || [ -z "${SC_WORK_ACCOUNT:-}" ] \
     || [ "$(sc_account_kind "$SC_DRIVE_ACCOUNT")" = work ]; then
  _why="this host's Drive account is the work account or cannot be told from it ('${SC_DRIVE_ACCOUNT:-unset}')"
elif [ -n "$_dest_acct" ] && [ "$(sc_account_kind "$_dest_acct")" = work ]; then
  _why="the destination is inside the work account's Drive ($_dest_real)"
fi
if [ -n "$_why" ]; then
  log "$_why — refusing to mirror personal iCloud into it"
  exit 0
fi
unset _dest_real _dest_acct _why

command -v rsync >/dev/null 2>&1 || { log "rsync not found — skipping"; exit 0; }

# Only the "useful documents" folders; QuickShare/Backups/Archive are out of
# scope. Folder identity is the trailing label with the "[NN] " prefix
# stripped (resolve_folder below) — same rule filing-system.sh applies.
# Alias spellings (a folder under an older name) are that script's job to rename, not this one's.
FOLDERS=("[01] Personal" "[02] Work" "[03] Reference Docs")

# Resolve a canonical folder to whatever top-level dir carries the same
# trailing label, or echo the canonical name (for mkdir) when nothing does.
# The exact name is tried first, so a root that happens to hold two spellings
# keeps the canonical one rather than whichever find returns first.
resolve_folder() {   # resolve_folder <root> <canonical>
  local root=$1 canon=$2 found
  [ -d "$root/$canon" ] && { printf '%s' "$canon"; return; }
  found="$(area_named "$root" "${canon#\[*\] }")" && { printf '%s' "${found##*/}"; return; }
  printf '%s' "$canon"
}

# rsync's exclude patterns treat [ ] * ? as wildcards and every folder in the
# filing tree has brackets in its name, so each path is escaped. The whole
# batch goes through ONE sed: the per-hit form cost two forks per excluded
# item, 36 of them across [01]-[03] on the personal Mac (measured 2026-09-20).
append_excludes() {   # append_excludes <exclude-file> <newline-separated paths>
  [ -n "$2" ] || return 0
  printf '%s' "$2" | sed -e 's/[][*?]/\\&/g' >> "$1"
}

# iCloud ("Optimize Mac Storage") can evict any of these files to a dataless
# stub, and reading a stub is not safe: rsync fails per file with "Resource
# deadlock avoided" (the 2026-08-30 run lost [02] Work to exactly that), and
# other read paths block indefinitely (the 2026-08-25 nix-switch hang).
# Metadata-only, batched into one `stat` for the whole tree rather than one
# process per file; has_local_bytes_fields() (scripts/lib/fs.sh) is the same
# decision has_local_bytes() makes from a single stat, applied here to the
# %Sf|%z|%b already in hand. Evicted files are skipped this run and mirror
# later, once something faults them back in; forcing a download here would
# fight Optimize Mac Storage over the same bytes (the icloud-evict lesson).
dataless_excludes() {   # dataless_excludes <dir> <exclude-file>; echoes count
  local dir=$1 out=$2 line rest flags size blocks path hits="" n=0 entries metadata
  : > "$out"
  entries=$(mktemp -t mirror-entries) || return 1
  metadata=$(mktemp -t mirror-metadata) || { rm -f "$entries"; return 1; }
  # 2026-10-16: a failed find or stat can omit an evicted file from the
  # exclusions, so the whole area must wait for the next healthy scan.
  if ! find "$dir" -type f -print0 > "$entries" 2>/dev/null ||
     { [ -s "$entries" ] && ! xargs -0 /usr/bin/stat -f '%Sf|%z|%b|%N' < "$entries" > "$metadata" 2>/dev/null; }; then
    rm -f "$entries" "$metadata"
    return 1
  fi
  while IFS= read -r line; do
    flags=${line%%|*}; rest=${line#*|}
    size=${rest%%|*};  rest=${rest#*|}
    blocks=${rest%%|*}; path=${rest#*|}
    if ! has_local_bytes_fields "$flags" "$size" "$blocks"; then
      hits="${hits}/${path#"$dir"/}
"
      n=$((n + 1))
    fi
  done < "$metadata"
  rm -f "$entries" "$metadata"
  append_excludes "$out" "$hits"
  printf '%s' "$n"
}

# Credential material never crosses clouds: the signing certs/profiles under
# [02] Work are WORK credential material, and a personal-Drive copy is exactly
# the cross-account leak the per-host account split prevents. The names are
# scripts/lib/credentials.sh's, the one list the downloads sweep also uses
# (2026-09-19; a static --exclude list here until then). rsync's patterns are
# case-sensitive and that list is not, so the matches are found by name and
# appended to the same exclude file as the evicted ones; excluding a folder
# excludes everything under it.
credential_excludes() {   # credential_excludes <dir> <exclude-file>; echoes count
  local dir=$1 out=$2 p hits="" n=0
  # Key-file names at any depth, never inside a bundle (credential_paths);
  # the broad word rules are for loose top-level files the sweep sees, not
  # for documents filed in a tree.
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    hits="${hits}/${p}
"
    n=$((n + 1))
  done < <(credential_paths "$dir")
  append_excludes "$out" "$hits"
  printf '%s' "$n"
}

# --timeout=120: one wedged FileProvider read fails that file, not the run.
rs=(rsync -rlt --update --modify-window=2 --max-size="$MAX_SIZE" --timeout=120
    --exclude='.DS_Store' --exclude='.localized' --exclude='*.crdownload'
    --exclude='*.download' --exclude='*.part' --exclude='#recycle')
[ "$DO_DELETE" -eq 1 ] && rs+=(--delete)
[ "$APPLY" -eq 0 ] && rs+=(--dry-run --itemize-changes)

pfx=""; [ "$APPLY" -eq 0 ] && pfx="[dry-run] "
log "${pfx}mirror iCloud/Documents -> $SC_DRIVE_ACCOUNT Drive  (cap $((MAX_SIZE/1048576)) MB, delete=$DO_DELETE)"

rc=0
for folder in "${FOLDERS[@]}"; do
  src_name=$(resolve_folder "$SRC" "$folder")
  [ -d "$SRC/$src_name" ] || continue
  dest_name=$(resolve_folder "$DEST" "$folder")
  excl=$(mktemp -t mirror-dataless) || { log "  WARNING: mktemp failed for $folder"; rc=1; continue; }
  if ! n_evicted=$(dataless_excludes "$SRC/$src_name" "$excl"); then
    log "  WARNING: source metadata scan failed for $folder — skipping area"
    rm -f "$excl"; rc=1; continue
  fi
  [ "$n_evicted" -gt 0 ] \
    && log "  $folder: skipping $n_evicted evicted (dataless) file(s) — they mirror once re-materialised"
  n_cred=$(credential_excludes "$SRC/$src_name" "$excl")
  [ "$n_cred" -gt 0 ] \
    && log "  $folder: never mirroring $n_cred credential-named item(s) (scripts/lib/credentials.sh)"
  if [ "$APPLY" -eq 1 ] && ! mkdir -p "$DEST/$dest_name" 2>/dev/null; then
    log "  WARNING: cannot create destination for $folder"
    rm -f "$excl"; rc=1; continue
  fi
  # Trailing slash on the source: copy the folder's CONTENTS into the matching
  # dest folder, so a differing [NN] prefix on either side never nests a dup.
  if "${rs[@]}" --exclude-from="$excl" "$SRC/$src_name/" "$DEST/$dest_name/" >>"$LOG" 2>&1; then
    log "  ok: $folder"
  else
    log "  WARNING: rsync failed for $folder"; rc=1
  fi
  rm -f "$excl"
done

log "${pfx}done"
exit "$rc"
