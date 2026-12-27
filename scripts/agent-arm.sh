#!/usr/bin/env bash
# Cross-provider subtask launcher. The lead keeps judgment; this sends one
# bounded role to an explicitly named lower model and makes that choice visible.
#
# FLEET (2026-11-30). When `fleet` answers (lib/fleet-ask.sh), the call is
# routed and run lean: `fleet route --role R --delegated` names the login,
# model, effort and MCP servers. A named tool is honoured: an arm named for an
# independent review must not quietly become another provider, so only that
# tool's candidates are used, and none with allowance is exit 4. `auto` takes
# the router's best usable candidate. The prompt is the fixed role preamble in
# lib/fleet-role-prompts/<role>.md and then the task, so calls of one role
# start with identical text. The run has a time limit per role, is recorded
# with `fleet run record`, and a limit error is reported with `fleet quota
# note-limit` before the next candidate is tried once. When `fleet` does not
# answer (missing, paused, slow, status 1) a named claude or codex runs exactly
# as it did before fleet existed, and `auto` is the claude arm of the same role.
# agy is the exception: without a routed answer naming an automatic account that
# passes `agy-profile check` it exits 4 and never runs bare `agy` (the real
# home is the primary account, which is never used automatically).
#
# The turn limit the brief asked for does not exist: `claude --help` (2.1.332)
# lists no turn option, only --max-budget-usd, a dollar cap that means nothing
# on a subscription, and `codex exec --help` lists none. The time limit is the
# one budget every tool shares; agy's own --print-timeout is set to it.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: agent-arm --list
       agent-arm [--label <short-label>] [--implementer-family <F>] <claude|codex|agy|auto> <explore|implement|review|trivial>
       agent-arm [--label <short-label>] fm <summarise|commit-msg|tokens|title>

--list names, per provider and role, the model the fleet router picks now
(`none` or `hold` when it picks none), or the declared tier with a note when the
router does not answer.
The complete task is read from stdin. The optional label is UI metadata only.
`auto` lets the fleet router choose the tool; a named tool is kept.
--implementer-family names the vendor, tool or model that did the work being
reviewed, so a review never goes to the implementer's own vendor.
Exit 4 means that provider is unavailable on this host; choose another arm.
EOF
  exit 2
}

provider_bin() {
  case "$1" in
    claude) printf '%s\n' "${AGENT_ARM_CLAUDE_BIN:-claude}" ;;
    codex) printf '%s\n' "${AGENT_ARM_CODEX_BIN:-codex}" ;;
    agy) printf '%s\n' "${AGENT_ARM_AGY_BIN:-agy}" ;;
    fm) printf '%s\n' "${AGENT_ARM_FM_TASK_BIN:-fm-task}" ;;
    agy-profile) printf '%s\n' "${AGENT_ARM_AGY_PROFILE_BIN:-agy-profile}" ;;
  esac
}

available() { command -v "$(provider_bin "$1")" >/dev/null 2>&1; }

# What a Claude delegate execs: what every other launch does (claude-tcc's
# bundle, else `claude`), so a delegate is not the one launch that runs the
# bare version and moves Anthropic's hardlink. Asked only when a Claude arm is
# about to run, so --list and the other arms never build a bundle. It needs
# ARM_LIB, set below.
claude_exec() {
  if [ -n "${AGENT_ARM_CLAUDE_BIN:-}" ]; then printf '%s\n' "$AGENT_ARM_CLAUDE_BIN"; return 0; fi
  if [ -r "$ARM_LIB/claude-bin.sh" ]; then
    # shellcheck source=lib/claude-bin.sh
    . "$ARM_LIB/claude-bin.sh"; sc_claude_bin </dev/null
  else printf 'claude\n'; fi
}

