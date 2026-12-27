#!/usr/bin/env bash
# claude-launch: start Claude Code with a display name taken from context,
# and resume a large session from a summary.
#
# NAMING. Claude Code names an
# interactive session "<directory>-<n>" unless `-n` is passed at launch, and
# only the user can `/rename` it later. So the name is decided HERE, once:
# the prompt, when given, slugified to its first five words ("fix the dock
# pins" -> fix-the-dock-pins); otherwise the git repository and branch
# ("system-config@main"), or the directory name outside a repository. The
# name is then made UNIQUE across the live fleet (2026-09-08): Claude Code
# takes a -n name verbatim (`nameSource: user` in its session registry, no
# suffix), so three bare `claude` launches from ~/Github, a directory that is
# no repository, were all "Github". The registry is per config dir and the
# user reads every session name in one place, so both identities' live
# sessions are read, and a taken name gets -2, -3, ... ("Github",
# "Github-2"). Since 2026-12-05 they are read from the registries on disk
# rather than `claude agents --json` (see live_names); nothing readable: the
# name is used as is.
#
# COLOUR (2026-09-08). Claude Code draws the name at the end of the rule
# above the input box in plain text, and its only colour lever is `/color
# <red|blue|green|yellow|purple|orange|pink|cyan>`: per session, no flag, no
# env var, no setting, persisted in the transcript so a resume keeps it. It
# turns the rule that colour and the name into a badge on it (measured
# 2026-09-08 with a pty probe: `/color blue` as the initial prompt painted the
# rule and the twelve cells of the name black on rgb(106,155,204) within
# seconds). So a launch WITHOUT a prompt gets `/color <c>` as its initial
# message, <c> being the first colour no live launch holds: this script
# records <pid> -> colour under ~/.cache/system-config/claude-launch-colors
# (exec keeps the pid, so the record names the session), drops the records of
# dead pids, and (2026-09-09; the list's head before) walks the seven colours
# blue, green, yellow, purple, orange, pink, cyan from the slot the name's
# cksum picks to the first one no live launch holds, red only when all seven
# are live (it reads as an alarm). It also exports SC_SESSION_COLOR for
# anything that wants the colour: a lone session's colour is a function of
# its name, so a launch WITH a prompt or a resume, where no `/color` is sent,
# still has a stable colour of its own. (The status line painted the name on
# it as a badge from 2026-09-09 until 2026-09-16, when Claude Code began
# drawing the name as a pill on the rule above the input box itself; that
# badge is gone.) A
# launch WITH a prompt keeps the default rule:
# one initial message is all Claude Code takes, and the prompt is it;
# `/color` in the session sets one by hand.
# Nothing is added when the caller names the session (-n/--name), resumes or
# continues one (-r/--resume/-c/--continue), runs headless (-p/--print), in
# the background (--bg: claude-task names those itself), a subcommand
# (agents, logs, attach, mcp, plugin, doctor, update, install, auth, config,
# setup-token), or without a terminal.
#
# REMOTE (2026-09-20). `claude-launch --remote` (the `claude-remote` alias) is
# the phone route for Claude Code: `claude remote-control` keeps the session
# running HERE and mirrors it into the Claude iOS app, so unlike the mosh/tmux
# route it needs no sshd, no NetBird and no terminal on the phone. Its two
# flags were read off `claude remote-control --help` on 2026-09-20: `--name
# <name>` names the session as claude.ai/code shows it, and `-c/--continue`
# "reattach[es] to the session `claude remote-control` last recorded for this
# directory (or one of its git worktrees) ... Exits with an error if nothing
# was recorded". So: reattach when this directory was worked in recently,
# otherwise start a named one, and keep the launcher's OWN naming rule
# (prompt-slug / repo@branch / directory) rather than letting Claude Code
# fall back to its hostname prefix -- the point of naming here is that the
# phone's session list reads like the fleet dashboard does.
#
# "Recently" is measured from this directory's transcript directory under the
# config dir, because `claude remote-control`'s own per-directory record is not
# a documented path and none existed on this Mac to read (remote-control had
# never been run here). That makes the recency test a HEURISTIC, so `-c` is
# never trusted blind: if it exits non-zero -- which is exactly what it does
# when nothing was recorded -- the named launch runs instead. The window is 4
# hours, long enough to cover a lunch or a commute and short enough that
# yesterday's directory starts something new.
#
# --dry-run prints the command instead of running it -- for every path, and
# for a local launch it first says that the official Claude Code binary is
# what would run. NOT called --print: `-p/--print` is Claude Code's own
# headless flag and is already parsed above as one.
#
# LOGIN AND ROUTING (2026-11-30). `--login auto|personal|extended` and `--over`
# are this launcher's own flags and never reach claude. Without --login nothing
# below runs and the launcher behaves exactly as it did before fleet existed.
# `claude` is --login auto (the router picks the login from each account's
# place on its weekly line), `claude-personal` and `claude-extended` name one.
# personal is CLAUDE_CONFIG_DIR=~/.claude-personal; extended is the variable
# UNSET, never ~/.claude (an explicit value, even the default path, selects a
# different Keychain item and reports logged out).
# `fleet route --role think --interactive`
# answers with the login, a model and effort (applied only when the caller
# named none) and an MCP server list (applied as --mcp-config with
# --strict-mcp-config unless the caller passed their own, and only when the
# router had a prompt or a resume's transcript to read; with the list go the
# delegate subagents of the servers left out, as --agents). A resume keeps the
# login the directory last ran on (recorded below) unless the router says it
# is out, or on hold (2026-12-01): then it moves to the other Claude login when
# that one can take work, in one line on stderr naming both and the reason, and
# the record moves with it. --over, a named login and "every Claude login held
# or out" keep the kept login; a running session cannot be moved at all, which
# is why claude-hold-notice (a UserPromptSubmit hook) blocks its prompts until
# it is resumed on the other login or with --over (SC_FLEET_OVER below). A
# named login the router holds stops with the reason and the login
# that is available, unless --over. Every way of not getting an answer from
# fleet (no `fleet`, `fleet pause`, a call over ~2 s, status 1) starts the
# session as before, one line on stderr; for `auto` "as before" is the personal
# login, which is what the `claude` alias always meant (lib/fleet-ask.sh).
#
# RESUME. An
# interactive `-c` or `-r <session>` above the resume token threshold always
# starts from a summary: claude-resume-compact measures the transcript that
# resume will load, and above threshold a headless `claude -p --resume <id>
# "/compact"` compacts it first and the interactive resume then opens on the
# summary -- the only way in, since "/compact" as the interactive resume's
# initial message wrote no boundary or summary in three pty-harness runs
# (see the header of scripts/claude-resume-compact.sh). The session picker
# (bare --resume, /resume) is left to the dialog, a fork (--fork-session) is
# left alone as the dialog leaves it, and Ctrl-C during the pass resumes as-is.
set -uo pipefail

want_name=1
prompt=""
resume=""      # "continue", "picker", or the value given to -r/--resume
fork=0
headless=0
remote=0
dry_run=0
expect_value=0
skip_value=0     # the next argument is an option's value, not the prompt
model_arg=""     # the value of -m/--model, for CLAUDE_SESSION_MODEL below
expect_model=0
run_dir=""       # the value of -C/--dir: the directory the session runs in
expect_dir=0
dir_flag_at=" "  # the argv indexes of every -C/--dir/--dir= THIS loop took as
                 # the flag (not as another option's value), for the strip below
