#!/usr/bin/env bash
# claude-delegation-guard, both halves, driven with stdin fixtures shaped like
# the payloads Claude Code 2.1.278 really emits -- every field here was
# captured from a real run on 2026-09-21 with an isolated `--settings` file
# whose PreToolUse and PostToolUse hooks dumped their stdin (the commands are
# in the PR). Nothing in this suite touches the real state directory, the real
# log or a real session: $SC_DELEGATION_DIR and $DELEGATE_LOG point into a
# mktemp world, and the only binaries called are jq, awk, wc and stat.
#
# What it pins, in the order the script does it:
#   the accountant   the row's three columns, the CONTENT never being one of
#                    them, an Agent row counting only its report, and a
#                    SUBAGENT's own call writing no row at all
#   the gate's gate  off with no teller, off on Sonnet, off for a subagent,
#                    on from $CLAUDE_SESSION_MODEL and on from the live model
#                    the status line records
#   the shapes       each refused one with exit 2 and its message, each
#                    allowed one with exit 0 and silence
#   the budget       under, over, and that Agent rows never count toward it
#   the status line  the `direct` field and the .model record, by running the
#                    real claude-statusline.sh against a payload
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/claude-delegation-guard.sh"
# Run from a tmux pane, the status line would ask that server for the pane's
# size and print its short form.
unset TMUX TMUX_PANE
SL="$W/scripts/claude-statusline.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in '$2')" ;; esac; }

# Every knob the guard reads is cleared first: this suite runs from inside a
# Claude session (and from claude-launch), which exports CLAUDE_SESSION_MODEL
# and may export DELEGATE_*/MODEL_BRAIN_* too. On 2026-10-07 a run with
# CLAUDE_SESSION_MODEL=claude-opus-5-5 inherited failed the two "no env var"
# cases below (131 pass / 2 fail); `env -u CLAUDE_SESSION_MODEL` gave 131/0.
unset CLAUDE_SESSION_MODEL CLAUDE_CONFIG_DIR DELEGATE_GUARD DELEGATE_READ_LINES \
  DELEGATE_FILE_BYTES DELEGATE_READ_MAX_BYTES DELEGATE_BUDGET_BYTES \
  DELEGATE_PRUNE_DAYS DELEGATE_MAX_CMD DELEGATE_MAX_SEGS \
  MODEL_BRAIN_CACHE_DIR MODEL_BRAIN_FILE
export SC_DELEGATION_DIR="$T/state" DELEGATE_LOG="$T/log"
# The flagship is pinned for the shape cases below; which model it is by
# default (the resolved brain in settings.json) is its own section.
export DELEGATE_FLAGSHIP=fable

# The fixture tree the gate resolves paths against, as a hook's `cwd`.
CWD="$T/work"; mkdir -p "$CWD/tree"
seq 1 1000 | sed 's/^/line /' > "$CWD/big.txt"          # 1000 lines, 8.9 KB
seq 1 20000 | sed 's/^/line /' > "$CWD/huge.txt"        # 209 KB, over 40 KB
printf 'one\ntwo\n' > "$CWD/small.txt"
printf 'needle\n' > "$CWD/tree/a.txt"

acct() { printf '%s' "$1" | bash "$S" --account; }
# gate <json> [env assignments...]: sets GATE_RC and GATE_ERR.
gate() {
  local body="$1"; shift
  printf '%s' "$body" | env "$@" bash "$S" --gate >"$T/out" 2>"$T/err"
  GATE_RC=$?
  GATE_ERR="$(cat "$T/err")"
  GATE_OUT="$(cat "$T/out")"
}
pre() {   # pre <tool> <tool_input json> [session]
  printf '{"session_id":"%s","cwd":"%s","permission_mode":"auto","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":%s}' \
    "${3:-sess}" "$CWD" "$1" "$2"
}
bashpre() { printf '{"session_id":"%s","cwd":"%s","tool_name":"Bash","tool_input":{"command":%s}}' \
  "${2:-sess}" "$CWD" "$(jq -Rn --arg c "$1" '$c')"; }

