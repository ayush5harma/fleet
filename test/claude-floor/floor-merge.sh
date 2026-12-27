#!/usr/bin/env bash
# What ~/.claude/settings.json actually ENDS UP holding, by running the same
# jq expression hosts/common/home/claude.nix runs -- `. * $b[0] * $brain * {
# hooks: { SessionEnd: $sessionEnd } }` -- against a scratch target. The floor is only
# a floor if it survives that merge, and the merge has one shape that is easy
# to get wrong: its last term REPLACES hooks.SessionEnd outright, so a hook
# registered for that event in claude-settings.base.json is silently dropped.
# That is exactly what a second SessionEnd command (the session sudo grant's
# removal) would have hit, and it is why both commands are declared in
# claude.nix. Nothing here touches the real settings file.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE="$W/claude-settings.base.json"
NIX="$W/hosts/common/home/claude.nix"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { if [ "$(jq -r "$2" "$T/merged.json")" = "true" ]; then ok "$1"; else bad "$1"; fi; }

# The SessionEnd value claude.nix builds, with its two commands in order. Kept
# in step with the module by the assertion right below, not by hope.
sessionEnd='[{"matcher":"*","hooks":[
  {"type":"command","command":"/Users/x/.local/bin/claude-sudo-session --end","timeout":10},
  {"type":"command","command":"/Users/x/.local/bin/claude-session-title end","timeout":5},
  {"type":"command","command":"/Users/x/.local/bin/archive-conversation --artifacts-only","timeout":30},
  {"type":"command","command":"/Users/x/.local/bin/tmux-pane-state clear","timeout":3}]}]'

echo "================ the module still declares both commands ================"
for c in claude-sudo-session claude-session-title archive-conversation tmux-pane-state; do
  if grep -q "local/bin/$c" "$NIX"; then ok "claude.nix names $c in its SessionEnd value"
  else bad "claude.nix no longer names $c"; fi
done
if grep -q 'SessionEnd: \$sessionEnd' "$NIX"; then
  ok "the merge still forces SessionEnd from the module (so the base cannot add one)"
else bad "the merge no longer forces SessionEnd -- this suite's premise changed"; fi

echo
echo "================ the merge, run exactly as claude.nix runs it ================"
# A target carrying a user's own keys, a key the floor owns, and a SessionEnd
# of its own -- the three cases the merge has to get right.
cat > "$T/target.json" <<'JSON'
{ "model": "claude-opus-5",
  "editorMode": "vim",
  "spinnerTipsEnabled": true,
  "hooks": { "SessionEnd": [ { "matcher": "*", "hooks": [ { "type": "command", "command": "/stale/hook" } ] } ] } }
JSON
# $brain is what `model-brain claude-settings` prints (test/model-brain pins
# how it is chosen); here only its place in the merge is under test.
brain='{"model":"claude-opus-5-5","fallbackModel":["claude-fable-5-1","claude-opus-5"],"env":{"CLAUDE_CODE_SUBAGENT_MODEL":"sonnet"}}'
title_env="{}"
# The fleet feature's switch (sc.fleet.enable) is the jq argument `$fleet`; with
# it false `nofleet` takes the fleet-hook entries back out of the floor.
NOFLEET='def nofleet: if $fleet then . else .hooks |= with_entries(.value |= (map(.hooks |= map(select((.command // "") | contains("fleet-hook") | not))) | map(select((.hooks | length) > 0)))) end;'
TAIL='del(.env.CLAUDE_SESSION_TITLE_CLAUDE_BIN, .env.CLAUDE_SESSION_JIRA, .env.CLAUDE_SESSION_JIRA_PROJECTS, .env.CLAUDE_SESSION_JIRA_DEFAULT_PROJECT) | . * ($b[0] | nofleet) * $brain * $titleEnv * { hooks: { SessionEnd: $sessionEnd } }'
# The footer links are the host's (sc.claude.footerLinks), set last so they
# replace whatever the file held; $footer_links is what claude.nix passes.
FOOT='.footerLinksRegexes = $footerLinks'
footer_links='[]'
merge() { # merge <brain json> <out> [true|false]; $title_env is what claude.nix passes as sessionTitleEnv
  jq -S --argjson sessionEnd "$sessionEnd" --argjson brain "$1" --argjson titleEnv "$title_env" --argjson fleet "${3:-true}" \
     --argjson footerLinks "$footer_links" \
     --slurpfile b <(jq 'del(._comment)' "$BASE") \
     "$NOFLEET $TAIL | $FOOT" "$T/target.json" > "$2"
}
grep -qF "| $FOOT'" "$NIX" \
  && ok "claude.nix ends the merge by setting the host's footer links" \
  || bad "claude.nix's merge no longer ends with the footer links, as the one tested here does"
