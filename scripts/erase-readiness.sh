#!/usr/bin/env bash
# What this Mac would lose if it were erased now (issue #210: "nothing
# important may live only on a Mac's local disk"). Read-only: it reports, and
# the remedy of every finding is somebody else's command.
#
# Checks, each from LOCAL evidence so a launchd run gives the same answer as a
# terminal run (measured 2026-10-21 on macOS 27.2 with a throwaway agent whose
# program was /bin/sh, the shape of every agent in services.nix: a launchd job
# may stat a Drive or iCloud path but `ls` of any of their directories, and a
# read of a file another process wrote, fail with EPERM):
#   - Drive: this host's own Drive is mounted (nothing reaches it otherwise).
#   - transcripts: Claude sessions not yet archived (archive-conversation
#     --backfill --count, which reads only ~/.claude and its ledger).
#   - agent sessions: Codex and agy session files newer than the last complete
#     hive export (scripts/lib/agent-hive.sh stamps it), or present on a host
#     whose export is off.
#   - git: work newer than the last verified snapshot, by the fingerprints
#     scripts/lib/git-wip.sh shares with git-wip-backup; plus the backup's own
#     last-run verdict, artefacts over the cap, secret-looking files and
#     stashes it kept off Drive (they exist only here) and secret-looking
#     names in the unpushed history it bundled. Work the backup never writes on
#     this host is named too, apart: targets whose owner is unknown ("not
#     backed up: owner unknown", with the path, for the owner to decide) and
#     the other side's repos (PR #222 review H1; git_wip_side). Whatever git
#     or find could not read is a finding of its own, "cannot verify, check
#     by hand", never "nothing at risk" (review round 2, M4).
#   - HOME: non-hidden items outside the allowlist (Github, Library, Pictures,
#     Applications, the cloud-linked Desktop and Documents, the Downloads
#     inbox and the local-by-design Downloads.local hold, and google-cloud-sdk, which tools-update.sh
#     installs); an empty stock folder (Movies, Music, Public) holds nothing
#     and is not named. sc.eraseReady.homeAllow adds names (paths.env
#     SC_ERASE_HOME_ALLOW).
#   - credentials: a local credential of this host's role that secrets.env.age
#     does not hold, or holds an older copy of (sync-credentials, issue #202,
#     restores and captures them from the same table; this only reports, from
#     its --check), and an ~/.ssh private key with no copy in the iCloud SSH
#     folder.
#   - backups: how old the last resilience-backup and messages-backup runs
#     are, from their own logs (8 days, the threshold pending already uses for
#     the Messages copy: a weekly cadence plus a weekend asleep is normal).
#
# The findings go to a `kind<TAB>title<TAB>command` file under
# ~/.local/state/system-config/erase-readiness/report.tsv, first line
# `# erase-readiness <epoch> <date>`. `pending` reads that file and names each
# finding (scripts/lib/pending-erase.sh): it never walks the repos itself,
# because pending must stay fast. The weekly git-wip-backup agent refreshes it.
#
# Usage:
#   erase-readiness            print the report and write the state file
#   erase-readiness --quiet    write the state file only (the weekly agent)
#   erase-readiness --check    as the default, exit 1 when anything is at risk
#
# Test overrides: ERASE_READINESS_STATE (state dir), GIT_WIP_ROOT /
# GIT_WIP_STATE_DIR (scripts/lib/git-wip.sh), AGENT_HIVE_STATE, CODEX_HOME,
# SC_PATHS_ENV (the role, the owner table and both allowlists come from it),
# HOME.
# shellcheck disable=SC2088
# (Every "~/" below is display text in a finding, never a path to expand.)
set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
_SCRIPTS="$(dirname "$_LIBDIR")"
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/credentials.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/credential-files.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/git-wip.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/messages.sh"
unset _LIBDIR

export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
sc_load_paths

QUIET=0; CHECK=0
while [ $# -gt 0 ]; do
  case "$1" in
    --quiet) QUIET=1 ;;
    --check) CHECK=1 ;;
    -h|--help) awk 'NR > 1 && (!/^#/ || /^# shellcheck/) { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "erase-readiness: unknown argument '$1' (see --help)" >&2; exit 2 ;;
  esac
  shift