echo "================ the accountant writes three columns and no content ================"
# The Read response really is {type, file:{filePath, content, numLines, ...}}.
acct '{"session_id":"s1","hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/x"},"tool_response":{"type":"text","file":{"filePath":"/x","content":"SECRETCONTENT","numLines":1}}}'
row="$(tail -1 "$T/state/s1.tsv")"
is "the row has three tab-separated columns" "$(printf '%s' "$row" | awk -F'\t' '{print NF}')" "3"
is "the first column is an epoch"            "$(printf '%s' "$row" | awk -F'\t' '{print ($1 > 1600000000) ? "yes" : "no"}')" "yes"
is "the second column is the tool"           "$(printf '%s' "$row" | cut -f2)" "Read"
# Every string in the RESPONSE, and only there: "text" (4) + the filePath
# "/x" (2) + the content (13) = 19. The file_path in tool_input is the
# session's own argument and is not part of what came back.
is "the third column is the response's text bytes" "$(printf '%s' "$row" | cut -f3)" "19"
is "the content itself is NEVER stored"      "$(grep -c SECRETCONTENT "$T/state/s1.tsv")" "0"
is "the state directory is 0700"             "$(/usr/bin/stat -f %Sp "$T/state")" "drwx------"

echo
echo "================ an Agent row is its REPORT, not the delegated run ================"
acct '{"session_id":"s1","tool_name":"Agent","tool_response":{"status":"completed","agentId":"a7afcb8b94647cd4d","agentType":"Explore","prompt":"a long prompt that the session never sees again","content":[{"type":"text","text":"line 1000"}],"resolvedModel":"claude-sonnet-5","totalTokens":19944}}'
is "the Agent row counts .content alone" "$(tail -1 "$T/state/s1.tsv" | cut -f3)" "13"
# An ASYNC launch carries no report at all; what reaches the session is the
# launch metadata, so that is what is counted.
acct '{"session_id":"s1","tool_name":"Agent","tool_response":{"isAsync":true,"status":"async_launched","agentId":"abc"}}'
is "an async launch counts its metadata" "$(tail -1 "$T/state/s1.tsv" | cut -f3)" "17"

echo
echo "================ a SUBAGENT's own tool call is not the session's ================"
# Measured 2026-09-21: a subagent's Read fires the same hooks with the SAME
# session_id, and `agent_id` is the only thing that tells them apart.
before="$(wc -l < "$T/state/s1.tsv" | tr -d ' ')"
acct '{"session_id":"s1","agent_id":"a7afcb8b94647cd4d","agent_type":"Explore","tool_name":"Read","tool_response":{"file":{"content":"0123456789012345678901234567890123456789"}}}'
is "no row is written for it" "$(wc -l < "$T/state/s1.tsv" | tr -d ' ')" "$before"

echo
echo "================ direct bytes exclude the Agent rows ================"
# 19 (Read) + 13 (Agent report) + 17 (async Agent) written above.
is "the sum is the non-Agent rows only" "$(bash "$S" --direct-bytes s1)" "19"

echo
echo "================ the gate is OFF unless the session is the flagship ================"
gate "$(pre Read '{"file_path":"big.txt"}')" DELEGATE_READ_LINES=400
is "no teller at all: exit 0"      "$GATE_RC" "0"
is "and nothing on stderr"         "$GATE_ERR" ""
gate "$(pre Read '{"file_path":"big.txt"}')" CLAUDE_SESSION_MODEL=claude-sonnet-5
is "Sonnet: exit 0"                "$GATE_RC" "0"
gate "$(pre Read '{"file_path":"big.txt"}')" CLAUDE_SESSION_MODEL=claude-opus-5
is "Opus: exit 0"                  "$GATE_RC" "0"
gate "$(pre Read '{"file_path":"big.txt"}')" CLAUDE_SESSION_MODEL=fable DELEGATE_GUARD=off
is "DELEGATE_GUARD=off: exit 0"    "$GATE_RC" "0"
gate "$(pre Read '{"file_path":"big.txt"}')" CLAUDE_SESSION_MODEL='claude-fable-5-1[1m]'
is "the id the status line records reads as the flagship" "$GATE_RC" "2"

