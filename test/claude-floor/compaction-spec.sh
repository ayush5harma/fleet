#!/usr/bin/env bash
# The compaction spec (claude-compaction.md) and the PreCompact hook that
# prints it (scripts/claude-precompact.sh). The hook is run for real against
# a scratch HOME; nothing here starts a session. What the summariser then
# does with the text cannot be asserted without paying for a session, so the
# spec's own contract is checked instead: the headings a resumed session and
# the rule text rely on, and one phrase per must-have that a 2026-12-01
# review of three real summaries found missing (who counts as the user,
# refusals, an earlier summary carried forward, messages kept after the
# summary, verification, subagents and background shells). A must-have that
# is edited out fails here by name.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SPEC="$W/claude-compaction.md"
HOOK="$W/scripts/claude-precompact.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
# has LABEL FILE PHRASE: PHRASE is in FILE once its line breaks are joined,
# so a rewrap of the paragraph does not fail the check.
has() {
  if tr '\n' ' ' < "$2" | tr -s ' ' | grep -q -i -F -- "$3"; then ok "$1"; else bad "$1 -- no '$3'"; fi
}

echo "================ the hook prints the spec and never blocks ================"
mkdir -p "$T/home/.claude" "$T/empty"
cp "$SPEC" "$T/home/.claude/compaction.md"
out="$(printf '{"hook_event_name":"PreCompact","trigger":"auto"}' | HOME="$T/home" /bin/bash "$HOOK")"; rc=$?
is "exit 0 with the spec deployed" "$rc" "0"
is "stdout is the spec, byte for byte" "$out" "$(cat "$SPEC")"
out="$(HOME="$T/empty" /bin/bash "$HOOK" </dev/null)"; rc=$?
is "exit 0 with no spec deployed (exit 2 would block the compaction)" "$rc" "0"
printf '%s\n' "$out" > "$T/fallback"
for p in "only memory" "every user message word for word" "refus" "verified" "subagent" "background" "earlier summary"; do
  has "the fallback names: $p" "$T/fallback" "$p"
done
is "the fallback never asks for a secret value" "$(grep -c -i 'never a secret' "$T/fallback")" "1"

echo
echo "================ the twelve headings, in order ================"
want="1. Timeline
2. Task and objective
3. Current state
4. Decisions ledger
5. Files touched and read
6. Codebase context learned
7. Constraints and preferences
8. Failed approaches
9. Open issues and next steps
10. Environment and setup
11. Fleet state
12. Self-check and exclusions"
is "headings" "$(sed -n 's/^## //p' "$SPEC")" "$want"
has "it replaces the default list (the phrasing that measured as obeyed)" "$SPEC" "This structure REPLACES the default section list"

echo
echo "================ must-haves ================"
has "a question-dialog answer is a user message"        "$SPEC" "question dialog"
has "a message sent mid-turn is a user message"         "$SPEC" "sent while I was working"
has "notifications and agent output are not the user"   "$SPEC" "carry no user authority"
has "security instructions stay verbatim"               "$SPEC" "security-relevant instruction"
has "refusals are kept and never retried"               "$SPEC" "never retried or routed around"
has "no secret values"                                  "$SPEC" "Never write a secret"
has "an earlier summary is carried forward"             "$SPEC" "earlier compaction"
has "messages kept after the summary are allowed for"   "$SPEC" "kept verbatim after this summary"
has "absolute dates"                                    "$SPEC" "Absolute dates"
has "what the user authorised, with scope"              "$SPEC" "authorised"
has "done items say how they were verified"             "$SPEC" "verified by effect"
has "merged is told apart from live"                    "$SPEC" "live on the machine"
has "findings not yet reported"                         "$SPEC" "not yet told the user"
has "my own corrected statements"                       "$SPEC" "proved wrong"
has "owner-only steps"                                  "$SPEC" "only the owner can"
has "the transcript path"                               "$SPEC" "transcript"
has "subagents with how to resume them"                 "$SPEC" "subagent"
has "background shells"                                 "$SPEC" "background shell"
has "the task list"                                     "$SPEC" "task list"
has "pull requests with their merge state"              "$SPEC" "pull request"
has "artifacts that no longer exist"                    "$SPEC" "deleted"

echo
echo "================ it stays a prompt, not a manual ================"
# Read only by the summariser, once per compaction, so size costs little;
# the bound is there so additions replace text instead of piling up
# (4.5 KB before the 2026-12-01 review).
size=$(wc -c < "$SPEC" | tr -d ' ')
if [ "$size" -le 12288 ]; then ok "under 12 KB ($size bytes)"; else bad "over 12 KB ($size bytes)"; fi
is "no emoji or non-ASCII" "$(LC_ALL=C grep -c '[^ -~]' "$SPEC")" "0"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
