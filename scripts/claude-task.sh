#!/usr/bin/env bash
# claude-task: hand a development task to Claude and get on with something
# else. Dispatches a BACKGROUND Claude Code session (`claude --bg`) in a repo;
# the session moves itself into a git worktree under .claude/worktrees/<name>
# before its first edit, so any number of tasks run side by side without
# touching each other or the checkout you are working in, and a finished
# session commits, pushes and opens a draft PR on its own (Claude Code's
# work-preservation rule for background sessions; it never merges). Watch the
# fleet with `claude agents` (peek, answer a question, attach, stop) or
# `claude logs <id>`; `claude attach <id>` takes a session over in the terminal.
#
# The session gets one sentence pointing it at ~/.claude/rules/dev-workflow.md
# (plan, small verified steps, proof by effect, fresh-context review, draft
# PR), then a blank line, then the task text. The sentence comes first so the
# prompt can never start with a dash. There has been no dev-task skill since
# 2026-11-30, so the rule file is the whole workflow; a repo carrying the
# employer's own AI harness no longer gets that harness's command chosen for
# it here.
#
# Usage: claude-task [--when-spare] [--over] [-r repo] [-n name] [-m model] [-e effort] [-p mode] [--] "<task>"
#   -r  repo directory (default: the current directory; must be a git checkout)
#   -n  session and worktree name (default: a slug of the task)
#   -m  model alias for the session (default: opus, see below; fable for a
#       task that is mostly judgment, sonnet for a small crisp one)
#   -e  effort level (default: the per-model floor in the settings, opus high)
#   -p  permission mode (default: auto, so the classifier reviews actions and
#       the session can run unattended; use `default` to be asked)
#   -l  list this machine's background sessions and exit
#   --when-spare  file the task in the spare queue (`fleet spare add`) instead
#       of dispatching it; `fleet spare run` starts it later, while an account
#       has allowance that would otherwise expire unused
#   --over  dispatch although the router holds every login (a hold is the
#       owner's reserve; a person may pass it)
#
# FLEET (2026-11-30). Dispatching asks `fleet route --role implement
# --delegated --prefer-tool claude` which login runs the session, and which
# model and effort: the login always, the model and effort only when no -m or
# -e was given. The answer is a fail-open one (lib/fleet-ask.sh): no `fleet`,
# `fleet pause`, a call over ~2 s or status 1 and the dispatch is what it was.
# The router holding every login (status 3) stops the dispatch with the
# reason, unless --over.
#
# FLEET_REQUIRE_ROUTE=1 turns the fail-open into a refusal. `fleet spare run`
# (a launchd job with no CLAUDE_CONFIG_DIR) sets it: a session started when
# the route timed out or failed would run on the extended login whatever its
# state, which is the reserve the policy holds. Under it, a dispatch the router
# did not place on a login exits 75 (EX_TEMPFAIL: try again later) and starts
# nothing; status 3 stays 3. Both tell the caller to leave the task queued.
#
# Why Opus is the default (2026-09-05): the settings default is Fable 5.1,
# and a fleet of unattended sessions on Fable spends the family's window on
# work that does not need it (see ~/.claude/rules/model-routing.md). Measured
# in a scratch repo: an Opus session in auto mode at medium effort ran a task
# to a committed worktree branch with no prompts, same as Fable had on
# 2026-09-02; with `-m haiku` the session printed "auto mode unavailable for
# this model", fell back to manual mode and blocked on a `git commit` prompt
# until someone answered it in `claude agents`. Sonnet passed the same test
# (auto mode on, committed in 20 s), so `-m sonnet` is fine for a small crisp
# task; Opus stays the default because an unattended session also has to
# debug its own failures.
set -euo pipefail

