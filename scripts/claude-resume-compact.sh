#!/usr/bin/env bash
# claude-resume-compact: make every resume of a large Claude Code session
# start from a summary.
#
# The built-in dialog's own thresholds are
# CLAUDE_CODE_RESUME_THRESHOLD_MINUTES=70 and
# CLAUDE_CODE_RESUME_TOKEN_THRESHOLD=100000. In short:
# Claude Code resends the whole conversation every turn, so the policy here
# is that a resume ALWAYS starts from a summary above the token threshold --
# the PreCompact hook makes every compaction a full context transplant, so
# the resumed session runs on a fraction of the tokens.
#
# HOW. claude-launch calls this before an interactive `-c` / `-r <session>`:
#   pick [<id>|<name>|<path>]   print the transcript that resume will load
#                               (no argument: --continue's pick, the newest
#                               session of the current directory)
#   measure <transcript>        print tokens, idle minutes and the name;
#                               exit 0 when the session is above BOTH
#                               thresholds, 1 when not, 2 when unreadable
#   precompact <transcript>     run `claude -p --resume <id> "/compact"`, so
#                               the interactive resume opens on the summary;
#                               exit 3 when Claude Code refused because the
#                               session began on another login (cmd_precompact)
# The headless pass is the only way in: "/compact" as the initial message of
# the interactive resume persisted nothing to the transcript in three
# pty-harness runs, while a /compact typed into a running session does
# persist its boundary and summary.
#
# A session's live context (cmd_measure) is the usage of its last assistant
# message (input + cache_creation + cache_read tokens), or
# compactMetadata.postTokens when a compaction came after that message: a
# session closed right after /compact would otherwise measure at its
# pre-compaction size and be compacted twice. Idle time is the last user or
# assistant timestamp, as the dialog does. Thresholds are read from the
# shell, then the settings floor's env (claude-settings.base.json), then
# Claude Code's own defaults, so one pair of numbers governs the launcher
# and the dialog.
set -uo pipefail

cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

# Anthropic's ClaudeCode.app rather than the version-named binary (2026-09-20;
# `sc_claude_bin` in scripts/lib/claude-bin.sh carries the reason and every
# fallback, and answers a bare `claude` on any failure). This pass is HEADLESS
# -- `claude -p` with no terminal of its own -- which is the context rule (3)
# of "Permissions that survive Claude Code updates" says must exec what
# claude-tcc prints. The library is SOURCED here but only CALLED from
# cmd_precompact, so `pick` and `measure` -- which claude-launch runs before
# every large resume, and which start no session at all -- pay nothing;
# `sc_claude_bin` memoises, so the one pass that needs it resolves once.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# The fallback is DEFINED FIRST and the library then replaces it: the other
# way round, the definition below would have overridden the real one on every
# Mac that has the library -- silently, and the tests would still have passed
# because a bare `claude` is also what the fallback answers.
sc_claude_bin() { printf 'claude\n'; }
# shellcheck source=lib/claude-bin.sh
[ -r "$_LIBDIR/claude-bin.sh" ] && . "$_LIBDIR/claude-bin.sh"
unset _LIBDIR
settings="$cfg/settings.json"
LOG="$HOME/.cache/system-config/claude-resume-compact.log"

log() {
  mkdir -p "${LOG%/*}" 2>/dev/null
  if [ -f "$LOG" ] && [ "$(stat -f %z "$LOG" 2>/dev/null || echo 0)" -gt 5242880 ]; then mv -f "$LOG" "$LOG.1"; fi
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG" 2>/dev/null
}

setting_env() {  # setting_env NAME DEFAULT: the shell, else the settings floor's env, else DEFAULT
  local v="${!1:-}"
  [ -n "$v" ] || v="$(jq -r --arg k "$1" '.env[$k] // empty' "$settings" 2>/dev/null)"
  printf '%s' "${v:-$2}"
}

# Claude Code names a project's folder after its directory with every character
# that is not a letter or a digit turned into a hyphen (read off the folders:
# `ios_app_patcher` is kept under `...-ios-app-patcher`). Until 2026-12-10 only
# `/` and `.` were mapped here, so in a directory with an underscore or a space
# `pick` found nothing and the resume was neither compacted nor routed.
project_dir() { printf '%s/projects/%s' "$cfg" "$(printf '%s' "$PWD" | sed 's#[^A-Za-z0-9]#-#g')"; }