subcommand=0     # agents, mcp, doctor, ...: not a session, so no MCP reset
sub_word=""      # which of them, for the login restore below
login_given=0    # --login seen (a launcher flag, stripped with -C below)
login_arg=""
expect_login=0
over=0           # --over: let a held login through (a launcher flag)
# SC_FLEET_OVER=1 in a session's environment tells claude-hold-notice (the
# hook that blocks prompts on a held login) that the owner chose this login
# knowingly. Only this launch may set it: a marker inherited from the session
# this one was started in would exempt a session nobody exempted.
unset SC_FLEET_OVER
own_at=" "       # the argv indexes of --login/--over words, stripped with -C's
effort_given=0   # the caller chose an effort, so the router's is not applied
has_mcp_config=0 # the caller chose the MCP servers, so the router's list is not
has_agents=0     # the caller passed --agents, so the delegates are not added
resume_transcript=""   # the transcript a -c / -r <session> will load, once the route looked it up

i=-1
for a in "$@"; do
  i=$((i + 1))
  if [ "$skip_value" -eq 1 ]; then
    skip_value=0
    if [ "$expect_model" -eq 1 ]; then expect_model=0; model_arg="$a"; fi
    if [ "$expect_dir" -eq 1 ]; then expect_dir=0; run_dir="$a"; fi
    if [ "$expect_login" -eq 1 ]; then expect_login=0; login_arg="$a"; fi
    continue
  fi
  if [ "$expect_value" -eq 1 ]; then
    expect_value=0
    case "$a" in -*) ;; *) resume="$a"; continue ;; esac
  fi
  case "$a" in
    # This launcher's own flags: consumed here, never passed to claude.
    --remote)  remote=1 ;;
    --dry-run) dry_run=1 ;;
    -c|--continue) want_name=0; resume="continue" ;;
    -r|--resume)   want_name=0; resume="picker"; expect_value=1 ;;
    --resume=*)    want_name=0; resume="${a#--resume=}" ;;
    --fork-session) fork=1 ;;
    -p|--print|--bg|--background) want_name=0; headless=1 ;;
    -n|--name) want_name=0; skip_value=1 ;;
    -v|--version|-h|--help) want_name=0; subcommand=1 ;;
    # The model is remembered as well as skipped: it is one of the two things
    # CLAUDE_SESSION_MODEL can be resolved from (see the export below).
    -m|--model) skip_value=1; expect_model=1 ;;
    # The launcher's own working-directory flag (the cd below): its value is
    # neither the prompt nor the name, and the name describes THAT directory.
    -C|--dir) skip_value=1; expect_dir=1; dir_flag_at="$dir_flag_at$i $((i + 1)) " ;;
    --dir=*)  run_dir="${a#--dir=}"; dir_flag_at="$dir_flag_at$i " ;;
    --model=*)  model_arg="${a#--model=}" ;;
    # --login is this launcher's own, like -C: the value is neither the prompt
    # nor the name, and both words are dropped by index below.
    --login) login_given=1; skip_value=1; expect_login=1; own_at="$own_at$i $((i + 1)) " ;;
    --login=*) login_given=1; login_arg="${a#--login=}"; own_at="$own_at$i " ;;
    --over) over=1; export SC_FLEET_OVER=1; own_at="$own_at$i " ;;
    # The two choices the router's answer must not override.
    -e|--effort) effort_given=1; skip_value=1 ;;
    --effort=*) effort_given=1 ;;
    --mcp-config|--strict-mcp-config) has_mcp_config=1; [ "$a" = --mcp-config ] && skip_value=1 ;;
    --mcp-config=*) has_mcp_config=1 ;;
    # Options that take a value as the next argument (the 2.1.263 --help):
    # their value must not be read as the prompt.
    --settings) skip_value=1 ;;
    # Claude Code reads one --agents: the caller's own stands, and the delegate
    # subagents of the servers left out are then not added.
    --agents) has_agents=1; skip_value=1 ;;
    --agents=*) has_agents=1 ;;
    --permission-mode|--add-dir|--agent|--session-id|-w|--worktree| \
    --fallback-model|--system-prompt|--append-system-prompt|--system-prompt-file|--append-system-prompt-file| \
    --allowedTools|--allowed-tools|--disallowedTools|--disallowed-tools|--tools|--max-turns| \
    --max-budget-usd|--output-format|--input-format|--json-schema|--plugin-dir|--betas|--file|--autocompact| \
    --from-pr|--permission-prompt-tool|--tmux|--teleport| \
    --debug-file|--setting-sources|--permission-prompts|--remote-control-session-name-prefix| \
    --plugin-url|--environment|--system-prompt-snapshot) skip_value=1 ;;
    # (Not here: -d/--debug, --cloud, --prompt-suggestions and --remote-control,
    # whose value is optional, so the next word may well be the prompt.)
    agents|logs|attach|mcp|plugin|doctor|update|install|auth|config|setup-token)
      [ -z "$prompt" ] && { want_name=0; subcommand=1; [ -n "$sub_word" ] || sub_word="$a"; } ;;
    -*) ;;
    *) [ -z "$prompt" ] && prompt="$a" ;;
  esac
done
[ -t 0 ] || want_name=0

# ── --login: the identity, and what the router says about this session ──────
# Everything here is skipped without --login, so the launcher is what it was.
# The library lookup moved up from the block that resolves the executable: the
# answer decides the login and the model, and both are read from here on.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }

# ── What does not depend on the route starts now, beside it (2026-12-05) ────
# Measured on the personal Mac with a pty harness (time until the input prompt
# is ready): a bare `claude` took 1.45 s through this launcher against 0.73 s
# for the binary alone with the same initial /color, and the launcher's 0.7 s
# was a chain of steps that wait on nothing but each other: the executable's
# resolution (`claude-tcc path --refresh`, 80 ms), the worktree enrolment
# (`agent-worktree-lifecycle begin`, 30-75 ms) and the route (300 ms then). The
# first two run here in the background and are joined where their results
# are needed, so the launch waits for the slowest, not for the sum. The
# executable is still resolved, relinked and verified on every launch, and
# the enrolment still finishes before the session (and its SessionStart
# `register` hook) starts. Background jobs of a non-interactive script read
# /dev/null, so neither can take a keystroke meant for the session.
_prep_dir="$(mktemp -d "${TMPDIR:-/tmp}/claude-launch-prep.XXXXXX" 2>/dev/null)" || _prep_dir=""
# An exit before the exec (a hold, a bad -C) removes it; the exec path removes
# it itself, since an EXIT trap does not run on exec.
trap 'if [ -n "$_prep_dir" ]; then rm -rf "$_prep_dir"; fi' EXIT
_prep_bin_pid=""
_prep_begin_pid=""
if [ -n "$_prep_dir" ] && [ -r "$_LIBDIR/claude-bin.sh" ]; then
  # shellcheck source=lib/claude-bin.sh
  . "$_LIBDIR/claude-bin.sh"
  ( sc_claude_bin > "$_prep_dir/bin" ) 2>/dev/null &
  _prep_bin_pid=$!
