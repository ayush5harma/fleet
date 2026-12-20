#!/usr/bin/env bash
# html-sidecars: a viewer-link ".txt" beside every .html in this host's own
# Google Drive, not only in the artifacts folder (2026-09-27).
#
#   html-sidecars                     dry run: the sidecars it would write
#   html-sidecars --apply [--quiet]   write them (every nix-switch runs this)
#   html-sidecars --root <dir>        another tree: a test, or one subfolder
#   html-sidecars --undo [--apply]    remove every sidecar this wrote (below)
#
# WHY. Drive does not render an .html -- opening one shows its source or
# downloads it -- so a page is readable only through the Drive HTML Viewer
# (scripts/drive-html-viewer.gs). The SessionEnd hook and artifacts-reconcile
# write "<name>.txt" with that link beside every exported artifact; nothing
# did for the rest of the Drive. Measured 2026-09-27 on the personal Mac: 1,201 .html
# in the personal Drive, 37 of them with a sidecar, all 37 in the artifacts
# folder.
#
# THE LINK is "<viewer>?id=<Drive file id>&s=<signature>" on one line: a
# SIGNED link (2026-09-27; drive-html-viewer.gs "SIGNED LINKS",
# scripts/lib/viewer-sign.sh), which the anonymous viewer serves for that one
# page and nothing else. Without a signing key (an owner-only viewer from
# before) it is the plain "?id=" form. The id is the `com.google.drivefs.item-id#S` extended
# attribute Drive for desktop stamps on every item: metadata, answered for a
# dataless (Stream mode) file too without fetching a byte (measured
# 2026-09-27, eight files in 0.1 s, "compressed,dataless" ones included). An
# ?id= link survives a move or a rename inside Drive, which the ?path= form
# the artifacts use does not -- and the filing proposal of the same day moves
# folders. A file with no id yet (copied in seconds ago, not synced) is left
# for the next run.
#
# WHERE IT NEVER WRITES, matched against every path component the way
# `find -name` matches. Two lists, for two reasons. MACHINE_NAMES are the
# trees the machine writes -- drive-html-viewer.gs hides the same ones in its
# ?view=all picker (MACHINE_NAMES there too), and test/drive-viewer/sidecars.sh
# holds the two lists to the same verdicts. OWNED_NAMES hold pages a human
# does want to open, so the picker SHOWS them, but their sidecars are someone
# else's to write.
#   - hidden folders (.claude, .publish, .git): tool state, never a document
#   - [90] System, and [99] Archive, where drift is meant to end up
#   - the Backups area, the photo caches: never modify a snapshot
#   - Claude Hive (claude-hive links it into ~/.claude, so a stray .txt would
#     land in a Claude memory directory) and Claude Conversations
#   - OWNED: Artifacts & Reports, whose sidecars the hook and
#     artifacts-reconcile write
#   - historical Plans (2026-10-16): Apple Notes is authoritative, so the
#     former Drive working tree is left untouched, including old sidecars
#   - Messages Backup: dated copies plus imessage-exporter's export, 1,057
#     conversation pages that render without their attachments anyway
#   - the inboxes (Downloads, Desktop), swept on age, and the folders
#     Google's and other vendors' apps own
#   - bundles and tool trees (.app, Payload, node_modules, venv, __MACOSX,
#     __pycache__): a file added inside an .app breaks its code signature
#
# NEVER OVERWRITES ANOTHER WRITER'S TEXT. A "<name>.txt" that exists is left
# as it is unless it is exactly one viewer link of this account's own viewer
# for the page beside it -- a sidecar from this script, the hook or
# artifacts-reconcile -- and then only to RELINK it (below). Somebody's own
# notes that share the stem are never touched, and a .txt is read only when
# its bytes are local and it is under 1 KB, so a dataless stub cannot block a
# run. "<name>.html.url.txt", the hook's first sidecar shape (2026-09-01),
# counts as a sidecar too.
#
# RELINK. Once signing is live, every recognised sidecar whose link is not the
# page's current signed link -- a plain ?id=, a ?path=, one signed with a
# rotated key -- is rewritten in place (temp, then rename), in the artifacts
# tree, whose sidecars other writers create: the old links are
# dead the moment the viewer refuses unsigned requests, and a rotated key
# kills every signed one. Idempotent: a sidecar already holding its signed
# link is not rewritten. A sidecar beside a Markdown file is left alone (the
# signed viewer serves no Markdown to anyone it cannot name).
#
# THE GATE. A link is only as private as the deployment it points at. An
# unsigned viewer deployed for "anyone with the link" answers ?path=/<any
# path> and ?id=<any id> for the whole account, up to 10 MB a file (measured
# 2026-09-27: the personal /exec served its index to an anonymous curl, HTTP
# 200), so a sidecar in every folder would copy a read-anything capability
# into every folder that is ever shared. So it writes only when
# drive-viewer-deploy recorded, in ~/.cache/system-config/drive-viewer/, either
# that the deployment is owner-only (<kind>.access = MYSELF) or that it
# PROVED signed links live (<kind>.signing = v1: an unsigned link refused, a
# signed one served). Under signing a sidecar grants its one page, which is
# exactly what a link beside that page is for. Otherwise it writes nothing,
# logs why, and `pending` names the steps. HTML_SIDECARS_ALLOW_SHARED_VIEWER=1
# overrides the gate for one run.
#
# WHY THE SWITCH AND NOT A LAUNCHD AGENT. A launchd agent cannot list the
# Drive mount: lstat succeeds and every read is refused (the hive tar,
# 2026-09-20), and on 2026-09-27 the weekly
# filing-sweep agent reported "0 held" where the same sweep run from a
# terminal held 13. home.activation runs in the terminal that holds Full Disk
# Access, so every nix-switch runs this (the --sidecars drive job,
# hosts/common/home/activation.nix) after artifacts-reconcile.
#
# WHAT IT CANNOT TELL is who owns a folder: DriveFS shows a shortcut to
# someone else's folder inside My Drive as an ordinary directory, and the
# mount carries no owner on disk, so a sidecar could land in a folder shared
# TO this account, which the picker (it lists "'me' in owners") never shows.
# Measured 2026-09-27 in both accounts' DriveFS metadata: the personal
# account has no shortcut and no item it does not own; the work account's 46
# shortcuts inside My Drive are all files, not folders -- and its viewer is
# shared, so the gate keeps this off there anyway.
#
# Every sidecar written is appended to
# ~/.local/state/system-config/html-sidecars/written.tsv (when, sidecar, id).
# `--undo --apply` removes exactly those, and only while each still holds the
# one link it was written with (a file edited since is kept and named); a
# stub whose bytes are not local is kept too rather than read. `pending` names
# the undo when that manifest is non-empty but the viewer is neither recorded
# owner-only nor signing, because the gate stops NEW links and nothing else
# takes the old ones back. A temp file a killed run left beside a page is
# swept by the next run.
# THE OLD HIVE. "[NN] Hive" (no "Claude"), the personal Drive's hive until
# 2026-08-24, still holds a skills-export copy of flake-owned /nix/store files
# (dr-xr-xr-x folders). claude-hive.sh and the owner's layout migration treat it as
# a hive, and it is pruned here as one. Measured 2026-12-01: its two
# skill-creator pages got a sidecar on every switch, because
# the owner's layout migration moved each sidecar into "[NN] Claude Hive" (the page
# itself is left: a copy already exists there) and the next run wrote it again
# ("2 sidecar(s) written" every time); and its read-only index.html could not
# get one at all ("1 FAILED (could not write the file)" every time).
#
# A READ-ONLY FOLDER is not a failure: a page whose folder this user cannot
# write is counted on its own ("in a read-only folder"), named in the log on
# every run and on stdout the first time (STATE_DIR/readonly.seen), so the
# owner acts once and no switch warns for ever.
#
# WHAT THE TIME GOES TO. Reading a sidecar to see whether it already holds the
# current link. Drive's stream mode evicts old sidecars to dataless stubs
# between switches (12 of the artifacts folder's 81 on 2026-12-01), and each
# was re-read through a bounded materialising read: about 1.3 s when Drive
# answers (a cat of a real one), 20 s when it does not, so a run took 32 s,
# 48 s, or passed the switch's 120 s bound and was killed (12:50). Two limits:
# a sidecar verified as the current link is remembered (STATE_DIR/verified.tsv:
# path, mtime, size, page id, a fingerprint of the signing key and viewer) and,
# while mtime and size still match, trusted without a read -- eviction changes
# neither; and the materialising reads share one budget
# (HTML_SIDECARS_BUDGET_SECS, 60), after which the rest are left "not local
# yet" for the next run, which carries on from what is remembered.
# Exit 0 always: a switch never fails on it. Log:
# ~/.cache/system-config/html-sidecars.log.
set -uo pipefail
# BSD find, xattr, stat and mv by absolute path below: home.activation's PATH
# resolves GNU coreutils and findutils first (hosts/common/home/activation.nix).
export PATH="/usr/bin:/bin:/usr/sbin:$PATH"

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/log.sh
. "$_LIBDIR/log.sh"
# shellcheck source=lib/fs.sh
. "$_LIBDIR/fs.sh"
# shellcheck source=lib/viewer-sign.sh
. "$_LIBDIR/viewer-sign.sh"
# shellcheck source=lib/proc.sh
. "$_LIBDIR/proc.sh"
LIBDIR="$_LIBDIR"
unset _LIBDIR

