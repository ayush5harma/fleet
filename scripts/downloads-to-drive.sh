#!/usr/bin/env bash
# ~/Downloads is a LOCAL inbox swept into this host's OWN Google Drive
# (My Drive/Downloads) within seconds, so every download -- Safari, AirDrop,
# `curl -O`, any "Save to Downloads" -- ends up in the cloud with no app
# reconfigured, while every app still writes to a plain local folder. Since
# 2026-09-19 ~/Desktop (both hosts) and, only where iCloud is part of this
# Mac's filing (SC_ICLOUD_FILING, from sc.features.icloudFiling), iCloud's
# Downloads/ are swept into the same folder -- iCloud is shared by both Macs,
# and only a host whose Drive is the owner's own may carry its files into it.
#
# Why an inbox and not a symlink into Drive: sharingd (AirDrop) receives into a
# temp location and hands the file to ~/Downloads, and with that path resolving
# into the File Provider domain the hand-off failed silently (measured
# 2026-09-06); the Dock stack died as a "?" folder too. The reason for the
# hold-back is beside HOLD_RE below. What a reader of THIS file needs at hand:
#
#   - SETTLED, for the inbox (and iCloud Downloads): nothing at or under the
#     item changed -- newest mtime OR ctime of every entry, directories
#     included, so a copy that keeps original mtimes still counts as arriving
#     -- in the last DOWNLOADS_SETTLE seconds (20) and no process has it open. ONE lsof
#     scan per source per pass -- lsof walks every process, so a per-item call
#     would cost seconds each. --sweep re-checks every 5 s for up to
#     DOWNLOADS_SWEEP_WAIT (120); --apply and --activation make one pass.
#   - FINISHED WITH, for a Desktop item, is three tests and DESKTOP_SETTLE is
#     3600 s rather than the 600 s this began with (see below, at the code).
#   - Neither cloud source is WAITED on the way the inbox is: a young item or
#     an online-only stub is a "later" line for the next change or the
#     15-minute tick, so a watcher run on a busy Desktop returns at once.
#   - Nothing is ever OVERWRITTEN (a taken name gets a Finder-style " (2)"),
#     nothing is read that has no local bytes, and the copy is
#     `rsync -aX --remove-source-files` (-X keeps com.apple.quarantine, which
#     plain -a drops), so a failed copy never costs an original.
#   - Drive must be MOUNTED, both the account mount AND its My Drive: writing
#     into an absent File Provider mount leaves a real local dir Drive then
#     refuses to mount over, and a signed-out Drive can leave the account
#     directory behind as a plain local dir.
#   - Every mode that MOVES takes single_flight_lock (scripts/lib/proc.sh).
#
# A TSV manifest of every action lands under ~/.local/state/downloads-to-drive
# (one file per day, newest 10 kept), the credential and stub holds in
# left-in-place.tsv beside it (what `pending` reads); --sweep and --activation
# also log to ~/.cache/system-config/downloads-sweep.log (rotated at 5 MB).
#
# Test overrides: DOWNLOADS_INBOX, DOWNLOADS_DESKTOP_DIR, DOWNLOADS_ICLOUD_DIR,
# DOWNLOADS_ICLOUD_FILING (1 or 0), DOWNLOADS_DRIVE_DIR, DOWNLOADS_MKTEMP (the mktemp binary, to
# prove a failing one stops the pass loudly), and DOWNLOADS_LASTUSED_PROBE (a command
# given one path that prints the last-used epoch, standing in for mdls, which
# a scratch folder outside Spotlight's index cannot exercise).
#
# Usage:
#   downloads-to-drive                 dry run: classify the inbox, print the plan
#   downloads-to-drive --apply         one sweep pass now
#   downloads-to-drive --sweep         the agent's mode: sweep, waiting for
#                                      fresh files to settle; logs, prints nothing
#   downloads-to-drive --activation    restore the inbox shape (a real folder,
#                                      undoing the 2026-09-05 symlink) and make
#                                      one pass; quiet when healthy; never fails
#                                      (what nix-switch runs, as the user)
#   downloads-to-drive --hold REGEX    replace the hold-back pattern (grep -iE)
set -uo pipefail

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/credentials.sh"
unset _LIBDIR

