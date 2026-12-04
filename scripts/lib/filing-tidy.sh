#!/usr/bin/env bash
# The apply actions behind `filing-system --tidy` (issue #201): bring a cloud
# root to "nothing deeper than Area/Topic/file", give dated names the one
# yyyymmdd_Name shape, and drop exact duplicates. Sourced by filing-system.sh
# AFTER lib/filing.sh (the exemption table and the walk) and lib/fs.sh
# (has_local_bytes); it uses that script's ROOT, APPLY,
# note, act and record, and FILING_PRUNE (set from the table), so a tree the
# table exempts is never listed, zipped, renamed or hashed here.
#
# Three actions, run in this order (each one's output is the next one's input):
#   depth   a level-3 folder (Area/Topic/Folder). No subfolders and at most
#           FILING_FLATTEN_MAX_FILES files: flattened into its Topic. Anything
#           else: zipped with ditto to Area/Topic/<yyyymmdd>_<Folder>.zip, the
#           zip's entry count and total size checked against the folder, and
#           ONLY THEN the folder removed. A folder holding any online-only
#           file is skipped and reported, never downloaded (the PR #217
#           review, M3); one over FILING_ZIP_CAP_BYTES is skipped and reported.
#   dedupe  files with the same size AND sha256 inside one root: the copy
#           outside [99] Archive with the shortest path is kept, the rest are
#           removed. Hashed ONLY by --apply: a dry run reports same-size
#           candidates from stat alone. A file with no local bytes is never
#           hashed (a hash is a read; a read of a stub triggers a download,
#           scripts/lib/fs.sh), and the hash runs with materialisation off.
#   names   FILING_RENAME_RULES, a table, applied to files and folders.
#
# Never overwrites (a taken target is a skip, reported), dry run unless APPLY=1,
# every change goes through `record` into the manifest TSV. Everything is
# idempotent: after an apply, a second one finds nothing to do.
#
# Bash 3.2 (macOS /bin/bash) clean: no associative arrays, no mapfile.

# Constants. Environment overrides exist for the tests, not for users.
FILING_ZIP_CAP_BYTES="${FILING_ZIP_CAP_BYTES:-$((2 * 1024 * 1024 * 1024))}"
FILING_FLATTEN_MAX_FILES="${FILING_FLATTEN_MAX_FILES:-20}"
# A hash reads the whole file; past this a duplicate is reported, not proven.
FILING_DEDUPE_MAX_BYTES="${FILING_DEDUPE_MAX_BYTES:-$((512 * 1024 * 1024))}"
FILING_DITTO="${FILING_DITTO:-/usr/bin/ditto}"
# A level-3 folder with anything changed within this many minutes is in use.
FILING_TIDY_SETTLE_MIN="${FILING_TIDY_SETTLE_MIN:-1440}"
# ditto is bounded: a FileProvider read that wedges must not hold the sweep's
# lock for ever.
FILING_ZIP_TIMEOUT="${FILING_ZIP_TIMEOUT:-3600}"
# Free space kept beyond the fetched bytes and the zip itself.
FILING_FREE_MARGIN_BYTES="${FILING_FREE_MARGIN_BYTES:-$((1024 * 1024 * 1024))}"

# The rename table: `<rule name>|<ERE>|<template>` per line. \1..\9 are the
# regex's groups, @MTIME@ is the entry's modification date as yyyymmdd (metadata
# only). Rules run in this order on ONE name and the result is final, so a
# second run finds nothing to rename. No `|` inside an ERE (it is the column
# separator). The name is first normalised by _filing_norm_name: U+202F before
# AM/PM becomes a space and a 12-hour screenshot time becomes 24-hour.
#
# DATED names only, which is what the issue asked for. The first draft also
# stripped " (1)" and "Copy of ", and both lose information: "Lecture (1)",
# "(2)" and "(3)" would become one "Lecture.mp4" and two "name taken" skips
# repeated by every run, and "Copy of X" is often a deliberate fork of X. A true
# copy is the dedupe stage's job, proved by sha256; a name alone proves nothing.
# Measured on the real roots 2026-10-21: 49 Screenshot and 7 Screen Recording
# names on the work Drive, 11 `yyyy-mm-dd - x` and 2 `yyyy-mm-dd x` (the
# trackers), and 469 IMG_ names, every one inside the exempt photo staging.
#
# A template of @KEEP@ ends the lookup with NO rename. The real roots' dry run
# showed why it exists: "2025-04-01 to 2026-03-31 - Commodities Tax Report"
# is a period, not a date, and dated-space would have made it
# "20250401_to 2026-03-31 - ..." -- so a range is matched first and kept.
FILING_RENAME_RULES='date-range|^[0-9]{4}-[0-9]{2}-[0-9]{2} to [0-9]{4}-[0-9]{2}-[0-9]{2}|@KEEP@
screenshot|^Screenshot ([0-9]{4})-([0-9]{2})-([0-9]{2}) at ([0-9]{2})\.([0-9]{2})\.([0-9]{2})(\.[^.]+)?$|\1\2\3_Screenshot_\4\5\6\7
screen-recording|^Screen Recording ([0-9]{4})-([0-9]{2})-([0-9]{2}) at ([0-9]{2})\.([0-9]{2})\.([0-9]{2})(\.[^.]+)?$|\1\2\3_Screen Recording_\4\5\6\7
photo|^PHOTO-([0-9]{4})-([0-9]{2})-([0-9]{2})-([0-9]{2})-([0-9]{2})-([0-9]{2})(\.[^.]+)?$|\1\2\3_Photo_\4\5\6\7
img|^IMG_([0-9A-Za-z]+)(\.[^.]+)?$|@MTIME@_IMG_\1\2
dated-dash|^([0-9]{4})-([0-9]{2})-([0-9]{2}) - (.+)$|\1\2\3_\4
dated-space|^([0-9]{4})-([0-9]{2})-([0-9]{2}) ([^ -].*)$|\1\2\3_\4'

# This run's own scratch directory (mktemp, so two runs never share a name),
# made on first use and removed by tidy_cleanup from the caller's EXIT trap.
TIDY_TMP=""
_tidy_tmp() {
  [ -n "$TIDY_TMP" ] && [ -d "$TIDY_TMP" ] && return 0
  TIDY_TMP="$(mktemp -d -t filing-tidy)"
}
tidy_cleanup() { [ -z "$TIDY_TMP" ] || rm -rf "$TIDY_TMP"; TIDY_TMP=""; }

# Counters, printed by filing_tidy_summary.
T_FLATTEN=0; T_ZIP=0; T_RENAME=0; T_DEDUPE=0
T_SKIP_LARGE=0; T_SKIP_STUB=0; T_SKIP_TAKEN=0; T_SKIP_UNVERIFIED=0
T_SKIP_PROTECTED=0; T_SKIP_HASH_STUB=0; T_SKIP_HASH_LARGE=0
T_SKIP_BUSY=0; T_SKIP_SPACE=0; TIDY_DEDUPE_STOP=0

# A path with a package, a tool's tree or a hidden folder anywhere in it is not
# plain filing: flattening or deduplicating inside a .rtfd/.key/.app breaks the
# document, renaming inside node_modules breaks the tree (the 2026-10-21
# review). Used by depth (never flatten, never descend), dedupe and names.
# The tool trees (FILING_TIDY_CONTAINERS) are zipped as one unit at level 3;
# a package is a FILE there and left exactly where it is.
FILING_TIDY_CONTAINERS='*.app node_modules __pycache__ venv env Payload'
FILING_PROTECTED_NAMES="$FILING_PACKAGE_NAMES $FILING_TIDY_CONTAINERS"
_tidy_name_in() {   # _tidy_name_in <name> <patterns>: case-insensitive, as APFS is
  local n was=0 rc=1
  shopt -q nocasematch && was=1
  shopt -s nocasematch
  for n in $2; do
    # shellcheck disable=SC2254
    case "$1" in $n) rc=0; break ;; esac
  done
  [ "$was" -eq 1 ] || shopt -u nocasematch
  return "$rc"
}
_tidy_name_protected() {   # a single component
  case "$1" in .*) return 0 ;; esac
  _tidy_name_in "$1" "$FILING_PROTECTED_NAMES"
}