LOG="$HOME/.cache/system-config/html-sidecars.log"
log_init "$LOG"
sc_load_paths

APPLY=0; QUIET=0; UNDO=0; ROOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1; shift ;;
    --quiet) QUIET=1; shift ;;
    --undo)  UNDO=1; shift ;;
    # `shift 2` with one word left fails without shifting, and the loop would
    # spin on "--root" for ever; a following option is not a folder either
    # (2026-12-13), and this script exits 0 on a bad argument, so this one does too.
    --root)  [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { printf 'html-sidecars: --root needs a value\n' >&2; exit 0; }; ROOT="$2"; shift 2 ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) printf 'html-sidecars: unknown argument %s (see --help)\n' "$1" >&2; exit 0 ;;
  esac
done
say() { [ "$QUIET" -eq 1 ] || printf '%s\n' "$*"; }
STATE_DIR="${HTML_SIDECARS_STATE_DIR:-$HOME/.local/state/system-config/html-sidecars}"
MANIFEST="$STATE_DIR/written.tsv"
VERIFIED="$STATE_DIR/verified.tsv"
READONLY_SEEN="$STATE_DIR/readonly.seen"
BUDGET="${HTML_SIDECARS_BUDGET_SECS:-60}"

if [ "$UNDO" -eq 1 ]; then
  if [ ! -s "$MANIFEST" ]; then say "html-sidecars: nothing to undo ($MANIFEST is empty)"; exit 0; fi
  [ "$APPLY" -eq 1 ] || say "  (dry run -- nothing is removed; re-run with --undo --apply)"
  kept="$(mktemp "${TMPDIR:-/tmp}/html-sidecars-undo.XXXXXX")" || exit 0
  gone=0; edited=0; remote=0
  while IFS="$(printf '\t')" read -r when side id; do
    [ -n "$side" ] && [ -e "$side" ] || continue
    if ! has_local_bytes "$side"; then
      remote=$((remote + 1)); printf '%s\t%s\t%s\n' "$when" "$side" "$id" >> "$kept"; continue
    fi
    body="$(cat "$side" 2>/dev/null)"
    case "$body" in
      https://script.google.com/*"/exec?id=$id"|https://script.google.com/*"/exec?id=$id&s="[A-Za-z0-9_-]*)
        say "  remove ${side}"
        if [ "$APPLY" -eq 1 ]; then
          rm -f -- "$side" 2>/dev/null || printf '%s\t%s\t%s\n' "$when" "$side" "$id" >> "$kept"
        else
          printf '%s\t%s\t%s\n' "$when" "$side" "$id" >> "$kept"
        fi
        gone=$((gone + 1)) ;;
      *)
        say "  kept   ${side}  (edited since it was written)"
        edited=$((edited + 1)); printf '%s\t%s\t%s\n' "$when" "$side" "$id" >> "$kept" ;;
    esac
  done < "$MANIFEST"
  if [ "$APPLY" -eq 1 ]; then mv -f "$kept" "$MANIFEST" 2>/dev/null || rm -f "$kept"; else rm -f "$kept"; fi
  if [ "$APPLY" -eq 1 ]; then verb=removed; else verb="to remove"; fi
  summary="html-sidecars: undo: $gone sidecar(s) $verb, $edited edited and kept, $remote not local and kept"
  log "$summary"; printf '%s\n' "$summary"
  exit 0
