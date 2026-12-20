#!/usr/bin/env bash
# Route small, single-shot, low-context jobs to Apple's on-device Foundation
# Models CLI (`fm`, /usr/bin/fm on macOS 27.2+) instead of an Anthropic model
# -- see claude-rules/model-routing.md, "on-device model" paragraph, and the
# measurements this was built from: ~/.cache/system-config/fm/
# research-2026-09-20.md. Deployed as ~/.local/bin/fm-task
# (hosts/common/home/scripts.nix).
#
# Measured 2026-09-20: 0.6-10 s per call on the on-device ("system") model,
# no network, no quota; the model's context is ~8,100 tokens (fails past
# 8,205 counted); it is reliable at classification, short titling and
# commit-message rewriting, and UNRELIABLE at obeying a strict output format
# or at structured extraction -- which is why every subcommand here
# post-processes the reply and REFUSES (exit 6) rather than passing through
# something that only looks right.
#
# USAGE
#   fm-task classify <label> [<label>...] [<file>]   # or: ... < file
#   fm-task title [<file>]
#   fm-task summarise [<sentences>] [<file>]          # default 3 sentences
#   fm-task commit-msg [<file>]
#   fm-task tokens [<file>]
#
# Input is read from <file> when the subcommand's last argument names an
# existing regular file, otherwise from stdin.
#
# EXIT CODES
#   0  ok, the answer is on stdout
#   1  usage error
#   3  the input (instructions + prompt) exceeds the ~7,000-token budget
#   4  `fm` is missing, or `fm models` does not report `system` available
#   5  the Foundation Models licence is not agreed on this Mac
#   6  the model's output failed its post-processing check
#
# NEVER LOGS THE INPUT, and never puts it on argv either: `fm respond` and
# `fm count-tokens` both read the prompt from stdin (verified against the
# real `fm` help and behaviour), so the excerpt/diff/commit text goes to
# them over stdin through a private 0600 temp file cleaned up on exit --
# never as a command-line argument, which `ps` shows to every local
# process for the life of the call. Only the repo-authored instructions
# and, for `classify`, the caller's own label list stay on argv. The
# one-log-per-script convention (CLAUDE.md) does not apply here on
# purpose -- there is nothing about a call this script may write to disk
# that outlives it.

set -uo pipefail

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
unset _LIBDIR

FM_BIN="${FM_TASK_BIN:-fm}"
RESPOND_BOUND="${FM_TASK_TIMEOUT:-60}"
CHECK_BOUND=15
MAX_TOKENS=7000

die() { printf 'fm-task: %s\n' "$1" >&2; exit "$2"; }

usage() {
  cat >&2 <<'EOF'
usage: fm-task classify <label>... [file]
       fm-task title [file]
       fm-task summarise [sentences] [file]
       fm-task commit-msg [file]
       fm-task tokens [file]
(input is read from <file>, or stdin when no file is given)
EOF
  exit 1
}

# read_input <file-or-empty>: the whole input, stdin when <file> is empty.
read_input() {
  if [ -n "$1" ]; then cat -- "$1"; else cat; fi
}

# collapse_ws: squeeze runs of whitespace, trim the ends -- used by every
# post-processor so an answer padded with stray spaces still compares clean.
collapse_ws() { tr -s '[:space:]' ' ' | sed -E 's/^ +//; s/ +$//'; }

# strip_wrap: drop one layer of surrounding quotes/backticks/markdown
# emphasis and a trailing full stop. `fm respond` reliably answers the
# QUESTION but unreliably obeys "no punctuation, no quotes" -- see the
# research report's instruction-following measurements.
strip_wrap() {
  local s="$1"
  s="${s#\"}"; s="${s%\"}"
  s="${s#\'}"; s="${s%\'}"
  s="${s#\`}"; s="${s%\`}"
  s="${s#\*\*}"; s="${s%\*\*}"
  s="${s#\*}"; s="${s%\*}"
  s="${s%.}"
  printf '%s' "$s"
}