fi
# The enrolment names the directory the session will run in: -C's, resolved
# the way the cd below resolves it (a directory that cannot be entered fails
# the launch there, and `begin` refuses a non-worktree here).
if [ "$remote" -eq 0 ] && [ "$headless" -eq 0 ] && [ "$dry_run" -eq 0 ] \
   && command -v agent-worktree-lifecycle >/dev/null 2>&1; then
  _begin_dir="$PWD"
  if [ -n "$run_dir" ]; then
    _t="$run_dir"; [ "$_t" = "-" ] && _t="./-"
    _begin_dir="$(CDPATH='' cd -- "$_t" 2>/dev/null && pwd)" || _begin_dir=""
    unset _t
  fi
  if [ -n "$_begin_dir" ]; then
    ( agent-worktree-lifecycle begin "$_begin_dir" >/dev/null 2>&1 || true ) &
    _prep_begin_pid=$!
  fi
  unset _begin_dir
fi

extra_args=()        # model, effort and MCP flags from the router, applied after the -C strip
router_model=0       # 1 when the model on this session's command line is the router's
strict_mcp=0         # 1 once the session carries the router's own MCP file
login_resolved=""    # personal or extended once something decided it
login_note=""        # the one line the launch says about a routed decision
login_dir=""         # the directory the session runs in, the key of the last-login record

claude_personal_dir="${CLAUDE_PERSONAL_CONFIG_DIR:-$HOME/.claude-personal}"
login_state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/system-config/claude-launch-logins"

set_login() {   # personal sets the variable; extended UNSETS it, never ~/.claude
  case "$1" in
    personal) export CLAUDE_CONFIG_DIR="$claude_personal_dir" ;;
    extended) unset CLAUDE_CONFIG_DIR ;;
  esac
  login_resolved="$1"
}

# The login this directory's last launch ran on, or nothing. Claude Code's own
# transcripts cannot say which login wrote them (both identities share one
# projects/ folder), so every launch records it per directory (below). Only a
# resume reads it.
kept_login() {
  local f k=""
  f="$login_state_dir/$(printf '%s' "$login_dir" | cksum | cut -d' ' -f1)"
  [ -n "$resume" ] && [ -r "$f" ] && k="$(cat "$f" 2>/dev/null)"
  case "$k" in personal|extended) printf '%s' "$k" ;; esac
}

