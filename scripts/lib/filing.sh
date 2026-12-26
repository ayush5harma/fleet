#!/usr/bin/env bash
# The two predicates the filing system's REPORT and its SWEEP must agree on.
# Source via _LIBDIR like the other libs (scripts/lib/secrets.sh has the probe
# order).
#
# WHY ONE COPY (2026-09-19, the PR #26 review). `filing-system --report` counts
# what has drifted and `filing-sweep` moves it; the whole argument for putting
# the two ages in `sc.filing` was that the count and the move must never
# disagree -- and then the predicate through which they WOULD disagree was
# copy-pasted into both scripts, measurement comment and all. They also run
# under different PATHs (filing-system from home.activation, whose PATH carries
# GNU findutils; filing-sweep from a launchd agent, whose PATH resolves BSD's),
# so `find` is named ABSOLUTELY here: one predicate, one binary, one answer.

# past_age <path> <days>: is this inbox item finished with? A FILE by its own
# mtime; a FOLDER by the newest FILE anywhere inside it -- not by the folder's
# own mtime, which on a FileProvider mount is the sync time and says nothing
# about the contents, and not by every entry either, since a directory's mtime
# is that same noise. A folder holding no files at all falls back to its own.
#
# Measured on the personal Mac's Drive Downloads, 2026-09-19, 135 items at the top level:
# 2 are older than 60 days by the item's own mtime, 6 by the newest file
# underneath. 667 of the 849 FILES under the inbox are older than 60 days, but
# they sit in folders that also hold current work -- so a rule that moved every
# old FILE would break those folders apart. The item is the unit.
# Metadata only; `find` never opens anything.
past_age() {
  local p="$1" days="$2"
  if [ -d "$p" ] && [ ! -L "$p" ]; then
    [ -n "$(/usr/bin/find "$p" -type f -print -quit 2>/dev/null)" ] || {
      [ -n "$(/usr/bin/find "$p" -maxdepth 0 -mtime +"$days" -print -quit 2>/dev/null)" ]; return $?; }
    [ -z "$(/usr/bin/find "$p" -type f -newermt "-${days} days" -print -quit 2>/dev/null)" ]
  else
    [ -n "$(/usr/bin/find "$p" -maxdepth 0 -mtime +"$days" -print -quit 2>/dev/null)" ]
  fi
}

# area_named <root> <plain name>: the root's area whose name after the "[NN] "
# prefix is <plain name>, whatever number that root's system gives it -- so
# nothing above has to know whether it is looking at the work Drive ([03]
# QuickShare) or a personal root ([04] QuickShare). The bracketed pattern is
# escaped because an unquoted "[" opens a character class.
area_named() {
  local root="$1" plain="$2" d
  while IFS= read -r d; do
    case "$(basename "$d")" in
      \[*\]\ "$plain") printf '%s' "$d"; return 0 ;;
    esac
  done < <(/usr/bin/find "$root" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)
  return 1
}

# filing_declared_roots: THIS host's own roots, one per line -- iCloud's Documents/
# where iCloud is part of this Mac's filing (SC_ICLOUD_FILING, from
# sc.features.icloudFiling; it was the role "personal" until 2026-12-03), then
# this host's own Drive. The one list the switch's
# filing job, the weekly sweep and filing-system's apply guard agree on (the
# PR #217 review, round 2 M2: an apply on any other path, a sub-root above
# all, is refused).
filing_declared_roots() {
  if [ "${SC_ICLOUD_FILING:-0}" = 1 ] && [ -n "${SC_ICLOUD_DOCS:-}" ]; then printf '%s\n' "$SC_ICLOUD_DOCS"; fi
  if [ -n "${SC_MY_DRIVE:-}" ]; then printf '%s\n' "$SC_MY_DRIVE"; fi
  return 0
}

