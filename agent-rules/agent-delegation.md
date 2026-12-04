<!-- BEGIN agent-delegation (one source for Claude Code, Codex and agy: agent-rules/agent-delegation.md in system-config) -->
# Delegate by tier (every agent CLI, both Macs)

The session model is the brain: the best model the owner ranked that this CLI
can reach (`model-brain.json`; `model-brain show` says which). It plans,
decides, integrates and judges. Work that does not need it goes down a tier,
because the brain's quota is the scarce one.

- Heavy reading -- many files, a codebase sweep, logs, a long document --
  goes to your own CLI's explore tier, and only its summary comes back:
  - Claude Code: an `Explore` or `general-purpose` subagent (Sonnet); the
    full table is `model-routing.md`.
  - Codex: a sub-agent on the explore tier, or
    `printf '%s' "<task>" | agent-arm --label '<short>' codex explore`.
  - agy: `printf '%s' "<task>" | agent-arm --label '<short>' agy explore`.
  `agent-arm --list` prints the live tiers per provider (the task body goes
  on stdin, never argv).
- Trivial, read-once work -- a classification, a short summary, a
  commit-message draft with a body -- goes to Apple's on-device model first:
  `fm-task classify <label>... | summarise | commit-msg`, stdin or a file,
  input well under 7,000 tokens. It answers in 0.6-10 s with no quota. On any
  non-zero exit (3 over budget, 4 unavailable, 5 licence not agreed, 6 failed
  its own check) fall back to your CLI's trivial tier
  (`agent-arm <cli> trivial`), never to the brain. Titles and strict output
  formats go straight to the trivial tier.
- agy, if its terminal sandbox is on (the flake turns it off since
  2026-09-27): the sandbox blocks both halves of this rule -- inside it
  `fm` reports `system (deviceNotEligible)` and `agent-arm` cannot even start
  a CLI (`open .../installation_id: operation not permitted`), and a
  `command(...)` permission grant does not lift the sandbox (all measured
  2026-09-27). So run `fm-task` and `agent-arm` alone on their command line
  with `BypassSandbox: true` from the first try, never after a failed
  sandboxed attempt, and keep everything around them sandboxed.
- Another provider's arm (`agent-arm claude ...` from Codex or agy) only for
  an independent review of work you wrote, a second opinion, or when your own
  quota family is spent; say which and why in the answer.
- End a delegated task by saying which model or tool did each part.

Measured 2026-09-27 with one task given to all three CLIs: Claude sent the
sweep to a Sonnet Explore agent and the trivial parts to `fm-task` first,
then Haiku; Codex used a Luna explorer but never tried `fm-task`, because no
rule had told it; agy borrowed Claude Sonnet through `agent-arm` for a sweep
its own Flash tier could do, after three sandboxed attempts failed.
<!-- END agent-delegation -->
