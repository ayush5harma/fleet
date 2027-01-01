#!/usr/bin/env bash
# Shared dataless/evicted-file guard. Source via:
#   . "$(dirname "$0")/lib/fs.sh"
# (same resolution precedent as scripts/lib/secrets.sh — see its header.)
#
# WHY IT IS METADATA-ONLY. iCloud/Drive can evict any synced file to a
# dataless stub, and READING one is not safe: there is no timeout, so a stub
# the provider cannot currently serve blocks forever. That hung `nix-switch`
# mid-activation on 2026-08-25, parked in `head -c 1` on a 1.95 GB Xcode xip
# with 0 bytes on disk. Six call sites across
# scripts/ carried their own copy of this test, with their 0-byte cases
# already diverged; this is the one body now (the photo pipeline's sync keeps
# its own, closer to the loop it is in).
#
# Semantics, decided once here:
#   - the `dataless` flag (BSD stat's %Sf) means NO local bytes, full stop.
#   - a ZERO-byte file HAS its bytes trivially — nothing to fault in — so it
#     is never "dataless" even though its allocated-blocks count is also 0.
#     A caller that needs "non-empty", not just "has bytes", checks size
#     itself (install-apps.sh's `[ ! -s ]` treats an empty installer as
#     BROKEN; fetch-installers.sh's verify_download rejects a bad/empty
#     download before a target is ever written).
#   - otherwise, allocated blocks (%b) decide: >0 is present, 0 is a stub the
#     flag check alone can miss.
#
# NOTE the absolute /usr/bin/stat: activation runs with GNU coreutils ahead
# of /usr/bin on PATH, and GNU stat's `-f` means `--file-system`, so
# %z/%b/%Sf there print a filesystem report instead of size/blocks/flags and
# every numeric test below would silently no-op. BSD stat is the one with
# %z/%b/%Sf.

# has_local_bytes_fields <flags> <size> <blocks>: the pure decision, no I/O —
# split out so a caller that already has these three fields from a BATCHED
# stat (icloud-drive-mirror.sh stats a whole tree in one `xargs stat` rather
# than one process per file) can reuse the exact same rule without a second
# stat per file.
has_local_bytes_fields() {
  local flags=$1 size=$2 blocks=$3
  case "$flags" in *dataless*) return 1 ;; esac
  [ "$size" -eq 0 ] 2>/dev/null && return 0
  [ "$blocks" -gt 0 ] 2>/dev/null
}

# has_local_bytes <path>: metadata only, never a read. All three fields come
# from ONE stat (2026-09-20: 9 ms -> 3 ms a call, and the whole installer
# pipeline asks this per file); %Sf prints "-" rather than nothing when a file
# carries no flags, so the three fields always split cleanly, and a stat that
# fails leaves the same "" / 0 / 0 the three separate calls fell back to.
has_local_bytes() {
  local f=$1 fields
  [ -f "$f" ] || return 1
  fields=$(/usr/bin/stat -f '%Sf %z %b' "$f" 2>/dev/null) || fields=""
  # shellcheck disable=SC2086  # exactly three fields, none able to hold a space
  set -- $fields
  has_local_bytes_fields "${1:-}" "${2:-0}" "${3:-0}"
}