# Nix rsync (3.x) first: /usr/bin/rsync is openrsync, which lacks options used
# here; neither the activation context nor launchd carries the user's PATH.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

sc_load_paths

MODE=dry
# NEVER UPLOADED: Google scans Drive content, and an account can be flagged
# for hosting crack-scene installers. Anything matching this -- by its own
# name, or for a folder by any name inside it -- goes to ~/Downloads.local on
# the same volume instead, and `pending` names that folder after every switch
# until it is empty. `--hold REGEX` replaces the pattern.
HOLD_RE='macked|\[cc\]|_tnt|ediso|_atb_|hacktivate|activation tool|crack|keygen'
SETTLE="${DOWNLOADS_SETTLE:-20}"
# An hour, not the ten minutes this began with (2026-09-19, after the PR #22
# review): a document open in Preview, Pages, Numbers or TextEdit holds NO
# file descriptor, so a document left unsaved for ten minutes looked finished
# to every test in classify_one except the Spotlight one, and that one exists
# only for files Spotlight has seen. An hour is the owner saying they have
# walked away from it; moving a file under an app still editing it fragments
# it into "name (2)" copies in Drive at the next save.
DESKTOP_SETTLE="${DESKTOP_SETTLE:-3600}"
SWEEP_WAIT="${DOWNLOADS_SWEEP_WAIT:-120}"
while [ $# -gt 0 ]; do
  case "$1" in
    --apply)      MODE=apply; shift ;;
    --sweep)      MODE=sweep; shift ;;
    --activation) MODE=activation; shift ;;
    --hold)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "downloads-to-drive: --hold needs a value" >&2; exit 2; }; HOLD_RE="$2"; shift 2 ;;
    -h|--help)    awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "downloads-to-drive: unknown argument '$1' (see --help)" >&2; exit 2 ;;
  esac
done

DL="${DOWNLOADS_INBOX:-$HOME/Downloads}"
DESKTOP="${DOWNLOADS_DESKTOP_DIR:-$HOME/Desktop}"
ICLOUD_DL="${DOWNLOADS_ICLOUD_DIR:-${SC_ICLOUD:+$SC_ICLOUD/Downloads}}"
ICLOUD_FILING="${DOWNLOADS_ICLOUD_FILING:-${SC_ICLOUD_FILING:-0}}"
HOLD="$HOME/Downloads.local"
LOG="$HOME/.cache/system-config/downloads-sweep.log"
# paths.env supplies the DEFAULT; an operator's DOWNLOADS_DRIVE_DIR still wins
# (the same contract as CLAUDE_HIVE_DIR / ARCHIVE_DRIVE_DIR).
DEST="${DOWNLOADS_DRIVE_DIR:-${SC_DOWNLOADS_DIR:-}}"

say() { printf '%s\n' "$*"; }
# One line of record: the log file for the agent and activation (the agent's
# stdout is /dev/null by convention), stdout for a human at the terminal.
log() {
  case "$MODE" in
    sweep|activation)
      log_init "$LOG"
      printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG" ;;
  esac
  [ "$MODE" = sweep ] || say "  $*"
}
# Activation prints only when it did or found something; a healthy switch
# stays unchanged (the pending-setup rule). The agent prints nothing.
quiet() { case "$MODE" in sweep|activation) ;; *) say "$@" ;; esac; }
fail() {
  log "downloads-to-drive: $*"
  case "$MODE" in sweep|activation) exit 0 ;; *) exit 1 ;; esac
}

[ -n "$DEST" ] || fail "SC_DOWNLOADS_DIR is unset (paths.env predates it? re-run nix-switch) -- refusing to guess a Drive"