done

STATE="${ERASE_READINESS_STATE:-$HOME/.local/state/system-config/erase-readiness}"
REPORT="$STATE/report.tsv"
STALE_DAYS=8
NOW="$(date +%s)"
ROWS="$(mktemp "${TMPDIR:-/tmp}/erase-readiness.XXXXXX")" || exit 0
trap 'rm -f "$ROWS"' EXIT
FINDINGS=0

say() { [ "$QUIET" -eq 1 ] || printf '%s\n' "$*"; }
ok()  { say "  ok    $1"; }
# finding <kind> <title> <command>: one line in the report and one on screen.
# Tabs and newlines inside a field would break the TSV pending reads.
finding() {
  local k="$1" t c
  t="${2//[$'\t\n']/ }"; c="${3//[$'\t\n']/ }"
  printf '%s\t%s\t%s\n' "$k" "$t" "$c" >> "$ROWS"
  FINDINGS=$((FINDINGS + 1))
  say "  RISK  $t"
  say "        \$ $c"
}
# list_some <max> <items...>: "a, b, c and N more".
list_some() {
  local max="$1" n=0 out="" x; shift
  for x in "$@"; do
    n=$((n + 1))
    [ "$n" -le "$max" ] && out="${out:+$out, }$x"
  done
  [ "$n" -gt "$max" ] && out="$out and $((n - max)) more"
  printf '%s' "$out"
}
# day_epoch <yyyy-mm-dd>: midnight local time, BSD date by path (an
# activation PATH puts GNU date first, where -j means something else).
day_epoch() { /bin/date -j -f '%Y-%m-%d %H:%M:%S' "$1 00:00:00" +%s 2>/dev/null; }
days_since() { local e; e="$(day_epoch "$1")"; [ -n "$e" ] && printf '%s' $(( (NOW - e) / 86400 )); }

say "Erase readiness for $(sc_host 2>/dev/null || hostname -s) ($(date '+%Y-%m-%d %H:%M'))"

# ── Drive ────────────────────────────────────────────────────────────────────
if [ -n "${SC_MY_DRIVE:-}" ] && [ ! -d "$SC_MY_DRIVE" ]; then
  finding drive "This host's Google Drive is not mounted, so nothing the backups and sweeps write reaches the cloud" \
    "open -a 'Google Drive'"
else
  ok "Drive mounted"
fi