# A routed run takes its model from the router. model-brain.json's tiers
# (2026-09-26) are what an unrouted run takes, and what fills a model the router
# left empty; they are read through the resolver so the ids are declared once,
# and a tier lookup reads the ranking and never probes. The posture (plan mode, sandbox) stays here, where
# the invocation is.
# In the repo the resolver is model-brain.sh beside this file; deployed, both
# live in ~/.local/bin without the extension (hosts/common/home/scripts.nix),
# and a sibling-only lookup made every tier empty on a real Mac (measured
# 2026-09-27: `agent-arm --list` printed "model-brain.sh: No such file" per
# role). So: the repo name, then the deployed name, then PATH.
_arm_dir="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")")"
if [ -f "$_arm_dir/model-brain.sh" ]; then MODEL_BRAIN="$_arm_dir/model-brain.sh"
elif [ -f "$_arm_dir/model-brain" ]; then MODEL_BRAIN="$_arm_dir/model-brain"
else MODEL_BRAIN="$(command -v model-brain 2>/dev/null || printf '%s' "$_arm_dir/model-brain.sh")"
fi
# The fleet helpers and the role preambles live in lib/, beside the script in
# the repo and in the store; the clone is the last resort, as for the launchers.
ARM_LIB="$_arm_dir/lib"
[ -d "$ARM_LIB" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  ARM_LIB="$_sc_r/scripts/lib"; }
[ -d "$ARM_LIB" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
unset _arm_dir
# A lookup that fails is an empty answer and never an abort: under `set -e` a
# failing command substitution ended the script with no message at all, and an
# empty model must reach the check that refuses it, not a tool.
# Its own stderr is dropped: a failing resolver prints a line per lookup, and the
# one refusal below says what to do.
tier() { bash "$MODEL_BRAIN" get "$1" "tier.$2" </dev/null 2>/dev/null || true; }
tier_effort() { bash "$MODEL_BRAIN" get "$1" "tier.$2.effort" </dev/null 2>/dev/null || true; }

# The router is the one source of the model a routed run takes, so the list
# asks it as a run does (2026-12-27: the list read model-brain.json and said
# review=opus while `fleet route --role review --delegated` picked fable). A
# cell is that tool's first candidate, `none` when the router has none for it,
# `hold` when it holds every login. The answer is live: quota moves it, and a
# run also passes its task, whose size can rule agy out. The
# declared tiers are what an unrouted run takes, so they are shown only when
# the router is not there to answer, and the line says so.
list_providers() {
  local provider state role cell cells rc routed_list=0 unanswered note scratch=""
  if [ -r "$ARM_LIB/fleet-ask.sh" ]; then
    # shellcheck source=lib/fleet-ask.sh
    . "$ARM_LIB/fleet-ask.sh"
    if sc_fleet_ready; then routed_list=1; scratch="$(mktemp "${TMPDIR:-/tmp}/agent-arm.XXXXXX")"; fi
  fi
  for provider in claude codex agy fm; do
    if available "$provider"; then state=available; else state=missing; fi
    if [ "$provider" = fm ]; then printf '%s\t%s\tsummarise commit-msg tokens title\n' "$provider" "$state"; continue; fi
    cells=""; unanswered=""
    for role in explore implement review trivial; do
      cell=""
      if [ "$routed_list" -eq 1 ] && [ "$state" = available ]; then
        rc=0; sc_fleet_json "$scratch" route --role "$role" --delegated --repo "$PWD" --prefer-tool "$provider" || rc=$?
        case "$rc" in
          0) cell="$(jq -r --arg want "$provider" '[., (.fallbacks[]?)] | map(select(.tool == $want))
               | if length == 0 then "none" else (.[0].model // "") end' "$scratch" 2>/dev/null)" || cell="" ;;
          3) cell=hold ;;
          # Status 1 is also what the router says when no login has a model
          # for the role; anything else is a failure, of this call only.
          *) if jq -e '.no_candidate == true' "$scratch" >/dev/null 2>&1; then cell=none; fi ;;
        esac
      fi
      if [ -z "$cell" ]; then
        cell="$(tier "$provider" "$role")"
        if [ "$state" = available ]; then unanswered="$unanswered${unanswered:+ }$role"; fi
      fi
      cells="$cells${cells:+ }$role=$cell"
    done
    case "$unanswered" in
      "") note="" ;;
      "explore implement review trivial") note=" (declared: the router did not answer)" ;;
      *) note=" (declared, the router did not answer for: $unanswered)" ;;
    esac
    printf '%s\t%s\t%s%s\n' "$provider" "$state" "$cells" "$note"
  done
  [ -z "$scratch" ] || rm -f "$scratch"
}