fi

[ -n "$ROOT" ] || ROOT="${SC_MY_DRIVE:-}"
if [ -z "$ROOT" ]; then
  say "html-sidecars: no --root and no SC_MY_DRIVE in paths.env -- nothing to do"; exit 0
fi
if [ ! -d "$ROOT" ]; then
  # An unmounted Drive is not this configuration's error; one line and on.
  printf 'html-sidecars: %s is not mounted -- skipped\n' "$ROOT"; exit 0
fi

# The account the files belong to decides which viewer can read them: the
# mount a root sits in names it (artifact-url parses the same path the same
# way), and a scratch root takes HTML_SIDECARS_ACCOUNT, else this host's own.
acct="${HTML_SIDECARS_ACCOUNT:-${SC_DRIVE_ACCOUNT:-}}"
_real="$(cd "$ROOT" 2>/dev/null && pwd -P)"
case "$_real" in
  */Library/CloudStorage/GoogleDrive-*/*)
    _rest="${_real#*/Library/CloudStorage/GoogleDrive-}"; acct="${_rest%%/*}" ;;
esac
unset _real _rest
kind="$(sc_account_kind "$acct")"


# The gate (see the header). The stamps are what drive-viewer-deploy writes on
# a VERIFIED deployment; an absent one counts as shared and unsigned, because
# nothing has said otherwise.
STAMP_DIR="${DRIVE_VIEWER_STAMP_DIR:-$HOME/.cache/system-config/drive-viewer}"
access="$(head -n 1 "$STAMP_DIR/$kind.access" 2>/dev/null | tr -d '[:space:]')"
signing="$(head -n 1 "$STAMP_DIR/$kind.signing" 2>/dev/null | tr -d '[:space:]')"
GATED=1
if [ "$access" = MYSELF ] || [ "$signing" = v1 ] || [ "${HTML_SIDECARS_ALLOW_SHARED_VIEWER:-0}" = 1 ]; then
  GATED=0
fi

# MACHINE_NAMES: keep in step with MACHINE_NAMES in drive-html-viewer.gs (see
# the header), except historical Plans (2026-10-16) and the old "[NN] Hive"
# (2026-12-01, see THE OLD HIVE): the viewer may show those pages while this
# writer leaves the trees untouched. The brackets are
# escaped because find matches -name with fnmatch, where a bare "[90]" is a
# character class.
MACHINE_NAMES=(
  '.*'
  '\[90\] System' '\[99\] Archive' '*] Backups'
  '*Claude Hive' '*] Claude Conversations'
  '*] Hive'
  'Plans' '*] Plans' 'Messages Backup' 'icloud-photos' 'avd-photos-cache'
  'Downloads' 'Downloads.local' 'Desktop'
  'Google Meet' 'Meet Recordings' 'Zoom' 'Adobe' 'Colab Notebooks' 'Google AI Studio' 'Shared drives'
  '*.app' '*.framework' '*.bundle' 'Payload' 'env' 'venv' 'node_modules' '__MACOSX' '__pycache__'
)
# OWNED_NAMES: pages the picker shows, whose sidecars another writer creates.
# Walked (so their sidecars can be relinked) but never given a new one. No
# bracket in either, so each works as a find pattern and a case pattern.
OWNED_NAMES=( '*] Artifacts & Reports' )
prune=()
for n in "${MACHINE_NAMES[@]}"; do prune+=(-o -name "$n"); done
in_owned() {   # in_owned <path relative to ROOT>: is any folder on it an OWNED one?
  local d="${1%/*}" c n
  [ "$d" = "$1" ] && return 1
  while :; do
    c="${d##*/}"
    for n in "${OWNED_NAMES[@]}"; do
      # shellcheck disable=SC2254  # the names ARE patterns
      case "$c" in $n) return 0 ;; esac
    done
    [ "$d" = "${d%/*}" ] && return 1
    d="${d%/*}"
  done
}

