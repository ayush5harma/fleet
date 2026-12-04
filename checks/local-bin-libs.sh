#!/usr/bin/env bash
# checks.local-bin-libs: every script this flake deploys to ~/.local/bin finds
# every lib file it references, in each host's BUILT home-manager-files.
#
#   local-bin-libs.sh <scripts-dir> <host>=<home-manager-files> ...
#
# Why the built tree and not the module text: home-manager decides per entry
# whether to link or copy (an `executable = true` entry whose source is not
# executable in Git is COPIED), and a copy's `readlink -f` stops at
# home-manager-files/.local/bin, so its `$_LIBDIR` is that tree's .local/bin/lib
# rather than scripts/lib. #196 put seven files there; the `[ -d "$_LIBDIR" ]`
# fallback to the checkout stopped firing and every copied script sourcing
# any other lib failed (resilience-backup: lib/resilience.sh, measured
# 2026-10-25 on generation 94 of the work Mac).
#
# A reference must resolve beside the script's real path, which is what the
# `readlink -f` idiom reads: scripts/lib for a link, .local/bin/lib for a
# copy. A script that never resolves its path (no readlink, realpath or
# abs_path) reads beside the deployed path, so it must resolve in
# .local/bin/lib as well. Lib files are sourced by their deployed path, so a sibling one
# names (fs.sh -> proc.sh, artifacts.sh -> artifact-copy.py) must be deployed
# beside it too. Entries resolving into another flake input (usage-meter,
# claude-for-safari, ipa-install-on-mac) keep their own layout and are skipped.
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 <scripts-dir> <host>=<home-manager-files> ..." >&2
  exit 2
fi
scripts_dir="$(readlink -f "$1")"; shift
[ -d "$scripts_dir/lib" ] || { echo "local-bin-libs: no lib/ in $scripts_dir" >&2; exit 2; }

# `$_LIBDIR/x`, `$LIBDIR/x`, `$LIB_DIR/x` and `<var or $(...)>/lib/x`, outside
# comment lines; `$_LIBDIR/../..` climbs out of lib and is not a lib file.
script_refs() {
  grep -v '^[[:space:]]*#' "$1" \
    | grep -oE '\$\{?[A-Z_]*LIB_?DIR\}?/[A-Za-z0-9._-]+|(\$\{?[A-Za-z_][A-Za-z0-9_]*\}?|\))/lib/[A-Za-z0-9._-]+' \
    | sed -E 's#.*/##' | grep -vxE '\.+' | sort -u || true
}

# The names of scripts/lib's own files that a lib file mentions as a path
# component (`/proc.sh`), whatever idiom builds the directory in front of it.
sibling_refs() {
  local f="$1" name
  for name in "${lib_names[@]}"; do
    [ "$name" = "${f##*/}" ] && continue
    grep -v '^[[:space:]]*#' "$f" | grep -qF "/$name" && printf '%s\n' "$name"
  done
  return 0
}

is_shell() { head -n 1 "$1" | grep -qE '^#!.*[/ ](ba|z)?sh([[:space:]]|$)'; }

lib_names=()
for f in "$scripts_dir/lib"/*; do [ -f "$f" ] && lib_names+=("${f##*/}"); done

problems=0
report() { printf '  %s\n' "$*"; problems=$((problems + 1)); }

for arg in "$@"; do
  host="${arg%%=*}"
  bin="$(readlink -f "${arg#*=}")/.local/bin"
  [ -d "$bin" ] || { echo "$host: no .local/bin in ${arg#*=}" >&2; exit 2; }
  echo "$host: $bin"
  checked=0
  for entry in "$bin"/*; do
    [ -d "$entry" ] && continue
    real="$(readlink -f "$entry")"
    case "$real" in
      "$bin"/*) kind=copied ;;
      "$scripts_dir"/*) kind=linked ;;
      *) continue ;;
    esac
    is_shell "$real" || continue
    checked=$((checked + 1))
    dirs=("$(dirname "$real")/lib")
    if [ "${dirs[0]}" != "$bin/lib" ] && ! grep -qE 'readlink|realpath|abs_path' "$real"; then
      dirs+=("$bin/lib")
    fi
    while IFS= read -r ref; do
      [ -n "$ref" ] || continue
      for d in "${dirs[@]}"; do
        [ -e "$d/$ref" ] || report "$host: .local/bin/${entry##*/} ($kind) needs lib/$ref, missing from $d"
      done
    done < <(script_refs "$real")
  done
  if [ "$checked" -eq 0 ]; then
    echo "$host: no deployed shell script resolved into $scripts_dir or was copied; the check would pass vacuously" >&2
    exit 2
  fi
  if [ -d "$bin/lib" ]; then
    for lf in "$bin/lib"/*; do
      [ -f "$lf" ] || continue
      while IFS= read -r ref; do
        [ -n "$ref" ] || continue
        [ -e "$bin/lib/$ref" ] || report "$host: .local/bin/lib/${lf##*/} needs its sibling $ref, missing from $bin/lib"
      done < <(sibling_refs "$lf")
    done
  fi
  echo "$host: $checked deployed shell scripts checked"
done

if [ "$problems" -gt 0 ]; then
  echo "local-bin-libs: $problems missing lib reference(s). Deploy scripts/lib whole as" >&2
  echo "  .local/bin/lib (hosts/common/home/scripts.nix), never a subset." >&2
  exit 1
fi
echo "local-bin-libs: every deployed script finds every lib file it references"
