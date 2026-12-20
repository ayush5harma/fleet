#!/usr/bin/env bash
# git-wip-backup: snapshot into Drive the git work under ~/Github that no remote
# holds -- unpushed branches, stashes, uncommitted changes, untracked files and
# plain folders -- so the Mac can be erased at any time (issue #210).
#
# Usage:
#   git-wip-backup              dry run: print per target and kind what would
#                               be written and why; writes nothing, takes no lock
#   git-wip-backup --apply      one run: write, verify, record, prune
#   git-wip-backup --weekly     the launchd agent's mode: --apply --quiet, then
#                               `erase-readiness --quiet` (which writes the
#                               report `pending` reads)
#   git-wip-backup --quiet      print nothing (everything is in the log)
# Exit 0, except 2 on a usage error and 1 from --apply when any artefact failed
# verification or any repository could not be read.
#
# WHY (issue #210). An erase loses every commit on no remote, every stash,
# every uncommitted change and every untracked file. The ops run of 2026-10-21
# found 31 such artefacts in 20 repos by hand
# (~/.cache/system-config/organise-20261020/git-wip-manifest.tsv); this is that
# run made weekly and repeatable. What counts as "at risk" is
# scripts/lib/git-wip.sh, shared with erase-readiness so the report can never
# call safe what this skipped.
#
# ONE SIDE PER DRIVE (PR #222 review H1). Only targets of this host's own side
# are written: each side's repos into the Drive of a Mac of that side
# (work repos into a work-side Mac's Drive, say), by the GitHub owner of each repo's remotes
# (scripts/lib/git-wip.sh git_wip_side, the owner table in
# hosts/common/sc.nix). The rest are skipped and logged by name, and
# erase-readiness reports what they hold: the other side's repos, and every
# target whose owner is unknown (no remote of a declared owner, remotes on both
# sides, plain folders and the root's own files) unless
# sc.eraseReady.gitSides declares it. Nothing is guessed.
#
# SAFETY CONTRACT. This never pushes, fetches, pulls, prunes, gcs, resets,
# checks out, switches, restores, commits, merges, rebases or cleans, and
# never runs stash push/pop/drop/apply/clear/save. The only git subcommands it
# runs in a repository are rev-parse, for-each-ref, rev-list, stash list,
# diff, ls-files, worktree list, remote (the list, and get-url), bundle verify
# and branch --show-current, all under GIT_OPTIONAL_LOCKS=0 with hooks and fsmonitor off
# and no lazy fetch (scripts/lib/git-wip.sh _gw), so not even an index refresh
# is written. A clean or process filter driver a repository declares can
# still run under `git diff`; none is configured on either Mac. NO REF IS EVER
# WRITTEN IN A USER'S REPOSITORY: a bundle can carry only refs, so stashes are
# bundled from a scratch bare repository in the staging dir that borrows the
# repo's objects through objects/info/alternates (`init --bare`, `update-ref
# refs/backup/git-wip/stash-N` and `bundle create` run there and nowhere
# else), and the staging dir goes on every path out. Until 2026-10-22 the refs
# were made in the user's repo for the length of the bundle, where a
# concurrent `git push --mirror` could publish them and a failed delete left
# them behind. Secret-looking names (scripts/lib/git-wip.sh
# GIT_WIP_DENY_GLOBS, with this Mac's declared credential table, read by
# scripts/lib/credential-files.sh, and the fleet's key-file table in
# scripts/lib/credentials.sh) never reach Drive, in a tar or in the patch;
# they are listed, locally only, in held.tsv and by name in the log. Names
# only: a secret inside an ordinary file's contents is not detected.
#
# MEASURED 2026-10-21 on macOS 27.2 with a throwaway launchd agent whose
# program was /bin/sh, the shape of every agent in hosts/common/home/
# services.nix: from launchd, `ls` of any Drive or iCloud directory fails with
# EPERM and reading a file ANOTHER process wrote fails with EPERM, while
# creating a file, reading back a file the same job created, `rm` and `mkdir`
# all work. Hence the job keeps a LOCAL index of everything it wrote and prunes
# from that (a Drive listing is used only when it works, i.e. from a terminal),
# and it verifies only its own fresh copies, which it can read back.
#
# Each artefact is built in a local staging dir, copied into Drive under a
# hidden name and renamed into place (a same-day rerun replaces it), then
# verified FROM THE DRIVE PATH: its sha256, plus `git bundle verify` (run in
# the source repo, the only place a thin bundle's prerequisites exist) or
# `tar -t`. The read-back is of the Drive client's local copy: "verified"
# means the file Drive will upload is intact, not that the upload has
# finished. Only a verified artefact records its fingerprint, so a failure is
# retried next run and erase-readiness keeps calling it at risk. Anything over
# the per-artefact cap (500 MB) is skipped, listed in the day's manifest and in
# oversize.tsv, and stays at risk. Retention keeps the newest 4 days per target
# and kind, and deletes only names this script writes.
#
# Restore. A branches or stashes bundle is THIN: it needs the commits the
# repo's remote-tracking refs held at the run (the bundle lists them as
# prerequisites). Clone the repo from GitHub first; if a base branch has been
# deleted there since (a squash-merge auto-delete), its commits are still
# under refs/pull/<n>/head when it had a pull request, or fetch the default
# branch and let `git bundle verify` name what is missing.
#
# Files. Drive: yyyymmdd_<target>_<kind>.<bundle|patch|tar.gz> and
# yyyymmdd_git-wip-manifest.tsv in SC_GIT_WIP_DIR. Local state (0700) in
# ~/.local/state/system-config/git-wip: fingerprints.tsv, index.tsv, held.tsv
# (`name relpath`, or `name stash@{n}: relpath` for a stash held back whole),
# history.tsv (`name kind relpath`: secret-looking names in bundled unpushed
# history), oversize.tsv (`day name kind path bytes cap`, read by
# erase-readiness), last-run.tsv, manifests/. Log:
# ~/.cache/system-config/git-wip-backup.log. Every state file is tab-separated
# DATA, read with awk and never sourced.
#
# Overrides (tests): GIT_WIP_ROOT, GIT_WIP_DIR, GIT_WIP_STATE_DIR,
# GIT_WIP_CAP_BYTES, GIT_WIP_KEEP, GIT_WIP_DATE (yyyymmdd), GIT_WIP_GIT (the git
# executable), SC_PATHS_ENV (the role, owner table and declarations come from
# it).
set -uo pipefail

