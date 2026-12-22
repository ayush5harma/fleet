#!/usr/bin/env bash
# claude-delegation-guard: the mechanism behind the routing rule. A PostToolUse
# ACCOUNTANT on every tool, and a PreToolUse GATE on Read, Grep, Glob and Bash
# that applies only to a session running on the flagship model. Registered in
# claude-settings.base.json for both identities on both Macs.
#
# WHY. The owner's question, 2026-09-21: "how have we ensured that fable will
# always delegate tasks to sonnet and opus and fm than itself burning tokens".
# Until today the answer was a rule -- claude-rules/model-routing.md, read by
# the session that is supposed to obey it -- and a rule is advice a model can
# talk itself out of, especially the one grep that "will only take a second".
# The budget it spends is real: a Claude Max seat has a rolling 5-hour window
# and a 7-day window, and a flagship token spent reading a file is a flagship
# token missing from the decision that mattered. So the rule now has a floor
# under it: the tool calls that dump the most text into the session's own
# context are refused while the session model is the flagship, with a message
# naming the delegate, and every byte that does reach the session is counted.
#
# THE GATE APPLIES TO THE SESSION, NEVER TO A DELEGATE, AND THAT DISTINCTION IS
# MEASURED (2026-09-21, 2.1.278). A subagent's tool calls fire the SAME hooks,
# in the same process, with the SAME session_id as its parent -- captured from
# a real run: an Explore subagent's Read raised one PreToolUse with
# session_id 4117eda8..., identical to the parent's. A gate that stopped there
# would refuse the reading it had just demanded be delegated. What separates
# them is `agent_id` (with `agent_type`), present on every tool call a subagent
# makes and absent on the session's own. Both halves key off it: the gate exits
# at once when it is set, and the accountant writes no row for it -- a
# subagent's Read never enters the session's context, only its report does.
#
# WHICH MODEL THE SESSION IS ON is not in the hook payload (the common fields
# are session_id, transcript_path, cwd, prompt_id, permission_mode, effort,
# hook_event_name -- captured, no model), so it has to be told from outside,
# and there are two tellers:
#   * $CLAUDE_SESSION_MODEL, exported by claude-launch.sh at launch and
#     inherited by every hook (the docs: "A hook process inherits the parent
#     environment"). Explicit, so it WINS when it is set. A session started
#     without the wrapper has it unset, and the gate stays off.
#   * the live model, recorded per session by claude-statusline.sh, which is
#     handed `.model.id` on every refresh. This is the teller that matters on
#     this fleet, because -- measured 2026-09-21 -- `model` is unset in both
#     identities' settings.json (the floor leaves it unmanaged on purpose,
#     "changed constantly with /model"), so at launch there is frequently
#     nothing for claude-launch to read. It is also the only one of the two
#     that follows a `/model` change mid-session.
# A session with neither teller is ungated. That is the conservative default:
# this thing refuses tool calls, and refusing them on a guess is worse than
# not refusing them at all.
#
# The first sentence above stopped being true with Claude Code 2.1.345: tool,
# permission and Stop hooks are now handed `model` (the full id) and
# `context_window.context_window_size`. Captured 2026-12-21 on 2.1.353 from a
# `claude -p --model haiku` run: PreToolUse carried "model":
# "claude-haiku-5-5" and a context window of 1000000; UserPromptSubmit carried
# neither. It is deliberately NOT a third teller yet. It would gate what the
# two tellers leave alone on purpose: a headless delegate that happens to run
# on the brain's model (agent-arm's review tier, a `claude-task` given no
# alias) has no status line and an empty or alias-valued variable, and is
# ungated today because a delegate's reading is the point of delegating.
# Using the payload means first deciding how such a run says "I am a
# delegate"; until then the tellers stay as they are.
#
# WHAT IS REFUSED (exit 2, which the hooks reference documents as the blocking
# code -- "Claude sees the stderr message as the denial reason"), each with the
# cheap local fix named in the same line, because a refusal the model cannot
# act on is just a wall:
#   Read   a regular file over $DELEGATE_READ_LINES lines with no `limit`
#   Grep   output_mode "content", no `head_limit`, path a directory
#   Bash   find with no -maxdepth; git log with no -n/-<digit>/--max-count;
#          git diff with no path argument; cat/jq/sed -n/head -n <big> of a
#          file over $DELEGATE_FILE_BYTES
#   any    once this session's own direct output passes $DELEGATE_BUDGET_BYTES
# Everything else passes silently, and the whole gate is off for anything but
# the flagship.
#
# THE BASH PARSER IS A CHEAP SYNTACTIC ONE, AND ITS LIMITS ARE FALSE NEGATIVES
# BY DESIGN. It cuts at the shell separators without parsing quoting and never
# expands a glob (`set -f` around the word splitting), so `cat "dir with
# spaces/big file.txt"`, `cat *.txt` and a `#| head` comment all read as
# something it does not recognise and pass. That direction is the safe one:
# the cost is a call that should have been delegated, never a wrong refusal,
# and it is the same trade claude-sudo-session takes in the other direction.
# Nothing in a command is ever EVALUATED -- the words are only compared and
# used in `[ -f ]` tests -- which the suite asserts with a marker file that
# five `$(rm ...)` shapes would have deleted. Two ceilings keep a pathological
# command cheap (measured 2026-09-21, before them: 2000 pipe stages 4.5 s,
# 5000 `VAR=value ` prefixes 1.0 s, both now under 80 ms by not being
# analysed at all): $DELEGATE_MAX_CMD characters and $DELEGATE_MAX_SEGS
# segments.
#
# THE THREE EXEMPTIONS, each there because the shape it describes cannot burn
# the context it looks like it would: a pipeline with a bounded sink after the
# first segment (`| head`, `| wc`, `| tail`), a command that sends its output
# to /dev/null, and a bounded slice (`sed -n '1,140p'`, `head -n 200`) of even
# a large file. Without the third, this repo's own idiom for reading part of a
# file would have been refused by the guard that was written with it.
#
# WHAT IT COSTS. The accountant is the one that runs on EVERY tool call, so it
# is one jq process and one append: measured at 24-28 ms on a 1 MB tool
# response (`time` over 20 runs, 2026-09-21), the same band as the sudo hook's
# 28 ms. The gate runs only on four tools and only pays for `wc`/`stat` when a
# shape matches. Both always exit 0 unless the gate refuses; neither ever
# stores the content it measures -- the row is three numbers and a tool name.
#
# The offline contract is test/claude-floor/delegation-guard.sh.
set -u
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source-path=SCRIPTDIR source=lib/log.sh
. "$_LIBDIR/log.sh"
# has_local_bytes_fields: the fleet's one dataless-file rule. A cloud stub
# must never be READ here -- `wc -l` on one blocks with no timeout, which is
# how a switch hung in `head -c 1` on 2026-08-25 (PR #61 review).
# shellcheck source=lib/fs.sh
. "$_LIBDIR/fs.sh"