grep -qF -- '--argjson footerLinks ${lib.escapeShellArg (builtins.toJSON osConfig.sc.claude.footerLinks)}' "$NIX" \
  && ok "claude.nix passes sc.claude.footerLinks to the merge" \
  || bad "claude.nix does not pass sc.claude.footerLinks to the merge"
# claude.nix splices two optional filters into the floor's own term (the sudo
# hook taken out where sc.features.claudeSudoSession is off, defaultMode where
# claudeAutoApprove is off), so the expression is compared in the two pieces
# either side of that splice, not as one string: as one string this check had
# been failing on every tree since those toggles arrived (found 2026-12-12).
# The merge below is the expression with both features on, the shipped roles.
TAIL_HEAD="${TAIL%%) \* \$brain*}"
TAIL_REST="${TAIL#"$TAIL_HEAD"}"
[ -n "$TAIL_HEAD" ] && [ "$TAIL_HEAD$TAIL_REST" = "$TAIL" ] && [ "$TAIL_REST" != "$TAIL" ] \
  || bad "this suite could not split its own merge expression at the floor's term"
grep -qF "$NOFLEET" "$NIX" && grep -qF "$TAIL_HEAD" "$NIX" && grep -qF "$TAIL_REST" "$NIX" \
  && ok "claude.nix merges the resolved brain between the floor and SessionEnd" \
  || bad "claude.nix's merge expression no longer matches the one tested here"
grep -qF "$TAIL_HEAD"'${lib.optionalString (!sudoSessionOn) " | nosudo"}${lib.optionalString (!autoApproveOn) " | del(.permissions.defaultMode)"}'"$TAIL_REST" "$NIX" \
  && ok "and only the two feature filters sit between the two pieces" \
  || bad "something other than the two feature filters now sits inside the floor's term"
grep -qF -- '--argjson fleet ${lib.boolToString fleetOn}' "$NIX" \
  && ok "claude.nix passes the fleet switch to the merge" \
  || bad "claude.nix no longer passes sc.fleet.enable to the merge"
grep -qF 'lib.optional fleetOn' "$NIX" && grep -qF 'local/bin/fleet-session-end' "$NIX" \
  && ok "claude.nix adds the fleet SessionEnd export only while the feature is on" \
  || bad "claude.nix's fleet SessionEnd entry is missing or ungated"
merge "$brain" "$T/merged.json"
merge '{}' "$T/merged-nobrain.json"

is "the merged file is valid JSON" "$(jq -e . "$T/merged.json" >/dev/null 2>&1 && echo yes || echo no)" "yes"
is "a key only the user set survives"      "$(jq -r '.editorMode' "$T/merged.json")" "vim"
is "the resolved brain is the session default" "$(jq -r '.model' "$T/merged.json")" "claude-opus-5-5"
is "the next available candidates are fallbackModel" "$(jq -c '.fallbackModel' "$T/merged.json")" '["claude-fable-5-1","claude-opus-5"]'
is "the subagent default comes from the ranking" "$(jq -r '.env.CLAUDE_CODE_SUBAGENT_MODEL' "$T/merged.json")" "sonnet"
is "the floor's other env keys survive beside it" "$(jq -r '.env.BASH_MAX_TIMEOUT_MS' "$T/merged.json")" "1800000"
# The idle-spend settings of 2026-12-21 reach the merged file as Claude Code
# reads them: the two env values as plain-digit strings (since 2.1.339 a
# value such as "100k" is read as a number and "60s" is ignored), the
# suggestion switch as a boolean false, which a jq `//` default would lose.
is "idle compaction threshold reaches the merged env" "$(jq -r '.env.CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS | select(test("^[0-9]+$"))' "$T/merged.json")" "100000"
is "the subagent concurrency cap reaches the merged env" "$(jq -r '.env.CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS | select(test("^[0-9]+$"))' "$T/merged.json")" "10"
is "prompt suggestions are off as a boolean" "$(jq -c '.promptSuggestionEnabled' "$T/merged.json")" "false"
is "the floor itself declares no model (one declaration: model-brain.json)" \
   "$(jq -r '[has("model"), has("fallbackModel"), (.env | has("CLAUDE_CODE_SUBAGENT_MODEL"))] | any' "$BASE")" "false"