# The folders macOS itself treats as one file, found once per run by
# _tidy_find_opaque: a "rel/" line for every folder at depth 1 to 3 that is a
# package by name, has a Contents/Info.plist (a bundle of any kind), or that
# the system's type tree calls com.apple.package or com.apple.bundle. Nothing
# is flattened or zipped INTO one of them, nothing inside one is renamed or
# deduplicated, and one at level 3 is a file at Area/Topic/file (the PR #217
# review, M2: the name list alone let four real document types be flattened).
TIDY_OPAQUE=""; TIDY_OPAQUE_SCANNED=0
# A folder name with what looks like an extension: the only kind the system's
# type tree can call a package, so the only kind worth an mdls call.
_tidy_has_ext() {
  local n="$1" ext
  case "$n" in .*|*.) return 1 ;; *.*) ;; *) return 1 ;; esac
  ext="${n##*.}"
  [ "${#ext}" -le 15 ] || return 1
  case "$ext" in *[!A-Za-z0-9_-]*) return 1 ;; esac
  return 0
}
# _tidy_opaque_dir <path> <name>: 0 when macOS treats the folder as one file.
# Metadata only: a stat for Info.plist, and mdls, which answers from the
# Spotlight store and the type registry (10 ms a call, measured on scratch
# folders, indexed or not) and never opens or downloads anything; bounded, so
# a wedged mds costs 5 s and an answer of "not a package".
_tidy_opaque_dir() {
  local p="$1" name="$2" out tree
  _tidy_name_in "$name" "$FILING_PROTECTED_NAMES" && return 0
  [ -f "$p/Contents/Info.plist" ] && return 0
  _tidy_has_ext "$name" || return 1
  _tidy_tmp || return 1
  out="$TIDY_TMP/mdls.out"
  bounded_capture 5 0.05 "$out" /usr/bin/mdls -raw -name kMDItemContentTypeTree "$p" || return 1
  tree="$(cat "$out" 2>/dev/null)"
  case "$tree" in *'"com.apple.package"'*|*'"com.apple.bundle"'*) return 0 ;; esac
  return 1
}
_tidy_find_opaque() {
  local rel
  TIDY_OPAQUE=""; TIDY_OPAQUE_SCANNED=1
  while IFS= read -r -d '' rel; do
    rel="${rel#./}"
    _tidy_in_opaque "$rel" && continue          # inside one already found: never asked
    _tidy_opaque_dir "$ROOT/$rel" "${rel##*/}" || continue
    TIDY_OPAQUE="${TIDY_OPAQUE}${rel}/
"
  done < <(cd "$ROOT" 2>/dev/null && /usr/bin/find . -mindepth 1 -maxdepth 3 \
             ${FILING_PRUNE[@]+"${FILING_PRUNE[@]}"} \( -name '.*' -prune \) -o -type d -print0 2>/dev/null | sort -z)
}
_tidy_in_opaque() {   # <rel>: the folder itself, or anything under it, is opaque
  local o
  [ -n "$TIDY_OPAQUE" ] || return 1
  while IFS= read -r o; do
    [ -n "$o" ] || continue
    case "$1/" in "$o"*) return 0 ;; esac
  done <<< "$TIDY_OPAQUE"
  return 1
}
_tidy_protected() {   # <relative path>: any component protected, or inside a package
  local rest="$1" c
  _tidy_in_opaque "$1" && return 0
  while [ -n "$rest" ]; do
    c="${rest%%/*}"
    _tidy_name_protected "$c" && return 0
    case "$rest" in */*) rest="${rest#*/}" ;; *) break ;; esac
  done
  return 1
}
# Google-native files are 184-byte pointers: zipping and removing one sends
# the real Doc or Sheet to Drive's trash. Never zip a folder holding one, never
# hash or rename one (FS_GNATIVE counts them in a folder).
_tidy_is_gnative() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    *.gdoc|*.gsheet|*.gslides|*.gdraw|*.gform|*.gmap|*.gsite|*.gjam|*.gscript) return 0 ;;
  esac
  return 1
}

# The filing system's own records: every manifest, the generated README and
# the replaced copies of it kept in [99] Archive. Never renamed, and never
# "deduplicated" -- a replaced README is identical to the current one by
# design, and it is kept as the record of what was replaced.
_tidy_machine_name() {
  case "$1" in
    _filing-manifest-*|_organise-manifest*|_local-docs-organise-*|"_Filing System README"*|"Filing System README"*) return 0 ;;
  esac
  return 1
}

# _tidy_mtime_ymd <path>: yyyymmdd of its modification time.
_tidy_mtime_ymd() { /usr/bin/stat -f %Sm -t %Y%m%d "$1" 2>/dev/null; }

# ── depth ────────────────────────────────────────────────────────────────────

# _tidy_folder_stats <dir>: ONE find with ONE batched stat over everything
# under <dir>, folded by ONE awk pass into counts and a sorted fingerprint
# file. The first version appended each line to a shell string, which is
# quadratic (the PR #217 review, M4, measured 1 s per call at 2k files and
# 86 s at 20k, four calls per zipped folder); this is n log n, for the sort.
# Sets FS_ENTRIES (non-folders), FS_DIRS (subfolders), FS_BYTES (logical sizes,
# never du), FS_STUBS (regular files with no local bytes, has_local_bytes'
# rule), FS_NEWEST (newest mtime of a non-folder, 0 when none: the zip's
# date), FS_RECENT (newest mtime or ctime of anything at or under it, the
# folder included: the settle test), FS_GNATIVE (Google-native pointers),
# FS_SIG_FILE (a sorted `size mtime ctime relative-path` line per non-folder,
# the times to the nanosecond so a same-size rewrite in the same second still
# shows (round 3)
# and `D - - relative-path/` per folder -- the fingerprint a zip is checked
# against; this run's scratch file, rewritten by the next call) and FS_ERR (1
# when find or stat failed on anything, or a name holds a newline -- an
# unreadable subfolder makes every count a lie, and the review measured a zip
# "verified" at 1 of 2 entries that way). Metadata only: stat never opens a file.
_tidy_folder_stats() {
  local d="$1" nl raw counts self t
  FS_ENTRIES=0; FS_DIRS=0; FS_BYTES=0; FS_STUBS=0; FS_NEWEST=0; FS_RECENT=0; FS_GNATIVE=0; FS_ERR=0
  FS_SIG_FILE=""
  _tidy_tmp || { FS_ERR=1; return 0; }
  FS_SIG_FILE="$TIDY_TMP/stats.sig"; raw="$TIDY_TMP/stats.raw"
  : > "$FS_SIG_FILE"
  nl="$(printf '\nx')"; nl="${nl%x}"
  if [ -n "$(/usr/bin/find "$d" -name "*${nl}*" -print -quit 2>/dev/null)" ]; then FS_ERR=1; return 0; fi
  /usr/bin/find "$d" -mindepth 1 -exec /usr/bin/stat -f '%Sp %Sf %z %b %Fm %Fc %N' {} + > "$raw" 2>/dev/null || FS_ERR=1
  # Bytes, not characters (LC_ALL=C), so the prefix is cut at the right place
  # in any name; seven fields split on single spaces, the path is the rest.
  counts="$(LC_ALL=C /usr/bin/awk -v pfx="$d/" -v sig="$FS_SIG_FILE" -v mk="$TIDY_MARKER" '
    BEGIN { pl = length(pfx); e = 0; dn = 0; b = 0; s = 0; nw = 0; rc = 0; g = 0 }
    {
      line = $0; perm = $1; flags = $2; size = $3 + 0; blocks = $4 + 0; mts = $5; cts = $6; mt = mts + 0; ct = cts + 0
      for (i = 0; i < 6; i++) sub(/^[^ ]* /, "", line)
      rel = substr(line, pl + 1)
      if (rel == mk) next
      if (mt > rc) rc = mt
      if (ct > rc) rc = ct
      if (substr(perm, 1, 1) == "d") { dn++; print "D - - " rel "/" > sig; next }
      e++; b += size
      if (substr(perm, 1, 1) == "-" && (flags ~ /dataless/ || (size > 0 && blocks == 0))) s++
      if (mt > nw) nw = mt
      if (tolower(rel) ~ /\.(gdoc|gsheet|gslides|gdraw|gform|gmap|gsite|gjam|gscript)$/) g++
      print size " " mts " " cts " " rel > sig
    }
    END { close(sig); printf "%d %d %.0f %d %d %d %d\n", e, dn, b, s, nw, rc, g }' "$raw")" || FS_ERR=1
  read -r FS_ENTRIES FS_DIRS FS_BYTES FS_STUBS FS_NEWEST FS_RECENT FS_GNATIVE <<< "${counts:-0 0 0 0 0 0 0}"
  self="$(/usr/bin/stat -f '%m %c' "$d" 2>/dev/null)"
  for t in $self; do [ "$t" -le "$FS_RECENT" ] || FS_RECENT="$t"; done
  LC_ALL=C sort -o "$FS_SIG_FILE" "$FS_SIG_FILE" 2>/dev/null || FS_ERR=1
}

# _tidy_busy: anything at or under the folder _tidy_folder_stats last measured
# was modified or changed in the last FILING_TIDY_SETTLE_MIN minutes. A folder
# in use is left for a later run: a zip must never be taken of something its
# owner is still writing (the sweep's settle test, at a day rather than a
# minute, because a tidy is not urgent and a folder worked on today is not
# drift yet).
_tidy_busy() {
  [ "$FILING_TIDY_SETTLE_MIN" -gt 0 ] || return 1
  [ "$FS_RECENT" -gt $(( $(date +%s) - FILING_TIDY_SETTLE_MIN * 60 )) ]
}

# _tidy_free_bytes <dir>: bytes free on the volume holding <dir>.
_tidy_free_bytes() { /bin/df -k "$1" 2>/dev/null | awk 'NR == 2 { printf "%.0f", $4 * 1024 }'; }

# _tidy_zip_name <dir>: <yyyymmdd>_<Folder>.zip, dated by the newest file inside
# (FS_NEWEST from the last _tidy_folder_stats: a folder's own mtime on a cloud
# mount is sync noise, as in past_age). A folder that already starts with
# yyyymmdd_ keeps its name.
_tidy_zip_name() {
  local d="$1" name ymd
  name="${d##*/}"
  case "$name" in
    [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_*) printf '%s.zip' "$name"; return 0 ;;
  esac
  if [ "$FS_NEWEST" -gt 0 ]; then ymd="$(date -r "$FS_NEWEST" +%Y%m%d)"; else ymd="$(_tidy_mtime_ymd "$d")"; fi
  printf '%s_%s.zip' "$ymd" "$name"
}