label="stdin-task"
implementer_family=""
if [ "${1:-}" = "--list" ]; then
  [ "$#" -eq 1 ] || usage
  list_providers
  exit 0
fi
while [ "$#" -gt 0 ]; do
  case "$1" in
    --label) [ "$#" -ge 3 ] && [ "${2#--}" = "$2" ] || usage; label="$2"; shift 2 ;;
    --implementer-family) [ "$#" -ge 3 ] && [ "${2#--}" = "$2" ] || usage; implementer_family="$2"; shift 2 ;;
    *) break ;;
  esac
done
[ "$#" -eq 2 ] || usage
provider="$1"
role="$2"
case "$provider" in claude|codex|agy|fm|auto) ;; *) usage ;; esac
case "$label" in
  *$'\n'*|*$'\r'*) printf 'agent-arm: label must be one line\n' >&2; exit 2 ;;
esac
[ "${#label}" -le 80 ] || { printf 'agent-arm: label must be at most 80 characters\n' >&2; exit 2; }
if printf '%s' "$label" | LC_ALL=C grep -q '[^ -~]'; then
  printf 'agent-arm: label must contain printable ASCII only\n' >&2
  exit 2
fi
case "$implementer_family" in
  *$'\n'*|*$'\r'*) printf 'agent-arm: --implementer-family must be one line\n' >&2; exit 2 ;;
esac
if printf '%s' "$implementer_family" | LC_ALL=C grep -q '[^ -~]' || [ "${#implementer_family}" -gt 80 ]; then
  printf 'agent-arm: --implementer-family must be printable ASCII of at most 80 characters\n' >&2
  exit 2
fi

# The posture of one tool in one role (plan mode, sandbox): sets mode, sandbox
# or model, or returns 1 for a pair that does not exist.
posture() {
  case "$1:$role" in
    claude:implement) mode=auto ;;
    claude:explore|claude:review|claude:trivial) mode=plan ;;
    codex:implement) sandbox=workspace-write ;;
    codex:explore|codex:review|codex:trivial) sandbox=read-only ;;
    agy:implement) mode=accept-edits ;;
    agy:explore|agy:review|agy:trivial) mode=plan ;;
    fm:summarise|fm:commit-msg|fm:tokens|fm:title) model=system ;;
    *) return 1 ;;
  esac
}
if [ "$provider" = auto ]; then posture claude || usage; else posture "$provider" || usage; fi

if [ "$provider" != auto ]; then
  bin="$(provider_bin "$provider")"
  if ! available "$provider"; then
    printf 'agent-arm: provider=%s unavailable (%s is not on PATH); choose another listed arm\n' "$provider" "$bin" >&2
    exit 4
  fi
fi

# ── Fleet: ask once, and only if it will answer ─────────────────────────────
work=""            # a scratch directory, made only when fleet is asked
task_file=""       # the task, once stdin has been read into it
routed=0
if [ -r "$ARM_LIB/fleet-ask.sh" ]; then
  # shellcheck source=lib/fleet-ask.sh
  . "$ARM_LIB/fleet-ask.sh"
  if sc_fleet_ready; then routed=1; fi
fi

if [ "$routed" -eq 1 ]; then
  work="$(mktemp -d "${TMPDIR:-/tmp}/agent-arm.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  task_file="$work/task"
  cat > "$task_file"
fi

# run_final <cmd...>: today's single exec or, when stdin was already read for
# the router, the same command fed from the file (an exec would leave the
# scratch directory behind).
run_final() {
  if [ -n "$task_file" ]; then
    local rc=0
    "$@" < "$task_file" || rc=$?
    exit "$rc"
  fi
  exec "$@"
}