# ── Claude transcripts ───────────────────────────────────────────────────────
ac="$(command -v archive-conversation 2>/dev/null || true)"
[ -n "$ac" ] || { [ -f "$_SCRIPTS/archive-conversation.sh" ] && ac="$_SCRIPTS/archive-conversation.sh"; }
if [ -n "$ac" ]; then
  out="$(mktemp "${TMPDIR:-/tmp}/erase-readiness-ac.XXXXXX")"
  # A self-skip id would hide the session running this from the count; an
  # erase does not care which session asked.
  if ARCHIVE_SKIP_SESSION=none bounded_capture 300 1 "$out" bash "$ac" --backfill --count; then
    n="$(tail -1 "$out" | tr -cd '0-9')"
  else
    n=""
  fi
  rm -f "$out"
  # An artifacts-only host never archives transcripts by design
  # (sc.claude.archiveMode); every session there exists only on this Mac.
  mode=full
  /usr/bin/grep -q -- '--artifacts-only' "$HOME/.claude/settings.json" 2>/dev/null && mode=artifacts-only
  if [ -z "$n" ]; then
    finding transcripts "Could not count the unarchived Claude sessions (archive-conversation --backfill --count failed or took over 300 s)" \
      "archive-conversation --backfill --count"
  elif [ "$n" -gt 0 ] && [ "$mode" = artifacts-only ]; then
    # No archive command here: on this host no transcript may leave the Mac
    # (the privacy boundary sc.claude.archiveMode draws), so the only remedy
    # is the owner's decision to declare "full".
    finding transcripts "$n Claude session(s) exist only on this Mac: this host archives artifacts only (sc.claude.archiveMode), so an erase loses them by design" \
      "declare sc.claude.archiveMode = \"full\" for this host, or accept the loss"
  elif [ "$n" -gt 0 ]; then
    finding transcripts "$n Claude session(s) are not archived to Drive yet (the daily archive-backfill agent and every switch take them in slices)" \
      "archive-conversation --backfill; erase-readiness"
  else
    ok "Claude transcripts archived"
  fi
  # Archived is readable; packed is resumable, subagents and tool results
  # included. Two counts, because either copy can be behind the other.
  if [ "$mode" = full ]; then
    cs="$(command -v claude-sessions 2>/dev/null || true)"
    [ -n "$cs" ] || cs="$_SCRIPTS/claude-sessions.sh"
    out="$(mktemp "${TMPDIR:-/tmp}/erase-readiness-cs.XXXXXX")"
    n=""
    bounded_capture 120 1 "$out" bash "$cs" --count && n="$(tail -1 "$out" | tr -cd '0-9')"
    rm -f "$out"
    if [ -z "$n" ]; then
      finding transcripts "Could not count the Claude sessions without a resumable copy (claude-sessions --count failed or took over 120 s)" \
        "claude-sessions --count"
    elif [ "$n" -gt 0 ]; then
      finding transcripts "$n Claude session(s) have no up-to-date resumable copy in Drive (an open session counts until it is closed)" \
        "claude-sessions --pack; erase-readiness"
    else
      ok "Claude sessions packed for resuming on the next Mac"
    fi
  fi
fi

# ── Codex and agy sessions (exported into the hive by claude-hive) ───────────
HIVE_STATE="${AGENT_HIVE_STATE:-$HOME/.local/state/system-config/agent-hive}"
# agent_sessions <label> <flag> <stamp-name> <dir...>: session files under the
# dirs, judged against the export flag and the last complete export.
agent_sessions() {
  local label="$1" flag="$2" stamp="$HIVE_STATE/$3.exported" total newer skipdb; shift 3
  total=0; newer=0
  local d
  for d in "$@"; do
    [ -d "$d" ] || continue
    # SQLite's -wal/-shm/-journal companions are never copied (the hive takes
    # a consistent .db through the backup API), and the brain export skips
    # *.db outright (scripts/lib/agent-hive.sh): counting them would name a
    # session as unexported for ever.
    case "$d" in */brain) skipdb='*.db' ;; *) skipdb='*.db-*' ;; esac
    total=$((total + $(/usr/bin/find "$d" -type f ! -name '.*' ! -name '*.db-*' ! -name "$skipdb" 2>/dev/null | wc -l)))
    if [ -f "$stamp" ]; then
      newer=$((newer + $(/usr/bin/find "$d" -type f ! -name '.*' ! -name '*.db-*' ! -name "$skipdb" -newer "$stamp" 2>/dev/null | wc -l)))
    fi
  done
  [ -f "$stamp" ] || newer=$total
  if [ "$total" -eq 0 ]; then return 0; fi
  if [ "$flag" != 1 ]; then
    finding agent-sessions "$label holds $total session file(s) on this Mac but its hive export is off on this host, so they exist only here" \
      "claude-hive    # after declaring the CLI for this host (sc.features), or copy them out by hand"
  elif [ "$newer" -gt 0 ]; then
    finding agent-sessions "$newer $label session file(s) changed since the last complete hive export" \
      "claude-hive; erase-readiness"
  else
    ok "$label sessions exported"
  fi
}
codex_home="${CODEX_HOME:-$HOME/.codex}"
agent_sessions Codex "${SC_CODEX_CLI:-0}" codex "$codex_home/sessions" "$codex_home/archived_sessions"
# agy: the primary account's two folders, and the same two under the home of every
# declared extra account (~/.agy-profiles/<name>). Those accounts take the
# automatic work, and until 2026-11-30 their sessions were in no export and in no
# count. The same jq line as scripts/lib/agent-hive.sh agent_hive_agy_profiles, so
# a root exported there is a root counted here; an unusable name is skipped as the
# export skips it.
agy_roots=("$HOME/.gemini/antigravity-cli/conversations" "$HOME/.gemini/antigravity-cli/brain")
_agy_cfg="${FLEET_CONFIG_DIR:-$HOME/.config/system-config/fleet}/accounts.json"
if [ -f "$_agy_cfg" ] && command -v jq >/dev/null 2>&1; then
  while IFS=$'\t' read -r _agy_name _agy_home; do
    [ -n "$_agy_name" ] || continue
    case "$_agy_name" in *[!A-Za-z0-9._-]*|.|..) continue ;; esac
    case "$_agy_home" in "~/"*) _agy_home="$HOME/${_agy_home#"~/"}" ;; esac
    agy_roots+=("$_agy_home/.gemini/antigravity-cli/conversations" "$_agy_home/.gemini/antigravity-cli/brain")
  done < <(jq -r '.agy[]? | select((.name // "") != "" and (.home // "") != "") | [.name, .home] | @tsv' "$_agy_cfg" 2>/dev/null)