# What the router said. The candidate is the first object of the answer or its
# fallbacks that is Claude and, when one login is asked for by name, that
# account's. The fields come out `|`-separated because `read` collapses runs of
# a whitespace IFS, which would shift an empty effort into the next field.
read_answer() {   # read_answer <file> <account or empty>
  local line
  line="$(jq -r --arg acct "$2" '
    ([.] + (.fallbacks // []))
    | map(select(type == "object" and .tool == "claude"
                 and ($acct == "" or (.account // $acct) == $acct)))
    | .[0] // empty
    | [(.account // ""), (.model // ""), (.effort // ""),
       (if (.mcp | type) == "array" then "1" else "0" end),
       (if (.mcp | type) == "array" then (.mcp | map(tostring) | join(",")) else "" end),
       (if (.mcp_open | type) == "string" then "1" else "0" end),
       (.state // ""), ((.reason // "") | gsub("[\n|]"; " "))] | join("|")' "$1" 2>/dev/null)" || return 1
  [ -n "$line" ] || return 1
  IFS='|' read -r a_account a_model a_effort a_mcp_present a_mcp a_mcp_open a_state a_reason <<EOF_ANSWER
$line
EOF_ANSWER
}

hold_text() {   # one line from a status-3 answer: why, and when it lifts
  local line reason until_at
  line="$(jq -r '[((.reason // "no reason given") | gsub("[\n|]"; " ")), ((.hold_until // "") | tostring)] | join("|")' "$1" 2>/dev/null)" || line="no reason given|"
  IFS='|' read -r reason until_at <<EOF_HOLD
$line
EOF_HOLD
  case "$until_at" in
    ''|null|*[!0-9]*) printf '%s' "$reason" ;;
    *) printf '%s (until %s)' "$reason" "$(/bin/date -r "$until_at" '+%a %H:%M' 2>/dev/null || printf '%s' "$until_at")" ;;
  esac
}

route_ask() {   # route_ask <outfile> <account or empty> [noover]; sees route_task and route_transcript from route_session
  local a=(route --role think --interactive --prefer-tool claude --repo "$login_dir")
  [ -n "${route_task:-}" ] && a+=(--task-file "$route_task")
  [ -n "${route_transcript:-}" ] && a+=(--transcript "$route_transcript")
  [ "$over" -eq 1 ] && [ "${3:-}" != noover ] && a+=(--over)
  [ -n "$2" ] && a+=(--account "$2")
  sc_fleet_json "$1" "${a[@]}"
}

# Ask the router about this launch. Sets the login and the extras and returns
# 0, or returns 1 with nothing decided (the fail-open default then applies).
# A hold that stops the launch exits 3 from here.
route_session() {
  local tmp ans acct="" kept="" rc st other="" f pid mcp_dir mcp_file route_task="" route_transcript="" agents="" hold_why move_note=""
  local -a pick=()
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/claude-launch-fleet.XXXXXX")" || return 1
  ans="$tmp/answer"
  if [ -n "$prompt" ] && ( umask 077; printf '%s\n' "$prompt" > "$tmp/task" ) 2>/dev/null; then
    route_task="$tmp/task"
  fi
  # A resume has no prompt of its own, so the transcript it will load is the
  # task: the router reads the prompts typed in it and the servers it used
  # (issue #378: a session that had driven the browser for days was resumed
  # with no server at all). The picker's choice is not known yet. The lookup
  # runs in the session's directory because a transcript is keyed by it, and
  # under the bound every fleet call has: by id or for -c it is a listing, but
  # by NAME it greps every transcript of the directory (measured 2026-12-10:
  # 7 s over 1 GB of them), and a lookup that is cut short only means the
  # router is given no transcript. The resume pass below reuses the answer,
  # and on a tty looks again by itself when there is none, as it always did.
  # The bound stops the script, not the grep it started: that one finishes by
  # itself a few seconds later, into a file already removed.
  if [ -n "$resume" ] && [ "$resume" != picker ] && command -v claude-resume-compact >/dev/null 2>&1; then
    pick=(claude-resume-compact pick)
    [ "$resume" = continue ] || pick+=("$resume")
    if sc_fleet_bounded "${SC_FLEET_BOUND:-2}" "$tmp/transcript" \
         /bin/sh -c 'CDPATH="" cd -- "$1" && shift && exec "$@"' sh "$login_dir" "${pick[@]}"; then
      IFS= read -r route_transcript < "$tmp/transcript" || true
      # -r <relative path> is answered as given, relative to that directory
      case "$route_transcript" in /*|'') ;; *) route_transcript="$login_dir/$route_transcript" ;; esac
      [ -f "$route_transcript" ] || route_transcript=""
    fi
    resume_transcript="$route_transcript"
  fi

  case "$login_arg" in
    personal|extended) acct="$login_arg" ;;
    *)
      # A resume keeps the login the directory last ran on.
      kept="$(kept_login)"
      [ -n "$kept" ] && acct="$kept" ;;
  esac

  route_ask "$ans" "$acct"; rc=$?
  if [ -n "$kept" ]; then
    st=""
    if [ "$rc" -eq 0 ]; then
      st="$(jq -r '.state // empty' "$ans" 2>/dev/null)"
    elif [ "$rc" -eq 3 ]; then
      # The router's status 3 does not say hold from out (it names both in its
      # reason), so a resume asks the quota table for that one login.
      if sc_fleet_json "$tmp/quota" quota show; then
        st="$(jq -r --arg a "$kept" '[.accounts[]? | select(.tool == "claude" and .account == $a) | .state][0] // empty' "$tmp/quota" 2>/dev/null)"
      fi
    fi
    if [ "$st" = out ]; then
      # The login the session last ran on is out: choose afresh.
      acct=""; kept=""
      route_ask "$ans" ""; rc=$?
    elif [ "$rc" -eq 3 ]; then
      # On hold is not out, but a held login stops being used (2026-12-01: the
      # extended login passed 80% and resumes kept spending it). Both logins
      # read the same transcripts (measured: a session started on extended
      # continued intact under --login personal -r <id>), so the resume moves
      # to the other login when the router will give one that can take work.
      # --over and a named --login never get here as a kept login; --over
      # keeps today's answer.
      hold_why="$(hold_text "$ans")"
      if [ "$over" -eq 0 ] && route_ask "$tmp/other" "" noover && read_answer "$tmp/other" "" \
         && { [ "$a_account" = personal ] || [ "$a_account" = extended ]; } \
         && [ "$a_account" != "$acct" ] && [ "$a_state" != hold ] && [ "$a_state" != out ]; then
        move_note="the $acct login is on hold ($hold_why); resuming on the $a_account login instead (--over keeps it on $acct)"
        cp "$tmp/other" "$ans"; rc=0; acct=""; kept=""
      else
        # Every Claude login is on hold or out, or --over: a person chose to
        # resume this session, and a hold only stops work nobody asked for.
        printf 'claude-launch: the %s login is on hold (%s); resuming on it anyway\n' "$acct" "$hold_why" >&2
        export SC_FLEET_OVER=1
        set_login "$acct"; rm -rf "$tmp"; return 0
      fi
    fi
  fi

  if [ "$rc" -eq 3 ]; then
    if [ "$over" -eq 1 ]; then
      # --over reached the router and it still said no: the person insisted.
      [ -n "$acct" ] && set_login "$acct"
      rm -rf "$tmp"; return 1
    fi
    if [ -n "$acct" ]; then
      printf 'claude-launch: the %s login is on hold: %s\n' "$acct" "$(hold_text "$ans")" >&2
      if route_ask "$tmp/other" "" noover && read_answer "$tmp/other" "" && [ -n "$a_account" ] && [ "$a_account" != "$acct" ]; then
        other="$a_account"
      fi
      if [ -n "$other" ]; then
        printf 'claude-launch: the %s login is available (claude-%s), or pass --over to use %s anyway\n' "$other" "$other" "$acct" >&2
      else
        printf 'claude-launch: no other login is available; pass --over to use %s anyway\n' "$acct" >&2
      fi
    else
      printf 'claude-launch: every login is on hold: %s\n' "$(hold_text "$ans")" >&2
      printf 'claude-launch: pass --over to start anyway\n' >&2
    fi
    rm -rf "$tmp"; exit 3
  fi
  if [ "$rc" -ne 0 ] || ! read_answer "$ans" "$acct"; then
    printf 'claude-launch: fleet gave no usable answer; starting as before\n' >&2
    rm -rf "$tmp"; return 1
  fi

  # The login: a named or kept one stays, otherwise the answer's.
  if [ -n "$acct" ]; then
    set_login "$acct"
  else
    case "$a_account" in
      personal|extended) set_login "$a_account" ;;
      *) printf 'claude-launch: fleet named a login this launcher does not know (%s); starting as before\n' "$a_account" >&2
         rm -rf "$tmp"; return 1 ;;
    esac
  fi
  login_note="$login_resolved login${a_state:+ ($a_state)}${a_reason:+: $a_reason}"
  # A resume moved off a held login says that in one line instead.
  [ -n "$move_note" ] && login_note="$move_note"

  # Model and effort only when the caller named neither.
  if [ -z "$model_arg" ] && [ "$effort_given" -eq 0 ] && [ -z "${CLAUDE_SESSION_MODEL:-}" ] && [ -n "$a_model" ]; then
    extra_args+=(--model "$a_model")
    # Not model_arg: that feeds CLAUDE_SESSION_MODEL below, and the router's
    # model is an alias the guard cannot compare with the brain's full id.
    router_model=1
    [ -n "$a_effort" ] && extra_args+=(--effort "$a_effort")
  fi

  # The servers the task needs and no others. A list that was produced and is
  # empty means no servers. A list that was not produced (no key), or a
  # `fleet mcp-config` that failed, leaves the launcher's own off-list reset
  # below to do what it always did.
  #
  # So does a launch that gave the router nothing to read: no prompt and no
  # transcript. "Nothing was read" is not "nothing is needed", and a strict
  # empty file cannot be widened once the session runs (/mcp then lists no
  # server), so that session starts with the declared defaults (issue #378).
  # The router says the same of a resume itself (`mcp_open`): a transcript in
  # which no typed prompt and no server call could be read, or a session that
  # called a server the registry does not list (a claude.ai connector), which
  # a strict list would take away. Its list is not added without the strict
  # flag either: measured on 2.1.341, a server such a file names is added, but
  # one the project has switched off stays `disabled`, and a default-off
  # server is exactly what the list would be adding. /mcp switches it on.
  if [ "$a_mcp_present" = 1 ] && [ "$has_mcp_config" -eq 0 ] && [ "$a_mcp_open" != 1 ] \
     && { [ -n "$route_task" ] || [ -n "$route_transcript" ]; }; then
    mcp_dir="${XDG_CACHE_HOME:-$HOME/.cache}/system-config/claude-launch-mcp"
    if [ -d "$mcp_dir" ] || mkdir -p "$mcp_dir" 2>/dev/null; then
      for f in "$mcp_dir"/*.json; do   # the file is named by pid, exec keeps it
        [ -f "$f" ] || continue
        pid="${f##*/}"; pid="${pid%.json}"
        kill -0 "$pid" 2>/dev/null || rm -f "$f"
      done
      mcp_file="$mcp_dir/$$.json"
      rm -f "$mcp_file"
      # With the file, the delegates: one subagent per server left out that
      # the registry gives an `agent`, carrying the server inline. A strict
      # session cannot connect a server later and ignores one named by a
      # subagent definition on disk; one passed with --agents it accepts
      # (measured on 2.1.341), which is what lets a need found after launch
      # go to a subagent. Never required: without them the session starts.
      if [ -z "$a_mcp" ]; then
        printf '{"mcpServers":{}}\n' > "$mcp_file"
        [ "$has_agents" -eq 0 ] && sc_fleet_bounded "${SC_FLEET_BOUND:-2}" /dev/null \
          fleet mcp-config --client claude --servers "" --agents-out "$tmp/agents"
      elif [ "$has_agents" -eq 0 ]; then
        # No `|| rm`: the session file is written first and whole (a rename),
        # so a call cut short while working out the delegates still left it.
        sc_fleet_bounded "${SC_FLEET_BOUND:-2}" /dev/null \
          fleet mcp-config --client claude --servers "$a_mcp" --out "$mcp_file" --agents-out "$tmp/agents"
      else
        sc_fleet_bounded "${SC_FLEET_BOUND:-2}" /dev/null \
          fleet mcp-config --client claude --servers "$a_mcp" --out "$mcp_file" || rm -f "$mcp_file"
      fi
      if [ -s "$mcp_file" ]; then
        agents="$(cat "$tmp/agents" 2>/dev/null)"
        case "$agents" in '{'*'}') [ "$agents" = '{}' ] || extra_args+=(--agents "$agents") ;; esac
        # --mcp-config takes a list: a flag has to follow it or it swallows
        # the prompt.
        extra_args+=(--mcp-config "$mcp_file" --strict-mcp-config)
        strict_mcp=1
      fi
    fi
  fi
  rm -rf "$tmp"
  return 0
}

if [ "$login_given" -eq 1 ]; then
  case "$login_arg" in
    auto|personal|extended) ;;
    *) printf 'claude-launch: --login takes auto, personal or extended, not "%s"\n' "$login_arg" >&2; exit 2 ;;
  esac
  login_dir="$PWD"
  if [ -n "$run_dir" ]; then
    # "-" is a directory of that name here, not $OLDPWD (see the -C block below).
    _t="$run_dir"; [ "$_t" = "-" ] && _t="./-"
    login_dir="$(CDPATH='' cd -- "$_t" 2>/dev/null && pwd)" || login_dir="$PWD"
    unset _t
  fi
  case "$login_arg" in personal|extended) set_login "$login_arg" ;; esac
  # A resume keeps the login its directory last ran on, and that record is read
  # BEFORE fleet is asked: with fleet paused, missing, slow or without a usable
  # answer nothing below decides a login, and `auto` would then mean the personal
  # one, moving a session that ran on the extended login. A router answer that
  # calls the recorded login out still replaces it (route_session).
  if [ "$login_arg" = auto ] && [ "$subcommand" -eq 0 ] && [ "$remote" -eq 0 ]; then
    _kept="$(kept_login)"
    [ -n "$_kept" ] && set_login "$_kept"
    unset _kept
  fi
  # A session is routed; a subcommand (agents, doctor, auth, ...), --version
  # and --remote only get the login mapped.
  if [ "$subcommand" -eq 0 ] && [ "$remote" -eq 0 ] && [ -r "$_LIBDIR/fleet-ask.sh" ]; then
    # shellcheck source=lib/fleet-ask.sh
    . "$_LIBDIR/fleet-ask.sh"
    if sc_fleet_ready; then
      route_session || true
    else
      printf 'claude-launch: fleet is not answering (missing, paused or slow); starting as before\n' >&2
    fi
  fi
  # `auto` that nobody answered is the login `claude` has always meant, unless
  # the caller's environment already chose one.
  if [ "$login_arg" = auto ] && [ -z "$login_resolved" ] && [ -z "${CLAUDE_CONFIG_DIR+x}" ]; then
    set_login personal
  fi
  [ -n "$login_note" ] && printf 'claude-launch: %s\n' "$login_note" >&2
  if [ "$subcommand" -eq 0 ] && [ "$dry_run" -eq 0 ] && [ -n "$login_resolved" ]; then
    ( { [ -d "$login_state_dir" ] || mkdir -p "$login_state_dir"; } \
      && printf '%s\n' "$login_resolved" > "$login_state_dir/$(printf '%s' "$login_dir" | cksum | cut -d' ' -f1)" ) 2>/dev/null || true
  fi
fi

# ── CLAUDE_SESSION_MODEL: what the delegation guard is gated on ─────────────
# claude-delegation-guard (the PreToolUse gate on Read/Grep/Glob/Bash) refuses
# the heaviest direct tool calls while the session is on the flagship model,
# and the hook payload does not carry the model (measured 2026-09-21: the
# common fields are session_id, transcript_path, cwd, prompt_id,
# permission_mode, effort, hook_event_name). A hook inherits this process's
# environment, so the launcher says it here, from the two places it can know
# it: an explicit -m/--model, else the `model` key of this identity's
# settings.json -- which is what Claude Code itself starts on.
#
# settings.json's `model` is the brain model-brain resolved at the last switch
# (claude.nix), so an ordinary launch identifies the flagship before its first
# tool call. The live model claude-statusline records
# remains the fallback and is the only teller that follows a /model change. A
# session started without this wrapper exports nothing and stays ungated until
# the status line records its live model.
#
# A MODEL THE ROUTER CHOSE IS NOT TOLD HERE (2026-11-30 review). It is an alias
# (fable, opus, sonnet) and the guard compares this variable with the brain's
# full id, so exporting `fable` made the top-model session read as a delegate
# and ungated it for good. Nor is settings.json's `model` read in its place: the
# session runs the routed model, not that one. Empty hands the question to the
# live model id the status line records, which follows the session whatever
# started it.
#
# IT IS EXPORTED UNCONDITIONALLY, EMPTY INCLUDED (PR #61 review). The variable
# is inherited by every child process, so a launcher that only set it when it
# knew the model left a STALE value in place: a session started with `-m
# sonnet` from a Fable session's own shell was gated as the flagship, measured.
# Empty means "this launcher does not know", which is exactly what the gate
# needs to hear -- it then falls back to the live model the status line
# records, and never to whatever the parent session was running.
session_model="$model_arg"
if [ -z "$session_model" ] && [ "$router_model" -eq 0 ] && command -v jq >/dev/null 2>&1; then
  session_model=$(jq -r '.model // empty' \
    "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" 2>/dev/null) || session_model=""
fi
export CLAUDE_SESSION_MODEL="$session_model"

# ── ONE EXECUTABLE PATH FOR EVERY LAUNCH (2026-09-20) ───────────────────────
# macOS TCC keys a bare executable by its ABSOLUTE PATH, and the native
# installer names every build after its version, so a grant answered from an
# interactive session was recorded against `.../versions/2.1.261`. That is
# literally what System Settings then lists: rows named "2.1.261" and
# "2.1.273", one per update, each needing its own click and each dead the
# moment the next build lands. Inheriting the terminal's grants stops the
# session NEEDING its own grant; it does not stop macOS writing the row.
#
# So every exec below runs a ClaudeCode.app executable instead: a bundle whose
# requirement is identifier + Team ID, so any row it does create is named
# "Claude Code" and covers every later version. It is Anthropic's bundle,
# relinked to the current version at each launch, so a session already running
# can lose its grants when the link moves. A bundle per version, which would
# keep them, is off unless the owner opts in (claude-tcc's header has both
# measurements).
#
# --refresh, in one process: the bundle is brought to whatever the updater just
# moved ~/.local/bin/claude to and its executable answered, so this launcher
# never keeps the owner on an older build.
#
# The resolution, the bound and every fallback are `sc_claude_bin` in
# scripts/lib/claude-bin.sh -- one definition, because every launcher on this
# fleet needs the same answer (2026-09-20). It never fails a launch and never
# hangs one: any failure answers a bare `claude`, which is exactly what this
# line ran before the change, and the call is bounded at 60 s (claude-bin.sh
# says why that long). A missing
# library is itself a fallback rather than a broken launch, which is why the
# source is guarded: this script is the one that must start even on a Mac
# whose checkout has moved.
CLAUDE_BIN="claude"
if [ -n "$_prep_bin_pid" ]; then
  # Started in the background above; sc_claude_bin always prints something
  # (a bare `claude` on any failure), so an empty file means the job died.
  wait "$_prep_bin_pid" 2>/dev/null || true
  _b="$(cat "$_prep_dir/bin" 2>/dev/null)"
  [ -n "$_b" ] && CLAUDE_BIN="$_b"
  unset _b
elif [ -r "$_LIBDIR/claude-bin.sh" ]; then
  # shellcheck source=lib/claude-bin.sh
  . "$_LIBDIR/claude-bin.sh"
  CLAUDE_BIN="$(sc_claude_bin)"
fi
# Whose privacy grants the session uses (sc_claude_disclaim says why and what
# was measured): through the helper the bundle is its own responsible process,
# so a session in a tmux pane answers to "Claude Code" and not to the tmux
# binary in the store. Empty outside tmux, and whenever the answer above is
# not the verified bundle, the helper is not installed or CLAUDE_TCC_INHERIT=1
# asks for the old behaviour; every exec below is then the one it always was.
# Where this Mac has the "Claude Sessions" identity app and it already holds
# what Anthropic's entry holds, the same variable is that app's executable
# and SC_CLAUDE_IDENTITY its name: the session runs as the app's child and
# answers to the app (sc.features.identities, docs/permissions.md).
SC_CLAUDE_DISCLAIM=""
SC_CLAUDE_IDENTITY=""
if declare -F sc_claude_disclaim >/dev/null; then
  sc_claude_disclaim "$CLAUDE_BIN"
fi
# --dry-run names the helper on every path, remote control included.
disclaim_note() {
  if [ -n "$SC_CLAUDE_IDENTITY" ]; then
    printf 'claude-launch: inside the app "%s" for privacy grants (%s)\n' "$SC_CLAUDE_IDENTITY" "$SC_CLAUDE_DISCLAIM"
  elif [ -n "$SC_CLAUDE_DISCLAIM" ]; then
    printf 'claude-launch: as its own responsible process for privacy grants (%s)\n' "$SC_CLAUDE_DISCLAIM"
  fi
}
# Same guard, same reason: a missing library skips the MCP reset below and
# never the launch.
if [ -r "$_LIBDIR/claude-mcp-off.sh" ]; then
  # shellcheck source=lib/claude-mcp-off.sh
  . "$_LIBDIR/claude-mcp-off.sh"
fi

# ── A lost login comes back from this Mac's snapshot (2026-10-26) ──────────
# A rebuilt Mac, or an identity whose Keychain item was lost, comes up logged
# out. claude-auth keeps a snapshot of each identity's Keychain item and
# .oauthAccount in secrets.env.age, restore-secrets writes this host's two to
# ~/.local/state/system-config/claude-auth/<identity>.json, and here, in the
# user's own session (activation is not reliably in it), the one for THIS
# identity -- claude for ~/.claude-personal, claude-extended for an unset
# CLAUDE_CONFIG_DIR or ~/.claude -- is imported when that identity is logged
# out: claude_auth_restore (scripts/lib/claude-auth.sh) writes the Keychain
# item only when it is missing and the profile has no .oauthAccount,
# overwrites neither, and imports a snapshot at most once, so a deliberate
# /logout sticks until the next capture (or `claude-auth --restore --force`). The cheap tests go first -- a stat, then one jq for
# .oauthAccount -- so a logged-in launch never calls `security`. Not for
# `auth` or `setup-token`, whose login flows should see the state as it is,
# nor for a config dir that is neither identity. A snapshot is a copy of a
# login at capture time: if Claude refreshed since, the session asks for one
# /login (then `claude-auth --capture`).
if [ -r "$_LIBDIR/claude-auth.sh" ]; then
  # shellcheck source=lib/claude-auth.sh
  . "$_LIBDIR/claude-auth.sh"
  case "$sub_word" in
    auth|setup-token) ;;
    *)
      if launch_identity="$(claude_identity_of "${CLAUDE_CONFIG_DIR-}")" \
         && [ -s "$(claude_auth_file "$launch_identity")" ] && ! claude_logged_in "$launch_identity"; then
        if [ "$dry_run" -eq 1 ] && claude_auth_restored_once "$launch_identity"; then
          printf "claude-launch: %s is logged out, and this host's snapshot was already restored once, so it stays logged out (claude-auth --restore --force %s)\n" \
            "$launch_identity" "$launch_identity"
        elif [ "$dry_run" -eq 1 ]; then
          printf "claude-launch: %s is logged out; a real launch first restores it from this host's snapshot (claude-auth --restore %s)\n" \
            "$launch_identity" "$launch_identity"
        else
          claude_auth_restore "$launch_identity" >&2 || true
        fi
      fi ;;
  esac