echo
echo "================ the flagship defaults to model-brain's resolved brain ================"
mkdir -p "$T/mb" "$T/cfg"
printf '{"result":{"brain":"claude-opus-5-5"}}\n' > "$T/mb/claude.json"
# settings.json after a `/model opus`: must NOT move the flagship.
printf '{"model":"opus"}\n' > "$T/cfg/settings.json"
g() { gate "$(pre Read '{"file_path":"big.txt"}')" DELEGATE_FLAGSHIP= CLAUDE_CONFIG_DIR="$T/cfg" "$@"; }
g MODEL_BRAIN_CACHE_DIR="$T/mb" CLAUDE_SESSION_MODEL='claude-opus-5-5[1m]'
is "the resolved brain is gated" "$GATE_RC" "2"
g MODEL_BRAIN_CACHE_DIR="$T/mb" CLAUDE_SESSION_MODEL=claude-opus-5
is "an older Opus is not the brain" "$GATE_RC" "0"
g MODEL_BRAIN_CACHE_DIR="$T/mb" CLAUDE_SESSION_MODEL=opus
is "a claude-task on -m opus is not gated, even after /model opus" "$GATE_RC" "0"
g MODEL_BRAIN_CACHE_DIR="$T/mb" CLAUDE_SESSION_MODEL=fable
is "Fable is not gated once it is not the brain" "$GATE_RC" "0"
printf '{"claude":{"brain":[{"model":"claude-fable-5-1"}]}}\n' > "$T/ranking.json"
g MODEL_BRAIN_CACHE_DIR="$T/nowhere" MODEL_BRAIN_FILE="$T/ranking.json" CLAUDE_SESSION_MODEL='claude-fable-5-1[1m]'
is "with no resolved answer the ranking's first candidate is the flagship" "$GATE_RC" "2"
# An unverified resolve (offline, signed out, a fresh Mac) keeps the FIRST ranked
# candidate, and that is a bare alias: `opus`. A substring match on it gated every
# `claude-task -m opus` delegate (CLAUDE_SESSION_MODEL=opus) and every status-line
# id with "opus" in it. A bare alias names a family, not the brain, so it gates
# nothing; the guard comes back when a probe confirms a full id.
printf '{"result":{"brain":"opus","verified":false}}\n' > "$T/mb/claude.json"
g MODEL_BRAIN_CACHE_DIR="$T/mb" CLAUDE_SESSION_MODEL=opus
is "an unverified brain that is a bare alias gates no delegate on -m opus" "$GATE_RC" "0"
g MODEL_BRAIN_CACHE_DIR="$T/mb" CLAUDE_SESSION_MODEL='claude-opus-5-5[1m]'
is "...and no full id either: there is no full-id flagship to compare it with" "$GATE_RC" "0"
printf 'claude-opus-5-5[1m]' > "$T/state/recorded.model"
gate "$(pre Read '{"file_path":"big.txt"}' recorded)" DELEGATE_FLAGSHIP= CLAUDE_CONFIG_DIR="$T/cfg" MODEL_BRAIN_CACHE_DIR="$T/mb"
is "...nor the status line's live id" "$GATE_RC" "0"
printf '{"claude":{"brain":[{"model":"opus"}]}}\n' > "$T/ranking.json"
g MODEL_BRAIN_CACHE_DIR="$T/nowhere" MODEL_BRAIN_FILE="$T/ranking.json" CLAUDE_SESSION_MODEL=opus
is "a bare alias from the ranking file gates nothing either" "$GATE_RC" "0"
g MODEL_BRAIN_CACHE_DIR="$T/nowhere" MODEL_BRAIN_FILE="$T/none.json" CLAUDE_SESSION_MODEL=fable
is "no answer anywhere: the literal default is not a full id, so nothing is gated" "$GATE_RC" "0"
printf '{"result":{"brain":"claude-opus-5-5"}}\n' > "$T/mb/claude.json"
g MODEL_BRAIN_CACHE_DIR="$T/mb" CLAUDE_SESSION_MODEL='claude-opus-5-5[1m]'
is "a verified full id gates the top model again" "$GATE_RC" "2"
printf 'claude-opus-5-5[1m]' > "$T/state/recorded.model"
gate "$(pre Read '{"file_path":"big.txt"}' recorded)" DELEGATE_FLAGSHIP= CLAUDE_CONFIG_DIR="$T/cfg" MODEL_BRAIN_CACHE_DIR="$T/mb"
is "...from the status line's live id alone, with no CLAUDE_SESSION_MODEL (a routed launch)" "$GATE_RC" "2"
rm -f "$T/state/recorded.model"