repo="$PWD"; name=""; model="opus"; effort=""; mode="auto"
model_given=0; effort_given=0; when_spare=0; over=0
# `-l` lists the fleet, and it is a process this fleet starts: it runs out of
# the bundle like every other one, so no version-named path is ever what TCC
# records (2026-09-20, PR #64 review). So does the dispatch, further down.
# `sc_claude_bin` answers a bare `claude` on any failure, so neither can stop
# working because of it.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
sc_claude_bin() { printf 'claude\n'; }   # replaced by the library below
# shellcheck source=lib/claude-bin.sh
[ -r "$_LIBDIR/claude-bin.sh" ] && . "$_LIBDIR/claude-bin.sh"
# The default-off MCP list (lib/claude-mcp-off.sh). A script's `claude` is the
# binary, not the claude-launch alias, so without this a background task in a
# repo Claude has no project entry for would start with every server enabled.
# shellcheck source=lib/claude-mcp-off.sh
[ -r "$_LIBDIR/claude-mcp-off.sh" ] && . "$_LIBDIR/claude-mcp-off.sh"
# shellcheck source=lib/fleet-ask.sh
[ -r "$_LIBDIR/fleet-ask.sh" ] && . "$_LIBDIR/fleet-ask.sh"
# run_bounded: the wall-clock bound for the best-effort bundle refresh below.
# shellcheck source=lib/proc.sh
[ -r "$_LIBDIR/proc.sh" ] && . "$_LIBDIR/proc.sh"
unset _LIBDIR

# --when-spare and --over are long options, which getopts does not read: take
# them out of the leading options (before the task text), skipping the value of
# the short ones so a repo named like a flag is not misread.
_args=(); _skip=0; _lead=1
for a in "$@"; do
  if [ "$_lead" -eq 1 ]; then
    if [ "$_skip" -eq 1 ]; then _skip=0; _args+=("$a"); continue; fi
    case "$a" in
      --when-spare) when_spare=1; continue ;;
      --over) over=1; continue ;;
      -r|-n|-m|-e|-p) _skip=1 ;;
      # `--` ends the options: what follows is the task, even when it is
      # "--when-spare ..." or starts with a dash.
      --) _lead=0 ;;
      -*) ;;
      *) _lead=0 ;;
    esac
  fi
  _args+=("$a")
done
set -- ${_args[@]+"${_args[@]}"}
unset _args _skip _lead

while getopts "r:n:m:e:p:lh" opt; do
  case "$opt" in
    r) repo="$OPTARG" ;;
    n) name="$OPTARG" ;;
    m) model="$OPTARG"; model_given=1 ;;
    e) effort="$OPTARG"; effort_given=1 ;;
    p) mode="$OPTARG" ;;
    l) exec "$(sc_claude_bin)" agents --json --all | jq -r '.[] | select(.kind=="background") | "\(.id // "-")\t\(.state // "-")\t\(.name // "-")\t\(.cwd)"' ;;
    h) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    # An option nobody knows is a usage error, not a request for help: help with
    # status 0 made a caller count a task as dispatched when nothing started (a
    # task beginning with a dash reached here, 2026-11-30 review).
    *) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0" >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
task="${*:-}"
[ -n "$task" ] || { echo "usage: claude-task [-r repo] [-n name] [-m model] [-e effort] [-p mode] \"<task>\"" >&2; exit 2; }
command -v claude >/dev/null 2>&1 || { echo "claude-task: claude not on PATH" >&2; exit 1; }
git -C "$repo" rev-parse --show-toplevel >/dev/null 2>&1 || { echo "claude-task: $repo is not a git checkout" >&2; exit 1; }
repo="$(git -C "$repo" rev-parse --show-toplevel)"

if [ -z "$name" ]; then
  name="$(printf '%s' "$task" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-40)"
  [ -n "$name" ] || name="task-$(date +%H%M%S)"
fi