fi
unset _LIBDIR

# -C/--dir <dir>: the launcher RUNS in that directory. Claude Code itself
# rejects the flag ("error: unknown option '-C'", and the same for --dir,
# measured on 2.1.292), so a launch with it would die, and everything this
# script does by $PWD -- the -c / -r resolution and the resume pass
# (claude-resume-compact keys a project by its cwd, as does `claude -p
# --resume` itself), the MCP off-list reset, the worktree enrolment, the
# session name, --remote's recency test -- would look at the directory the
# shell was in instead. So: cd there once, here, and drop the flag; the
# session then starts in that cwd. A directory that cannot be entered fails
# the launch.
#
# Only the words the parse loop took as the flag and its value are dropped,
# by index and before any other filter shifts them: a token filter also ate a
# "-C" that was another option's value (`--append-system-prompt -C`), which
# lost that option its value and made the next word the prompt (PR review).
# The cd ignores CDPATH (which would resolve a relative name somewhere else
# and print the result) and reads a lone "-" as a directory of that name,
# not as $OLDPWD, which bash's cd does even after `--` (measured, bash 5.3).
if [ "$dir_flag_at" != " " ] || [ "$own_at" != " " ]; then
  if [ "$dir_flag_at" != " " ]; then
    _target="$run_dir"
    [ "$_target" = "-" ] && _target="./-"
    if ! CDPATH='' cd -- "$_target" >/dev/null 2>&1; then
      printf 'claude-launch: -C %s: no such directory\n' "$run_dir" >&2
      exit 1
    fi
    run_dir="$PWD"
  fi
  # --login and --over go in the same pass, by the same indexes (the router's
  # flags are added only after it, or these would shift).
  _args=(); _i=-1
  for a in "$@"; do
    _i=$((_i + 1))
    case "$dir_flag_at$own_at" in *" $_i "*) continue ;; esac
    _args+=("$a")
  done
  set -- ${_args[@]+"${_args[@]}"}
  unset _args _i _target