is "a failed resolve keeps the model already in the file" "$(jq -r '.model' "$T/merged-nobrain.json")" "claude-opus-5"
is "a managed key is reset by the floor"   "$(jq -r '.spinnerTipsEnabled' "$T/merged.json")" "false"
is "the floor's own documentation is stripped" "$(jq -r 'has("_comment")' "$T/merged.json")" "false"

echo
echo "================ SessionEnd: all commands, the stale one gone ================"
is "SessionEnd holds four commands" "$(jq -r '.hooks.SessionEnd[0].hooks | length' "$T/merged.json")" "4"
is "the sudo grant is removed first" \
   "$(jq -r '.hooks.SessionEnd[0].hooks[0].command' "$T/merged.json")" \
   "/Users/x/.local/bin/claude-sudo-session --end"
is "the session title worker is detached second" \
   "$(jq -r '.hooks.SessionEnd[0].hooks[1].command' "$T/merged.json")" \
   "/Users/x/.local/bin/claude-session-title end"
is "the archive runs third" \
   "$(jq -r '.hooks.SessionEnd[0].hooks[2].command' "$T/merged.json")" \
   "/Users/x/.local/bin/archive-conversation --artifacts-only"
is "the pane's state is cleared fourth" \
   "$(jq -r '.hooks.SessionEnd[0].hooks[3].command' "$T/merged.json")" \
   "/Users/x/.local/bin/tmux-pane-state clear"
is "the target's own SessionEnd hook is gone" \
   "$(jq -r '[.hooks.SessionEnd[].hooks[].command] | index("/stale/hook") // "none"' "$T/merged.json")" "none"

echo
echo "================ keys a deprecation note does not remove (2026-12-28) ================"
# 2.1.358 says subagentStatusLine is deprecated and still runs it, so taking it
# away would take the subagent rows away today.
# shellcheck disable=SC2088  # the settings file holds the literal tilde; Claude Code expands it
is "the floor still declares the subagent row command" "$(jq -r '.subagentStatusLine.command' "$BASE")" "~/.local/bin/agent-progress claude-subagent-rows"
is "...and alwaysThinkingEnabled" "$(jq -c '.alwaysThinkingEnabled' "$BASE")" "true"
is "the recap is the owner's to judge, so the floor does not set it" "$(jq -r 'has("awaySummaryEnabled")' "$BASE")" "false"

echo
echo "================ Stale Jira env of claude-session-title (option removed 2026-11-30) ================"
cat > "$T/target.json" <<'JSON'
{ "env": { "CLAUDE_SESSION_JIRA": "1", "CLAUDE_SESSION_JIRA_PROJECTS": "OLD", "CLAUDE_SESSION_JIRA_DEFAULT_PROJECT": "OLD", "CLAUDE_SESSION_TITLE_CLAUDE_BIN": "/stale/claude", "KEEP_ME": "yes" } }
JSON
title_env='{"env":{"CLAUDE_SESSION_TITLE_PLACEHOLDER_RE":"^x@y$"}}'   # what claude.nix passes now: the placeholder pattern only
merge '{}' "$T/merged-nojira.json"
is "a host has no CLAUDE_SESSION_JIRA, even from an earlier generation" \
   "$(jq -r '.env | has("CLAUDE_SESSION_JIRA")' "$T/merged-nojira.json")" "false"
is "nor the default project" \
   "$(jq -r '.env | has("CLAUDE_SESSION_JIRA_DEFAULT_PROJECT")' "$T/merged-nojira.json")" "false"
is "nor the project allowlist" \
   "$(jq -r '.env | has("CLAUDE_SESSION_JIRA_PROJECTS")' "$T/merged-nojira.json")" "false"
is "a binary an earlier generation set is removed: the title script resolves it itself" \
   "$(jq -r '.env | has("CLAUDE_SESSION_TITLE_CLAUDE_BIN")' "$T/merged-nojira.json")" "false"
is "and the placeholder pattern is set" \
   "$(jq -r '.env.CLAUDE_SESSION_TITLE_PLACEHOLDER_RE' "$T/merged-nojira.json")" "^x@y$"