# _tidy_zip_list <zip> <top folder> <out>: the archive's entries under <top>/,
# one sorted line each -- `<size> <relative path>` for a file or link,
# `D <relative path>/` for a folder -- read straight from the zip's central
# directory (ZIP64 included), so a name is compared byte for byte. `unzip -l`
# could not be used for that: it prints "?" for every non-ASCII byte in the C
# locale a launchd agent runs in, and mangles CJK names even in UTF-8
# (measured on macOS 27.2). __MACOSX/ (ditto's resource-fork sequester) is not
# an entry. Non-zero when the archive cannot be read or its central directory
# does not hold the number of entries its end record claims.
_TIDY_ZIPLIST='
my ($zip, $top) = @ARGV;
open(my $fh, "<:raw", $zip) or exit 2;
my $size = -s $fh;
my $tail = $size < 65557 ? $size : 65557;
seek($fh, $size - $tail, 0) or exit 2;
read($fh, my $buf, $tail) == $tail or exit 2;
my $e = rindex($buf, "PK\x05\x06");
exit 2 if $e < 0 || $e + 22 > length($buf);
my ($n, $cdsize, $cdoff) = unpack("x10 v V V", substr($buf, $e, 22));
if ($n == 0xFFFF || $cdsize == 0xFFFFFFFF || $cdoff == 0xFFFFFFFF) {
  my $l = $e - 20;
  exit 2 if $l < 0 || substr($buf, $l, 4) ne "PK\x06\x07";
  my $z64 = unpack("x8 Q<", substr($buf, $l, 20));
  seek($fh, $z64, 0) or exit 2;
  read($fh, my $r, 56) == 56 or exit 2;
  exit 2 if substr($r, 0, 4) ne "PK\x06\x06";
  ($n, $cdsize, $cdoff) = unpack("x32 Q< Q< Q<", $r);
}
seek($fh, $cdoff, 0) or exit 2;
read($fh, my $cd, $cdsize) == $cdsize or exit 2;
my ($p, $count) = (0, 0);
while ($p + 46 <= length($cd) && substr($cd, $p, 4) eq "PK\x01\x02") {
  my ($usz, $nl, $xl, $cl) = unpack("x24 V v v v", substr($cd, $p, 46));
  my $name = substr($cd, $p + 46, $nl);
  if ($usz == 0xFFFFFFFF) {
    my $x = substr($cd, $p + 46 + $nl, $xl);
    my $q = 0;
    while ($q + 4 <= length($x)) {
      my ($id, $len) = unpack("v v", substr($x, $q, 4));
      if ($id == 1) { $usz = unpack("Q<", substr($x, $q + 4, 8)); last; }
      $q += 4 + $len;
    }
  }
  $p += 46 + $nl + $xl + $cl; $count++;
  next if $name =~ m{^__MACOSX/};
  next unless index($name, "$top/") == 0;
  my $rel = substr($name, length($top) + 1);
  next if $rel eq "";
  if ($rel =~ m{/$}) { print "D $rel\n"; } else { print "$usz $rel\n"; }
}
exit($count == $n ? 0 : 3);'
_tidy_zip_list() {
  local rc
  /usr/bin/perl -e "$_TIDY_ZIPLIST" "$1" "$2" > "$3.unsorted" 2>/dev/null; rc=$?
  LC_ALL=C sort -o "$3" "$3.unsorted" 2>/dev/null || rc=1
  rm -f "$3.unsorted"
  return "$rc"
}
# _tidy_want_list <fingerprint file> <out>: the same lines, from the folder's
# own fingerprint (sizes and paths; the times are the folder's, not the zip's).
_tidy_want_list() {
  LC_ALL=C /usr/bin/awk '
    $1 == "D" { sub(/^D - - /, ""); print "D " $0; next }
    { s = $1; sub(/^[^ ]* [^ ]* [^ ]* /, ""); print s " " $0 }' "$1" | LC_ALL=C sort > "$2"
}
# _tidy_list_counts <list>: "<files> <bytes>" of a zip or folder list.
_tidy_list_counts() { LC_ALL=C /usr/bin/awk '$1 != "D" { n++; s += $1 } END { printf "%d %.0f\n", n, s }' "$1"; }

# Names a dry run has already planned to flatten into a topic: two sibling
# folders holding one name both "fit" until the first has moved, so the plan
# claims each target as it goes and the second one plans a zip, as the apply
# would (the review measured "flatten 2" planned against "flatten 1, zip 1").
# Claims are case-folded, because APFS is case-insensitive: "Notes.txt" and
# "notes.txt" are one name to the apply's `mv -n` (the PR #217 review, LOW).
TIDY_CLAIMED=""
_tidy_fold() { printf '%s' "$1" | LC_ALL=en_US.UTF-8 /usr/bin/tr '[:upper:]' '[:lower:]'; }

# _tidy_rename <from> <to>: one rename(2), refused when <to> exists. BSD `mv -n`
# into an existing DIRECTORY moves the source INSIDE it (a restore would nest
# the folder in a recreated one and call it restored), and rename(2) itself
# replaces an empty directory, so the target is tested first (the PR #217
# review, round 2 L4). 0 only when <from> is gone and <to> is there.
_tidy_rename() {
  if [ -e "$2" ] || [ -L "$2" ]; then return 1; fi
  /usr/bin/perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$1" "$2" 2>/dev/null || return 1
  { [ -e "$2" ] || [ -L "$2" ]; } && [ ! -e "$1" ] && [ ! -L "$1" ]
}

_tidy_flatten() {   # _tidy_flatten <rel> <src> <topic>: 0 done/planned, 1 not possible
  local rel="$1" src="$2" topic="$3" f base key claims=""
  while IFS= read -r -d '' f; do
    base="${f##*/}"
    case "$base" in
      .DS_Store|.localized) continue ;;
      # A dotfile (.env, .gitignore) belongs to the folder it is in: flattened,
      # it would sit hidden and loose in the Topic. Such a folder is zipped
      # whole instead (the PR #217 review, LOW).
      .*) return 1 ;;
    esac
    # A symlink keeps its target only where it is: one level up, a relative
    # link points somewhere else. Such a folder is zipped whole (round 2, L7).
    [ ! -L "$f" ] || return 1
    [ ! -e "$topic/$base" ] && [ ! -L "$topic/$base" ] || return 1
    key="$(_tidy_fold "$topic/$base")"
    case "$TIDY_CLAIMED" in *"
$key
"*) return 1 ;; esac
    claims="${claims}$key
"
  done < <(/usr/bin/find "$src" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  # Two files of one folder cannot clash (one directory), so only the topic matters.
  TIDY_CLAIMED="${TIDY_CLAIMED:-
}${claims}"
  T_FLATTEN=$((T_FLATTEN + 1))
  if [ "$APPLY" -ne 1 ]; then note "flatten  $rel  ($FS_ENTRIES file(s) -> its topic)"; return 0; fi
  while IFS= read -r -d '' f; do
    base="${f##*/}"
    case "$base" in .DS_Store|.localized) rm -f "$f"; continue ;; esac
    if _tidy_rename "$f" "$topic/$base"; then
      record flatten "${f#"$ROOT"/}" "${topic#"$ROOT"/}/$base"
    else
      act "  WARNING: could not move ${f#"$ROOT"/} out of its folder"
    fi
  done < <(/usr/bin/find "$src" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  if rmdir "$src" 2>/dev/null; then
    record rmdir "$rel" -
  else
    act "  WARNING: ${rel} is not empty after flattening; left in place"
  fi
  note "flatten  $rel"
  return 0
}

_tidy_zip_skip() {   # _tidy_zip_skip <counter name> <rel> <reason>
  printf -v "$1" '%s' "$(( ${!1} + 1 ))"
  note "skip     $2  ($3)"
}

# ── Interrupted runs (the PR #217 review, M1) ───────────────────────────────
# The folder in hand passes through four states, each visible by NAME, so a
# signal can undo exactly that and the next run can recognise what a run
# killed outright left:
#   zipping   ditto writes into TIDY_PARTDIR (.filing-zip-<pid>.XXXXXX); the
#             folder is untouched
#   aside     the folder is renamed to TIDY_ASIDE (.<name>.filing-zipped-<pid>)
#             and the zip is still in TIDY_PARTDIR
#   placed    the zip is at TIDY_TARGET (inode TIDY_INO), the folder still aside
#   removing  the zip is verified in place; the aside folder, renamed to
#             TIDY_REMOVING (.<name>.filing-removing-<pid>), is being removed
# The undo reads which state holds from the FILESYSTEM, never from a variable
# set after the step: bash runs a trap as soon as the command in progress
# returns, so a signal during the `mv` into the removing name was handled
# while a "placed" variable still stood, and the first version deleted the
# verified zip and left the folder hidden (this change's own suite caught it).
# The review killed a run after the set-aside: the folder sat hidden, the run's
# manifest had no line about it, and the next run called it "some tool's state"
# and left it hidden for good.
TIDY_REL=""; TIDY_SRC=""; TIDY_ASIDE=""; TIDY_REMOVING=""; TIDY_PARTDIR=""
TIDY_TARGET=""; TIDY_INO=""; TIDY_CHILD=""
TIDY_MARKER=".filing-zipped-as"   # in the aside folder: the zip's name, for recovery
T_RESTORED=0

