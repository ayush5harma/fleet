#!/usr/bin/env bash
# Claude Code status line — wired by claude-settings.base.json (`statusLine`),
# deployed to ~/.local/bin/claude-statusline by hosts/common/home/scripts.nix.
#
# Claude Code pipes one JSON document on stdin (docs: code.claude.com/docs/en/
# statusline) at most every 300 ms and shows whatever this prints. Two rows:
#   identity | model effort | ~/dir on branch* (worktree, PR)
#   context bar NN% of 1000k | 5h NN%(reset) 7d NN%(reset) | $cost  m:ss  +a/-d
# plus a red "hive offline" when this host's Drive hive — where every memory
# dir points — is not mounted, since that is otherwise invisible until a
# "Recalled 0 memories". In a small tmux pane all of it is one row instead:
# see the end of the file.
#
# The session's name is NOT here (2026-09-16). From 2026-09-09 the first row
# opened with it as a badge, bold black on the session's /color hue lightened
# toward white; Claude Code now draws that same name and colour as a pill on
# the rule above the input box itself, so the status line's copy sat one row
# under an identical one. claude-launch still exports SC_SESSION_COLOR for
# anything else that wants the colour.
#
# The fleet state of the login in use (2026-11-30): `on-pace`, `hold`, `drain`
# and the hours to the weekly reset, when the fleet's cache/quota.json exists,
# plus the payload handed to `fleet quota ingest-statusline` in the background
# whenever the rate-limit numbers change. Both are written to cost the refresh
# nothing in the steady state: see the block after the rate-limit windows.
#
# Every field is optional per the docs (null early in a session; rate_limits
# only for Pro/Max after the first API response), so each read falls back to
# a placeholder rather than to an error line. Cost: ONE jq process reads every
# field (seventeen before, 2026-09-09: at up to three refreshes a second per
# pane, those processes were most of what the status line cost), then ONE git
# call answers the branch and the dirty flag together (three before,
# 2026-09-20); no network. A detached HEAD and a bare repository each pay a
# second call, on the paths where the first one cannot answer.
input=$(cat)
command -v jq >/dev/null 2>&1 || { echo "claude"; exit 0; }

# One jq call. The fields come back joined by the unit separator (code point
# 31), which `read` does not collapse the way it collapses runs of tabs or
# spaces, so an empty field keeps its position; a jq failure leaves every
# field empty.
US=$(printf '\037')
IFS="$US" read -r model fast effort dir wt pr pct size u5 r5 u7 r7 cost ms add del sid mid tp <<EOJ
$(printf '%s' "$input" | jq -r '
  def s: if . == null then "" else tostring end;
  [ .model.display_name, .fast_mode, .effort.level,
    .workspace.current_dir, .workspace.git_worktree, .pr.number,
    .context_window.used_percentage, .context_window.context_window_size,
    .rate_limits.five_hour.used_percentage, .rate_limits.five_hour.resets_at,
    .rate_limits.seven_day.used_percentage, .rate_limits.seven_day.resets_at,
    .cost.total_cost_usd, .cost.total_duration_ms,
    .cost.total_lines_added, .cost.total_lines_removed,
    .session_id, .model.id, .transcript_path ] | map(s) | join([31] | implode)' 2>/dev/null)
EOJ

DIM=$'\033[2m'; BOLD=$'\033[1m'; RST=$'\033[0m'
CYAN=$'\033[36m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'; MAG=$'\033[35m'

# Which of the two identities this session runs as — the alias pair in
# home/shell.nix decides CLAUDE_CONFIG_DIR, and the status line inherits it.
case "${CLAUDE_CONFIG_DIR:-}" in
  "")                who="work" ;;
  *claude-personal*) who="personal" ;;
  *)                 who="${CLAUDE_CONFIG_DIR##*/}" ;;
esac

