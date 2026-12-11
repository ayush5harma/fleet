# fleet

A [nix-darwin](https://github.com/nix-darwin/nix-darwin) and
[Home Manager](https://github.com/nix-community/home-manager) flake that
configures a fleet of Apple-silicon Macs from one repository: system packages,
macOS defaults, GUI apps, launchd agents, shell and editor tools, the settings
of three agentic coding CLIs (Claude Code, OpenAI Codex and Google's
Antigravity CLI, `agy`), encrypted secrets, and a filing layout that keeps each
Mac's documents in its own cloud.

What it gives you:

- **Shared modules.** `hosts/common/` holds everything the Macs share. A Mac is
  one entry in `hosts/registry.nix`, and the flake derives its
  `darwinConfigurations.<name>`, its check and its place in the bootstrapper
  from that entry.
- **Roles as free labels.** A Mac declares a role, any name you like. When
  `hosts/roles/<role>.nix` exists, every Mac with that label imports it; a
  label with no module is legal and turns nothing on. `personal` and `work`
  ship as examples.
- **Capability toggles.** Shared modules never test a hostname or a role
  name. They read toggles (`sc.features.*` and friends in
  [`hosts/common/sc.nix`](hosts/common/sc.nix)), which a role module sets as
  defaults and a single Mac can override.
- **Agent tooling.** One MCP server registry rendered into each client's
  native format, settings floors for Claude Code, Codex and agy, and `fleet`,
  a command that routes work to a tool, login and model by quota and lets
  concurrent agent sessions on one Mac see each other.
- **App installers.** Vendor apps outside nixpkgs are declared in
  `app-sources.json` and installed or updated on every switch. Each vendor
  entry names the vendor's Apple Developer Team ID (`team_id`) or pins a
  `sha256` (a GitHub release without a Developer ID may use the digest
  GitHub publishes, `"trust": "github-digest"`), and one with none of
  these is refused: before anything is installed,
  an app must pass `codesign --verify --deep --strict` against that team
  and Gatekeeper's notarisation check, and a pkg must be a Developer ID
  Installer package of that team, all on a root-owned copy of the download.
- **Cloud filing.** Paths into iCloud Drive and each Mac's Google Drive
  account are computed once and exported to scripts through
  `/etc/system-config/paths.env`, so nothing guesses a mount.

## Who it is for

People who run more than one Mac, already use or want to learn Nix, and want
those Macs to be rebuilt from a repository rather than set up by hand. It is
one person's working configuration, published as a base to start from: the
shipped roles, app list and agent settings reflect that person's choices, and
you are expected to read and trim them.

## What it assumes

- **Apple silicon** (`aarch64-darwin`). The bootstrapper refuses Intel Macs.
- **[Determinate Nix](https://determinate.systems/nix/)**, with its daemon.
  The flake pins nixpkgs, nix-darwin and Home Manager in `flake.lock`.
- **macOS 27** is what it is built and used on. Earlier releases are not
  tested.
- An administrator account whose short name is the `user` your registry
  declares; every path the flake computes starts at `/Users/<user>`.
- For the full fresh-Mac path: iCloud Drive signed in (it carries the age key
  and an SSH key to a new Mac), and a Google Drive account per Mac if you
  want the Drive-backed features.

## A fresh Mac in one command

On a Mac you can afford to reconfigure, in Terminal:

```sh
curl -fsSLo bootstrap.sh https://raw.githubusercontent.com/ayush5harma/fleet/main/scripts/bootstrap.sh
bash bootstrap.sh --init
```

It installs the Command Line Tools and Determinate Nix (a version-tagged
installer checked against a pinned SHA-256), asks before installing Rosetta,
then runs **fleet-init**: a checklist of every feature fleet has, grouped,
each with its description, its default and what it requires, plus the
presets `minimal`, `recommended` and `everything` and the vendor apps you can
skip. A feature that moves your files or opens access says so and is turned
on only when you type `yes`. Your choice is written to a flake of your own in
`~/Github/my-macs` (this Mac in its registry, the choices in
`hosts/<hostname>/default.nix`), locked, and switched once. Nothing outside
what you chose is turned on.

Unattended, the same run takes its choice from the environment and needs no
terminal:

```sh
BOOTSTRAP_PRESET=minimal BOOTSTRAP_ENABLE=tailscale BOOTSTRAP_SKIP_APPS=Zoom bash bootstrap.sh --init
```

(`BOOTSTRAP_DISABLE` takes names off a preset; `BOOTSTRAP_FLAKE_DIR` and
`BOOTSTRAP_HOSTNAME` move the flake and rename the Mac.) To choose again
later, run `fleet-init` (installed by the switch) or `nix run .#init` in your
flake, then `sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>`.
A Mac whose name the bootstrapper's own registry declares keeps the full
owner's path described under "Every later Mac" in the quickstart; any other
Mac is offered this one at its host prompt (type `new`).

## Two ways to use it

**A. The starter template (keep fleet as an input).** A small flake of your own
holds only your registry, your owner file and any per-Mac overrides, and
builds them with `fleet.lib.mkFleet`, the same function this flake builds its
own hosts with. The one-command path above writes exactly this; by hand:

```sh
mkdir my-macs && cd my-macs
nix flake init -t github:ayush5harma/fleet
```

Then fill in `owner.nix`, `registry.nix` and `hosts/<hostname>/` as
[`template/starter/README.md`](template/starter/README.md) describes (or run
`nix run github:ayush5harma/fleet#init` there to do it and choose features),
and switch with
`sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>`: the starter
re-exports fleet's `darwin-rebuild`, so the nix-darwin that runs is the one
your `flake.lock` pins. The scripts, shared modules and MCP registry stay
fleet's at that revision; `nix flake update fleet` moves them. Your own
`roles/<role>.nix`, `app-sources.json` and `hosts/<hostname>/app-sources.json`
are read too (a role file replaces fleet's role of the same name).

**B. Fork it.** Fork this repository, then edit `hosts/registry.nix` and
`hosts/owner.nix`, which in the published repository are the examples
[`template/registry.nix`](template/registry.nix) and
[`template/owner.nix`](template/owner.nix) with invented values, and rename or
delete `hosts/example/` (a copy of
[`template/hosts/example/`](template/hosts/example/)). A
fork gets the upkeep commands (`nix-switch`, `tools-update`, `clone-repos`,
and `scripts/bootstrap.sh` for a new Mac), which expect the clone they run
from to be the flake itself.

[`docs/quickstart.md`](docs/quickstart.md) takes both routes from a fresh Mac
to a first switch, command by command.
[`docs/index.html`](docs/index.html) is the illustrated guide: the architecture,
every toggle you can choose or skip, customisation, the cache and the agents.

## Layout

| Path | What lives there |
| --- | --- |
| `flake.nix` | Reads the registry and the owner file, validates them, computes each Mac's paths once and passes them to the modules; exposes `lib.mkFleet`, `darwinModules`, `homeModules`, `templates.default` and the checks. |
| `hosts/registry.nix`, `hosts/owner.nix` | Which Macs exist (role, system, user, Google accounts) and what is true of the owner on every Mac (launchd label prefix, time zone, clone path and remote, git identity). |
| `hosts/common/` | The shared system modules (`default.nix` and its imports) and the Home Manager modules under `hosts/common/home/`. |
| `hosts/common/sc.nix` | Every toggle and option the shared modules read. |
| `hosts/roles/` | One module per role label, setting toggles as defaults, plus a role's own MCP servers. |
| `hosts/<name>/` | Optional per-Mac overrides (`default.nix`, `home.nix`, `app-sources.json`). |
| `scripts/` | The commands the flake installs (`nix-switch`, `bootstrap.sh`, `tools-update.sh`, the secrets helpers, `fleet`) and their libraries under `scripts/lib/`. |
| `app-sources.json` | Vendor apps every Mac installs; a Mac's own list is `hosts/<name>/app-sources.json`. |
| `mcp-registry.json` | The MCP servers, which task words attach each one, and whether it may run unattended. |
| `claude-settings.base.json`, `codex-config.base.toml`, `agy-settings.base.json` | The settings floors the flake renders for each agent CLI. |
| `template/` | The starter flake (`template/starter/`) and the example registry, owner and host files. |
| `test/` | Offline test suites, one folder per area, each with a `run-all.sh`. |
| `docs/` | This documentation. |

## Roles and toggles

A role module is a few lines of defaults. The shipped `personal` role, for
example:

```nix
{ lib, ... }: {
  sc = {
    features = {
      icloudFiling = lib.mkDefault true;
      codexCli = lib.mkDefault true;
      antigravityCli = lib.mkDefault true;
      tailscale = lib.mkDefault true;
      # ...
    };
    resilience.destination = lib.mkDefault "icloud";
  };
}
```

The toggles, all declared with their reasons in
[`hosts/common/sc.nix`](hosts/common/sc.nix). A Mac with no role gets the
`minimal` preset; `recommended` adds the safe choices most people want, and
`everything` every toggle one Mac can take (the one that marks a Mac as
employer-managed excepted). The generated catalogue on the
[docs page](docs/index.html) lists every toggle with its group, default and the
presets it belongs to; `fleet-init` reads the same catalogue.

| Option | Off by default unless noted; what it turns on |
| --- | --- |
| `sc.features.icloudFiling` | iCloud Drive as a filing root beside the Mac's own Drive, and its Downloads folder swept like `~/Downloads`. |
| `sc.features.icloudMirror` | A one-way iCloud to Drive document mirror (refused on a managed Mac). |
| `sc.features.mdmEnrollment` | The Mac is meant to be enrolled in device management; `pending` names the profile until it is. |
| `sc.features.messagesBackup` | A dated copy of the Messages database into the Mac's own Drive on every switch. |
| `sc.features.codexCli`, `sc.features.antigravityCli` | Install and configure Codex and agy (with their MCP blocks, session routes and settings floors). |
| `sc.features.safariIosExport` | Hand the iOS build of the Safari extension over through iCloud. |
| `sc.features.devenvCache` | The devenv binary cache as a substituter. |
| `sc.features.tailscale` | nixpkgs' `tailscaled` as a root daemon, so a phone reaches the Mac on a fixed tailnet address. |
| `sc.features.remoteShell` | Remote Login asserted on and hardened to keys only, plus the firewall allowance Mosh needs, and the tmux server started at login so a phone session finds Claude Code signed in. Both shipped roles turn it on. |
| `sc.features.watchIdSudo` | Apple Watch as the first `sudo` authenticator, before Touch ID and the password. Both shipped roles turn it on. |
| `sc.features.terminalProfile` | A dark Terminal.app profile ("Warp Dark") set as the default, with the JetBrains Mono Nerd Font it renders in, and Option sent as Meta. In the `recommended` preset. |
| `sc.features.terminalTmux` | A new Terminal.app window opens into tmux, with the Option-key splits and pane keys (see "Terminal and tmux" below); a Claude Code session in a pane keeps one privacy identity. Its keys need Option as Meta, so it wants `terminalProfile` or your own profile set that way (the build warns otherwise). In the `everything` preset and both shipped roles, not in `recommended`: inside a pane a command you type answers to tmux for macOS privacy, not to Terminal, so a `nix-switch` typed there runs without Terminal's Full Disk Access (detach with prefix then `d` for a plain shell that has it). |
| `sc.features.claudeCode` | Claude Code set up: the settings floor, hooks, status line, the second identity, shared agents and rules, the session helpers. |
| `sc.features.fleet` | The `fleet` routing, quota, ledger and memory wiring (sets `sc.fleet.enable`). |
| `sc.agy.accounts` | The agy accounts of this Mac, one `agy-<name>` alias each. |
| `sc.claude.*` | Claude Code's conversation archive mode, footer links and artifacts layout. |
| `sc.filing.*` | Expiry and apply switches for the Downloads and QuickShare sweeps. |
| `sc.network.*` | TCP buffer and DNS settings. |
| `sc.resilience.destination` | Where the weekly resilience snapshot lands (`icloud` or `drive`). |
| `sc.credentials.*` | Local-only credential files kept inside the encrypted secrets file (see [secrets](docs/secrets.md)). |
| `sc.mcp.registryLayers` | Extra MCP registry files folded over `mcp-registry.json` for a role or a Mac. |
| `sc.installerRefreshHour` | The hour of the daily installer refresh. |

## Adding a machine

A Mac is one entry in `hosts/registry.nix`. The
bootstrapper refuses a Mac the registry does not declare, so the entry comes
first, from a Mac that already runs the flake.

1. Add the entry. The key is the new Mac's hostname (letters, digits and
   hyphens); the first switch renames the Mac to it.

   ```nix
   NewMac = {
     role = "personal";                    # a label of your own; hosts/roles/<role>.nix says what it turns on
     system = "aarch64-darwin";
     user = "you";                         # the admin account's short name, the same on every host
     claudeAccount = "you@example.com";    # the Google account that owns this Mac's hive, archive and artifacts
     personalAccount = "you@example.com";  # your personal Google account, named on every host
   };
   ```

   `nix flake check` names a missing, unknown or malformed field.
2. Optional: `hosts/<name>/default.nix` and `home.nix` for what only this Mac
   needs, importing `../common/default.nix` and `../common/home.nix` (see
   [`template/hosts/example/`](template/hosts/example/)). For a role label of your own, write
   `hosts/roles/<label>.nix`, or none. `git add` every new file: a flake reads
   tracked files only, and an untracked role module is silently not applied.
3. Optional: apps for this Mac alone in `hosts/<name>/app-sources.json`
   (`{"apps": {"<File>": {...}}}`, the same entry format as the root
   `app-sources.json`).
4. Run `nix flake check`. Its `bootstrap-block` check fails until the host
   block in `scripts/bootstrap.sh` matches the registry, and prints the lines
   to paste between the `# BEGIN host registry` and `# END host registry`
   markers. Commit, push, and `nix-switch` on a configured Mac: that switch
   republishes the bootstrapper with the new host in its list
   (`nix build .#bootstrap` shows the same file).
5. On the new Mac, follow the fork route of the
   [quickstart](docs/quickstart.md) and type the new host's name when asked.

## Daily operation

| Command | Effect |
| --- | --- |
| `nix-switch` | Update flake inputs and Determinate Nix, build and activate this Mac, refresh tools kept outside Nix and the app installers, then commit a working `flake.lock` update when the checkout is clean. |
| `nix-switch --no-update` | Rebuild exactly what `flake.lock` pins. Use while testing a local change. `--dry-run` prints every step's decision and stops. |
| `pending` | The steps a person must still take on this Mac: sign-ins, privacy grants, keys. It also runs at the end of a switch. |
| `health` | A disk, memory-pressure and swap snapshot. |
| `nix-check` | Evaluate every host and build the lint and leak checks; run it before a commit. |
| `aliases` | List every alias and helper the flake installs. |

A build is pure: it can fail without changing the running generation.
Activation applies many idempotent steps, reports failures, and can be run
again. The full output of a switch is saved in
`~/.cache/system-config/nix-switch.log`. Disk upkeep (Nix garbage collection,
allowlisted cache cleanup) runs daily; [storage and switch](docs/storage-and-switch.md)
has the retention policy.

### What comes from where

| Source | Installed by | Examples |
| --- | --- | --- |
| `flake.nix`, host and home modules | The switch | Packages, macOS defaults, launchd agents, generated settings |
| `flake.lock` inputs | Nix build, then a writable copy for apps | Small menu-bar apps and the Safari extension, built from their own repositories |
| `app-sources.json`, and `hosts/<name>/app-sources.json` | The installer refresh on every switch | GUI apps and Xcode; only changed builds are installed |
| `scripts/tools-update.sh` | Every plain switch | Claude Code, Codex, agy, gcloud, the AWS CLI and other tools kept outside Nix |
| `secrets.env.age` and the age key | Activation and the secrets helpers | API tokens, kubeconfig, MCP credentials |

A new script referenced by the flake must be staged with `git add` before
building: a git flake copies tracked files only.

## Terminal and tmux

With `sc.features.terminalTmux` on (both shipped roles turn it on), a new
Terminal.app window opens straight into tmux. The first window makes the
session `main`; every later window gets a session of its own. The tmux
configuration and the keys below are deployed only when `terminalTmux` or
`remoteShell` is on. The keys need no prefix but need Option sent as Meta:
the Terminal profile the flake installs (`terminalProfile`) does that, and with
a profile of your own you turn on "Use Option as Meta key" in it.
`touch ~/.config/system-config/no-terminal-tmux` turns the behaviour off on
one Mac without a switch.

| Keys | Effect |
| --- | --- |
| Option + `\` or Option + Shift + `\` (the `\|` key) | Split right (side by side), in the pane's directory |
| Option + `-` | Split below |
| Option + `h` `j` `k` `l` | Move focus left, down, up, right |
| Option + Shift + `h` `j` `k` `l` | Resize the pane by five cells |
| Option + `z` | Zoom the pane to the whole window; again to restore |
| Option + `w` | Close the pane (asks y/n); whatever runs in it ends |
| Option + `c` | New tmux window in the pane's directory |
| Option + Shift + `]` or `[` | Next or previous tmux window |
| Option + `1` to `9` | Jump to a tmux window by number |
| Ctrl-b `d` | Detach: back to a plain shell, everything keeps running |
| Ctrl-b `[` | Scroll and copy mode (`q` leaves); a mouse drag copies to the clipboard |
| Ctrl-b `&` | Close the tmux window and all its panes (asks y/n) |
| Ctrl-b `?` | List every key binding |
| Cmd + `W`, Cmd + `Q` | Close the Terminal window, quit Terminal |
| `tm` | Go to `main` from any shell or pane, creating it if needed |
| Shift + Return, or Option + Return | A new line in a Claude Code prompt. Read on Terminal 489.11 (macOS 27.3) with the flake's profile, which sends Option as Meta: both keys send Escape then Return, and Return alone does not. Not read with that setting off |
| Ctrl + `J`, or `\` then Enter | The same, in any terminal and any profile |

The stock tmux keys still work behind the prefix (Ctrl-b `%` and `"` split,
`x` closes a pane, `z` zooms, Ctrl-b Option + arrows resize).

### What closing Terminal does to running work

The tmux server is a background process of its own and it stays up with no
window attached. With `sc.features.remoteShell` on, a launchd agent starts it
at login; without it, the first Terminal window starts it. What survives
depends on which session the window showed:

| Action | `main` | A later window's own session |
| --- | --- | --- |
| Close the window, or quit Terminal | Keeps running in the background; `tm` returns to it | Ends, with everything in its panes, unless somebody else is attached to it at that moment: then it is theirs and stays. The tmux server ends it once the window's shell has gone, also when the window had moved to `main` with `tm`. A session whose client was suspended (prefix Ctrl-z) is kept from then on, as a detached one is. Left to the window's own shell, which a closing terminal can cut short: a session given a `client-detached` hook of its own, a `set-hook -g client-detached` without an index in your own tmux.conf (it wipes the server's hook until the next window opens), a shell that takes more than thirty seconds to exit, a tmux at a path with unusual characters. `tmux ls` shows a session left behind |
| Detach (Ctrl-b `d`) | Keeps running | Keeps running, also after that window is closed: from then on it is an ordinary session (`tmux ls` lists it, `tmux kill-session -t NAME` ends it) |
| `exit` in the last pane, or Option + `w` on it | Ends | Ends |
| Log out, restart, shut down | Ends | Ends |

So long-running work belongs in `main`, or in a session you name yourself
(`tmux new -s NAME` from a plain shell, `tmux attach -t NAME` to return).
Terminal's own "ask before closing" prompt still appears for a window with
tmux in it; it is the one warning before a later window's session ends. A
sleeping Mac pauses every pane; `caffeinate -i <command>` keeps it awake for
one command.

For macOS privacy, a Claude Code session started in a pane by the launchers
answers to the one "Claude Code" entry in System Settings (a first prompt per
service, answered once). A command typed by hand in a pane, and the other
agent CLIs there, answer to the tmux binary, not to Terminal, so Terminal's
Full Disk Access does not cover them.

### Pick single pieces

Each piece below works alone; turn on only what it needs in your own flake
(`fleet-init` writes the same toggles).

- **Terminal and tmux.** `terminalTmux`, plus `terminalProfile` for the
  profile that sends Option as Meta (or that setting in a profile of your own).
  `remoteShell` is not needed; with it on, the tmux server also starts at
  login.
- **The Claude Code identity in a pane.** `claudeCode` with `claudeRouter`
  (the launchers it lives in), used inside tmux. It does not need `fleet`.
  Without `terminalTmux` there is nothing to change: a plain window keeps
  Terminal's own grants.
- **Per-session MCP routing.** `claudeCode`, `claudeRouter`, `fleet` and
  `mcpConfigs` (the generated catalogs the routing narrows). Without
  `mcpConfigs` the launcher never narrows: a session starts with whatever you
  configured.

## Agent tooling

`mcp-registry.json` is the one list of MCP servers. A generator renders it
into Claude Code's, Codex's and agy's own configuration formats, with each
client's approvals; a role or a Mac adds servers of its own through
`sc.mcp.registryLayers`. Codex and agy are present only where
`sc.features.codexCli` or `sc.features.antigravityCli` is on. Servers that
need a sign-in start disabled and are enabled per project.

`fleet` decides which tool, login, model and effort a piece of work gets, and
lets Claude Code, Codex and agy sessions on one Mac share findings, memory and
running dev servers. You mostly meet it through the launchers:

| Command | Effect |
| --- | --- |
| `claude` | Start Claude Code on the login with the most allowance to spare, with the model and MCP servers the task needs. |
| `claude-task "<task>"` | Dispatch a background session on the login the router picks; `--when-spare` queues it until a login is about to lose unused allowance. |
| `agent-arm <tool> <role>` | Run a bounded task (on stdin) on another provider's lower-cost model. |
| `fleet quota show` | Each login's use against its weekly line. |
| `fleet pause` | Stop all automatic work; `fleet pause --off` resumes. |
| `fleet up NAME -- CMD...` | Start a dev server or simulator once and let every session reuse it. |
| `fleet help` | Every subcommand with a one-line summary. |

[Agent productivity](docs/agent-productivity.md) explains the modes,
selected skills and validation limits, and the phone and tablet route
(`claude-session`, `codex-session`, `agy-session` over Mosh and tmux).
`bash test/fleet/run-all.sh` runs fleet's offline suite.

## Secrets

Credentials live in `secrets.env.age`, encrypted with
[age](https://age-encryption.org) to an identity key that is kept in iCloud
Drive, never in the repository. `secrets-edit` edits the file,
`secrets-doctor` checks the pipeline, and `sync-credentials` keeps declared
local-only credential files inside it. A fork starts with no secrets file;
[`docs/secrets.md`](docs/secrets.md) explains how to create your own key and
file and what a switch does without them.

## Testing

```sh
nix-check                          # evaluate every host, build the lint and leak checks
nix flake check                    # evaluate and build every check
bash test/<area>/run-all.sh        # one area's offline suite, for example test/fleet
```

The suites run against scratch directories and stub tools, never the real
home. [CONTRIBUTING.md](CONTRIBUTING.md) lists what to run for a change.

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md). Issue
and pull request numbers in code comments (for example "issue #301") refer to
the private repository fleet is developed in, not to this repository's
tracker.

## License

MIT, see [LICENSE](LICENSE).