# counts_read <file>: read a filing counts file into CNT_* variables.
#
# STATE IS DATA, NEVER CODE. The first version wrote `KEY=VALUE` and both
# readers ran `.` over it, which broke twice at once (the PR #26 delta
# review). Every real root's path holds a space -- `My Drive`,
# `Mobile Documents` -- so the line `ROOT=/…/My Drive` parsed as an
# env-prefixed COMMAND (`Drive: command not found`, swallowed by 2>/dev/null)
# and ROOT was never set: every filing line `pending` printed named `?` and
# offered `--report --root "?"`. And a counts file containing
# `DEEP=$(touch …/PWNED)` executed it -- verified, the file appeared -- which
# is exactly what this repo forbids for secrets.env.age ("data, not code …
# read line-by-line, never eval'd") and has no business doing for a state
# file either.
#
# So: `key<TAB>value`, one pair per line, read with `read`, and every count
# validated as an integer before it is used. A value may contain anything
# except a newline; the FIRST tab splits, so a tab inside a path still lands
# in the value.
counts_read() {
  local f="$1" k v
  # CNT_* are this function's OUTPUT, read by filing-system and by
  # pending-setup; the linter cannot see across the source boundary.
  # shellcheck disable=SC2034
  {
    CNT_ROOT=""; CNT_KIND=""
    CNT_DEEP=0; CNT_CONTAINERS=0; CNT_AGED=0
    CNT_PREV_DEEP=""; CNT_PREV_CONTAINERS=""; CNT_PREV_AGED=""
    CNT_FIRST=1
  }
  [ -r "$f" ] || return 1
  # shellcheck disable=SC2034  # CNT_KIND is read by callers, not here
  while IFS="$(printf '\t')" read -r k v; do
    case "$k" in
      ROOT) CNT_ROOT="$v" ;;
      KIND) CNT_KIND="$v" ;;
      DEEP|CONTAINERS|AGED|PREV_DEEP|PREV_CONTAINERS|PREV_AGED|FIRST)
        case "$v" in ''|*[!0-9]*) continue ;; esac
        printf -v "CNT_$k" '%s' "$v" ;;
    esac
  done < "$f"
  [ -n "$CNT_ROOT" ]
}