# The Drive must be MOUNTED. Writing into an absent FileProvider mount leaves
# a real local dir that Drive then refuses to mount over -- the same trap the
# hive, archive and offload scripts guard against. Both the account mount AND
# its My Drive: a signed-out Drive can leave the account directory behind as a
# plain local dir, and testing only that would let mkdir create a real
# "My Drive/Downloads" inside it.
mount="$(printf '%s' "$DEST" | awk -F/ '{print "/"$2"/"$3"/"$4"/"$5"/"$6}')"
[ -d "$mount" ] && [ -d "$(dirname "$DEST")" ] || fail "Drive not mounted at $mount -- the inbox keeps its files until the next run"

# ── One pass at a time ──────────────────────────────────────────────────────
# The switch that installs this runs --activation while home-manager reloads
# the agent, whose RunAtLoad starts a --sweep: reproduced in scratch by the
# 2026-09-19 review, a 400-file folder became "Proj" plus a 353-file
# "Proj (2)", because free_name saw the first rsync's half-built folder.
# A dry run moves nothing and takes no lock, so a human can always look.
LOCK="${DOWNLOADS_LOCK:-$HOME/.cache/system-config/downloads-sweep.lock}"
if [ "$MODE" != dry ]; then
  mkdir -p "$(dirname "$LOCK")" 2>/dev/null
  _lock_note() { log "$*"; }
  single_flight_lock "$LOCK" _lock_note; _lock_rc=$?
  case "$_lock_rc" in
    0) trap 'single_flight_release "$LOCK"' EXIT ;;
    1) log "another pass (pid ${SFL_PID:-?}) is sweeping -- skipping this one; the next change or tick follows up"; exit 0 ;;
    *) log "could not take the single-flight lock $LOCK -- skipping this pass"; exit 0 ;;
  esac
fi

# The Dock's Downloads tile is declared by path (hosts/common/defaults.nix)
# and nix-darwin writes and restarts the Dock BEFORE this runs; act() only
# creates $DEST the first time it moves a file, so on a Mac that has never
# swept one the tile is a "?" folder until then. --activation and --sweep
# create it up front, once the mount is confirmed, so the Dock always has a
# real folder to point at; a dry run never creates anything.
if [ "$MODE" = activation ] || [ "$MODE" = sweep ]; then
  [ -d "$DEST" ] || { mkdir -p "$DEST" 2>/dev/null && log "created $DEST"; }
fi

# ── Manifest ─────────────────────────────────────────────────────────────────
STATE="$HOME/.local/state/downloads-to-drive"
MANIFEST="$STATE/manifest-$(date +%Y%m%d).tsv"
record() {
  [ "$MODE" = dry ] && return 0
  mkdir -p "$STATE" 2>/dev/null
  printf '%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" "$3" >> "$MANIFEST"
}
# One manifest per day, newest 10 kept (a sweep per download would otherwise
# leave one file per AirDrop forever).
# shellcheck disable=SC2012
ls -1t "$STATE"/manifest-*.tsv 2>/dev/null | tail -n +11 | while IFS= read -r stale; do rm -f -- "$stale"; done

# ── The inbox must be a real folder ──────────────────────────────────────────
# The 2026-09-05 conversion left a symlink into the Drive mount; sharingd
# (AirDrop) cannot deliver through it. Undo it: remove the link, recreate the
# folder, give it back the "everyone deny delete" ACL macOS puts on the stock
# home folders.
ensure_inbox() {
  if [ -L "$DL" ]; then
    local cur; cur="$(readlink "$DL")"
    if [ "$MODE" = dry ]; then
      say "downloads-to-drive: ~/Downloads is a symlink to $cur"
      say "  [dry] would restore it as a real folder -- AirDrop (sharingd) cannot deliver through the link; --apply does it"
      return 1
    fi
    rm -f "$DL" && mkdir "$DL" || fail "could not replace the ~/Downloads symlink with a folder"
    touch "$DL/.localized" 2>/dev/null
    chmod +a "group:everyone deny delete" "$DL" 2>/dev/null || true
    record inbox "$DL" "restored as a folder (was a symlink to $cur)"
    log "restored ~/Downloads as a real folder (was a symlink to $cur; AirDrop cannot deliver through a link into the Drive mount)"
  elif [ ! -e "$DL" ]; then
    if [ "$MODE" = dry ]; then say "[dry] ~/Downloads is absent -- would create it"; return 1; fi
    mkdir -p "$DL" && touch "$DL/.localized" || fail "could not create ~/Downloads"
    log "created ~/Downloads"
  elif [ ! -d "$DL" ]; then
    fail "the ~/Downloads entry exists but is not a directory -- leaving it alone"
  fi
  return 0
}