LOG="${DELEGATE_LOG:-$HOME/.cache/system-config/claude-delegation-guard.log}"
STATE="${SC_DELEGATION_DIR:-$HOME/.local/state/system-config/delegation}"
READ_LINES="${DELEGATE_READ_LINES:-400}"
FILE_BYTES="${DELEGATE_FILE_BYTES:-40000}"
# Past this the Read gate refuses on SIZE without counting lines at all, so a
# 500 MB file costs one stat rather than 600 ms of wc (PR #61 review).
READ_MAX_BYTES="${DELEGATE_READ_MAX_BYTES:-52428800}"
# 1.5 MB of direct output, about 375k tokens. It was 400 KB and it REFUSED
# every call past that, which wedged real sessions; it now only annotates the
# refusals the shape rules make anyway. See the gate for the measurement.
BUDGET_BYTES="${DELEGATE_BUDGET_BYTES:-1500000}"
BUDGET_NOTE=""
# The model whose sessions are gated: the BRAIN, which since 2026-09-26 is not
# a constant (it was the literal "fable" while that was the declared brain).
# Read from model-brain's own resolved answer, not settings.json's `model`:
# `/model opus` rewrites settings.json, and a flagship read from there would
# then gate every `claude-task` (CLAUDE_SESSION_MODEL=opus) until the next
# switch (PR review). With no resolved answer, the ranking's first Claude
# candidate. A substring match, case-folded, so `claude-opus-5-5` catches the
# status line's `claude-opus-5-5[1m]` while a delegated `-m opus` or
# `claude-opus-5` is not the brain. A bare alias (no hyphen) is not a brain at
# all and gates nothing; see gated_model. Read lazily in gated_model, so a hook
# call that never reaches the model question pays nothing.
FLAGSHIP="${DELEGATE_FLAGSHIP:-}"
BRAIN_CACHE="${MODEL_BRAIN_CACHE_DIR:-$HOME/.cache/system-config/model-brain}/claude.json"
BRAIN_RANKING="${MODEL_BRAIN_FILE:-$_LIBDIR/../../model-brain.json}"
PRUNE_DAYS="${DELEGATE_PRUNE_DAYS:-14}"
# The two ceilings on how much command text is worth analysing; see the head
# of bash_reason for what was measured past each.
MAX_CMD="${DELEGATE_MAX_CMD:-4000}"
MAX_SEGS="${DELEGATE_MAX_SEGS:-60}"

