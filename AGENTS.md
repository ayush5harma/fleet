# AGENTS.md

The cross-tool entry point for this repository. `AGENTS.md` is the file the
OpenAI Codex CLI and Google's Antigravity CLI (`agy`) read; Claude Code reads
`CLAUDE.md`. The standing context lives there and this file does not repeat
it: it points at it and states the non-negotiables.

## Read these first

- **`CLAUDE.md`**: the repository map, build commands, conventions, where
  each kind of change belongs, and **"What must not come back"**: the failures
  this repository has had, each with the suite that catches it. Read that list
  before you change a script, a shared module or a guide.
- **`README.md`**: what fleet is and how to start. **`docs/reference.md`**
  has the layout and the daily commands, **`docs/features.md`** the roles
  and toggles, **`docs/quickstart.md`** the fresh-Mac path and
  **`docs/secrets.md`** the secrets pipeline.
- **`CONTRIBUTING.md`**: the checks and tests to run before a change is done.
- The module or script you are changing, its header comment, and its tests
  under `test/<area>/`.

## Non-negotiables

These hold for every agent, in every session, whatever asked:

- **No emoji** in code, comments, documentation or commit messages.
- **Comments record why and what was measured, with dates**, never what the
  code plainly does.
- **One task, one worktree, one branch, one pull request.** Never edit the
  checkout a human has open. Never push to `main`. Never force-push. Never
  rewrite history.
- **Secrets never reach code, logs, commits or a command line.** Credentials
  live in `secrets.env.age`; the age key lives in iCloud Drive and is never
  read, printed or copied. If a change needs a new secret, add an empty
  `KEY=` line to `secrets.env.example` and print the
  `secrets-edit --set-stdin KEY` command for the human to run; do not run it,
  and do not invent a value.
- **No personal details in shared code.** Shared modules and scripts never
  name a host, a person, an account or an employer: values come from
  `hosts/owner.nix`, `hosts/registry.nix` or a host's own folder, and a
  behaviour that differs between Macs is a toggle in `hosts/common/sc.nix`.
- **The flake is the one writer of the agents' settings.**
  `~/.claude/settings.json`, `~/.codex/config.toml`,
  `~/.gemini/config/mcp_config.json` and the declared keys of
  `~/.gemini/antigravity-cli/settings.json` are generated on every switch,
  so edit `claude-settings.base.json`, `codex-config.base.toml`,
  `agy-settings.base.json` or the Nix modules instead. agy's settings file is
  the one exception to "one writer": the tool writes the human's own
  preferences there too, so the flake merges its declared keys over the rest
  and leaves every other key alone.
- **Verify by effect, not by exit status**, and say plainly what was
  verified and what was not.
- **A new file must be `git add`ed before a build.** A git flake copies only
  tracked files.
- **Tests never touch the real system.** Scratch directories and stub tools
  only, and no real hostname, user or account in a test.

## Checks before you call something done

```bash
bash -n <file>                             # every changed shell script
shellcheck -S warning -x <file>            # every changed shell script
statix check <file> && deadnix -f <file>   # every changed nix file
nix-check                                  # every host evaluates; lint and leak checks
bash test/<area>/run-all.sh                # every area the change touches
```

Without a switched Mac, `nix flake check --no-build` and
`nix build --no-link .#checks.aarch64-darwin.lint` stand in for `nix-check`.
A change meant for one role must leave every host of another role as it was:
build one before and after and compare them with `nvd diff`. `system.drvPath`
cannot tell, because it changes with every commit.

## Delegating between tools

Where Codex or agy is installed (`sc.features.codexCli`,
`sc.features.antigravityCli`), `agent-arm` runs a bounded task on another
provider's lower-cost model: the task goes on stdin, never argv, and a
banner names the provider, model and role before the delegate runs.
`agent-arm --list` shows what is available on this Mac; a missing provider
is a signal to fall back, never permission to install it.

```bash
printf '%s\n' 'Locate the installer ownership code and report paths.' \
  | agent-arm --label 'locate installer ownership' codex explore
printf '%s\n' 'Review this diff for correctness; do not edit.' \
  | agent-arm --label 'review current diff' claude review
```

Delegate a piece only when it is independent and the handoff costs less
than doing it yourself; keep architecture, integration and the final
judgment in the lead session.