# ── The exemptions, and the walk that honours them (2026-10-21, issue #201) ──
#
# WHY ONE TABLE. The violation report used to carry its exemptions as a list of
# `-name` globs matched at ANY depth, and nobody could say what it did not
# look at: a survey of the real roots that day found about 11,000 files deeper
# than `[NN] Area/[NN] Topic/file` against a report that said 27 (work Drive)
# and about 3,000 in iCloud, because `[99] Archive`, every Backups area and
# every vendor-looking name was pruned wherever it appeared. The rule now is
# the issue's: ONLY trees a machine writes are exempt, they are named in
# FILING_EXEMPT below and nowhere else, and everything else counts --
# `[99] Archive` included. The report and every apply action walk through
# `filing_walk` / `filing_exempt_dirs`, so what is counted is what is acted on.
#
# FORMAT: `<scope>|<path>`. <scope> is `any` or a comma list of tags that must
# ALL hold for the root: its kind (work, personal) and its medium (drive,
# icloud). <path> is one to three components below the root, matched on the
# folder's PLAIN name (the "[NN] " prefix is stripped, because the roots number
# the same folder differently -- clouds.md); `*` matches any folder and
# `@SNAPSHOT_HOSTS@` a folder that holds a resilience-backup snapshot
# (`YYYY-MM-DD_HHMMSS`), which is what "the <hostname> dirs" are: both Macs
# write into one iCloud Backups area, and no script knows the other Mac's name.
#
# Each row's reason:
#   Claude's three folders   flake-written, <stamp>/<file> subtrees four levels
#                            deep BY DESIGN (flake.nix claudeFolders). They sit
#                            in the role's primary area ([01] Work on the work
#                            Drive, [01] Personal on the personal one), so the
#                            area is `*` and the folder is matched by name; any
#                            medium, because the retired iCloud twin
#                            ([02] Work/[04] Artifacts & Reports) may still be
#                            there until its owner deletes it by hand, and
#                            the owner's layout migration must find it as it was
#   Personal, Work, Reference Docs on the PERSONAL Drive
#                            icloud-drive-mirror's one-way copy of iCloud's
#                            areas (rsync --update, no --delete, nightly): a
#                            tidy there would be undone every night and the
#                            two jobs would fight. The source, iCloud, is tidied
#   QuickShare               an inbox like Downloads: aged by filing-sweep, and
#                            on Drive a zip of a shared folder would replace
#                            the files the share links point at
#   Messages Backup          messages-backup's dated copies + export chunks
#                            (paths.messagesBackup on the personal Drive; the
#                            same folder exists in iCloud from before the
#                            move, so the row is scoped to the personal KIND,
#                            not to one medium -- the first draft said
#                            `personal,drive` and the iCloud copy's 199 dated
#                            folders were reported as drift)
#   Backups/<host>           resilience-backup's snapshots; icloud-photos and
#                            avd-photos-cache are the retired photo pipeline's
#                            folder names, still exempt because a Drive can
#                            hold them from before it was removed (also in
#                            html-sidecars.sh and the viewer)
#   Backups/Git WIP          dated git bundles, patches and tarballs of
#                            unpushed work (`20261020_<repo>_branches.bundle`
#                            on the work Drive, 2026-10-21). No script in this
#                            repo writes it; it is listed because a backup's
#                            shape belongs to whatever wrote it, not to filing
#   [90] System, Custom Apps the machine's own areas (the age key, SSH,
#                            installers); Custom Apps sits at the iCloud root,
#                            outside Documents/, and is listed so a run rooted
#                            there skips it too. "[90] System" is matched by
#                            its full name, so no other area's System is spared
#   Google Meet .. Shared drives, Zoom, Adobe
#                            folders the vendor's app creates and writes back
#                            into by that name (the `protected` list in
#                            filing-system.sh gives the same reason)
#   (the capture folder)     not a row: macOS's live capture target is
#                            DERIVED below from SC_CAPTURES_DIR, the same
#                            setting (system.defaults.screencapture.location)
#                            that points macOS at it, so both hosts follow one
#                            rule -- the row this replaced spelled only the
#                            personal path, and the PR #217 review found 56
#                            renames planned in the work host's live
#                            `[01] Work/[02] Screenshots & Recordings`
#   Downloads, Desktop       inboxes, emptied by their own sweeps and counted
#                            for AGE, not depth
#   (a Mac's own folders)    not rows: SC_FILING_EXEMPT (sc.filing.exempt)
#                            adds them for one Mac, read below the table
#   Personal/Plans           the historical Plans tree, preserved in place
#                            since 2026-10-16 (clouds.md: nothing mutates it)
FILING_EXEMPT='any|*/Claude Conversations
any|*/Artifacts & Reports
any|*/Claude Hive
personal,drive|Personal
personal,drive|Work
personal,drive|Reference Docs
any|QuickShare
personal|Personal/Media & Chats/Messages Backup
personal|Personal/Plans
any|Backups/@SNAPSHOT_HOSTS@
drive|Backups/Git WIP
any|Backups/icloud-photos
any|Backups/avd-photos-cache
any|[90] System
icloud|Custom Apps
drive|Google Meet
drive|Meet Recordings
drive|Shared drives
drive|Colab Notebooks
drive|Google AI Studio
any|Zoom
any|Adobe
any|Downloads
any|Desktop'

# filing_root_medium <root>: icloud or drive. FILING_ROOT_MEDIUM overrides, for
# a scratch root that is neither mount.
filing_root_medium() {
  [ -z "${FILING_ROOT_MEDIUM:-}" ] || { printf '%s' "$FILING_ROOT_MEDIUM"; return 0; }
  case "$1" in
    */com~apple~CloudDocs|*/com~apple~CloudDocs/*|*"/Mobile Documents/"*) printf icloud ;;
    *) printf drive ;;
  esac
}

# _plain_name <folder name>: the name without its "[NN] " prefix.
_plain_name() {
  local n="$1"
  printf '%s' "${n#\[[0-9][0-9]\] }"
}

# _exempt_walk <root> <relative prefix> <remaining components>: print the
# relative path of every folder the components resolve to.
_exempt_walk() {
  local root="$1" prefix="$2" spec="$3" head rest dir name plain
  head="${spec%%/*}"
  if [ "$head" = "$spec" ]; then rest=""; else rest="${spec#*/}"; fi
  while IFS= read -r dir; do
    name="$(basename "$dir")"
    plain="$(_plain_name "$name")"
    case "$head" in
      '*') ;;
      @SNAPSHOT_HOSTS@)
        [ -n "$(/usr/bin/find "$dir" -mindepth 1 -maxdepth 1 -type d \
                  -name '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_*' -print -quit 2>/dev/null)" ] || continue ;;
      *) [ "$plain" = "$head" ] || [ "$name" = "$head" ] || continue ;;
    esac
    if [ -n "$rest" ]; then
      _exempt_walk "$root" "${prefix:+$prefix/}$name" "$rest"
    else
      printf '%s\n' "${prefix:+$prefix/}$name"
    fi
  done < <(/usr/bin/find "$root${prefix:+/$prefix}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort)
}