# ── The routed run ──────────────────────────────────────────────────────────
# Time limit per role in seconds, set against what a bounded delegate of that
# role has to do: a one-line answer, a read-only search, a diff review, a small
# change. AGENT_ARM_TIME_LIMIT overrides all four.
time_limit() {
  if [ -n "${AGENT_ARM_TIME_LIMIT:-}" ]; then printf '%s' "$AGENT_ARM_TIME_LIMIT"; return; fi
  case "$1" in explore) echo 600 ;; review) echo 900 ;; implement) echo 1800 ;; *) echo 180 ;; esac
}

# bounded <secs> <outfile> <errfile> <function>: run the function with the
# prompt on stdin. Returns its status, or 124 at the limit. The delegate is a
# pipeline or a wrapper around the tool, so it runs in a process group of its
# own (job control, which gives a background job its own group) and the limit
# kills the group: walking the tree with pgrep lost a child forked between the
# walk and the kill, and that child outlived the limit. A person's Ctrl-C
# reaches the parent only, because the group is not the terminal's, so the
# parent forwards it.
bounded() {
  local secs="$1" o="$2" e="$3" n=0
  shift 3
  set -m
  ( "$@" ) >"$o" 2>"$e" <"$work/prompt" &
  delegate=$!
  set +m
  trap 'kill -TERM -- "-$delegate" 2>/dev/null; exit 130' INT TERM
  while kill -0 "$delegate" 2>/dev/null; do
    if [ "$n" -ge $((secs * 5)) ]; then
      kill -TERM -- "-$delegate" 2>/dev/null || true
      sleep 0.2
      kill -KILL -- "-$delegate" 2>/dev/null || true
      wait "$delegate" 2>/dev/null || true
      trap - INT TERM
      return 124
    fi
    sleep 0.2
    n=$((n + 1))
  done
  local rc=0
  wait "$delegate" || rc=$?
  trap - INT TERM
  return "$rc"
}

# The limit errors the three tools print: Claude Code's "usage limit reached"
# and "hit your limit", Codex's usage limit, agy's quota and RESOURCE_EXHAUSTED,
# and a bare 429. Only a non-zero exit that prints one of them is a limit error.
LIMIT_RE='usage limit|limit reached|hit your limit|rate.?limit|too many requests|quota (exceeded|exhausted)|resource_exhausted|(^|[^0-9])429([^0-9]|$)'

# mcp_file_for <client> <servers csv> <present 0|1>: the path of the per-run
# server file on stdout, or nothing. Claude always gets one (empty when there
# are no servers or fleet cannot build it: it never starts a server it was not
# given); Codex gets one only when a list was produced.
mcp_file_for() {
  local client="$1" servers="$2" present="$3" out
  out="$work/mcp.$client.$RANDOM"
  if [ "$client" = claude ] && [ -z "$servers" ]; then
    printf '{"mcpServers":{}}\n' > "$out"; printf '%s' "$out"; return 0
  fi
  if [ "$client" = codex ] && [ "$present" != 1 ]; then return 0; fi
  if sc_fleet_bounded "${SC_FLEET_BOUND:-2}" /dev/null \
       fleet mcp-config --client "$client" --servers "$servers" --out "$out" && [ -s "$out" ]; then
    printf '%s' "$out"; return 0
  fi
  if [ "$client" = claude ]; then printf '{"mcpServers":{}}\n' > "$out"; printf '%s' "$out"; fi
  return 0
}

run_claude() {   # sees c_account c_model c_effort c_mcp_file mode claude_bin
  case "$c_account" in
    personal) export CLAUDE_CONFIG_DIR="${CLAUDE_PERSONAL_CONFIG_DIR:-$HOME/.claude-personal}" ;;
    extended) unset CLAUDE_CONFIG_DIR ;;
  esac
  # --mcp-config takes a list, so it is last; the prompt comes on stdin.
  CLAUDE_ARCHIVE_SKIP=1 "$claude_bin" -p --model "$c_model" ${c_effort:+--effort "$c_effort"} \
    --permission-mode "$mode" --permission-prompts none --strict-mcp-config --mcp-config "$c_mcp_file"
}