# session_file <session_id> <suffix>: the per-session path, with the id
# sanitised the way claude-sudo-session sanitises it -- a hook payload is data
# and its session_id is never spliced into a path unchecked.
session_file() {
  local s="$1"
  case "$s" in *[!A-Za-z0-9._-]*|'') s=unknown ;; esac
  printf '%s/%s%s' "$STATE" "$s" "$2"
}

# ── the accountant (PostToolUse, every tool) ────────────────────────────────
# ONE jq pass over the payload. `[.. | strings] | map(utf8bytelength)` is the
# size of everything that is text in the response, whatever the tool's schema
# is -- and the schemas really do all differ (measured 2026-09-21: Read returns
# {type, file:{filePath, content, numLines,...}}, Bash {stdout, stderr,
# interrupted, isImage, noOutputExpected}, Grep {mode, numFiles, filenames,
# content, numLines, totalLines}, Glob {filenames, durationMs, ...}), so a
# per-tool extractor would be a list to keep in step with the binary forever.
# The one tool that needs narrowing is Agent: its synchronous response carries
# the whole delegated run's statistics beside `content`, and only `content` --
# [{type:"text", text:"..."}], the final report -- reaches the session. Its
# ASYNC response (2.1.278 launches most agents async) carries no report at all,
# just the launch metadata, which is exactly what reaches the session at that
# moment; the report arrives later as a notification that no hook event covers.
# Either way an Agent row is excluded from the direct-bytes sum below: a budget
# meant to push work onto agents that counted the agents' own answers against
# itself would be self-defeating.
account() {
  command -v jq >/dev/null 2>&1 || exit 0
  local row session tool bytes now
  row=$(jq -r '
    def bytes: [.. | strings] | map(utf8bytelength) | add // 0;
    if (.agent_id // "") != "" then empty
    else
      [ (.session_id // "unknown"),
        (.tool_name // "unknown"),
        ( (.tool_response) as $r
          | ( if .tool_name == "Agent" and ($r | type) == "object" and ($r | has("content"))
              then ($r.content | bytes)
              else ($r | bytes) end ) | tostring )
      ] | @tsv
    end' 2>/dev/null) || exit 0
  [ -n "$row" ] || exit 0
  IFS=$'\t' read -r session tool bytes <<<"$row"
  case "$tool" in ''|*[!A-Za-z0-9_-]*) tool=other ;; esac
  case "$bytes" in ''|*[!0-9]*) exit 0 ;; esac

  local tsv; tsv="$(session_file "$session" .tsv)"
  if [ ! -f "$tsv" ]; then
    # The first row of a session is the one moment worth paying for a prune:
    # these files are tiny but a Mac accumulates sessions for ever, and a find
    # on every tool call would be most of this hook's cost.
    mkdir -p "$STATE" 2>/dev/null || exit 0
    chmod 700 "$STATE" 2>/dev/null || true
    /usr/bin/find "$STATE" -maxdepth 1 -type f \
      \( -name '*.tsv' -o -name '*.model' \) -mtime "+${PRUNE_DAYS}d" -delete 2>/dev/null || true
  fi
  # $EPOCHSECONDS rather than date(1): this runs on every tool call, and a
  # fork here is a third of the hook's whole budget. bash 3.2 has no such
  # variable, hence the fallback.
  now="${EPOCHSECONDS:-}"
  [ -n "$now" ] || now="$(date +%s)"
  printf '%s\t%s\t%s\n' "$now" "$tool" "$bytes" >> "$tsv" 2>/dev/null || true
  exit 0
}

# ── the gate (PreToolUse on Read, Grep, Glob, Bash) ─────────────────────────

# gated_model <session_id>: 0 when this session is on the flagship. The
# explicit teller wins; the status line's record is the fallback.
gated_model() {
  local m="${CLAUDE_SESSION_MODEL:-}" f
  if [ -z "$m" ]; then
    f="$(session_file "$1" .model)"
    [ -r "$f" ] && IFS= read -r m < "$f" 2>/dev/null
  fi
  [ -n "$m" ] || return 1
  if [ -z "$FLAGSHIP" ]; then
    FLAGSHIP=$(jq -r '.result.brain // empty' "$BRAIN_CACHE" 2>/dev/null) || FLAGSHIP=""
    [ -n "$FLAGSHIP" ] || FLAGSHIP=$(jq -r '.claude.brain[0].model // empty' "$BRAIN_RANKING" 2>/dev/null) || FLAGSHIP=""
    FLAGSHIP=$(printf '%s' "$FLAGSHIP" | tr '[:upper:]' '[:lower:]')
    # A resolved brain is a full id (claude-opus-5-5). When model-brain could
    # not verify one (offline, signed out, a fresh Mac) it keeps the first
    # ranked candidate, which is a bare family alias (`opus`), and a substring
    # match on that gated every `claude-task -m opus` delegate and every id with
    # "opus" in it. A bare alias names a family, not the brain, so it gates
    # nothing: no answer is the conservative one, and the gate comes back with
    # the next verified resolve. An explicit DELEGATE_FLAGSHIP is taken as given.
    case "$FLAGSHIP" in *-*) ;; *) return 1 ;; esac
  fi
  case "$(printf '%s' "$m" | tr '[:upper:]' '[:lower:]')" in
    *"$FLAGSHIP"*) return 0 ;;
  esac
  return 1
}