is "other env keys the user set survive" "$(jq -r '.env.KEEP_ME' "$T/merged-nojira.json")" "yes"
is "the floor itself declares no Jira env" "$(jq -r '.env | has("CLAUDE_SESSION_JIRA")' "$BASE")" "false"
tilde='~'   # the floor spells its hook paths with a literal ~
has_hook() { jq -e --arg ev "$1" --arg c "$tilde/.local/bin/$2" '[.hooks[$ev][].hooks[].command] | any(. == $c)' "$BASE" >/dev/null 2>&1; }
if has_hook UserPromptSubmit 'claude-session-title prompt'; then ok "the floor declares the UserPromptSubmit title hook"; else bad "UserPromptSubmit title hook missing"; fi
if has_hook SessionStart 'claude-session-title start'; then ok "the floor declares the SessionStart title hook"; else bad "SessionStart title hook missing"; fi
cat > "$T/target.json" <<'JSON'
{ "model": "claude-opus-5",
  "editorMode": "vim",
  "spinnerTipsEnabled": true,
  "hooks": { "SessionEnd": [ { "matcher": "*", "hooks": [ { "type": "command", "command": "/stale/hook" } ] } ] } }
JSON
merge "$brain" "$T/merged.json"

echo
echo "================ the hooks the floor owns ================"
has "PermissionRequest -> claude-bypass-allow, matcher *" \
  '[.hooks.PermissionRequest[] | select(.matcher == "*") | .hooks[].command] | any(endswith("claude-bypass-allow"))'
has "PreToolUse on Write|Edit -> claude-guard" \
  '[.hooks.PreToolUse[] | select(.matcher == "Write|Edit") | .hooks[].command] | any(endswith("claude-guard"))'
has "PreToolUse on Bash -> claude-guard (the credential-store check; the Read deny rules bind the Read tool only)" \
  '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command] | any(endswith("claude-guard"))'
has "PreToolUse on Bash -> claude-sudo-session" \
  '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command] | any(endswith("claude-sudo-session"))'
# The dialog is bounded at 120 s inside the script, so the hook's own budget
# has to be larger or Claude Code kills it mid-dialog.
is "the Bash hook's timeout leaves room for the 120 s dialog bound" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].timeout] | max > 120' "$T/merged.json")" "true"
# The delegation guard, 2026-09-21. Its gate is a SECOND PreToolUse entry
# (Bash is matched by both, which the merge keeps as two entries) and its
# accountant is the floor's only PostToolUse hook.
has "PreToolUse on Read|Grep|Glob|Bash -> claude-delegation-guard --gate" \
  '[.hooks.PreToolUse[] | select(.matcher == "Read|Grep|Glob|Bash") | .hooks[].command] | any(endswith("claude-delegation-guard --gate"))'
has "PostToolUse on * -> claude-delegation-guard --account" \
  '[.hooks.PostToolUse[] | select(.matcher == "*") | .hooks[].command] | any(endswith("claude-delegation-guard --account"))'
is "the sudo hook and the gate are separate PreToolUse entries, both matching Bash (the fleet entry is counted below)" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.matcher | test("Bash")) | select(.hooks | all(.command | contains("fleet-hook") | not))] | length' "$T/merged.json")" "2"

echo
echo "================ the fleet hooks (sc.fleet.enable) ================"
async_of() { # async_of <event> <command suffix> -> true|false|absent
  jq -r --arg ev "$1" --arg c "$2" '[.hooks[$ev][].hooks[] | select(.command | endswith($c))] | if length == 0 then "absent" else (.[0].async // false | tostring) end' "$T/merged.json"
}
FH='FLEET_BIN=$HOME/.local/bin/fleet ~/.local/bin/fleet-hook'
cmds() { jq -r --arg ev "$1" '[.hooks[$ev][].hooks[].command] | join("|")' "$2"; }
merge "$brain" "$T/merged-off.json" false
is "on: PreToolUse on Bash runs fleet-hook pre-bash" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command] | any(. == "'"$FH"' pre-bash")' "$T/merged.json")" "true"
is "on: SessionStart runs fleet-hook session-start" \
  "$(jq -r '[.hooks.SessionStart[].hooks[].command] | any(. == "'"$FH"' session-start")' "$T/merged.json")" "true"
is "on: both carry a short timeout (5 s)" \
  "$(jq -r '[.hooks[][] | .hooks[] | select(.command | contains("fleet-hook")) | .timeout] | unique | tostring' "$T/merged.json")" "[5]"
is "on: pre-bash is synchronous, it can refuse" "$(async_of PreToolUse 'fleet-hook pre-bash')" "false"
is "on: session-start is synchronous, it prints context" "$(async_of SessionStart 'fleet-hook session-start')" "false"
is "on: the fleet hook is its own PreToolUse entry, so sudo, the gate and fleet all match Bash" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.matcher | test("Bash"))] | length' "$T/merged.json")" "3"
is "on: the existing PreToolUse entries keep their order, fleet last" \
  "$(jq -r '[.hooks.PreToolUse[].matcher] | join(",")' "$T/merged.json")" "Write|Edit,Bash,Read|Grep|Glob|Bash,Bash"
