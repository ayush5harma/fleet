#!/usr/bin/env bash
# launchd-launchers: the per-job copies of helpers/launchd-job.sh that launchd
# jobs start through. macOS names a row of Login Items after the basename of a
# job's program, so a job started as /bin/sh is listed as "sh" (measured
# 2026-12-31). The copies live outside the Nix store: they must be there before
# the store volume is mounted, which is what they wait for.
#
# Two steps, because a launcher may only be removed once launchd has let go of
# its job: `install` before the jobs are loaded, `prune` after. Only a file
# that carries the launcher's mark is ever removed, and never one that a job
# file still installed names.
#
# Runs under /bin/bash 3.2 as root and under home-manager's store-only PATH.
set -u

usage() {
  cat <<'EOF'
Usage: launchd-launchers install --dir DIR --launcher FILE [--owner USER:GROUP] [NAME...]
       launchd-launchers prune --dir DIR [--plists JOBDIR]... [NAME...]
  install  copy FILE to DIR/NAME, mode 755, for each NAME
  prune    remove the launchers in DIR that no NAME names and no job file
           (*.plist) in a JOBDIR starts through
EOF
}
refuse() { echo "launchd-launchers: $1" >&2; exit "${2:-2}"; }

case "${1:-}" in
  -h | --help) usage; exit 0 ;;
  install | prune) mode="$1"; shift ;;
  *) usage >&2; exit 2 ;;
esac
dir="" launcher="" owner="" plists=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) dir="${2:-}"; shift 2 || refuse "--dir needs a value" ;;
    --launcher) launcher="${2:-}"; shift 2 || refuse "--launcher needs a value" ;;
    --owner) owner="${2:-}"; shift 2 || refuse "--owner needs a value" ;;
    --plists) [ $# -ge 2 ] || refuse "--plists needs a value"; plists+=("$2"); shift 2 ;;
    -h | --help) usage; exit 0 ;;
    -*) refuse "unknown argument: $1" ;;
    *) break ;;
  esac
done
case "$dir" in /*) ;; *) refuse "--dir must be an absolute path" ;; esac
for name in "$@"; do
  case "$name" in
    "" | .* | -* | *[!A-Za-z0-9._-]*) refuse "not a job name: '$name'" ;;
  esac
done
[ ! -L "$dir" ] || refuse "$dir is a symbolic link" 1

# path_is_closed DIR UID: DIR and every directory above it is a real directory
# that belongs to UID or to root, and none lets group or others write. A sticky
# directory passes: in it only an owner renames or removes an entry.
path_is_closed() {
  local p="$1" uid="$2" owner mode
  while :; do
    [ -d "$p" ] && [ ! -L "$p" ] || return 1
    owner="$(/usr/bin/stat -f %u "$p" 2>/dev/null)" && mode="$(/usr/bin/stat -f %Lp "$p" 2>/dev/null)" || return 1
    [ "$owner" = 0 ] || [ "$owner" = "$uid" ] || return 1
    [ $(( 8#$mode & 8#22 )) -eq 0 ] || [ -k "$p" ] || return 1
    [ "$p" != / ] || return 0
    p="$(dirname "$p")"
  done
}

# The directory must be this user's own: a launcher in somebody else's could be
# swapped under a job. Root's launchers are run as root, where the job used to
# be /bin/sh and a store path, so for root the whole path has to be closed too:
# a directory above that another account can write in would let it put its own
# directory, and its own program, in this one's place.
own_dir() {
  [ -d "$dir" ] && [ -O "$dir" ] || refuse "$dir is not a directory of this user's" 1
  [ "$(id -u)" -ne 0 ] || path_is_closed "$dir" 0 \
    || refuse "$dir, or a directory above it, can be changed by an account that is not root" 1
}

# still_named FILE: a job file in one of the --plists directories starts
# through FILE. home-manager keeps a removed agent's plist, still loaded, when
# it was changed by hand; that job's launcher has to stay with it.
still_named() {
  local d
  for d in ${plists[@]+"${plists[@]}"}; do
    [ -d "$d" ] || continue
    grep -qsF -- "<string>$1</string>" "$d"/*.plist && return 0
  done
  return 1
}

if [ "$mode" = install ]; then
  [ $# -gt 0 ] || exit 0
  [ -f "$launcher" ] || refuse "no launcher at '$launcher'" 1
  umask 022
  mkdir -p "$dir" || refuse "cannot make $dir" 1
  own_dir
  chmod 755 "$dir" || exit 1
  [ -z "$owner" ] || chown "$owner" "$dir" || exit 1
  for name in "$@"; do
    dst="$dir/$name"
    [ ! -L "$dst" ] || rm -f "$dst" || exit 1
    [ ! -d "$dst" ] || refuse "$dst is a directory" 1
    # An unchanged file is left alone, so macOS keeps seeing the same program;
    # a new one arrives by rename, since a job may be starting through it.
    if ! cmp -s "$launcher" "$dst"; then
      tmp="$(mktemp "$dir/.tmp.XXXXXX")" || exit 1
      if ! { cp "$launcher" "$tmp" && chmod 755 "$tmp" && mv -f "$tmp" "$dst"; }; then
        rm -f "$tmp"; refuse "cannot write $dst" 1
      fi
    fi
    chmod 755 "$dst" || exit 1
    [ -z "$owner" ] || chown "$owner" "$dst" || exit 1
  done
  exit 0
fi

[ -e "$dir" ] || exit 0
own_dir
rc=0
for file in "$dir"/* "$dir"/.tmp.*; do
  [ -f "$file" ] && [ ! -L "$file" ] || continue
  grep -q '^# fleet-launchd-job' "$file" || continue
  # -ef, not the spelling: on a case-insensitive disk a job renamed only in
  # case still starts through the file of the old spelling.
  keep=0
  for name in "$@"; do [ ! "$file" -ef "$dir/$name" ] || keep=1; done
  [ "$keep" -eq 1 ] || still_named "$file" || rm -f "$file" || rc=1
done
exit "$rc"