# abspath <word> <cwd>: a tool input's path is given relative to the hook's own
# `cwd` field (measured: a Grep of "tree" from that directory), so nothing here
# resolves against $PWD, which is whatever Claude Code's process happens to be.
abspath() {
  case "$1" in
    /*) printf '%s' "$1" ;;
    *)  printf '%s/%s' "${2:-$PWD}" "$1" ;;
  esac
}

# human <bytes>: the number as a person reads it. Bytes under a kilobyte are
# printed as bytes, because `$((n / 1024))` prints "0 KB" for anything smaller
# and a message that says "0 KB passed" reads as nonsense (PR #61 review).
human() {
  if [ "$1" -lt 1024 ]; then printf '%s bytes' "$1"
  elif [ "$1" -lt 1048576 ]; then printf '%s KB' "$(( $1 / 1024 ))"
  else printf '%s.%s MB' "$(( $1 / 1048576 ))" "$(( ($1 % 1048576) * 10 / 1048576 ))"; fi
}

# refuse <reason>: the one exit-2 path. $BUDGET_NOTE is appended when this
# session has already taken more direct output than the budget -- the budget
# no longer refuses anything on its own (see the gate), so this is where it is
# heard, together with the two ways to turn the gate off.
refuse() {
  printf 'delegate to an Explore or general-purpose subagent: %s%s\n' "$1" "${BUDGET_NOTE:-}" >&2
  log_quiet "refused $TOOL: $1"
  exit 2
}

# direct_bytes <tsv>: this session's own tool output, Agent rows excluded (see
# the accountant's header for why). One awk, no matter how long the session.
direct_bytes() {
  [ -f "$1" ] || { printf '0'; return 0; }
  /usr/bin/awk -F'\t' '$2 != "Agent" { n += $3 } END { printf "%d", n + 0 }' "$1" 2>/dev/null || printf '0'
}

# segments <command>: the command cut at the shell separators, one per line,
# the same cheap syntactic split claude-sudo-session uses (and with the same
# honest limit: it does not parse quoting, so a separator inside a string
# reads as one). Leading wrappers, groupings and VAR=value assignments are
# stripped so the first word really is the command.
segments() {
  printf '%s\n' "$1" \
    | /usr/bin/sed -e 's/||/\'$'\n''/g' -e 's/|&/\'$'\n''/g' -e 's/&&/\'$'\n''/g' \
                   -e 's/[;|]/\'$'\n''/g' \
    | /usr/bin/awk '
        { line = $0
          sub(/^[[:space:]]*/, "", line)
          changed = 1
          while (changed) {
            changed = 0
            if (sub(/^[({!][[:space:]]*/, "", line)) changed = 1
            if (sub(/^(then|else|do|time|exec|env|xargs|nohup|command)[[:space:]]+/, "", line)) changed = 1
            if (match(line, /^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+/)) {
              line = substr(line, RLENGTH + 1); changed = 1
            }
          }
          print line }'
}