is "on: SessionStart keeps its three commands first, fleet after them" \
  "$(jq -r '[.hooks.SessionStart[].hooks[].command] | map(sub(".*/"; "")) | join("|")' "$T/merged.json")" \
  "claude-session-start|agent-worktree-lifecycle register|claude-session-title start|fleet-hook session-start|tmux-pane-state clear"
is "off: no fleet-hook anywhere in the merged file" \
  "$(jq -r '[.. | strings | select(contains("fleet-hook"))] | length' "$T/merged-off.json")" "0"
is "off: PreToolUse is what it was before the feature (no empty entry left)" \
  "$(jq -r '[.hooks.PreToolUse[].matcher] | join(",")' "$T/merged-off.json")" "Write|Edit,Bash,Read|Grep|Glob|Bash"
is "off: SessionStart is what it was before the feature" \
  "$(jq -r '[.hooks.SessionStart[].hooks[].command] | map(sub(".*/"; "")) | join("|")' "$T/merged-off.json")" \
  "claude-session-start|agent-worktree-lifecycle register|claude-session-title start|tmux-pane-state clear"
is "off: a stale fleet hook an earlier generation wrote is removed too" \
  "$(printf '%s' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"FLEET_BIN=x ~/.local/bin/fleet-hook pre-bash"}]}]}}' > "$T/target.json"; merge "$brain" "$T/merged-off2.json" false; jq -r '[.hooks.PreToolUse[].matcher] | join(",")' "$T/merged-off2.json")" "Write|Edit,Bash,Read|Grep|Glob|Bash"
is "off and on differ in nothing but the fleet hooks" \
  "$(diff <(jq -S 'del(.hooks.PreToolUse[-1], .hooks.SessionStart[0].hooks[-1])' "$T/merged.json") <(jq -S . "$T/merged-off.json") >/dev/null && echo same || echo differ)" "same"
# The command the hook runs must reach `fleet` with a PATH that has no
# ~/.local/bin: FLEET_BIN is why. A stub fleet records that it was called.
mkdir -p "$T/fh/.local/bin" "$T/fh/state"
cp "$W/scripts/fleet-hook.sh" "$T/fh/.local/bin/fleet-hook"
printf '#!/bin/sh\ncat >/dev/null\necho called "$@" >> "%s/calls"\nexit 2\n' "$T/fh" > "$T/fh/.local/bin/fleet"
chmod +x "$T/fh/.local/bin/fleet" "$T/fh/.local/bin/fleet-hook"
: > "$T/fh/state/ledger.db"
cmd="$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains("fleet-hook"))] | first' "$T/merged.json")"
printf '{"tool_input":{"command":"npm run dev"}}' | env -i HOME="$T/fh" PATH=/usr/bin:/bin FLEET_STATE_DIR="$T/fh/state" /bin/sh -c "$cmd" >/dev/null 2>&1
is "the hook command reaches fleet through FLEET_BIN with a bare PATH, and its refusal (exit 2) passes through" "$?" "2"
is "and fleet was called with the hook's event" "$(cat "$T/fh/calls" 2>/dev/null)" "called hook pre-bash"

echo
echo "================ async hooks (2026-11-30): only what neither gates nor answers ================"
# The hooks reference lists `async` as a command-hook field; an async hook's
# decision fields have no effect and only additionalContext and systemMessage
# are delivered. So the accountant (appends a row, prints nothing) is async,
# and everything that blocks, prints context or answers with another field is
# not.
is "the PostToolUse accountant is async"                  "$(async_of PostToolUse 'claude-delegation-guard --account')" "true"
is "the delegation gate stays synchronous (it can refuse)" "$(async_of PreToolUse 'claude-delegation-guard --gate')" "false"
is "claude-guard stays synchronous (it can refuse)"       "$(async_of PreToolUse claude-guard)" "false"
is "the sudo hook stays synchronous (it gates Bash)"      "$(async_of PreToolUse claude-sudo-session)" "false"
is "claude-session-start stays synchronous (prints context)" "$(async_of SessionStart claude-session-start)" "false"
is "claude-precompact stays synchronous (stdout is the compact instructions)" "$(async_of PreCompact claude-precompact)" "false"
is "claude-attention stays synchronous (returns the terminalSequence)" "$(async_of Notification claude-attention)" "false"
is "the permission hook stays synchronous (it decides)"   "$(async_of PermissionRequest claude-bypass-allow)" "false"
# The title hook answers with sessionTitle, which the hooks reference does not
# list among the fields an async hook delivers, so it must stay synchronous.
is "the prompt title hook stays synchronous (it answers with sessionTitle)" "$(async_of UserPromptSubmit 'claude-session-title prompt')" "false"
# The hold notice answers with a decision (block), and an async hook's
# decision fields do nothing, so it must stay synchronous or a held login is
# never stopped. It sits beside the title hook, which keeps its place first.
is "the hold notice stays synchronous (an async hook cannot block)" "$(async_of UserPromptSubmit claude-hold-notice)" "false"
is "UserPromptSubmit holds the title hook, the hold notice, then the pane state" \
   "$(jq -r '[.hooks.UserPromptSubmit[].hooks[].command] | map(sub(".*/"; "")) | join("|")' "$T/merged.json")" \
   "claude-session-title prompt|claude-hold-notice|tmux-pane-state working"
