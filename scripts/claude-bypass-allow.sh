#!/usr/bin/env bash
# claude-bypass-allow: Claude Code `PermissionRequest` hook, registered in
# claude-settings.base.json for both identities on both Macs. It auto-approves
# every permission dialog in ONE mode -- bypassPermissions, the mode
# `claude --dangerously-skip-permissions` starts in -- and says nothing in any
# other, so the dialog shows exactly as it does today.
#
# WHY (2026-09-20). Bypass mode skips the permission SYSTEM, and nothing else:
# every prompt a tool raises on its OWN account still stops the session there.
# On 2.1.278 that is the approval an MCP tool's first call raises
# (Jira/Confluence edits and their kind, and any tool the server marks
# requiresUserInteraction), the cross-machine message approvals, and whatever
# `permissions.ask` holds -- an ask outranks every allow in every scope (the
# 2026-09-09 measurement the settings floor's comment records), so no allow
# rule and no "don't ask again" could ever lift one. A session started with
# --dangerously-skip-permissions still stopped on a prompt. The user's
# decision this day is that bypass means bypass: the flag is the consent, and
# a mode whose whole point is "do not ask me" must not ask.
#
# WHAT THIS IS AND IS NOT, AFTER PR #39. The `ask` floor is EMPTY on this
# fleet. The unattended fleet (`claude-task`) runs in `auto`
# mode, NOT in bypass, so an ask rule blocks exactly the sessions this hook
# can never reach, and #39 emptied the list for that reason; the decision of
# 2026-09-20 is that it stays empty. This hook is therefore not the cover for
# the ask floor -- it is the cover for what bypass still prompts on by itself,
# the MCP first-call approvals above. It is a mode-scoped HOOK rather than
# more empty lists because the mode is visible ONLY at the moment of the
# decision (`.permission_mode` in its stdin JSON), so an ask rule restored
# later would be lifted in bypass alone and kept everywhere else.
#
# WHAT IT DOES NOT COVER. The deny floor: deny rules are enforced in EVERY
# mode, bypass included, and a denied call is refused outright rather than
# turned into a dialog, and the hook never even sees it (measured with the
# real binary: with a deny rule matching the command, this hook's stdin log
# stayed EMPTY and the call was refused -- deny short-circuits ahead of
# PermissionRequest). What the floor holds is narrower than a list of
# credentials: its `Read(...)` rules bind the Read tool only (the age key,
# ~/.netrc, ~/.ssh/id_*, ~/.aws/credentials, ~/.mcp-auth, the gh, codex, kube
# and Claude credential files), NOT a Bash command that reads the same file
# (`cat ~/.aws/credentials` is not a Read). For Bash it has patterns for the
# age key, `.netrc`, `.mcp-auth`, the agy token and the keychain's
# find-*-password calls, plus the force-push, hard-reset, `--no-verify`,
# `gh repo delete` and `rm -rf` shapes, and nothing for the SSH keys, the AWS
# credentials or the gh/kube/codex/Claude files. claude-guard, registered on the
# Bash matcher, covers the plain and quote-split spellings of those: a string
# match, not a sandbox (see its comment). Nor does this hook cover the dialogs
# that are not permission requests: an MCP server's own elicitation and
# AskUserQuestion still stop the session.
#
# THE OUTPUT SHAPE is `decision` as an OBJECT: {"behavior":"allow"}. Measured
# against the binary on 2026-09-20, because the hooks REFERENCE page describes
# a different shape (a string `decision` beside a sibling `behavior`) and the
# binary REJECTS it: a real `claude -p --debug --dangerously-skip-permissions`
# run logged `executePermissionRequestHooks called for tool: Bash`, parsed the
# hook JSON, then `Hook JSON output validation failed --
# hookSpecificOutput.decision: Invalid input (PermissionRequest decision must
# be {"behavior": "allow"} or {"behavior": "deny", "message": "..."})` and
# DENIED the tool call -- a hook emitting the reference page shape is worse
# than no hook at all. The hooks GUIDE page (hooks-guide, "Auto-approve
# specific permission prompts") carries the object form, and that is what the
# binary accepts. There is no replace/defer field at this level. Exit code 2
# is explicitly NOT honoured for this event; the decision object is the only
# lever.
#
# SILENCE IS THE NORMAL PROMPT PATH, not an approval. On anything it cannot
# parse, and on every mode but bypass, the hook exits 0 with no output and the
# call falls back to whatever the configured mode would have done: a dialog in
# an interactive session, an IMMEDIATE REFUSAL in `-p` and in a background
# session, where there is nobody to answer. "Fails OPEN ... silence means show
# the dialog" was the wrong phrase for that and is corrected here: the
# direction is safe, since a broken hook can never approve anything, but an
# unattended `-p` run behind a broken hook STOPS rather than sailing through.
#
# The offline contract test is test/claude-floor/bypass-allow.sh (nine input
# cases); test/claude-floor/run-all.sh is the runner.
set -u
input=$(cat)
mode=$(printf '%s' "$input" | jq -r '.permission_mode // empty' 2>/dev/null) || exit 0
[ "$mode" = "bypassPermissions" ] || exit 0
printf '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}\n'