unquote() { local w="$1"; w="${w//\'/}"; printf '%s' "${w//\"/}"; }

# big_file <cwd> <word...>: the first argument that is an existing regular file
# over the byte threshold, printed as "<word> <bytes>". Redirection targets are
# skipped, because `cat > notes.md <<EOF` reads nothing at all.
big_file() {
  local cwd="$1"; shift
  local w abs sz skip=0
  for w in "$@"; do
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    case "$w" in
      '>'|'>>'|'<'|'1>'|'2>') skip=1; continue ;;
      '>'*|'<'*|'-'*) continue ;;
    esac
    w="$(unquote "$w")"
    abs="$(abspath "$w" "$cwd")"
    [ -f "$abs" ] || continue
    sz="$(/usr/bin/stat -f %z "$abs" 2>/dev/null || echo 0)"
    if [ "$sz" -gt "$FILE_BYTES" ]; then printf '%s %s' "$w" "$sz"; return 0; fi
  done
  return 1
}

# span_bounded <word...>: 0 when a sed range keeps the output under the read
# threshold -- `sed -n '1,140p' big.sh` is a slice, not a dump, and it is this
# repo's own idiom for reading part of a file.
span_bounded() {
  local w r lo hi
  for w in "$@"; do
    r="$(unquote "$w")"
    case "$r" in
      [0-9]*,[0-9]*)
        lo="${r%%,*}"; hi="${r##*,}"; hi="${hi%%[!0-9]*}"   # '1,140p' -> 1 and 140
        case "$hi" in ''|*[!0-9]*) continue ;; esac
        # Same reason as head_big: a 20-digit bound is not arithmetic bash
        # will do quietly, and such a range is not a slice anyway.
        { [ "${#lo}" -gt 18 ] || [ "${#hi}" -gt 18 ]; } && continue
        [ $(( hi - lo + 1 )) -le "$READ_LINES" ] && return 0 ;;
    esac
  done
  return 1
}

# head_big <word...>: 0 when `head -n N` asks for more than the read threshold.
# A default `head` (ten lines) or a small -n costs nothing and is left alone.
# A count too long to be a shell integer is taken as big WITHOUT arithmetic:
# `head -n 99999999999999999999` (20 digits) made bash print "value too great
# for base" to stderr and fall through as ALLOWED (measured 2026-09-21), which
# is both a wrong answer and noise from a hook that is supposed to be silent.
head_big() {
  local prev="" w n
  for w in "$@"; do
    if [ "$prev" = "-n" ]; then
      n="$(unquote "$w")"
      case "$n" in ''|*[!0-9]*) prev="$w"; continue ;; esac
      [ "${#n}" -gt 18 ] && return 0
      [ "$n" -gt "$READ_LINES" ] && return 0
    fi
    prev="$w"
  done
  return 1
}