# --when-spare: the queue holds the task, `fleet spare run` dispatches it. Not
# a fail-open path: a task meant for spare allowance must not quietly start on
# paid-for allowance because fleet was away, so without fleet nothing is filed
# and the caller is told.
if [ "$when_spare" -eq 1 ]; then
  if ! declare -F sc_fleet_ready >/dev/null 2>&1 || ! sc_fleet_ready; then
    echo "claude-task: --when-spare needs fleet, which is missing, paused or not answering; nothing was filed (run without --when-spare to dispatch now)" >&2
    exit 1
  fi
  _tmp="$(mktemp -d "${TMPDIR:-/tmp}/claude-task.XXXXXX")"
  printf '%s\n' "$task" > "$_tmp/task"
  _spare=(spare add --repo "$repo" --name "$name" --mode "$mode" --prompt-file "$_tmp/task")
  [ "$model_given" -eq 1 ] && _spare+=(--model "$model")
  [ "$effort_given" -eq 1 ] && _spare+=(--effort "$effort")
  if sc_fleet_bounded 10 "$_tmp/out" fleet "${_spare[@]}"; then
    cat "$_tmp/out"
    echo "filed \"$name\" for $repo; \`fleet spare list\` shows the queue, \`fleet spare run\` starts it when an account has spare allowance"
    rm -rf "$_tmp"; exit 0
  fi
  rm -rf "$_tmp"
  echo "claude-task: fleet could not file the task; nothing was dispatched" >&2
  exit 1
fi