is "the hold notice carries a 5 s timeout" \
   "$(jq -r '[.hooks.UserPromptSubmit[].hooks[] | select(.command | endswith("claude-hold-notice")) | .timeout] | tostring' "$T/merged.json")" "[5]"
is "async is set on nothing else in the floor than the accountant" \
   "$(jq -r '[.hooks[][].hooks[] | select(.async == true) | .command | sub(".*/"; "")] | sort | join("|")' "$T/merged.json")" \
   "claude-delegation-guard --account"

echo
echo "================ the pane states (tmux-pane-state) ================"
# The word each event records, from the merged file. SessionStart leaves out
# `compact`, which fires in the middle of a turn that is still working.
state_of() { # state_of <event> -> the matcher and word of each tmux-pane-state hook
  jq -r --arg ev "$1" '[.hooks[$ev][] | (.matcher // "-") as $m | .hooks[] | select(.command | contains("tmux-pane-state")) | "\($m) \(.command | sub(".* "; ""))"] | join(";")' "$T/merged.json"
}
is "UserPromptSubmit -> working" "$(state_of UserPromptSubmit)" "- working"
# A question marks the pane; the idle notice a minute after a turn does not
# (it turned every finished pane amber, 2026-12-28) and has a verb of its own.
is "Notification -> needs-you for a prompt or a question, idle for the idle notice" "$(state_of Notification)" \
   "permission_prompt|elicitation_dialog|elicitation_url_dialog|agent_needs_input needs-you;idle_prompt idle"
is "... and every type that marks a pane also rings the bell" \
   "$(jq -r '(.hooks.Notification[0].matcher | split("|")) as $bell | [.hooks.Notification[1:][].matcher | split("|")[] | select(. as $t | $bell | index($t) | not)] | join(",")' "$T/merged.json")" ""
is "... the bell's group is first and holds only the bell" \
   "$(jq -r '[.hooks.Notification[0].hooks[].command | sub(".*/"; "")] | join("|")' "$T/merged.json")" "claude-attention"
is "Stop -> done" "$(state_of Stop)" "- done"
is "Interrupt (Esc, which fires no Stop) -> clear" "$(state_of Interrupt)" "- clear"
is "SessionStart -> clear, a compaction left out" "$(state_of SessionStart)" "startup|resume|clear|fork clear"
is "SessionEnd -> clear" "$(state_of SessionEnd)" "* clear"
is "PermissionRequest -> asking, in line" "$(state_of PermissionRequest):$(async_of PermissionRequest 'tmux-pane-state asking')" "* asking:false"
# In line too: a late one could forget the prompt the next call has opened.
is "PostToolBatch -> answered, in line" "$(state_of PostToolBatch):$(async_of PostToolBatch 'tmux-pane-state answered')" "- answered:false"
is "SubagentStop -> answered" "$(state_of SubagentStop)" "- answered"
is "StopFailure (a turn an API error ended) -> needs-you" "$(state_of StopFailure)" "- needs-you"
is "PostToolUse carries no pane state" "$(state_of PostToolUse)" ""
is "each carries a short timeout (3 s)" \
   "$(jq -r '[.hooks | to_entries[] | select(.key != "SessionEnd") | .value[].hooks[] | select(.command | contains("tmux-pane-state")) | .timeout] | unique | tostring' "$T/merged.json")" "[3]"

