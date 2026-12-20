# Development workflow (every repo, both Macs)

How development tasks are driven here: Addy Osmani's AI-assisted-engineering
practice mapped onto Claude Code's own mechanisms. The sequence is this
file (there has been no `dev-task` skill since 2026-11-30); the stage-level craft is his `agent-skills` pack, loaded on
this machine as the plugin `agent-skills@skills-dir`: its skills
(`spec-driven-development`, `planning-and-task-breakdown`,
`test-driven-development`, `incremental-implementation`,
`debugging-and-error-recovery`, `code-review-and-quality`,
`shipping-and-launch` and the rest; bare names work, `agent-skills:<name>`
when one is ambiguous), its commands (`/agent-skills:spec`, `plan`, `build`,
`test`, `constraints`, `review`, `code-simplify`, `webperf`, `ship`) and its
personas (`code-reviewer`, `security-auditor`, `test-engineer`,
`web-performance-auditor`). These are the standing rules that apply whether
or not a skill is running.

## Before code

- Plan before editing anything that touches more than a couple of files.
  A plan is a goal, the files, the verification criteria decided up front,
  and the risks; for a feature, a short spec first ("a mini-PRD or
  SPEC.md" beats "build me X"). Present it in an interactive session; put it
  in the PR in a background one.
- One task, one worktree, one branch, one draft PR. Never edit the checkout
  the user has open. `claude-task` dispatches exactly that; an interactive
  session uses `claude --worktree <name>` or asks to enter one.
- Context is everything: give the agent the files, the constraints, the
  example of the pattern to follow and the error text, rather than hoping
  it finds them. Specific beats long. The repository CLAUDE.md is where
  standing context lives and it stays human-curated and under 200 lines.

## While coding

- Small verified steps. Each step leaves the tree green; run the project's
  own checks after every step, not at the end. Commit after each step:
  commits are save points, and the history is what the next agent reads.
- Test first where there is logic worth testing; the failing test is the
  spec. A test that restates the implementation proves nothing.
- The 70% problem: the first 70% comes fast and the last 30% is the work:
  edge cases, failure paths, integration, security. Budget for it; never
  declare done at the demo.
- Two steps back: when a fix breeds another fix, stop patching. Three
  iterations on the same error is the kill criterion: re-read the code,
  revise the plan, say what changed, or hand the piece back.
- Treat generated code as a capable contractor's pull request: read all of
  it and be able to explain it. Comprehension debt is real; code nobody
  understands does not ship.
- Keep the diff to the task. Refactors, renames and drive-by cleanups are
  their own tasks and their own PRs.

## Before calling it done

- Prove it by effect. Exit status is not evidence and a passing test that
  does not exercise the change is not evidence. Run the real thing: curl
  the API, run the CLI, load the UI in the `safari` MCP and look at it, read
  the console. Say what was verified and, just as plainly, what was not.
- A separate verifier, then a separate reviewer: the `verifier` and
  `reviewer` subagents start with none of this conversation on purpose, so
  the implementer never grades its own work. Fix medium and above.
- Security is a gate, not a review comment: no secrets in code, logs or
  commits; validate input at trust boundaries; no new network exposure
  without a token.
- Commit messages say why. Draft PRs carry the plan, the evidence and the
  open questions. Never push to the default branch, never force-push.
  The settings floor no longer prompts for a merge or a push to main
  (`ask: []` since 2026-09-20; an `ask` from 2026-09-16 until then): the
  owner runs sessions in bypass mode and wants them to finish unattended
  once the task says "merge". The decision is still the human's -- a session
  merges only when the task or the conversation says so, never on its own
  judgement, and reports every merge it made; the deny floor (force-push,
  history-destroying git, the credential files) stays.
- Context hygiene: `/clear` between unrelated tasks, a fresh worktree per
  task, external memory (the memory system, plan files, the PR) for state
  that must outlive a session.

## Parallel work

- Independent pieces with disjoint files: `worktree-implementer` subagents,
  at most four, each seeing only its own files, integrated by the session
  that spawned them; about one reviewer pass per three or four builders.
- Independent tasks: one `claude-task` each, sized to a clear pass/fail
  deliverable; `claude agents` is the fleet view. Three to five in flight
  is the sweet spot, bounded by how much you can actually review.
- Do not parallelise sequential dependencies, shared-file work, or anything
  that fits in one context. Keep for yourself: architecture, deciding what
  not to build, and full-context review.
- Agent teams stay off by default; enable them for one session only when
  workers must argue with each other (competing hypotheses, cross-layer
  contracts).
- A work repository that carries its employer's own AI harness can use that
  harness's command by hand; `claude-task` does not pick it. Same launcher,
  same rules.
- Which role does which piece is `model-routing.md` beside this file; a team,
  a workflow or a swarm beats subagents only when pieces must talk to each
  other or the same step repeats across many items.

## Sources

- Addy Osmani, "The 70% problem: Hard truths about AI-assisted coding",
  2024-12-04 (addyo.substack.com): the 70% problem, two steps back, the
  knowledge paradox, AI as junior developer, trust but verify.
- "Beyond Vibe Coding: From Coder to AI-Era Developer", O'Reilly 2025
  (companion: beyond.addy.ie): plan before coding, context is everything,
  test ruthlessly after every change, security-first, workspace isolation
  and single-responsibility roles for multi-agent work.
- "My LLM coding workflow going into 2026", 2025-12-18: spec.md and plan.md
  first, chunked work, commit early and often, CLAUDE.md rules, second
  model as critic, refuse completion until tests pass.
- "The future of agentic coding: conductors to orchestrators", 2026-01-02:
  the orchestrator model (delegate to isolated branches, review PRs), the
  factory model, the skills the orchestrator needs.
- "The Code Agent Orchestra", 2026-03-26: roles, worktree isolation, task
  sizing, one reviewer per three or four builders, kill criteria, when not
  to parallelise, human-curated context files.
- "Loop Engineering", 2026-06-08: automations, worktrees, skills, connectors,
  split verifier subagents; comprehension debt and cognitive surrender.
- github.com/addyosmani/agent-skills (MIT): the plugin loaded here, each
  skill with its rationalization table and evidence requirements.
