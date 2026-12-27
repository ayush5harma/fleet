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
each area touched. A change meant for one role should leave every other
role's hosts as they were: build one before and after and compare them with
`nvd diff` (`system.drvPath` cannot tell, it changes with every commit because
the scripts folder is part of it). `pending` reports the steps a person must
take on this Mac; `bash scripts/bootstrap.sh --status`
reports fresh-Mac readiness. Never erase a Mac as part of an agent task.

## What must not come back

Each line is a failure this repository has had. The suite in brackets fails if
it returns: run it when you touch the area, and never loosen it to make a
change pass. A new failure of this kind gets a test first and a line here.

- **A fresh Mac has only `/bin/bash` 3.2.** Every script parses under it, and
  `bootstrap.sh`, `nix-switch.sh`, `fleet-init.sh` and `secrets-*.sh` run under
  it. No comment or heredoc inside `$( )` (an apostrophe there opens a quote),
  and no `"${a[@]}"` of an array that may be empty.
  [`arg-parsing/macos-bash.sh`]
- **`--help` only prints help, and an unknown flag exits 2**, before anything
  is read or changed. [`arg-parsing/help.sh`]
- **A secret is never lost or shown.** Check every step that writes the
  plaintext, refuse an empty result, and replace the encrypted file by a rename
  as the last step. A signal trap only exits. A value travels in a file or on
  stdin, never in argv or the environment. [`credentials`]
- **An app goes to the Trash or stays; nothing deletes one.** One the Trash
  refuses is not quit again at every switch, and a vendor uninstaller runs once
  for each install. [`installer-bundle-id`, `installer-trust`]
- **An approval counts from when it is given**, not from when its window
  opened. [`switch-updates/checkout-guard.sh`]
- **Settings may be a plain folder in iCloud Drive**, with no git and no
  checkout. A script finds fleet's own files with `sc_fleet_scripts` and
  `sc_fleet_file`, and never expects `.git` beside the settings.
  [`own-flake`, `lib-resolution`, `bootstrap/own-flake.sh`]
- **A file in iCloud or Drive may be a placeholder** with no content on this
  Mac. Fetch it with the `cloud_fetch` functions in `scripts/lib/fs.sh` before
  reading it. [`cloud-fetch`]
- **What a person sets wins.** fleet's preferences are
  `lib.mkOverride 900 <value>`, per key: a plain value conflicts with theirs,
  and `lib.mkDefault` conflicts with their `mkDefault`. A module imports the
  modules whose options it reads, so that a slice works alone.
  [`public-interface`]
- **The maintainer's choices stay the maintainer's.** What `personal` and
  `work` turn on goes in `hosts/roles/`, and a host must accept those roles. A
  shared module pins no app, account, SDK version or Dock tile.
  [`public-interface`, `host-registry`, `public-template`]
- **A toggle that needs another names it** (`requires` in
  `hosts/common/catalogue.nix`), and one with a side effect a person would not
  expect has a `caution`, which keeps it out of `recommended`. Then run
  `bash scripts/public-page-build.sh`. [`catalogue`, `public-page`]
- **`ios-setup --dry-run` writes nothing to the phone.** A real run asks the
  phone what is there afterwards instead of trusting an exit status, and
  `notifications undo` puts back what it changed. The shipped notification
  profiles only turn things off. [`ios-setup`]
- **The guides say what the code does.** Check a sentence against the code, not
  against another guide, and keep `docs/`, `template/` and the page together.
  Links and the paths named in this file are checked. [`docs-links`]
- **Someone who updates is told.** What they would notice goes in
  `CHANGELOG.md`, under "Changed: look at these before you update" if their Mac
  could behave differently.
- **What asks macOS for a permission has a name that stays.** A tool whose file
  an update or a rebuild renames (a version file, a store path, `sh` under
  launchd) runs inside an identity app (`scripts/lib/identity.sh`,
  `docs/permissions.md`), signed with this Mac's identity and never ad hoc. A
  running tmux server is never restarted to move it. Where the app is absent,
  does not run or does not yet hold its grants, every caller does what it did
  before; an app that scheduled jobs run in runs only the store commands
  sealed into it. [`identities`]
- **No password is stored or typed for sudo.** A phone approves by signing the
  exact request; any program in a pane can fake a password prompt. The paths
  `helpers/pam_fleet_approve.m` reads are constants: sudo is setuid, so nothing
  from the environment moves them. [`phone-approval`]
- **A test does not read the Mac it runs on.** Point `SC_PATHS_ENV` at a
  scratch file and unset the `SC_*` variables it is about. A new suite goes in
  the list in `.github/workflows/ci.yml`, or its comment there says why not.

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
