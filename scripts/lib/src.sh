#!/usr/bin/env bash
# Writable working copies of the read-only side-project sources (the public
# repos this flake pins as `flake = false` inputs; docs/reference.md,
# "What comes from where").
# Source via the same _LIBDIR probe as the other helpers here:
#   _LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib"
#   . "$_LIBDIR/src.sh"
#
# TWO properties of the Nix store make a store path unusable as a build
# directory, and both fail QUIETLY in opposite directions:
#
#   1. It is READ-ONLY. Each extracted repo's build.sh writes a .build.log
#      beside its own sources on a compile error, so a build straight out of
#      the store dies on the error path instead of reporting the compile error.
#   2. Every file in it has mtime 1 (the epoch). Both build scripts skip when
#      nothing under Sources/ is newer than the installed binary, so after an
#      input bump the NEW sources still look older than the OLD binary and the
#      app is never rebuilt -- the app silently stays at the previous rev.
#
# sc_src_workdir answers both: one copy per store path, made writable, kept
# under ~/.cache/system-config/src/<name>-<store hash>/, and it reports whether
# it had to make that copy. The caller forces the build exactly then (mtimes
# are not evidence here, per (2)), and an unchanged input costs one stat.
#
# THE ORIGIN STAMP MEANS "BUILT FROM THIS", NOT "COPIED FROM THIS", so it is
# written by sc_src_mark_built AFTER the build succeeds. Stamping at copy time
# made a failed build look current: the copy existed and named the right store
# path, so the next run took the reuse branch, reported SC_SRC_FRESH=0 and
# passed no --force -- leaving the app at the old rev with nothing saying so.
# A failed build now leaves an unstamped copy, which the next run treats as
# fresh and rebuilds.

# sc_src_workdir <name> <store-path>
#
# Returns BOTH results in globals, and prints NOTHING on stdout:
#   SC_SRC_DIR    the writable copy's path
#   SC_SRC_FRESH  1 when the copy was created for a store path not seen before
#                 (i.e. the input moved), 0 when the existing copy was reused
#
# Globals rather than stdout on purpose: `dir=$(sc_src_workdir ...)` runs the
# function in a command-substitution SUBSHELL, so a second result set as a
# variable would be discarded at the closing paren and every caller would read
# a stale or unset SC_SRC_FRESH -- i.e. would never force a rebuild after a
# bump, the exact failure this helper exists to prevent. One result channel,
# no way to use half of it. Call it as a plain command:
#   sc_src_workdir usage-meter "$SC_SRC_USAGE_METER" || return 1
#   bash "$SC_SRC_DIR/build.sh" ${SC_SRC_FRESH:+--force}
#
# Returns 0 on success, non-zero (with a message on stderr) otherwise.
# The SC_SRC_* assignments below are this function's result channel. No caller
# is visible from inside a sourced library, so every one of them reads as dead
# and the whole function is exempted once, rather than line by line. The trade,
# deliberately taken: SC2034 no longer watches this function's own locals
# either, so an orphaned one here would go unflagged.
# shellcheck disable=SC2034
sc_src_workdir() {
  local name=$1 src=$2
  local root hash dest stamp tmp old lock
  SC_SRC_DIR=""
  SC_SRC_FRESH=0

  if [ -z "$name" ] || [ -z "$src" ]; then
    echo "sc_src_workdir: usage: sc_src_workdir <name> <store-path>" >&2
    return 2
  fi
  if [ ! -d "$src" ]; then
    echo "sc_src_workdir: not a directory: $src" >&2
    return 1
  fi

  root="${SC_SRC_CACHE:-$HOME/.cache/system-config/src}"
  # The store path's own hash is the cache key: it changes on every rev, which
  # is the only "did this input move" signal that does not depend on mtimes.
  hash=$(basename "$src")
  hash=${hash%%-*}
  dest="$root/$name-$hash"
  stamp="$dest/.sc-src-origin"

  # Read back by sc_src_mark_built.
  SC_SRC_LAST_ORIGIN="$src"

  # Reuse: the stamp must name the SAME store path, so a hash collision across
  # differently-named inputs, or a half-finished copy (the stamp is written
  # last), both fall through to a fresh copy.
  if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$src" ]; then
    SC_SRC_DIR="$dest"
    return 0
  fi

  mkdir -p "$root" || { echo "sc_src_workdir: cannot create $root" >&2; return 1; }

  # One copier at a time per destination. `tools-update` is reachable from an
  # activation step, from nix-switch's tools step and from the alias by hand,
  # so two can overlap; without this, the second `mv` lands its tree INSIDE the
  # first one's directory (mv of a dir onto an existing dir nests it), leaving
  # a copy at <dest>/<basename> that no build.sh path resolves to. mkdir is the
  # atomic test-and-set -- macOS has no flock(1) -- the same idiom the photo
  # pipeline uses for its own single-flight lock.
  lock="$dest.lock"
  if ! mkdir "$lock" 2>/dev/null; then
    echo "sc_src_workdir: another run is materialising $dest -- skipping" >&2
    return 1
  fi
  # shellcheck disable=SC2064  # $lock is expanded now, on purpose
  trap "rm -rf '$lock'" RETURN

  tmp="$dest.tmp.$$"
  rm -rf "$tmp" "$dest"
  # cp -R, deliberately NOT -p: without it the copy gets real mtimes instead of
  # the store's epoch, which is what makes the copied tree behave like a
  # checkout for anything that does compare timestamps.
  if ! cp -R "$src" "$tmp"; then
    rm -rf "$tmp"
    echo "sc_src_workdir: copy of $src failed" >&2
    return 1
  fi
  # Store files are r-xr-xr-x; a build that writes anything at all needs the
  # user write bit on every directory and file it touches.
  chmod -R u+w "$tmp" 2>/dev/null || true
  if ! mv "$tmp" "$dest"; then
    rm -rf "$tmp"
    echo "sc_src_workdir: could not place $dest" >&2
    return 1
  fi
  # NOTE: the origin stamp is NOT written here -- see the header. The copy is
  # only a copy until something builds from it successfully.

  # Retire this name's copies of every OTHER store path: one input bump per
  # rev, so without this the cache grows a full tree per rev forever.
  for old in "$root/$name-"*; do
    [ -d "$old" ] || continue
    [ "$old" = "$dest" ] && continue
    case "$old" in *.lock) continue ;; esac   # never another run's lock
    rm -rf "$old"
  done

  SC_SRC_DIR="$dest"
  SC_SRC_FRESH=1
}

# sc_src_mark_built [<workdir>] [<store-path>]
#   Record that a build from this working copy SUCCEEDED, so the next run may
#   reuse it. Defaults to the last sc_src_workdir result. Call it only on
#   success; a failed build leaves no stamp and is retried with --force.
sc_src_mark_built() {
  local dest="${1:-${SC_SRC_DIR:-}}" src="${2:-}"
  [ -n "$dest" ] && [ -d "$dest" ] || return 1
  if [ -z "$src" ]; then
    # Recover the origin from the cache key, so a caller need not carry it.
    src="${SC_SRC_LAST_ORIGIN:-}"
  fi
  [ -n "$src" ] || return 1
  printf '%s\n' "$src" >"$dest/.sc-src-origin"
}