[ -n "$model" ] || model="claude"
[ "$fast" = "true" ] && model="$model fast"
[ -n "$dir" ] || dir=$PWD
# ONE git call where there were three (2026-09-20). `status --porcelain=v2
# --branch` carries the branch name and the dirty flag in the answer the old
# code was already paying for, and it fails outside a work tree, so the
# `rev-parse --is-inside-work-tree` probe and the `branch --show-current` call
# are both redundant. `head -6` bounds the read: the header block is at most
# four lines, so one entry line after it is all "is anything modified" needs,
# and a repository with ten thousand changed files costs the same as a clean
# one. Only a detached HEAD still pays a second call, for the short object id
# (v2 gives the full oid, and `--short` abbreviates to the repository's own
# length, which nothing else here can reproduce).
branch=""; dirty=""; st=""
st=$(git -C "$dir" status --porcelain=v2 --branch --untracked-files=no 2>/dev/null | head -6)
if [ -n "$st" ]; then
  while IFS= read -r l; do
    case "$l" in
      "# branch.head "*) branch="${l#\# branch.head }" ;;
      "#"*)              ;;
      *)                 dirty="*" ;;
    esac
  done <<<"$st"
  [ "$branch" = "(detached)" ] && branch=$(git -C "$dir" rev-parse --short HEAD 2>/dev/null)
elif git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
  # A BARE repository, or a cwd inside .git/: `status` refuses both ("this
  # operation must be run in a work tree") while `branch --show-current`
  # answers. Restored 2026-09-20 by the PR #34 review -- the old code's
  # `rev-parse --is-inside-work-tree` printed `false` and EXITED 0, so the
  # branch still showed, and this fleet has one (~/Github/plans.git, the Plans
  # history). Nothing is dirty here by construction: there is no work tree.
  branch=$(git -C "$dir" branch --show-current 2>/dev/null)
  [ -n "$branch" ] || branch=$(git -C "$dir" rev-parse --short HEAD 2>/dev/null)
fi

line1="${BOLD}${who}${RST} ${DIM}|${RST} ${CYAN}${model}${RST}"
[ -n "$effort" ] && line1="$line1 ${DIM}${effort}${RST}"
line1="$line1 ${DIM}|${RST} ${dir/#"$HOME"/\~}"
[ -n "$branch" ] && line1="$line1 ${DIM}on${RST} ${MAG}${branch}${dirty}${RST}"
[ -n "$wt" ] && line1="$line1 ${DIM}(worktree ${wt})${RST}"
[ -n "$pr" ] && line1="$line1 ${DIM}PR #${pr}${RST}"

# Context: the docs' pre-computed percentage (input tokens only), as a 10-cell
# bar coloured at the thresholds where compaction starts to matter.
pct=${pct%%.*}; [ -n "$pct" ] || pct=0
sizek=""; [ -n "$size" ] && sizek="$((size / 1000))k"
if [ "$pct" -ge 85 ]; then c=$RED; elif [ "$pct" -ge 65 ]; then c=$YELLOW; else c=$GREEN; fi
filled=$((pct / 10)); [ "$filled" -gt 10 ] && filled=10
bar=""; i=0
while [ "$i" -lt 10 ]; do
  if [ "$i" -lt "$filled" ]; then bar="${bar}#"; else bar="${bar}."; fi
  i=$((i + 1))
done
line2="${c}${bar}${RST} ${pct}%"
[ -n "$sizek" ] && line2="$line2 ${DIM}of ${sizek}${RST}"