# filing_exempt_dirs <root> <kind> <medium>: the table, resolved against this
# root's real folders, one relative path per line.
filing_exempt_dirs() {
  local root="$1" tags=" $2 $3 " scope spec t met
  local want
  while IFS='|' read -r scope spec; do
    [ -n "$scope" ] || continue
    met=1
    if [ "$scope" != any ]; then
      IFS=',' read -ra want <<< "$scope"
      for t in "${want[@]}"; do
        case "$tags" in *" $t "*) ;; *) met=0 ;; esac
      done
    fi
    [ "$met" -eq 1 ] || continue
    _exempt_walk "$root" "" "$spec"
  done <<< "$FILING_EXEMPT"
  # The Mac's own folders (sc.filing.exempt, rendered colon separated): the
  # table names the folders this repository knows, and until 2026-12-26 a
  # folder of the owner's that keeps a shape of its own had no way in.
  if [ -n "${SC_FILING_EXEMPT:-}" ]; then
    IFS=':' read -ra want <<< "$SC_FILING_EXEMPT"
    for spec in "${want[@]}"; do
      [ -z "$spec" ] || _exempt_walk "$root" "" "$spec"
    done
  fi
  _exempt_capture_dir "$root"
  _exempt_declared_dirs "$root"
}

# _exempt_declared_dirs <root>: the machine's own folders where this owner
# keeps them (owner.nix `cloud`, 2026-12-26: SC_ICLOUD_SYSTEM and
# SC_CUSTOM_APPS_DIR), when they lie under <root>. The table spares them by
# their default names only; an area the owner called something else would be
# an unfiled folder to renumber, with the age key inside it. Claude's three
# folders too since 2026-12-27: the table's `*/Claude Hive` is one area deep,
# and `claudeFolder` may put them deeper.
_exempt_declared_dirs() {
  local root="$1" d real_root real_d
  real_root="$(cd "$root" 2>/dev/null && pwd -P)" || return 0
  for d in "${SC_ICLOUD_SYSTEM:-}" "${SC_CUSTOM_APPS_DIR:-}" \
           "${SC_ARCHIVE_DIR:-}" "${SC_ARTIFACTS_DIR:-}" "${SC_HIVE_DIR:-}"; do
    [ -n "$d" ] && [ -d "$d" ] || continue
    real_d="$(cd "$d" 2>/dev/null && pwd -P)" || continue
    case "$real_d" in "$real_root"/?*) printf '%s\n' "${real_d#"$real_root"/}" ;; esac
  done
}

# _exempt_capture_dir <root>: the relative path of this host's screen-capture
# folder when it lies under <root>. SC_CAPTURES_DIR (paths.env) first; without
# a paths.env, the live `com.apple.screencapture location` that the same
# setting writes. Compared through real paths, so a root given through a
# symlink still matches.
_exempt_capture_dir() {
  local root="$1" cap real_root real_cap
  cap="${SC_CAPTURES_DIR:-}"
  [ -n "$cap" ] || cap="$(/usr/bin/defaults read com.apple.screencapture location 2>/dev/null)"
  [ -n "$cap" ] && [ -d "$cap" ] || return 0
  real_root="$(cd "$root" 2>/dev/null && pwd -P)" || return 0
  real_cap="$(cd "$cap" 2>/dev/null && pwd -P)" || return 0
  case "$real_cap" in "$real_root"/?*) printf '%s\n' "${real_cap#"$real_root"/}" ;; esac
}

