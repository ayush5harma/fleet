# Reference

The repository's layout and the daily commands. The options are listed in
[Features](features.md#roles-and-toggles), the files of your own folder in
[Your own settings](own-flake.md#2-the-files).

## Layout

Every entry at the root of the repository, and when you would touch it. With a
flake of your own you edit [your files](own-flake.md#your-own-settings-the-files-you-create),
not these: "safe to ignore" is said of that route, and "fork" means that you
need a fork.

| Path | What lives there | You would touch this when... |
| --- | --- | --- |
| `flake.nix`, `flake.lock` | Reads the registry and the owner file, validates them, computes each Mac's paths once and passes them to the modules; exposes `lib.mkFleet`, `darwinModules`, `homeModules`, `templates.default` and the checks. The lock pins every input. | You add an input or an output (fork). A plain `nix-switch`, or `nix flake update`, moves the lock. |
| `hosts/registry.nix`, `hosts/owner.nix` | Which Macs exist (role, system, user, Google accounts) and what is true of the owner on every Mac (launchd label prefix, time zone, clone path and remote, git identity). | These are the first files you edit in a fork. A flake of your own keeps its `registry.nix` and `owner.nix` at its root. |
| `hosts/common/` | The shared system modules (`default.nix` and its imports) and the Home Manager modules under `hosts/common/home/`. | You change what every Mac gets (fork). Safe to ignore with a flake of your own. |
| `hosts/common/sc.nix` | Every toggle and option the shared modules read. | You want to know what a toggle does, or change its default. |
| `hosts/roles/` | One module per role label, setting toggles as defaults, plus a role's own MCP servers. | You write a role of your own (a flake of your own has `roles/` at its root). |
| `hosts/<name>/` | Optional per-Mac overrides (`default.nix`, `home.nix`, `app-sources.json`). | One Mac needs something the others do not. |
| `scripts/` | The commands the flake installs (`nix-switch`, `bootstrap.sh`, `tools-update.sh`, the secrets helpers, `fleet`) and their libraries under `scripts/lib/`. | You change what a command does. Otherwise safe to ignore. |
| `app-sources.json` | The vendor apps a Mac with `sc.features.appInstallers` on installs (off unless a role or host turns it on; both shipped roles do); a Mac's own list is `hosts/<name>/app-sources.json`. | You change the shared app list (fork), or want to see what `appInstallers` would install. |
| `mcp-registry.json`, `mcp-package-floors.json` | The MCP servers, which task words attach each one and whether it may run unattended; and the oldest version of each npx or uvx package the generated MCP configs may name. | You add or drop an MCP server for every Mac, or raise a version floor (fork). A flake of your own adds servers through `sc.mcp.registryLayers`. |
| `claude-settings.base.json`, `codex-config.base.toml`, `agy-settings.base.json` | The settings floors the flake renders for each agent CLI. | You change a setting every switch re-applies (fork). A hand edit of a key a floor names is overwritten at the next switch, and the whole of Codex's file is. |
| `claude-compaction.md`, `claude-skills-keep.json`, `claude-theme.warp-dark.json` | The summary format Claude Code is given when it compacts, the skill, command and agent names kept when the ECC pack is filtered, and Claude Code's custom theme. | You want other compaction instructions, another kept list or other colours (fork). Safe to ignore with `claudeCode` off. |
| `claude-rules/`, `agent-rules/` | Rule files copied into `~/.claude/rules`; and the instructions every agent CLI shares, rendered once for Claude Code, Codex and agy. | You change what the agents are told (fork). Safe to ignore with the agent toggles off. |
| `agents/`, `codex-agents/`, `codex-instructions.md` | Subagent definitions for Claude Code and for Codex, and Codex's own instructions file. | Same. |
| `fleet-policy.json`, `fleet-roles.json`, `fleet-ranking.seed.json`, `fleet-upkeep.json`, `model-brain.json` | The numbers and rules behind `fleet`: quota policy, the roles it routes, dated benchmark scores, standing work for spare allowance, and which model each agent CLI thinks with. | You tune routing (fork). Safe to ignore with `fleet` off. |
| `helpers/`, `overlays/` | The small C and Objective-C programs the flake builds (a TCC "disclaim" launcher, a Keychain writer, an audio router, display scaling, the identity apps' executable and the PAM modules for Apple Watch and phone approval) and the nixpkgs overlay that builds them. | You change one of those programs. Otherwise safe to ignore. |
| `checks/` | Helpers behind `nix flake check`: the MCP registry's schema and the check that every deployed script finds its libraries. | You add a flake check. |
| `template/` | The starter flake (`template/starter/`) and the example registry, owner and host files. | You change what a new user starts from. |
| `test/` | Offline test suites, one folder per area. Most folders have a `run-all.sh`; a few hold single scripts, which [CONTRIBUTING.md](../CONTRIBUTING.md) and the CI workflow name. | You change a script ([CONTRIBUTING.md](../CONTRIBUTING.md) says which suite). |
| `docs/` | The guides (quickstart, secrets, iOS), the reference pages (this is one) and `index.html`, the illustrated guide. | You read them, or a change alters documented behaviour. |
| `.github/` | The CI workflows (`ci.yml`, `cache.yml` and `starter-e2e.yml`), the issue templates and the pull request template. | You want CI on a fork, or change what an issue or a pull request asks for. |
| `CLAUDE.md`, `AGENTS.md`, `.claude/settings.json` | Instructions and permission rules for a coding agent working in this repository. | You use Claude Code, Codex or agy on a fork. Safe to ignore otherwise. |
| `repos.json` | The repositories `clone-repos` keeps checked out on a Mac; the published file is the example from `template/repos.json`. | You want it to clone your own (a fork edits this file; a flake of your own writes its own). |
| `secrets.env.example` | The template of the encrypted secrets file that `secrets-init` creates. | You set up secrets ([docs/secrets.md](secrets.md)). |
| `public-tree.json`, `public-tree.baseline` | Not in this repository. A fork that keeps private files beside fleet's writes them: which paths are private, and words that identify its owner. `scripts/public-tree-check.sh` reads them ([CONTRIBUTING.md](../CONTRIBUTING.md), "The leak check"). | You keep a private fork and send changes back. |
| `ios-setup.json`, `ios-checklist.json` | The defaults and the settings checklist `ios-setup` layers your manifest over. | You change what every device starts from (fork); your own manifest overrides them otherwise. |
| `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `LICENSE`, `.gitignore` | The front page, what changed, how to contribute, how to behave, how to report a problem, the licence, and git's ignore list. | You send a change or report a problem. |

## Daily operation

| Command | Effect |
| --- | --- |
| `nix-switch` | Update flake inputs and Determinate Nix, build and activate this Mac, refresh tools kept outside Nix and the app installers, then relock and commit the lock (`flake.lock` alone) when the checkout is clean. It pushes that commit to origin's `main` only when the host sets `sc.relock.push = true` (default `false`) and otherwise leaves it as a local commit that `pending` names. `nix-switch` has no push flag and takes the setting from the host alone; `bash scripts/relock-commit.sh --push` pushes one by hand. |
| `nix-switch --no-update` | Rebuild exactly what `flake.lock` pins: no checkout sync, input update, Determinate Nix upgrade, tools step, repository sync, cache push or lock commit. Use while testing a local change. It is not offline: activation still installs the declared app installers and, with `toolsUpdate` on, still refreshes the tools kept outside Nix when that last ran over 24 hours ago, a side-project input moved, or `vault` (with `cloudClis` on) or `pymobiledevice3` (with `devToolchains` on) is missing. It warns when the nixpkgs pin last moved over 7 days ago or Determinate Nix has a newer release; `SC_SWITCH_STALE_DAYS` changes the days, and 0 turns both lines off. `--dry-run` prints every step's decision and stops. |
| `pending` | The steps a person must still take on this Mac: sign-ins, privacy grants, keys. It also runs at the end of a switch. |
| `health` | A disk, memory-pressure and swap snapshot. |
| `nix-check` | Evaluate every host and build the lint and leak checks; run it before a commit. |
| `aliases` | List every alias and helper the flake installs. |

The same commands work in a flake of your own. What is built, updated and
committed is the checkout `owner.repoDir` names; the scripts are fleet's, at
the revision your lock pins. So `nix flake update` there moves fleet and
everything it pins, and `nix-check` evaluates every Mac in your registry and
skips the two checks that are about fleet's own files.

Nix itself does these jobs without the installed commands, which is what you
have before the first switch:

| Command, run in your flake | Effect |
| --- | --- |
| `sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>` | Build and activate, with the nix-darwin revision your `flake.lock` pins. |
| `nix eval .#darwinConfigurations.<hostname>.system.drvPath` | Evaluate the configuration without building it; an error names the file and the field. |
| `nix run .#darwin-rebuild -- build --flake .#<hostname>` | Preview: build without activating, no `sudo`. The result is `./result`. |
| `nvd diff /run/current-system ./result` | After that build, what the switch would change. `nvd` is installed by the first switch, so this works from the second preview on. |

A build is pure: it can fail without changing the running generation.
Activation applies many idempotent steps, reports failures, and can be run
again. The full output of a switch is saved in
`~/.cache/system-config/nix-switch.log`. Disk upkeep (Nix garbage collection,
allowlisted cache cleanup) runs daily: the `nixGc` and `diskCleanup` rows of
the [illustrated guide](https://ayush5harma.github.io/fleet/) say what each keeps and removes.

### What comes from where

| Source | Installed by | Examples |
| --- | --- | --- |
| `flake.nix`, host and home modules | The switch | Packages, macOS defaults, launchd agents, generated settings |
| `flake.lock` inputs | Nix build, then a writable copy for apps | Small menu-bar apps and the Safari extension, built from their own repositories |
| `app-sources.json`, and `hosts/<name>/app-sources.json` | The installer refresh on every switch | GUI apps and Xcode; only changed builds are installed |
| `scripts/tools-update.sh` | Every plain switch | Claude Code, Codex, agy, gcloud, the AWS CLI and other tools kept outside Nix. It also keeps uv's managed Python at the newest patch release (with `cloudClis` or `devToolchains` on): 3.15, and with `cloudClis` also 3.14 for gcloud, whose `gsutil` does not run on 3.15. uv-managed environments of those versions move with it |
| `secrets.env.age` and the age key | Activation and the secrets helpers | API tokens, kubeconfig, MCP credentials |

A new script referenced by the flake must be staged with `git add` before
building: a git flake copies tracked files only.
