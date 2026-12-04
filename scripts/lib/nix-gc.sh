#!/usr/bin/env bash
# The store's free-space floor and collection target, shared by nix-switch's
# pre-update collection and the root low-disk check (nix-lowdisk-gc.sh).
# Source via:
#   . "$(dirname "$0")/lib/nix-gc.sh"
# (same resolution precedent as scripts/lib/secrets.sh -- see its header.)
#
# These were the daemon's min-free / max-free until 2026-10-07. The daemon's
# auto-GC is now off (hosts/common/default.nix says why: it deadlocks any
# client that adds to the store while the disk is under min-free), so the
# numbers live here and every collection is a client of its own that reads its
# own log stream. 10 GiB because this disk carries ~40 GB of ~/Github checkouts
# plus a 30 GB+ store and collection has to start early; 25 GiB so one pass
# buys real headroom instead of re-triggering on the next fetch. Bytes; GiB =
# 1024^3. The environment overrides exist for tests and for a one-off run.

NIX_GC_FLOOR_DEFAULT=10737418240    # 10 GiB
NIX_GC_TARGET_DEFAULT=26843545600   # 25 GiB
case "${NIX_GC_FLOOR_BYTES:-}" in ''|*[!0-9]*) NIX_GC_FLOOR_BYTES=$NIX_GC_FLOOR_DEFAULT ;; esac
case "${NIX_GC_TARGET_BYTES:-}" in ''|*[!0-9]*) NIX_GC_TARGET_BYTES=$NIX_GC_TARGET_DEFAULT ;; esac

# nix_store_free_bytes: bytes available on the volume that holds /nix/store,
# empty when df cannot say. Determinate puts the store on its own APFS volume,
# whose free space is the container's, so this is the number that runs out.
# Only an all-digit Available column counts: awk reads anything else as 0,
# and "0 bytes free" would mean "collect up to the target".
nix_store_free_bytes() {
  "${NIX_GC_DF:-/bin/df}" -k /nix/store 2>/dev/null |
    awk 'NR == 2 && $4 ~ /^[0-9]+$/ { printf "%d\n", $4 * 1024 }'
}

# human_bytes <bytes>: "5.7 GiB", for log lines and the switch's output.
human_bytes() {
  awk -v b="$1" 'BEGIN { split("B KiB MiB GiB TiB", u); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ } printf (i > 1 ? "%.1f %s" : "%d %s"), b, u[i] }'
}

# The two ROOT store jobs (nix-housekeeping, nix-lowdisk-gc) run with the
# user's HOME, and a user who can fill the disk, or just wait for 11:00, knows
# when they write. So they write their logs and state only into directories
# that pass owned_dir, and the one thing they make under the user's home, the
# shared maintenance-lock symlink, goes only into a directory that passes
# real_dir (2026-10-07 review: a root append through a user-replaceable path
# could append to a file in /etc/sudoers.d).
#
# owned_dir <dir> <mode>: <dir> exists (created with <mode> if absent; its
# parent must exist), is a real directory owned by this uid, and no one else
# can write into it -- so a name inside it cannot be swapped under us.
owned_dir() {
  [ -L "$1" ] && return 1
  [ -d "$1" ] || mkdir -m "$2" "$1" 2>/dev/null || return 1
  safe_dir "$1"
}

# safe_dir <dir>: the same check without creating anything -- <dir> is a real
# directory owned by this uid that no one else can write.
safe_dir() {
  local d="$1" mode
  [ -d "$d" ] && [ ! -L "$d" ] || return 1
  [ "$(/usr/bin/stat -f %u "$d" 2>/dev/null)" = "$(id -u)" ] || return 1
  mode="$(/usr/bin/stat -f %Lp "$d" 2>/dev/null)"
  case "$mode" in ''|*[!0-7]*) return 1 ;; esac
  [ $(( 0$mode & 022 )) -eq 0 ]
}

# real_dir <dir>: <dir> exists and no component of it is a symlink AT THE
# MOMENT OF THE CHECK. It is check-then-use, and the user owns <dir> (the
# lock's directory, ~/.cache/system-config), so it can be swapped for a
# symlink right after. That is acceptable only because of what root does
# under it: symlink(2) and unlink of the two fixed names nix-maintenance.lock
# and nix-maintenance.lock.reclaim, neither of which follows a symlink at the
# final component, plus single_flight_lock's rm -rf of a stale lock that is a
# DIRECTORY of that same name. A swapped parent can therefore make root create
# or remove an entry with one of those names somewhere else, never write file
# contents, change ownership or modes, or reach any other name. Any new root
# action under such a directory needs owned_dir instead.
real_dir() {
  [ "$(cd "$1" 2>/dev/null && pwd -P)" = "$1" ]
}

# nix_gc_want <free-bytes>: print how many bytes a collection should free to
# bring /nix back up to the target, and succeed; fail silently when free space
# is at or above the floor, or is not a number (df failed -- never collect on
# a guess). A target at or below the floor still frees up to the floor.
nix_gc_want() {
  local free="$1" want
  case "$free" in ''|*[!0-9]*) return 1 ;; esac
  [ "$free" -lt "$NIX_GC_FLOOR_BYTES" ] || return 1
  want=$((NIX_GC_TARGET_BYTES - free))
  [ "$want" -gt 0 ] || want=$((NIX_GC_FLOOR_BYTES - free))
  printf '%d\n' "$want"
}