fi
agent_sessions agy "${SC_ANTIGRAVITY_CLI:-0}" agy "${agy_roots[@]}"
unset _agy_cfg _agy_name _agy_home

# ── Git work ─────────────────────────────────────────────────────────────────
GSTATE="$(git_wip_state)"
GROLE="$(git_wip_role)"
GRISK="$(mktemp "${TMPDIR:-/tmp}/erase-readiness-git.XXXXXX")" || exit 0
trap 'rm -f "$ROWS" "$GRISK"' EXIT
git_wip_at_risk > "$GRISK"
# git_group <own|unknown|other|noupstream|failed> <name|path>: one "label (kind+kind)"
# per target of that group, in walk order, labelled by its name or by its
# path (~ for the home folder). Whatever could not be read is its own group,
# whichever side it is on, labelled "path (kind: reason)" (review round 2,
# M4). awk rather than an associative array: launchd runs this under macOS's
# /bin/bash 3.2.
git_group() {
  awk -F'\t' -v want="$1" -v col="$2" -v role="$GROLE" -v home="$HOME" '
    { g = ($4 ~ /^cannot read: /) ? "failed" : (($4 ~ /^no upstream/) ? "noupstream" : (($5 == role) ? "own" : (($5 == "unknown") ? "unknown" : "other"))) }
    g != want { next }
    { key = $1
      if (col == "path") { key = $3; if (index(key, home "/") == 1) key = "~" substr(key, length(home) + 1) }
      v = $2
      if (g == "failed") { r = substr($4, 14); v = ($2 == "-") ? r : $2 ": " r } }
    !(key in k) { order[++n] = key; k[key] = v; next }
    { k[key] = k[key] ((g == "failed") ? "; " : "+") v }
    END { for (i = 1; i <= n; i++) printf "%s (%s)\n", order[i], k[order[i]] }' "$GRISK"
}
# One array per group, read line by line (bash 3.2 has no mapfile).
shown=(); unknown=(); foreign=(); unread=(); noup=()
while IFS= read -r line; do [ -n "$line" ] && shown+=("$line"); done < <(git_group own name)
while IFS= read -r line; do [ -n "$line" ] && unknown+=("$line"); done < <(git_group unknown path)
while IFS= read -r line; do [ -n "$line" ] && foreign+=("$line"); done < <(git_group other name)
while IFS= read -r line; do [ -n "$line" ] && unread+=("$line"); done < <(git_group failed path)
while IFS= read -r line; do [ -n "$line" ] && noup+=("$line"); done < <(git_group noupstream path)
if [ "${#unread[@]}" -gt 0 ]; then
  finding git-failed "${#unread[@]} item(s) under $(git_wip_root) could not be read (cannot verify, check by hand): $(list_some 4 "${unread[@]}")" \
    "git -C <repo> fsck    # in each (erase-readiness lists every path); then erase-readiness"
  for x in "${unread[@]}"; do say "        cannot read: $x"; done
