# Features

What a Mac can get, piece by piece. What every Mac gets with no toggle at all
is in [Before you run it](before-you-run-it.md#what-every-mac-gets-whatever-you-choose).

## What fleet gives you

- **Shared modules.** `hosts/common/` holds everything the Macs share. A Mac is
  one entry in `hosts/registry.nix`, and the flake derives its
  `darwinConfigurations.<name>`, its check and its place in the bootstrapper
  from that entry.
- **Roles as free labels.** A Mac declares a role, any name you like. When
  `hosts/roles/<role>.nix` exists, every Mac with that label imports it; a
  label with no module is legal and turns nothing on. `personal` and `work`
  ship, and they are the maintainer's own two setups, not defaults to copy
  (see [Adding a machine](own-flake.md#adding-a-machine)).
- **Capability toggles.** Shared modules never test a hostname or a role
  name. They read toggles (`sc.features.*` and friends in
  [`hosts/common/sc.nix`](../hosts/common/sc.nix)), which a role module sets as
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

## Roles and toggles

A role module is a list of defaults. The shipped `personal` role, abridged:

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
[`hosts/common/sc.nix`](../hosts/common/sc.nix). A Mac with no role gets the
`minimal` preset; `recommended` adds the safe choices most people want, and
`everything` every toggle one Mac can take (the one that marks a Mac as
employer-managed excepted). The generated catalogue on the
[illustrated guide](https://ayush5harma.github.io/fleet/#catalogue) lists every toggle with its group, default and the
presets it belongs to; `fleet-init` reads the same catalogue.

| Option | Off by default unless noted; what it turns on |
| --- | --- |
| `sc.features.icloudFiling` | iCloud Drive as a filing root beside the Mac's own Drive, and its Downloads folder swept like `~/Downloads`. |
| `sc.features.icloudMirror` | A one-way iCloud to Drive document mirror (refused on a managed Mac). |
| `sc.features.mdmEnrollment` | The Mac is meant to be enrolled in device management; `pending` names the profile until it is. |
| `sc.features.messagesBackup` | A dated copy of the Messages database into the Mac's own Drive on every switch. |
| `sc.features.codexCli`, `sc.features.antigravityCli` | Install Codex and agy, with their session routes (each needs `toolsUpdate`). Their MCP blocks and settings floors are written where `mcpConfigs` is on. |
| `sc.features.safariIosExport` | Hand the iOS build of the Safari extension over through iCloud (needs `safariBridge`). |
| `sc.features.devenvCache` | The devenv binary cache as a substituter. |
| `sc.features.nixTrustedUser` | Your user as a trusted user of the Nix daemon. Root-equivalent, so off unless a tool you use needs it; the shipped `work` role turns it on. |
| `sc.features.tailscale` | nixpkgs' `tailscaled` as a root daemon, so a phone reaches the Mac on a fixed tailnet address. |
| `sc.features.remoteShell` | Remote Login asserted on and hardened to keys only, plus the firewall allowance Mosh needs, and the tmux server started at login so a phone session finds Claude Code signed in, with the [`remote-access`](remote-access.md) command and `qrencode`. Naming a network in `sc.remoteShell.networks` (`tailscale`, `netbird`; none by default) limits where a login may come from, with `sc.remoteShell.allowFrom` for further ranges. Both shipped roles turn it on. |
| `sc.features.sudoTouchId` | Manage sudo's PAM stack: Touch ID and `pam_reattach` through `/etc/pam.d/sudo_local`, with a load check at every switch. Off by default; both shipped roles turn it on. |
| `sc.features.watchIdSudo` | Apple Watch as a `sudo` authenticator before Touch ID and the password (after the phone where `phoneApproval` is on). Requires `sudoTouchId`; both shipped roles turn both on. |
| `sc.features.phoneApproval` | A waiting `sudo` can be approved from an enrolled phone with Face ID, before the Watch, Touch ID and the password, and `sudo` then remembers no authentication (see [Approve sudo from the phone](phone-approval.md)). Requires `sudoTouchId` and `remoteShell`; off unless you turn it on. |
| `sc.features.terminalProfile` | A dark Terminal.app profile ("Warp Dark") set as the default, with the JetBrains Mono Nerd Font it renders in, and Option sent as Meta. In the `recommended` preset. |
| `sc.features.terminalTmux` | A new Terminal.app window opens into tmux, with the Option-key splits and pane keys, and each pane saying whether its Claude Code session is working, needs you or is done (see [Terminal and tmux](terminal-and-tmux.md)); a Claude Code session in a pane answers to the one "Claude Code" privacy entry. Its keys need Option as Meta, so it wants `terminalProfile` or your own profile set that way (the build warns otherwise). In the `everything` preset and both shipped roles, not in `recommended`: inside a pane a command you type answers to tmux for macOS privacy, not to Terminal, so a `nix-switch` typed there runs without Terminal's Full Disk Access (detach with prefix then `d` for a plain shell that has it). |
| `sc.features.identities` | Small apps this Mac builds and signs for itself (tmux, Claude Sessions, Fleet), so that macOS privacy lists tmux, Claude Code sessions in a pane and the scheduled jobs each under a name, icon and signature that stay the same after an update (see [Privacy permissions](permissions.md)). Each app needs its permissions granted once, by hand; `privacy status` says what is missing. The jobs move only once their app holds its permissions, Claude Code sessions only where `sc.identities.claude.claudeSessions` asks, and the tmux and Claude Sessions apps run any command, like a terminal. Off unless you turn it on. |
| `sc.features.claudeCode` | Claude Code set up: the settings floor, hooks, status line, the second identity, shared agents and rules, the session helpers. |
| `sc.features.fleet` | The `fleet` routing, quota, ledger and memory wiring (sets `sc.fleet.enable`). |
| `sc.agy.accounts` | The agy accounts of this Mac, one `agy-<name>` alias each. |
| `sc.claude.*` | Claude Code's conversation archive mode, footer links and artifacts layout. |
| `sc.filing.*` | Expiry and apply switches for the Downloads and QuickShare sweeps, and `exempt`: folders of your own that filing leaves alone. |
| `sc.network.*` | TCP buffer and DNS settings. |
| `sc.resilience.destination` | Where the weekly resilience snapshot lands (`icloud` or `drive`). |
| `sc.credentials.*` | Local-only credential files kept inside the encrypted secrets file (see [secrets](secrets.md)). |
| `sc.mcp.registryLayers` | Extra MCP registry files folded over `mcp-registry.json` for a role or a Mac. |
| `sc.installerRefreshHour` | The hour (default 4) of the weekly, Saturday installer pre-fetch. |

## Pick single pieces

Each piece below works alone. Turn on only what it needs in your own flake
(`fleet-init` writes the same toggles). Notes on the last two columns follow
the table.

| Piece | Toggles to set | What else must be on | What rides along that you might not expect | Your own flake or a fork |
| --- | --- | --- | --- | --- |
| Terminal into tmux, with the split keys | `terminalTmux`, `terminalProfile` | Nothing else. `terminalProfile` also sets Option as Meta, which the tmux pane keys need; without it, set that in your own Terminal profile. | `terminalProfile` makes the dark "Warp Dark" profile the Terminal default and installs the JetBrains Mono Nerd Font. For macOS privacy a command typed in a pane answers to tmux, not Terminal, so a `nix-switch` typed there runs without Terminal's Full Disk Access (see [Terminal and tmux](terminal-and-tmux.md)). `touch ~/.config/system-config/no-terminal-tmux` turns it off on one Mac without a switch. | Your own flake |
| App installer | `appInstallers` | Nothing else. The switch offers the Xcode Apple sign-in, and the App Store entry needs an App Store sign-in; `pending` names either while it is missing. | Your `app-sources.json` is added to the shipped apps, not instead of them (note 1). It installs as root, and an app that leaves the manifest goes to the Trash. A weekly `installer-refresh` agent pre-fetches the same set. | Your own flake: `app-sources.json` at its root, `hosts/<name>/app-sources.json` for one Mac |
| Claude Code, with one macOS privacy identity across versions | `claudeCode`, `claudeRouter`; `toolsUpdate` for the program itself | Nothing else. Without `toolsUpdate`, install Claude Code yourself: `pending` says so while it is missing. `fleet` is optional. | The settings floor, a second profile directory and the agents and rules it copies (note 2). In a tmux pane, a session started by the launchers answers to the one "Claude Code" entry in System Settings (see [Terminal and tmux](terminal-and-tmux.md)). | Your own flake works; changing the floor needs a fork, because the base files are fleet's |
| MCP registry | `mcpConfigs` | Nothing. Codex and agy get files only with `codexCli` or `antigravityCli`. | The generator owns the agent CLIs' MCP files and rewrites them at every switch (note 3). | Your own flake can add servers with `sc.mcp.registryLayers`; the shipped registry is fleet's |
| Per-session MCP routing | `claudeCode`, `claudeRouter`, `fleet`, `mcpConfigs` | `mcpConfigs` supplies the generated catalogs the routing narrows. Without it the launcher never narrows: a session starts with whatever you configured. | `fleet` brings its command and four launchd agents (`fleet-quota`, `fleet-spare`, `fleet-inventory`, `fleet-rank`). | Your own flake |

1. **The app list.** The shipped `app-sources.json` holds ten apps: `Gemini`,
   `GoogleDrive`, `NetBird`, `Zoom`, `ClaudeDuet`, `IINA`, `JumpDesktopConnect`,
   `TablePro`, `AppleConfigurator` and `Xcode_27_beta`. Your own file layers over it and
   can add an app, change a field or, with `null`, remove one. To skip a
   shipped app by name, set `sc.apps.skip = [ "Zoom" ];` (the file stem, the
   file name or the full key): a skipped app is never fetched, installed,
   updated or uninstalled, and a copy already on the Mac is left alone. An iPhone
   or iPad app from the App Store cannot be installed by a tool: name it in
   `sc.apps.iosFromAppStore = { "NetBird P2P VPN" = "6469329339"; };` and
   `pending` opens its page until it is there. An app
   in `/Applications` that the flake did not install is only reported at every
   switch, by default. Set `"mode": "uninstall"` under `unmanaged.<hostname>`
   in `hosts/<hostname>/app-sources.json` and it is moved to the Trash, with
   its library state beside it, instead; that waits 24 hours after the first
   report, and it skips Apple's apps, App Store and Jamf installs, iOS apps
   and anything in the `leave` list. `Xcode_27_beta` installs the latest Xcode,
   beta or stable, whatever its name says, and is about 30 GB installed.
   The switch does not run Xcode's licence acceptance or first-launch tasks as
   root (root never executes anything from a bundle an administrator can
   replace): when they are not done it prints the one line to run yourself,
   `sudo xcode-select -s <Xcode.app>/Contents/Developer && sudo xcodebuild
   -license accept && sudo xcodebuild -runFirstLaunch`.
2. **What `claudeCode` writes.** The settings floor, merged into
   `~/.claude/settings.json` from `claude-settings.base.json`: 96 deny rules
   and 25 hook commands in 13 events (counted from the file). One of them, `claude-guard`, refuses a Bash command that names a credential store (`~/.aws/credentials`, an SSH private key, `~/.netrc` and the like), even in passing; it is a string match, not a sandbox ([SECURITY.md](../SECURITY.md)). A key the floor
   names is reset by the next switch, so change it in the base file. The
   rules in `claude-rules/` and `agent-rules/` are copied into
   `~/.claude/rules`, and the agents into `~/.claude/agents`, only where
   `claudeHive` is on; without it both folders stay yours. A second
   profile, `~/.claude-personal`, shares `settings.json` and the other
   shared files with `~/.claude` by link. With `claudeRouter`, `claude` starts
   the launcher `claude-launch`. With `fleet` on it picks the login
   (`--login auto`); with `fleet` off it starts with
   `CLAUDE_CONFIG_DIR=~/.claude-personal`. The `claudeAutoApprove` toggle,
   not this one, makes `auto` Claude Code's default permission mode.
3. **What the MCP generator does to files.** The shipped
   `mcp-registry.json` is the base; its server ids are `claude-safari`,
   `safari-cleanroom`, `apple`, `apple-events`, `atlassian`, `GitHub`,
   `prometheus`, `context7` and `computer-use`. A layer adds servers and
   cannot redeclare an id: a repeated id fails the build.
   To decline one, shipped or a layer's, name its id:
   `sc.mcp.skip = [ "apple" "atlassian" ];` leaves it out of every agent's
   configuration at the next switch, and an id that names no server fails
   the build.
   Every switch (and `mcp-refresh`) writes `~/.claude/.mcp.json`, sets the
   `mcpServers` key of `~/.claude.json` and of `~/.claude-personal/.claude.json`
   to the registry's servers, and writes a per-server catalogue under
   `~/.config/system-config/mcp`. A server you added to those files yourself,
   for example with `claude mcp add`, is replaced. Servers that start disabled
   are listed in each project's `disabledMcpServers`. With `codexCli` on it
   writes the whole of `~/.codex/config.toml`; with `antigravityCli` on it
   writes `~/.gemini/config/mcp_config.json`. It deletes
   `~/.gemini/antigravity-cli/mcp.json`, `~/.copilot/mcp-config.json` and
   `~/.config/github-copilot/intellij/mcp.json` whether or not it wrote them;
   `~/.gemini/config/mcp_config.json` and its catalogue when
   `antigravityCli` is off; `~/.codex/config.toml` when `codexCli` is off, but
   only if its first line names `generate-mcp-config.sh`; and
   `~/.config/zed/settings.json`, only when it has the shape this script
   generated. No generated file carries a credential: servers that need one
   start through a launcher that reads `secrets.env.age` when they start.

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

Claude Code's settings floor keeps quota for the work: prompt suggestions are
off, an idle session compacts itself from 100,000 tokens, one session runs at
most ten subagents at once, and an unattended `claude-task` session retries a
capacity error instead of ending half done. With `sc.features.skillPacks` it
gets the language-server plugins for C and C++, Python, Ruby, Swift and
TypeScript; `devToolchains` supplies the Python, Ruby and TypeScript servers.
`pending` names a Claude Code login that ends within seven days.

With `sc.features.safariBridge`, `agent-screen` gives an agent a Safari
window on a display of its own, so a page that must be visible can run
without taking over your screen. The app behind it, Agentic Screens, is built
on the Mac from a GitHub repository. Name that repository when your settings
are plain files in a cloud folder, or when it is not under the account your
flake is cloned from:

```nix
sc.agenticScreens.repo = "your-name/agentic-screens";
```

Without it the build is skipped and `pending` says so.

`claude-session`, `codex-session` and `agy-session` start a session over Mosh
and tmux from a phone or tablet
([Terminal and tmux](terminal-and-tmux.md)). `remote-access` reports what can
carry one, pairs a phone and lists every session
([Remote access](remote-access.md)). `bash
test/fleet/run-all.sh` runs fleet's offline suite.