fi

# The router's model, effort and MCP flags, now that the indexes above are
# spent. Not for --remote, whose subcommand takes none of them.
if [ "${#extra_args[@]}" -gt 0 ] && [ "$remote" -eq 0 ]; then
  set -- "${extra_args[@]}" "$@"
fi

# This launcher's own flags never reach claude. Neither takes a value, and
# neither is a plausible value of an option that does, so a token filter is
# enough; it only runs when one of them was actually given.
if [ "$remote" -eq 1 ] || [ "$dry_run" -eq 1 ]; then
  _args=()
  for a in "$@"; do
    case "$a" in --remote|--dry-run) ;; *) _args+=("$a") ;; esac
  done
  set -- ${_args[@]+"${_args[@]}"}
fi

slug() {   # lowercase, non-alphanumerics to '-', first five words, at most 40 chars
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' \
    | sed -E 's/^-+//; s/-+$//' | cut -d- -f1-5 | cut -c1-40 | sed -E 's/-+$//'
}

# The names of the live sessions, from local records only (2026-12-05). This
# asked `claude agents --json` of both identities until then: two starts of the
# 200 MB binary, 170-240 ms in parallel, on every bare `claude` (measured on the
# personal Mac). The names are on disk: each identity's own session registry,
# `<config dir>/sessions/<pid>.json` (`name` and `pid` are among its keys, read
# 2026-12-05; the registry is per profile, so both are read), and this
# launcher's own record of the name it gave each launch,
# `claude-launch-names/<pid>` (exec keeps the pid), which covers a launch whose
# session has not written its registry entry yet. A record whose pid is gone is
# not a live session. Not seen: background (`--bg`) sessions, which are the
# daemon's and have no registry file. claude-task names those after their
# task, so a bare `claude`'s repo@branch or directory name cannot meet one, and
# a prompt's slug only when the same words started both; the name is a
# placeholder the title hook replaces at the first prompt, so that rare
# collision is cosmetic.
NAME_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/system-config/claude-launch-names"
live_names() {   # the name of every live session, both identities; empty when none
  local d f pid
  local files=()
  for d in "$HOME/.claude" "${CLAUDE_PERSONAL_CONFIG_DIR:-$HOME/.claude-personal}"; do
    for f in "$d"/sessions/*.json; do
      [ -f "$f" ] || continue
      pid="${f##*/}"; pid="${pid%.json}"
      case "$pid" in ''|*[!0-9]*) continue ;; esac
      kill -0 "$pid" 2>/dev/null && files+=("$f")
    done
  done
  if [ "${#files[@]}" -gt 0 ]; then
    # One jq for all of them; a torn file (a session writing its entry right
    # now) stops the stream, and only then is each file read on its own.
    jq -r '.name? // empty' "${files[@]}" 2>/dev/null \
      || for f in "${files[@]}"; do jq -r '.name? // empty' "$f" 2>/dev/null; done
  fi
  for f in "$NAME_DIR"/*; do
    [ -f "$f" ] || continue
    pid="${f##*/}"
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    if kill -0 "$pid" 2>/dev/null; then cat "$f" 2>/dev/null; else rm -f "$f"; fi
  done
}