# ── direct bytes, and the live model the delegation gate is keyed on ────────
# claude-delegation-guard accounts every tool response this session took
# DIRECTLY (a subagent's reading is its own, and an Agent row is its report,
# both excluded from the sum). Showing it here is the whole feedback loop: the
# number the gate refuses on is the number on screen. One awk over a file with
# one short line per tool call, and only when that file exists. It is NOT
# free, and the measurement is the fork rather than the scan: 34 -> 39 ms for
# the whole script, the same 5 ms whether the session's file holds 100 rows or
# 2000 (2026-09-21, 10 runs each). The directory is never CREATED here -- the
# accountant owns it (0700) -- so a fleet without the hook shows nothing and
# pays one stat.
#
# The .model file is the other half, and it is what makes the gate work at
# all on this fleet: settings.json carries no `model` key, so claude-launch
# usually has nothing to export, while this script is handed `.model.id` on
# every refresh -- including after a /model change mid-session. Written only
# when it differs, so a steady session writes once.
direct_part=""; direct_warn=""; hive_part=""; fleet_part=""
DELEG_DIR="${SC_DELEGATION_DIR:-$HOME/.local/state/system-config/delegation}"
case "$sid" in ''|*[!A-Za-z0-9._-]*) sid="" ;; esac
# The directory is CREATED here as well as by the accountant (PR #61 review):
# the gate's fallback teller is the .model file below, and leaving the
# directory to the accountant meant a session's FIRST tool call -- before any
# PostToolUse had ever run -- had no teller at all and went ungated.
if [ -n "$sid" ] && [ ! -d "$DELEG_DIR" ]; then
  mkdir -p "$DELEG_DIR" 2>/dev/null && chmod 700 "$DELEG_DIR" 2>/dev/null
fi
if [ -n "$sid" ] && [ -d "$DELEG_DIR" ]; then
  if [ -n "$mid" ]; then
    prev=""; [ -r "$DELEG_DIR/$sid.model" ] && IFS= read -r prev < "$DELEG_DIR/$sid.model"
    [ "$prev" = "$mid" ] || printf '%s' "$mid" > "$DELEG_DIR/$sid.model" 2>/dev/null || true
  fi
  if [ -f "$DELEG_DIR/$sid.tsv" ]; then
    direct=$(/usr/bin/awk -F'\t' '$2 != "Agent" { n += $3 } END { printf "%d", n + 0 }' \
      "$DELEG_DIR/$sid.tsv" 2>/dev/null)
    case "$direct" in ''|*[!0-9]*) direct=0 ;; esac
    if [ "$direct" -gt 0 ]; then
      budget="${DELEGATE_BUDGET_BYTES:-400000}"
      dc=$GREEN
      [ "$direct" -ge $((budget * 6 / 10)) ] && dc=$YELLOW
      [ "$direct" -ge "$budget" ] && dc=$RED
      direct_part="${DIM}direct${RST} ${dc}$((direct / 1024))K${RST}"
      [ "$dc" = "$GREEN" ] || direct_warn=1
      line2="$line2 ${DIM}|${RST} $direct_part"
    fi
  fi
fi

# Rate-limit windows (Pro/Max): percentage used and time to reset.
# One clock read for the whole refresh: until_reset ran `date` once per window
# (two forks on a Max seat). bash 5 has EPOCHSECONDS, /bin/bash 3.2 does not,
# so the fork happens there and only when something below needs the time.
NOW="${EPOCHSECONDS:-}"
if [ -z "$NOW" ] && { [ -n "$u5$r5$u7$r7" ] || [ -f "${FLEET_CACHE_DIR:-$HOME/.cache/system-config/fleet}/quota.json" ]; }; then
  NOW=$(date +%s)
fi
until_reset() {
  local s=$(( $1 - NOW )); [ "$s" -lt 0 ] && s=0
  local h=$((s / 3600)) m=$(((s % 3600) / 60))
  if [ "$h" -ge 24 ]; then printf '%dd%dh' $((h / 24)) $((h % 24)); else printf '%dh%02dm' "$h" "$m"; fi
}
WARN_AT=60  # percent of a window: yellow from here, and never left out below
window() {  # $1 = label, $2 = used percentage, $3 = resets_at (epoch seconds)
  local u="${2%%.*}" col
  [ -n "$u" ] || return 0
  col=$GREEN; [ "$u" -ge "$WARN_AT" ] && col=$YELLOW; [ "$u" -ge 85 ] && col=$RED
  printf ' %s%s%s %s%s%%%s' "$DIM" "$1" "$RST" "$col" "$u" "$RST"
  [ -n "$3" ] && printf '%s(%s)%s' "$DIM" "$(until_reset "${3%%.*}")" "$RST"
}
lim5="$(window 5h "$u5" "$r5")"; lim7="$(window 7d "$u7" "$r7")"
lim="$lim5$lim7"
[ -n "$lim" ] && line2="$line2 ${DIM}|${RST}${lim}"