# cloud_fetch_bytes <file> [timeout_seconds]: for a caller that NEEDS the
# file's bytes (an installer to copy, the age key, a signing profile), ask the
# cloud to download an evicted stub and wait, bounded. 0 = the file has local
# bytes now; 1 = it does not exist or the request was refused; 2 = the cloud is
# not delivering: the request hung past its bound, or it was accepted and the
# timeout passed (a caller doing many files can stop asking after one 2). A
# one-line reason goes to the progress fd (stderr by default) either way. A
# caller whose job is to LEAVE cloud files in the cloud (offload, mirror,
# filing, size guards) never calls this: they keep has_local_bytes alone.
# `filing-system --tidy` skips a folder with any online-only file instead
# (the PR #217 review: a tidy, even a dry one, must never download).
#
# Why this is not a read: reading a stub is the 2026-08-25 hang (header).
# Foundation's -[NSFileManager startDownloadingUbiquitousItemAtURL:error:]
# only REQUESTS the download and returns at once, and every wait below is a
# poll of has_local_bytes, which is stat-only. Measured 2026-10-16 on macOS
# 27.2 (the personal Mac) with iCloud Drive's 6.4 MB `Adobe 1.2.9.dmg`: the call
# answered "requested" and the dataless flag was gone with 12624 blocks
# allocated 10 s later. It runs through JXA because `osascript` ships on every
# Mac and needs no compiler. `fileproviderctl` on that macOS has no download
# subcommand. `brctl download <path>` is a hidden subcommand that also works on
# iCloud paths (measured 2026-10-16: 13 MB local in under 2 s); this helper
# keeps the Foundation call because it names the reason a cloud refused (brctl
# only exits 0) and is the call measured on every file here.
# A Google Drive (File Provider, ~/Library/CloudStorage) file takes the same
# call. Measured 2027-01-01 on macOS 27.4 (the personal Mac), Drive set to
# stream files: a 51 KB PDF was local 3 s after the request and a 42 MB disk
# image after 11 s, which hdiutil then read; eight disk images of 6 to 353 MB
# (990 MB together), each evicted first, came back in 298 s with the checksum
# and modification time they had before. Not measured: the same request from
# a switch's root step, and a file Drive itself holds as empty (it kept two
# 62 MB files at 0 bytes on 2026-12-30 while the Mac's copy looked whole).
#
# The request itself is bounded too (CLOUD_FETCH_REQUEST_TIMEOUT, 15 s): an
# osascript wedged on a broken iCloud daemon is killed with its process group
# rather than holding a switch. The wait is counted in polls, not read from a
# clock, so a test can inject a 10 ms poll and a fractional timeout.
#
# Knobs (environment, all optional):
#   CLOUD_FETCH_TIMEOUT          wait ceiling in seconds when the caller gives
#                                none (default 600: an installer of a few
#                                hundred MB at a slow iCloud rate)
#   CLOUD_FETCH_POLL             seconds between has_local_bytes polls (0.5)
#   CLOUD_FETCH_PROGRESS         seconds between progress lines (10); a line
#                                shows allocated vs logical size so a long
#                                download reads as working, not hung. The
#                                allocation stays 0.0 until the file lands
#                                (measured on 210 and 310 MB dmgs: blocks
#                                appeared only at the end, 11 s and 17 s), so
#                                the line is a heartbeat, not a percentage
#   CLOUD_FETCH_PROGRESS_FD      fd every message is written to (default 2)
#   CLOUD_FETCH_REQUEST_TIMEOUT  ceiling on the request call (15)
#   CLOUD_FETCH_REQUEST_CMD      an executable run as `<cmd> <file>` in place
#                                of the JXA call, same contract: print
#                                "requested" on success. For tests.
_CLOUD_FETCH_JXA='ObjC.import("Foundation");
function run(argv) {
  const err = Ref();
  const ok = $.NSFileManager.defaultManager.startDownloadingUbiquitousItemAtURLError($.NSURL.fileURLWithPath(argv[0]), err);
  if (ok) return "requested";
  return "refused: " + (err[0] ? ObjC.unwrap(err[0].localizedDescription) : "no reason given");
}'

# _cloud_fetch_say <printf args>: one line to the progress fd. A caller that
# buffers each job's output until the job ends (fetch-installers' parallel
# mode) opens an fd on the real terminal and names it in
# CLOUD_FETCH_PROGRESS_FD, so the heartbeat reaches the switch output live
# instead of after the batch; unset, or an fd that is not open, it is stderr.
_cloud_fetch_say() {
  local fd=${CLOUD_FETCH_PROGRESS_FD:-2}
  # Not `{ ...; } 2>/dev/null` for fd 2 itself: the group's redirect would
  # point the inner `>&2` at /dev/null and drop every line.
  if [ "$fd" != 2 ] && { printf "$@" >&"$fd"; } 2>/dev/null; then return 0; fi
  printf "$@" >&2
}