COLOR_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/system-config/claude-launch-colors"
pick_color() {   # $1 = name; the first free colour from the name's slot, red last
  local f pid used="" candidate="red" i slot
  local order=(blue green yellow purple orange pink cyan)
  # Builtins where they answer the same (2026-12-05): every fork on this path
  # is a few milliseconds of every bare `claude`.
  [ -d "$COLOR_DIR" ] || mkdir -p "$COLOR_DIR" 2>/dev/null || return 0
  for f in "$COLOR_DIR"/*; do
    [ -f "$f" ] || continue
    pid="${f##*/}"
    if kill -0 "$pid" 2>/dev/null; then used="$used $(cat "$f" 2>/dev/null)"; else rm -f "$f"; fi
  done
  slot=$(( $(printf '%s' "$1" | cksum | cut -d' ' -f1) % 7 ))   # the slot claude-statusline computes too
  for i in 0 1 2 3 4 5 6; do
    case " $used " in
      *" ${order[$(( (slot + i) % 7 ))]} "*) ;;
      *) candidate="${order[$(( (slot + i) % 7 ))]}"; break ;;
    esac
  done
  [ "$dry_run" -eq 1 ] || printf '%s\n' "$candidate" > "$COLOR_DIR/$$" 2>/dev/null
  printf '%s' "$candidate"
}

unique_name() {   # "<base>", else "<base>-2", "<base>-3", ..., skipping names in use
  local base="$1" candidate="$1" n=1 names
  names=$(live_names)
  while [ -n "$names" ] && printf '%s\n' "$names" | grep -qxF -- "$candidate"; do
    n=$((n + 1)); candidate="$base-$n"
  done
  if [ "$dry_run" -eq 0 ] && { [ -d "$NAME_DIR" ] || mkdir -p "$NAME_DIR" 2>/dev/null; }; then
    printf '%s\n' "$candidate" > "$NAME_DIR/$$" 2>/dev/null
  fi
  printf '%s' "$candidate"
}

derive_name() {   # the naming rule: prompt slug, else repo@branch, else directory
  local top branch abs dir="${run_dir:-$PWD}"
  if [ -n "$prompt" ]; then
    slug "${prompt#/}"
  elif top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null); then
    branch=$(git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
    printf '%s' "${top##*/}${branch:+@$branch}"
  else
    abs="$(cd "$dir" 2>/dev/null && pwd || printf '%s' "$dir")"
    case "$abs" in /) printf '/' ;; *) abs="${abs%/}"; printf '%s' "${abs##*/}" ;; esac
  fi
}

# ── --remote: the phone route that needs no terminal ────────────────────────
REMOTE_RECENT_SECS="${CLAUDE_REMOTE_RECENT_SECS:-14400}"   # 4 hours