echo
echo "================ the live model recorded by the status line is the fallback ================"
mkdir -p "$T/state"
printf 'claude-fable-5-1[1m]' > "$T/state/recorded.model"
gate "$(pre Read '{"file_path":"big.txt"}' recorded)"
is "no env var, recorded model is the flagship: refused" "$GATE_RC" "2"
printf 'claude-sonnet-5' > "$T/state/recorded.model"
gate "$(pre Read '{"file_path":"big.txt"}' recorded)"
is "a recorded Sonnet is not refused"                    "$GATE_RC" "0"
printf 'claude-sonnet-5' > "$T/state/recorded.model"
gate "$(pre Read '{"file_path":"big.txt"}' recorded)" CLAUDE_SESSION_MODEL=fable
is "the explicit teller WINS over the recorded one"      "$GATE_RC" "2"

echo
echo "================ a delegate's own call is never gated ================"
body="$(printf '{"session_id":"sess","agent_id":"a1","agent_type":"Explore","cwd":"%s","tool_name":"Read","tool_input":{"file_path":"big.txt"}}' "$CWD")"
gate "$body" CLAUDE_SESSION_MODEL=fable
is "the subagent reads freely" "$GATE_RC" "0"

echo
echo "================ Read ================"
gate "$(pre Read '{"file_path":"big.txt"}')" CLAUDE_SESSION_MODEL=fable
is  "1000 lines, no limit: refused"        "$GATE_RC" "2"
has "the message names the delegate"       "$GATE_ERR" "delegate to an Explore or general-purpose subagent:"
has "the message names the file and count" "$GATE_ERR" "big.txt is 1000 lines (over 400)"
is  "nothing is printed on stdout"         "$GATE_OUT" ""
gate "$(pre Read '{"file_path":"big.txt","limit":200}')" CLAUDE_SESSION_MODEL=fable
is "the same file WITH a limit passes"     "$GATE_RC" "0"
gate "$(pre Read '{"file_path":"small.txt"}')" CLAUDE_SESSION_MODEL=fable
is "a short file passes"                   "$GATE_RC" "0"
gate "$(pre Read '{"file_path":"/nowhere/missing.txt"}')" CLAUDE_SESSION_MODEL=fable
is "a file that does not exist passes"     "$GATE_RC" "0"
gate "$(pre Read '{"file_path":"big.txt"}')" CLAUDE_SESSION_MODEL=fable DELEGATE_READ_LINES=2000
is "the threshold is a knob"               "$GATE_RC" "0"
cp "$CWD/big.txt" "$CWD/scan.pdf"
gate "$(pre Read '{"file_path":"scan.pdf"}')" CLAUDE_SESSION_MODEL=fable
is "a PDF is pages, not lines: passes"     "$GATE_RC" "0"