# cloud_fetch_tree <dir> [timeout_seconds]: every file under <dir> has local
# bytes, asking the cloud for the ones that do not. 0 = all are here; 1 = one
# did not come, named on the progress fd. For a settings folder kept in iCloud
# Drive (owner.nix cloud.config), which nix reads whole: an evicted file there
# would block the evaluation, or fail it with "Resource deadlock avoided". The
# timeout is per file, and a file that does not come ends the wait with its
# batch. Eight at a time: one by one, a folder of 30 small files took 34 s
# (measured 2026-12-26, all of them evicted within hours of being written).
# A folder that cannot be listed is a failure too, never "all here".
cloud_fetch_tree() {
  local dir=${1:-} timeout=${2:-60} f p rc=0 pids=() list
  list=$(mktemp "${TMPDIR:-/tmp}/cloud-fetch.XXXXXX") || { _cloud_fetch_say 'cloud-fetch: no temp file\n'; return 1; }
  if ! /usr/bin/find "$dir" -type f ! -name .DS_Store -print0 >"$list" 2>/dev/null; then
    rm -f "$list"; _cloud_fetch_say 'cloud-fetch: cannot list every folder of %s\n' "$dir"; return 1
  fi
  while IFS= read -r -d '' f; do
    has_local_bytes "$f" && continue
    cloud_fetch_bytes "$f" "$timeout" </dev/null &
    pids+=("$!")
    [ "${#pids[@]}" -ge 8 ] || continue
    for p in "${pids[@]}"; do wait "$p" || rc=1; done
    pids=()
    [ "$rc" -eq 0 ] || break
  done <"$list"
  rm -f "$list"
  for p in ${pids[@]+"${pids[@]}"}; do wait "$p" || rc=1; done
  return "$rc"
}

cloud_fetch_bytes() {
  local f=${1:-} timeout=${2:-${CLOUD_FETCH_TIMEOUT:-600}}
  local poll=${CLOUD_FETCH_POLL:-0.5} every=${CLOUD_FETCH_PROGRESS:-10}
  local req_secs=${CLOUD_FETCH_REQUEST_TIMEOUT:-15}
  local name=${f##*/} out rc reply max every_n n=0 fields
  [ -f "$f" ] || { _cloud_fetch_say 'cloud-fetch: no such file: %s\n' "$f"; return 1; }
  has_local_bytes "$f" && return 0
  # bounded_capture needs an executable and a PID to kill, so proc.sh comes
  # with it; sourced only when the caller has not already.
  if ! declare -F bounded_capture >/dev/null; then
    # shellcheck source=proc.sh
    . "${BASH_SOURCE[0]%/*}/proc.sh"
  fi
  out=$(mktemp "${TMPDIR:-/tmp}/cloud-fetch.XXXXXX") || { _cloud_fetch_say 'cloud-fetch: no temp file\n'; return 1; }
  local req=(/usr/bin/osascript -l JavaScript -e "$_CLOUD_FETCH_JXA")
  [ -z "${CLOUD_FETCH_REQUEST_CMD:-}" ] || req=("$CLOUD_FETCH_REQUEST_CMD")
  bounded_capture "$req_secs" 0.1 "$out" "${req[@]}" "$f"; rc=$?
  reply=$(head -n 1 "$out" 2>/dev/null); rm -f "$out"
  if [ "$rc" -eq 124 ]; then
    _cloud_fetch_say 'cloud-fetch: the download request for %s hung past %ss and was killed\n' "$name" "$req_secs"
    return 2
  fi
  if [ "$rc" -ne 0 ] || [ "$reply" != requested ]; then
    _cloud_fetch_say 'cloud-fetch: the cloud did not accept the download of %s (%s)\n' "$name" "${reply:-exit $rc}"
    return 1
  fi
  max=$(awk -v t="$timeout" -v p="$poll" 'BEGIN { n = int(t / p); print (n < 1 ? 1 : n) }')
  every_n=$(awk -v t="$every" -v p="$poll" 'BEGIN { n = int(t / p); print (n < 1 ? 1 : n) }')
  _cloud_fetch_say 'cloud-fetch: downloading %s from its cloud (waiting up to %ss)\n' "$name" "$timeout"
  while [ "$n" -lt "$max" ]; do
    sleep "$poll"; n=$((n + 1))
    has_local_bytes "$f" && return 0
    if [ $((n % every_n)) -eq 0 ]; then
      fields=$(/usr/bin/stat -f '%z %b' "$f" 2>/dev/null) || fields="0 0"
      # shellcheck disable=SC2086  # exactly two numeric fields
      set -- $fields
      _cloud_fetch_say 'cloud-fetch: %s: still downloading (%s of %s MB on disk)\n' "$name" \
        "$(awk -v b="${2:-0}" 'BEGIN { printf "%.1f", b * 512 / 1048576 }')" \
        "$(awk -v z="${1:-0}" 'BEGIN { printf "%.1f", z / 1048576 }')"
    fi
  done
  _cloud_fetch_say 'cloud-fetch: %s still has no local bytes after %ss\n' "$name" "$timeout"
  return 2
}