fi
if [ "${#shown[@]}" -gt 0 ]; then
  finding git "${#shown[@]} repo(s) under $(git_wip_root) hold git work newer than the last verified snapshot: $(list_some 6 "${shown[@]}")" \
    "git-wip-backup --apply; erase-readiness"
else
  # Verified against the Drive client's local copy, which is what the backup
  # can read back; the upload itself may still be in flight.
  ok "git work of this host's side snapshotted (verified on the local Drive copy; gitignored files are out of scope)"
fi
if [ "${#unknown[@]}" -gt 0 ]; then
  finding git-unknown "${#unknown[@]} item(s) under $(git_wip_root) are not backed up: owner unknown (no GitHub remote of a declared owner, or remotes on both sides): $(list_some 6 "${unknown[@]}")" \
    "erase-readiness    # lists every path; then give each a GitHub remote, or declare its side in sc.eraseReady.gitSides"
  for x in "${unknown[@]}"; do say "        not backed up: owner unknown: $x"; done
fi
if [ "${#foreign[@]}" -gt 0 ]; then
  # The sides those repositories are on, in walk order ("work", or "work,
  # lab"): whatever is not this host's own side, read from the same rows.
  other="$(awk -F'\t' -v role="$GROLE" '
    $4 ~ /^cannot read: / || $4 ~ /^no upstream/ || $5 == role || $5 == "unknown" || ($5 in seen) { next }
    { seen[$5] = 1; out = out (out == "" ? "" : ", ") $5 }
    END { printf "%s", out }' "$GRISK")"
  [ -n "$GROLE" ] && [ -n "$other" ] || other="other-side"
  finding git-foreign "${#foreign[@]} $other repo(s) hold git work this ${GROLE:-undeclared} Mac never snapshots (it writes only its own side's repos into its own Drive): $(list_some 6 "${foreign[@]}")" \
    "git push    # in each; only an erase of this Mac loses what is not pushed"
fi
# The other side's bare repositories with a remote but no remote-tracking ref
# (a bare clone like plans.git): "git push" cannot clear them, since a push
# from a bare clone creates no such ref and nothing here can tell what the
# remote holds (review round 2, M5). Named once each.
if [ "${#noup[@]}" -gt 0 ]; then
  finding git-noupstream "${#noup[@]} bare repo(s) under $(git_wip_root) have a remote but no remote-tracking ref, so what is pushed cannot be told (no upstream to compare against): $(list_some 6 "${noup[@]}")" \
    "git -C <repo> config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*' && git -C <repo> fetch    # or declare it in sc.eraseReady.gitSides (\"none\" when it is covered elsewhere)"
fi
if [ -f "$GSTATE/last-run.tsv" ]; then
  gstatus="$(awk -F'\t' '$1 == "STATUS" { print $2 }' "$GSTATE/last-run.tsv")"
  gfailed="$(awk -F'\t' '$1 == "FAILED" { print $2 }' "$GSTATE/last-run.tsv")"
  case "$gstatus" in
    failed) finding git-run "The last git-wip-backup run had ${gfailed:-some} failure(s): an artefact that failed verification from the Drive copy, or a repository it could not read" \
              "tail -20 ~/.cache/system-config/git-wip-backup.log; git-wip-backup --apply" ;;
    unmounted) finding git-run "The last git-wip-backup run wrote nothing: this host's Drive was not mounted" \
              "git-wip-backup --apply    # once Drive is signed in" ;;
    no-dest) finding git-run "git-wip-backup has no destination (SC_GIT_WIP_DIR is not in paths.env yet; a switch renders it)" \
              "nix-switch" ;;
    no-role) finding git-run "git-wip-backup wrote nothing: this host's role (SC_ROLE) is not in paths.env, so no repo could be judged its own" \
              "nix-switch" ;;
    no-cred-table) finding git-run "git-wip-backup wrote nothing: this Mac renders no credential table it can read, so the snapshot's deny list would be short of the declared credentials" \
        "nix-switch    # renders /etc/system-config/credential-table; then: git-wip-backup --apply" ;;
    no-owners) finding git-run "git-wip-backup wrote nothing: paths.env carries no owner table (SC_GIT_OWNERS; the file is older than the script that ran), so no repo could be judged its own" \
              "nix-switch" ;;
  esac