# Resolve scripts/lib/*.sh -- same probe order as scripts/lib/secrets.sh.
SELF_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
_LIBDIR="$SELF_DIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/credentials.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/credential-files.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/git-wip.sh"
unset _LIBDIR

# launchd and activation hand scripts a store-only PATH. BSD tar, shasum and
# stat are named by absolute path below because this order can put GNU first.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
sc_load_paths

# The suite's argv-recording wrapper: the PATH seeded above puts the Nix git
# ahead of anything a caller prepends, so a wrapper on PATH is never reached.
if [ -n "${GIT_WIP_GIT:-}" ]; then git() { "$GIT_WIP_GIT" "$@"; }; fi

TAR=/usr/bin/tar
SHASUM=/usr/bin/shasum
STAT=/usr/bin/stat
READINESS_BOUND=1800   # seconds; erase-readiness walks the same targets
# Only names this script writes; the ops run's merge-state.txt,
# deleted-paths.txt and worktree.tar.gz sit in the same folder and stay.
ART_RE='^[0-9]{8}_.+_((branches|stashes)\.bundle|worktree\.patch|(untracked|dir|loose)\.tar\.gz)$'
MANIFEST_RE='^[0-9]{8}_git-wip-manifest\.tsv$'

usage_error() { printf 'git-wip-backup: %s (see --help)\n' "$1" >&2; exit 2; }

MODE=dry QUIET=0 WEEKLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --apply)   MODE=apply ;;
    --weekly)  MODE=apply; QUIET=1; WEEKLY=1 ;;
    --quiet)   QUIET=1 ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) usage_error "unknown argument '$1'" ;;
  esac
  shift
done

day="${GIT_WIP_DATE:-$(date +%Y%m%d)}"
case "$day" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;; *) usage_error "GIT_WIP_DATE must be yyyymmdd, not '$day'" ;; esac
DEST="$(git_wip_dest)"
ROLE="$(git_wip_role)"
STATE="$(git_wip_state)"
CAP="$(git_wip_cap)"
KEEP="$(git_wip_keep)"
case "$CAP" in ''|*[!0-9]*) usage_error "GIT_WIP_CAP_BYTES must be a byte count, not '$CAP'" ;; esac
case "$KEEP" in ''|*[!0-9]*|0) usage_error "GIT_WIP_KEEP must be a positive count, not '$KEEP'" ;; esac
MANIFEST="${day}_git-wip-manifest.tsv"

# A dry run writes nothing, its log included.
if [ "$MODE" = dry ]; then
  LOG=/dev/null
else
  LOG="$HOME/.cache/system-config/git-wip-backup.log"
  log_init "$LOG"
fi
say()  { [ "$QUIET" -eq 1 ] || printf '%s\n' "$*"; }
tell() { log "$*"; say "$*"; }
warn() { log "$*"; printf 'git-wip-backup: %s\n' "$*" >&2; }

WRITTEN=0 SKIPPED=0 FAILED=0 UNCHANGED=0 MANIFEST_CHANGED=0
NOT_OURS=0 NOT_OURS_UNKNOWN=0 NOT_OURS_NONE=0 HELD=0 HISTORY=0
STG="" LOCKED=0 PLAN_KINDS=""

# Every path out drops the staging dir (the scratch stash repos with it) and
# the lock.
cleanup() {
  if [ -n "$STG" ]; then rm -rf "$STG"; STG=""; fi
  if [ "$LOCKED" -eq 1 ]; then single_flight_release "$STATE/run.lock"; LOCKED=0; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# The weekly agent always refreshes the readiness report, even when this run
# could not write (Drive unmounted is exactly when the report matters most);
# the report's own failure never changes this run's outcome.
readiness() {
  [ "$WEEKLY" -eq 1 ] || return 0
  local er="$SELF_DIR/erase-readiness.sh" rc
  if [ -f "$er" ]; then
    run_bounded "$READINESS_BOUND" "$BASH" "$er" --quiet; rc=$?
  elif command -v erase-readiness >/dev/null 2>&1; then
    run_bounded "$READINESS_BOUND" erase-readiness --quiet; rc=$?
  else
    return 0
  fi
  log "erase-readiness --quiet: exit $rc"
}
finish() { cleanup; readiness; exit "$1"; }

write_last_run() {   # write_last_run <status>
  local f="$STATE/last-run.tsv" tmp
  tmp="$(mktemp "$f.XXXXXX")" || return 1
  printf 'RUN_DATE\t%s\nRUN_EPOCH\t%s\nSTATUS\t%s\nWRITTEN\t%s\nSKIPPED\t%s\nFAILED\t%s\nUNCHANGED\t%s\n' \
    "$day" "$(date +%s)" "$1" "$WRITTEN" "$SKIPPED" "$FAILED" "$UNCHANGED" > "$tmp" && mv -f "$tmp" "$f"
}

sha_of() { "$SHASUM" -a 256 < "$1" 2>/dev/null | cut -d' ' -f1; }
ext_of() { case "$1" in branches|stashes) printf bundle ;; worktree) printf patch ;; *) printf tar.gz ;; esac; }
mb_of()  { awk -v b="$1" 'BEGIN { printf "%.1f", b / 1048576 }'; }