# _TIDY_TETHER: perl that runs a command in a process group of its own and
# ends that group when the bound passes OR when the run that started it is
# gone. run_bounded's group kill fires only from its own poll loop, so a run
# killed mid-zip left ditto writing on at PPID 1 (the review measured its
# partial still growing, to 310 MB, after the parent had exited); here the
# tether notices its parent is gone within a fifth of a second, which also
# covers a SIGKILL no trap can see. It also turns dataless materialisation
# off for itself and ditto (see NEVER A DOWNLOAD in filing-system.sh), so a
# file evicted mid-zip fails the zip instead of downloading. Exit status: the
# command's own, 124 at the bound, 126 when the policy could not be set,
# 127 when the command could not be started.
_TIDY_TETHER='
use POSIX ();
my $parent = getppid();
my $secs = shift @ARGV;
setpgrp(0, 0);
my $iop = pack("iii", 0, 3, 1);
syscall(322, 2, $iop) == 0 or exit 126;
exit 137 if getppid() != $parent;
my $pid = fork();
exit 127 unless defined $pid;
if ($pid == 0) { exec { $ARGV[0] } @ARGV; POSIX::_exit(127); }
my $deadline = time() + $secs;
while (1) {
  my $r = waitpid($pid, POSIX::WNOHANG());
  if ($r == $pid) { exit(($? & 127) ? 128 + ($? & 127) : ($? >> 8)); }
  if (getppid() != $parent) { kill("KILL", -$$); POSIX::_exit(137); }
  if (time() >= $deadline) { kill("KILL", $pid); waitpid($pid, 0); exit 124; }
  select(undef, undef, undef, 0.2);
}'
# _tidy_sha256 <file>: its sha256, read with dataless materialisation off
# (NEVER A DOWNLOAD, filing-system.sh), whatever the parent managed: a file
# evicted since its stat fails here instead of downloading. Empty on failure.
_TIDY_NOFETCH='my $p = pack("iii", 0, 3, 1); syscall(322, 2, $p) == 0 or exit 126; exec { $ARGV[0] } @ARGV or exit 127'
_tidy_sha256() {
  /usr/bin/perl -e "$_TIDY_NOFETCH" /usr/bin/shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1
}

# _tidy_tethered <secs> <cmd...>: run it tethered and wait. TIDY_CHILD names
# the tether (its process group) for as long as it runs, so the caller's
# signal trap can kill the group at once: `wait` returns to a trapped signal
# immediately, where a foreground command would hold the trap until it ended.
_tidy_tethered() {
  local rc
  /usr/bin/perl -e "$_TIDY_TETHER" "$@" >/dev/null 2>&1 &
  TIDY_CHILD=$!
  wait "$TIDY_CHILD"; rc=$?
  TIDY_CHILD=""
  return "$rc"
}

# _tidy_undo: put back the folder in hand (TIDY_REL), judged by what exists.
# 0 when the folder is whole under its own name again (or never moved), 1 when
# it is not. The zip at the target is removed ONLY while the whole folder
# still exists beside it, and only if it is the very file this run placed (its
# inode): once the folder is gone the zip is the one copy.
_tidy_undo() {
  local rc=0
  [ -n "$TIDY_REL" ] || return 0
  if [ -n "$TIDY_REMOVING" ] && [ -e "$TIDY_REMOVING" ]; then
    rc=1
    act "  WARNING: $TIDY_REL was zipped and verified as ${TIDY_TARGET#"$ROOT"/}; ${TIDY_REMOVING#"$ROOT"/} is what is left of the folder, and the next --apply run finishes removing it"
  elif [ -d "$TIDY_ASIDE" ]; then
    if [ -n "$TIDY_INO" ] && [ "$(/usr/bin/stat -f %i "$TIDY_TARGET" 2>/dev/null)" = "$TIDY_INO" ]; then
      rm -f "$TIDY_TARGET"
    fi
    if _tidy_rename "$TIDY_ASIDE" "$TIDY_SRC"; then
      rm -f "$TIDY_SRC/$TIDY_MARKER"
      record restore "${TIDY_ASIDE#"$ROOT"/}" "$TIDY_REL"
    else
      rc=1
      act "  WARNING: $TIDY_REL is at ${TIDY_ASIDE#"$ROOT"/} and could not be put back; the next --apply run retries"
    fi
  fi
  # Neither name, and the folder not at its own: removed after its zip was
  # verified in place, which is done work, so the zip stays.
  [ -z "$TIDY_PARTDIR" ] || rm -rf "$TIDY_PARTDIR"
  TIDY_REL=""; TIDY_PARTDIR=""; TIDY_INO=""
  return "$rc"
}

# tidy_abort: for the caller's INT/TERM/HUP trap. The tether's whole group
# first, so nothing is still writing while the folder is put back.
tidy_abort() {
  if [ -n "$TIDY_CHILD" ]; then
    kill -KILL -- "-$TIDY_CHILD" 2>/dev/null; kill -KILL "$TIDY_CHILD" 2>/dev/null
    wait "$TIDY_CHILD" 2>/dev/null; TIDY_CHILD=""
  fi
  _tidy_undo
}

# tidy_recover: what a run killed outright (SIGKILL, a power cut, the
# sweep's bound) left in a Topic, found by name and acted on only when the pid
# in the name is dead. Run first, before anything else changes the tree, by
# an applying run (which holds the root's lock); a dry run lists the same.
#   .<name>.filing-zipped-<pid>    the folder, set aside: renamed back
#   .filing-zip-<pid>.XXXXXX       a partial zip: removed (the folder was never
#                                  moved while it existed)
#   .<name>.filing-removing-<pid>  the rest of a folder whose zip was verified
#                                  in place: removal finished only while that
#                                  zip (named inside it) still tests clean
tidy_recover() {
  local rel p name topic pid orig kind
  while IFS= read -r -d '' rel; do
    rel="${rel#./}"; p="$ROOT/$rel"; name="${rel##*/}"; topic="${p%/*}"
    case "$name" in
      .*.filing-zipped-*)   kind=aside;    pid="${name##*.filing-zipped-}";   orig="${name%.filing-zipped-*}" ;;
      .*.filing-removing-*) kind=removing; pid="${name##*.filing-removing-}"; orig="${name%.filing-removing-*}" ;;
      .filing-zip-*.*)      kind=partial;  pid="${name#.filing-zip-}"; pid="${pid%%.*}"; orig="" ;;
      *) continue ;;
    esac
    orig="${orig#.}"
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    [ "$pid" != "$$" ] || continue
    if _sfl_pid_alive "$pid"; then
      note "skip     $rel  (left by pid $pid, which is still running)"; continue
    fi
    case "$kind" in
      aside)    _tidy_recover_aside "$rel" "$p" "$topic" "$orig" "$pid" ;;
      partial)  _tidy_recover_partial "$rel" "$p" ;;
      removing) _tidy_recover_removing "$rel" "$p" "$topic" "$orig" ;;
    esac
  done < <(cd "$ROOT" 2>/dev/null && /usr/bin/find . -mindepth 3 -maxdepth 3 -type d \
             \( -name '.*.filing-zipped-*' -o -name '.*.filing-removing-*' -o -name '.filing-zip-*' \) -print0 2>/dev/null)
}