# filing_prune_args <exempt dirs, newline separated>: fills FILING_PRUNE with
# the find expression that skips them. Every path is fnmatch-escaped, because
# find -path is fnmatch and the real folders are called "[01] Work": an
# unescaped "[01]" is a character class that matches nothing here, which would
# silently exempt nothing (the trap the old depth pattern documented).
FILING_PRUNE=()
filing_prune_args() {
  local rel esc
  FILING_PRUNE=()
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    esc="$(printf '%s' "$rel" | /usr/bin/sed 's/[][*?\\]/\\&/g')"
    FILING_PRUNE+=(-o -path "./$esc")
  done <<< "$1"
  [ "${#FILING_PRUNE[@]}" -gt 0 ] || return 0
  FILING_PRUNE=( \( -false "${FILING_PRUNE[@]}" \) -prune -o )
}

# Document packages: a folder on disk, ONE file to Finder and to the owner (a
# Keynote deck, an RTF with attachments, a disk image bundle). Counted as a
# file at its own level and never descended, by the report and by --tidy
# alike: the first draft walked into them, so a deck at Area/Topic/Deck.key was
# zipped as a "level-3 folder" and every file inside one counted as drift.
# The PR #217 review flattened four kinds this list did not name -- a
# .graffle, a .mindnode, a .mlpackage and a Safari .download -- into loose
# data.plist / contents.xml / Manifest.json files, so the list grew, matching
# is case-insensitive (APFS is), and --tidy also asks the system about any
# folder with an extension (_tidy_opaque_dir in lib/filing-tidy.sh): the list
# is what holds for a format whose app is not installed, which is exactly when
# macOS no longer calls a .graffle a package (measured: mdls reports
# public.folder for one on a Mac without OmniGraffle).
FILING_PACKAGE_NAMES='*.rtfd *.key *.pages *.numbers *.textbundle *.scriv *.logicx *.band *.fcpbundle *.imovielibrary *.photoslibrary *.musiclibrary *.tvlibrary *.sparsebundle *.utm *.vmwarevm *.pvm *.bundle *.framework *.plugin *.xcodeproj *.xcworkspace *.xcarchive *.playground *.dSYM *.docset *.graffle *.mindnode *.mlpackage *.mlmodelc *.download *.pkg *.mpkg *.oo3 *.ooutline *.omnioutliner *.appex *.kext *.prefPane *.qlgenerator *.mdimporter *.saver *.component *.vst *.vst3 *.scptd *.wdgt'
filing_is_package() {   # <one path component>
  local n was=0 rc=1
  shopt -q nocasematch && was=1
  shopt -s nocasematch
  for n in $FILING_PACKAGE_NAMES; do
    # shellcheck disable=SC2254
    case "$1" in $n) rc=0; break ;; esac
  done
  [ "$was" -eq 1 ] || shopt -u nocasematch
  return "$rc"
}

# Containers a filing tree should not hold: a tool's own tree, never filing.
# They are REPORTED (and, being folders at level 3 in practice, zipped by the
# depth action) but no longer pruned: pruning them was how 7.2k files of
# dumped project trees went uncounted.
FILING_CONTAINER_NAMES='*.app Payload env venv .venv node_modules __pycache__ .git'

# filing_walk <root>: NUL-separated relative paths of every entry the
# violation report counts, outside the exemptions: a FILE at level 4 or deeper
# (Finder's own .DS_Store/.localized aside), a FOLDER at level 3 or deeper, and
# a container folder wherever it sits. A document package is a FILE: printed
# at level 4 or deeper, never descended (the caller tells it from a folder
# with filing_is_package). Run from INSIDE the root with fixed `./*/*/*`
# patterns, so no path is interpolated into an fnmatch pattern.
# Metadata only: find never opens a file, and an evicted one is not fetched.
filing_walk() {
  local root="$1" conts=() pkgs=() n
  for n in $FILING_CONTAINER_NAMES; do conts+=(-o -name "$n"); done
  for n in $FILING_PACKAGE_NAMES; do pkgs+=(-o -iname "$n"); done
  (cd "$root" 2>/dev/null && /usr/bin/find . -mindepth 1 \
     ${FILING_PRUNE[@]+"${FILING_PRUNE[@]}"} \
     \( -type d \( -false "${pkgs[@]}" \) \( \( -path './*/*/*/*' -print0 \) -o -true \) -prune \) -o \
     \( -type d \( -path './*/*/*' "${conts[@]}" \) -print0 \) -o \
     \( ! -type d -path './*/*/*/*' ! -name .DS_Store ! -name .localized -print0 \) 2>/dev/null)
}
