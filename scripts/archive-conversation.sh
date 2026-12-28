#!/usr/bin/env bash
# Claude Code SessionEnd hook: archive the full conversation to Google Drive.
# Design: artifact export to this host's own Drive, fallback rules and a
# privacy boundary (transcripts stay on the host's own account). The hook is registered
# through sc.claude.archiveMode (hosts/common/sc.nix, folded into claude.nix's
# settings merge), not by this script running --install-hook on every
# switch -- that flag stays a manual tool. Claude Code calls this once per
# closed session with a JSON payload on stdin: .transcript_path, .session_id,
# .cwd. Not called on a hard kill (terminal closed, SIGKILL).
#
#   archive-conversation --backfill [--dry-run|--count] [--max N] [--budget S]
#       Archive every session file on this Mac that the hook never saw -- a
#       hard kill, a host that was in artifacts-only mode, or anything from
#       before the hook existed. Idempotent through a ledger; safe to re-run.
#   archive-conversation --artifacts-from <dir> [--dry-run]
#       Import allowlisted final artifact files placed in <dir> by hand into this
#       host's artifacts folder, named by the same convention.
#   archive-conversation --install-hook [--artifacts-only]
#       Register this script as the SessionEnd hook (a manual tool; the flake
#       declares the hook through sc.claude.archiveMode).

set -uo pipefail

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/artifacts.sh
. "$_LIBDIR/artifacts.sh"
# shellcheck source=lib/credentials.sh
. "$_LIBDIR/credentials.sh"
# run_bounded / single_flight_lock: the backfill runs the same worker the hook
# runs, once per session file, and both bounds matter there -- see backfill().
# shellcheck source=lib/proc.sh
. "$_LIBDIR/proc.sh"
# sc_claude_bin: the ClaudeCode.app executable rather than the version-named
# binary, for the nested titler below. That call is HEADLESS and this script
# runs both as a SessionEnd hook and from activation, where home-manager's
# PATH is store-only -- no ~/.local/bin -- which is why the library probes the
# deployed absolute path and its own sibling rather than trusting PATH
# (2026-09-20; the same lesson as `claude-tcc refresh` silently doing nothing
# from the switch, recorded in the rule).
# shellcheck disable=SC1091
. "$_LIBDIR/claude-bin.sh"
unset _LIBDIR

# Activation/hook context has a sparse PATH; seed the standard locations so
# jq, claude, coreutils (date/timeout) resolve.
sc_seed_path

# Tunables (override via env in the hook if desired).
# An alias, never a dated model id: the repo names roles and the installed
# Claude Code resolves the alias. A literal
# id here goes stale the day the model is retired.
TITLE_MODEL="${ARCHIVE_TITLE_MODEL:-haiku}"
TOOL_TRUNC="${ARCHIVE_TOOL_TRUNC:-4000}"   # max chars kept per tool input/result
LOG="$HOME/.cache/system-config/archive-conversation.log"
HOOK_CMD="$HOME/.local/bin/archive-conversation"   # path recorded in ~/.claude/settings.json

# ── Backfill state (2026-09-20) ──────────────────────────────────────────────
# The ledger is what makes `--backfill` idempotent and cheap to re-run: one
# append-only TSV row per archived session, `<id><TAB><size><TAB><mtime>`, so a
# session whose transcript has since GROWN (a live session archived mid-flight,
# a resume) no longer matches and is archived again, while an unchanged one
# costs one hash lookup (backfill_survey loads the keys once per run; one
# grep per file until 2026-10-21). Append-only rather than rewritten, because
# this file is the only record of what has already left the Mac and nothing
# here deletes.
STATE_DIR="${ARCHIVE_STATE_DIR:-$HOME/.local/state/system-config/archive}"
LEDGER="$STATE_DIR/ledger.tsv"
# Artifacts whose recorded file_path no longer exists (a scratchpad wiped by a
# reboot, a worktree removed). Written here rather than printed, because the
# Artifact call's title is transcript CONTENT and this script's standing rule
# is that it prints session ids and counts and nothing else.
MISSING_LIST="$STATE_DIR/missing-artifacts.tsv"
BACKFILL_LOCK="$STATE_DIR/backfill.lock"
# A session file younger than this is assumed OPEN and still being written, and
# waits for the next run. Archiving a partial transcript is harmless (the
# ledger re-archives it once it has grown), but doing it on every run of a
# session that is actively writing is pure churn.
LIVE_SECS="${ARCHIVE_LIVE_SECS:-120}"
# Per-session ceiling for the worker: four jq passes over the transcript plus
# one `claude -p` title call with its own 60 s timeout. Measured 2026-12-02 on
# the personal Mac: each jq pass over a 118 MB transcript takes 4 to 5 s (250 MB
# resident), so a healthy session is far inside this and the bound is for a
# wedged Drive mount or titler -- see backfill().
# 600 rather than 900 so it NESTS inside the switch's own outer bound (PR #51
# review, finding 3): claude.nix starts no new session past --budget 300 and
# wraps the whole run in run_bounded 1200, so the worst case is 300 + 600 =
# 900 and the outer kill can never land on a healthy session mid-write. Raise
# it for a by-hand run over a very large transcript:
#   ARCHIVE_SESSION_BOUND=1800 archive-conversation --backfill
SESSION_BOUND="${ARCHIVE_SESSION_BOUND:-600}"
# Sessions that exceeded their bound, recorded so the summary can name them.
TIMEOUT_LIST="$STATE_DIR/timed-out.tsv"
# The worker's revision, written as the fifth column of each timed-out row. The
# ledger's own timeout row carries it too, and a session that timed out
# under an OLDER revision is tried once more (see backfill_survey): until
# 2026-12-02 the worker could not finish any session whose render passed
# about 0.5 MB (nonblank, below), and each of those timeouts had been
# ledgered as done. Raise this when the worker gets materially faster, never
# otherwise.
TIMEOUT_REV=2
# WHERE THE NESTED TITLER SESSION RUNS, and it is load-bearing for the backfill
# (measured 2026-09-20). Every `claude -p` call writes its own session file
# under ~/.claude/projects/<slug of cwd>/, so titling 107 sessions creates 107
# more -- which the NEXT backfill would then archive and title, one for one,
# for ever. Running the titler in one neutral directory puts all of them in a
# single project dir this script can recognise and skip by the transcript's own
# recorded cwd. It also gives the titler no repository CLAUDE.md to load.
TITLER_DIR="${ARCHIVE_TITLER_DIR:-$HOME/.cache/system-config/archive-titler}"

