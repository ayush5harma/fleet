#!/bin/bash
# uv-tools-reclaim-root <user> <home>: run as root by the switch's activation,
# remove the bytecode caches another user (root) owns under the user's
# ~/.local/share/uv/tools, so `uv tool install --force` and `uv tool upgrade`
# can replace the environment they sit in.
#
# Why (2026-12-01, the personal Mac): a `sudo pymobiledevice3 ...` run on 2026-11-22
# made Python write __pycache__ into the user's tool environment as root, 51
# entries, every one a __pycache__ directory or a .pyc in it. uv then failed
# every reinstall with "failed to remove directory .../pymobiledevice3/lib:
# Permission denied", left the environment half removed (no bin/, `uv tool
# list` calls it malformed) and tools-update failed on every switch for nine
# days. tools-update already had a repair (scripts/lib/uv-tools.sh,
# 2026-11-04) but it runs as the user and asks `sudo -n`: a switch
# authenticated through the macOS dialog, or started by an agent session, has
# no sudo ticket, so it could only print the command. Activation is root on
# every switch whatever authenticated it, so the repair belongs here; the
# user-side one stays for a `tools-update` run by hand.
#
# DELETE, NEVER CHOWN. The first version handed the entries back with
# `chown -h`, and the review refused it: this tree is the user's to write, so
# between find's test and chown's own path lookup a process running as the
# user can rename the root-owned entry and swap a directory above it for a
# link (root then chowns /Library/LaunchDaemons), or replace a file with a
# hard link to a root file. `find -delete` removes by name inside the
# directory find has open (it refuses a path with a slash in it), a swapped
# hard link only loses a name, and the only names it may remove are bytecode
# caches, which Python rewrites. So the worst a race can do is cost a cache.
# Anything else another user owns is left where it is and named: that is not
# what a sudo run of a tool leaves, and a person should look at it.
#
# Silent when there is nothing to do. Exit 1 only when something was left, so
# act_run records the step and `pending` shows its hint; the step is optional
# and never stops a switch. Every part of the path must be a real directory
# (a link at ~/.local would point the walk somewhere else), and the walk stays
# on one volume. The directory is uv's default, which nothing in this flake
# overrides (no UV_TOOL_DIR, no XDG_DATA_HOME).
#
# UV_RECLAIM_TEST_GROUP is the offline suite's seam: a test cannot make a
# file another user owns, so with it set "another user's" means "of this
# group", which a test can set with chgrp. It can only choose which cache
# files are removed. Activation runs under `env -i`, so it is never set there.
set -u
user="${1:-}"; home="${2:-}"
case "$user" in ''|root|*[!A-Za-z0-9._-]*) exit 0 ;; esac
case "$home" in /*) ;; *) exit 0 ;; esac
dir="$home/.local/share/uv/tools"
for p in "$home/.local" "$home/.local/share" "$home/.local/share/uv" "$dir"; do
  [ -d "$p" ] && [ ! -L "$p" ] || exit 0
done
# That test can be raced (a part swapped for a link after it), so the walk
# starts from the directory this process is IN, entered once and checked to
# be the one meant: the home's own physical path plus the four names. Every
# find below is `find .`, which looks nothing up through the path again.
real_home="$(cd -P "$home" 2>/dev/null && pwd -P)" || exit 0
cd -P "$dir" 2>/dev/null || exit 0
[ -n "$real_home" ] && [ "$(pwd -P)" = "$real_home/.local/share/uv/tools" ] || exit 0

theirs=( ! -user "$user" )
[ -n "${UV_RECLAIM_TEST_GROUP:-}" ] && theirs=( -group "$UV_RECLAIM_TEST_GROUP" )
foreign() { /usr/bin/find . -xdev "${theirs[@]}" 2>/dev/null; }
count() { /usr/bin/wc -l | /usr/bin/tr -d ' '; }

total="$(foreign | count)"
[ "${total:-0}" -gt 0 ] || exit 0

# -delete implies -depth, so a cache directory goes after what is in it. The
# third name is the temporary file Python writes before it renames it into
# place, which a killed run leaves behind. Counted again afterwards instead of
# trusting find's status, which is non-zero when a file vanished mid-walk.
/usr/bin/find . -xdev "${theirs[@]}" \
  \( -name '__pycache__' -o -name '*.pyc' -o -name '*.pyc.*' \) -delete 2>/dev/null
left="$(foreign | count)"
removed=$((total - left))
if [ "$removed" -gt 0 ]; then
  echo "  removed $removed bytecode cache entries another user owned under $dir (a uv tool run with sudo wrote them; Python rewrites them)"
fi
if [ "$left" -gt 0 ]; then
  first="$(foreign | /usr/bin/head -1)"; first="$dir/${first#./}"
  echo "  WARNING: $left entries under $dir belong to another user and are still there, not bytecode caches or not removable (first: $first); uv cannot replace that tool until they are yours: look at them, then sudo chown -R $user '$dir'"
  exit 1
fi
exit 0