echo
echo "================ the deny floor, including the rm shapes ================"
for r in 'Bash(rm -rf /)' 'Bash(rm -fr /)' 'Bash(rm -rf ~)' 'Bash(rm -fr ~/)' \
         'Bash(rm -rf $HOME)' 'Bash(rm -fr $HOME/)' 'Bash(rm -rf /Users)' \
         'Bash(rm -rf /System)' 'Bash(rm -rf /nix)' 'Bash(rm -rf /Applications)' \
         'Read(**/age-key.txt)' 'Edit(**/age-key.txt)' 'Bash(git push --force*)' \
         'Read(~/.agy-profiles/*/.gemini/antigravity-cli/antigravity-oauth-token)' \
         'Edit(~/.agy-profiles/*/.gemini/antigravity-cli/antigravity-oauth-token)' \
         'Bash(*.mcp-auth*)' 'Bash(*antigravity-oauth-token*)' \
         'Read(~/.config/gh/**)' 'Edit(~/.config/gh/**)' \
         'Read(~/.codex/auth.json)' 'Edit(~/.codex/auth.json)' \
         'Read(~/.kube/config)' 'Edit(~/.kube/config)' \
         'Read(~/.claude/.credentials*)' 'Edit(~/.claude/.credentials*)' \
         'Read(~/.claude-personal/.credentials*)' 'Edit(~/.claude-personal/.credentials*)' \
         'Read(~/.local/state/system-config/claude-auth/**)' 'Edit(~/.local/state/system-config/claude-auth/**)' \
         'Bash(security *find-generic-password*)' 'Bash(/usr/bin/security *find-generic-password*)'; do
  if [ "$(jq -r --arg r "$r" '.permissions.deny | index($r) != null' "$T/merged.json")" = "true" ]; then
    ok "deny: $r"
  else bad "deny rule missing: $r"; fi
done
# PR #57 review, finding 5, and the reason this assertion is worth more than
# the list above: a `*` ANYWHERE in a Bash rule is a wildcard, so an rm rule
# carrying one is a PREFIX that also denies every deeper path -- measured on
# the real binary, `Bash(rm -rf /*)` denied `rm -rf /tmp/zzz-nonexistent`,
# and sessions here clean ~/.cache and their own worktrees by absolute path.
# Every rm rule must be EXACT. (A `$` in a prefix rule, measured the same day,
# makes it match nothing at all -- the other half of the same trap.)
starred=$(jq -r '[.permissions.deny[] | select(startswith("Bash(rm ")) | select(contains("*"))] | join(" ")' "$T/merged.json")
is "no rm deny rule carries a wildcard (each is exact)" "$starred" ""
# Both flag spellings, for every path: a rule matches the command TEXT, so
# `-fr` is a different string from `-rf` and needs its own rule.
n_rf=$(jq -r '[.permissions.deny[] | select(startswith("Bash(rm -rf "))] | length' "$T/merged.json")
n_fr=$(jq -r '[.permissions.deny[] | select(startswith("Bash(rm -fr "))] | length' "$T/merged.json")
is "every rm path is denied in both flag spellings" "$n_rf" "$n_fr"
# The two token locations the fleet added (2026-11-30): mcp-remote's grants under
# ~/.mcp-auth and each agy profile's sign-in token. A Bash rule is a wildcard over
# the command text, so the check is run the way the rule is read: a command that
# names either place is refused, and the commands the fleet's own tools run by
# name are not (they open those files from inside the script, which no rule sees).
# `.mcp-auth` and not `mcp-auth`: the second is also the name of the warm-up script
# a session lints, stages and runs.
python3 - "$T/merged.json" <<'PY' > "$T/bash-deny.out"
import json, re, sys
deny = [r[5:-1] for r in json.load(open(sys.argv[1]))["permissions"]["deny"] if r.startswith("Bash(") and "*" in r]
patterns = [re.compile("".join(".*" if c == "*" else re.escape(c) for c in rule), re.S) for rule in deny]
def denied(command):
    return any(p.fullmatch(command) for p in patterns)