log() { mkdir -p "$(dirname "$LOG")" 2>/dev/null; printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$*" >> "$LOG" 2>/dev/null || true; }

export ARTIFACT_URL_BIN="$HOME/.local/bin/artifact-url"

# ── jq program: render a transcript (stream of records) to Markdown ──────────
# Consecutive same-role lines are merged under a single heading. Assistant
# tool calls and tool results are included but truncated so the record stays
# readable rather than ballooning with raw command output.
read -r -d '' RENDER_JQ <<'JQ' || true
def trunc($n): if (type=="string" and (length > $n)) then (.[0:$n] + "\n\n_[truncated]_") else . end;
def flat_content:
  if type=="array" then [ .[]? | if (type=="object" and .type=="text") then .text else (tostring) end ] | join("\n")
  elif type=="string" then .
  else tostring end;
def render_user($c):
  if ($c|type)=="string" then $c
  elif ($c|type)=="array" then
    [ $c[]?
      | if .type=="text" then .text
        elif .type=="tool_result" then ("_[tool result]_\n\n```\n" + ((.content|flat_content)|trunc($t)) + "\n```")
        else empty end ] | join("\n\n")
  else "" end;
def render_assistant($c):
  [ ($c // [])[]?
    | if .type=="text" then .text
      elif .type=="tool_use" then ("_[tool: " + (.name // "?") + "]_ `" + (((.input // {})|tostring)|trunc(400)) + "`")
      else empty end ] | join("\n\n");
[ .[]
  | select(.type=="user" or .type=="assistant")
  | { role: .type,
      md: ( if .type=="user" then render_user(.message.content) else render_assistant(.message.content) end ) }
  | select(.md != null and (.md|length) > 0)
]
| reduce .[] as $x ( {out:"", prev:""};
    if $x.role != .prev
    then { out: (.out + "\n\n## " + (if $x.role=="user" then "User" else "Assistant" end) + "\n\n" + $x.md), prev: $x.role }
    else { out: (.out + "\n\n" + $x.md), prev: .prev } end )
| (.out | ltrimstr("\n\n"))
JQ

# nonblank <string>: 0 when it holds a character that is not whitespace. A
# glob test, linear in the string. The test it replaced on the render,
# [ -z "${convo_md//[[:space:]]/}" ], is quadratic in bash: measured
# 2026-12-02, 190 s on a 0.64 MB render under bash 5.3 and over 300 s under
# /bin/bash 3.2, against 0.2 s and 0.8 s for this on 4.5 MB. That one line
# was every backfill timeout on this fleet (35 on the personal Mac in ten weeks).
nonblank() { case "$1" in *[![:space:]]*) return 0 ;; esac; return 1; }

# Parse a transcript leniently (skip any non-JSON line) into a record stream.
records() { jq -R 'fromjson? // empty' "$1"; }

# llm_title <seed> <what the seed is>: a 3-7 word Title Case topic title from a
# fast model, or "" when no model is reachable or the reply does not look like
# a title. Fed only a SHORT seed under an overriding --system-prompt: a long
# text tempts the model to *continue* it instead of titling it.
# --strict-mcp-config + an empty --mcp-config loads NONE of the user's MCP
# servers for this throwaway call: faster startup and no chance of an
# auth/network hang. CLAUDE_ARCHIVE_SKIP=1 stops the nested session's own
# SessionEnd hook from re-triggering this script (infinite loop). Names the
# transcript archive and, since 2026-09-08, an artifact without a <title>.
#
# 2026-09-20: `fm-task title` (the on-device model, claude-rules/
# model-routing.md) is available but OFF BY DEFAULT for the archived
# filename -- measured against 10 real sessions on this Mac, only 4-5 of 10
# titles were keepable as-is, and the worst case echoed a local attachment
# file path back as the "title" instead of describing the content. The
# archived filename is a durable artifact a human reads later, unlike a
# throwaway classification, so a wrong-but-plausible-looking title is worse
# than the cost of the nested claude -p call it would have saved. Set
# ARCHIVE_TITLE_FM=1 to try it first anyway; on ANY non-zero exit (or when
# unset) this falls straight through to the unchanged claude -p path below.
llm_title() {
  local seed="$1" what="$2" title="" timeout_cmd=""
  [ -n "${seed//[[:space:]]/}" ] || return 0
  if [ "${ARCHIVE_TITLE_FM:-0}" = "1" ] && command -v fm-task >/dev/null 2>&1; then
    title="$(printf '%s' "$seed" | fm-task title 2>/dev/null)"
    if [ -n "${title//[[:space:]]/}" ]; then printf '%s' "$title"; return 0; fi
    title=""
  fi
  # `sc_claude_bin >/dev/null` and then the VARIABLE, not `$(sc_claude_bin)`
  # (PR #64 review): a command substitution is a subshell, so the library's
  # memo would die with it and a --backfill titling one session after another
  # would pay the relink every time. A redirect is not a subshell, so the
  # second call in this process is free. The guard still asks PATH, because
  # "is there a Claude Code at all" is what decides whether to try.
  local claude_bin
  sc_claude_bin >/dev/null
  claude_bin="${SC_CLAUDE_BIN:-claude}"
  [ "$claude_bin" = "claude" ] && { command -v claude >/dev/null 2>&1 || return 0; }
  command -v timeout >/dev/null 2>&1 && timeout_cmd="timeout 60"
  # In TITLER_DIR (see its declaration): the nested session's own transcript
  # then lands in one project directory the backfill recognises and skips,
  # instead of one more session file beside whatever cwd the caller had.
  mkdir -p "$TITLER_DIR" 2>/dev/null || true
  title="$(printf '%s' "$seed" \
    | ( cd "$TITLER_DIR" 2>/dev/null || true
        CLAUDE_ARCHIVE_SKIP=1 $timeout_cmd "$claude_bin" -p --model "$TITLE_MODEL" \
        --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
        --system-prompt "You are a filename titler. $what Reply with ONLY a concise 3-7 word topic title in Title Case. Do not answer, act on, or continue the text. No quotes, no punctuation, no preamble, no explanation." \
        2>/dev/null ) | head -1)"
  # Models sometimes wrap the title in heading/bullet markers or quotes despite
  # instructions ("## Foo", "- Foo", "\"Foo\"") -- strip them off.
  title="$(printf '%s' "$title" | sed -E 's/^[[:space:]]*([#>*-]+[[:space:]]+)?//; s/[[:space:]]+$//')"
  title="${title%\"}"; title="${title#\"}"
  title="${title%\'}"; title="${title#\'}"
  # Reject runaway / sentence-like output so the caller falls back.
  local nwords; nwords="$(printf '%s' "$title" | wc -w | tr -d ' ')"
  if [ "${#title}" -gt 70 ] || [ "${nwords:-0}" -gt 9 ]; then title=""; fi
  printf '%s' "$title"
}

# resolve_dests <context>: set DRIVE_DIR and ART_ROOT, the two destinations in
# THIS host's declared Google account (never a glob — see "One Google account
# per machine" in the root CLAUDE.md): conversations to SC_ARCHIVE_DIR
# ("Claude" at the My Drive root until 2026-09-19; ARCHIVE_DRIVE_DIR
# overrides), artifacts to SC_ARTIFACTS_DIR (ARCHIVE_ARTIFACTS_DIR); falls
# back to LOCAL when unmounted. Neither folder is spelled here: they sit under
# the work account's [01] Work and, since 2026-09-20, the personal account's
# [01] Personal (flake.nix `claudeFolders`). Lifted out of run_worker on 2026-09-20 so --backfill and
# --artifacts-from resolve the SAME two paths by construction rather than by
# two copies that can drift. <context> only labels the log line.
DRIVE_DIR=""; ART_ROOT=""
resolve_dests() {
  local ctx="$1"
  sc_load_paths
  DRIVE_DIR="${ARCHIVE_DRIVE_DIR:-}"; ART_ROOT="${ARCHIVE_ARTIFACTS_DIR:-}"
  if [ -z "$DRIVE_DIR" ] || [ -z "$ART_ROOT" ]; then
    # A declared path whose Drive is NOT mounted must not be created: writing
    # into an absent FileProvider mount leaves a real local directory that
    # Drive then refuses to mount over. Check the mount, not just the setting.
    if [ -n "${SC_MY_DRIVE:-}" ] && [ -d "$SC_MY_DRIVE" ]; then
      [ -n "$DRIVE_DIR" ] || DRIVE_DIR="${SC_ARCHIVE_DIR:-}"
      [ -n "$ART_ROOT" ]  || ART_ROOT="${SC_ARTIFACTS_DIR:-}"
    elif [ -n "${SC_DRIVE_ACCOUNT:-}" ]; then
      log "worker: declared Drive account ($SC_DRIVE_ACCOUNT) is not mounted; using the local fallback ($ctx)"
    fi
  fi
  if [ -z "$DRIVE_DIR" ]; then
    # Deliberately NOT ~/Documents: on the Drive host that is a symlink INTO
    # My Drive, so it would be a circular fallback (dangling path, mkdir
    # fails, transcript silently lost).
    DRIVE_DIR="$HOME/.local/state/claude-archive"
    log "worker: no Google Drive mount; falling back to $DRIVE_DIR ($ctx)"
  fi
  [ -n "$ART_ROOT" ] || ART_ROOT="$DRIVE_DIR/Artifacts"
}

# export_artifact <src> <art_dir> <context> [<tool title>] [<tool description>]
# One published page -> "<Title> (<date>).<ext>" in <art_dir>, with its
# "<Title> (<date>).txt" viewer-link sidecar when the account's viewer is
# deployed. The one copy of this, shared by the transcript worker and the
# --artifacts-from importer, so an imported page is named exactly as a hooked
# one. Prints a one-word outcome (copied / unchanged / failed) and bumps the
# EXPORTED / SIDECARS counters the caller reads.
# A byte-identical target is left alone rather than re-copied; a different
# same-title page is retained under a numbered name.
EXPORTED=0; SIDECARS=0
EXPORT_ARTIFACT_OUTCOME="failed"
export_artifact() {
  local af="$1" art_dir="$2" ctx="$3" atitle="${4:-}" adesc="${5:-}"
  local title seed rc snapshot_dir snapshot source_date
  EXPORT_ARTIFACT_OUTCOME="failed"
  artifact_supported_type "$af" || { printf 'failed'; return 0; }
  source_date="$(artifact_date "$af")"
  snapshot_dir="$(mktemp -d /private/tmp/archive-artifact.XXXXXX)" || { printf 'failed'; return 0; }
  snapshot="$snapshot_dir/$(basename "$af")"
  seed="$(artifact_digest "$af")"
  if [ -z "$seed" ] || ! artifact_copy_exclusive "$af" "$snapshot_dir" "$(basename "$snapshot")" "$seed" 0600; then
    rmdir "$snapshot_dir" 2>/dev/null || true
    log "artifact source refused before read ($ctx)"
    printf 'failed'; return 0
  fi
  if is_credential_top "$snapshot"; then
    rm -f "$snapshot"; rmdir "$snapshot_dir" 2>/dev/null || true
    log "artifact source looks like credential material ($ctx)"
    printf 'failed'; return 0
  fi
  title="$(artifact_title_from_file "$snapshot")"
  if [ -z "$title" ]; then
    if artifact_viewer_type "$snapshot"; then
      seed="$(printf '%s\n%s\n%s' "$atitle" "$adesc" \
        "$(LC_ALL=C sed -E 's/<[^>]*>/ /g' "$snapshot" 2>/dev/null | tr -s '[:space:]' ' ' | head -c 1200)")"
      title="$(llm_title "$seed" 'The text is the title, description and opening of a document.')"
    else
      # Binary and structured supplemental formats are not prompt material.
      # Use the tool's explicit title, then let the shared helper fall back to
      # the file name when the import did not carry one.
      title="$atitle"
    fi
  fi
  if ! mkdir -p "$art_dir" 2>/dev/null; then
    rm -f "$snapshot"; rmdir "$snapshot_dir" 2>/dev/null || true
    printf 'failed'; return 0
  fi
  # Use the same no-overwrite and idempotence contract as artifact-publish.
  # The hook keeps the source mtime's date for its historical imports.
  artifact_publish_into_root "$snapshot" "$art_dir" "$title" "$source_date"
  rc=$?
  rm -f "$snapshot"; rmdir "$snapshot_dir" 2>/dev/null || true
  if [ "$rc" -ne 0 ]; then
    log "artifact publication refused or failed ($ctx, code $rc)"
    EXPORT_ARTIFACT_OUTCOME="failed"; printf 'failed'; return 0
  fi
  case "$ARTIFACT_PUBLISH_OUTCOME" in
    published) EXPORT_ARTIFACT_OUTCOME="copied"; EXPORTED=$((EXPORTED + 1)); log "artifact exported ($ctx): $ARTIFACT_PUBLISH_PATH"; printf 'copied' ;;
    unchanged) EXPORT_ARTIFACT_OUTCOME="unchanged"; log "artifact unchanged ($ctx): $ARTIFACT_PUBLISH_PATH"; printf 'unchanged' ;;
  esac
  if [ "$ARTIFACT_PUBLISH_LINK_STATUS" = written ]; then
    SIDECARS=$((SIDECARS + 1))
    log "artifact viewer sidecar written ($ctx)"
  elif [ "$ARTIFACT_PUBLISH_LINK_STATUS" = deferred ]; then
    log "artifact url skipped ($ctx): no viewer link yet (viewer not configured, no Drive id yet, or unsupported public type)"
  fi
}