# ── Finishing what a dead run started (the PR #217 review, round 3) ────────
# The marker a run writes into the set-aside folder before it places the zip
# holds, after a `<zip>\t<inode>` line, that run's exact PRE-ZIP fingerprint
# (every entry's size, mtime, ctime and path; _tidy_folder_stats). Recovery
# deletes the folder only when nothing can be lost by it, which round 2 got
# wrong: it compared names and sizes only, so a same-size edit made between
# the crash and the next run (a week, for the weekly sweep) was deleted.
# _tidy_marker_read <marker>: MK_ZIP, MK_INO, and the fingerprint into
# $TIDY_TMP/marker.sig (empty when the marker predates this format).
_tidy_marker_read() {
  local m="$1"
  MK_ZIP=""; MK_INO=""
  _tidy_tmp || return 1
  : > "$TIDY_TMP/marker.sig"
  [ -f "$m" ] && has_local_bytes "$m" || return 1
  IFS="$(printf '\t')" read -r MK_ZIP MK_INO < "$m" || true
  case "$MK_ZIP" in */*) MK_ZIP="" ;; esac
  /usr/bin/sed 1d "$m" > "$TIDY_TMP/marker.sig" 2>/dev/null
  [ -n "$MK_ZIP" ]
}
# _tidy_may_finish <folder> <zip> <top name> <exact|subset>: 0 only when
# removing <folder> loses nothing. Every one of these must hold:
#   - the zip is that run's own (the marker's inode), local, and tests clean
#   - the zip holds exactly the recorded fingerprint, entry for entry
#   - the folder, as it is now, IS that fingerprint (exact: a set-aside
#     folder), or a part of it unchanged line for line (subset: a folder whose
#     removal had begun) -- mtime and ctime are in every line, so a same-size
#     edit fails here
#   - and no entry in it has an mtime or ctime later than the zip's own birth
_tidy_may_finish() {
  local d="$1" z="$2" top="$3" mode="$4" born
  [ -s "$TIDY_TMP/marker.sig" ] && [ -n "$MK_INO" ] || return 1
  [ "$(/usr/bin/stat -f %i "$z" 2>/dev/null)" = "$MK_INO" ] || return 1
  has_local_bytes "$z" && /usr/bin/unzip -tqq "$z" >/dev/null 2>&1 || return 1
  _tidy_want_list "$TIDY_TMP/marker.sig" "$TIDY_TMP/want.list"
  _tidy_zip_list "$z" "$top" "$TIDY_TMP/got.list" && cmp -s "$TIDY_TMP/want.list" "$TIDY_TMP/got.list" || return 1
  _tidy_folder_stats "$d"
  [ "$FS_ERR" -eq 0 ] || return 1
  if [ "$mode" = exact ]; then
    cmp -s "$FS_SIG_FILE" "$TIDY_TMP/marker.sig" || return 1
  else
    [ -z "$(LC_ALL=C /usr/bin/comm -23 "$FS_SIG_FILE" "$TIDY_TMP/marker.sig" 2>/dev/null)" ] || return 1
  fi
  born="$(/usr/bin/stat -f %FB "$z" 2>/dev/null)"
  [ -n "$born" ] || return 1
  LC_ALL=C /usr/bin/awk -v b="$born" '$1 != "D" { if ($2 + 0 > m) m = $2 + 0; if ($3 + 0 > m) m = $3 + 0 } END { exit !(m <= b + 0) }' "$FS_SIG_FILE"
}
# _tidy_conflict_keep <topic> <zip name>: rename that run's zip out of the
# folder's way as a conflict copy; prints the name it now has.
_tidy_conflict_keep() {
  local topic="$1" z="$2" base n=1 try
  base="${z%.zip}"; try="$base (interrupted tidy).zip"
  while ! _tidy_rename "$topic/$z" "$topic/$try"; do
    n=$((n + 1)); [ "$n" -le 20 ] || return 1
    try="$base (interrupted tidy $n).zip"
  done
  printf '%s' "$try"
}
# _tidy_recover_restore <rel> <path> <topic> <original name> <why> [partial]:
# the folder back under its own name, that run's zip (if any) kept beside it
# as a conflict copy, the manifest and the output saying both. `partial`: the
# folder is what an interrupted removal left, so the zip is the only copy of
# what was already deleted, and the note must not invite deleting it.
_tidy_recover_restore() {
  local rel="$1" p="$2" topic="$3" orig="$4" why="$5" part="${6:-}" kept=""
  if [ -n "$MK_ZIP" ] && [ -f "$topic/$MK_ZIP" ] && [ -n "$MK_INO" ] \
     && [ "$(/usr/bin/stat -f %i "$topic/$MK_ZIP" 2>/dev/null)" = "$MK_INO" ]; then
    if kept="$(_tidy_conflict_keep "$topic" "$MK_ZIP")"; then
      record conflict "${rel%/*}/$MK_ZIP" "${rel%/*}/$kept"
    else
      kept=""
    fi
  fi
  if _tidy_rename "$p" "$topic/$orig"; then
    rm -f "$topic/$orig/$TIDY_MARKER"
    T_RESTORED=$((T_RESTORED + 1))
    record restore "$rel" "${rel%/*}/$orig"
    note "restore  $rel  ->  $orig  ($why)"
    if [ -n "$kept" ] && [ "$part" = partial ]; then
      act "  NOTE: that run's zip is kept beside it as ${rel%/*}/$kept: the folder is only PART of what was zipped (the interrupted removal had begun) and holds the newer edits; files missing from it are only in the zip, so keep both until they are merged"
    elif [ -n "$kept" ]; then
      act "  NOTE: that run's zip is kept beside it as ${rel%/*}/$kept: the folder is the current copy, the zip an older one; delete either when satisfied"
    fi
  else
    act "  WARNING: could not put $rel back as $orig; the next --apply run retries"
  fi
}

_tidy_recover_aside() {   # <rel> <path> <topic> <original name> <pid>
  local rel="$1" p="$2" topic="$3" orig="$4" pid="$5" rem
  [ -n "$orig" ] || return 0
  _tidy_marker_read "$p/$TIDY_MARKER" || true
  if [ -e "$topic/$orig" ] || [ -L "$topic/$orig" ]; then
    act "  WARNING: $rel is a folder an interrupted run (pid $pid) set aside, and ${orig} exists again beside it; both left for a human"
    return 0
  fi
  if [ "$APPLY" -ne 1 ]; then
    note "restore  $rel  ->  $orig  (set aside by an interrupted run, pid $pid; finished instead only if it is still exactly what that run zipped)"
    return 0
  fi
  if [ -n "$MK_ZIP" ] && [ -f "$topic/$MK_ZIP" ] && _tidy_may_finish "$p" "$topic/$MK_ZIP" "$orig" exact; then
    rem="$topic/.${orig}.filing-removing-$$"
    if _tidy_rename "$p" "$rem"; then
      record zip "${rel%/*}/$orig" "${rel%/*}/$MK_ZIP"
      rm -rf "$rem" 2>/dev/null
      [ ! -e "$rem" ] || act "  WARNING: ${rem#"$ROOT"/} could not be fully removed; its zip $MK_ZIP is complete"
      note "finish   $rel  (unchanged since that run zipped it as $MK_ZIP; the folder is removed)"
      return 0
    fi
  fi
  _tidy_recover_restore "$rel" "$p" "$topic" "$orig" "set aside by an interrupted run, pid $pid"
}

_tidy_recover_partial() {   # <rel> <path>
  local rel="$1" p="$2"
  # Only ever a zip, in a folder of its own: anything else in it is not ours.
  if [ -n "$(/usr/bin/find "$p" -mindepth 1 \( -type d -o ! -name '*.zip' \) -print -quit 2>/dev/null)" ]; then
    act "  WARNING: $rel holds something other than a partial zip; left for a human"; return 0
  fi
  if [ "$APPLY" -ne 1 ]; then note "remove   $rel  (an interrupted run's partial zip)"; return 0; fi
  rm -rf "$p"
  if [ -e "$p" ]; then act "  WARNING: could not remove $rel"; else record partial "$rel" -; note "remove   $rel  (an interrupted run's partial zip)"; fi
}

_tidy_recover_removing() {   # <rel> <path> <topic> <original name>
  local rel="$1" p="$2" topic="$3" orig="$4"
  _tidy_marker_read "$p/$TIDY_MARKER" || true
  if [ -z "$MK_ZIP" ] || [ ! -f "$topic/$MK_ZIP" ]; then
    act "  WARNING: $rel is the rest of ${orig:-a folder} an interrupted run was removing after zipping it, and its zip (${MK_ZIP:-name unknown}) is missing; left for a human"
    return 0
  fi
  # A dry run reads no zip (round 2, L5).
  if [ "$APPLY" -ne 1 ]; then note "finish   $rel  (the rest of $orig, only if what is left is unchanged since its zip $MK_ZIP was made)"; return 0; fi
  # The removal may have begun, so what is left may be any PART of what was
  # zipped -- but only unchanged lines of it, and nothing newer than the zip.
  if _tidy_may_finish "$p" "$topic/$MK_ZIP" "$orig" subset; then
    rm -rf "$p"
    if [ -e "$p" ]; then act "  WARNING: could not finish removing $rel"; else record rmdir "$rel" "${rel%/*}/$MK_ZIP"; note "finish   $rel  (the rest of $orig, unchanged since its zip $MK_ZIP was made)"; fi
    return 0
  fi
  if [ -n "$orig" ] && [ ! -e "$topic/$orig" ] && [ ! -L "$topic/$orig" ]; then
    _tidy_recover_restore "$rel" "$p" "$topic" "$orig" "an interrupted removal of a folder that changed after its zip was made" partial
  else
    act "  WARNING: $rel changed after its zip $MK_ZIP was made, and ${orig:-its name} is taken; both left for a human"
  fi
}

_tidy_zip_fail() {   # _tidy_zip_fail <reason>: undo, then count the skip
  _tidy_undo
  _tidy_zip_skip T_SKIP_UNVERIFIED "$TIDY_REL" "$1; folder kept"
}

_tidy_zip() {   # _tidy_zip <rel> <src> <topic>
  local rel="$1" src="$2" topic="$3" zip target part partdir got_n got_b pre_sig free need rc
  if [ "$FS_BYTES" -gt "$FILING_ZIP_CAP_BYTES" ]; then
    _tidy_zip_skip T_SKIP_LARGE "$rel" "over the $((FILING_ZIP_CAP_BYTES / 1048576)) MiB zip cap: $((FS_BYTES / 1048576)) MiB"; return 0
  fi
  if [ "$FS_GNATIVE" -gt 0 ]; then
    _tidy_zip_skip T_SKIP_PROTECTED "$rel" "holds Google Docs/Sheets pointers; removing them would trash the real documents"; return 0
  fi
  # A zip must hold every byte, and this tool never downloads one (the PR #217
  # review, M3): a folder with any online-only file is left whole and reported,
  # in the dry run exactly as in the apply. "Keep Downloaded" on it in the
  # cloud's menu, and the next run zips it.
  if [ "$FS_STUBS" -gt 0 ]; then
    _tidy_zip_skip T_SKIP_STUB "$rel" "$FS_STUBS of its $FS_ENTRIES file(s) are online-only; never downloaded for a zip"; return 0
  fi
  zip="$(_tidy_zip_name "$src")"; target="$topic/$zip"
  if [ -e "$target" ] || [ -L "$target" ]; then
    _tidy_zip_skip T_SKIP_TAKEN "$rel" "${zip} already exists beside it; never overwritten"; return 0
  fi
  if [ "$APPLY" -ne 1 ]; then
    T_ZIP=$((T_ZIP + 1))
    note "zip      $rel  ->  ${topic#"$ROOT"/}/$zip  ($FS_ENTRIES file(s), $((FS_BYTES / 1024)) KiB)"
    return 0
  fi
  # Room for the zip, twice over, plus a margin: a full disk mid-way leaves a
  # FileProvider mount and everything else on the Mac in trouble.
  free="$(_tidy_free_bytes "$topic")"; need=$((2 * FS_BYTES + FILING_FREE_MARGIN_BYTES))
  if [ -z "$free" ] || [ "$free" -lt "$need" ]; then
    _tidy_zip_skip T_SKIP_SPACE "$rel" "needs $((need / 1048576)) MiB free, the volume has $(( ${free:-0} / 1048576 )) MiB"; return 0
  fi
  # The fingerprint the folder must still match at the end, taken again now:
  # a file evicted since the walk would make ditto read a stub, which fails
  # (materialisation is off) rather than downloading -- skipped either way.
  _tidy_folder_stats "$src"
  if [ "$FS_ERR" -ne 0 ] || [ "$FS_STUBS" -gt 0 ]; then
    _tidy_zip_skip T_SKIP_UNVERIFIED "$rel" "could not list every entry with its bytes local; folder kept"; return 0
  fi
  pre_sig="$TIDY_TMP/pre.sig"
  cp "$FS_SIG_FILE" "$pre_sig" 2>/dev/null || { _tidy_zip_skip T_SKIP_UNVERIFIED "$rel" "could not keep its fingerprint; folder kept"; return 0; }
  # The archive is written inside a folder of this run's OWN, made by mktemp
  # beside the target so the final rename stays inside one directory tree of
  # one volume: the review had two runs share one `.<zip>.partial` name, and
  # one of them moved the other's half-written archive into place.
  partdir="$(mktemp -d "$topic/.filing-zip-$$.XXXXXX" 2>/dev/null)" || {
    _tidy_zip_skip T_SKIP_UNVERIFIED "$rel" "could not make a temporary folder beside it; folder kept"; return 0; }
  part="$partdir/$zip"
  TIDY_REL="$rel"; TIDY_SRC="$src"; TIDY_PARTDIR="$partdir"; TIDY_TARGET="$target"; TIDY_INO=""
  TIDY_ASIDE="$topic/.${src##*/}.filing-zipped-$$"; TIDY_REMOVING="$topic/.${src##*/}.filing-removing-$$"
  _tidy_tethered "$FILING_ZIP_TIMEOUT" "$FILING_DITTO" -c -k --sequesterRsrc --keepParent "$src" "$part"; rc=$?
  if [ "$rc" -ne 0 ]; then _tidy_zip_fail "ditto failed (exit $rc)"; return 0; fi
  # The archive reads back FIRST (minutes on a big one), and only then is the
  # folder measured again, so a write during either step is caught.
  if ! /usr/bin/unzip -tqq "$part" >/dev/null 2>&1; then _tidy_zip_fail "zip did not read back"; return 0; fi
  # Every entry, by name and size, is the folder's: the archive's own central
  # directory against the fingerprint taken before the zip (totals alone let
  # a renamed or swapped same-size file through -- the PR #217 review, LOW).
  _tidy_want_list "$pre_sig" "$TIDY_TMP/want.list"
  if ! _tidy_zip_list "$part" "${src##*/}" "$TIDY_TMP/got.list" || ! cmp -s "$TIDY_TMP/want.list" "$TIDY_TMP/got.list"; then
    read -r got_n got_b <<< "$(_tidy_list_counts "$TIDY_TMP/got.list")"
    _tidy_zip_fail "zip did not verify: its entries are not the folder's ($got_n files/$got_b bytes against $FS_ENTRIES/$FS_BYTES)"; return 0
  fi
  read -r got_n got_b <<< "$(_tidy_list_counts "$TIDY_TMP/got.list")"
  # And the folder AS IT IS NOW is the one that was zipped: the same
  # size/mtime/ctime per file, so a same-size rewrite during the zip (the
  # 2026-10-22 review's case) aborts too.
  _tidy_folder_stats "$src"
  if [ "$FS_ERR" -ne 0 ] || ! cmp -s "$FS_SIG_FILE" "$pre_sig"; then
    _tidy_zip_fail "zip did not verify: the folder changed while it was zipped"; return 0
  fi
  # Detach the folder by renaming it, THEN compare once more: a writer that
  # still holds it open lands in the renamed folder and is caught here, and
  # nothing can be added under the original path between check and removal.
  # The manifest line goes FIRST: a run killed right after the rename has
  # still said where the folder went.
  record aside "$rel" "${TIDY_ASIDE#"$ROOT"/}"
  if ! _tidy_rename "$src" "$TIDY_ASIDE" || [ ! -d "$TIDY_ASIDE" ]; then
    _tidy_zip_fail "could not set the folder aside"; return 0
  fi
  _tidy_folder_stats "$TIDY_ASIDE"
  if [ "$FS_ERR" -ne 0 ] || ! cmp -s "$FS_SIG_FILE" "$pre_sig"; then _tidy_zip_fail "changed while it was set aside"; return 0; fi
  # Named inside the folder for the recovery above: from here a zip of it may
  # sit at the target, and a later run must be able to say which.
  TIDY_INO="$(/usr/bin/stat -f %i "$part" 2>/dev/null)"
  # The zip's name and inode, then this run's exact pre-zip fingerprint: what
  # a later run needs to prove the folder unchanged before finishing (round 3).
  { printf '%s\t%s\n' "$zip" "$TIDY_INO"; cat "$pre_sig"; } > "$TIDY_ASIDE/$TIDY_MARKER" 2>/dev/null
  if ! _tidy_rename "$part" "$target"; then _tidy_zip_fail "the zip could not be placed"; return 0; fi
  # The file now AT the target is what is checked before anything is removed,
  # not the one that was verified a moment ago under another name: the
  # review's run verified its partial and then placed a different one.
  if [ "$(/usr/bin/stat -f %i "$target" 2>/dev/null)" != "$TIDY_INO" ] || ! /usr/bin/unzip -tqq "$target" >/dev/null 2>&1 \
     || ! _tidy_zip_list "$target" "${src##*/}" "$TIDY_TMP/got.list" || ! cmp -s "$TIDY_TMP/want.list" "$TIDY_TMP/got.list"; then
    _tidy_zip_fail "the placed zip did not verify"; return 0
  fi
  # Only a folder under the removing name is ever removed, so a signal or a
  # crash can always tell a whole set-aside folder from a half-removed one.
  if ! _tidy_rename "$TIDY_ASIDE" "$TIDY_REMOVING"; then
    _tidy_zip_fail "could not mark the folder for removal"; return 0
  fi
  # The LAST look, immediately before the delete (the PR #217 review, round 2
  # M1): the zip's own checks above take minutes on a big archive, and a write
  # landing in that time -- Drive applying a collaborator's edit, an app with
  # a file open -- follows the folder through its renames and would be
  # deleted with it, the zip never having had it. Changed: the folder goes
  # back and this run's zip goes. (The marker is never part of a fingerprint.)
  _tidy_folder_stats "$TIDY_REMOVING"
  if [ "$FS_ERR" -ne 0 ] || ! cmp -s "$FS_SIG_FILE" "$pre_sig"; then
    if _tidy_rename "$TIDY_REMOVING" "$TIDY_ASIDE"; then _tidy_zip_fail "changed during tidy"; return 0; fi
    # Cannot even be renamed back: never removed, and the marker goes so no
    # later run can take the zip for a copy of it and finish the removal.
    rm -f "$TIDY_REMOVING/$TIDY_MARKER"
    act "  WARNING: $rel changed during tidy and is at ${TIDY_REMOVING#"$ROOT"/}; ${target#"$ROOT"/} is NOT a copy of it now; both left for a human"
    T_SKIP_UNVERIFIED=$((T_SKIP_UNVERIFIED + 1)); TIDY_REL=""; TIDY_PARTDIR=""; return 0
  fi
  record zip "$rel" "${target#"$ROOT"/}"
  rm -rf "$TIDY_REMOVING" 2>/dev/null
  if [ -e "$TIDY_REMOVING" ]; then
    act "  WARNING: $rel was zipped and verified but ${TIDY_REMOVING#"$ROOT"/} could not be fully removed; the zip is $zip"
  fi
  rmdir "$partdir" 2>/dev/null
  TIDY_REL=""; TIDY_PARTDIR=""; TIDY_INO=""
  T_ZIP=$((T_ZIP + 1))
  note "zip      $rel  ->  $zip  ($got_n entries, $got_b bytes verified)"
}