# ── Builders ─────────────────────────────────────────────────────────────────
# Each sets NOTES and returns 0 built (a dry run only describes), 3 over the
# cap (SKIP_BYTES), 4 nothing to write after all, 1 failed (ERR).

build_branches() {   # build_branches <repo> <out>
  local refs=() names="" sha ref
  git_wip_unpushed "$1" > "$STG/unpushed" || { ERR="cannot read: $GW_ERR"; return 1; }
  while read -r sha ref; do
    [ -n "$ref" ] || continue
    refs+=("$ref"); names="$names ${ref#refs/heads/}"
  done < "$STG/unpushed"
  [ "${#refs[@]}" -gt 0 ] || return 4
  NOTES="${#refs[@]} branches:$names"
  # A remote but no remote-tracking ref: nothing to exclude, so the bundle is
  # the whole history, every run a branch moves (review round 2, M5).
  _gw_no_upstream "$1" && NOTES="$NOTES (no remote-tracking ref to compare against: the whole history)"
  [ "$MODE" = dry ] && return 0
  _gw "$1" bundle create "$2" "${refs[@]}" --not --remotes >/dev/null 2>"$STG/err" \
    || { ERR="git bundle create: $(head -1 "$STG/err")"; return 1; }
}

build_stashes() {   # build_stashes <repo> <out>
  local shas=() nums=() refs=() n sha i rc common scratch held
  # Only the stashes git_wip_stashes clears: one carrying a secret-looking
  # name is left out whole and named in held.tsv (review round 2, M2). Each
  # keeps its own number, so stash-N is still stash@{N}.
  held="$STG/held.stash"; : > "$held"
  GIT_WIP_HELD="$held" git_wip_stashes "$1" > "$STG/stashes" || { ERR="cannot read: $GW_ERR"; return 1; }
  while read -r n sha; do [ -n "$sha" ] && { nums+=("$n"); shas+=("$sha"); }; done < "$STG/stashes"
  [ "${#shas[@]}" -gt 0 ] || return 4
  NOTES="${#shas[@]} stashes as refs/backup/git-wip/stash-N, N as in stash@{N} (restore: git fetch <bundle> 'refs/backup/git-wip/*:refs/backup/git-wip/*', then git stash store -m <subject> <sha>)"
  [ -s "$held" ] && NOTES="$NOTES; held back for secret-looking files: $(cut -d: -f1 "$held" | LC_ALL=C sort -u | paste -sd, - | sed 's/,/, /g')"
  [ "$MODE" = dry ] && return 0
  # The scratch repository (see SAFETY CONTRACT): it reads the repo's objects
  # through alternates and holds the only refs this script ever writes. The
  # bundle stays thin by excluding the repo's remote-tracking tips, read from
  # the repo and passed on stdin.
  common="$(cd "$1" 2>/dev/null && cd "$(_gw "$1" rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)" \
    || { ERR="cannot resolve the git directory"; return 1; }
  scratch="$STG/stash-repo.$$"
  rm -rf "$scratch"
  if ! _gw "$STG" init -q --bare "$scratch" >/dev/null 2>"$STG/err"; then
    ERR="git init --bare (scratch): $(head -1 "$STG/err")"; return 1
  fi
  printf '%s/objects\n' "$common" > "$scratch/objects/info/alternates"
  for i in "${!shas[@]}"; do
    n="${nums[$i]}"
    if ! _gw "$scratch" update-ref "refs/backup/git-wip/stash-$n" "${shas[$i]}" 2>/dev/null; then
      rm -rf "$scratch"; ERR="could not create refs/backup/git-wip/stash-$n in the scratch repo"; return 1
    fi
    refs+=("refs/backup/git-wip/stash-$n")
  done
  { printf '%s\n' "${refs[@]}"
    _gw "$1" for-each-ref --format='^%(objectname)' refs/remotes 2>/dev/null
  } | _gw "$scratch" bundle create "$2" --stdin >/dev/null 2>"$STG/err"; rc=$?
  rm -rf "$scratch"
  [ "$rc" -eq 0 ] || { ERR="git bundle create: $(head -1 "$STG/err")"; return 1; }
}

build_worktree() {   # build_worktree <worktree> <out>
  local short branch merge
  short="$(_gw "$1" rev-parse -q --verify --short HEAD 2>/dev/null)"
  branch="$(_gw "$1" branch --show-current 2>/dev/null)"
  [ -n "$branch" ] || branch="(detached)"
  if [ -n "$short" ]; then
    NOTES="git diff --binary HEAD (staged+unstaged) at $short on $branch"
  else
    NOTES="git diff --binary --cached (staged) on unborn $branch"
  fi
  if merge="$(_gw "$1" rev-parse -q --verify --short MERGE_HEAD 2>/dev/null)"; then
    NOTES="$NOTES; mid-merge: MERGE_HEAD $merge (conflict markers as in the worktree)"
  fi
  [ "$MODE" = dry ] && return 0
  # git_wip_diff: the same bytes the fingerprint hashed, credential files out.
  git_wip_diff "$1" > "$2" 2>"$STG/err" || { ERR="git diff: $(head -1 "$STG/err")"; return 1; }
  [ -s "$2" ] || return 4
}