must_refuse = [
    "cat ~/.mcp-auth/mcp-remote-0.1.37/0123_tokens.json",
    "ls $HOME/.mcp-auth",
    "MCP_REMOTE_CONFIG_DIR=$HOME/.mcp-auth npx -y mcp-remote@0.1.37 https://example.test/mcp",
    "cat ~/.agy-profiles/secondary/.gemini/antigravity-cli/antigravity-oauth-token",
    "stat -f %m /Users/x/.agy-profiles/a/.gemini/antigravity-cli/antigravity-oauth-token",
    # M10 (round-3 review): a Keychain secret printed by the CLI, with or without -w.
    "security find-generic-password -s 'Claude Code-credentials' -w",
    "security find-generic-password -a x -s y",
    "/usr/bin/security find-generic-password -w -s y",
    "security find-internet-password -s github.com -w",
]
must_allow = [
    "pending", "fleet quota collect", "fleet profile --repo . --task-file t.txt --delegated --json",
    "agy-profile check secondary", "agy-profile run secondary -- -p hello",
    "mcp-auth-warm --check", "bash -n scripts/mcp-auth-warm.sh", "git add scripts/mcp-auth-warm.sh",
    "shellcheck -S warning -x scripts/mcp-auth-warm.sh scripts/agy-profile.sh",
    "bash test/agy-profiles/run-all.sh", "bash test/mcp/run-all.sh", "bash test/fleet/profile.sh",
    # What the fleet's own tools and the repo's sessions run: other security
    # subcommands, and a search for the word in a script.
    "security list-keychains", "security find-certificate -a", "grep -n find-generic-password scripts/agy-profile.sh",
    "bash test/claude-token/run-all.sh", "claude-auth --status", "gh auth status",
]
for c in must_refuse:
    print(("PASS refused: " if denied(c) else "FAIL not refused: ") + c)
for c in must_allow:
    print(("FAIL refused: " if denied(c) else "PASS allowed: ") + c)
PY
while IFS= read -r line; do
  case "$line" in PASS*) ok "bash deny: ${line#PASS }" ;; *) bad "bash deny: ${line#FAIL }" ;; esac
done < "$T/bash-deny.out"
is "the ask list is empty, as PR #39 decided" \
   "$(jq -r '.permissions.ask | length' "$T/merged.json")" "0"

echo
echo "================ footer links: the host's, never the floor's ================"
# Which ticket tracker a key links to is one owner's business, so the floor
# names none (2026-12-03) and the merge writes what the host declared.
is "the floor declares no footer links" "$(jq -r 'has("footerLinksRegexes")' "$BASE")" "false"
cat > "$T/target.json" <<'JSON'
{ "editorMode": "vim",
  "footerLinksRegexes": [ { "type": "regex", "pattern": "OLD-[0-9]+", "url": "https://stale.example/{k}", "label": "old" } ] }
JSON
footer_links='[{"type":"regex","pattern":"\\b(?<key>TKT-[0-9]+)\\b","url":"https://tickets.example.com/browse/{key}","label":"{key}"}]'
merge '{}' "$T/merged-footer.json"
is "a host's links are what the file holds" "$(jq -c -S '.footerLinksRegexes' "$T/merged-footer.json")" "$(jq -c -S . <<<"$footer_links")"
is "... and a link from an earlier generation is gone" \
   "$(jq -r '[.footerLinksRegexes[].url | contains("stale.example")] | any' "$T/merged-footer.json")" "false"
footer_links='[]'
merge '{}' "$T/merged-nofooter.json"
is "a host that declares none gets an empty list, not the earlier generation's link" \
   "$(jq -c '.footerLinksRegexes' "$T/merged-nofooter.json")" "[]"
is "the user's other keys survive either way" "$(jq -r '.editorMode' "$T/merged-nofooter.json")" "vim"
cat > "$T/target.json" <<'JSON'
{ "model": "claude-opus-5",
  "editorMode": "vim",
  "spinnerTipsEnabled": true,
  "hooks": { "SessionEnd": [ { "matcher": "*", "hooks": [ { "type": "command", "command": "/stale/hook" } ] } ] } }
JSON
merge "$brain" "$T/merged.json"

echo
echo "================ the keys added on 2026-09-20 ================"
is "prefersReducedMotion is pinned to the default"  "$(jq -r '.prefersReducedMotion' "$T/merged.json")" "false"
is "respondToBashCommands is on"                    "$(jq -r '.respondToBashCommands' "$T/merged.json")" "true"
# 2026-11-30: both are STARTING values to compare over a week of run records
# (the floor's comment says so); the test pins them so a change is deliberate.
is "autoCompactWindow is the 400000 starting value" "$(jq -r '.autoCompactWindow' "$T/merged.json")" "400000"
is "effortLevel is the high starting value"         "$(jq -r '.effortLevel' "$T/merged.json")" "high"
is "the saved Opus 5 row still pins xhigh (it binds Opus 5 only)" \
   "$(jq -r '.modelSettings["claude-opus-5"].effortLevel' "$T/merged.json")" "xhigh"
is "automatic approval is the default mode"         "$(jq -r '.permissions.defaultMode' "$T/merged.json")" "auto"
is "unnamed subagents default to Sonnet"             "$(jq -r '.env.CLAUDE_CODE_SUBAGENT_MODEL' "$T/merged.json")" "sonnet"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
