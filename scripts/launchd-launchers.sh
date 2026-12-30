#!/usr/bin/env bash
# launchd-launchers: the per-job copies of helpers/launchd-job.sh that launchd
# jobs start through. macOS names a row of Login Items after the basename of a
# job's program, so a job started as /bin/sh is listed as "sh" (measured
# 2026-12-31). The copies live outside the Nix store: they must be there before
# the store volume is mounted, which is what they wait for.
#
# Two steps, because a launcher may only be removed once launchd has let go of
# its job: `install` before the jobs are loaded, `prune` after. Only a file
# that carries the launcher's mark is ever removed.
#
# Runs under /bin/bash 3.2 as root and under home-manager's store-only PATH.
set -u

usage() {
  cat <<'EOF'
Usage: launchd-launchers install --dir DIR --launcher FILE [--owner USER:GROUP] [NAME...]
       launchd-launchers prune --dir DIR [NAME...]
  install  copy FILE to DIR/NAME, mode 755, for each NAME
  prune    remove the launchers in DIR that no NAME names
EOF
}
refuse() { echo "launchd-launchers: $1" >&2; exit "${2:-2}"; }

case "${1:-}" in
  -h | --help) usage; exit 0 ;;
  install | prune) mode="$1"; shift ;;
  *) usage >&2; exit 2 ;;
esac
dir="" launcher="" owner=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) dir="${2:-}"; shift 2 || refuse "--dir needs a value" ;;
    --launcher) launcher="${2:-}"; shift 2 || refuse "--launcher needs a value" ;;
    --owner) owner="${2:-}"; shift 2 || refuse "--owner needs a value" ;;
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

# The directory must be this user's own: a launcher in somebody else's could be
# swapped under a job.
own_dir() { [ -d "$dir" ] && [ -O "$dir" ] || refuse "$dir is not a directory of this user's" 1; }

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
  keep=0
  for name in "$@"; do [ "${file##*/}" != "$name" ] || keep=1; done
  [ "$keep" -eq 1 ] || rm -f "$file" || rc=1
done
exit "$rc"