build_tar() {   # build_tar <dir> <kind> <out>
  local list="$STG/list" held="$STG/held.build" n nheld bytes rc
  : > "$held"
  case "$2" in
    untracked) GIT_WIP_HELD="$held" git_wip_untracked_list "$1" > "$list" ;;
    loose)     GIT_WIP_HELD="$held" git_wip_loose_list "$1" > "$list" ;;
    *)         GIT_WIP_HELD="$held" git_wip_dir_list "$1" > "$list" ;;
  esac
  rc=$?
  [ "$rc" -eq 0 ] || { ERR="cannot read: $GW_ERR"; return 1; }
  n="$(tr -cd '\000' < "$list" | wc -c | tr -d ' ')"
  nheld="$(grep -c . "$held")"
  [ "$n" -gt 0 ] || return 4
  NOTES="$n files"
  [ "$nheld" -gt 0 ] && NOTES="$NOTES; $nheld credential-looking name(s) kept off Drive"
  # Summed before tarring: an oversize tree costs one batched stat, not a tar.
  # "--" and a checked status, as in _gw_stat_list: a file named "-C" made
  # stat fail and the sum read 0, under any cap (review round 2, M4).
  if ! (cd "$1" && /usr/bin/xargs -0 "$STAT" -f %z -- < "$list") > "$STG/sizes" 2>/dev/null; then
    ERR="cannot read: stat failed (a file vanished or cannot be read)"; return 1
  fi
  bytes="$(awk '{ s += $1 } END { printf "%.0f", s }' "$STG/sizes")"
  if [ "$bytes" -gt "$CAP" ]; then SKIP_BYTES="$bytes"; return 3; fi
  [ "$MODE" = dry ] && return 0
  # -n: exactly the filtered list, never a directory's whole subtree.
  COPYFILE_DISABLE=1 "$TAR" --no-mac-metadata --no-xattrs -czf "$3" -n -C "$1" --null -T "$list" 2>"$STG/err" \
    || { ERR="tar: $(head -1 "$STG/err")"; return 1; }
}

# ── Recording ────────────────────────────────────────────────────────────────

add_row() {   # add_row <repo> <kind> <file> <bytes> <sha256> <verify> <notes>
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$STG/rows"
}

index_put() {   # index_put <file> <name> <kind> <bytes> <sha256>
  local f="$STATE/index.tsv" tmp
  tmp="$(mktemp "$f.XXXXXX")" || return 1
  { [ -f "$f" ] && awk -F'\t' -v x="$1" '$4 != x' "$f"
    printf '%s\t%s\t%s\t%s\t%s\t%s\tOK\n' "$day" "$2" "$3" "$1" "$4" "$5"; } > "$tmp" && mv -f "$tmp" "$f"
}

index_drop_list() {   # index_drop_list <file-with-names>
  local f="$STATE/index.tsv" tmp
  [ -f "$f" ] || return 0
  tmp="$(mktemp "$f.XXXXXX")" || return 1
  awk -F'\t' -v pf="$1" 'BEGIN { while ((getline l < pf) > 0) p[l] = 1 } !($4 in p)' "$f" > "$tmp" && mv -f "$tmp" "$f"
}

record_skip() {   # record_skip <name> <kind> <path> <file> <bytes>
  local reason
  reason="SKIPPED: $(mb_of "$5") MB over the $(mb_of "$CAP") MB cap"
  SKIPPED=$((SKIPPED + 1))
  if [ "$MODE" = dry ]; then say "  $1 $2: $reason ($NOTES)"; return 0; fi
  add_row "$1" "$2" "$4" "$5" - "$reason" "$NOTES"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$day" "$1" "$2" "$3" "$5" "$CAP" >> "$STG/oversize.new"
  log "$1 $2: $reason"
}

# publish <staged> <file> <sha256>: into DEST under a hidden name, renamed into
# place, then read back from DEST. Prints the reason on failure and returns 1
# when nothing in DEST was replaced (the copy or the rename failed: a good
# same-day file of that name is still there), 2 when the bad copy is in place.
publish() {
  local tmp="$DEST/.$2.partial.$$" got
  printf '%s\n' "$tmp" >> "$STATE/partials"
  if ! /bin/cp "$1" "$tmp" 2>/dev/null; then rm -f "$tmp"; echo "copy into Drive failed"; return 1; fi
  if ! /bin/mv -f "$tmp" "$DEST/$2" 2>/dev/null; then rm -f "$tmp"; echo "rename into place failed"; return 1; fi
  got="$(sha_of "$DEST/$2")"
  [ "$got" = "$3" ] || { echo "sha256 read back from Drive is ${got:-unreadable}"; return 2; }
}