# stdout_to_devnull <command>: 0 when the command really sends its STANDARD
# OUTPUT to /dev/null, which is the only redirect that means "none of this
# reaches the session". The first version matched /dev/null ANYWHERE, and the
# reviewer measured what that gave away: `cat <108 KB file> 2>/dev/null` and
# `find / 2>/dev/null` -- the latter being THE idiom -- both passed, and a
# model that wanted past the gate could append `2>/dev/null` to anything.
# `&>` and `1>` count, `2>` and `3>` do not; spaces around the `>` are
# normalised first so `> /dev/null` reads the same as `>/dev/null`.
stdout_to_devnull() {
  printf '%s' "$1" | /usr/bin/sed 's/[[:space:]]*>[[:space:]]*/>/g' \
    | /usr/bin/grep -qE '(^|[^0-9])(&|1)?>/dev/null'
}

bash_reason() {   # <command> <cwd>; prints the reason and returns 0 when heavy
  local cmd="$1" cwd="$2" seg i=0 hit
  stdout_to_devnull "$cmd" && return 1
  # A command longer than this is not the shape this cheap parser was built
  # for, and the awk pass that strips leading wrappers is quadratic in the
  # length of one segment: measured 2026-09-21, 5000 `VAR=value ` prefixes
  # cost 1.0 s. Past the cap the gate simply does not analyse, which is the
  # same fail-open every other unrecognised shape gets.
  [ "${#cmd}" -le "$MAX_CMD" ] || return 1

  local -a segs=()
  while IFS= read -r seg; do
    [ -n "$seg" ] && segs+=("$seg")
  done < <(segments "$cmd")
  [ "${#segs[@]}" -gt 0 ] || return 1
  # Likewise for a pipeline of hundreds of stages: 2000 of them cost 4.5 s,
  # inside the hook's 10 s budget but for no gain -- nothing this gate refuses
  # hides in the two-hundredth segment of a pipe.
  [ "${#segs[@]}" -le "$MAX_SEGS" ] || return 1

  set -f   # the words are data; a `*` in them must not glob the cwd
  # Pass one: a bounded sink downstream of the first command bounds the whole
  # pipeline's output, and the output is the only thing that costs context.
  for seg in "${segs[@]}"; do
    i=$((i + 1))
    [ "$i" -gt 1 ] || continue
    # shellcheck disable=SC2086
    set -- $seg
    # `${...##*/}` rather than basename: this runs once per pipeline
    # segment and a fork here is most of the gate's cost.
    case "${1:-}" in */*) set -- "${1##*/}" "${@:2}" ;; esac
    case "${1:-}" in head|tail|wc) set +f; return 1 ;; esac
  done

  for seg in "${segs[@]}"; do
    # shellcheck disable=SC2086
    set -- $seg
    [ "$#" -gt 0 ] || continue
    local base="${1##*/}"
    case "$base" in
      find)
        case " $seg " in *' -maxdepth '*|*' -delete '*|*' -quit '*) continue ;; esac
        set +f; printf 'find with no -maxdepth walks the whole tree (add -maxdepth, or pipe to head)'; return 0 ;;
      git)
        # Step past git's OWN options before reading the subcommand (PR #61
        # review): `git -C <worktree> diff` is this repo's own idiom -- every
        # agent here runs it -- and `git --no-pager log` is the other common
        # wrapper. Keying on $2 let both walk straight through the gate.
        # `shift 2` is guarded, because a `shift` past the end leaves the
        # arguments untouched and this loop would never end.
        shift
        while [ "$#" -gt 0 ]; do
          case "$1" in
            -C|-c|--git-dir|--work-tree|--namespace|--exec-path)
              [ "$#" -ge 2 ] || break; shift 2 ;;
            --git-dir=*|--work-tree=*|--namespace=*|--exec-path=*|--no-pager|-P|--paginate|\
            --bare|--literal-pathspecs|--no-replace-objects|--no-optional-locks) shift ;;
            *) break ;;
          esac
        done
        case "${1:-}" in
          log)
            case " $seg " in *' -n '*|*' --max-count'*) continue ;; esac
            case "$seg" in *' -'[0-9]*) continue ;; esac
            set +f; printf 'git log with no -n or --max-count prints the whole history (add -n 20)'; return 0 ;;
          diff)
            case " $seg " in
              *' --stat'*|*' --numstat'*|*' --shortstat'*|*' --name-only'*|*' --name-status'*|\
              *' --compact-summary'*|*' --quiet'*|*' -s '*|*' --exit-code'*) continue ;;
            esac
            # A path argument is what makes a diff bounded. `--` introduces
            # one explicitly; otherwise an operand that exists as a path is
            # one, while `HEAD~3` or `--cached` is not. One shift: the global
            # options are already gone and $1 is `diff`.
            shift
            hit=""
            for w in "$@"; do
              case "$w" in --) hit=path; break ;; -*) continue ;; esac
              [ -e "$(abspath "$(unquote "$w")" "$cwd")" ] && { hit=path; break; }
            done
            [ -n "$hit" ] && continue
            set +f; printf 'git diff with no path argument prints every hunk in the tree (name a path, or --stat)'; return 0 ;;
        esac ;;
      cat|jq|sed|head)
        case "$base" in
          sed)  case " $seg " in *' -n '*) ;; *) continue ;; esac
                span_bounded "$@" && continue ;;
          head) head_big "$@" || continue ;;
          jq)   case " $seg " in *' empty '*) continue ;; esac ;;
        esac
        case "$seg" in *'<<'*) continue ;; esac   # a heredoc reads nothing
        if hit="$(big_file "$cwd" "$@")"; then
          set +f
          printf '%s is %s bytes; reading it whole costs the session that context (use a range, or a subagent)' \
            "${hit%% *}" "${hit##* }"
          return 0
        fi ;;
    esac
  done
  set +f
  return 1
}