filing_tidy_depth() {
  local rel src topic name
  _tidy_find_opaque
  while IFS= read -r -d '' rel; do
    rel="${rel#./}"; src="$ROOT/$rel"; topic="${src%/*}"; name="${rel##*/}"
    # Never flatten or zip INTO a package: a level-3 folder whose Area or Topic
    # macOS treats as one file is part of that file's insides.
    if _tidy_protected "${rel%/*}"; then T_SKIP_PROTECTED=$((T_SKIP_PROTECTED + 1)); continue; fi
    # A hidden folder in a Topic is a tool's state (.git, .claude, .venv): it
    # stays reported, and zipping it away would break whatever owns it.
    case "$name" in
      .*) T_SKIP_PROTECTED=$((T_SKIP_PROTECTED + 1)); note "skip     $rel  (a hidden folder: some tool's state, left for a human)"; continue ;;
    esac
    # A package at level 3 is a FILE at Area/Topic/file: left exactly where it
    # is. A tool's tree (an .app, node_modules ...) is zipped below as one unit.
    if ! _tidy_name_in "$name" "$FILING_TIDY_CONTAINERS" && _tidy_in_opaque "$rel"; then continue; fi
    # ONE pass over the folder answers everything below: in use, readable,
    # flat, online-only, Google pointers, the zip's date.
    _tidy_folder_stats "$src"
    if [ "$FS_ERR" -ne 0 ]; then
      T_SKIP_UNVERIFIED=$((T_SKIP_UNVERIFIED + 1)); note "skip     $rel  (could not list every entry: unreadable, or a name with a newline)"; continue
    fi
    if _tidy_busy; then
      T_SKIP_BUSY=$((T_SKIP_BUSY + 1)); note "skip     $rel  (changed in the last $FILING_TIDY_SETTLE_MIN minutes: in use)"; continue
    fi
    # Flattened only when it is plainly a folder of loose files. A name with an
    # extension that the system does not call a package is still never
    # flattened: it may be a package whose app is not installed on this Mac,
    # and a zip keeps it whole either way.
    if ! _tidy_name_protected "$name" && ! _tidy_has_ext "$name" \
       && [ "$FS_DIRS" -eq 0 ] && [ "$FS_ENTRIES" -le "$FILING_FLATTEN_MAX_FILES" ]; then
      _tidy_flatten "$rel" "$src" "$topic" && continue
    fi
    _tidy_zip "$rel" "$src" "$topic"
  # Exactly level 3, by path shape and NOT -mindepth: find skips every test
  # and action above -mindepth, -prune included, so an exempt Area/Topic would
  # be descended and its children (a hive's, a backup's) zipped away.
  # -maxdepth has no such effect, and stops the walk descending past level 3.
  done < <(cd "$ROOT" 2>/dev/null && /usr/bin/find . -maxdepth 3 \
             ${FILING_PRUNE[@]+"${FILING_PRUNE[@]}"} \
             -type d -path './*/*/*' -print0 2>/dev/null | sort -z)
}

