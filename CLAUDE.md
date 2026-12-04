# Project instructions

This flake manages two Apple Silicon Macs with nix-darwin and Home Manager:
one personal and one work, both declared in `hosts/registry.nix`. The canonical clone
is `~/Github/system-config`; encrypted secrets are committed there, and the
age identity key stays in iCloud outside Git. `flake.nix` computes host paths
once and passes them as `paths` and `scriptsDir` to modules. Never spell a
Drive account or cloud path in a module.

## Work in this repo

- Use one isolated worktree, branch and draft PR per task. Never edit a checkout
  a human has open, push directly to main, force-push or rewrite history.
  The one exception is `scripts/relock-commit.sh` inside the owner's
  `nix-switch`: it pushes main only when its relock commit (flake.lock alone,
  byte for byte a lock this Mac activated) is the single commit ahead of a
  freshly fetched origin/main, as a fast-forward of the branch alone, never
  forced; anything else stays local as a `pending` item. The switch also
  rewrites its own unpublished relock commits locally (folded into the next,
  or dropped when origin's lock supersedes them), never a human's commit.
- Do not put secrets in code, logs, command lines or commits. Edit encrypted
  values through `secrets-edit`; check resolution with `secrets-doctor`. The age
  key stays in iCloud until both Macs have switched to its declared location.
- The flake is the only writer of `~/.claude/settings.json`,
  `~/.codex/config.toml` and `~/.gemini/config/mcp_config.json`. Change the
  corresponding base files or Nix modules here. agy's settings file also has
  user preferences; `scripts/generate-mcp-config.sh` merges declared keys.
- Deliver reports to this host's declared `SC_ARTIFACTS_DIR` from
  `/etc/system-config/paths.env`, never to a guessed Drive mount.
- No emoji in code, documentation or commits. Comments explain why a decision
  exists and identify measurements; they should not narrate obvious code.
- Verify effects as well as exit status. Add new scripts to Git before a
  switch, because Nix flakes copy tracked files only.
- This configuration is being made ready to publish (issue #301). Outside the
  paths `public-tree.json` lists as private, never name a host, a user, an
  account or the employer: write "the personal Mac" or "the work Mac", and take
  a value from the host layer. `checks.public-tree` (run by `nix-check`, or
  directly: `bash scripts/public-tree-check.sh`) fails on a new mention; after
  removing some, run it with `--update` so the baseline shrinks with the tree
  (a renamed file, or code moved with its mentions: `--update --accept <path>`).
- A test never spells a real host, user or account. One that evaluates the
  real flake or the real registry sources `test/lib/hosts.sh` and uses its
  `REG_*` variables (`REG_ANY` when any host will do, `reg_hosts_of <label>`
  for a role's hosts); one that only needs some name for a scratch tree invents
  it (`testhost`, `workhost`, `owner@example.com`, `staff@corp.example`).

Use `nix-switch` for an updating rebuild, `nix-switch --no-update` for the
pinned checkout, and `nix-check` before finishing Nix changes. Run `bash -n`
and `shellcheck -S warning -x` on changed shell scripts, and `statix check`
and `deadnix -f` on changed Nix files. For personal-only changes, compare work
host closures to ensure it did not change. `pending` reports manual setup;
`bootstrap --status` reports fresh-Mac readiness. Never erase a Mac as part of
an agent task.

## Find the owner of a change

- `hosts/registry.nix`: every host (role, system, user, Google accounts);
  adding a Mac is one entry there (README, "Adding a machine").
- `hosts/owner.nix`: what is true of the owner on every Mac (launchd label
  prefix, work account, time zone, clone path, git identity). Modules take it
  as the `owner` argument; scripts read `SC_LABEL_PREFIX` from paths.env.
- `private/work/`: the employer's prod and local-stack tools (three scripts,
  their library, their aliases), its SSH hop blocks, its MCP servers
  (`mcp-registry.json`, a registry layer), its ticket links for Claude Code's
  footer (`claude-footer-links.json`, `sc.claude.footerLinks`), and the work sites kept
  as Safari web apps with their icons, and the local-only credentials
  `sync-credentials` keeps (`sc.credentials`): `default.nix` and `ssh.nix` are
  home-manager modules each host imports from its own `home.nix`,
  `system.nix` a nix-darwin one imported from its `default.nix`. Moving anything else under `private/` is the owner's decision
  and an edit to `public-tree.json` (each folder is listed by name); only a
  host folder may import from `private/`, never a shared module.
- `hosts/common/sc.nix`: the feature toggles, off unless turned on.
  `hosts/roles/<role>.nix`: what a role (any label) turns on, as defaults,
  and its own MCP servers as a registry layer beside it.
  A shared module reads a toggle, never the label: the lint check refuses
  the plain spellings and `test/host-registry/registry.sh` evaluates a copy
  of each shipped role under another name and expects the same Mac. A script
  reads what `paths.env` declares (`SC_ICLOUD_FILING`, `SC_ICLOUD_MIRROR`,
  `SC_MESSAGES_BACKUP`, `SC_MDM_PROFILE`, `SC_RESILIENCE_DEST`), not
  `SC_ROLE`. A git-snapshot
  side is a role's label: `repos.json`'s `sides` says which scopes are
  whose (`SC_GIT_OWNERS`). The bootstrap asks what a host declares
  (`host_has mdm|chrome-apps`: the host block's `HOST_EXTRA_STEPS` before
  the first switch, what the switch rendered after). The credentials
  `sync-credentials` keeps are a declaration (`sc.credentials`, rendered to
  `/etc/system-config/credential-table`; a row's `held` says whether this
  Mac holds it or only knows its name). Still comparing the label: the
  layout migration with its `pending` item (issue #336), and the work layer
  for its own rows' `held`. Host overrides live in each
  host's own folder, `hosts/<host>/`.
- `hosts/common/activation.nix`: system activation. `hosts/common/home/`:
  user files, services, Claude, Terminal.app, shell, Finder and agent tooling.
- `scripts/nix-switch.sh`: switch orchestration; `scripts/tools-update.sh`:
  non-Nix tools and side-project app builds; `app-sources.json`: vendor apps
  every Mac gets, `hosts/<host>/app-sources.json`: one Mac's own.
- `scripts/generate-mcp-config.sh`: Claude, Codex and agy MCP output.
  `claude-settings.base.json`, `codex-config.base.toml`, and
  `agy-settings.base.json` are the agent settings floors.
- `scripts/pending-setup.sh`: repeatable human-step report. `README.md` and
  `docs/architecture.html` explain the setup to humans.
- `scripts/fleet.py` and `scripts/lib/fleetlib/`: the `fleet` command (which
  tool, login and model a piece of work gets, the quota policy, the ledger,
  shared memory, export). `scripts/claude-launch.sh`, `claude-task.sh` and
  `agent-arm.sh` are its launchers and `scripts/agy-profile.sh` starts agy as
  one account; `fleet-policy.json`, `fleet-roles.json`,
  `fleet-ranking.seed.json` and `fleet-upkeep.json` are its declared numbers;
  `mcp-registry.json` says per server which task words attach it and whether it
  may run unattended (`headless`), and `hosts/common/mcp-registry.nix` folds a
  role's and a host's own servers into it (`sc.mcp.registryLayers`; every
  reader takes the folded registry, and the shared file only as a last
  resort on a Mac that has not switched); `hosts/common/home/fleet.nix` renders its
  config. `test/fleet/integration.sh` is the one run of the real commands
  together.

Read the relevant `.claude/rules/` file when working on that subsystem:

| Area | Rule |
|---|---|
| Agent settings, usage and delegation | `claude-code.md`, `agentic-clis.md` |
| Fleet routing, quota, ledger, memory | `fleet.md` |
| MCP and OAuth | `mcp.md` |
| iCloud, Drive, backups, secrets | `clouds.md` |
| App installation and updates | `installers.md`, `tools.md` |
| Terminal.app, tmux keys, SSH, phone access | `remote-shell.md` |
| Safari bridge | `safari.md` |
| VPN and performance | `selective-vpn.md`, `performance.md` |
| Android SDK | `android.md` |
| Fresh Mac and photo transfer | `fresh-mac-vm.md`, `avd-photos.md` |

`docs/archive/CLAUDE-2026-09-21.md` preserves the former long-form reference.
Read it only when a task needs historical design rationale that the relevant
rule or source comment does not contain; the code and scoped rules take
precedence over its older statements.