# The router decides the login, and the model and effort when the caller named
# neither. A login on the personal side is the variable set, the extended one
# the variable UNSET, never ~/.claude (an explicit value, even the default
# path, selects a different Keychain item and reports logged out). Everything here is skipped when fleet is not
# answering, and the dispatch is then what it was.
routed_login=""
if declare -F sc_fleet_ready >/dev/null 2>&1 && sc_fleet_ready; then
  _tmp="$(mktemp -d "${TMPDIR:-/tmp}/claude-task.XXXXXX")"
  printf '%s\n' "$task" > "$_tmp/task"
  _route=(route --role implement --delegated --prefer-tool claude --repo "$repo" --task-file "$_tmp/task")
  [ "$over" -eq 1 ] && _route+=(--over)
  _rc=0; sc_fleet_json "$_tmp/answer" "${_route[@]}" || _rc=$?
  if [ "$_rc" -eq 3 ] && [ "$over" -eq 0 ]; then
    _why="$(jq -r '.reason // "no reason given"' "$_tmp/answer" 2>/dev/null)"
    rm -rf "$_tmp"
    printf 'claude-task: no login may take this work now: %s\nclaude-task: pass --over to dispatch anyway\n' "$_why" >&2
    exit 3
  fi
  if [ "$_rc" -eq 3 ]; then
    # --over reached the router and a status 3 came back: the logins are out or
    # have no reading, which a hold override does not lift. The person insisted
    # (claude-launch does the same), so the dispatch is what it was before fleet.
    printf 'claude-task: the router still holds every login (%s); dispatching anyway, as --over asked\n' \
      "$(jq -r '.reason // "no reason given"' "$_tmp/answer" 2>/dev/null)" >&2
  elif [ "$_rc" -eq 0 ]; then
    _line="$(jq -r '
      ([.] + (.fallbacks // [])) | map(select(type == "object" and .tool == "claude")) | .[0] // empty
      | [(.account // ""), (.model // ""), (.effort // "")] | join("|")' "$_tmp/answer" 2>/dev/null)" || _line=""
    IFS='|' read -r _acct _rmodel _reffort <<EOF_ANSWER
$_line
EOF_ANSWER
    if [ -z "$_line" ] && [ "$over" -eq 0 ]; then
      # Status 0 with no Claude candidate in it: the router found work for agy or
      # Codex and held every Claude login. This dispatches a Claude session, so
      # that is the same refusal as a status 3, and starting on whatever login the
      # shell happens to have would spend the reserve the hold keeps.
      _why="$(jq -r '(.tool // "nothing") + " " + (.account // "-")' "$_tmp/answer" 2>/dev/null)"
      rm -rf "$_tmp"
      printf 'claude-task: no Claude login may take this work now (the router offered: %s)\nclaude-task: pass --over to dispatch anyway\n' "$_why" >&2
      exit 3
    fi
    case "$_acct" in
      personal) export CLAUDE_CONFIG_DIR="${CLAUDE_PERSONAL_CONFIG_DIR:-$HOME/.claude-personal}"; routed_login=personal ;;
      extended) unset CLAUDE_CONFIG_DIR; routed_login=extended ;;
    esac
    if [ -n "$routed_login" ] && [ "$model_given" -eq 0 ] && [ "$effort_given" -eq 0 ] && [ -n "$_rmodel" ]; then
      model="$_rmodel"; [ -n "$_reffort" ] && effort="$_reffort"
    fi
  else
    [ "${FLEET_REQUIRE_ROUTE:-0}" = 1 ] || echo "claude-task: fleet gave no usable answer; dispatching as before" >&2
  fi
  rm -rf "$_tmp"
else
  [ "${FLEET_REQUIRE_ROUTE:-0}" = 1 ] || { declare -F sc_fleet_ready >/dev/null 2>&1 && echo "claude-task: fleet is not answering (missing, paused or slow); dispatching as before" >&2; }
fi
if [ "${FLEET_REQUIRE_ROUTE:-0}" = 1 ] && [ -z "$routed_login" ]; then
  echo "claude-task: FLEET_REQUIRE_ROUTE is set and the router placed this work on no login (fleet missing, paused, slow or without an answer); nothing was dispatched" >&2
  exit 75
fi

args=(--bg --name "$name" --permission-mode "$mode" --model "$model")
[ -n "$effort" ] && args+=(--effort "$effort")
if [ "$mode" = "auto" ] && [ "$model" = "haiku" ]; then
  echo "note: auto mode is unavailable on haiku (measured); the session will fall back to manual mode and wait on prompts in \`claude agents\`" >&2
fi
cd "$repo"
# THE DISPATCH RUNS WHAT EVERY OTHER LAUNCH RUNS (2026-12-22). `claude --bg`
# started from versions/<x.y.z>, which is what the bare name is, re-execs
# itself through Anthropic's ClaudeCode.app and relinks that bundle's hardlink
# on the way, which is what took the privacy grants from sessions already
# running out of it (claude-tcc's header). So the bundle is made ready first
# and the dispatch runs the executable `sc_claude_bin` answers; Claude Code
# then re-execs that same path, disclaiming TCC responsibility. NOT YET
# MEASURED on a real Mac: how a background session behaves when its executable
# is neither under versions/ nor in Anthropic's bundle. The bare name is the
# answer on any failure.
#
# BEST EFFORT AND BOUNDED (2026-12-13, review). Under `set -e` a failing refresh
# (the hardlink fails, or the bundle's requirement does not name the team: both
# return 1) used to end this script with no message after routing and before
# anything started, and `fleet spare run` then marked the item failed for good.
# The codesign call under it has hung before, so it is bounded too
# (SC_CLAUDE_TASK_TCC_TIMEOUT seconds, default 10). A failure is one warning
# line and the dispatch goes on with the bare name, without asking the same
# program a second time and waiting out a second bound.
claude_bin=claude
_tcc=()
if declare -F _sc_claude_tcc_cmd >/dev/null 2>&1 && _sc_claude_tcc_cmd 2>/dev/null; then
  _tcc=("${_SC_TCC_CMD[@]}")
elif command -v claude-tcc >/dev/null 2>&1; then
  _tcc=(claude-tcc)
fi
if [ "${#_tcc[@]}" -gt 0 ]; then
  _trc=0
  if declare -F run_bounded >/dev/null 2>&1; then
    run_bounded "${SC_CLAUDE_TASK_TCC_TIMEOUT:-10}" "${_tcc[@]}" refresh || _trc=$?
  else
    "${_tcc[@]}" refresh >/dev/null 2>&1 || _trc=$?
  fi
  if [ "$_trc" -eq 0 ]; then
    claude_bin="$(sc_claude_bin)"
  else
    echo "claude-task: claude-tcc refresh failed (status $_trc); dispatching anyway" >&2
  fi
fi
unset _tcc _trc
# missing-only: create the project entry with the off servers disabled if
# Claude has none for this repo yet, and never undo a choice made in /mcp.
{ command -v sc_claude_mcp_off_reset >/dev/null 2>&1 && sc_claude_mcp_off_reset "$repo" missing-only; } || true
# The sentence goes FIRST so the argument can never begin with a dash: a task
# such as "-fix x" would otherwise reach `claude --bg` as an option.
prompt="Run this unattended under ~/.claude/rules/dev-workflow.md: your own worktree and branch, small verified steps, a draft PR at the end, never a push to the default branch.

$task"
# The dispatched session's OWN model, for claude-delegation-guard's gate
# (2026-09-21, PR #61 review). This runs from the dispatching session's Bash
# tool, so without it the background session inherits that session's
# CLAUDE_SESSION_MODEL -- an Opus task dispatched from a Fable session was
# gated as the flagship for its whole unattended run, with nobody there to
# answer the refusals. It goes on the command rather than into this script's
# environment so nothing else here is affected.
# CLAUDE_CODE_RETRY_WATCHDOG=1 (2026-12-21) is what Claude Code's environment
# reference says to set "for unattended sessions": the session keeps retrying a
# 429 or 529 capacity error past the usual ten tries instead of ending with
# the work half done and nobody there to restart it. A spend limit or used-up
# credits still end it. Read from the reference for 2.1.353 (it needs 2.1.186);
# NOT observed: no capacity error was provoked to watch it.
out="$(CLAUDE_SESSION_MODEL="$model" CLAUDE_CODE_RETRY_WATCHDOG=1 "$claude_bin" "${args[@]}" "$prompt" 2>&1)" || { printf '%s\n' "$out" >&2; exit 1; }
printf '%s\n' "$out"
# The session id, from the line that carries it (2026-12-13, review). Taking the
# last 6+ character token of the whole output matched any word ("background",
# "session") once the id was not the last thing printed. In order: the id a
# printed `claude logs|attach|stop|respawn|kill <id>` hint names; the token
# after the word "session"; and, anchored, the last whole token that is 6+
# id characters and has a digit in it (a plain word has none).
id="$(printf '%s\n' "$out" | sed -nE 's/.*claude (logs|attach|stop|respawn|kill)[[:space:]]+([A-Za-z0-9-]{6,})([^A-Za-z0-9-].*)?$/\2/p' | tail -1)"
[ -n "$id" ] || id="$(printf '%s\n' "$out" | sed -nE 's/.*[Ss]ession[: =]+([A-Za-z0-9-]*[0-9][A-Za-z0-9-]{4,})([^A-Za-z0-9-].*)?$/\1/p' | tail -1)"
# A date or a clock time is 6+ id characters with a digit too, and "started
# 2026-12-20" was logged as the task's id; digits and dashes alone are no id.
[ -n "$id" ] || id="$(printf '%s\n' "$out" | tr -s '[:space:]' '\n' | grep -E '^[A-Za-z0-9-]{6,}$' | grep '[0-9]' | grep -vE '^[0-9-]+$' | tail -1 || true)"

# One TSV row per task: a tab or newline in a field would split it, so they are
# written as \t and \n (a backslash as \\), and the task is capped (2026-12-13).
_tsv() { local v="${1//\\/\\\\}"; v="${v//$'\t'/\\t}"; v="${v//$'\n'/\\n}"; printf '%s' "${v//$'\r'/\\r}"; }
log="$HOME/.cache/system-config/claude-tasks.log"
mkdir -p "$(dirname "$log")"
_task_log="$(_tsv "$task")"
[ "${#_task_log}" -le 500 ] || _task_log="${_task_log:0:500}..."
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${id:-?}" "$(_tsv "$name")" "$(_tsv "$repo")" "$_task_log" >> "$log"
cat <<EOM
dispatched "$name" in $repo (mode: $mode, model: $model${effort:+, effort: $effort}${routed_login:+, login: $routed_login})
  watch:   claude agents           (Space peeks, Enter attaches, Ctrl+X stops)
  output:  claude logs ${id:-<id>}
  more:    claude-task -r <repo> "<next task>"   (each runs in its own worktree)
EOM