# ── the fleet's word for the login in use (2026-11-30) ───────────────────────
# cache/quota.json (written by `fleet quota collect` and by the ingest below)
# is {"accounts":[{tool, account, state, hours_left, windows, ...}]}, and the
# state in it is the quota package's own: this script computes no policy. A
# refresh must not pay a jq for it, so a background jq boils the login's row
# down to "state<TAB>weekly resets_at" in a one-line file, and a refresh only
# reads that file (builtins: one `-f`, one `-nt`, one `read`, no fork). The
# file is rebuilt only when quota.json is newer than it, and it is marked fresh
# BEFORE the rebuild is launched, so the three refreshes a second a pane makes
# do not each launch one; a failed rebuild leaves the old word until quota.json
# changes again. The reset comes from windows.week.resets_at, else from
# hours_left counted from now. A login is `extended` when CLAUDE_CONFIG_DIR is
# unset or ~/.claude (the work identity, which must never set it) and
# `personal` for ~/.claude-personal, the names in the fleet's accounts.json; any
# other directory gets neither the word nor the ingest.
#
# The payload also goes to `fleet quota ingest-statusline --account NAME`
# (about 40 ms of Python), detached and never waited on, when the 5h or 7d
# numbers changed or 20 s have passed since the last feed for this login. The
# command throttles itself too, but a Python start per refresh is what the
# gate here avoids; the 20 s is not a throttle only: a login in use whose
# numbers sit still would otherwise age its reading into `blind`. Fail open:
# no `fleet` on PATH, no quota.json, an unreadable cache -- the part is simply
# not there. Cost measured against the unchanged script
# (bash 5.3, same payload, 200 runs, 2026-11-30): 40.3 ms before, 35.4 ms after.
FLEET_CACHE="${FLEET_CACHE_DIR:-$HOME/.cache/system-config/fleet}"
FLEET_BIN="${FLEET_BIN:-fleet}"
case "${CLAUDE_CONFIG_DIR:-}" in
  ""|"$HOME/.claude"|"$HOME/.claude/") facct=extended ;;
  "$HOME/.claude-personal"|"$HOME/.claude-personal/") facct=personal ;;
  *) facct="" ;;
esac
if [ -n "$facct" ] && [ -f "$FLEET_CACHE/quota.json" ]; then
  fstate="$FLEET_CACHE/statusline-state.$facct"
  if [ "$FLEET_CACHE/quota.json" -nt "$fstate" ]; then
    : > "$fstate" 2>/dev/null
    { jq -r --arg a "$facct" --argjson now "${NOW:-0}" \
        '(.accounts // []) | map(select(.tool == "claude" and .account == $a)) | first // empty
         | [(.state // ""),
            ((.windows.week.resets_at // (if .hours_left != null then $now + (.hours_left * 3600 | floor) else null end)) // "" | tostring)]
         | join("\t")' "$FLEET_CACHE/quota.json" > "$fstate.$$" 2>/dev/null \
        && mv -f "$fstate.$$" "$fstate"; rm -f "$fstate.$$"; } >/dev/null 2>&1 &
  fi
  fword=""; freset=""
  [ -r "$fstate" ] && IFS=$'\t' read -r fword freset < "$fstate"
  if [ -n "$fword" ]; then
    case "$fword" in
      on-pace|catch-up) fc=$GREEN ;;
      drain)            fc=$MAG ;;
      hold|ahead)       fc=$YELLOW ;;
      out)              fc=$RED ;;
      *)                fc=$DIM ;;
    esac
    fleet_part="${DIM}fleet${RST} ${fc}${fword}${RST}"
    freset=${freset%%.*}
    case "$freset" in ''|*[!0-9]*) ;; *)
      fh=$(( (freset - NOW) / 3600 )); [ "$fh" -lt 0 ] && fh=0
      fleet_part="$fleet_part ${DIM}${fh}h${RST}" ;;
    esac
    line2="$line2 ${DIM}|${RST} $fleet_part"
  fi