tidy_hold() {   # remove the hold dir once it is empty; report it otherwise
  [ -d "$HOLD" ] || return 0
  if [ -z "$(ls -A "$HOLD" 2>/dev/null)" ]; then
    rmdir "$HOLD" 2>/dev/null && log "removed the empty ~/Downloads.local"
  elif [ "$MODE" != sweep ] && [ "$MODE" != activation ]; then
    # pending-setup owns this reminder after every switch; saying it here too
    # in --activation mode would print it twice per switch.
    n="$(find "$HOLD" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
    say "  ~/Downloads.local holds $n item(s) kept off Drive ($(du -sh "$HOLD" 2>/dev/null | cut -f1)) -- delete or file them"
  fi
}

# ── Settledness ──────────────────────────────────────────────────────────────
# A file is still being written when its newest mtime is fresh or a process
# has it open. One lsof scan per source per pass (lsof walks every process,
# so per-item calls would cost seconds each); a missing lsof means "not busy"
# and the mtime rule alone decides.
BUSY=""
scan_busy() { BUSY="$(lsof -Fn +D "$1" 2>/dev/null | sed -n 's/^n//p')"; }
is_busy() { [ -n "$BUSY" ] && printf '%s\n' "$BUSY" | grep -F -- "$1" >/dev/null; }
# age_of <item>: seconds since anything at or under it last changed. It reads
# tree_change_epoch (mtime OR ctime), not the newest file mtime alone: AirDrop,
# `cp -p` and a Finder copy give each arriving file its ORIGINAL, old mtime,
# and between two files of a folder no descriptor is open, so the mtime rule
# plus lsof called a half-arrived folder settled and moved it half-built
# (measured 2026-10-21 in test/one-scheme/downloads-airdrop.sh). ctime cannot
# be backdated and every new entry sets it.
age_of() { printf '%s' $(( $(date +%s) - $(tree_change_epoch "$1") )); }
# tree_change_epoch <item>: the newest mtime OR ctime of any entry at or
# under it, directories included -- the Desktop's condition (b) and, through
# age_of, the inbox's. Metadata only. A Finder copy keeps each file's original
# mtime but sets its ctime and the containing folder's mtime, so a half-copied
# folder reads as fresh.
tree_change_epoch() {
  local t
  t="$(find "$1" -print0 2>/dev/null | xargs -0 /usr/bin/stat -f '%m %c' 2>/dev/null | tr ' ' '\n' | sort -n | tail -1)"
  printf '%s' "${t:-0}"
}
# last_used_epoch <item>: Spotlight's kMDItemLastUsedDate as epoch seconds,
# or nothing when the item has none (never indexed, or never opened) -- the
# Desktop's condition (c). DOWNLOADS_LASTUSED_PROBE replaces mdls in tests: a
# scratch folder is outside Spotlight's index, so mdls cannot be driven there.
last_used_epoch() {
  if [ -n "${DOWNLOADS_LASTUSED_PROBE:-}" ]; then
    "$DOWNLOADS_LASTUSED_PROBE" "$1" 2>/dev/null
    return 0
  fi
  local v
  v="$(/usr/bin/mdls -raw -name kMDItemLastUsedDate "$1" 2>/dev/null)"
  case "$v" in ""|"(null)") return 0 ;; esac
  /bin/date -j -f '%Y-%m-%d %H:%M:%S %z' "$v" +%s 2>/dev/null
}
# local_bytes <item>: every file at or under it has its bytes on this Mac.
# Metadata only (has_local_bytes, scripts/lib/fs.sh); never a read.
local_bytes() {
  local f
  if [ -d "$1" ]; then
    while IFS= read -r -d '' f; do has_local_bytes "$f" || return 1; done \
      < <(find "$1" -type f -print0 2>/dev/null)
    return 0
  fi
  has_local_bytes "$1"
}