# ── dedupe ───────────────────────────────────────────────────────────────────

_tidy_is_archive() {   # a path whose Area is [99] Archive
  case "$(_plain_name "${1%%/*}")" in Archive) return 0 ;; esac
  return 1
}

# _tidy_rank <rel>: 0 for a copy filed in a Topic, 1 for a loose one (at the
# root or directly in an Area), 2 for one in [99] Archive. The review's case:
# "shortest path" alone kept a loose `cv.pdf` at the root and deleted the
# filed `[02] Career/cv-final.pdf`, i.e. it undid the owner's filing.
_tidy_rank() {
  if _tidy_is_archive "$1"; then TIDY_RANK=2
  else case "$1" in */*/*) TIDY_RANK=0 ;; *) TIDY_RANK=1 ;; esac
  fi
}

# _tidy_better <a> <b>: is a the better copy to KEEP than b? A filed copy
# first, then a loose one, then Archive; within a rank the shorter path, then
# plain string order, so the choice is the same on every run.
_tidy_better() {
  local a="$1" b="$2" aa ba
  _tidy_rank "$a"; aa="$TIDY_RANK"
  _tidy_rank "$b"; ba="$TIDY_RANK"
  [ "$aa" -eq "$ba" ] || { [ "$aa" -lt "$ba" ]; return; }
  [ "${#a}" -eq "${#b}" ] || { [ "${#a}" -lt "${#b}" ]; return; }
  [[ "$a" < "$b" ]]
}

# Git working trees at filing depth (a `.git` at level 3 or above): a file in
# one belongs to the repository, and deleting or renaming it is a change to the
# project, not to filing (the review deleted a LICENSE out of one).
TIDY_GIT_TREES=""
_tidy_find_git_trees() {
  local g
  TIDY_GIT_TREES=""
  while IFS= read -r g; do
    g="${g#./}"; TIDY_GIT_TREES="${TIDY_GIT_TREES}${g%/.git}/
"
  done < <(cd "$ROOT" 2>/dev/null && /usr/bin/find . -maxdepth 3 ${FILING_PRUNE[@]+"${FILING_PRUNE[@]}"} -name .git -print 2>/dev/null)
}
_tidy_in_git_tree() {   # <rel>
  local t
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    case "$1" in "$t"*) return 0 ;; esac
  done <<< "$TIDY_GIT_TREES"
  return 1
}

# Dedupe and renames work at FILING depth only -- Area/Topic/file and above,
# [99] Archive included. Anything deeper is inside a folder the depth stage
# zips or flattens as one unit (or deliberately left: a package, a hidden
# folder, one over the cap), and a file taken out of such a folder breaks it:
# the review deleted a sample out of a Logic project that way. -maxdepth 3.
filing_tidy_dedupe() {
  local list sizes line size inode rel sha key keep keep_ino cur f cnt tab
  tab="$(printf '\t')"
  [ "$TIDY_OPAQUE_SCANNED" -eq 1 ] || _tidy_find_opaque
  _tidy_find_git_trees
  list="$(mktemp -t filing-dedupe)" || return 0
  sizes="$(mktemp -t filing-dedupe-sizes)" || { rm -f "$list"; return 0; }
  # size, inode, path of every candidate (size 0 and dotfiles never count).
  (cd "$ROOT" 2>/dev/null && /usr/bin/find . -mindepth 1 -maxdepth 3 ${FILING_PRUNE[@]+"${FILING_PRUNE[@]}"} \
     -type f -size +0 ! -name '.*' -exec /usr/bin/stat -f "%z${tab}%i${tab}%N" {} + 2>/dev/null) \
     | sed "s#${tab}\./#${tab}#" > "$list"
  # Only sizes that occur twice can hold a duplicate: one awk pass over the
  # list (a grep per file was a process per file on a 20k-file root).
  awk -F "$tab" 'NR == FNR { n[$1]++; next } n[$1] > 1' "$list" "$list" > "$sizes"
  local hashed=""
  hashed="$(mktemp -t filing-dedupe-hashed)" || { rm -f "$list" "$sizes"; return 0; }
  while IFS="$tab" read -r size inode rel; do
    if _tidy_protected "$rel" || _tidy_is_gnative "$rel" || _tidy_machine_name "${rel##*/}" || _tidy_in_git_tree "$rel"; then continue; fi
    f="$ROOT/$rel"
    if [ "$size" -gt "$FILING_DEDUPE_MAX_BYTES" ]; then T_SKIP_HASH_LARGE=$((T_SKIP_HASH_LARGE + 1)); continue; fi
    if ! has_local_bytes "$f"; then T_SKIP_HASH_STUB=$((T_SKIP_HASH_STUB + 1)); continue; fi
    # A dry run reads no file's contents (the PR #217 review, M3): its plan is
    # the same-size groups, and the sha256 proof is the apply's alone.
    if [ "$APPLY" -eq 1 ]; then
      sha="$(_tidy_sha256 "$f")"
      [ -n "$sha" ] || continue
    else
      sha=unhashed
    fi
    printf '%s:%s%s%s%s%s\n' "$size" "$sha" "$tab" "$inode" "$tab" "$rel" >> "$hashed"
  done < "$sizes"
  sort -t "$tab" -k1,1 "$hashed" > "$hashed.sorted" 2>/dev/null
  # Walk the groups: same size:sha, in one run of equal keys.
  key=""; keep=""; keep_ino=""
  local -a members=()
  # A READ-ONLY copy is never the one removed and is the keeper only when
  # every copy is read-only: a Drive file shared view-only shows as
  # r-------- on the mount, and the review kept one and deleted the owned
  # copy (the PR #217 review, LOW). `[ -w ]` is access(2): metadata only.
  _dedupe_flush() {
    local m w keep_w
    if [ "${#members[@]}" -gt 1 ]; then
      keep=""; keep_ino=""; keep_w=0
      for m in "${members[@]}"; do
        cur="${m#*"$tab"}"; cur="${cur#*"$tab"}"
        w=0; [ -w "$ROOT/$cur" ] && w=1
        if [ -z "$keep" ] || [ "$w" -gt "$keep_w" ] || { [ "$w" -eq "$keep_w" ] && _tidy_better "$cur" "$keep"; }; then
          keep="$cur"; keep_w="$w"; keep_ino="${m#*"$tab"}"; keep_ino="${keep_ino%%"$tab"*}"
        fi
      done
      for m in "${members[@]}"; do
        cur="${m#*"$tab"}"; cur="${cur#*"$tab"}"
        [ "$cur" != "$keep" ] || continue
        if [ ! -w "$ROOT/$cur" ]; then
          T_SKIP_PROTECTED=$((T_SKIP_PROTECTED + 1)); note "skip     $cur  (read-only, as a view-only Drive file is: never removed as a duplicate)"; continue
        fi
        inode="${m#*"$tab"}"; inode="${inode%%"$tab"*}"
        [ "$inode" != "$keep_ino" ] || continue       # a hard link, not a copy
        [ "$TIDY_DEDUPE_STOP" -eq 0 ] || return 0
        _tidy_drop_dup "$cur" "$keep" "${key%%:*}"
      done
    fi
    members=()
  }
  while IFS= read -r line; do
    cnt="${line%%"$tab"*}"
    if [ "$cnt" != "$key" ]; then _dedupe_flush; key="$cnt"; fi
    members+=("$line")
  done < "$hashed.sorted"
  _dedupe_flush
  rm -f "$list" "$sizes" "$hashed" "$hashed.sorted"
}