run_worker() {
  local transcript="$1" session_id="$2" mode="${3:-}"
  [ -f "$transcript" ] || { log "worker: transcript gone: $transcript"; return 0; }

  # cwd / model early: cwd also names the Artifacts/<project> folder.
  local meta cwd model
  meta="$(records "$transcript" | jq -rs '{
      cwd:   ((map(.cwd // empty) | map(select(. != "")) | last) // ""),
      model: ((map(select(.type=="assistant") | .message.model // empty) | map(select(. != "")) | last) // "")
    }' 2>/dev/null)" || meta='{}'
  cwd="$(printf '%s' "$meta" | jq -r '.cwd' 2>/dev/null)"
  model="$(printf '%s' "$meta" | jq -r '.model' 2>/dev/null)"

  resolve_dests "$session_id"
  local drive_dir="$DRIVE_DIR" art_root="$ART_ROOT"
  mkdir -p "$drive_dir" 2>/dev/null || { log "worker: cannot mkdir $drive_dir"; return 0; }

  # ARCHIVE_TIMESTAMP (epoch seconds) pins the archive's own timestamp, which
  # is otherwise "now". The hook leaves it unset and is unchanged; --backfill
  # sets it to the transcript's mtime, so a session archived months late is
  # filed under the day it actually happened rather than under the day the
  # backfill ran (107 files all stamped one afternoon would be unfindable).
  # /bin/date by absolute path for `-r <epoch>`: under home-manager's
  # store-only activation PATH a bare `date` is GNU's, where -r means
  # "reference FILE" -- the same trap scripts/lib/artifacts.sh records for stat.
  local stamp_file stamp_human
  if [ -n "${ARCHIVE_TIMESTAMP:-}" ]; then
    stamp_file="$(/bin/date -r "$ARCHIVE_TIMESTAMP" '+%Y-%m-%d_%H-%M-%S' 2>/dev/null)"
    stamp_human="$(/bin/date -r "$ARCHIVE_TIMESTAMP" '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null)"
  fi
  [ -n "${stamp_file:-}" ] || stamp_file="$(date '+%Y-%m-%d_%H-%M-%S')"
  [ -n "${stamp_human:-}" ] || stamp_human="$(date '+%Y-%m-%d %H:%M:%S %Z')"

  # <topic>__<project>__<timestamp> filename; proj_slug is home-relative.
  slugify() { printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-60; }
  local proj_slug rel
  if [ -n "$cwd" ]; then
    if [ "$cwd" = "$HOME" ]; then
      rel="home"
    else
      # Last two path components identify the project without an absurd slug
      # (a deeply nested iCloud path would otherwise dominate the filename).
      rel="$(printf '%s' "$cwd" | awk -F/ 'NF>=2{print $(NF-1)"/"$NF; next}{print $NF}')"
    fi
    proj_slug="$(slugify "$rel")"
  fi
  [ -n "${proj_slug:-}" ] || proj_slug="nopath"

  # ── Artifact export (both modes) ────────────────────────────────────────────
  # One copy, in this host's own Drive. FLAT by default (2026-09-08);
  # "by-project" is the retired <root>/<project-slug>/ tree, which put one
  # report published from two checkouts in two folders, and which
  # artifacts-reconcile flattens on every switch.
  local layout="${ARCHIVE_ARTIFACTS_LAYOUT:-${SC_ARTIFACTS_LAYOUT:-flat}}"
  local art_dir="$art_root"
  [ "$layout" = "by-project" ] && art_dir="$art_root/$proj_slug"

  local af atitle adesc art_missing=0
  while IFS=$'\t' read -r af atitle adesc; do
    [ -n "$af" ] || continue
    artifact_supported_type "$af" || continue
    # A recorded file_path that no longer exists: the page was published from a
    # scratchpad a reboot wiped, or from a worktree since removed. Nothing can
    # re-create it here, so it is RECORDED (session id, tool title, path) for a
    # human to re-download and counted; the loop never printed it and still
    # does not. Before --backfill this case was a bare `continue`, which is
    # correct for the hook (the file is seconds old) and silent for an archive
    # of sessions months past.
    if [ ! -f "$af" ]; then
      art_missing=$((art_missing + 1))
      if [ -n "${ARCHIVE_MISSING_LIST:-}" ]; then
        mkdir -p "$(dirname "$ARCHIVE_MISSING_LIST")" 2>/dev/null
        printf '%s\t%s\t%s\n' "$session_id" "$atitle" "$af" >> "$ARCHIVE_MISSING_LIST" 2>/dev/null || true
      fi
      log "artifact missing ($session_id): recorded file_path no longer exists"
      continue
    fi
    # "<Title> (<YYYY-MM-DD>).<ext>" (scripts/lib/artifacts.sh): the title the
    # publishing model gave the page (<title>, a Markdown heading); a file
    # without one is titled by the fast model from the Artifact call's title
    # and description and the page's first words; the file name is the last
    # resort. Same title the same day overwrites in place, so the Drive file
    # id and any shared link survive a re-publish.
    export_artifact "$af" "$art_dir" "$session_id" "$atitle" "$adesc" >/dev/null
  done < <(records "$transcript" | jq -rs '
      [ .[] | select(.type=="assistant") | .message.content // [] | .[]?
        | select(.type=="tool_use" and .name=="Artifact")
        | select(.input.file_path != null)
        | [ .input.file_path, (.input.title // ""), (.input.description // "") ] ]
      | group_by(.[0]) | map(last) | .[]
      | map(gsub("[\\t\\n\\r]"; " ")) | @tsv' 2>/dev/null)

  # The ~/Artifacts Finder anchor is finder-tree.nix's (paths.artifacts on
  # both hosts since 2026-09-19); this hook used to point it at the iCloud
  # twin, and two writers of one link disagreed on every switch.

  # Artifacts-only mode (the personal Mac until 2026-09-20): NEVER write
  # transcript-derived content.
  if [ "$mode" = "artifacts-only" ]; then
    log "worker: artifacts-only done ($session_id)"
    worker_result "$session_id" 0 0 "$EXPORTED" "$art_missing" "$SIDECARS"
    return 0
  fi

  # Render the conversation once; reused for the title prompt and the file body.
  local convo_md
  convo_md="$(records "$transcript" | jq -rs --argjson t "$TOOL_TRUNC" "$RENDER_JQ" 2>/dev/null)" || convo_md=""
  if ! nonblank "$convo_md"; then
    log "worker: empty render, skipping ($session_id)"; return 0
  fi

  # First real user prompt (string content): the topic seed for the title
  # and subtitle fallback. Skip Claude Code boilerplate — the "Caveat:
  # ...local commands..." banner and <command-*>/<local-command-*> blocks —
  # else the title ends up "caveat-the-messages-below-...". Strip stray
  # tags, then collapse whitespace.
  local first_user
  first_user="$(records "$transcript" \
    | jq -rs '
        map(select(.type=="user" and (.message.content|type=="string")) | .message.content)
        | map(select(
            (test("^\\s*Caveat:";"i") | not)
            and (test("^\\s*<(command-|local-command-)";"i") | not)
            and (test("\\S"))
          ))
        | (.[0] // "")' 2>/dev/null | tr '\n' ' ')"
  first_user="$(printf '%s' "$first_user" \
    | sed -E 's/<([a-z][a-z-]*)>[^<]*<\/\1>//g; s/<[^>]*>//g; s/[[:space:]]+/ /g; s/^ //; s/ $//')"

  # Topic title via the fast model (llm_title above), fed only a short seed:
  # the first user message, not the whole transcript.
  local title="" seed
  seed="$(printf '%s' "$first_user" | head -c 1500)"
  [ -n "${seed//[[:space:]]/}" ] || seed="$(printf '%s' "$convo_md" | head -c 1500)"
  title="$(llm_title "$seed" 'The user message is the opening request of a conversation.')"

  # Slug: prefer the LLM title, fall back to the first prompt, then the session id.
  local slug; slug="$(slugify "$title")"
  [ -n "$slug" ] || slug="$(slugify "$first_user")"
  [ -n "$slug" ] || slug="conversation-${session_id:0:8}"

  local display_title="$title"
  [ -n "$display_title" ] || display_title="$(printf '%s' "$first_user" | cut -c1-80)"
  [ -n "$display_title" ] || display_title="Claude Code conversation"

  local out; out="$drive_dir/${slug}__${proj_slug}__${stamp_file}.md"
  local tmp; tmp="$(mktemp "$drive_dir/.archive-XXXXXX")" || { log "worker: mktemp failed"; return 0; }
  {
    printf '# %s\n\n' "$display_title"
    printf -- '- Date: %s\n' "$stamp_human"
    printf -- '- Session: %s\n' "$session_id"
    [ -n "$cwd" ]   && printf -- '- Project: %s\n' "$cwd"
    [ -n "$model" ] && printf -- '- Model: %s\n' "$model"
    printf '\n---\n\n'
    printf '%s\n' "$convo_md"
  } > "$tmp" && mv "$tmp" "$out" || { rm -f "$tmp"; log "worker: write failed -> $out"; return 0; }
  # Raw transcript kept beside the render as a lossless, version-proof copy
  # (the JSONL format is internal/unstable) — drop this line for Markdown-only.
  cp "$transcript" "${out%.md}.jsonl" 2>/dev/null || true
  log "archived ($session_id): $out"
  worker_result "$session_id" \
    "$(/usr/bin/stat -f %z "$out" 2>/dev/null || echo 0)" \
    "$(/usr/bin/stat -f %z "${out%.md}.jsonl" 2>/dev/null || echo 0)" \
    "$EXPORTED" "$art_missing" "$SIDECARS"
  # The resumable copy, side folders included (claude-sessions.sh). Only here,
  # past the artifacts-only return above, so it stays inside the same privacy
  # boundary; not for the backfill, whose caller packs everything at its end.
  if [ -z "${ARCHIVE_RESULT:-}" ] && [ -x "$HOME/.local/bin/claude-sessions" ]; then
    "$HOME/.local/bin/claude-sessions" --pack "$session_id" >/dev/null 2>&1 \
      || log "worker: claude-sessions could not pack $session_id (the next switch retries)"
  fi
}

# worker_result <id> <md bytes> <jsonl bytes> <artifacts> <missing> <sidecars>:
# append one COUNTS-ONLY row to $ARCHIVE_RESULT for the caller that spawned
# this worker (the backfill). Deliberately no file names: the archive's own
# name carries the conversation's topic, and this script prints session ids
# and counts and nothing else. A no-op for the hook, which sets no result file.
worker_result() {
  [ -n "${ARCHIVE_RESULT:-}" ] || return 0
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$ARCHIVE_RESULT" 2>/dev/null || true
}

# ── Backfill: archive every session file the hook never saw (2026-09-20) ─────
# WHY. The SessionEnd hook only fires on a clean close, only from the day it
# was installed, and on a host in artifacts-only mode it writes no transcript
# at all -- so a Mac accumulates session files that exist in exactly one place,
# ~/.claude/projects, and nowhere else (1.4 GB in 107 files here on the day
# this was written, the largest class of local-only data on it). This walks
# them and runs the SAME worker the hook runs, in full mode, without waiting
# for a SessionEnd.

# session_roots: every directory Claude Code keeps session files in, DEDUPED by
# real path. `~/.claude-personal/projects` is an out-of-store symlink to
# `~/.claude/projects` (claude.nix, sharedDirs: the two identities share one
# store), and CLAUDE_CONFIG_DIR names whichever profile is running, so a naive
# walk would find and archive every file two or three times.
session_roots() {
  local d real seen=""
  for d in "$HOME/.claude/projects" "$HOME/.claude-personal/projects" \
           "${CLAUDE_CONFIG_DIR:+$CLAUDE_CONFIG_DIR/projects}"; do
    [ -n "$d" ] && [ -d "$d" ] || continue
    real="$(cd "$d" 2>/dev/null && pwd -P)" || continue
    case "$seen" in *"|$real|"*) continue ;; esac
    seen="$seen|$real|"
    printf '%s\n' "$real"
  done
}

# backfill_survey <now> <skip id> <titler real path>: classify every session
# file under session_roots, printing one line per verdict for backfill():
#   K<mtime><TAB><size><TAB><id><TAB><path>   pending, archive it
#   U<mtime><TAB><size><TAB><id><TAB><path>   pending unless transcript_cwd
#                                             says it is the titler's
#   T                                         the nested titler's own session
#   C<found> <empty> <self> <live> <done>     the counters, last
# The skip rules and their order are the per-file loop's, unchanged: an empty
# file, the session the command runs inside, one written in the last
# LIVE_SECS, the ledger, then the titler's cwd for whatever is left.
#
# WHY BATCHED (2026-10-21). That loop forked two stats and a ledger grep per
# file, plus head and two jq for every unledgered one, and the titler's own
# sessions are never ledgered -- 450 of the 1,008 session files on the work
# Mac that day, so all 450 reached the cwd test on every run. Measured back
# to back on the real data (314 then 305 pending, as a concurrent backfill
# drained them): `--backfill --count` took 54.3 s real (23.0 s user, 19.0 s
# sys) with the deployed script, 9.2 s with this function's first draft, which
# still streamed 40 lines of every pending file (210 MB, in one awk), and
# 0.25-0.44 s real (0.19 s user, 0.07-0.10 s sys) with this; both gave the
# same counters and the same pending ids against one frozen ledger copy. A
# daily + at-login launchd agent runs it, so the case that has to be cheap is
# the one where nothing is pending.
#
# The pipeline is a fixed number of processes whatever the file count: one
# find + stat per root (`-exec ... {} +` batches the stats), one awk that loads
# the ledger's keys into a hash and drops the skips, and one jq for the titler
# test. That test is transcript_cwd's -- the first non-empty top-level `cwd`
# in the first 40 lines, a line that is not JSON skipped -- with one shortcut
# that cannot change its answer: a line that does not contain the text
# "cwd" cannot carry the key (Claude Code writes keys unescaped), so awk sends
# jq only the FIRST line that does. When that line settles it (it parses and
# has a non-empty cwd: every real transcript), the verdict is final; when no
# line in the 40 contains "cwd", the cwd is empty and the file is pending;
# anything else comes back as U and gets transcript_cwd itself, per file.
backfill_survey() {
  local tab; tab="$(printf '\t')"
  session_roots | while IFS= read -r r; do
      /usr/bin/find "$r" -mindepth 2 -maxdepth 2 -name '*.jsonl' -type f \
        -exec /usr/bin/stat -f "%z${tab}%m${tab}%N" {} + 2>/dev/null
    done \
  | AB_NOW="$1" AB_LIVE="$LIVE_SECS" AB_SKIP="$2" AB_LEDGER="$LEDGER" \
    AB_TIMEOUTS="$TIMEOUT_LIST" AB_REV="$TIMEOUT_REV" AB_BOUND="$SESSION_BOUND" \
    /usr/bin/awk -F "$tab" '
      BEGIN {
        now = ENVIRON["AB_NOW"] + 0; live = ENVIRON["AB_LIVE"] + 0
        skip = ENVIRON["AB_SKIP"]; ledger = ENVIRON["AB_LEDGER"]
        timeouts = ENVIRON["AB_TIMEOUTS"]; rev = ENVIRON["AB_REV"] + 0
        bound = ENVIRON["AB_BOUND"] + 0
        # ledger_add writes id, size, mtime, date, and since 2026-12-02 what
        # the row records: "a" an archive, "t<revision>" a timeout with the
        # bound it ran under as a sixth column. The key is the first three.
        # An archive row settles its key for good. A timeout row holds its
        # session back (PR #51 finding 3: no retry on every switch) only
        # while nothing has changed that could make another try end
        # differently: the same worker revision or a newer one wrote it, and
        # this run is not allowed more time than that one was. So a faster
        # worker (a raised TIMEOUT_REV) tries each once more, and so does the
        # remedy the timeout line prints, a run with ARCHIVE_SESSION_BOUND
        # raised; the default runs after it are held back again.
        while ((getline row < ledger) > 0) {
          n = split(row, k, "\t")
          if (n < 4) continue
          key = k[1] "\t" k[2] "\t" k[3]
          if (n == 4) { old[key] = 1; oldrows[k[1] "\t" k[2]]++ }
          else if (substr(k[5], 1, 1) != "t") done[key] = 1
          else if (substr(k[5], 2) + 0 >= rev && k[6] + 0 >= bound) done[key] = 1
        }
        close(ledger)
        # Rows from before that column (four fields) do not say which they
        # are, and a timeout was written exactly like an archive. Those
        # timeouts are also in timed-out.tsv (id, size, bound, date; rows
        # with a fifth field are newer and the ledger speaks for them). When
        # every unmarked ledger row a session has at this size is such a
        # timeout, it was never archived and is pending. Counted by id and
        # size: timed-out.tsv does not carry the mtime, and the two rows of
        # one timeout were written a moment apart, so their dates need not
        # match (one of the 35 pairs on the personal Mac on 2026-12-02 did not). The
        # count is used for unmarked rows only, so it cannot loop: the retry
        # writes a marked row for the exact key, which settles it whatever
        # the two files say. What it cannot do is retry a session whose
        # timed-out.tsv row is gone; that one stays held back.
        while ((getline row < timeouts) > 0)
          if (split(row, k, "\t") == 4) stale[k[1] "\t" k[2]]++
        close(timeouts)
      }
      {
        size = $1; mtime = $2
        path = substr($0, length($1) + length($2) + 3)
        id = path; sub(/^.*\//, "", id)
        if (id != ".jsonl") sub(/\.jsonl$/, "", id)
        n_found++
        if (size + 0 == 0) { n_empty++; next }
        if (skip != "" && id == skip) { n_self++; next }
        if (now - mtime < live) { n_live++; next }
        key = id "\t" size "\t" mtime
        if ((key in done) || ((key in old) && oldrows[id "\t" size] > stale[id "\t" size])) { n_done++; next }
        print "F" mtime "\t" size "\t" id "\t" path
        for (n = 0; n < 40 && (getline row < path) > 0; n++)
          if (index(row, "\"cwd\"")) { print "L" row; break }
        close(path)
        print "E"
      }
      END { print "C" (n_found + 0) " " (n_empty + 0) " " (n_self + 0) " " (n_live + 0) " " (n_done + 0) }' \
  | jq -nR -r --arg a "$3" --arg b "$TITLER_DIR" '
      # State per file: e its entry, s whether its "cwd" line came, out the
      # one line to print, c the cwd its "cwd" line carried. The verdict is
      # printed at E, the end of the file.
      foreach inputs as $l ({e: null, s: false, out: null};
        ($l[0:1]) as $k
        | if $k == "C" then .out = $l
          elif $k == "F" then {e: $l[1:], s: false, out: null}
          elif $k == "L" then .s = true
            | ([$l[1:] | fromjson? // empty | .cwd? // empty | select(. != "")] | .[0]) as $c
            | .c = $c | .out = null
          elif .c != null then
            .out = (if (.c | if type == "string" then . else tojson end
                        | . == $a or . == $b)
                    then "T" else "K" + .e end)
          elif .s then .out = "U" + .e
          else .out = "K" + .e
          end;
        .out // empty)' 2>/dev/null
}

# transcript_cwd <file>: the cwd the session ran in, from the first record that
# carries one -- the exact rule backfill_survey shortcuts, run per file only
# for the rare transcript its shortcut cannot settle. Only the head is read;
# `fromjson? // empty` tolerates a line that is not JSON.
transcript_cwd() {
  head -n 40 "$1" 2>/dev/null \
    | jq -R 'fromjson? // empty' 2>/dev/null \
    | jq -rs 'map(.cwd? // empty) | map(select(. != "")) | (.[0] // "")' 2>/dev/null
}

# ledger_add <id> <size> <mtime> <what> [<bound>]: the idempotence key, read
# back by backfill_survey, and what the row records: "a" for an archive,
# "t<revision>" with the bound for a timeout. A session whose file has since
# grown does not match and is archived again, which is what makes archiving a
# still-open session safe.
ledger_add() {
  mkdir -p "$STATE_DIR" 2>/dev/null
  chmod 700 "$STATE_DIR" 2>/dev/null || true
  if [ -n "${5:-}" ]; then
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$4" "$5" >> "$LEDGER" 2>/dev/null || true
  else
    printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$4" >> "$LEDGER" 2>/dev/null || true
  fi
}

backfill() {
  local dry=0 count_only=0 quiet=0 maxn=0 budget="${ARCHIVE_BACKFILL_BUDGET:-0}"
  # The session WE are running inside, so a `--backfill` typed into a live
  # session does not archive that session's own half-written transcript.
  # Claude Code exports this for every child process.
  local skip_id="${ARCHIVE_SKIP_SESSION:-${CLAUDE_CODE_SESSION_ID:-}}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) dry=1 ;;
      --count)   count_only=1 ;;
      --quiet)   quiet=1 ;;
      --max)     [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { printf 'archive-conversation --backfill: --max needs a value\n' >&2; return 0; }; shift; maxn="$1" ;;
      --budget)  [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { printf 'archive-conversation --backfill: --budget needs a value\n' >&2; return 0; }; shift; budget="$1" ;;
      *) printf 'archive-conversation --backfill: unknown argument %s\n' "$1" >&2; return 0 ;;
    esac
    shift
  done
  # Resolve the titler's binary ONCE for the whole run and EXPORT it, because
  # each session's worker is its own process: without this a backfill of 106
  # sessions paid 106 relinks, which the suite caught at three sessions and
  # three relinks. Exporting is safe HERE and nowhere else -- it lives for one
  # command, seconds to minutes, where the bundle cannot be replaced
  # underneath it; a value inherited by a child started HOURS later could pin
  # that child to a build the updater had already replaced, which is why
  # scripts/lib/claude-bin.sh does not export by default.
  #
  # AFTER the argument loop, and not for a dry run (PR #64 review): resolving
  # builds or relinks a ClaudeCode.app bundle, and `--dry-run` promises no
  # writes.
  if [ "$dry" -eq 0 ] && [ "$count_only" -eq 0 ]; then
    SC_CLAUDE_BIN="$(sc_claude_bin)"; export SC_CLAUDE_BIN
  fi
  say() { [ "$quiet" -eq 1 ] || printf '%s\n' "$*"; log "backfill: $*"; }

  # 0700: missing-artifacts.tsv holds the Artifact calls' own titles, which are
  # transcript content, and timed-out.tsv holds session ids (PR #51 review,
  # finding 6). Asserted on every run rather than only at creation, so a
  # directory made by an earlier version is tightened too.
  mkdir -p "$STATE_DIR" 2>/dev/null || { say "cannot create $STATE_DIR"; return 0; }
  chmod 700 "$STATE_DIR" 2>/dev/null || true

  # The titler directory's path, resolved when it happens to exist. The
  # comparison below runs UNCONDITIONALLY (PR #51 review, finding 2): this was
  # `[ -d "$TITLER_DIR" ] && titler_real=...` with the skip gated on the
  # result being non-empty, so the whole rule switched itself off whenever the
  # directory was absent -- which is precisely the state after a `rm -rf
  # ~/.cache`, after the first boot of a fresh Mac, and between a titler call
  # and the directory being made. Measured: with the directory present the
  # same fixture counted 0 pending, with it removed, 1. The titler sessions it
  # then archives are the ones that breed one more per run.
  local titler_real="$TITLER_DIR"
  [ -d "$TITLER_DIR" ] && titler_real="$(cd "$TITLER_DIR" && pwd -P)"

  # ── Survey: batched, so a run with nothing to do costs a few processes ─────
  local now line f cwd
  local n_found=0 n_live=0 n_self=0 n_titler=0 n_done=0 n_empty=0
  local todo=()
  now="$(date +%s)"
  while IFS= read -r line; do
    case "$line" in
      K*) todo+=("${line#K}") ;;
      T)  n_titler=$((n_titler + 1)) ;;
      U*) # The shortcut could not settle it: the exact rule, for this file.
          IFS=$'\t' read -r _ _ _ f <<<"${line#U}"
          cwd="$(transcript_cwd "$f")"
          if [ "$cwd" = "$titler_real" ] || [ "$cwd" = "$TITLER_DIR" ]; then
            n_titler=$((n_titler + 1))
          else
            todo+=("${line#U}")
          fi ;;
      C*) read -r n_found n_empty n_self n_live n_done <<<"${line#C}" ;;
    esac
  done < <(backfill_survey "$now" "$skip_id" "$titler_real")

  if [ "$count_only" -eq 1 ]; then printf '%s\n' "${#todo[@]}"; return 0; fi
  if [ "${#todo[@]}" -eq 0 ]; then
    # Silent when there is nothing to do: this runs on every switch.
    log "backfill: nothing to archive ($n_found found, $n_done in the ledger, $n_live still open, $n_self this session, $n_titler titler, $n_empty empty)"
    return 0
  fi

  # Single-flight: the switch's activation entry, a hand-run `--backfill` and a
  # second terminal can overlap, and two runs archiving one session file would
  # each write the same destination and each append a ledger row.
  if [ "$dry" -eq 0 ]; then
    single_flight_lock "$BACKFILL_LOCK" || {
      say "another backfill (pid ${SFL_PID:-?}) is in progress — skipping this one"
      return 0
    }
    trap 'single_flight_release "$BACKFILL_LOCK"' EXIT
  fi

  resolve_dests backfill

  # ── A run that cannot list the artifacts folder leaves artifacts alone ────
  # Measured 2026-10-21 (macOS 27.2) with a throwaway launchd agent whose
  # program was /bin/sh, the shape of every agent in services.nix: `ls` of any
  # Google Drive or iCloud directory fails with EPERM ("Operation not
  # permitted"), and so does reading a file ANOTHER process wrote, while
  # creating a file, reading back one the same job created, rm and mkdir all
  # work. The transcript write (mktemp + mv under a fresh name) therefore works
  # from launchd and the artifact export does not: artifact_publish_into_root's
  # collision search globs "<root>/<base> (*).<ext>" (a listing) and reads the
  # existing copy to compare digests, so both fail and every artifact already
  # in the folder -- a resumed session re-archived -- would be written again
  # as a " (2)" duplicate. So when the root cannot be listed (the by-project
  # layout's folders sit under it, so it is the probe for both layouts), a
  # session whose transcript carries an Artifact call is neither archived nor
  # ledgered here, and the next run that CAN list it archives it: the switch,
  # which runs from a terminal holding the grant, or a hand run. `--count`
  # returned above, so it still counts them: they are unarchived.
  local n_art_wait=0 keep=() e f_e
  if [ -d "$ART_ROOT" ] && ! /bin/ls "$ART_ROOT" >/dev/null 2>&1; then
    for e in "${todo[@]}"; do
      IFS=$'\t' read -r _ _ _ f_e <<<"$e"
      # The spelling Claude Code writes for the call (checked read-only
      # against the 69 transcripts here that carry one); a transcript that
      # only quotes it has it JSON-escaped (\"name\") and does not match.
      if LC_ALL=C grep -qF '"name":"Artifact"' "$f_e" 2>/dev/null; then
        n_art_wait=$((n_art_wait + 1))
      else
        keep+=("$e")
      fi
    done
    # Not "${keep[@]}" unguarded: under bash 3.2 (launchd's /bin/bash) an
    # empty array expanded under `set -u` is an unbound-variable error.
    todo=()
    [ "${#keep[@]}" -eq 0 ] || todo=("${keep[@]}")
    if [ "$n_art_wait" -gt 0 ]; then
      say "backfill: $n_art_wait session(s) with artifacts left for the next run: this process cannot list $ART_ROOT (macOS's file-provider permission refuses a launchd agent a listing); the next switch or a terminal run archives them"
    fi
    [ "${#todo[@]}" -gt 0 ] || return 0
  fi

  say "backfill: ${#todo[@]} session(s) to archive into $DRIVE_DIR ($n_found found, $n_done already archived, $n_live still open, $n_self this session)"
  if [ "$dry" -eq 1 ]; then
    say "dry run; re-run without --dry-run to archive these"
    return 0
  fi

  local result t0 entry rc n_ok=0 n_fail=0 n_defer=0 t_start t_len
  local md_total=0 jsonl_total=0 art_total=0 miss_total=0 side_total=0
  result="$(mktemp "${TMPDIR:-/tmp}/archive-backfill.XXXXXX")" || return 0
  t0="$(date +%s)"
  # Oldest first: a bounded run archives the sessions at most risk of being
  # lost (the ones nothing has touched in longest) before the recent ones.
  while IFS= read -r entry; do
    IFS=$'\t' read -r mtime size id f <<<"$entry"
    if [ "$maxn" -gt 0 ] && [ "$n_ok" -ge "$maxn" ]; then n_defer=$((n_defer + 1)); continue; fi
    if [ "$budget" -gt 0 ] && [ "$(( $(date +%s) - t0 ))" -ge "$budget" ]; then
      n_defer=$((n_defer + 1)); continue
    fi
    t_start="$(date +%s)"
    rc=0
    # The same worker the hook runs, in FULL mode, bounded: a transcript is
    # arbitrarily large and the worker makes one `claude -p` call, so one
    # pathological session must not take the whole run (or the switch) with it.
    run_bounded "$SESSION_BOUND" env \
      ARCHIVE_TIMESTAMP="$mtime" \
      ARCHIVE_RESULT="$result" \
      ARCHIVE_MISSING_LIST="$MISSING_LIST" \
      bash "$0" --worker "$f" "$id" "" || rc=$?
    t_len="$(( $(date +%s) - t_start ))"
    if [ "$rc" -eq 124 ]; then
      # LEDGERED ANYWAY (PR #51 review, finding 3). Leaving a timed-out
      # session unrecorded means a transcript that cannot finish inside its
      # bound sits at the HEAD of the oldest-first queue and is retried on
      # every switch for ever, burning the whole 300 s budget before any
      # session behind it is reached -- the arrears would then never drain.
      # The row is keyed by size and mtime like any other, so the moment the
      # file changes it is tried again, and the id is recorded here so the
      # summary can name it and a human can run it with a raised
      # ARCHIVE_SESSION_BOUND: the row records the bound it ran under, and a
      # run allowed more time than that is not held back by it (until
      # 2026-12-02 it was, so the printed remedy archived nothing). This is
      # the one case where a ledger row does NOT mean "archived", which is
      # why the row says so and is written to its own file too.
      n_fail=$((n_fail + 1))
      mkdir -p "$STATE_DIR" 2>/dev/null
      printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$size" "$SESSION_BOUND" \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$TIMEOUT_REV" >> "$TIMEOUT_LIST" 2>/dev/null || true
      ledger_add "$id" "$size" "$mtime" "t$TIMEOUT_REV" "$SESSION_BOUND"
      say "  ${id:0:8}  TIMED OUT after ${SESSION_BOUND}s (${size}B) — recorded so it is not retried every switch; re-run it with a raised ARCHIVE_SESSION_BOUND"
      continue
    fi
    # Counts only, never a file name — see worker_result.
    local r_md r_jsonl r_art r_miss r_side
    IFS=$'\t' read -r _ r_md r_jsonl r_art r_miss r_side < <(LC_ALL=C grep -F "$id	" "$result" 2>/dev/null | tail -1)
    r_md="${r_md:-0}"; r_jsonl="${r_jsonl:-0}"; r_art="${r_art:-0}"; r_miss="${r_miss:-0}"; r_side="${r_side:-0}"
    if [ "$r_md" -eq 0 ] && [ "$r_art" -eq 0 ]; then
      # Nothing written: an empty render (a session with no user/assistant
      # turns). Recorded all the same, so it is not re-attempted every run.
      say "  ${id:0:8}  nothing to archive (empty render), ${t_len}s"
    else
      say "  ${id:0:8}  md ${r_md}B + jsonl ${r_jsonl}B, ${r_art} artifact(s), ${r_miss} missing, ${r_side} sidecar(s), ${t_len}s"
    fi
    md_total=$((md_total + r_md)); jsonl_total=$((jsonl_total + r_jsonl))
    art_total=$((art_total + r_art)); miss_total=$((miss_total + r_miss))
    side_total=$((side_total + r_side))
    n_ok=$((n_ok + 1))
    ledger_add "$id" "$size" "$mtime" a
  done < <(printf '%s\n' "${todo[@]}" | LC_ALL=C sort -n)
  rm -f "$result"

  say "backfill done: $n_ok archived (${md_total}B markdown + ${jsonl_total}B transcripts), $art_total artifact(s) exported, $miss_total artifact file(s) no longer on disk, $side_total sidecar(s), $n_fail timed out, $n_defer deferred to the next run, $(( $(date +%s) - t0 ))s"
  [ "$miss_total" -gt 0 ] && say "  the artifacts whose file is gone are listed in $MISSING_LIST (titles are transcript content, so they are written there rather than printed)"
  [ "$n_fail" -gt 0 ] && say "  the $n_fail session(s) that timed out are listed in $TIMEOUT_LIST; they are ledgered so they are not retried every switch -- re-run with ARCHIVE_SESSION_BOUND raised to archive them"
  return 0
}

# ── Import artifacts placed in a directory by hand (2026-09-20) ──────────────
# The backfill can only copy an artifact whose recorded file_path still exists.
# For the rest, a session downloads the published pages into one directory and
# this files them under the same convention, so a hand-recovered artifact is
# indistinguishable from a hooked one. Idempotent: a byte-identical target is
# left alone (export_artifact), and unrelated text beside it is not rewritten.
artifacts_from() {
  local dir="${1:-}" dry="${2:-0}" f n=0 outcome
  [ -n "$dir" ] && [ -d "$dir" ] || { printf 'archive-conversation --artifacts-from: not a directory: %s\n' "$dir" >&2; return 0; }
  resolve_dests import
  local layout="${ARCHIVE_ARTIFACTS_LAYOUT:-${SC_ARTIFACTS_LAYOUT:-flat}}"
  local art_dir="$ART_ROOT"
  [ "$layout" = "by-project" ] && art_dir="$ART_ROOT/imported"
  while IFS= read -r -d '' f; do
    artifact_supported_type "$f" || continue
    n=$((n + 1))
    if [ "$dry" -eq 1 ]; then
      printf '  would import: %s -> %s\n' "$(basename "$f")" "$(artifact_flat_name "$f")"
      continue
    fi
    export_artifact "$f" "$art_dir" import >/dev/null
    outcome="$EXPORT_ARTIFACT_OUTCOME"
    printf '  %-9s %s\n' "$outcome" "$(artifact_flat_name "$f")"
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -type f -print0 2>/dev/null)
  if [ "$n" -eq 0 ]; then
    printf 'archive-conversation --artifacts-from: no supported artifact files in %s\n' "$dir"
  else
    printf '%s file(s) seen, %s copied, %s sidecar(s) written, into %s\n' "$n" "$EXPORTED" "$SIDECARS" "$art_dir"
    log "artifacts-from: $n seen, $EXPORTED copied, $SIDECARS sidecars, from $dir"
  fi
  return 0
}

# ── Install mode: register this hook in ~/.claude/settings.json (idempotent) ─
# Called from the work host's default.nix activation. Strips any
# prior registration of our command before re-adding (no duplication across
# switches); other hook events are preserved, and a malformed settings.json is
# left untouched.
if [ "${1:-}" = "--install-hook" ]; then
  command -v jq >/dev/null 2>&1 || { echo "  archive-conversation: jq not found" >&2; exit 1; }
  # Optional second arg --artifacts-only registers the reduced variant
  # (the personal Mac): artifacts exported, transcripts never written. Either variant
  # replaces any prior registration of this script (prefix match), so a host
  # can switch modes on a rebuild without duplicating hooks.
  hook_cmd="$HOOK_CMD"
  [ "${2:-}" = "--artifacts-only" ] && hook_cmd="$HOOK_CMD --artifacts-only"
  settings="$HOME/.claude/settings.json"
  mkdir -p "$HOME/.claude"
  [ -f "$settings" ] || printf '{}\n' > "$settings"
  tmp="$(mktemp "${settings}.XXXXXX")"
  if jq --arg cmd "$hook_cmd" --arg base "$HOOK_CMD" '
        .hooks = (.hooks // {})
        | .hooks.SessionEnd = (
            ((.hooks.SessionEnd // [])
              | map(select(((.hooks // []) | any((.command? // "") | startswith($base))) | not)))
            + [ { matcher: "*", hooks: [ { type: "command", command: $cmd, timeout: 30 } ] } ]
          )
      ' "$settings" > "$tmp" 2>/dev/null; then
    mv "$tmp" "$settings"
    echo "  archive-conversation: SessionEnd hook registered in $settings (${hook_cmd##*/})"
  else
    rm -f "$tmp"
    echo "  archive-conversation: WARNING could not update $settings (invalid JSON?) — left as-is" >&2
    exit 1
  fi
  exit 0
fi

# ── Worker mode (re-exec from the dispatcher, and from the backfill) ─────────
if [ "${1:-}" = "--worker" ]; then
  run_worker "${2:-}" "${3:-}" "${4:-}"
  exit 0
fi

# ── Backfill / import modes (run by hand, and once per switch) ───────────────
case "${1:-}" in
  --backfill)       shift; backfill "$@"; exit 0 ;;
  --artifacts-from) shift
                    _afdir="${1:-}"; shift || true
                    _afdry=0; [ "${1:-}" = "--dry-run" ] && _afdry=1
                    artifacts_from "$_afdir" "$_afdry"; exit 0 ;;
  # The header, however long it is: a hardcoded line range silently truncated
  # or over-ran the moment a paragraph moved. Same idiom as every sibling.
  -h|--help)        awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
esac

# ── Dispatcher mode (invoked by Claude Code as the SessionEnd hook) ──────────
# Skip when we are the nested `claude -p` title session (see CLAUDE_ARCHIVE_SKIP).
[ -n "${CLAUDE_ARCHIVE_SKIP:-}" ] && exit 0

MODE=""
[ "${1:-}" = "--artifacts-only" ] && MODE="artifacts-only"

payload="$(cat 2>/dev/null || true)"
transcript_path="$(printf '%s' "$payload" | jq -r '.transcript_path // empty' 2>/dev/null)"
session_id="$(printf '%s' "$payload" | jq -r '.session_id // empty' 2>/dev/null)"
[ -n "$transcript_path" ] && [ -f "$transcript_path" ] || exit 0

# Detach so session exit is never delayed by the render + LLM title call.
nohup "$0" --worker "$transcript_path" "$session_id" "$MODE" >/dev/null 2>&1 </dev/null &
exit 0