# ── Classify ─────────────────────────────────────────────────────────────────
# One line per entry: <action>\t<reason>\t<path>; buffered so the plan prints
# whole before anything moves. The reason is never empty ("-" for a move):
# `read` collapses consecutive tabs, and an empty column shifted the path.
#
# The plan file is checked, not assumed. On 2026-09-22 an old deployed copy
# logged "line N: : No such file or directory" for every use of an empty
# $PLAN (`: > "$PLAN"`, `done < "$PLAN"`, `grep -c ... "$PLAN"`), moved
# nothing and said nothing. The cause was NOT reproduced: the only mktemp
# failure found is GNU mktemp rejecting the BSD-only `-t <name>`, but the PATH
# export near the top puts /usr/bin ahead of the caller's PATH and no profile
# here has a GNU mktemp. So this does not claim to prevent that run; it makes the next one
# explain itself, with mktemp's own words in the `fail` line, which lands in
# the sweep log for the agent and on the terminal (exit 1) for a human.
MKTEMP="${DOWNLOADS_MKTEMP:-/usr/bin/mktemp}"
_mk="$("$MKTEMP" -t downloads-to-drive 2>&1)"; _mk_rc=$?
if [ "$_mk_rc" -eq 0 ] && [ -f "$_mk" ]; then PLAN="$_mk"
else fail "could not create its plan file: $MKTEMP -t exited $_mk_rc and said '$(printf '%s' "${_mk:-nothing}" | tr '\n' ' ')' -- nothing was swept"
fi
unset _mk _mk_rc
# Replaces the lock's trap, so it releases the lock too (only a moving mode
# holds one).
trap 'rm -f "$PLAN"; [ "$MODE" = dry ] || single_flight_release "$LOCK"' EXIT
plan() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$PLAN"; }

# The sources, one "<label>|<dir>" line each, read at every pass: the inbox
# always, ~/Desktop always, iCloud's Downloads/ only with SC_ICLOUD_FILING. A
# cloud source is resolved through its symlink (~/Desktop IS one) so find
# lists its entries rather than the link.
sources() {
  printf 'Downloads|%s\n' "$DL"
  local d
  if [ -e "$DESKTOP" ]; then
    d="$(cd "$DESKTOP" 2>/dev/null && pwd -P)"
    [ -n "$d" ] && [ "$d" != "$(cd "$DL" 2>/dev/null && pwd -P)" ] && printf 'Desktop|%s\n' "$d"
  fi
  if [ "$ICLOUD_FILING" = 1 ] && [ -n "$ICLOUD_DL" ] && [ -d "$ICLOUD_DL" ]; then
    d="$(cd "$ICLOUD_DL" 2>/dev/null && pwd -P)"
    [ -n "$d" ] && printf 'iCloud Downloads|%s\n' "$d"
  fi
}