fi
if [ -s "$GSTATE/oversize.tsv" ]; then
  over=()
  # git-wip-backup's record_skip writes `day name kind path bytes cap`; the
  # bytes field is checked before arithmetic, since `$(( word ))` under
  # `set -u` reads word as an unset variable and ends the whole report.
  while IFS=$'\t' read -r _day name kind _path bytes _cap; do
    case "$bytes" in ''|*[!0-9]*) bytes=0 ;; esac
    [ -n "$name" ] && over+=("$name $kind ($(( bytes / 1048576 )) MB)")
  done < "$GSTATE/oversize.tsv"
  [ "${#over[@]}" -gt 0 ] && finding git-oversize "${#over[@]} git artefact(s) are over the $(( $(git_wip_cap) / 1048576 )) MB cap and are not snapshotted: $(list_some 4 "${over[@]}")" \
    "commit and push them, or move the large files out of the repo"
fi
if [ -s "$GSTATE/held.tsv" ]; then
  held=()
  # A row is a file (`name rel`) or a stash held back whole (`name stash@{n}:
  # rel`, review round 2, M2), which stays at risk until it is dropped or
  # its secret-looking file is out of it.
  while IFS=$'\t' read -r name rel; do
    [ -n "$name" ] || continue
    case "$rel" in
      'stash@{'*'}: '*) held+=("${rel%%:*} in $name (holds ${rel#*: })") ;;
      *) held+=("$name/$rel") ;;
    esac
  done < "$GSTATE/held.tsv"
  [ "${#held[@]}" -gt 0 ] && finding git-held "${#held[@]} secret-looking file(s) or stash(es) are kept off Drive by design and exist only on this Mac: $(list_some 4 "${held[@]}")" \
    "move each file to a password manager, ~/.ssh or the iCloud Credentials folder (or rename it if it is not one); git stash show -p --include-untracked stash@{n}, then drop or re-stash without it"
fi
# Secret-looking names in unpushed history the snapshot DID bundle (review
# round 2, M2): in this host's Drive by design, as a push would put them on
# GitHub, but named, so the owner can rewrite the branch before it is.
if [ -s "$GSTATE/history.tsv" ]; then
  hist=()
  while IFS=$'\t' read -r name kind rel; do [ -n "$name" ] && hist+=("$name $kind: $rel"); done < "$GSTATE/history.tsv"
  [ "${#hist[@]}" -gt 0 ] && finding git-history "${#hist[@]} secret-looking file(s) are in unpushed history that the snapshot bundled into this host's Drive: $(list_some 4 "${hist[@]}")" \
    "git log --all --not --remotes -- <file>    # then rewrite the branch to drop it before it is pushed, or rename it if it is not a secret"
fi