gate() {
  local input tool cwd session agent file_path limit omode head_limit gpath command
  input=$(cat 2>/dev/null || true)
  [ "${DELEGATE_GUARD:-on}" = off ] && exit 0
  command -v jq >/dev/null 2>&1 || exit 0
  # EVERY FIELD COMES BACK BASE64-ENCODED, one per line (PR #61 review,
  # finding 2). The first version joined them with the unit separator and read
  # them with one `read -r`, which takes exactly ONE LINE -- so a multi-line
  # Bash command was judged on its first line alone, and the two shapes that
  # proves are opposite mistakes: `cat huge.txt |\n  head -50` was REFUSED
  # (the `| head` exemption sat on line 2) and a `for` loop whose body reads a
  # large file PASSED (the heavy segment sat on line 2). A `cwd` or a path
  # holding a newline had the same hole. @base64's alphabet has no newline, so
  # one field per line is unambiguous, an empty field is an empty line and
  # keeps its position, and the decode happens per field, only for the fields
  # the tool at hand actually uses.
  local -a f=()
  while IFS= read -r line; do f+=("$line"); done < <(printf '%s' "$input" | jq -r '
    def s: if . == null then "" else tostring end;
    [ .tool_name, .cwd, .session_id, (.agent_id // ""),
      .tool_input.file_path, .tool_input.limit,
      .tool_input.output_mode, .tool_input.head_limit, .tool_input.path,
      .tool_input.command ] | map(s | @base64) | .[]' 2>/dev/null)
  [ "${#f[@]}" -eq 10 ] || exit 0
  d() { [ -n "${f[$1]}" ] && printf '%s' "${f[$1]}" | /usr/bin/base64 -d 2>/dev/null; }
  tool="$(d 0)"; cwd="$(d 1)"; session="$(d 2)"; agent="$(d 3)"
  TOOL="$tool"
  # A DELEGATE's own tool call: the whole point of the gate, never its target.
  [ -n "$agent" ] && exit 0
  gated_model "$session" || exit 0

  # THE BUDGET DOES NOT REFUSE ANYTHING BY ITSELF (PR #61 review, finding 1).
  # It used to refuse EVERY Read, Grep, Glob and Bash once passed, and the
  # reviewer measured what that means in a real session: with 585 KB
  # accounted, `echo hi`, `git status --short`, `git commit -m wip`,
  # `nix-switch --no-update`, a five-line Read WITH a limit and a bare Glob
  # were all refused -- a session that can no longer commit, test or switch,
  # mid-task, with no way out named in the message. 400 KB is also only about
  # 100k tokens, which an ordinary session passes without doing anything
  # wrong. So the budget is now a NOTE carried on the refusals the shape rules
  # make anyway, the default is 1.5 MB, and the note names the two ways out.
  # A light call is never refused for it.
  local tsv used
  tsv="$(session_file "$session" .tsv)"
  used="$(direct_bytes "$tsv")"
  if [ "$used" -gt "$BUDGET_BYTES" ]; then
    BUDGET_NOTE=" -- this session has taken $(human "$used") of direct tool output (budget $(human "$BUDGET_BYTES")); DELEGATE_GUARD=off in the next launch's environment, or DELEGATE_BUDGET_BYTES=0, turns this off"
  fi

  case "$tool" in
    Read)
      limit="$(d 5)";      [ -n "$limit" ] && exit 0
      file_path="$(d 4)";  [ -n "$file_path" ] || exit 0
      local f lines sz
      f="$(abspath "$file_path" "$cwd")"
      # A page count is not a line count: an image or a PDF is read as pages
      # and a subagent would pay exactly the same, so the advice would be wrong.
      case "$(printf '%s' "$f" | tr '[:upper:]' '[:lower:]')" in
        *.png|*.jpg|*.jpeg|*.gif|*.webp|*.bmp|*.pdf|*.ipynb) exit 0 ;;
      esac
      [ -f "$f" ] || exit 0
      # ONE stat answers both guards (PR #61 review). A dataless cloud stub is
      # never counted: reading one has no timeout and blocks for ever, and
      # `wc -l` is a read. And the SIZE is checked before the line count,
      # because `wc -l` is unbounded work on the gate's own clock -- 597 ms on
      # a 538 MB file -- while a file that large is heavy whatever its lines.
      local fields
      fields="$(/usr/bin/stat -f '%Sf %z %b' "$f" 2>/dev/null)" || exit 0
      # shellcheck disable=SC2086  # three fields, none able to hold a space
      set -- $fields
      has_local_bytes_fields "${1:-}" "${2:-0}" "${3:-0}" || exit 0
      sz="${2:-0}"
      if [ "$sz" -gt "$READ_MAX_BYTES" ]; then
        refuse "${f##*/} is $((sz / 1048576)) MB: read it with a limit, or have a subagent read it and report back"
      fi
      lines="$(/usr/bin/wc -l < "$f" 2>/dev/null | tr -d ' ')"
      case "$lines" in ''|*[!0-9]*) exit 0 ;; esac
      [ "$lines" -gt "$READ_LINES" ] || exit 0
      refuse "${f##*/} is $lines lines (over $READ_LINES): read it with a limit, or have a subagent read it and report back"
      ;;
    Grep)
      omode="$(d 6)";      [ "$omode" = content ] || exit 0
      head_limit="$(d 7)"; [ -n "$head_limit" ] && exit 0
      gpath="$(d 8)"
      local p; p="$(abspath "${gpath:-.}" "$cwd")"
      [ -d "$p" ] || exit 0
      refuse "a whole-tree content grep returns every matching line (add head_limit, or send an Explore subagent)"
      ;;
    Bash)
      command="$(d 9)"
      [ -n "$command" ] || exit 0
      local reason
      reason="$(bash_reason "$command" "$cwd")" || exit 0
      [ -n "$reason" ] || exit 0
      refuse "$reason"
      ;;
  esac
  exit 0
}

TOOL=""
case "${1:-}" in
  --account) account ;;
  --gate)    gate ;;
  # --direct-bytes <session_id> is the definition of record, for a human and
  # for the suite. claude-statusline repeats the one awk line rather than
  # calling this, deliberately: it runs up to three times a second per pane,
  # and a second fork there costs more than the duplicated line does (the
  # suite asserts the two agree, by running the real status line).
  --direct-bytes) direct_bytes "$(session_file "${2:-unknown}" .tsv)"; printf '\n'; exit 0 ;;
  --bash-reason)  TOOL=Bash; bash_reason "${2:-}" "${3:-$PWD}" && printf '\n'; exit 0 ;;
  *) printf 'usage: claude-delegation-guard --account | --gate | --direct-bytes <session> | --bash-reason <command> [cwd]\n' >&2; exit 0 ;;
esac