# classify_one <label> <item>: one line of the plan. The reason column carries
# the source label for a move, so the plan and the log say where it came from.
# Actions: move, hold, drop, wait (the inbox: re-checked within this sweep),
# later (Desktop too young, or a cloud stub: the next change or tick).
classify_one() {
  local label="$1" item="$2" name inner age
  name="$(basename "$item")"
  case "$label" in
    Downloads)
      case "$name" in .DS_Store|.localized) return 0 ;; esac ;;
    *)
      # Finder state and anything hidden stays where it is; the Desktop's
      # own .localized is what gives it its localised name.
      case "$name" in .*) return 0 ;; esac ;;
  esac
  case "$name" in
    *.download|*.part|*.crdownload)
      if [ "$label" = Downloads ]; then plan wait "in-progress download" "$item"
      else plan later "in-progress download ($label)" "$item"; fi
      return 0 ;;
  esac
  # Credential-looking names stay exactly where they are, from every source
  # (scripts/lib/credentials.sh is the one list, shared with the iCloud
  # mirror). Names only: nothing is opened.
  # A plain file gets both rule kinds; a plain folder only the key-file names,
  # at any depth; a bundle (an app, a VM, a package) none -- it is the
  # vendor's opaque unit and moves or stays whole (lib/credentials.sh).
  if [ -f "$item" ] && [ ! -L "$item" ] && is_credential_top "$item"; then
    plan keep "its name looks like a credential" "$item"; return 0
  fi
  if [ -d "$item" ] && [ ! -L "$item" ] && ! is_bundle "$item"; then
    inner="$(credential_inside "$item")"
    if [ -n "$inner" ]; then plan keep "it holds $inner, whose name looks like a credential" "$item"; return 0; fi
  fi
  if [ -L "$item" ]; then
    if [ -e "$item" ]; then plan hold "symlink (Drive cannot sync a link)" "$item"
    else plan drop "dangling symlink -> $(readlink "$item")" "$item"; fi
    return 0
  fi
  if [ "$label" != Downloads ] && ! local_bytes "$item"; then
    # A stub: ask for it, never read it. brctl is iCloud's; on a Drive
    # source (the work Mac's Desktop) it fails harmlessly and the item stays
    # until something opens it; `pending` names every one.
    [ "$MODE" = dry ] || /usr/bin/brctl download "$item" >/dev/null 2>&1 || true
    plan stub "online-only, not downloaded to this Mac ($label)" "$item"
    return 0
  fi
  if [ "$label" = Desktop ]; then
    # "Finished with", cheapest test first (2026-09-19, after the PR #22
    # review): (b) nothing at or under it changed within DESKTOP_SETTLE --
    # newest mtime OR ctime, because a folder Finder is still copying keeps
    # each file's ORIGINAL mtime and only the new entries' ctime and the
    # folder's own mtime show it is still arriving; then (c) Spotlight's
    # kMDItemLastUsedDate, for the apps that hold no descriptor; then (a) the
    # lsof scan, as for the inbox.
    local now changed used
    now="$(date +%s)"
    changed="$(tree_change_epoch "$item")"
    if [ $((now - changed)) -lt "$DESKTOP_SETTLE" ]; then
      plan later "changed $((now - changed))s ago, at or under it; moves once untouched for ${DESKTOP_SETTLE}s (Desktop)" "$item"; return 0
    fi
    used="$(last_used_epoch "$item")"
    if [ -n "$used" ] && [ $((now - used)) -lt "$DESKTOP_SETTLE" ]; then
      plan later "last opened $((now - used))s ago (Spotlight); moves once unused for ${DESKTOP_SETTLE}s (Desktop)" "$item"; return 0
    fi
    if is_busy "$item"; then
      plan later "open in a running process (Desktop)" "$item"; return 0
    fi
  else
    age="$(age_of "$item")"
    if [ "$age" -lt "$SETTLE" ] || is_busy "$item"; then
      if [ "$label" = Downloads ]; then plan wait "still being written" "$item"
      else plan later "modified ${age}s ago, moves once untouched for ${SETTLE}s ($label)" "$item"; fi
      return 0
    fi
  fi
  if printf '%s' "$name" | grep -qiE "$HOLD_RE"; then
    plan hold "matches the hold-back pattern" "$item"; return 0
  fi
  if [ -d "$item" ]; then
    # Relative names only: the source's own absolute path must not decide it.
    inner="$(cd "$item" 2>/dev/null && find . -print 2>/dev/null | grep -iE "$HOLD_RE" | head -1)"
    if [ -n "$inner" ]; then plan hold "contains $(basename "$inner")" "$item"; return 0; fi
  fi
  plan move "$label" "$item"
}

classify() {
  : > "$PLAN"
  local label dir item
  while IFS='|' read -r label dir; do
    [ -d "$dir" ] || continue
    scan_busy "$dir"
    while IFS= read -r item; do
      classify_one "$label" "$item"
    done < <(find "$dir" -mindepth 1 -maxdepth 1 2>/dev/null | sort)
  done < <(sources)
}