publish_verify() {   # publish_verify <name> <path> <kind> <file> <staged> <bytes> <fingerprint>
  local sha reason="" prc
  sha="$(sha_of "$5")"
  reason="$(publish "$5" "$4" "$sha")"; prc=$?
  if [ "$prc" -eq 0 ]; then
    case "$3" in
      branches|stashes)    _gw "$2" bundle verify "$DEST/$4" >/dev/null 2>&1 || reason="git bundle verify failed" ;;
      untracked|dir|loose) "$TAR" -tzf "$DEST/$4" >/dev/null 2>&1 || reason="tar -t failed" ;;
    esac
  fi
  if [ -z "$reason" ]; then
    git_wip_record "$1" "$3" "$7" "$day"
    index_put "$4" "$1" "$3" "$6" "$sha"
    add_row "$1" "$3" "$4" "$6" "$sha" OK "$NOTES"
    WRITTEN=$((WRITTEN + 1))
    log "$1 $3: wrote $4 ($6 bytes, verified from Drive)"
    return 0
  fi
  # A bad copy in place is worse than none, and it has replaced a same-day
  # verified snapshot the recorded fingerprint may point at: drop it and mark
  # that kind unverified so it stays at risk until a copy verifies. A copy or
  # rename that failed replaced nothing, and whatever was there stays.
  if [ "$prc" -ne 1 ]; then
    rm -f "$DEST/$4"
    printf '%s\n' "$4" > "$STG/dropped"; index_drop_list "$STG/dropped"
    if [ "$(git_wip_recorded_date "$1" "$3")" = "$day" ] && [ "$(git_wip_recorded "$1" "$3")" != - ]; then
      git_wip_record "$1" "$3" unverified "$day"
    fi
  fi
  add_row "$1" "$3" "$4" "$6" "$sha" "FAILED: $reason" "$NOTES"
  FAILED=$((FAILED + 1))
  warn "$1 $3: FAILED: $reason"
}

# ── One (target, kind) ───────────────────────────────────────────────────────

# history_check <name> <kind> <path>: the secret-looking names in the
# unpushed commits a branches or stashes bundle carries, every run, into
# history.tsv (`name kind path`), the log and a dry run's screen. They stay in
# the bundle: it is the owner's history, as a push to that side's GitHub
# would carry it. Never silently (review round 2, M2): the owner learns the
# file is in Drive and can rewrite the branch before it is ever pushed. 1 when
# the history could not be read (a FAILED row; nothing is written then).
history_check() {
  local revs=() n sha f
  case "$2" in
    branches) revs=(--branches) ;;
    stashes)
      GIT_WIP_HELD='' git_wip_stashes "$3" > "$STG/hist.stashes" 2>/dev/null || { fail_read "$1" "$2" "$3" "$GW_ERR"; return 1; }
      while read -r n sha; do [ -n "$sha" ] && revs+=("$sha"); done < "$STG/hist.stashes"
      [ "${#revs[@]}" -gt 0 ] || return 0 ;;
  esac
  git_wip_history_secrets "$3" "${revs[@]}" > "$STG/hist" || { fail_read "$1" "$2" "$3" "$GW_ERR"; return 1; }
  [ -s "$STG/hist" ] || return 0
  while IFS= read -r f; do printf '%s\t%s\t%s\n' "$1" "$2" "$f"; done < "$STG/hist" >> "$STG/history.new"
  HISTORY=$((HISTORY + $(grep -c . "$STG/hist")))
  f="$(paste -sd, - < "$STG/hist" | sed 's/,/, /g')"
  log "$1 $2: WARNING: unpushed history holds secret-looking file(s), bundled into Drive (the owner's history; rewrite the branch before pushing if they are secrets): $f"
  [ "$MODE" = dry ] && say "  $1 $2: WARNING: unpushed history holds secret-looking file(s), bundled: $f"
  return 0
}

# fail_read <name> <kind> <path> <reason>: a target or kind that could not be
# read is a FAILED row (review round 2, M4): counted, in the log and the
# manifest, never recorded, so erase-readiness keeps naming it as "cannot
# read" until a run can.
fail_read() {
  FAILED=$((FAILED + 1))
  if [ "$MODE" = dry ]; then say "  $1 $2: FAILED: cannot read ($4) -- cannot verify, check by hand"; return 0; fi
  add_row "$1" "$2" - 0 - "FAILED: cannot read: $4" "$3"
  warn "$1 $2: FAILED: cannot read ($4) -- cannot verify, check by hand ($3)"
}

process_change() {   # process_change <name> <type> <path> <kind> <fingerprint> <why>
  local name="$1" path="$3" kind="$4" file out rc bytes
  file="${day}_$(git_wip_safe_name "$name")_${kind}.$(ext_of "$kind")"
  out="$STG/$file"
  NOTES="" ERR="" SKIP_BYTES=0
  case "$kind" in
    branches)      build_branches "$path" "$out" ;;
    stashes)       build_stashes "$path" "$out" ;;
    worktree)      build_worktree "$path" "$out" ;;
    untracked|dir|loose) build_tar "$path" "$kind" "$out" ;;
    *)             return 0 ;;
  esac
  rc=$?
  case "$rc" in
    0) ;;
    3) record_skip "$name" "$kind" "$path" "$file" "$SKIP_BYTES"; return 0 ;;
    4) log "$name $kind: nothing left to write by the time it was built -- retried next run"; return 0 ;;
    *) if [ "$MODE" = dry ]; then say "  $name $kind: cannot build: $ERR"; return 0; fi
       add_row "$name" "$kind" "$file" 0 - "FAILED: $ERR" "$NOTES"
       FAILED=$((FAILED + 1)); warn "$name $kind: FAILED: $ERR"; return 0 ;;
  esac
  if [ "$MODE" = dry ]; then
    PLAN_KINDS="$PLAN_KINDS $kind"
    say "  would write $file -- $6: $NOTES"
    return 0
  fi
  bytes="$("$STAT" -f %z "$out")"
  if [ "$bytes" -gt "$CAP" ]; then rm -f "$out"; record_skip "$name" "$kind" "$path" "$file" "$bytes"; return 0; fi
  publish_verify "$name" "$path" "$kind" "$file" "$out" "$bytes" "$5"
  rm -f "$out"
}