# ── guards ───────────────────────────────────────────────────────────────

# check_fm_present: exit 4 unless `fm` exists AND `fm models` reports the
# on-device `system` model available. Bounded: a wedged framework daemon
# must not hang whatever called fm-task.
check_fm_present() {
  command -v "$FM_BIN" >/dev/null 2>&1 \
    || die "on-device model unavailable: '$FM_BIN' not found on PATH" 4
  local out; out="$(mktemp)"
  # `fm models` itself exits non-zero whenever `pcc` is unavailable (this
  # Mac, always -- research report section 4), so the exit status says
  # nothing about `system`; only the printed line does.
  bounded_capture "$CHECK_BOUND" 1 "$out" "$FM_BIN" models
  local ok=1
  grep -Eq '✓[[:space:]]*system' "$out" 2>/dev/null && ok=0
  rm -f "$out"
  [ "$ok" -eq 0 ] || die "on-device model unavailable: 'fm models' does not report system available" 4
}

# check_license: exit 5 unless the licence is agreed on this Mac. No flag
# agrees it non-interactively (research report, section 2) -- a human runs
# `fm license` once; see scripts/pending-setup.sh for the reminder.
check_license() {
  local out; out="$(mktemp)"
  bounded_capture "$CHECK_BOUND" 1 "$out" "$FM_BIN" license --status
  local rc=$?
  local ok=1
  if [ "$rc" -eq 0 ] && grep -Eiq 'agreed to license' "$out" 2>/dev/null; then ok=0; fi
  rm -f "$out"
  [ "$ok" -eq 0 ] || die "Foundation Models licence not agreed on this Mac -- run 'sudo fm license' (fm: the agreement applies to every user, so it needs a privileged user)" 5
}

# check_budget <instructions> <promptfile>: exit 3 when their combined token
# count (as `fm` itself counts it) is over MAX_TOKENS. Measured context
# ceiling is ~8,100 tokens; 7,000 leaves headroom for the model's own reply.
# The prompt is fed from <promptfile> over stdin, never as an argument.
check_budget() {
  local instructions="$1" promptfile="$2"
  local out; out="$(mktemp)"
  bounded_capture_in "$RESPOND_BOUND" 1 "$promptfile" "$out" "$FM_BIN" count-tokens -q -i "$instructions"
  local rc=$?
  local n; n="$(tr -d '[:space:]' < "$out" 2>/dev/null)"
  rm -f "$out"
  if [ "$rc" -ne 0 ] || ! [[ "$n" =~ ^[0-9]+$ ]]; then
    die "could not count tokens for the input ('fm count-tokens' failed)" 3
  fi
  if [ "$n" -gt "$MAX_TOKENS" ]; then
    die "input is $n tokens, over the $MAX_TOKENS-token budget for the on-device model" 3
  fi
}

# fm_respond <instructions> <promptfile>: the bounded call, raw reply on
# stdout. The prompt is fed from <promptfile> over stdin, never as an
# argument. Returns non-zero on a timeout or a non-zero fm exit -- it does
# NOT call die itself: every caller runs it inside `reply="$(fm_respond
# ...)"`, a command substitution, and `exit` inside that only ends the
# SUBSHELL, not the script (PR #59 review: a timeout printed two error
# lines, one from an exit that never actually left the script and one from
# the caller's own "empty reply" check that ran anyway). Each caller checks
# the return status and dies exactly once, in the parent shell.
fm_respond() {
  local instructions="$1" promptfile="$2"
  local out; out="$(mktemp)"
  bounded_capture_in "$RESPOND_BOUND" 1 "$promptfile" "$out" \
    "$FM_BIN" respond --no-stream -g -i "$instructions"
  local rc=$?
  if [ "$rc" -ne 0 ]; then rm -f "$out"; return 6; fi
  cat "$out"; rm -f "$out"
}