key=DRIVE_VIEWER_URL_PERSONAL
[ "$kind" = work ] && key=DRIVE_VIEWER_URL_WORK
read -r SIGN_NAME _ <<< "$(viewer_key_names "$kind")"
BASE="" SIGNKEY=""
if [ "$APPLY" -eq 1 ] && [ "$GATED" -eq 0 ]; then
  BASE="${DRIVE_VIEWER_URL:-}"
  SIGNKEY="${DRIVE_VIEWER_SIGNING_KEY_OVERRIDE:-}"
  if [ -z "$BASE" ] || [ -z "$SIGNKEY" ]; then
    # Sourced only here: it decrypts secrets.env.age, which a dry run or a
    # gated run has no business doing.
    # shellcheck disable=SC1091
    [ -f "$LIBDIR/secrets.sh" ] && . "$LIBDIR/secrets.sh"
    if declare -F secrets_get >/dev/null 2>&1; then
      [ -n "$BASE" ] || BASE="$(secrets_get "$key" 2>/dev/null || true)"
      [ -n "$SIGNKEY" ] || SIGNKEY="$(secrets_get "$SIGN_NAME" 2>/dev/null || true)"
    fi
  fi
  # Never a sidecar pointing anywhere else: the shapes a web app's /exec URL
  # has (drive-viewer-deploy stores the first; a Workspace account can also
  # hand out the /a/macros/<domain>/ one).
  [[ "$BASE" =~ ^https://script\.google\.com/(a/macros/[A-Za-z0-9.-]+|macros)/s/[A-Za-z0-9_-]+/exec$ ]] || BASE=""
  viewer_key_ok "$SIGNKEY" || SIGNKEY=""
fi
# What a remembered verification is only good for: this viewer and this key. A
# signature over a constant id is already public in every sidecar, so the
# fingerprint reveals nothing about the key.
FP=""
if [ -n "$BASE" ] && [ -n "$SIGNKEY" ]; then
  FP="$(viewer_signed_url "$BASE" "$SIGNKEY" 0000000000 2>/dev/null | /sbin/md5 -q)"
fi
# An UNSIGNED link is written only where the viewer does not need a
# signature: owner-only, or the one-run override. Under signing alone, no key
# means no link.
UNSIGNED_OK=0
if [ "$access" = MYSELF ] || [ "${HTML_SIDECARS_ALLOW_SHARED_VIEWER:-0}" = 1 ]; then UNSIGNED_OK=1; fi

# link_for <id>: the link a sidecar of this page should hold, or nothing.
link_for() {
  if [ -n "$SIGNKEY" ]; then viewer_signed_url "$BASE" "$SIGNKEY" "$1"
  elif [ "$UNSIGNED_OK" -eq 1 ]; then printf '%s?id=%s' "$BASE" "$1"
  else return 1
  fi
}

# sidecar_stamp <sidecar> <id>: the line verified.tsv holds for a sidecar that
# is known to carry the current link. mtime and size are metadata (a dataless
# stub answers them without a read) and Drive's eviction changes neither.
sidecar_stamp() {
  local ms
  ms="$(/usr/bin/stat -f '%m	%z' "$1" 2>/dev/null)" || return 1
  printf '%s\t%s\t%s\t%s' "$1" "$ms" "$2" "$FP"
}
# remember_verified <sidecar> <id>: carry a verification into the next run.
remember_verified() {
  local line
  [ -n "$FP" ] || return 0
  line="$(sidecar_stamp "$1" "$2")" || return 0
  printf '%s\n' "$line" >> "$VERIFIED.new" 2>/dev/null
}

# relink <sidecar> <page> <id>: rewrite a sidecar that is exactly one viewer
# link of this account's viewer for this page, when it is not already the
# page's current link. Prints "same", "relinked", "foreign", "nokey" (the
# viewer signs and there is no key to sign with), "notlocal" (a dataless stub
# that could not be materialised in time) or "failed".
relink() {
  local side="$1" page="$2" id="$3" body rest want pv dec tmp size cap_rc
  if [ -L "$side" ] || [ ! -f "$side" ]; then printf foreign; return; fi
  if ! has_local_bytes "$side"; then
    # Drive's stream mode can evict an OLD sidecar to a dataless stub (measured
    # 2026-09-27: 29 of the artifacts folder's ?path= links here, dead now that
    # the signed viewer refuses ?path=, relinked only once something else
    # happened to read them). A dataless file's SIZE is known from stat
    # without a read (lib/fs.sh's header), so a small one is worth a BOUNDED
    # materialising read -- one that stands the same chance of updating this
    # sidecar as any already-local one -- rather than "foreign" forever. A
    # symlink, a large file, a multi-line body or a link to another page are
    # still left untouched by the checks below either way.
    size="$(/usr/bin/stat -f %z "$side" 2>/dev/null || echo 9999)"
    [ "$size" -lt 1024 ] 2>/dev/null || { printf foreign; return; }
    # Verified as the current link and unchanged since: nothing to read.
    if [ -n "$FP" ] && grep -qxF -- "$(sidecar_stamp "$side" "$id")" "$VERIFIED" 2>/dev/null; then
      printf same; return
    fi
    [ $((SECONDS - T0)) -lt "$BUDGET" ] || { printf notlocal; return; }
    bounded_capture "${HTML_SIDECARS_MATERIALIZE_SECS:-10}" 1 /dev/null cat "$side"
    cap_rc=$?
    { [ "$cap_rc" -eq 0 ] && has_local_bytes "$side"; } || { printf notlocal; return; }
  fi
  size="$(/usr/bin/stat -f %z "$side" 2>/dev/null || echo 9999)"
  [ "$size" -lt 1024 ] 2>/dev/null || { printf foreign; return; }
  body="$(cat "$side" 2>/dev/null)" || { printf foreign; return; }
  case "$body" in *$'\n'*|'') printf foreign; return ;; esac
  case "$body" in "$BASE?"*) rest="${body#"$BASE?"}" ;; *) printf foreign; return ;; esac
  if [[ "$rest" =~ ^id=([A-Za-z0-9_-]{10,200})(\&s=[A-Za-z0-9_-]{22})?$ ]]; then
    # A link to ANOTHER file is somebody's deliberate pointer, not this
    # page's sidecar.
    [ "${BASH_REMATCH[1]}" = "$id" ] || { printf foreign; return; }
  elif [[ "$rest" =~ ^path=([^[:space:]]+)$ ]]; then
    # The artifacts' ?path= shape, "<folder>%2F<name>" or "<name>": this
    # page's only when its last segment, percent-decoded, is this page's own
    # name (artifact-url encodes with jq's @uri, a hand-made link may not).
    pv="${BASH_REMATCH[1]}"
    printf -v dec '%b' "${pv//%/\\x}"
    [ "${dec##*/}" = "${page##*/}" ] || { printf foreign; return; }
  else
    printf foreign; return
  fi
  want="$(link_for "$id")" || { printf nokey; return; }
  [ "$body" = "$want" ] && { printf same; return; }
  [ "$APPLY" -eq 1 ] || { printf relinked; return; }
  # noclobber: a file or symlink someone planted at the temp name makes the
  # write fail rather than follow it (the security review of 2026-09-27).
  tmp="$(dirname "$side")/.html-sidecars.$$.$RANDOM.tmp"
  if ( set -C; printf '%s\n' "$want" > "$tmp" ) 2>/dev/null && /bin/mv -f "$tmp" "$side" 2>/dev/null; then
    printf relinked
  else
    rm -f "$tmp" 2>/dev/null; printf failed
  fi
}

