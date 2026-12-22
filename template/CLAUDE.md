# Project instructions

This flake, fleet, manages a set of Apple-silicon Macs with nix-darwin and
Home Manager, every Mac declared in `hosts/registry.nix` and what is true of
the owner on every Mac in `hosts/owner.nix`. `flake.nix` reads both,
validates them, computes each host's paths once and passes them to modules as
`paths` and `scriptsDir` (with `owner` beside them). Never spell a Drive
account, a cloud path, a hostname or a user in a shared module or script.

## Work in this repo

- One task, one branch, one pull request, in a worktree of its own. Never
  edit a checkout a human has open, push directly to `main`, force-push or
  rewrite history.
- Do not put secrets in code, logs, command lines or commits. Edit encrypted
  values through `secrets-edit` (`--set-stdin KEY` keeps a value off the
  command line); check resolution with `secrets-doctor`. The age key lives in
  iCloud Drive and is never read, printed or copied. `docs/secrets.md` has the
  whole pipeline.
- The flake is the only writer of `~/.claude/settings.json`,
  `~/.codex/config.toml` and `~/.gemini/config/mcp_config.json`. Change the
  base files (`claude-settings.base.json`, `codex-config.base.toml`,
  `agy-settings.base.json`) or the Nix modules here. agy's own settings file
  also holds the user's preferences; `scripts/generate-mcp-config.sh` merges
  only the declared keys.
- Deliverables and reports go to this host's declared `SC_ARTIFACTS_DIR`
  from `/etc/system-config/paths.env`, never to a guessed Drive mount.
- No emoji in code, documentation or commits. Comments explain why a
  decision exists and what was measured, with dates; they do not narrate the
  code.
- Verify effects as well as exit status, and say plainly what was and was
  not verified. Add new files to git before building: a flake copies tracked
  files only.
- A test never spells a real host, user or account. One that evaluates the
  real flake sources `test/lib/hosts.sh` and uses its `REG_*` variables
  (`REG_ANY` when any host will do, `reg_hosts_of <label>` for a role's
  hosts); one that only needs a name for a scratch tree invents it
  (`testhost`, `owner@example.com`). Tests use scratch directories and stub
  tools, never the real home, launchd, keychain or `/Applications`.

Use `nix-switch` for an updating rebuild, `nix-switch --no-update` for the
pinned checkout, and `nix-check` before finishing Nix changes. Run `bash -n`
and `shellcheck -S warning -x` on changed shell scripts, and `statix check`
and `deadnix -f` on changed Nix files, then the `test/<area>/run-all.sh` of
each area touched. A change meant for one role should leave the
`system.drvPath` of every other role's hosts unchanged. `pending` reports the
steps a person must take on this Mac; `bash scripts/bootstrap.sh --status`
reports fresh-Mac readiness. Never erase a Mac as part of an agent task.

## Find the owner of a change

- `hosts/registry.nix`: every host (role, system, user, Google accounts);
  adding a Mac is one entry there (README, "Adding a machine").
- `hosts/owner.nix`: what is true of the owner on every Mac (launchd label
  prefix, work account, time zone, clone path and remote, git identity).
  Modules take it as the `owner` argument; scripts read `SC_LABEL_PREFIX`
  and friends from paths.env.
- `hosts/common/sc.nix`: the feature toggles, off unless turned on.
  `hosts/roles/<role>.nix`: what a role label turns on, as defaults, and its
  own MCP servers as a registry layer beside it. A shared module reads a
  toggle, never a hostname or a role label; a script reads what `paths.env`
  declares. Host overrides live in each host's own folder, `hosts/<host>/`.
- `hosts/common/activation.nix`: system activation; only its preActivation
  steps may stop a switch. `hosts/common/home/`: user files, services,
  agent tooling, shell, Finder and Terminal.app.
- `scripts/nix-switch.sh`: switch orchestration; `scripts/bootstrap.sh`: the
  fresh-Mac path, whose host block `checks.bootstrap-block` keeps equal to
  the registry; `scripts/tools-update.sh`: tools kept outside Nix.
  `app-sources.json` and `hosts/<host>/app-sources.json`: vendor apps.
- `scripts/generate-mcp-config.sh`: Claude, Codex and agy MCP output from
  `mcp-registry.json` (with each role's and host's layers folded in through
  `sc.mcp.registryLayers`).
- `scripts/fleet.py` and `scripts/lib/fleetlib/` (one file per subcommand):
  the `fleet` command, which picks the tool, login and model for a piece of
  work and shares findings and memory between sessions. `fleet-policy.json`,
  `fleet-roles.json`, `fleet-ranking.seed.json` and `fleet-upkeep.json` are
  its declared numbers. `test/fleet/integration.sh` runs the real commands
  together.
- `lib.mkFleet`, `darwinModules`, `homeModules` and `templates.default`
  (`template/starter/`) are the flake's public interface; change them with
  care, and keep `test/public-template/run-all.sh` green.

`README.md` explains the setup; `docs/quickstart.md` and `docs/secrets.md` go
deeper.
fleet is developed in this repository. A bare issue or pull request number
in a comment is from the private repository it was exported from until
22 December 2026 and cannot be followed; write this repository's own as
`ayush5harma/fleet#12`.