worked_here_recently() {   # 0 when this directory's transcripts hold one younger than the window
  local cfg d f m newest=0
  cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  # Claude Code's per-directory transcript folder is the working directory with
  # every character outside [A-Za-z0-9_-] replaced by '-' (read off the folder
  # names under projects/ on 2026-09-20: a path under /private/tmp/... lands as
  # "-private-tmp-...", the doubled '-' where "/-" appeared preserved, so this
  # is a per-character substitution and not `tr -s`).
  d="$cfg/projects/$(printf '%s' "$PWD" | tr -c 'a-zA-Z0-9_-' '-')"
  [ -d "$d" ] || return 1
  # A glob rather than `ls -t`: these are UUID file names today, but nothing
  # guarantees that, and the max is two lines either way.
  for f in "$d"/*.jsonl; do
    [ -f "$f" ] || continue
    m=$(/usr/bin/stat -f %m "$f" 2>/dev/null || echo 0)
    [ "$m" -gt "$newest" ] && newest="$m"
  done
  [ "$newest" -gt 0 ] || return 1
  [ "$(( $(date +%s) - newest ))" -lt "$REMOTE_RECENT_SECS" ]
}

# The bare `claude` aliases execute this launcher directly, bypassing
# claude-session.  Enrol only interactive local launches; `begin` rejects the
# primary checkout and non-clean worktrees (reviewed 2026-09-23). It was
# started in the background at the top (2026-12-05) and must have finished
# before the session's SessionStart `register` hook looks for its marker.
if [ -n "$_prep_begin_pid" ]; then
  wait "$_prep_begin_pid" 2>/dev/null || true
fi
[ -n "$_prep_dir" ] && rm -rf "$_prep_dir"

# ── Default-off MCP servers start every session disabled (2026-09-27) ───────
# Every server is listed in this identity's .claude.json and the OFF ones are
# named in the project's disabledMcpServers (generate-mcp-config.sh), so /mcp
# can turn one on. Turning it on edits that list, which would otherwise last
# for every later session in the project; putting the OFF names back here, per
# launch, is what makes "enabled" mean "enabled for this session". It also
# covers a directory the switch has never seen, whose project entry does not
# exist yet. scripts/lib/claude-mcp-off.sh has the key, the lock and the
# measurements. A project with another live session in it keeps its list,
# since that session may be the one a server was enabled in and Claude does
# not reconnect a server the list names. A headless (-p, --bg) or resumed
# (-c, -r) launch only CREATES a missing entry: it must not undo a server the
# owner enabled in the session it runs beside or is resuming, but a directory
# with no entry would otherwise start every listed server. A subcommand is
# not a session and gets nothing. Measured 2026-09-27 at about 21 ms with
# nothing to change (one git, one jq).
if [ "$subcommand" -eq 0 ] && [ "$dry_run" -eq 0 ] && [ "$strict_mcp" -eq 0 ] && declare -F sc_claude_mcp_off_reset >/dev/null; then
  if [ "$headless" -eq 1 ] || [ -n "$resume" ]; then
    sc_claude_mcp_off_reset "$PWD" missing-only
  else
    sc_claude_mcp_off_reset "$PWD"
  fi
fi

if [ "$remote" -eq 1 ]; then
  name="$(derive_name)"
  [ -n "$name" ] && name="$(unique_name "$name")"
  if worked_here_recently; then
    if [ "$dry_run" -eq 1 ]; then
      disclaim_note
      printf '%s remote-control -c%s\n' "$CLAUDE_BIN" "${*:+ $*}"
      printf '# and, only if that exits non-zero (nothing was recorded here after all):\n'
      printf '%s remote-control --name %s%s\n' "$CLAUDE_BIN" "$name" "${*:+ $*}"
      exit 0
    fi
    # FALL BACK ONLY ON A FAST FAILURE (corrected 2026-09-20 by the PR #28
    # review). `-c` exits non-zero for two very different reasons: nothing was
    # recorded for this directory, which is instant, or the session ran and
    # then ended badly -- Ctrl-C, a dropped network, an error mid-session.
    # Treating every non-zero the same way meant a Ctrl-C immediately spawned a
    # SECOND, differently-named Remote Control session against the user's
    # account, which on a phone reads as "my session forked". So: only a run
    # that never got going falls through. A signal exit (130 SIGINT, 143
    # SIGTERM) is never a fallback, however fast, because that is the user
    # changing their mind rather than a missing record. The message is
    # deliberately NOT matched: that would mean intercepting the session's own
    # stderr for its whole life, and hiding or delaying a live session's output
    # is a worse bug than the one it would catch.
    rc_started=$(date +%s)
    ${SC_CLAUDE_DISCLAIM:+"$SC_CLAUDE_DISCLAIM"} "$CLAUDE_BIN" remote-control -c "$@" && exit 0
    rc=$?
    rc_elapsed=$(( $(date +%s) - rc_started ))
    if [ "$rc_elapsed" -ge 5 ] || [ "$rc" -eq 130 ] || [ "$rc" -eq 143 ]; then
      printf 'claude-launch: `remote-control -c` ended after %ds (status %d) — not starting a second session\n' \
        "$rc_elapsed" "$rc" >&2
      exit "$rc"
    fi
    printf 'claude-launch: nothing was recorded for this directory after all; starting "%s"\n' "$name" >&2
  elif [ "$dry_run" -eq 1 ]; then
    disclaim_note
    printf '%s remote-control --name %s%s\n' "$CLAUDE_BIN" "$name" "${*:+ $*}"
    exit 0
  fi
  # An ARRAY, not an unquoted ${name:+...}: word-splitting applies to that
  # substitution's result, so a directory like "/Users/x/My Project" became
  # `--name My` plus a stray `Project` argument.
  remote_argv=(remote-control)
  [ -n "$name" ] && remote_argv+=(--name "$name")
  exec ${SC_CLAUDE_DISCLAIM:+"$SC_CLAUDE_DISCLAIM"} "$CLAUDE_BIN" "${remote_argv[@]}" "$@"
fi

# run: exec the session, or with --dry-run say that the official Claude Code
# binary would run, then the command line, and exit without starting anything.
run() {
  if [ "$dry_run" -eq 1 ]; then
    printf 'claude-launch: stock Claude Code (the official binary)\n'
    if [ -n "$login_resolved" ]; then
      if [ -n "${CLAUDE_CONFIG_DIR+x}" ]; then
        printf 'claude-launch: %s login (CLAUDE_CONFIG_DIR=%s)\n' "$login_resolved" "$CLAUDE_CONFIG_DIR"
      else
        printf 'claude-launch: %s login (CLAUDE_CONFIG_DIR unset)\n' "$login_resolved"
      fi
    fi
    [ -n "$run_dir" ] && printf 'claude-launch: in %s (-C)\n' "$run_dir"
    disclaim_note
    printf '%q ' "$@"; printf '\n'
    exit 0
  fi
  exec ${SC_CLAUDE_DISCLAIM:+"$SC_CLAUDE_DISCLAIM"} "$@"
}

precompact_resume() {   # the resume-from-summary pass
  if [ -n "$resume" ] && [ "$resume" != "picker" ] && [ "$fork" -eq 0 ] && [ "$headless" -eq 0 ] && [ -t 0 ] \
     && command -v claude-resume-compact >/dev/null 2>&1; then
    pick_arg=""; [ "$resume" != "continue" ] && pick_arg="$resume"
    if { transcript="$resume_transcript"; [ -n "$transcript" ] || transcript=$(claude-resume-compact pick ${pick_arg:+"$pick_arg"}); } \
       && measure=$(claude-resume-compact measure "$transcript"); then
      tokens="${measure#tokens=}"; tokens="${tokens%% *}"
      idle="${measure#*idle_min=}"; idle="${idle%% *}"
      sname="${measure#*name=}"; sname="${sname%% threshold_tokens=*}"
      printf 'claude-launch: %s holds %sk tokens (idle %dh %02dm); compacting it before the resume (Ctrl-C resumes as-is)\n' \
        "${sname:-$(basename "$transcript" .jsonl | cut -c1-8)}" "$((tokens / 1000))" "$((idle / 60))" "$((idle % 60))" >&2
      err=$(mktemp "${TMPDIR:-/tmp}/claude-launch.XXXXXX")
      claude-resume-compact precompact "$transcript" 2>"$err" &
      pass=$!
      trap 'kill "$pass" 2>/dev/null' INT
      started=$(date +%s)
      while kill -0 "$pass" 2>/dev/null; do
        printf '\rclaude-launch: compacting... %ds' "$(( $(date +%s) - started ))" >&2
        sleep 2
      done
      trap - INT
      wait "$pass"; pass_rc=$?
      if [ "$pass_rc" -eq 0 ]; then
        printf '\rclaude-launch: compacted in %ds; resuming from the summary\n' "$(( $(date +%s) - started ))" >&2
      elif [ "$pass_rc" -eq 3 ]; then
        # The session began on the other login (claude-resume-compact,
        # cmd_precompact): nothing failed, so it is not reported as a failure.
        printf '\rclaude-launch: no summary pass for a session of the other login; resuming as-is\n' >&2
        cat "$err" >&2
      else
        printf '\rclaude-launch: the compaction did not complete; resuming as-is\n' >&2
        cat "$err" >&2
      fi
      rm -f "$err"
    fi
  fi
}

if [ "$want_name" -eq 1 ]; then
  name="$(derive_name)"
  if [ -n "$name" ]; then
    name="$(unique_name "$name")"
    # The placeholder name, inherited by the session's hooks so
    # claude-session-title can tell it from a name chosen with /rename.
    export CLAUDE_SESSION_LAUNCH_NAME="$name"
    if [ -z "$prompt" ]; then
      color="$(pick_color "$name")"
      [ -n "$color" ] && { export SC_SESSION_COLOR="$color"; run "$CLAUDE_BIN" -n "$name" "$@" "/color $color"; }
    fi
    run "$CLAUDE_BIN" -n "$name" "$@"
  fi
fi

[ "$dry_run" -eq 1 ] || precompact_resume
run "$CLAUDE_BIN" "$@"
