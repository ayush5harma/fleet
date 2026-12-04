# AGENTS.md

The cross-tool entry point for this repository. `AGENTS.md` is the name the
OpenAI Codex CLI and Google's Antigravity CLI (`agy`) both read; Claude Code
reads `CLAUDE.md`. There is one set of standing context here and this file
does not duplicate it -- it points at it and states the non-negotiables.

## Read these first

- **`CLAUDE.md`** at this repo root: the short repo map, build commands, key
  conventions and routing table for scoped rules. The old long-form reference
  is archived under `docs/archive/` for tasks that need its design history.
- **`.claude/rules/*.md`**: the deep detail, one file per subsystem, each
  listed with a one-line headline at the end of `CLAUDE.md`. Read the rule for
  the subsystem you are touching before you touch it. `.claude/rules/mcp.md`
  and `.claude/rules/agentic-clis.md` are the two that describe the tools
  reading this file.
- **`README.md`**: the fresh-Mac path and the day-to-day commands.

Claude Code loads a rule automatically when a file its frontmatter names is
read. Codex and agy do not, so read the relevant rule by hand.

## Non-negotiables

These hold for every agent, in every session, whatever asked:

- **No emojis** in code, comments, documentation or commit messages.
- **Comments record WHY and what was MEASURED, with dates** -- never what the
  code plainly does.
- **One task, one worktree, one branch, one draft PR.** Never edit the
  checkout a human has open. Never push to `main`. Never force-push. Never
  rewrite history.
- **Agent worktrees close safely.** At the start of an agent-owned,
  non-primary worktree, run `agent-worktree-lifecycle begin`. Claude Code and
  Codex native session hooks bind that worktree to one session, commit tracked changes,
  push the branch, and remove it only after the remote contains its exact HEAD.
  A missing binding, another session, detached/main branch, untracked files,
  unrecognised ignored files, or any Git/remote failure leaves the worktree
  intact. An overlapping session disables automatic closure for both. The only
  ignored path it removes is an enrolled root `node_modules/` dependency tree
  with a tracked package manifest and lockfile; use the remote branch to resume
  a successfully closed task. Claude Code and Codex use their documented
  `SessionEnd` events. Agy has no verified session-end event here, so
  `agy-session` closes only after its owned CLI process exits successfully;
  a failed or interrupted process leaves the worktree on disk.
  If an already-running session creates a worktree, start or resume that agent
  once inside the clean worktree so its SessionStart hook can bind it; a hook
  cannot safely infer ownership from a primary-checkout session that created it.
- **Secrets never reach code, logs, commits or a command line.** Credentials
  live in `secrets.env.age`; the age key lives in iCloud and is never read,
  printed or copied. A generated file that inlines a secret is `0600`. If you
  need a new secret, print the `secrets-edit --set KEY=VALUE` line for the
  owner to run -- do not run it, and do not invent a placeholder entry.
- **Deliverables go to the declared paths.** Reports, dashboards and documents
  go to this host's own Drive folders, read from `/etc/system-config/paths.env`
  (`SC_ARTIFACTS_DIR` and friends). Never glob a `GoogleDrive-*` mount and
  never hardcode an account name.
- **`~/.claude/settings.json` has exactly ONE writer**, the flake
  (`hosts/common/home/claude.nix`). No tool, hook or agent may edit it, and a
  tool that wants to is not installed here (Moshi's hook daemon was removed
  for that reason). The same holds for
  `~/.codex/config.toml`, `~/.gemini/config/mcp_config.json` and the DECLARED
  KEYS of `~/.gemini/antigravity-cli/settings.json`, all written by
  `scripts/generate-mcp-config.sh` on every switch -- so edit
  `codex-config.base.toml` or `agy-settings.base.json` in this repo instead.
  The agy settings file is the one exception to "one writer": the tool writes
  the human's own preferences there too, so the flake merges its declared keys
  over the rest and leaves every other key alone.
- **Verify by effect, not by exit status**, and say plainly what was verified
  and what was not.
- **A new script must be `git add`ed before a switch.** A git flake copies
  only tracked files into the store.

## Checks before you call something done

```bash
bash -n <file>                       # every shell script
shellcheck -S warning -x <file>      # every shell script
statix check <file> && deadnix -f <file>   # every nix file
nix-check                            # both host closures + the lint check
```

A change meant for one role must leave the closure of every host of another role
alone; `nix store diff-closures` between the two builds is how that is shown.

## Which tool runs what

`claude-rules/model-routing.md` (a user-level rule, deployed to
`~/.claude/rules/`) has the routing table, including when a job goes to
`codex` or `agy` instead of a Claude subagent.

For Codex, the session model is Astra. Use `fleet-explorer` (Luna) for bounded
read-heavy work, `fleet-implementer` (Sol) for an independent specified change,
and `fleet-reviewer` (Terra) for a finished diff. Keep architecture decisions,
integration and final judgment in the Astra session. Delegate only when the
piece is independent and the handoff costs less than doing it here; do not
spawn agents for trivial edits. The flake declares these model choices in
`codex-config.base.toml` and `codex-agents/`.

agy's lead is Gemini 3.1 Pro High. Its routine arms are Gemini Flash; Claude's
lead is Fable and its routine arms are Opus, Sonnet and Haiku. Any of the three
leads may call another provider's lower models through `agent-arm`, which reads
the full task on stdin and prints `provider / model / role / label` before the
delegate runs. Use `agent-arm --list` first when availability matters: Codex
and agy are per-host features (`sc.features.codexCli`,
`sc.features.antigravityCli`), so a Mac that does not declare them normally
offers only Claude and Apple's local `fm-task`. A missing provider is a clean fallback
signal, never permission to install it or silently run the lead model instead.
For substantial independent exploration, implementation or review, delegate by
default and prefer a different available provider when that buys an independent
context or preserves the lead's quota. Keep trivial edits local when the
handoff would cost more than the work.

Examples (the label is UI metadata; the task itself stays off argv):

```bash
printf '%s\n' 'Locate the installer ownership code and report paths.' \
  | agent-arm --label 'locate installer ownership' codex explore
printf '%s\n' 'Review this diff for correctness; do not edit.' \
  | agent-arm --label 'review current diff' claude review
printf '%s\n' 'Summarise this short text.' \
  | agent-arm --label 'summarise note' fm summarise
```