fi
if [ -n "$facct" ] && [ -n "$u5$u7" ] && [ -d "$FLEET_CACHE" ] && command -v "$FLEET_BIN" >/dev/null 2>&1; then
  last="$FLEET_CACHE/statusline-last.$facct"; prev=""
  [ -r "$last" ] && IFS= read -r prev < "$last"
  cur="$u5|$r5|$u7|$r7"; prevat="${prev##*|}"
  case "$prevat" in ''|*[!0-9]*) prevat=0 ;; esac
  if [ "$cur" != "${prev%|*}" ] || [ $((NOW - prevat)) -ge 20 ]; then
    printf '%s|%s\n' "$cur" "$NOW" > "$last" 2>/dev/null
    { printf '%s' "$input" | "$FLEET_BIN" quota ingest-statusline --account "$facct" >/dev/null 2>&1; } >/dev/null 2>&1 &
  fi
fi

[ -n "$cost" ] && line2="$line2 ${DIM}|${RST} $(printf '$%.2f' "$cost" 2>/dev/null || printf '$%s' "$cost")"
[ -n "$ms" ] && line2="$line2 ${DIM}$((ms / 60000))m$(printf '%02d' $(((ms % 60000) / 1000)))s${RST}"
[ -n "$add$del" ] && line2="$line2 ${GREEN}+${add:-0}${RST}${DIM}/${RST}${RED}-${del:-0}${RST}"

# Memory lives in the Drive hive (claude-hive.sh); say so when it is gone.
paths_env="${SC_PATHS_ENV:-/etc/system-config/paths.env}"
if [ -r "$paths_env" ]; then
  # shellcheck disable=SC1090
  . "$paths_env"
  hive="${CLAUDE_HIVE_DIR:-${SC_HIVE_DIR:-}}"
  if [ -n "$hive" ] && [ ! -d "$hive" ]; then
    hive_part="${RED}hive offline${RST}"
    line2="$line2 $hive_part"
  fi
fi

# ── plan bar and running subagents (2026-09-27) ──────────────────────────────
# The owner asked to see how much of the task is done and which agents are
# working. Both come from the session transcript, reduced by
# scripts/lib/agent-progress.py (the same reader agy-statusline and
# agent-board use): a third row `▓▓▓▓░░ 4/6 <current step>` from the latest
# TodoWrite or TaskCreate/TaskUpdate state, and one `↳ <model> · <type>:
# <description>` row per running subagent. Rows only appear when there is
# something to show, so a session with no plan keeps its two rows. The
# reader is incremental (it caches the reduced state and the byte offset it
# covers, and a refresh reads only what was appended): 77 ms cold and 42 ms
# warm on a 10 MB transcript, most of the warm figure Python's own start
# (test/agent-progress/run-all.sh, 2026-09-27).
extra=""
if [ -n "$tp" ] && [ -f "$tp" ] && command -v python3 >/dev/null 2>&1; then
  AP="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")")/lib/agent-progress.py"
  [ -f "$AP" ] && extra=$(python3 "$AP" claude-lines --transcript "$tp" 2>/dev/null)
fi

# ── the bundle's name, re-asserted (2026-09-27) ──────────────────────────────
# For processes running from ANTHROPIC'S bundle (every launch unless
# per-version bundles are opted in, and any Claude Code puts there itself):
# ClaudeCode.app/Contents/MacOS/claude and versions/<x.y.z> are one inode, and
# a thread asking macOS for a process's executable path without having
# looked either name up itself is told the name of the MOST RECENT lookup by
# anyone -- which is what TCC names a prompt after. A `claude` run through
# the ~/.local/bin symlink, the updater or `claude-tcc status` leaves that at
# "2.1.283"; this lookup, one per refresh in every interactive session, puts
# it back within seconds. A builtin test, so no fork; the measurements and
# what it cannot cover are beside the same trap in scripts/claude-tcc.sh.
[ -e "${CLAUDE_TCC_ROOT:-$HOME/.local/share/claude}/ClaudeCode.app/Contents/MacOS/claude" ] || :