# Finder-style dedupe: "name (2).ext", "name (3).ext", ...
free_name() {
  local name="$1" item="$2" stem ext n=2
  [ -e "$DEST/$name" ] || { printf '%s' "$name"; return; }
  if [ -d "$item" ] || [ "${name%.*}" = "$name" ]; then stem="$name"; ext=""
  else stem="${name%.*}"; ext=".${name##*.}"; fi
  while [ -e "$DEST/$stem ($n)$ext" ]; do n=$((n + 1)); done
  printf '%s' "$stem ($n)$ext"
}

# plan_section <heading> <action pattern> <style> [<reason prefix>]: the
# heading with its count, then one line per entry. One helper rather than six
# copies, because the count and the listing must always grep the SAME pattern.
# Styles: size = the du column the two moving sections show; in-place = also
# names the folder the item stays in; anything else = name and reason.
plan_section() {
  local heading="$1" pat="$2" style="$3" prefix="${4:-}"
  say "$heading ($(grep -cE "$pat" "$PLAN" || true)):"
  grep -E "$pat" "$PLAN" | while IFS=$'\t' read -r _ why p; do
    case "$style" in
      size)     printf '  %8s  %s   (%s%s)\n' "$(du -sh "$p" 2>/dev/null | cut -f1)" "$(basename "$p")" "$prefix" "$why" ;;
      in-place) printf '            %s   (%s%s; in %s)\n' "$(basename "$p")" "$prefix" "$why" "$(dirname "$p")" ;;
      *)        printf '            %s   (%s%s)\n' "$(basename "$p")" "$prefix" "$why" ;;
    esac
  done
  say ""
}

print_plan() {
  say "downloads-to-drive: ~/Downloads (inbox), ~/Desktop$([ "$ICLOUD_FILING" = 1 ] && printf ', iCloud Downloads') -> $DEST"
  [ "$MODE" = apply ] || say "  (dry run -- nothing will be moved; re-run with --apply)"
  say ""
  # The move plan's reason column carries the SOURCE label, hence "from".
  plan_section "To Drive" '^move' size 'from '
  plan_section "Held back in ~/Downloads.local" '^hold' size
  plan_section "Left for the next pass" '^wait' plain
  plan_section "Left for a later pass: the next change or the 15-minute tick" '^later' plain
  plan_section "Left where it is, named by pending" '^(keep|stub)' in-place
  plan_section "Dropped" '^drop' plain
}

# What stays where it is for a human -- credential-looking names and
# online-only stubs -- rewritten after every moving pass, so `pending` names
# each with its folder until it is gone. "<kind>\t<folder>\t<name>\t<why>".
LEFT_IN_PLACE="$STATE/left-in-place.tsv"
write_left_in_place() {
  [ "$MODE" = dry ] && return 0
  mkdir -p "$STATE" 2>/dev/null
  grep -E '^(keep|stub)' "$PLAN" | while IFS=$'\t' read -r action why p; do
    case "$action" in keep) k=credential ;; *) k=online-only ;; esac
    printf '%s\t%s\t%s\t%s\n' "$k" "$(dirname "$p")" "$(basename "$p")" "$why"
  done > "$LEFT_IN_PLACE.tmp" && mv -f "$LEFT_IN_PLACE.tmp" "$LEFT_IN_PLACE"
}