WROTE=0; HAVE=0; NOID=0; FAILED=0; SEEN=0; RELINKED=0; NOKEY=0; NOTLOCAL=0; NOWRITE=0
T0=$SECONDS
if [ "$APPLY" -eq 1 ] && [ "$GATED" -eq 0 ] && [ -n "$FP" ]; then
  mkdir -p "$STATE_DIR" 2>/dev/null; : > "$VERIFIED.new" 2>/dev/null
fi

say "html-sidecars: $ROOT ($kind account${acct:+ $acct})"
[ "$APPLY" -eq 1 ] || say "  (dry run -- nothing is written; re-run with --apply; relinking is checked only then)"
if [ "$GATED" -eq 1 ]; then
  say "  the $kind viewer is neither recorded owner-only nor proved to sign (access: ${access:-unrecorded}, signing: ${signing:-unrecorded}),"
  say "  so --apply writes nothing; drive-viewer-keys steps names the way to signed links"
fi

while IFS= read -r -d '' rel; do
  rel="${rel#./}"
  f="$ROOT/$rel"
  case "${f##*/}" in
    .html-sidecars.*.tmp)
      # A temp a killed run left beside a page (the name is this script's
      # own, pid and all): gone, and never counted as a page.
      [ "$APPLY" -eq 1 ] && rm -f -- "$f" 2>/dev/null
      continue ;;
  esac
  owned=0; in_owned "$rel" && owned=1
  side="${f%.*}.txt"
  [ -e "$side" ] || [ -L "$side" ] || { [ -e "$f.url.txt" ] && side="$f.url.txt"; }
  if [ -e "$side" ] || [ -L "$side" ]; then
    [ "$owned" -eq 1 ] || { SEEN=$((SEEN + 1)); HAVE=$((HAVE + 1)); }
    # Relink only to SIGNED links: an owner-only viewer without a key serves
    # the old links as it always did, so there is nothing to repair.
    if [ "$APPLY" -eq 1 ] && [ "$GATED" -eq 0 ] && [ -n "$BASE" ] && [ -n "$SIGNKEY" ]; then
      id="$(/usr/bin/xattr -p 'com.google.drivefs.item-id#S' "$f" 2>/dev/null || true)"
      [[ "$id" =~ ^[A-Za-z0-9_-]{10,200}$ ]] || continue
      case "$(relink "$side" "$f" "$id")" in
        relinked) RELINKED=$((RELINKED + 1)); remember_verified "$side" "$id" ;;
        same)     remember_verified "$side" "$id" ;;
        failed)   FAILED=$((FAILED + 1)) ;;
        nokey)    NOKEY=$((NOKEY + 1)) ;;
        notlocal) NOTLOCAL=$((NOTLOCAL + 1)) ;;
      esac
    fi
    continue
  fi
  [ "$owned" -eq 1 ] && continue
  SEEN=$((SEEN + 1))
  id="$(/usr/bin/xattr -p 'com.google.drivefs.item-id#S' "$f" 2>/dev/null || true)"
  [[ "$id" =~ ^[A-Za-z0-9_-]{10,200}$ ]] || { NOID=$((NOID + 1)); continue; }
  if [ "$APPLY" -eq 0 ] || [ "$GATED" -eq 1 ]; then
    say "  [dry] ${side#"$ROOT"/}"
    WROTE=$((WROTE + 1))
    continue
  fi
  if [ -z "$BASE" ]; then FAILED=$((FAILED + 1)); continue; fi
  link="$(link_for "$id")" || { NOKEY=$((NOKEY + 1)); continue; }
  if [ ! -w "${f%/*}" ] || [ ! -x "${f%/*}" ]; then
    NOWRITE=$((NOWRITE + 1))
    log "  read-only folder, no sidecar possible: $rel"
    if ! grep -qxF -- "$rel" "$READONLY_SEEN" 2>/dev/null; then
      mkdir -p "$STATE_DIR" 2>/dev/null && printf '%s\n' "$rel" >> "$READONLY_SEEN" 2>/dev/null
      printf 'html-sidecars: no sidecar for "%s": its folder is read-only here (named once; not a failure)\n' "$rel"
    fi
    continue
  fi
  # Beside the page and renamed into place, so a reader never sees half a
  # link; mv -n exits 0 when it declines, so success is "the temp is gone".
  tmp="$(dirname "$f")/.html-sidecars.$$.$RANDOM.tmp"
  if ( set -C; printf '%s\n' "$link" > "$tmp" ) 2>/dev/null \
     && /bin/mv -n "$tmp" "$side" 2>/dev/null && [ ! -e "$tmp" ]; then
    WROTE=$((WROTE + 1))
    mkdir -p "$STATE_DIR" 2>/dev/null \
      && printf '%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$side" "$id" >> "$MANIFEST" 2>/dev/null
  else
    rm -f "$tmp" 2>/dev/null
    FAILED=$((FAILED + 1))
  fi