process_kind() {   # process_kind <name> <type> <path> <kind>
  local name="$1" kind="$4" cur rec rday why held="$STG/held.fp" n_held line
  : > "$held"
  cur="$(GIT_WIP_HELD="$held" git_wip_fingerprint "$2" "$3" "$kind")"
  # Every target is visited every run, so held.tsv is rebuilt whole. The log
  # gets the count and the names, never a byte of the files.
  if [ -s "$held" ]; then
    awk -v n="$name" '{ print n "\t" $0 }' "$held" >> "$STG/held.new"
    n_held="$(grep -c . "$held")"; HELD=$((HELD + n_held))
    if [ "$kind" = stashes ]; then
      while IFS= read -r line; do
        log "${line%%:*} in $name not backed up: holds secret-looking ${line#*: }"
        [ "$MODE" = dry ] && say "  ${line%%:*} in $name not backed up: holds secret-looking ${line#*: }"
      done < "$held"
    else
      log "$name $kind: held $n_held secret-looking file(s) off Drive: $(LC_ALL=C sort -u "$held" | paste -sd, - | sed 's/,/, /g')"
    fi
  fi
  case "$cur" in '!'*) fail_read "$name" "$kind" "$3" "${cur#!}"; return 0 ;; esac
  case "$kind" in branches|stashes) [ "$cur" = - ] || history_check "$name" "$kind" "$3" || return 0 ;; esac
  rec="$(git_wip_recorded "$name" "$kind")"
  if [ "$cur" = "$rec" ]; then UNCHANGED=$((UNCHANGED + 1)); return 0; fi
  if [ "$cur" = - ]; then
    UNCHANGED=$((UNCHANGED + 1))
    if [ "$MODE" = dry ]; then say "  $name $kind: nothing at risk any more (--apply records that)"; return 0; fi
    git_wip_record "$name" "$kind" - "$day"
    log "$name $kind: nothing at risk any more -- recorded"
    return 0
  fi
  rday="$(git_wip_recorded_date "$name" "$kind")"
  if [ -n "$rday" ] && [ "$rec" != - ]; then why="changed since $rday"; else why="never snapshotted"; fi
  process_change "$name" "$2" "$3" "$kind" "$cur" "$why"
}

# ── Manifest and retention ───────────────────────────────────────────────────

# The local copy is the source of truth: a second run the same day replaces
# the rows of the (repo, kind) pairs it touched and keeps the rest. Rows are
# sorted so an unchanged day compares equal and Drive is left alone.
publish_manifest() {
  [ -s "$STG/rows" ] || return 0
  local dir="$STATE/manifests" new="$STG/manifest.new" local_f sha reason prc
  mkdir -p "$dir"; local_f="$dir/$MANIFEST"
  {
    printf 'repo\tkind\tfile\tbytes\tsha256\tverify\tnotes\n'
    {
      [ -f "$local_f" ] && awk -F'\t' -v rf="$STG/rows" \
        'BEGIN { while ((getline l < rf) > 0) { split(l, a, "\t"); k[a[1] "\t" a[2]] = 1 } }
         FNR > 1 && !(($1 "\t" $2) in k)' "$local_f"
      cat "$STG/rows"
    } | LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k2,2
  } > "$new"
  if [ -f "$local_f" ] && cmp -s "$new" "$local_f" && [ -f "$DEST/$MANIFEST" ]; then return 0; fi
  mv -f "$new" "$local_f"
  MANIFEST_CHANGED=1
  sha="$(sha_of "$local_f")"
  reason="$(publish "$local_f" "$MANIFEST" "$sha")"; prc=$?
  if [ "$prc" -eq 0 ]; then
    log "manifest $MANIFEST published and verified from Drive"
  else
    # Only a bad copy in place goes; the next run republishes, since the local
    # copy is then newer than what Drive holds (or Drive holds none).
    [ "$prc" -eq 2 ] && rm -f "$DEST/$MANIFEST"
    FAILED=$((FAILED + 1))
    warn "manifest $MANIFEST: FAILED: $reason"
  fi
}

# prune_list <candidates>: the names of days past the newest KEEP per target
# AND KIND -- <target>_<kind>, the middle of yyyymmdd_<target>_<kind>.<ext>.
# Per kind, because a target's kinds change on their own clocks: grouped by
# target alone, four weekly patches of a busy worktree pruned the one stash
# bundle written a month earlier, whose recorded fingerprint still matched,
# so it was never rewritten and the report called it safe (review of
# 2026-10-22). The newest artefact of every kind is therefore always kept.
prune_list() {
  grep -E "$ART_RE" "$1" | LC_ALL=C sort -u \
    | awk '{ d = substr($0, 1, 8); r = substr($0, 10); sub(/\.(bundle|patch|tar\.gz)$/, "", r)
             print r "\t" d "\t" $0 }' \
    | LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k2,2r \
    | awk -F'\t' -v keep="$KEEP" '{ if ($1 != t) { t = $1; nd = 0; last = "" }
                                    if ($2 != last) { nd++; last = $2 }
                                    if (nd > keep) print $3 }'
}