# ── subcommands ──────────────────────────────────────────────────────────

do_classify() {
  local -a labels=("$@")
  local instructions reply line cmp lc
  local joined; joined="$(printf '%s, ' "${labels[@]}")"; joined="${joined%, }"
  instructions="You are a strict text classifier. Reply with ONLY one word: exactly one of these labels ($joined), copied exactly as given, or the single word unknown if none of them fit. No punctuation, no quotes, no explanation, no extra words."
  # Licence first: without it `fm models` prints the licence banner instead
  # of the model list, and the presence check misread that as "unavailable"
  # (exit 4 instead of 5; measured 2026-09-27 after the agreement was reset).
  check_license; check_fm_present; check_budget "$instructions" "$INPUT_FILE"
  reply="$(fm_respond "$instructions" "$INPUT_FILE")" || die "'fm respond' failed or timed out" 6
  line="$(printf '%s\n' "$reply" | grep -v '^[[:space:]]*$' | head -1 | collapse_ws)"
  line="$(strip_wrap "$line")"
  [ -n "$line" ] || die "empty reply from the on-device model" 6
  lc="$(printf '%s' "$line" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  if [ "$lc" = "unknown" ]; then printf 'unknown\n'; return 0; fi
  for cmp in "${labels[@]}"; do
    if [ "$(printf '%s' "$cmp" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$lc" ]; then
      printf '%s\n' "$cmp"; return 0
    fi
  done
  die "on-device reply '$line' is not one of the given labels" 6
}

do_title() {
  local instructions reply line nwords
  instructions="You are a filename titler. Reply with ONLY a concise session title of at most six words, in Title Case. No quotes, no punctuation, no trailing period, no preamble, no explanation, no markdown."
  check_fm_present; check_license; check_budget "$instructions" "$INPUT_FILE"
  reply="$(fm_respond "$instructions" "$INPUT_FILE")" || die "'fm respond' failed or timed out" 6
  line="$(printf '%s\n' "$reply" | grep -v '^[[:space:]]*$' | head -1 | collapse_ws)"
  line="$(strip_wrap "$line")"
  # A stray leading label ("Session title:", "Title:") or a bare markdown
  # heading marker ("# Foo", with no label at all) are both recurring
  # failures the research report measured -- strip either.
  line="$(printf '%s' "$line" | sed -E 's/^[[:space:]]*([#>*-]+[[:space:]]+)?([Ss]ession )?[Tt]itle:[[:space:]]*//; s/^[[:space:]]*#+[[:space:]]*//')"
  line="$(strip_wrap "$line" | collapse_ws)"
  [ -n "$line" ] || die "empty reply from the on-device model" 6
  nwords="$(printf '%s' "$line" | wc -w | tr -d ' ')"
  [ "${nwords:-0}" -le 6 ] || die "on-device title '$line' is more than six words" 6
  printf '%s\n' "$line"
}

do_summarise() {
  local sentences="$1" instructions reply out
  instructions="Summarise the following text in exactly $sentences sentences of plain prose. No bullet points, no headings, no preamble, no markdown, no code fences."
  check_fm_present; check_license; check_budget "$instructions" "$INPUT_FILE"
  reply="$(fm_respond "$instructions" "$INPUT_FILE")" || die "'fm respond' failed or timed out" 6
  out="$(printf '%s' "$reply" | sed -E 's/^```[a-zA-Z]*$//; s/^```$//' | collapse_ws)"
  out="$(strip_wrap "$out")"
  [ -n "$out" ] || die "empty reply from the on-device model" 6
  printf '%s\n' "$out"
}