# ── Act ──────────────────────────────────────────────────────────────────────
moved=0; held=0; dropped=0; stuck=0
act() {
  mkdir -p "$DEST" 2>/dev/null || fail "could not create $DEST"
  while IFS=$'\t' read -r action why item; do
    name="$(basename "$item")"
    case "$action" in
      drop)
        rm -f "$item" 2>/dev/null && { record drop "$item" "$why"; dropped=$((dropped + 1)); log "dropped $name ($why)"; }
        ;;
      hold)
        mkdir -p "$HOLD" 2>/dev/null
        to="$HOLD/$name"
        [ -e "$to" ] && to="$HOLD/$name.$(date +%s)"
        if mv "$item" "$to" 2>/dev/null; then
          record hold "$item" "$to	$why"; held=$((held + 1)); log "held back $name -> ~/Downloads.local ($why)"
        else
          log "WARNING: could not move $name to ~/Downloads.local"; stuck=$((stuck + 1))
        fi
        ;;
      move)
        target="$(free_name "$name" "$item")"
        # -X carries com.apple.quarantine (the Nix rsync's -a drops it; measured
        # 2026-10-21, and the Drive mount stores it). A destination that refuses
        # some other xattr fails the copy, so retry once without -X and put the
        # stamps back by hand: openrsync (/usr/bin, no nix-darwin) has no -X at all.
        if [ -d "$item" ]; then
          rsync -aX --remove-source-files "$item/" "$DEST/$target/" 2>/dev/null
          find "$item" -depth -type d -empty -delete 2>/dev/null
        else
          rsync -aX --remove-source-files "$item" "$DEST/$target" 2>/dev/null
        fi
        if [ -e "$item" ]; then
          # What is left still carries its stamp: record the item and, for a
          # folder, everything under it, as "value<TAB>path relative to it".
          stamps=""
          while IFS= read -r -d '' path; do
            q="$(/usr/bin/xattr -p com.apple.quarantine "$path" 2>/dev/null)" || continue
            rel="${path#"$item"}"; rel="${rel#/}"
            stamps+="$q	$rel"$'\n'
          done < <(find "$item" -print0 2>/dev/null)
          if [ -d "$item" ]; then
            rsync -a --remove-source-files "$item/" "$DEST/$target/" 2>/dev/null
            find "$item" -depth -type d -empty -delete 2>/dev/null
          else
            rsync -a --remove-source-files "$item" "$DEST/$target" 2>/dev/null
          fi
          if [ ! -e "$item" ]; then
            log "WARNING: $name moved, but not all extended attributes were kept (the Drive refused some)"
            while IFS=$'\t' read -r q rel; do
              [ -n "$q" ] || continue
              at="$DEST/$target${rel:+/$rel}"
              [ -e "$at" ] && { /usr/bin/xattr -w com.apple.quarantine "$q" "$at" 2>/dev/null || true; }
            done <<< "$stamps"
          fi
        fi
        if [ -e "$item" ]; then
          log "WARNING: $name did not fully copy -- left in $why (the next pass retries)"; stuck=$((stuck + 1))
        else
          record move "$item" "$DEST/$target"; moved=$((moved + 1))
          if [ "$target" = "$name" ]; then log "moved $name ($why) -> Drive Downloads"
          else log "moved $name ($why) -> Drive Downloads as '$target' (name was taken)"; fi
        fi
        ;;
    esac
  done < "$PLAN"
}

# ── Main ─────────────────────────────────────────────────────────────────────
ensure_inbox || { tidy_hold; exit 0; }

case "$MODE" in
  dry)
    classify; print_plan
    say "Then: the downloads-sweep agent moves settled items on every change; --apply makes one pass now."
    tidy_hold
    ;;
  apply|activation)
    classify
    [ "$MODE" = apply ] && print_plan
    act
    write_left_in_place
    waiting="$(grep -c '^wait' "$PLAN" || true)"
    later="$(grep -c '^later' "$PLAN" || true)"
    if [ "$moved$held$dropped$stuck" != "0000" ] || [ "$waiting" -gt 0 ]; then
      log "sweep: $moved moved to Drive, $held held back, $dropped dropped, $stuck stuck, $waiting still settling, $later left for a later pass (the agent follows up)"
    fi
    tidy_hold
    quiet "manifest: $MANIFEST"
    ;;
  sweep)
    deadline=$(( $(date +%s) + SWEEP_WAIT ))
    while :; do
      classify; act; write_left_in_place
      waiting="$(grep -c '^wait' "$PLAN" || true)"
      [ "$waiting" -gt 0 ] || break
      if [ "$(date +%s)" -ge "$deadline" ]; then
        log "$waiting item(s) still settling after ${SWEEP_WAIT}s -- the next change or the 15-minute tick retries"
        break
      fi
      sleep 5
    done
    tidy_hold
    ;;
esac
exit 0