newest() {  # newest of the files given on stdin, one path per line
  while IFS= read -r p; do
    [ -f "$p" ] && printf '%s\t%s\n' "$(stat -f %m "$p" 2>/dev/null || echo 0)" "$p"
  done | sort -rn | head -1 | cut -f2-
}

cmd_pick() {
  local dir want="${1:-}" f=""
  dir="$(project_dir)"
  if [ -z "$want" ] || [ "$want" = "--continue" ]; then
    f="$(ls "$dir"/*.jsonl 2>/dev/null | newest)"
  elif [ -f "$want" ]; then
    f="$want"
  elif printf '%s' "$want" | /usr/bin/grep -q -E '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'; then
    f="$dir/$want.jsonl"
    [ -f "$f" ] || f="$(ls "$cfg"/projects/*/"$want.jsonl" 2>/dev/null | newest)"
  else
    # a session name: the newest transcript of this directory carrying it
    f="$(/usr/bin/grep -l -F -e "\"agentName\":\"$want\"" -e "\"customTitle\":\"$want\"" "$dir"/*.jsonl 2>/dev/null | newest)"
  fi
  [ -n "$f" ] && [ -f "$f" ] || return 1
  printf '%s\n' "$f"
}

cmd_measure() {
  local t="${1:-}" tok_thr min_thr m tokens idle
  [ -n "$t" ] && [ -r "$t" ] || return 2
  tok_thr="$(setting_env CLAUDE_CODE_RESUME_TOKEN_THRESHOLD 100000)"
  min_thr="$(setting_env CLAUDE_CODE_RESUME_THRESHOLD_MINUTES 70)"
  m="$(jq -n -R -r --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    reduce (inputs | fromjson? // empty) as $e (
      {n: 0, a: null, aline: 0, b: null, bline: 0, ts: null, name: null};
      .n += 1
      | if $e.type == "assistant" and ($e.isSidechain != true) and ($e.message.usage != null)
        then .a = $e.message.usage | .aline = .n | .ts = ($e.timestamp // .ts)
        elif $e.type == "user" and ($e.isSidechain != true)
        then .ts = ($e.timestamp // .ts)
        elif $e.type == "system" and $e.subtype == "compact_boundary"
        then .b = $e.compactMetadata | .bline = .n
        elif $e.type == "agent-name" then .name = $e.agentName
        elif $e.type == "custom-title" then .name = $e.customTitle
        else . end)
    | (.bline > .aline) as $post
    | (if $post then (.b.postTokens // 0)
       else ((.a.input_tokens // 0) + (.a.cache_creation_input_tokens // 0) + (.a.cache_read_input_tokens // 0)) end) as $tokens
    | (if .ts then ((($now | fromdateiso8601) - (.ts | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)) / 60 | floor) else -1 end) as $idle
    | "tokens=\($tokens) idle_min=\($idle) post_compact=\($post) name=\(.name // "")"
  ' "$t" 2>/dev/null)" || return 2
  [ -n "$m" ] || return 2
  printf '%s threshold_tokens=%s threshold_min=%s\n' "$m" "$tok_thr" "$min_thr"
  tokens="${m#tokens=}"; tokens="${tokens%% *}"
  idle="${m#*idle_min=}"; idle="${idle%% *}"
  [ "$idle" -ge 0 ] 2>/dev/null || return 1
  [ "$tokens" -ge "$tok_thr" ] 2>/dev/null && [ "$idle" -ge "$min_thr" ] 2>/dev/null
}

cmd_precompact() {
  local t="${1:-}" id s pid start rc off said allow
  [ -n "$t" ] && [ -f "$t" ] || return 2
  id="$(basename "$t" .jsonl)"
  # A session that is live in another window must not be written to from here
  # (the interactive resume itself refuses or forks in that case).
  for s in "$cfg"/sessions/*.json; do
    [ -f "$s" ] || continue
    [ "$(jq -r '.sessionId // empty' "$s" 2>/dev/null)" = "$id" ] || continue
    pid="$(jq -r '.pid // empty' "$s" 2>/dev/null)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      echo "claude-resume-compact: session $id is live (pid $pid); not compacting a running session" >&2
      return 1
    fi
  done
  start=$(date +%s)
  log "precompact $id start (cwd $PWD)"
  # CLAUDE_ARCHIVE_SKIP: the headless pass must not archive the conversation
  # (that is the interactive session's SessionEnd hook's job, once).
  #
  # --strict-mcp-config + an empty --mcp-config loads NONE of the user's MCP
  # servers (2026-09-20, the same form archive-conversation.sh's titler has
  # used since it was written). Summarising a transcript calls no tool, so
  # every server this pass started was pure cost: a slower start, a 30 s
  # MCP_TIMEOUT wait on anything slow to connect, and -- while the three
  # OAuth servers still went through mcp-remote -- a browser page opened by
  # the proxy itself whenever its cached grant could not be refreshed, behind
  # a run with no human in front of it. `claude-launch` runs this before every
  # large resume, so it was one of the busiest headless call sites on the Mac.
  #
  # ANOTHER LOGIN'S SESSION. Since Claude Code 2.1.341 a headless resume on a
  # login other than the one the session began on stops before it sends
  # anything. Measured 2026-12-21 on 2.1.353 with both of this fleet's logins:
  # exit 1 and "Failed to resume session: This session was started with
  # another account, and this run would send its history using <account>
  # (<organization>), whose organization's admins may be able to read it."
  # Both logins share one projects folder here, so that is every resume the
  # router or the owner moves to the other login, the hold notice's own advice
  # included. The pass does not override it: whether a conversation's history
  # goes to the other account is the owner's answer, and the interactive
  # resume that follows asks for it. It is reported as its own status (3) so
  # the launcher can say why there was no summary. CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH=1
  # is the owner saying yes in advance: it adds --allow-account-switch (the
  # same run then exited 0).
  # The run writes straight into the log, as it always did, so a pass that is
  # interrupted leaves what Claude Code said there and no file of its own; the
  # refusal is then looked for in what this run added (the log's size before
  # it). grep counts rather than stopping at the first match: under pipefail a
  # reader that stops early makes the pipeline's status tail's 141.
  off="$(/usr/bin/wc -c < "$LOG" 2>/dev/null | /usr/bin/tr -d ' ')"
  case "$off" in ''|*[!0-9]*) off=0 ;; esac
  allow=""; [ "${CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH:-0}" = 1 ] && allow=1
  CLAUDE_ARCHIVE_SKIP=1 CLAUDE_RESUME_COMPACTING=1 \
    "$(sc_claude_bin)" -p --resume "$id" ${CLAUDE_RESUME_COMPACT_MODEL:+--model "$CLAUDE_RESUME_COMPACT_MODEL"} ${allow:+--allow-account-switch} \
      --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
      --output-format text "/compact" >>"$LOG" 2>&1
  rc=$?
  # 3 is this script's word for the refusal alone: a 3 of Claude Code's own
  # is an ordinary failure.
  [ "$rc" -eq 3 ] && rc=1
  if [ "$rc" -ne 0 ]; then
    said="$(/usr/bin/tail -c "+$(( off + 1 ))" "$LOG" 2>/dev/null \
            | /usr/bin/grep -c 'Failed to resume session: This session was started with another account')"
    if [ "${said:-0}" -gt 0 ] 2>/dev/null; then
      rc=3
      echo "claude-resume-compact: this session began on the other Claude login, and Claude Code does not send a session's history to a different account from a headless run; the resume itself will ask (CLAUDE_RESUME_ALLOW_ACCOUNT_SWITCH=1 allows the summary pass)" >&2
    fi
  fi
  log "precompact $id done rc=$rc in $(( $(date +%s) - start ))s"
  return $rc
}

case "${1:-}" in
  pick)       shift; cmd_pick "$@" ;;
  measure)    shift; cmd_measure "$@" ;;
  precompact) shift; cmd_precompact "$@" ;;
  *) echo "usage: claude-resume-compact pick [<id>|<name>|<path>] | measure <transcript> | precompact <transcript>" >&2; exit 64 ;;
esac