echo
echo "================ Grep ================"
gate "$(pre Grep '{"pattern":"needle","path":"tree","output_mode":"content"}')" CLAUDE_SESSION_MODEL=fable
is  "a whole-tree content grep: refused" "$GATE_RC" "2"
has "and it says what to add"            "$GATE_ERR" "head_limit"
gate "$(pre Grep '{"pattern":"needle","output_mode":"content"}')" CLAUDE_SESSION_MODEL=fable
is "no path means the cwd, still a tree" "$GATE_RC" "2"
gate "$(pre Grep '{"pattern":"needle","path":"tree","output_mode":"content","head_limit":20}')" CLAUDE_SESSION_MODEL=fable
is "with head_limit: passes"             "$GATE_RC" "0"
gate "$(pre Grep '{"pattern":"needle","path":"tree","output_mode":"files_with_matches"}')" CLAUDE_SESSION_MODEL=fable
is "files_with_matches: passes"          "$GATE_RC" "0"
gate "$(pre Grep '{"pattern":"needle","path":"big.txt","output_mode":"content"}')" CLAUDE_SESSION_MODEL=fable
is "content grep of ONE file: passes"    "$GATE_RC" "0"
gate "$(pre Glob '{"pattern":"**/*.txt"}')" CLAUDE_SESSION_MODEL=fable
is "Glob has no shape rule: passes"      "$GATE_RC" "0"

echo
echo "================ the heavy Bash shapes ================"
refused() { gate "$(bashpre "$1")" CLAUDE_SESSION_MODEL=fable
            if [ "$GATE_RC" = 2 ]; then ok "refused: $1"; else bad "NOT refused (rc=$GATE_RC): $1"; fi; }
allowed() { gate "$(bashpre "$1")" CLAUDE_SESSION_MODEL=fable
            if [ "$GATE_RC" = 0 ] && [ -z "$GATE_ERR" ]; then ok "allowed: $1"
            else bad "NOT allowed (rc=$GATE_RC, err='$GATE_ERR'): $1"; fi; }
refused 'find . -name "*.sh"'
refused 'git log --oneline'
refused 'git diff'
refused 'git diff HEAD~3'
refused 'cat huge.txt'
refused "sed -n '1,900p' huge.txt"
refused 'head -n 900 huge.txt'
refused 'jq . huge.txt'
allowed 'find . -maxdepth 2 -name x'
allowed 'find . -name x | head -5'
allowed 'find . -name "*.orig" -delete'
allowed 'git log -n 20'
allowed 'git log -20'
allowed 'git log --max-count=5'
allowed 'git diff --stat'
allowed 'git diff -- tree'
allowed 'git diff > /dev/null'
allowed 'cat small.txt'
allowed 'cat big.txt'
allowed 'cat huge.txt | head -40'
allowed 'cat huge.txt > /dev/null'
allowed "sed -n '1,140p' huge.txt"
allowed 'head -n 20 huge.txt'
allowed 'head huge.txt'
allowed 'jq empty huge.txt'
allowed 'wc -l huge.txt'
allowed 'echo hi'
allowed 'git status --short'
allowed 'nix flake check'
# A heredoc WRITES the file, it does not read it.
allowed "cat > huge.txt <<'EOF'"
# The threshold is a knob, and a bigger one lets the same read through.
gate "$(bashpre 'cat huge.txt')" CLAUDE_SESSION_MODEL=fable DELEGATE_FILE_BYTES=999999
is "DELEGATE_FILE_BYTES lifts the file rule" "$GATE_RC" "0"

echo
echo "================ the three bypasses the review measured ================"
# 1. A MULTI-LINE command was judged on its first line alone, because one
#    `read -r` takes one line. Both directions were wrong: the `| head`
#    exemption on line 2 made a bounded read look heavy, and a heavy segment
#    on line 2 was invisible. Every field is base64 now.
refused "$(printf 'cd %s\ncat huge.txt' "$CWD")"
refused "$(printf 'for f in *.txt; do\n  cat huge.txt\ndone')"
allowed "$(printf 'cat huge.txt |\n  head -50')"
allowed "$(printf 'cd %s\necho hi' "$CWD")"
# 2. /dev/null ANYWHERE disabled the whole Bash gate, so `2>/dev/null` -- the
#    idiom, and one a model can append to anything -- was a free pass.
refused 'cat huge.txt 2>/dev/null'
refused 'find / 2>/dev/null'
refused 'cat huge.txt 2>/dev/null | grep x'
allowed 'cat huge.txt >/dev/null'
allowed 'cat huge.txt > /dev/null'
allowed 'cat huge.txt &>/dev/null'
allowed 'cat huge.txt 1>/dev/null'
# 3. The git shapes keyed on $2, so `git -C <worktree> diff` -- what every
#    agent in this repo runs -- and `git --no-pager log` walked through.
refused 'git -C /tmp diff'
refused 'git --no-pager log'
refused 'git -c core.pager=cat log'
refused 'git --git-dir=/tmp/x.git log'
allowed 'git -C /tmp log -n 5'
allowed 'git -C /tmp diff --stat'
allowed 'git -C'
allowed 'git'

echo
echo "================ a Read is never a READ: size and stubs decide ================"
# PR #61 review: `wc -l` is unbounded work on the gate's clock (597 ms on a
# 538 MB file) and a dataless cloud stub blocks for ever when read at all.
gate "$(pre Read '{"file_path":"huge.txt"}')" CLAUDE_SESSION_MODEL=fable DELEGATE_READ_MAX_BYTES=1000
is  "a file past the size ceiling is refused on its SIZE" "$GATE_RC" "2"
has "and the message is in MB, not lines"                 "$GATE_ERR" "MB: read it with a limit"
gate "$(pre Read '{"file_path":"huge.txt"}')" CLAUDE_SESSION_MODEL=fable
is "under the ceiling it is the line count again"         "$GATE_RC" "2"
has "which says lines"                                    "$GATE_ERR" "lines (over 400)"

echo
echo "================ the parser is data-only, bounded, and says what it cannot see ================"
# Nothing in a command may ever RUN. The marker file is removed by every
# substitution below if the parser evaluates any of them.
: > "$CWD/MARKER"
while IFS= read -r c; do
  [ -n "$c" ] && gate "$(bashpre "$c")" CLAUDE_SESSION_MODEL=fable
done <<'EVIL'
cat $(rm -f MARKER) huge.txt
cat `rm -f MARKER` huge.txt
eval "rm -f MARKER"
cat <(rm -f MARKER)
git diff -- "$(rm -f MARKER)"
find . -name '*' -exec rm -f MARKER \;
EVIL
is "no substitution in a command is ever evaluated" "$([ -e "$CWD/MARKER" ] && echo yes || echo no)" "yes"

# A count too long to be a shell integer: taken as big, and WITHOUT arithmetic
# -- bash printed "value too great for base" to stderr and ALLOWED the call
# before this guard (measured 2026-09-21).
gate "$(bashpre 'head -n 99999999999999999999 huge.txt')" CLAUDE_SESSION_MODEL=fable
is "a 20-digit head count is refused"        "$GATE_RC" "2"
is "and stderr carries exactly the one line" "$(printf '%s\n' "$GATE_ERR" | wc -l | tr -d ' ')" "1"
gate "$(bashpre "sed -n '1,99999999999999999999p' huge.txt")" CLAUDE_SESSION_MODEL=fable
is "a 20-digit sed range is refused too"     "$GATE_RC" "2"
is "and stderr carries exactly the one line" "$(printf '%s\n' "$GATE_ERR" | wc -l | tr -d ' ')" "1"

# The two ceilings. Past either the gate does not analyse -- the same
# fail-open every unrecognised shape gets -- and it has to be FAST: before
# them, 2000 pipe stages cost 4.5 s and 5000 assignment prefixes 1.0 s.
now_ms() { python3 -c 'import time;print(int(time.time()*1000))'; }
long="$(python3 -c 'print("cat huge.txt | " * 2000 + "wc -l")')"
start=$(now_ms); gate "$(bashpre "$long")" CLAUDE_SESSION_MODEL=fable
elapsed=$(( $(now_ms) - start ))
is "a 2000-stage pipeline is not analysed" "$GATE_RC" "0"
if [ "$elapsed" -lt 1000 ]; then ok "and it costs under a second (${elapsed}ms)"
else bad "a 2000-stage pipeline took ${elapsed}ms"; fi
wide="$(python3 -c 'print("a=1 " * 5000 + "cat huge.txt")')"
start=$(now_ms); gate "$(bashpre "$wide")" CLAUDE_SESSION_MODEL=fable
elapsed=$(( $(now_ms) - start ))
is "a 20 KB command is not analysed" "$GATE_RC" "0"
if [ "$elapsed" -lt 1000 ]; then ok "and it costs under a second (${elapsed}ms)"
else bad "a 20 KB command took ${elapsed}ms"; fi

echo
echo "================ the false negatives, pinned as behaviour ================"
# The parser splits on separators without parsing quoting and never expands a
# glob (`set -f`), the same honest limit claude-sudo-session accepts in the
# other direction. Each of these is a heavy read the gate lets through; the
# cost is a call that should have been delegated, never a wrong refusal.
mkdir -p "$CWD/dir with spaces"; cp "$CWD/huge.txt" "$CWD/dir with spaces/big file.txt"
not_seen() { gate "$(bashpre "$1")" CLAUDE_SESSION_MODEL=fable
             if [ "$GATE_RC" = 0 ]; then ok "not seen (accepted): $1"
             else bad "unexpectedly refused: $1"; fi; }
not_seen 'cat "dir with spaces/big file.txt"'
not_seen 'cat *.txt'
not_seen 'cat huge.txt #| head'

echo
echo "================ the refusal is logged, and the log line is a message ================"
# The first binary proof of this hook logged "<path> refused Read: ..." --
# lib/log.sh's log() takes the MESSAGE alone and writes to $LOG itself, so
# passing it the path put the path in every line (2026-09-21).
is "every refusal above is on one line each" \
  "$(grep -c 'refused ' "$T/log")" "$(grep -c '' "$T/log")"
if grep -q 'refused Read: big.txt is 1000 lines' "$T/log"; then
  ok "the log names the tool and the reason"
else bad "the log does not carry the Read refusal"; fi
if grep -q "$T/log" "$T/log"; then bad "the log line carries its own path"
else ok "and not its own path"; fi

echo
echo "================ the budget ================"
# PR #61 review, finding 1: the budget REFUSED every call past it, which in a
# real session (585 KB of accounted output, reached at tool call 11 to 99 of
# the four largest transcripts on this Mac) meant no commit, no test, no
# switch, mid-task, with no way out named. It refuses nothing on its own now:
# a light call always passes, and a refusal the shape rules make anyway
# carries the budget and the two ways to turn the gate off.
sess=budgeted
printf '1789914727\tRead\t3000000\n' > "$T/state/$sess.tsv"
for light in 'echo hi' 'git status --short' 'git commit -m wip' 'nix-switch --no-update'; do
  gate "$(bashpre "$light" "$sess")" CLAUDE_SESSION_MODEL=fable
  is "past the budget, a light Bash still runs: $light" "$GATE_RC" "0"
done
gate "$(pre Glob '{"pattern":"*"}' "$sess")" CLAUDE_SESSION_MODEL=fable
is "past the budget, a bare Glob still runs"           "$GATE_RC" "0"
gate "$(pre Read '{"file_path":"big.txt","limit":5}' "$sess")" CLAUDE_SESSION_MODEL=fable
is "past the budget, a Read WITH a limit still runs"   "$GATE_RC" "0"
gate "$(pre Read '{"file_path":"big.txt"}' "$sess")" CLAUDE_SESSION_MODEL=fable
is  "past the budget, a heavy shape is still refused"  "$GATE_RC" "2"
has "and the refusal carries the budget"               "$GATE_ERR" "2.8 MB of direct tool output"
has "and names the way out"                            "$GATE_ERR" "DELEGATE_GUARD=off"
gate "$(pre Read '{"file_path":"big.txt"}')" CLAUDE_SESSION_MODEL=fable
case "$GATE_ERR" in *"direct tool output"*) bad "a session under budget is told about it" ;;
                    *) ok "a session under the budget hears nothing about it" ;; esac
# The note is bytes when the number is small: "$((n / 1024)) KB" printed
# "0 KB passed", which reads as nonsense (PR #61 review).
printf '1789914727\tRead\t900\n' > "$T/state/$sess.tsv"
gate "$(pre Read '{"file_path":"big.txt"}' "$sess")" CLAUDE_SESSION_MODEL=fable DELEGATE_BUDGET_BYTES=100
has "a small budget is reported in bytes, never 0 KB" "$GATE_ERR" "900 bytes of direct tool output (budget 100 bytes)"
printf '1789914727\tAgent\t9000000\n' > "$T/state/$sess.tsv"
gate "$(pre Read '{"file_path":"big.txt"}' "$sess")" CLAUDE_SESSION_MODEL=fable
case "$GATE_ERR" in *"direct tool output"*) bad "delegated bytes count toward the budget" ;;
                    *) ok "nine megabytes of DELEGATED report is not the budget's business" ;; esac

echo
echo "================ the status line shows it, and records the live model ================"
sess=statusline
printf '1789914727\tRead\t184320\n1789914728\tAgent\t900000\n' > "$T/state/$sess.tsv"
payload=$(printf '{"session_id":"%s","model":{"id":"claude-fable-5-1[1m]","display_name":"Fable 5.1"},"workspace":{"current_dir":"%s"},"effort":{"level":"xhigh"},"context_window":{"used_percentage":42,"context_window_size":1000000}}' "$sess" "$CWD")
out=$(printf '%s' "$payload" | bash "$SL" | sed $'s/\033\\[[0-9;]*m//g')
has "the direct field is drawn"          "$out" "direct 180K"
# The status line repeats the guard's awk line rather than forking it, so the
# two definitions of "direct" must agree -- asserted here rather than assumed.
has "and it agrees with --direct-bytes"  "$out" "direct $(( $(bash "$S" --direct-bytes "$sess") / 1024 ))K"
has "it sits right after the context bar" "$out" "of 1000k | direct 180K"
is  "the live model was recorded"        "$(cat "$T/state/$sess.model")" "claude-fable-5-1[1m]"
# The gate can now read it without any environment at all -- the whole point
# of the record, since `model` is unset in settings.json on this fleet.
gate "$(pre Read '{"file_path":"big.txt"}' "$sess")"
is "and the gate uses it"                "$GATE_RC" "2"
# No tsv at all: no field. The DIRECTORY is made, at 0700 -- PR #61 review,
# finding 5: the .model teller lives in it, and leaving it to the accountant
# meant a session's first tool call, before any PostToolUse had run, had no
# teller and went ungated.
rm -rf "$T/state"
out=$(printf '%s' "$payload" | bash "$SL" | sed $'s/\033\\[[0-9;]*m//g')
case "$out" in *direct*) bad "a session with no accounting still shows a direct field" ;;
               *) ok "no accounting, no field" ;; esac
is "the status line creates the state directory" "$([ -d "$T/state" ] && echo yes || echo no)" "yes"
is "at 0700"                                     "$(/usr/bin/stat -f %Sp "$T/state")" "drwx------"
is "and the model teller is there for the first tool call" \
   "$(cat "$T/state/$sess.model" 2>/dev/null)" "claude-fable-5-1[1m]"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
