# fleet

A [nix-darwin](https://github.com/nix-darwin/nix-darwin) and
[Home Manager](https://github.com/nix-community/home-manager) flake that
configures a fleet of Apple-silicon Macs from one repository: system packages,
macOS defaults, GUI apps, launchd agents, shell and editor tools, the settings
of three agentic coding CLIs (Claude Code, OpenAI Codex and Google's
Antigravity CLI, `agy`), encrypted secrets, and a filing layout that keeps each
Mac's documents in its own cloud.

## Who it is for

People who run more than one Mac, already use or want to learn Nix, and want
those Macs to be rebuilt from a repository rather than set up by hand. It is
one person's working configuration, published as a base to start from: the
shipped roles, app list and agent settings reflect that person's choices, and
you are expected to read and trim them.

## What a Mac gets

### What every Mac gets, whatever you choose

zsh with shell hooks, a git and SSH configuration, Nix settings, the time zone
and hostname, a core set of packages and scripts, a few steps at every switch
and, unless you turn `nixGc` off, two root daemons that tidy the Nix store
([each one, where it lands and how to change it](docs/before-you-run-it.md#what-every-mac-gets-whatever-you-choose)).

### Roles and toggles

Everything else is a toggle under `sc.features`: agent tooling and the `fleet`
router, vendor apps checked against their signer or checksum before install,
toolchains, macOS preferences, cloud filing, backups, remote access. A role is a
label on a Mac; `roles/<label>.nix` (`hosts/roles/` in a fork) sets toggles as
defaults for every Mac that carries it, and one Mac can override them. A Mac
with no role gets the `minimal` preset. The features are listed in:

- [docs/features.md](docs/features.md): what each part does and what it writes;
- the [catalogue](https://ayush5harma.github.io/fleet/#catalogue): every toggle
  and vendor app, with its default and presets;
- [`hosts/common/sc.nix`](hosts/common/sc.nix): the declarations, with their
  reasons.

Some have guides of their own:

- [Pane states](docs/terminal-and-tmux.md#telling-panes-and-tabs-apart): a tmux
  pane says whether its Claude Code session is working, needs you or is done.
- [Named privacy apps](docs/permissions.md): macOS permissions that stay with
  one name across updates (`identities`).
- [Phone access](docs/phone-access.md): attach to those panes from an iPhone or
  iPad over Tailscale or NetBird (`remoteShell`).
- [Phone approval of sudo](docs/phone-approval.md): approve a waiting `sudo`
  with Face ID, with no password stored or typed (`phoneApproval`).

[`ios-setup`](docs/ios-setup.md) restores an iPhone or iPad over USB.

## Before you run it

A switch runs this repository's code as root and changes the Mac, and
`nix-switch` moves to its newest commit unless you pass `--no-update`. The
[full table](docs/before-you-run-it.md) is taken from the bootstrapper's own
code, and [SECURITY.md](SECURITY.md#what-you-trust-when-you-turn-a-piece-on)
says what you trust with each piece.

- **The disk.** Determinate's Nix installer adds an APFS volume named "Nix
  Store" and edits `/etc/synthetic.conf` and `/etc/fstab`. The bootstrapper
  does not ask before running it.
- **A restart** is sometimes needed. At `Restart now? [Y/n]`, Return means yes:
  save your work first.
- **Full Disk Access.** The bootstrapper asks you to give it to your terminal.
  Yes makes macOS quit the terminal: reopen it and run the same command. No
  carries on without it. It also asks before installing Rosetta, which accepts
  Apple's licence.
- **Your files.** A switch replaces `/etc/zshrc`, `~/.zshrc`, `~/.zprofile`,
  `~/.zshenv`, `~/.ssh/config`, `~/.config/git/config`,
  `~/.config/gh/config.yml` and `~/.config/nix/nix.conf`, and renames the Mac
  to its registry key. A file moved aside gets `.bak`; a second collision
  overwrites that `.bak`. If you use Homebrew,
  [put its `PATH` line back](docs/before-you-run-it.md#homebrew-and-your-shell-files).
- **Preferences.** Return at the chooser takes `recommended`, which changes
  macOS, Terminal and Safari settings (dark mode, a black wallpaper, display
  scaling, the Dock, the trackpad), clears the desktop widgets and installs a
  root daemon for network buffers. Old preference values do not come back by
  themselves.
- **CAUTION features** move or delete files or open access. The chooser turns
  one on only when you type `yes`; an unattended run does not ask.
- **The shipped `personal` and `work` roles** are the maintainer's own setups.
  They turn on remote login, password-free sudo for a Claude Code session and
  tool calls without a prompt. Read a role before you take it.
- **Upstream releases.** With `toolsUpdate` or `mcpConfigs` on, a switch
  fetches the newest releases of tools that `flake.lock` does not pin.
- **Time and space.** A first switch can download and build many gigabytes;
  the Xcode beta alone adds about 30 GB where `appInstallers` is on.
- **Binary caches.** This project's cache is trusted only if you name it.
  nix-community's is trusted by default.
- **Not tested:** macOS releases before 27, and a Mac that already has a Nix
  other than Determinate's.

To try it away from your own Mac, `scripts/fresh-mac-vm.sh` runs the
bootstrapper in a throwaway macOS guest
([what it needs](docs/before-you-run-it.md)).

## What it assumes

- Apple silicon. The bootstrapper refuses Intel Macs.
- macOS 27, which is what it is built and used on.
- [Determinate Nix](https://determinate.systems/nix/). The bootstrapper
  installs it.
- An administrator account whose short name is the `user` in your registry.
- For the full fresh-Mac path, iCloud Drive signed in; for the Drive-backed
  features, a Google Drive account per Mac.

None of the flake's inputs needs a login
([inputs and caches in full](docs/before-you-run-it.md#what-it-assumes)).

## Three ways to start

### A fresh Mac in one command

On a Mac you can afford to reconfigure, in Terminal:

```sh
curl -fsSLo bootstrap.sh https://raw.githubusercontent.com/ayush5harma/fleet/main/scripts/bootstrap.sh
bash bootstrap.sh --init
```

Read the script before the second line: it asks for your password along the
way. The address follows `main`; to pin the script and fleet to one commit, see
[the quickstart](docs/quickstart.md#the-short-way-one-command-and-choose-what-you-get).
It installs the Command Line Tools and Determinate Nix, asks what you want,
writes a flake of your own in `~/Github/my-macs` and switches once.
[Unattended runs](docs/quickstart.md#the-short-way-one-command-and-choose-what-you-get)
take the choice from `BOOTSTRAP_` variables.

**With Claude Code and Nix installed**, a clone of fleet can ask you the
questions instead: run `claude` in it and type `/build-my-fleet`
([the skill](.claude/skills/build-my-fleet/SKILL.md)). It writes your own
settings folder, checks it and stops before the switch.

### With Nix installed: fleet-init

It writes the same folder for this Mac, runs `git init` and locks the flake. It
does not switch.

```sh
mkdir -p ~/Github/my-macs && cd ~/Github/my-macs
nix run github:ayush5harma/fleet#init
```

Read `owner.nix` and `registry.nix` (the values are filled in from this account
and not verified), replace or delete the placeholder `repoUrl`, `git commit`,
then make the first switch:

```sh
sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
```

To keep the folder in iCloud Drive with no git repository, run
`nix run github:ayush5harma/fleet#init -- --dir <folder>` instead
([those commands](docs/own-flake.md#what-the-folder-is)).

### By hand: the template

```sh
mkdir -p ~/Github/my-macs && cd ~/Github/my-macs
nix flake init -t github:ayush5harma/fleet
mv hosts/my-mac hosts/<hostname>      # then edit owner.nix and registry.nix
git init -b main && git add -A
nix flake lock && git add flake.lock  # as yourself, so that root does not own the lock
git commit -m "My Macs"               # a new Mac: git first asks for your name and address
sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
```

[The quickstart](docs/quickstart.md) takes every route command by command, and
the [illustrated guide](https://ayush5harma.github.io/fleet/) shows the
architecture.

## Two ways to use it

- **A flake of your own, with fleet as an input** (what the three ways above
  make). Your folder holds only your settings; the scripts and shared modules
  stay fleet's, at the revision your `flake.lock` pins.
- **A copy of this repository**, for changing fleet's shared modules or
  scripts. You edit `hosts/registry.nix` and `hosts/owner.nix`, and taking
  fleet's later changes is a merge you do yourself. A fork made on GitHub is
  public; a private copy is as easy
  ([route B](docs/quickstart.md#route-b-a-fork)).

## Your own settings: the files you create

`flake.nix`, `registry.nix` (your Macs) and `owner.nix` (you) are required;
per-Mac files, roles, apps, repositories and secrets are optional. Keep the
folder in git or as plain files in iCloud Drive. Whoever can write an iCloud
folder decides what runs as root on your Macs, and it has no history.

[Every file, with examples](docs/own-flake.md), including
[keeping the folder](docs/own-flake.md#5-keep-it-somewhere) and
[getting it back on an erased Mac](docs/own-flake.md#6-get-it-back-on-a-fresh-or-erased-mac).

## Adding a machine

A Mac is one entry in `hosts/registry.nix`, or in the `registry.nix` of your own
flake. The key is its hostname. Add the entry from a Mac that already runs the
flake, then set up the new one
([the steps, and what the shipped roles turn on](docs/own-flake.md#adding-a-machine)).

## Daily operation

| Command | What it does |
| --- | --- |
| `nix-switch` | Update the flake inputs and Determinate Nix, build and activate this Mac, and commit the new lock when the checkout is clean. |
| `nix-switch --no-update` | Build and activate what `flake.lock` pins. |
| `nix-check` | Check that every Mac evaluates. |
| `tools-update` | Refresh the tools kept outside Nix (with `sc.features.toolsUpdate` on). |
| `pending` | List the steps a person must still take on this Mac. |

More in the reference: [daily operation](docs/reference.md#daily-operation) and
[the repository's layout](docs/reference.md#layout).

## Secrets

Credentials live in `secrets.env.age`, encrypted with
[age](https://age-encryption.org) to a key kept in iCloud Drive, never in the
repository. The key is a plain file there, so whoever can sign in to your Apple
Account can read it. A fork or a new flake starts with no secrets:
[docs/secrets.md](docs/secrets.md).

## Updating and pinning

`flake.lock` holds the exact commit your Macs are built from. `nix-switch`
moves it; `nix-switch --no-update` never does. To stay on one version even with
a plain `nix-switch`, name a commit in your `flake.nix`:

```nix
inputs.fleet.url = "github:ayush5harma/fleet/<commit>";
```

To look before you update in a flake of your own, run `nix flake update fleet`,
then `nix run .#darwin-rebuild -- build --flake .#<hostname>` and
`nvd diff /run/current-system ./result`. There are no tagged releases;
[CHANGELOG.md](CHANGELOG.md) says what changed.

## Undoing it

There is no uninstaller and no test of one.

- `sudo darwin-rebuild --rollback` goes back one switch. It does not remove
  tools installed outside Nix or vendor apps.
- Turning a toggle off stops it acting; it does not take back what it wrote.
  macOS preferences stay as written, so save yours before the first switch.
- If `remoteShell` was on, turn Remote Login off before you remove fleet, or
  sshd stays on with password logins allowed.

[Saving preferences, rolling back and removing everything](docs/undoing.md).

## Security

Report a vulnerability privately, through
[GitHub's private vulnerability reporting](https://github.com/ayush5harma/fleet/security/advisories/new),
not in a public issue. [SECURITY.md](SECURITY.md) has the scope.

## Contributing

A question or a problem goes into an
[issue](https://github.com/ayush5harma/fleet/issues/new/choose); the bug form
says what to include. See [CONTRIBUTING.md](CONTRIBUTING.md) for the checks and
tests, and the [code of conduct](CODE_OF_CONDUCT.md).

## License

MIT, see [LICENSE](LICENSE).