# ── HOME outside the allowlist ───────────────────────────────────────────────
# A directory holding nothing but hidden entries, at any depth (Public's
# "Drop Box", a stock Movies with its .localized), has nothing to lose. A
# hidden directory is pruned whole, and so is the Music and TV apps' own
# library index: on the work Mac (2026-10-22) ~/Music held only
# "Music Library.musiclibrary" and Media.localized/.localized/*.strings, and
# ~/Movies only the TV app's equivalent -- indexes the apps rebuild, with any
# real media in the Media folders beside them, which are still looked at.
holds_nothing() {
  [ -z "$(/usr/bin/find "$1" -mindepth 1 \( -name '.*' -o -name '*.musiclibrary' -o -name '*.tvlibrary' \) -prune \
          -o \( -type f -o -type l \) -print -quit 2>/dev/null)" ]
}
in_cloud() {
  local r="$1" root
  for root in "${SC_MY_DRIVE:-}" "${SC_WORK_MY_DRIVE:-}" "${SC_PERSONAL_MY_DRIVE:-}" "${SC_ICLOUD:-}" \
              "$HOME/Library/CloudStorage" "$HOME/Library/Mobile Documents"; do
    [ -n "$root" ] || continue
    case "$r" in "$root"|"$root"/*) return 0 ;; esac
  done
  return 1
}
# google-cloud-sdk is tools-update.sh's install of Google's tarball (nixpkgs'
# cannot build on this macOS): rebuilt, not authored.
# SC_ERASE_HOME_ALLOW is the host's sc.eraseReady.homeAllow, names joined by
# "|" (a name cannot hold one; the option's type refuses it).
allow="|Github|Library|Pictures|Applications|Desktop|Documents|Downloads|Downloads.local|google-cloud-sdk|${SC_ERASE_HOME_ALLOW:-}|"
stray=()
for p in "$HOME"/*; do
  [ -e "$p" ] || [ -L "$p" ] || continue
  b="$(basename "$p")"
  case "$allow" in *"|$b|"*) continue ;; esac
  if [ -L "$p" ]; then
    t="$(readlink "$p")"; case "$t" in /*) ;; *) t="$HOME/$t" ;; esac
    in_cloud "$t" && continue
    [ -e "$p" ] || continue   # a dangling link holds nothing
    stray+=("~/$b -> $t")
  elif [ -d "$p" ]; then
    holds_nothing "$p" || stray+=("~/$b/")
  else
    stray+=("~/$b")
  fi
done
if [ "${#stray[@]}" -gt 0 ]; then
  finding home "${#stray[@]} item(s) in your home folder are outside the cloud and the allowlist: $(list_some 6 "${stray[@]}")" \
    "move them into the cloud filing tree, or declare a deliberate name in sc.eraseReady.homeAllow (hosts/<host>/default.nix) and switch"
else
  ok "home folder holds nothing stray"
fi
# Desktop and Documents are links into the cloud tree (finder-tree.nix); a
# real folder there is local data the switch has refused to convert.
for pair in "Documents:${SC_DOCUMENTS_TARGET:-}" "Desktop:${SC_DESKTOP_TARGET:-}"; do
  b="${pair%%:*}"; want="${pair#*:}"
  [ -n "$want" ] || continue
  if [ ! -L "$HOME/$b" ]; then
    if [ -d "$HOME/$b" ] && ! holds_nothing "$HOME/$b"; then
      finding home-link "~/$b is a real local folder, not the link into $want (finder-tree refused or has not run)" \
        "nix-switch    # its WARNING line says why the conversion was refused"
    fi
  elif [ "$(cd "$HOME/$b" 2>/dev/null && pwd -P)" != "$(cd "$want" 2>/dev/null && pwd -P)" ] && [ -d "$want" ]; then
    finding home-link "~/$b links somewhere other than $want" "ls -l ~/$b"
  fi
done

# ── Credentials kept in secrets.env.age ─────────────────────────────────────
# The rows sync-credentials restores and captures (scripts/lib/credential-files.sh,
# one table for both: this Mac's declared one), through its own --check:
# the copy is the CRED_*_B64 secret since 2026-10-26, so a live credential is
# safe from an erase only once secrets.env.age holds the same bytes. That
# needs a decrypt, which --check makes without asking iCloud for the key; a
# Mac where it cannot is "cannot verify", never "nothing at risk" (fail
# closed). The sibling script, else the deployed command, as for the
# transcripts above.
cs="$_SCRIPTS/sync-credentials.sh"
[ -f "$cs" ] || cs="$(command -v sync-credentials 2>/dev/null || true)"
if [ -n "$cs" ]; then
  cs_out="$(bash "$cs" --check ${SC_CREDENTIALS_DIR:+"$SC_CREDENTIALS_DIR"} 2>/dev/null)"
  missing=()
  while read -r st n _; do
    case "$st" in uncaptured|differs) missing+=("${n%:}") ;; esac
  done <<EOF_CS
$cs_out
EOF_CS
  if printf '%s\n' "$cs_out" | grep -q '^  undeclared '; then
    # No table says nothing about what this Mac holds, so it is not "safe".
    finding credentials "Cannot verify the local credentials are in secrets.env.age: this Mac renders no credential table the check can read (its generation is older than the check, or the table is damaged)" \
      "nix-switch    # renders /etc/system-config/credential-table; then: sync-credentials --check"
  elif printf '%s\n' "$cs_out" | grep -q '^  unknown '; then
    finding credentials "Cannot verify the local credentials are in secrets.env.age: it does not decrypt here" \
      "secrets-doctor && sync-credentials --check"
  elif [ "${#missing[@]}" -gt 0 ]; then
    finding credentials "${#missing[@]} local credential(s) are not in secrets.env.age, or differ from it: $(list_some 6 "${missing[@]}")" \
      "sync-credentials --capture"
  else
    ok "credentials are in secrets.env.age"
  fi
  unset cs_out st n
else
  finding credentials "Cannot verify the local credentials are in secrets.env.age: sync-credentials was not found" \
    "nix-switch    # deploys ~/.local/bin/sync-credentials; then: sync-credentials --check"
fi
unset cs
if [ -n "${SC_SSH_DIR:-}" ] && [ -d "$HOME/.ssh" ]; then
  keys=()
  for k in "$HOME"/.ssh/id_*; do
    [ -f "$k" ] || continue
    case "$k" in *.pub) continue ;; esac
    [ -e "$SC_SSH_DIR/$(basename "$k")" ] || keys+=("$(basename "$k")")
  done
  if [ "${#keys[@]}" -gt 0 ]; then
    finding ssh "${#keys[@]} SSH private key(s) have no copy in the iCloud SSH folder: $(list_some 6 "${keys[@]}")" \
      "cp ~/.ssh/<key> ~/.ssh/<key>.pub '$SC_SSH_DIR/'"
  else
    ok "SSH keys have iCloud copies"
  fi
fi

# ── The two backups' last runs, from their own logs ──────────────────────────
# last_run_day <log> <ERE>: the yyyy-mm-dd of the last matching line, or "".
last_run_day() { /usr/bin/grep -E "$2" "$1" 2>/dev/null | /usr/bin/tail -1 | cut -c1-10; }
backup_age() {   # backup_age <kind> <label> <log> <ERE> <remedy>
  local day d
  day="$(last_run_day "$3" "$4")"
  if [ -z "$day" ]; then
    finding "$1" "No $2 run is recorded on this Mac" "$5"; return 0
  fi
  d="$(days_since "$day")"
  if [ -n "$d" ] && [ "$d" -gt "$STALE_DAYS" ]; then
    finding "$1" "The last $2 run was $d days ago ($day)" "$5"
  else
    ok "$2 ran ${d:-?} day(s) ago"
  fi
}
backup_age resilience-backup resilience-backup "$HOME/.cache/system-config/resilience-backup.log" \
  'resilience-backup: (OK|FAILED)' "resilience-backup"
if messages_backup_declared && [ -f "${MESSAGES_SOURCE_DIR:-$HOME/Library/Messages}/chat.db" ]; then
  backup_age messages-backup messages-backup "$HOME/.cache/system-config/messages-backup.log" \
    'messages-backup: (copied|nothing has changed)' "messages-backup    # from a terminal that holds Full Disk Access"
fi

# ── Publish ──────────────────────────────────────────────────────────────────
mkdir -p "$STATE" 2>/dev/null && chmod 700 "$STATE" 2>/dev/null
tmp="$(mktemp "$STATE/.report.XXXXXX" 2>/dev/null)" && {
  printf '# erase-readiness %s %s\n' "$NOW" "$(date '+%Y-%m-%d %H:%M')"
  cat "$ROWS"
} > "$tmp" && mv -f "$tmp" "$REPORT"
if [ "$FINDINGS" -eq 0 ]; then say "Nothing found that an erase would lose."
else say "$FINDINGS thing(s) would be lost on erase; pending names them after every switch."; fi
[ "$CHECK" -eq 1 ] && [ "$FINDINGS" -gt 0 ] && exit 1
exit 0