retention() {
  local idx="$STATE/index.tsv" cands="$STG/cands" listing="$STG/listing" prune="$STG/prune"
  local kept="$STG/kept" f d mdays
  : > "$cands"; : > "$listing"
  [ -f "$idx" ] && awk -F'\t' '{ print $4 }' "$idx" >> "$cands"
  if /bin/ls -1 "$DEST" > "$listing" 2>/dev/null; then
    cat "$listing" >> "$cands"
  else
    : > "$listing"
    log "retention: Drive refused the listing (the launchd TCC wall) -- pruning from the local index alone"
  fi
  prune_list "$cands" > "$prune"
  while IFS= read -r f; do
    case "$f" in ''|*/*) continue ;; esac
    rm -f "$DEST/$f" && log "retention: removed $f (older than the newest $KEEP days of its target)"
  done < "$prune"
  [ -s "$prune" ] && index_drop_list "$prune"
  # A day's manifest goes once nothing of that day is left beside it; today's
  # stays, since it may hold only skips.
  { [ -f "$idx" ] && awk -F'\t' '{ print $4 }' "$idx"
    awk -v pf="$prune" 'BEGIN { while ((getline l < pf) > 0) p[l] = 1 } !($0 in p)' "$listing"
  } | grep -vE "$MANIFEST_RE" > "$kept"
  mdays="$( { /bin/ls -1 "$STATE/manifests" 2>/dev/null; cat "$listing"; } | grep -E "$MANIFEST_RE" | cut -c1-8 | LC_ALL=C sort -u)"
  for d in $mdays; do
    [ "$d" = "$day" ] && continue
    grep -q "^${d}_" "$kept" && continue
    rm -f "$DEST/${d}_git-wip-manifest.tsv" "$STATE/manifests/${d}_git-wip-manifest.tsv"
    log "retention: removed ${d}_git-wip-manifest.tsv (no snapshot of that day is kept)"
  done
}

# ── Run ──────────────────────────────────────────────────────────────────────

lock_or_skip() {
  local rc
  _lock_note() { log "$*"; }
  single_flight_lock "$STATE/run.lock" _lock_note; rc=$?
  case "$rc" in
    0) LOCKED=1 ;;
    1) tell "another run (pid ${SFL_PID:-?}) is in progress -- skipping"; finish 0 ;;
    *) tell "could not take the lock $STATE/run.lock -- skipping"; finish 0 ;;
  esac
}

# Drive must be MOUNTED: creating the folder in an absent File Provider mount
# leaves a real local directory that Drive then refuses to mount over. Only
# the paths.env default is judged by SC_MY_DRIVE; an explicit GIT_WIP_DIR is
# the caller's own choice.
dest_guard() {
  if [ -z "$DEST" ]; then
    if [ "$MODE" = dry ]; then say "git-wip-backup: no destination declared (SC_GIT_WIP_DIR in paths.env, or GIT_WIP_DIR) -- planning only"; return 0; fi
    tell "no destination declared (SC_GIT_WIP_DIR in paths.env, or GIT_WIP_DIR) -- nothing written"
    write_last_run no-dest; finish 0
  fi
  if [ -z "${GIT_WIP_DIR:-}" ] && [ -n "${SC_MY_DRIVE:-}" ] && [ ! -d "$SC_MY_DRIVE" ]; then
    if [ "$MODE" = dry ]; then say "git-wip-backup: Drive is not mounted at $SC_MY_DRIVE -- an --apply run now would write nothing"; return 0; fi
    tell "Drive is not mounted at $SC_MY_DRIVE -- nothing written (the next run retries)"
    write_last_run unmounted; finish 0
  fi
  # Without the role nothing can be judged ours (see ONE SIDE PER DRIVE). Any
  # label is a role; which repositories are its own is the owner table's to
  # say (until 2026-12-03 only `work` and `personal` passed here, so a Mac of
  # another label was told its role was not declared and wrote nothing).
  # git_wip_role answers nothing for a role that cannot name a side (one of
  # the snapshot's own answers, or not a label): that is no role either, and
  # said apart so a hand-edited paths.env is not told its role is missing.
  if [ -z "$ROLE" ]; then
    local norole="this host's role is not declared (SC_ROLE in paths.env)"
    [ -z "${SC_ROLE:-}" ] || norole="this host's role cannot name a side (SC_ROLE in paths.env is one of the snapshot's own answers, or not a label)"
    if [ "$MODE" = dry ]; then say "git-wip-backup: $norole -- no target can be judged its own"; return 0; fi
    tell "$norole -- nothing written"
    write_last_run no-role; finish 0
  fi
  # A paths.env older than SC_GIT_OWNERS names no owner of any side, so every
  # repository would read "owner unknown" and be skipped one by one. An empty
  # table is a tree that declares no side and is not this case.
  if [ -z "${SC_GIT_OWNERS+set}" ]; then
    if [ "$MODE" = dry ]; then say "git-wip-backup: paths.env carries no owner table (SC_GIT_OWNERS; the file is older than this script: switch first) -- no target can be judged its own"; return 0; fi
    tell "paths.env carries no owner table (SC_GIT_OWNERS; the file is older than this script: switch first) -- nothing written"
    write_last_run no-owners; finish 0
  fi
  # The deny list takes the names of this Mac's declared credentials from its
  # credential table (lib/credential-files.sh). Without a readable one the
  # list would be short of them, and a tar could carry one into the Drive.
  if [ "${CRED_TABLE_STATE:-absent}" != ok ]; then
    if [ "$MODE" = dry ]; then say "git-wip-backup: ${CRED_TABLE_WHY:-no credential table} -- the deny list would be short of the declared credentials (switch first)"; return 0; fi
    tell "${CRED_TABLE_WHY:-no credential table} -- nothing written: the deny list would be short of the declared credentials (switch first)"
    write_last_run no-cred-table; finish 0
  fi
  [ "$MODE" = dry ] && return 0
  mkdir -p "$DEST" 2>/dev/null || { warn "cannot create $DEST"; write_last_run failed; finish 1; }
}

prepare_apply() {
  local f
  if ! { mkdir -p "$STATE" 2>/dev/null && chmod 700 "$STATE"; }; then warn "cannot create $STATE"; exit 1; fi
  lock_or_skip
  dest_guard
  # Under the lock nothing else uses staging, and a killed run's hidden
  # partials in Drive are known by name: the listing may be refused.
  rm -rf "$STATE/staging"
  mkdir -p "$STATE/staging/$day.$$" || { warn "cannot create the staging dir"; write_last_run failed; finish 1; }
  STG="$(cd "$STATE/staging/$day.$$" && pwd -P)"
  if [ -f "$STATE/partials" ]; then
    while IFS= read -r f; do [ -n "$f" ] && rm -f "$f"; done < "$STATE/partials"
  fi
  : > "$STATE/partials"
}

# not_ours <name> <path> <side>: a target this host never writes, by name in
# the log (and on screen in a dry run). erase-readiness reports what it holds.
not_ours() {
  local why
  case "$3" in
    none)    NOT_OURS_NONE=$((NOT_OURS_NONE + 1)); why="declared \"none\" (sc.eraseReady.gitSides)" ;;
    unknown) NOT_OURS_UNKNOWN=$((NOT_OURS_UNKNOWN + 1)); why="owner unknown" ;;
    *)       NOT_OURS=$((NOT_OURS + 1)); why="a $3 repo, and this is the ${ROLE:-undeclared} Mac" ;;
  esac
  log "$1: not backed up: $why ($2)"
  [ "$MODE" = dry ] && say "  skip $1 ($2): not backed up: $why"
  return 0
}

not_ours_summary() {
  printf '%s not backed up here (%s of the other side, %s owner unknown, %s declared none)' \
    "$((NOT_OURS + NOT_OURS_UNKNOWN + NOT_OURS_NONE))" "$NOT_OURS" "$NOT_OURS_UNKNOWN" "$NOT_OURS_NONE"
}

walk_targets() {
  local name type path kind side k
  git_wip_targets > "$STG/targets"
  while IFS= read -r k; do
    log "warning: sc.eraseReady.gitSides declares \"$k\", which matches no target under $(git_wip_root)"
    [ "$MODE" = dry ] && say "  warning: sc.eraseReady.gitSides declares \"$k\", which matches no target"
  done < <(git_wip_unmatched_sides "$STG/targets")
  : > "$STG/rows"; : > "$STG/held.new"; : > "$STG/oversize.new"; : > "$STG/history.new"
  while IFS=$'\t' read -r name type path; do
    [ -n "$name" ] && [ -n "$path" ] || continue
    side="$(git_wip_side "$type" "$path" < /dev/null)"
    if [ "$side" = failed ]; then fail_read "$name" - "$path" "$(_gw_fail_why "$type")"; continue; fi
    if [ "$side" != "$ROLE" ]; then not_ours "$name" "$path" "$side"; continue; fi
    while IFS= read -r kind; do
      process_kind "$name" "$type" "$path" "$kind" < /dev/null
    done < <(git_wip_kinds "$type")
  done < "$STG/targets"
}

plan_summary() {
  local k counts="" n total=0
  for k in branches stashes worktree untracked dir loose; do
    n="$(printf '%s' "$PLAN_KINDS" | tr ' ' '\n' | grep -cx "$k")"
    [ "$n" -gt 0 ] && counts="$counts${counts:+, }$k $n"
    total=$((total + n))
  done
  say "git-wip-backup (dry run): would write $total${counts:+ ($counts)}, $FAILED cannot be read, $SKIPPED skipped over the $(mb_of "$CAP") MB cap, $UNCHANGED unchanged or nothing at risk, $HELD secret-looking file(s) or stash(es) held off Drive, $HISTORY secret-looking name(s) in unpushed history (bundled); $(wc -l < "$STG/targets" | tr -d ' ') targets, $(not_ours_summary), in ${SECONDS} s -- nothing was written"
}

main() {
  if [ "$MODE" = dry ]; then
    STG="$(mktemp -d "${TMPDIR:-/tmp}/git-wip-dry.XXXXXX")" || exit 1
    dest_guard
    say "git-wip-backup: dry run of $(git_wip_root) into ${DEST:-<no destination>}, ${ROLE:-undeclared} side only"
    walk_targets
    plan_summary
    finish 0
  fi
  prepare_apply
  log "run $day: $(git_wip_root) into $DEST, $ROLE side only"
  walk_targets
  log "$(not_ours_summary); $HELD secret-looking file(s) or stash(es) held off Drive (names in held.tsv); $HISTORY secret-looking name(s) in bundled unpushed history (history.tsv)"
  mv -f "$STG/held.new" "$STATE/held.tsv"
  mv -f "$STG/history.new" "$STATE/history.tsv"
  mv -f "$STG/oversize.new" "$STATE/oversize.tsv"
  publish_manifest
  retention
  : > "$STATE/partials"
  if [ "$FAILED" -gt 0 ]; then write_last_run failed; else write_last_run ok; fi
  if [ "$WRITTEN" -eq 0 ] && [ "$FAILED" -eq 0 ] && [ "$MANIFEST_CHANGED" -eq 0 ]; then
    tell "nothing changed since the last snapshot ($(not_ours_summary))"
  else
    log "done: $WRITTEN written, $SKIPPED skipped, $FAILED failed, $UNCHANGED unchanged in ${SECONDS} s"
    say "git-wip-backup: $WRITTEN written, $SKIPPED skipped over the cap, $FAILED failed, $UNCHANGED unchanged; $(not_ours_summary)"
    [ "$MANIFEST_CHANGED" -eq 1 ] && say "  manifest: $DEST/$MANIFEST"
  fi
  if [ "$FAILED" -gt 0 ]; then finish 1; fi
  finish 0
}

main
