# Before you run it

The one-command route
([A fresh Mac in one command](../README.md#a-fresh-mac-in-one-command))
changes more than a flake. This is what it does to the Mac, taken from the
bootstrapper's own code. To remove it again, see
[Undoing it](undoing.md#undoing-it).

| Question | Answer |
| --- | --- |
| Which Macs | Apple silicon only: on an Intel Mac it stops with "fleet manages Apple Silicon Macs". macOS 27 is what it is built and used on; earlier releases are not tested. |
| The disk | Determinate's installer adds an APFS volume named "Nix Store", writes `nix` into `/etc/synthetic.conf` and adds a mount line to `/etc/fstab`. The bootstrapper runs it with `--no-confirm`, so it does not ask first. Nothing in this repository erases a disk or resizes a volume, but the installer is Determinate's: read its documentation for what the volume does. |
| Apple's Command Line Tools | Installed when they are missing (git comes with them). |
| A restart | Only when `/nix` cannot be created on this boot. Then it asks `Restart now? [Y/n]`, and Return means yes. Yes runs `fdesetup authrestart` when FileVault is on (it asks for your password) and `shutdown -r now` otherwise. Save your work first. The run exits with status 75: run the same command after the restart. |
| Full Disk Access | Unless you set `BOOTSTRAP_PRESET`, `BOOTSTRAP_ENABLE`, `BOOTSTRAP_DISABLE` or `BOOTSTRAP_SKIP_APPS`, it asks `Grant it now? [Y/n]`. Yes (or Return) opens the Full Disk Access pane and waits (30 minutes by default) for you to turn your terminal on; macOS then quits that terminal, window and all: reopen it and run the same command. No goes on without it: the switch still runs, and `pending` later names the folders macOS refuses and what was skipped (with `macosDefaults` on the switch also writes Reduce Motion, and a Mac that refuses that write stops there). With one of those variables set it does not ask and goes on without it. The first grant is the whole of Full Disk Access, because before a first switch nothing says which folders this Mac needs. Afterwards `grant-fda` lists them, and macOS 27.3 or later is reported to let you limit the grant to those ([what the terminal reads](quickstart.md#what-the-terminal-reads-and-granting-only-that)). |
| Rosetta | Asked, because installing it accepts Apple's licence for you. An unattended run skips it unless `BOOTSTRAP_ROSETTA=1`. |
| Homebrew | Its `PATH` line is moved aside with `~/.zprofile` ([put it back](#homebrew-and-your-shell-files)). Homebrew itself is not installed, changed or removed: nothing under `scripts/` or `hosts/` installs Homebrew packages or uses nix-darwin's `homebrew` module. An app you installed with it sits in `/Applications` like any other. With `appInstallers` on, an app the manifest does not name is listed at every switch and left alone, unless you set `unmanaged` mode `uninstall` (see [Pick single pieces](features.md#pick-single-pieces)). |
| A Nix you already have | The bootstrapper accepts any `nix` already on the Mac and skips Determinate's installer. Nothing checks which Nix it is. The flake expects Determinate's daemon and sets `nix.enable = false`; what happens over another install is not tested. |
| Time and size | The repository records no first-switch time and no total size, and the bootstrapper prints the switch's wall time when it ends. One comment in `hosts/common/cache.nix` records a measurement of 2026-12-05 on the maintainer's Macs: a first switch built about 180 derivations locally, 8.0 GB of them, 7.9 GB of that the Android SDK (only with `androidSdk` on). With `appInstallers` on, Xcode adds about 30 GB. |
| What you get if you just press Return | The `recommended` preset: `claudeCode`, `skillPacks`, `fleet`, `claudeRouter`, `devToolchains`, `modernCli`, `nixGc`, `macosDefaults`, `macosDock`, `macosTrackpad`, `macosScreenshots`, `finderDefaults`, `windowShortcuts`, `terminalProfile`, `networkTuning` and `safariSettings`. It sets Claude Code up but does not install the program (`toolsUpdate` is marked CAUTION, so it is not in the preset). `minimal` is `modernCli` and `nixGc`. |
| `recommended`, in effect | On top of what every Mac gets ([below](#what-every-mac-gets-whatever-you-choose)): macOS preferences change (dark mode, a black wallpaper, the "More Space" display scaling, Stage Manager on, Reduce Motion on, macOS updates installed by themselves, no guest login, Power Nap off, no Time Machine prompt for new disks, TextEdit in plain text, a Dock, trackpad and screenshot setup, keyboard shortcuts for window tiling); the widgets placed on the Finder desktop are cleared; a dark Terminal profile becomes the default; Safari's settings change (tabs, Develop menu, remote automation for `safaridriver`) and a weekly launchd agent keeps a per-site user agent current; `networkTuning` installs a boot-time root daemon that sets larger TCP buffers; `fleet` brings four small background launchd agents; and `devToolchains` puts Node, Go, Ruby, Rust, a JDK, Maven and more in the Nix profile (several gigabytes). Each of these is one toggle you can turn off in the chooser or in the choices block. |
| The typed `yes` | A feature marked CAUTION is turned on at the interactive chooser only when you type `yes`. An unattended run (`BOOTSTRAP_PRESET=everything`, or `BOOTSTRAP_ENABLE`) does not ask: it prints the caution and goes on. |
| Try it in a VM first | `scripts/fresh-mac-vm.sh` boots a throwaway macOS guest with `tart` (taken from this flake), downloads Apple's restore image and runs the bootstrapper in it. It needs an Apple-silicon macOS 27 host, takes the identity of a Mac declared in `hosts/registry.nix`, and has one manual step in the guest (a Full Disk Access checkbox). It is the maintainer's proof of the owner route: it tests fleet or a fork, not a flake of your own. |

## What it assumes

- **Apple silicon** (`aarch64-darwin`). The bootstrapper refuses Intel Macs.
- **[Determinate Nix](https://determinate.systems/nix/)**, with its daemon.
  The flake pins nixpkgs, nix-darwin and Home Manager in `flake.lock`.
- **A binary cache, only if you name one.** `sc.cache.substituters` defaults
  to empty: nothing trusts the project's public Cachix
  cache (`ayush5harma-fleet.cachix.org`) unless a host opts in, because a
  cache is a signing key your Nix daemon accepts for any store path, and
  naming one is trusting whoever can push to it. To opt in, set the option in
  your host file; the entry to give it is the `url` and `publicKey` of
  `hosts/common/fleet-cache.nix`, and the starter's `hosts/my-mac/default.nix`
  carries the line commented out. The starter's `darwin-rebuild` app names on
  its own command line only the caches your hosts declare, so with none it
  adds none; `sudo FLEET_NO_CACHE=1 nix run .#darwin-rebuild -- switch --flake
  .#<hostname>` runs it without even those. Every Mac does trust
  nix-community's cache (`nix-community.cachix.org`) by default;
  `sc.cache.community = [ ];` trusts none. Pushing to the cache is a separate
  option, `sc.cache.push.enable`: off unless a role turns it on, and the
  shipped `personal` role does (it needs a Cachix token in `secrets.env.age`).
  What it pushes is filtered: nothing whose licence forbids redistribution,
  and nothing that names a person or a Mac.
- **Public inputs.** `flake.nix` names fourteen inputs from thirteen sources
  (`nixpkgs-android` follows `nixpkgs`). Eleven come from
  GitHub (three of them repositories under `ayush5harma`) and two from
  FlakeHub (`determinate`, `flake-schemas`); none needs a login, and
  `flake.lock` pins each. A starter names this repository in
  `inputs.fleet.url`; the lock pins the revision and `nix flake update fleet`
  moves it. To name a branch or commit yourself, write it into that URL in
  Nix's usual flake-reference form. The bootstrapper's `BOOTSTRAP_FLEET`
  (default `github:ayush5harma/fleet`) sets that line in the flake it writes.
- **macOS 27** is what it is built and used on. Earlier releases are not
  tested.
- An administrator account whose short name is the `user` your registry
  declares; every path the flake computes starts at `/Users/<user>`.
- For the full fresh-Mac path: iCloud Drive signed in (it carries the age key
  and an SSH key to a new Mac), and a Google Drive account per Mac if you
  want the Drive-backed features.

## What every Mac gets, whatever you choose

Importing the default modules (`darwinModules.default` and
`homeModules.default`, which a starter's host files do) always does these, and
no toggle controls them. Import single named modules from `darwinModules`
and `homeModules` instead and you get fewer. `scripts/lib/activation-steps.tsv` lists the steps of
a switch and what a failure of each means.

| What | Where it lands | Turn it off or change it |
| --- | --- | --- |
| zsh: Home Manager writes `~/.zshrc` with completion, autosuggestions and syntax highlighting. A file already there is moved to `~/.zshrc.bak`; any other file Home Manager takes over gets a `.bak` the same way, and a second collision overwrites the old `.bak`. nix-darwin's zsh module manages `/etc/zshrc`. | `hosts/common/home/shell.nix`, `flake.nix` (`backupFileExtension`) | Not optional. |
| fzf, zoxide and direnv (with nix-direnv) hooks in the shell | `hosts/common/home/shell.nix` | Not optional. |
| `EDITOR` and `VISUAL` set to `nvim` (neovim is installed), `PAGER=less`, `NIXPKGS_ALLOW_UNFREE=1`, `PMG_DISABLE_TELEMETRY=true`; per user also `LANG` from `sc.locale.lang` (unset unless a host names one; `en_US.UTF-8` by default where `remoteShell` is on, because mosh needs a UTF-8 locale), `KUBECONFIG`, `FZF_*` and `CLICOLOR` | `hosts/common/shell.nix`, `hosts/common/home/shell.nix` | No toggle. Set the same option in your host file with `lib.mkForce`. |
| A git configuration (your name and email from `owner.nix`; delta as pager where `modernCli` is on) and an `~/.ssh/config` | `hosts/common/home/git.nix`, `hosts/common/home/ssh.nix` | See [Git and SSH in detail](#git-and-ssh-in-detail). |
| Nix settings: `nix.enable = false` (Determinate runs the daemon); in `/etc/nix/nix.custom.conf`, `trusted-users = root` (your user too only with `nixTrustedUser`), `min-free = 0`, `keep-outputs`, `keep-derivations`, `max-substitution-jobs`, a bigger download buffer and `fallback = true`; `~/.config/nix/nix.conf` is replaced by a file with no settings | `hosts/common/default.nix`, `hosts/common/home/nix-conf.nix` | Not optional, except `sc.features.nixTrustedUser`. |
| nix-community's cache as a substituter (the project's own cache only where a host names it in `sc.cache.substituters`, which defaults to empty) | `/etc/nix/nix.custom.conf` | `sc.cache.community = [ ];` trusts none. |
| Each launchd job starts through a script named after it, in `~/Library/Application Support/system-config/launchd-jobs` (agents, your own included) and the same folder under `/Library` (root daemons), so that Login Items lists it by name and not as `sh` | `hosts/common/launchd-names.nix`, `hosts/common/home/launchd-names.nix` | Not optional: it changes what a job is called, not what it runs. |
| The time zone from `owner.nix`; the hostname, which is the registry key, so the first switch renames the Mac | `hosts/common/default.nix` | Not optional: set `timeZone` in `owner.nix` and rename the registry key. |
| Core packages: curl, wget, aria2, git, git-lfs, gh, jq, yq, tree, tmux, shellcheck, statix, deadnix, nix-output-monitor and nvd. Core scripts in `~/.local/bin`, which is put on `PATH`. `/etc/system-config/paths.env`. `~/Library` is unhidden. | `hosts/common/packages.nix`, `hosts/common/home/scripts.nix`, `hosts/common/paths-env.nix`, `hosts/common/activation.nix` | Not optional. |
| Five steps of every switch, none behind a toggle (none of them stops a switch when it fails; `scripts/lib/activation-steps.tsv` says what a failure means): as root, the removal of `__pycache__` files a `sudo` run left in your uv tool environments (it deletes caches and never changes an owner); as root, a check of the protected folders the enabled features need that macOS refuses without a dialog (Safari, Messages, Time Machine's preferences), which names the ones it refuses, opens Privacy & Security once, on the first miss, points at `grant-fda`, and says in one line how many other folders it did not open; as you, `restore-secrets` (decrypts `secrets.env.age` with the age key from iCloud and writes `~/.kube/config`; a key that is not there yet is left to `pending`) and `sync-credentials` (restores the local-only credentials this Mac's host declares); and the queued `--sidecars` Drive job, which writes nothing until a viewer is deployed for the account. A switch is also stopped, before anything changes, by a key that exists but does not decrypt. | `hosts/common/activation.nix`, `hosts/common/home/activation.nix` | Not optional. |
| Two root launchd daemons, `<labelPrefix>.nix-housekeeping` (daily Nix garbage collection) and `<labelPrefix>.nix-lowdisk-gc` (a low-disk check every five minutes). Their log and state folders, `/Library/Logs/system-config` and `/var/db/system-config`, exist either way. | `hosts/common/nix-gc.nix` | `sc.features.nixGc = false`. Default on. |
| The modern command-line set: ripgrep, fd, eza, bat, delta, fzf, zoxide, btop | `hosts/common/packages.nix` | `sc.features.modernCli = false`. Default on. |

### Homebrew and your shell files

`~/.zshrc`, `~/.zprofile` and `~/.zshenv` become links to files the flake
writes, and the ones you had are moved to `.bak`. Homebrew's installer keeps
its `PATH` line in `~/.zprofile`, so after the first switch `brew` and what it
installed are not found until you add that line to your settings, in
`hosts/<hostname>/home.nix`:

```nix
programs.zsh.profileExtra = ''
  eval "$(/opt/homebrew/bin/brew shellenv)"
'';
```

Lines of your own for `~/.zshrc` go into `programs.zsh.initContent` the same
way.

### Git and SSH in detail

`~/.config/git/config` gets your name and email from
`owner.nix`, `init.defaultBranch = main`, `pull.rebase = false`, `nvim` as the
editor and, where `modernCli` is on, `delta` as the pager, and `gh` is set to the SSH protocol.
`~/.ssh/config` gets one default block: add keys to the agent and use the
keychain. Neither names a key unless you do: with `sshKey = "~/.ssh/id_ed25519";`
in `owner.nix`, SSH offers that key (`IdentityFile`) and commits are signed
with its public half (`~/.ssh/id_ed25519.pub`); without it SSH keeps its own
default keys and commits are not signed. None of this is a toggle. An existing
`~/.ssh/config`, `~/.config/git/config` or `~/.config/gh/config.yml` is moved
to `.bak` like `~/.zshrc`. **An existing `~/.gitconfig` is left where it is,
and git reads it last, so its values win** over the ones above, your name and
address in `owner.nix` included: move what you want to keep into
`programs.git` in `hosts/<hostname>/home.nix`, and the file away.

The Nix daemon's settings (`/etc/nix/nix.custom.conf`) are the flake's too:
the caches above, a larger download buffer, `fallback = true`. Your user is
not a trusted user of the daemon unless you turn `sc.features.nixTrustedUser`
on, because Nix documents that as equivalent to root access; turn it on only
if a tool you use needs a flake's own `nixConfig` caches honoured.

`nixGc` and `modernCli` are the only toggles on by default. A Mac with no
role module gets just those two, which is the `minimal` preset.
