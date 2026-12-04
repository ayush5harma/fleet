<!-- BEGIN fleet-ledger (one source for Claude Code, Codex and agy: agent-rules/fleet-ledger.md in system-config) -->
# Share the machine with the other agent sessions: `fleet` (every agent, both Macs)

Claude Code, Codex and agy sessions on this Mac see each other through the
`fleet` command. Pull what you need; hand results across, never transcripts.

- Before starting a dev server, simulator, build service or test database, run
  `fleet up NAME [--port N] -- CMD...`. It returns the one already running in
  this repository or starts yours there; a setup belongs to the repository you
  run it from. `fleet setups` lists them; `fleet down NAME` stops yours.
- Before a long exploration, run `fleet find "the question"`. A hit marked
  stale was found at another commit: check it, do not trust it.
- When an exploration ends, record it:
  `fleet finding add --repo P --question Q --summary S --path NOTE`. The
  summary is at most 1,200 characters; the full note is the file at NOTE.
- Before asking the owner something, or after learning something lasting, use
  `fleet memory find WORDS` and `fleet memory add --name SLUG --type TYPE
  --description D` (the body on stdin). One fact per memory.
- Passing work to another session: give it the finding or the memory, its
  path and a summary, never the transcript or raw tool output.
<!-- END fleet-ledger -->