do_commit_msg() {
  local instructions reply out
  instructions="Rewrite the following as a git commit message in this repository's style: a subject line under 72 characters in the imperative mood with no trailing period, then a blank line, then a short body of one or more sentences explaining WHY the change was made. Plain text only -- no markdown, no code fences, no preamble, no quotes around the message."
  check_fm_present; check_license; check_budget "$instructions" "$INPUT_FILE"
  reply="$(fm_respond "$instructions" "$INPUT_FILE")" || die "'fm respond' failed or timed out" 6
  # Strip a wrapping code fence if the model added one anyway, and any
  # leading/trailing blank lines, but keep an INTERNAL blank line -- the
  # subject/body separator the format needs, which collapse_ws would flatten.
  out="$(printf '%s\n' "$reply" | sed -E '/^```[a-zA-Z]*$/d' | awk '
    { lines[NR] = $0 }
    END {
      first = 1; last = NR
      while (first <= last && lines[first] == "") first++
      while (last >= first && lines[last] == "") last--
      for (i = first; i <= last; i++) print lines[i]
    }')"
  [ -n "${out//[[:space:]]/}" ] || die "empty reply from the on-device model" 6
  # A subject line with no body is a recurring failure the research report
  # measured (the model answers the question but drops the "explain why"
  # half of the instructions) -- reject it like any other post-processing
  # failure so the caller falls back to Haiku instead of committing a bare
  # subject.
  local body_lines; body_lines="$(printf '%s\n' "$out" | grep -c '[^[:space:]]')"
  [ "${body_lines:-0}" -ge 2 ] || die "on-device reply has no body after the subject line" 6
  printf '%s\n' "$out"
}

do_tokens() {
  check_fm_present; check_license
  local out; out="$(mktemp)"
  bounded_capture_in "$RESPOND_BOUND" 1 "$INPUT_FILE" "$out" "$FM_BIN" count-tokens -q
  local rc=$?
  local n; n="$(tr -d '[:space:]' < "$out" 2>/dev/null)"
  rm -f "$out"
  [ "$rc" -eq 0 ] && [[ "$n" =~ ^[0-9]+$ ]] || die "'fm count-tokens' failed" 6
  printf '%s\n' "$n"
}

# ── argument parsing ─────────────────────────────────────────────────────

SUB="${1:-}"; [ -n "$SUB" ] || usage
shift || true

FILE=""
case "$SUB" in
  classify)
    [ "$#" -ge 1 ] || usage
    LABELS=("$@")
    last_idx=$(( ${#LABELS[@]} - 1 ))
    if [ "${#LABELS[@]}" -ge 2 ] && [ -f "${LABELS[$last_idx]}" ]; then
      FILE="${LABELS[$last_idx]}"
      unset "LABELS[$last_idx]"
    fi
    [ "${#LABELS[@]}" -ge 1 ] || usage
    ;;
  summarise)
    SENTENCES=3
    if [ "$#" -ge 1 ] && [[ "${1:-}" =~ ^[0-9]+$ ]]; then SENTENCES="$1"; shift; fi
    [ "$#" -ge 1 ] && FILE="$1"
    ;;
  title|commit-msg|tokens)
    [ "$#" -ge 1 ] && FILE="$1"
    ;;
  -h|--help|help) usage ;;
  *) usage ;;
esac

INPUT="$(read_input "$FILE")"
# A glob test, not ${INPUT//[[:space:]]/}: that expansion is quadratic in bash
# (190 s on 0.64 MB, measured 2026-12-02 in archive-conversation), and this
# line runs before the budget check that refuses a large input.
case "$INPUT" in *[![:space:]]*) ;; *) die "empty input" 1 ;; esac

# The prompt lives here, never on argv (see the header): a private temp
# file, 0600 (mktemp's own default), removed on every exit path.
INPUT_FILE="$(mktemp)"
trap 'rm -f "$INPUT_FILE"' EXIT
printf '%s' "$INPUT" > "$INPUT_FILE"

case "$SUB" in
  classify)   do_classify "${LABELS[@]}" ;;
  title)      do_title ;;
  summarise)  do_summarise "$SENTENCES" ;;
  commit-msg) do_commit_msg ;;
  tokens)     do_tokens ;;
esac