# The effort goes through --effort, the flag `codex exec --help` lists for it in
# codex-cli 0.180.0 (2026-12-28; -c is listed there as deprecated). No routed
# effort means no flag: the router names none for a model that lists none.
run_codex() {   # sees c_model c_effort sandbox role c_overrides codex_bin
  if [ "$role" = implement ]; then
    "$codex_bin" exec ${c_overrides[@]+"${c_overrides[@]}"} --model "$c_model" ${c_effort:+--effort "$c_effort"} --sandbox "$sandbox" --approve-for-me -
  else
    "$codex_bin" exec ${c_overrides[@]+"${c_overrides[@]}"} --model "$c_model" ${c_effort:+--effort "$c_effort"} --sandbox "$sandbox" --skip-git-repo-check -
  fi
}

run_agy() {   # sees c_account c_model c_effort mode limit_s; the profile's home is agy-profile's business
  jq -Rsc '{event:"user",message:{content:.}}' | \
    "$agy_profile_bin" run "$c_account" -- --input-format=stream-json --output-format=stream-json --print= \
      --print-timeout="${limit_s}s" --sandbox --mode="$mode" --model="$c_model" ${c_effort:+--effort="$c_effort"}
}

record_run() {   # record_run <tool> <account> <model> <effort> <servers> <seconds> <exit status>
  sc_fleet_bounded 5 /dev/null fleet run record --role "$role" --tool "$1" --account "$2" \
    --model "$3" --effort "$4" --servers "$5" --duration "$6" --exit "$7" || true
}