done < <(cd "$ROOT" 2>/dev/null && /usr/bin/find . -mindepth 1 \
           \( -type d \( -false "${prune[@]}" \) -prune \) -o \
           \( -type f -name '.html-sidecars.*.tmp' -mmin +1 -print0 \) -o \
           \( -type f ! -name '.*' \( -iname '*.html' -o -iname '*.htm' \) -print0 \) 2>/dev/null)
SIGNKEY=""
[ -f "$VERIFIED.new" ] && { /bin/mv -f "$VERIFIED.new" "$VERIFIED" 2>/dev/null || rm -f "$VERIFIED.new"; }

if [ "$APPLY" -eq 1 ] && [ "$GATED" -eq 0 ]; then verb="written"; else verb="to write"; fi
summary="html-sidecars: $ROOT: $SEEN page(s), $WROTE sidecar(s) $verb, $HAVE already had one, $NOID not synced yet"
[ "$RELINKED" -gt 0 ] && summary="$summary, $RELINKED relinked to signed links"
# The reason names the secret, never its value: the URL is a capability.
[ "$FAILED" -gt 0 ] && [ -z "$BASE" ] && summary="$summary, $FAILED FAILED (no usable viewer URL: $key in secrets.env.age)"
[ "$FAILED" -gt 0 ] && [ -n "$BASE" ] && summary="$summary, $FAILED FAILED (could not write the file)"
[ "$NOWRITE" -gt 0 ] && summary="$summary, $NOWRITE in a read-only folder (no sidecar possible; named in the log)"
[ "$NOKEY" -gt 0 ] && summary="$summary, $NOKEY FAILED (the viewer signs, and $SIGN_NAME is not in secrets.env.age)"
# Not FAILED and not foreign: a dataless stub the bounded read could not
# materialise in time (a wedged provider, or a stub over the size limit's
# neighbourhood) -- counted so a switch can tell "nothing to do" from "a
# sidecar is still waiting on Drive", without treating either as an error.
[ "$NOTLOCAL" -gt 0 ] && summary="$summary, $NOTLOCAL not local yet"
[ "$GATED" -eq 1 ] && [ "$APPLY" -eq 1 ] && summary="$summary (gated: the $kind viewer is neither owner-only nor signing)"
log "$summary"
if [ "$QUIET" -eq 1 ]; then
  # A healthy switch prints nothing: only a change or a failure is news, and
  # the gate is `pending`'s to name.
  if [ "$APPLY" -eq 1 ] && [ "$GATED" -eq 0 ] && { [ "$WROTE" -gt 0 ] || [ "$RELINKED" -gt 0 ] || [ "$FAILED" -gt 0 ] || [ "$NOKEY" -gt 0 ] || [ "$NOTLOCAL" -gt 0 ]; }; then
    printf '%s\n' "$summary"
  fi
else
  printf '%s\n' "$summary"
fi
exit 0
