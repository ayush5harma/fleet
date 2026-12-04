# shellcheck shell=bash
# Stamps: let a job skip itself when a digest of its inputs and outputs is the
# one its last clean run recorded. The caller builds the digest (see
# scripts/sync-ssh-keys.sh); this keeps the read and the atomic 0600 write.
# Source via: . "$_LIBDIR/stamp.sh". bash 3.2 compatible.

# stamp_fresh <stamp-file> <digest>: 0 when the stamp holds exactly this digest.
stamp_fresh() {
  local cur=""
  [ -n "${2:-}" ] && [ -f "$1" ] || return 1
  IFS= read -r cur < "$1" 2>/dev/null || true
  [ "$cur" = "$2" ]
}

# stamp_write <stamp-file> <digest>: temp file in the same directory, then
# rename, mode 0600 (the digest can cover private keys), creating the
# directory. A failure returns 1 and leaves no temp file; callers treat it as
# "no stamp", never as an error.
stamp_write() {
  local dir tmp
  dir=$(dirname "$1")
  mkdir -p "$dir" 2>/dev/null || return 1
  tmp=$(mktemp "$dir/.stamp.XXXXXX") || return 1
  chmod 600 "$tmp"
  if printf '%s\n' "$2" > "$tmp" && mv "$tmp" "$1"; then return 0; fi
  rm -f "$tmp"
  return 1
}