if [ "$routed" -eq 1 ] && [ "$provider" != fm ]; then
  claude_bin=""; codex_bin="$(provider_bin codex)"; agy_profile_bin="$(provider_bin agy-profile)"
  want=""; [ "$provider" = auto ] || want="$provider"
  route_args=(route --role "$role" --delegated --repo "$PWD" --task-file "$task_file")
  [ -n "$want" ] && route_args+=(--prefer-tool "$want")
  # The review rule refuses the implementer's vendor, which only the caller knows.
  [ -n "$implementer_family" ] && route_args+=(--implementer-family "$implementer_family")
  rc=0; sc_fleet_json "$work/answer" "${route_args[@]}" || rc=$?
  if [ "$rc" -eq 3 ]; then
    printf 'agent-arm: the router holds every login for this work: %s; choose another arm\n' \
      "$(jq -r '.reason // "no reason given"' "$work/answer" 2>/dev/null)" >&2
    exit 4
  fi
  cands=()
  if [ "$rc" -eq 0 ]; then
    # A named tool keeps to its own candidates. fm is never routed to: its
    # subcommands are not roles.
    while IFS= read -r line; do cands+=("$line"); done < <(jq -r --arg want "$want" '
      ([.] + (.fallbacks // []))
      | map(select(type == "object" and (.tool // "") != "" and .tool != "fm"
                   and ($want == "" or .tool == $want)))
      | .[]
      | [.tool, (.account // ""), (.model // ""), (.effort // ""),
         (if (.mcp | type) == "array" then "1" else "0" end),
         (if (.mcp | type) == "array" then (.mcp | map(tostring) | join(",")) else "" end),
         ((.family // "") | tostring | gsub("[^A-Za-z0-9._-]"; ""))]
      | join("|")' "$work/answer" 2>/dev/null)
    if [ "${#cands[@]}" -eq 0 ]; then
      if [ "$provider" = auto ]; then
        printf 'agent-arm: the router named no tool this arm can run; choose another arm\n' >&2
      else
        jq -r --arg want "$provider" '.skipped[]? | select(.tool == $want) | "agent-arm: \(.tool) \(.account): \(.why)"' \
          "$work/answer" >&2 2>/dev/null || true
        # Not "no allowance": the answer also leaves a tool out when its models
        # score too low for the role or its reading is old (2026-12-28: codex got
        # trivial and nothing else, on one login).
        printf 'agent-arm: the router offers nothing on %s for this work (allowance, reading age or model score; see fleet quota show); choose another arm\n' "$provider" >&2
      fi
      exit 4
    fi
  else
    printf 'agent-arm: fleet gave no usable answer; running as before\n' >&2
  fi

  if [ "${#cands[@]}" -gt 0 ]; then
    # The prompt: the role's fixed preamble, then the task.
    preamble="$ARM_LIB/fleet-role-prompts/$role.md"
    {
      if [ -r "$preamble" ]; then cat "$preamble"; printf '\n'; fi
      cat "$task_file"
    } > "$work/prompt"
    limit_s="$(time_limit "$role")"

    # Servers the task asked for that an unattended run cannot use (a sign-in
    # nobody is here to complete): one line, so a missing tool is not a mystery.
    withheld_line="$(jq -r '(.withheld // []) | map(select(type == "object") | "\(.server // "?") (\(.reason // "no reason"))")
      | join("; ") | gsub("[\n\r]"; " ")' "$work/answer" 2>/dev/null)" || withheld_line=""
    [ -z "$withheld_line" ] || printf 'agent-arm: MCP servers withheld from this unattended run: %s\n' "$withheld_line" >&2

    attempts=0; failed=" "; last_rc=0; ci=0
    while [ "$ci" -lt "${#cands[@]}" ] && [ "$attempts" -lt 2 ]; do
      IFS='|' read -r c_tool c_account c_model c_effort c_mcp_present c_mcp c_family <<EOF_CAND
${cands[$ci]}
EOF_CAND
      ci=$((ci + 1))
      case "$failed" in *" $c_tool/$c_account "*) continue ;; esac
      posture "$c_tool" || continue
      c_overrides=()
      case "$c_tool" in
        claude)
          available claude || { printf 'agent-arm: claude is not on PATH; trying the next candidate\n' >&2; continue; }
          [ -n "$c_model" ] || c_model="$(tier claude "$role")"
          [ -n "$c_effort" ] || c_effort="$(tier_effort claude "$role")"
          c_mcp_file="$(mcp_file_for claude "$c_mcp" "$c_mcp_present")"
          [ -n "$claude_bin" ] || claude_bin="$(claude_exec)"
          runner=run_claude ;;
        codex)
          available codex || { printf 'agent-arm: codex is not on PATH; trying the next candidate\n' >&2; continue; }
          [ -n "$c_model" ] || c_model="$(tier codex "$role")"
          codex_file="$(mcp_file_for codex "$c_mcp" "$c_mcp_present")"
          if [ -n "$codex_file" ]; then
            # One -c override per entry. An entry may already carry its own -c.
            if [ "$(head -c1 "$codex_file")" = "[" ]; then
              while IFS= read -r ov; do c_overrides+=(-c "$ov"); done < <(jq -r '.[] | tostring' "$codex_file" 2>/dev/null)
            else
              while IFS= read -r ov; do
                ov="${ov#-c }"
                if [ -n "$ov" ]; then c_overrides+=(-c "$ov"); fi
              done < "$codex_file"
            fi
          fi
          runner=run_codex ;;
        agy)
          # Only for a named account, and only after the profile checks out;
          # anything else is a refusal and the next candidate is used.
          if [ -z "$c_account" ]; then
            printf 'agent-arm: the router named no agy account; trying the next candidate\n' >&2; continue
          fi
          # 60 s, the collector's bound. It was 20 s, below the 30 s that
          # agy-profile itself allows `agy models` inside one check, so the arm
          # gave up on a check still within its own bounds. Under heavy load a
          # check was measured at 71 s (2026-12-27): that is a timeout, said as
          # one, and agy is still not started without an answer.
          check_rc=0
          if available agy-profile; then
            sc_fleet_bounded "${AGENT_ARM_CHECK_LIMIT:-60}" /dev/null "$agy_profile_bin" check "$c_account" || check_rc=$?
          else
            check_rc=1
          fi
          if [ "$check_rc" -eq 124 ]; then
            printf 'agent-arm: agy-profile check for account %s did not answer in time (timed out, not a refusal); trying the next candidate\n' "$c_account" >&2
            continue
          fi
          if [ "$check_rc" -ne 0 ]; then
            printf 'agent-arm: agy account %s did not pass agy-profile check; trying the next candidate\n' "$c_account" >&2
            continue
          fi
          [ -n "$c_model" ] || c_model="$(tier agy "$role")"
          [ -n "$c_effort" ] || c_effort="$(tier_effort agy "$role")"
          runner=run_agy ;;
        *) continue ;;
      esac
      [ -n "$c_model" ] || { printf 'agent-arm: no %s model for %s; trying the next candidate\n' "$c_tool" "$role" >&2; continue; }

      attempts=$((attempts + 1))
      printf 'agent-arm: provider=%s model=%s role=%s account=%s task=%s\n' "$c_tool" "$c_model" "$role" "${c_account:-none}" "$label" >&2
      out="$work/out.$attempts"; err="$work/err.$attempts"
      started="$(date +%s)"
      prev_rc="$last_rc"; last_rc=0; bounded "$limit_s" "$out" "$err" "$runner" || last_rc=$?
      # agy-profile's own 75 with its line: the sign-in probe never answered and
      # agy was not started, so this is a skipped candidate, not an attempt or a
      # run. A 75 without the line is agy's, and a run that happened is never
      # repeated.
      if [ "$c_tool" = agy ] && [ "$last_rc" -eq 75 ] && grep -q '^agy-profile: run .*: sign-in probe timed out' "$err"; then
        printf 'agent-arm: the sign-in probe for account %s timed out; trying the next candidate\n' "$c_account" >&2
        attempts=$((attempts - 1)); last_rc="$prev_rc"
        continue
      fi
      record_run "$c_tool" "${c_account:-none}" "$c_model" "${c_effort:-none}" "$c_mcp" "$(( $(date +%s) - started ))" "$last_rc"
      if [ "$last_rc" -eq 124 ]; then
        printf 'agent-arm: %s stopped at the %ss limit for %s\n' "$c_tool" "$limit_s" "$role" >&2
      fi
      # grep reads the files itself: `cat | grep -q` under pipefail is 141 when
      # grep matches early and cat still has output to write, and a limit error
      # ahead of a long answer was missed (measured with 3 MB of output).
      if [ "$last_rc" -ne 0 ] && [ "$last_rc" -ne 124 ] && grep -qiE "$LIMIT_RE" "$out" "$err" 2>/dev/null; then
        # Against the model's own share when the router named one: a delegate
        # that ran into the top model's weekly share leaves the login's other
        # models usable, where a note on the whole login marks it out.
        sc_fleet_bounded 5 /dev/null fleet quota note-limit --tool "$c_tool" --account "${c_account:-default}" \
          ${c_family:+--family "$c_family"} || true
        failed="$failed$c_tool/$c_account "
        if [ "$attempts" -lt 2 ] && [ "$ci" -lt "${#cands[@]}" ]; then
          printf 'agent-arm: %s hit a limit; trying the next candidate once\n' "$c_tool" >&2
          continue
        fi
      fi
      cat "$out"; cat "$err" >&2
      exit "$last_rc"
    done
    if [ "$attempts" -eq 0 ]; then
      printf 'agent-arm: no candidate passed its checks; choose another arm\n' >&2
      exit 4
    fi
    # Every candidate tried hit a limit: the last attempt's output and status.
    cat "$work/out.$attempts"; cat "$work/err.$attempts" >&2
    exit "$last_rc"
  fi
fi

# ── Today's run: fleet absent, or it answered nothing usable ────────────────
if [ "$provider" = auto ]; then
  # `auto` that nobody routed is the claude arm of the same role.
  provider=claude
  bin="$(provider_bin claude)"
  if ! available claude; then
    printf 'agent-arm: provider=claude unavailable (%s is not on PATH); choose another listed arm\n' "$bin" >&2
    exit 4
  fi
  printf 'agent-arm: fleet is not answering; auto runs the claude arm\n' >&2
fi

# agy never runs "as before". A bare `agy` is agy on the real home, the primary
# account, which is never used automatically:
# the one safe way to start it is the routed branch above, which names an
# automatic account and runs it through `agy-profile run` after `agy-profile
# check`. With no such answer (fleet paused, slow, missing, or an answer that
# named no usable agy account) the arm is unavailable, like a tool with no model.
if [ "$provider" = agy ]; then
  printf 'agent-arm: provider=agy needs a routed answer that names an automatic account passing agy-profile check, and fleet gave none (paused, slow, missing or no usable answer); agy is never started on the real home by hand, so choose another listed arm\n' >&2
  exit 4
fi

if [ "$provider" != fm ]; then
  model="$(tier "$provider" "$role")"
  effort="$(tier_effort "$provider" "$role")"
  # Codex's and agy's tiers are role selectors that `fleet rank` resolves from
  # the inventory (model-brain.json, 2026-11-30), so with no answer from fleet
  # and no pin there is no model. A tool is never started with an empty one:
  # that provider is unavailable on this host, which is exit 4.
  if [ -z "$model" ]; then
    printf 'agent-arm: provider=%s has no model for %s (fleet gave no answer and model-brain resolved none; run `fleet inventory collect`); choose another listed arm\n' \
      "$provider" "$role" >&2
    exit 4
  fi
fi
posture "$provider" || usage

printf 'agent-arm: provider=%s model=%s role=%s task=%s\n' "$provider" "$model" "$role" "$label" >&2

# The fallback is bounded like the routed run, and a Claude delegate gets no
# MCP server it was not given (2026-12-13, review). It used to exec `claude -p`
# with no time limit and with every default MCP server, for an unattended run
# the router was not there to scope: the role's limit was lost and so was the
# empty strict list the routed path passes. Codex's servers come from its own
# config, which a flag here cannot empty, so for Codex only the limit applies.
run_claude_fallback() {
  "$bin" -p --model "$model" ${effort:+--effort "$effort"} \
    --permission-mode "$mode" --permission-prompts none --strict-mcp-config --mcp-config "$work/mcp.empty"
}
run_codex_fallback() {
  if [ "$role" = implement ]; then
    "$bin" exec --model "$model" --sandbox "$sandbox" --approve-for-me -
  else
    "$bin" exec --model "$model" --sandbox "$sandbox" --skip-git-repo-check -
  fi
}
run_fallback_bounded() {   # run_fallback_bounded <function>
  if [ -z "$work" ]; then
    work="$(mktemp -d "${TMPDIR:-/tmp}/agent-arm.XXXXXX")"
    trap 'rm -rf "$work"' EXIT
  fi
  if [ -z "$task_file" ]; then task_file="$work/task"; cat > "$task_file"; fi
  cp "$task_file" "$work/prompt"
  printf '{"mcpServers":{}}\n' > "$work/mcp.empty"
  limit_s="$(time_limit "$role")"
  local rc=0
  bounded "$limit_s" "$work/out" "$work/err" "$1" || rc=$?
  if [ "$rc" -eq 124 ]; then
    printf 'agent-arm: %s stopped at the %ss limit for %s\n' "$provider" "$limit_s" "$role" >&2
  fi
  cat "$work/out"; cat "$work/err" >&2
  exit "$rc"
}
case "$provider" in
  claude) bin="$(claude_exec)"; run_fallback_bounded run_claude_fallback ;;
  codex) run_fallback_bounded run_codex_fallback ;;
  fm)
    if [ "$routed" -eq 1 ]; then
      started="$(date +%s)"; fm_rc=0
      "$bin" "$role" < "$task_file" || fm_rc=$?
      sc_fleet_bounded 5 /dev/null fleet run record --role trivial --tool fm --account none --model system \
        --effort none --servers "" --duration "$(( $(date +%s) - started ))" --exit "$fm_rc" || true
      exit "$fm_rc"
    fi
    exec "$bin" "$role"
    ;;
esac