_tidy_drop_dup() {   # _tidy_drop_dup <dup rel> <kept rel> <size>
  local dup="$1" kept="$2" size="$3" now sd sk
  T_DEDUPE=$((T_DEDUPE + 1))
  if [ "$APPLY" -ne 1 ]; then note "dedupe?  $dup  (same size as $kept, $size B; --apply compares sha256 first)"; return 0; fi
  # The keeper must still be there and the copy unchanged since it was hashed.
  now="$(/usr/bin/stat -f %z "$ROOT/$dup" 2>/dev/null)"
  if [ ! -f "$ROOT/$kept" ] || [ "$now" != "$size" ]; then
    T_DEDUPE=$((T_DEDUPE - 1)); T_SKIP_UNVERIFIED=$((T_SKIP_UNVERIFIED + 1))
    note "skip     $dup  (changed since it was hashed)"; return 0
  fi
  # Both copies are re-hashed now: hashing can have taken hours, and a keeper
  # edited since would make the copy the last one of the old content. Local
  # bytes are checked on BOTH first: a file evicted since it was hashed would
  # be read as a stub, which is the 2026-08-25 hang. An EMPTY hash is a read
  # that failed (with materialisation off, a stub fails at once), never a match:
  # two failed reads used to compare equal.
  sd=""; sk=""
  if has_local_bytes "$ROOT/$kept" && has_local_bytes "$ROOT/$dup"; then
    sd="$(_tidy_sha256 "$ROOT/$dup")"; sk="$(_tidy_sha256 "$ROOT/$kept")"
  fi
  if [ -z "$sd" ] || [ "$sd" != "$sk" ]; then
    T_DEDUPE=$((T_DEDUPE - 1)); T_SKIP_UNVERIFIED=$((T_SKIP_UNVERIFIED + 1))
    note "skip     $dup  (the copies no longer match)"; return 0
  fi
  record dedupe "$dup" "$kept"
  rm -f "$ROOT/$dup" 2>/dev/null
  note "dedupe   $dup  (kept $kept)"
  # On Drive a removal is a server-side trash, and how a file with two
  # parents (legacy Drive) shows on the mount is unmeasured: if removing the
  # copy took the keeper with it, say so loudly and stop deduplicating.
  if [ ! -f "$ROOT/$kept" ]; then
    act "  WARNING: $kept disappeared when its copy $dup was removed -- restore it from the cloud's trash; dedupe stopped"
    TIDY_DEDUPE_STOP=1
  fi
}

# ── names ────────────────────────────────────────────────────────────────────

# _filing_norm_name <name>: the Screenshot quirks. macOS puts U+202F before
# AM/PM and writes the 12-hour clock with unpadded hours.
_filing_norm_name() {
  local n="$1" re='^(.* at )([0-9]{1,2})\.([0-9]{2})\.([0-9]{2}) ?(AM|PM)(.*)$' h
  n="${n//$'\xe2\x80\xaf'/ }"
  if [[ "$n" =~ $re ]]; then
    h=$((10#${BASH_REMATCH[2]} % 12))
    [ "${BASH_REMATCH[5]}" = PM ] && h=$((h + 12))
    n="$(printf '%s%02d.%s.%s%s' "${BASH_REMATCH[1]}" "$h" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}" "${BASH_REMATCH[6]}")"
  else
    re='^(.* at )([0-9]{1,2})\.([0-9]{2})\.([0-9]{2})(.*)$'
    if [[ "$n" =~ $re ]]; then
      n="$(printf '%s%02d.%s.%s%s' "${BASH_REMATCH[1]}" "$((10#${BASH_REMATCH[2]}))" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}")"
    fi
  fi
  printf '%s' "$n"
}

# filing_new_name <name> <path>: the renamed name on stdout, nothing when no rule applies.
filing_new_name() {
  local name cur rule re tpl out i changed=0 mt pass prev
  name="$(_filing_norm_name "$1")"; cur="$name"
  # Rules repeat until the name is stable ("Copy of Copy of X" in one pass).
  # shellcheck disable=SC2034
  for pass in 1 2 3 4; do
  prev="$cur"
  while IFS='|' read -r rule re tpl; do
    [ -n "$rule" ] || continue
    if [[ "$cur" =~ $re ]]; then
      [ "$tpl" != @KEEP@ ] || return 0
      out="$tpl"
      for i in 1 2 3 4 5 6 7 8 9; do out="${out//\\$i/${BASH_REMATCH[$i]:-}}"; done
      case "$out" in *@MTIME@*) mt="$(_tidy_mtime_ymd "$2")"; out="${out//@MTIME@/$mt}" ;; esac
      cur="$out"; changed=1
    fi
  done <<< "$FILING_RENAME_RULES"
  [ "$cur" != "$prev" ] || break
  done
  [ "$changed" -eq 1 ] && [ "$cur" != "$1" ] && printf '%s' "$cur"
}

filing_tidy_names() {
  local rel p dir name new
  local settle=()
  # The settle window the depth stage keeps, here too: nothing written or
  # changed in the last FILING_TIDY_SETTLE_MIN minutes is renamed, so a
  # screenshot or a download that just landed keeps the name its app gave it
  # until the app is done with it (the PR #217 review, LOW: one rule for both
  # hosts, with the live capture folder exempt on both).
  [ "$FILING_TIDY_SETTLE_MIN" -gt 0 ] && settle=(! -mmin -"$FILING_TIDY_SETTLE_MIN" ! -cmin -"$FILING_TIDY_SETTLE_MIN")
  [ "$TIDY_OPAQUE_SCANNED" -eq 1 ] || _tidy_find_opaque
  [ -n "$TIDY_GIT_TREES" ] || _tidy_find_git_trees
  # Deepest first, so a folder is renamed after what is inside it. Filing
  # depth only (-maxdepth 3), for the reason dedupe gives.
  while IFS= read -r rel; do
    rel="${rel#./}"; p="$ROOT/$rel"; dir="${p%/*}"; name="${p##*/}"
    [ -e "$p" ] || continue
    case "$name" in .*) continue ;; esac
    if _tidy_machine_name "$name" || _tidy_protected "$rel" || _tidy_is_gnative "$name" || _tidy_in_git_tree "$rel"; then continue; fi
    new="$(filing_new_name "$name" "$p")"
    [ -n "$new" ] || continue
    if [ -e "$dir/$new" ] || [ -L "$dir/$new" ]; then
      T_SKIP_TAKEN=$((T_SKIP_TAKEN + 1))
      note "skip     $rel  (${new} already exists; never overwritten)"; continue
    fi
    T_RENAME=$((T_RENAME + 1))
    if [ "$APPLY" -ne 1 ]; then note "rename   $rel  ->  $new"; continue; fi
    if _tidy_rename "$p" "$dir/$new"; then
      record rename "$rel" "$(printf "%s" "${dir#"$ROOT"}/$new" | sed "s,^/,,")"; note "rename   $rel  ->  $new"
    else
      T_RENAME=$((T_RENAME - 1)); act "  WARNING: could not rename $rel"
    fi
  done < <(cd "$ROOT" 2>/dev/null && /usr/bin/find . -mindepth 1 -maxdepth 3 ${FILING_PRUNE[@]+"${FILING_PRUNE[@]}"} \
             ${settle[@]+"${settle[@]}"} -print 2>/dev/null | awk '{ print length($0) "\t" $0 }' | sort -rn | cut -f2-)
}

filing_tidy_summary() {   # one line of per-action counts, the same wording dry or applied
  local mode="planned"; [ "$APPLY" -eq 1 ] && mode="done"
  act ""
  [ "$APPLY" -eq 1 ] || act "  (a dry run plans each stage on the tree as it is now: dedupe and renames do not see what depth would move)"
  if [ "$APPLY" -eq 1 ]; then
    act "Tidy ($mode): flatten $T_FLATTEN, zip $T_ZIP, dedupe $T_DEDUPE, rename $T_RENAME."
  else
    act "Tidy ($mode): flatten $T_FLATTEN, zip $T_ZIP, dedupe $T_DEDUPE (same size; sha256 is compared only by --apply), rename $T_RENAME."
  fi
  act "  skipped: $T_SKIP_PROTECTED protected (package, hidden, Google Docs), $T_SKIP_BUSY in use (changed in the last ${FILING_TIDY_SETTLE_MIN} min), $T_SKIP_LARGE over the zip cap, $T_SKIP_SPACE short of disk, $T_SKIP_STUB online-only, $T_SKIP_TAKEN name taken, $T_SKIP_UNVERIFIED unverified; not hashed: $T_SKIP_HASH_STUB online-only, $T_SKIP_HASH_LARGE too large."
}