# ── one row in a small pane (2026-12-28) ─────────────────────────────────────
# Four sessions in a 313x73 window each spent three or four rows of about 35
# here. In a tmux pane that is short, only what differs from pane to pane stays:
# model and effort, context, the plan step, and a missing hive. A rate-limit
# window or the direct-bytes figure that has turned yellow or red is something
# the owner acts on, so it is shown whatever the width, ahead of the step
# (Claude Code cuts a long row at the right), and on a second row where the
# first has no room. The calm windows and the word of the fleet follow only
# where the pane is wide enough. Short is under 30 rows, or under 40 where the
# window is split, so a 34-row Terminal window with one pane keeps the full
# block; a zoomed pane counts as the only one. SC_STATUSLINE_FULL=1 keeps the
# full block at any size. One tmux query, killed after a second like the hook
# calls of tmux-pane-state, after everything above has run, so the accounting
# and the quota feed happen either way. Claude Code does not run the status
# line on a resize: a zoom shows the other form from its next refresh.
ph=""; pw=""; panes=""; zoomed=""; active=""
if [ "${SC_STATUSLINE_FULL:-}" != 1 ] && [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ]; then
  geometry=$(
    exec 2>/dev/null
    tmux display-message -p -t "$TMUX_PANE" '#{pane_height} #{pane_width} #{window_panes} #{window_zoomed_flag} #{pane_active}' &
    call=$!
    ( sleep 1; kill -9 "$call" ) >/dev/null &
    watch=$!
    wait "$call"
    kill "$watch"
  )
  read -r ph pw panes zoomed active <<EOT
$geometry
EOT
fi
small=""
case "$ph$pw$panes$zoomed$active" in
  ''|*[!0-9]*) ;;
  *)
    [ "$zoomed$active" != 11 ] || panes=1
    if [ "$ph" -lt 30 ] || { [ "$panes" -gt 1 ] && [ "$ph" -lt 40 ]; }; then small=1; fi ;;
esac

# plain <text>: it without the colour codes, in $PLAIN (no subshell).
plain() {
  PLAIN="$1"
  while [[ $PLAIN == *$'\033['*m* ]]; do PLAIN="${PLAIN%%$'\033['*}${PLAIN#*$'\033['*m}"; done
}
# fits <text>: in one row. Claude Code keeps four columns for itself.
fits() { plain "$1"; [ "${#PLAIN}" -le $((pw - 4)) ]; }

if [ -n "$small" ]; then
  one="${CYAN}${model}${RST}"
  [ -n "$effort" ] && one="$one ${DIM}${effort}${RST}"
  one="$one ${DIM}|${RST} ${c}${pct}%${RST}"
  [ -n "$hive_part" ] && one="$one ${DIM}|${RST} $hive_part"
  hot=""; calm=""; u=${u5%%.*}
  if [ "${u:-0}" -ge "$WARN_AT" ]; then hot="$lim5"; else calm="$lim5"; fi
  u=${u7%%.*}
  if [ "${u:-0}" -ge "$WARN_AT" ]; then hot="$hot$lim7"; else calm="$calm$lim7"; fi
  [ -z "$direct_warn" ] || hot="$hot $direct_part"
  hot=${hot# }; calm=${calm# }
  second=""
  if [ -n "$hot" ]; then
    if fits "$one | $hot"; then one="$one ${DIM}|${RST} $hot"; else second="$hot"; fi
  fi
  # The first row of the reader is the plan when there is one; the rest are
  # subagents.
  step="${extra%%$'\n'*}"
  plain "$step"
  case "$PLAIN" in "▓"*|"░"*) one="$one ${DIM}|${RST} $step" ;; esac
  for more in "$calm" "$fleet_part"; do
    [ -n "$more" ] || continue
    ! fits "$one | $more" || one="$one ${DIM}|${RST} $more"
  done
  printf '%s\n' "$one"
  [ -z "$second" ] || printf '%s\n' "$second"
  exit 0
fi

printf '%s\n%s\n' "$line1" "$line2"
[ -n "$extra" ] && printf '%s\n' "$extra"
exit 0
