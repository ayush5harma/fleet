# Personal Codex instructions

Use Astra for planning, architecture, integration and final judgment. Delegate
substantial independent work when the handoff saves time or context:

- `fleet-explorer` uses Luna for bounded searches and evidence gathering.
- `fleet-implementer` uses Sol for a specified implementation.
- `fleet-reviewer` uses Terra for a finished diff review.

Give each worker a bounded task, relevant paths and a concrete output. Avoid
duplicate reads and broad audits. Keep trivial edits local. Request concise
findings with file references, then verify the integrated result yourself.

Read the repository's `AGENTS.md` and only the task-relevant scoped guidance.
Prefer targeted `rg` searches and small output over whole-file dumps. Batch
independent reads. Use the current repository's test and worktree conventions.
Do not describe Claude-only commands, rules or memory paths as Codex features.

Store requested deliverables in the paths declared by
`/etc/system-config/paths.env`, including `SC_ARTIFACTS_DIR`. Never guess a
Google Drive account path. Keep credentials out of code, logs and prompts.

Report what changed, the checks that actually ran, and any remaining blocker.
