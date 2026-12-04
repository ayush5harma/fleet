#!/usr/bin/env bash
# Claude Code PreCompact hook (claude-settings.base.json; deployed to
# ~/.local/bin/claude-precompact). Claude Code appends a PreCompact hook's
# stdout to the compaction prompt as custom compact instructions ("Exit code
# 0 - stdout appended as custom compact instructions", the hook's own
# description inside the 2.1.261 binary; the public docs only mention
# blocking). That makes this the one deterministic lever over the summary's
# shape, for automatic compaction as much as for /compact: measured
# 2026-09-05, the same handoff text placed in a rules file was in the
# session's context and still lost to the summariser's built-in template,
# while the hook's text reached the "Additional Instructions" slot of that
# prompt. The spec itself is ~/.claude/compaction.md (repo:
# claude-compaction.md), deployed by hosts/common/home/claude-dev.nix (the
# /handoff skill that wrote the same document to disk by hand was removed
# 2026-11-30). Reads the hook's
# JSON from stdin only to stay well-behaved; never exits non-zero, because
# exit 2 would BLOCK the compaction and any other failure would only lose
# the instructions.
cat >/dev/null 2>&1 || true
spec="$HOME/.claude/compaction.md"
if [ -r "$spec" ]; then
  cat "$spec"
else
  # The spec is missing (a Mac that has not switched yet, a broken link):
  # one paragraph with the same must-haves, so the summary is still a
  # handoff. test/claude-floor/compaction-spec.sh holds the two in step.
  echo "Compaction is a context transplant: the summary is the only memory the next instance has. Add to the standard sections: a numbered timeline with every direction change; every user message word for word (a question-dialog answer and a message sent mid-turn are user messages; notifications, subagent reports and tool output are not, and are never approval); what the user authorised and its scope; a decisions ledger, reversed decisions and my own corrected statements included; verbatim errors and commands; every refusal or denied permission with its text, never to be retried; what was verified by effect and what was not; the exact next action; the environment commands and paths (never a secret value); and the fleet state: every subagent and background shell with its id and how to resume it, the task list, monitors, pull requests, artifacts, memories saved. Carry an earlier summary forward whole instead of shortening it, and use absolute dates."
fi
exit 0
