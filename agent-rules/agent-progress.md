<!-- BEGIN agent-progress (one source for Claude Code, Codex and agy: agent-rules/agent-progress.md in system-config) -->
# Keep a plan, tick it as you go (every agent, both Macs)

The owner watches progress bars instead of reading transcripts: Claude Code's
status line and agent panel, agy's status line, Codex's `Tasks n/m` item and
the `agent-board` command all draw `▓▓▓▓░░ 4/6 <current step>` from the
agent's OWN plan. No plan means no bar, and a plan left stale means a wrong
one, so:

- For any task of three or more steps, write the plan before the first
  change, in the tool's own plan mechanism:
  - Claude Code: `TodoWrite`, or `TaskCreate` / `TaskUpdate` where the task
    tools are available.
  - Codex: `update_plan`.
  - agy: the `task.md` checklist in the conversation's artifact directory
    (`[ ]` todo, `[/]` in progress, `[x]` done).
- Exactly one step is in progress at a time. Mark it in progress when you
  start it and completed the moment it is done, not in a batch at the end:
  the bar is only as true as the last update.
- Name steps as short actions ("Write the parser test", "Run the checks"):
  the current step's name is what the bar shows beside the count.
- When the plan changes, change the plan: add, split or drop steps rather
  than leaving finished work unticked or dead steps pending.
- A subagent or sub-agent with a multi-step brief keeps its own plan the same
  way; its bar is drawn under its parent's.
<!-- END agent-progress -->
