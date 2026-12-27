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
  ship, and they are the maintainer's own two setups, not defaults to copy
  (see "Adding a machine").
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

## Before you run it

The one-command route below changes more than a flake. This is what it does
to the Mac, taken from the bootstrapper's own code. To remove it again, see
[Undoing it](#undoing-it).

| Question | Answer |
| --- | --- |
| Which Macs | Apple silicon only: on an Intel Mac it stops with "fleet manages Apple Silicon Macs". macOS 27 is what it is built and used on; earlier releases are not tested. |
| The disk | Determinate's installer adds an APFS volume named "Nix Store", writes `nix` into `/etc/synthetic.conf` and adds a mount line to `/etc/fstab`. The bootstrapper runs it with `--no-confirm`, so it does not ask first. Nothing in this repository erases a disk or resizes a volume, but the installer is Determinate's: read its documentation for what the volume does. |
| A restart | Only when `/nix` cannot be created on this boot. Then it asks `Restart now? [Y/n]`, and Return means yes. Yes runs `fdesetup authrestart` when FileVault is on (it asks for your password) and `shutdown -r now` otherwise. Save your work first. The run exits with status 75: run the same command after the restart. |
| Full Disk Access | Unless you set `BOOTSTRAP_PRESET`, `BOOTSTRAP_ENABLE`, `BOOTSTRAP_DISABLE` or `BOOTSTRAP_SKIP_APPS`, it asks `Grant it now? [Y/n]`. Yes (or Return) opens the Full Disk Access pane and waits (30 minutes by default) for you to turn your terminal on; macOS then quits that terminal, window and all: reopen it and run the same command. No goes on without it: the switch still runs, and `pending` later lists the defaults macOS protects. With one of those variables set it does not ask and goes on without it. |
| Rosetta | Asked, because installing it accepts Apple's licence for you. An unattended run skips it unless `BOOTSTRAP_ROSETTA=1`. |
| Homebrew | Not installed, changed or removed: nothing under `scripts/` or `hosts/` installs Homebrew packages or uses nix-darwin's `homebrew` module. An app you installed with it sits in `/Applications` like any other. With `appInstallers` on, an app the manifest does not name is listed at every switch and left alone, unless you set `unmanaged` mode `uninstall` (see "Pick single pieces"). |
| A Nix you already have | The bootstrapper accepts any `nix` already on the Mac and skips Determinate's installer. Nothing checks which Nix it is. The flake expects Determinate's daemon and sets `nix.enable = false`; what happens over another install is not tested. |
| Time and size | The repository records no first-switch time and no total size, and the bootstrapper prints the switch's wall time when it ends. One comment in `hosts/common/cache.nix` records a measurement of 2026-12-05 on the maintainer's Macs: a first switch built about 180 derivations locally, 8.0 GB of them, 7.9 GB of that the Android SDK (only with `androidSdk` on). With `appInstallers` on, the Xcode beta adds about 30 GB. |
| What you get if you just press Return | The `recommended` preset: `claudeCode`, `skillPacks`, `fleet`, `claudeRouter`, `devToolchains`, `modernCli`, `nixGc`, `macosDefaults`, `macosDock`, `macosTrackpad`, `macosScreenshots`, `finderDefaults`, `windowShortcuts`, `terminalProfile`, `networkTuning` and `safariSettings`. It sets Claude Code up but does not install the program (`toolsUpdate` is marked CAUTION, so it is not in the preset). `minimal` is `modernCli` and `nixGc`. |
| `recommended`, in effect | On top of what every Mac gets ([below](#what-every-mac-gets-whatever-you-choose)): macOS preferences change (dark mode, a black wallpaper, the "More Space" display scaling, Power Nap off, no Time Machine prompt for new disks, TextEdit in plain text, a Dock, trackpad and screenshot setup, keyboard shortcuts for window tiling); the widgets placed on the Finder desktop are cleared; a dark Terminal profile becomes the default; Safari's settings change (tabs, Develop menu, remote automation for `safaridriver`) and a weekly launchd agent keeps a per-site user agent current; `networkTuning` installs a boot-time root daemon that sets larger TCP buffers; `fleet` brings four small background launchd agents; and `devToolchains` puts Node, Go, Ruby, Rust, a JDK, Maven and more in the Nix profile (several gigabytes). Each of these is one toggle you can turn off in the chooser or in the choices block. |
| The typed `yes` | A feature marked CAUTION is turned on at the interactive chooser only when you type `yes`. An unattended run (`BOOTSTRAP_PRESET=everything`, or `BOOTSTRAP_ENABLE`) does not ask: it prints the caution and goes on. |
| Try it in a VM first | `scripts/fresh-mac-vm.sh` boots a throwaway macOS guest with `tart` (taken from this flake), downloads Apple's restore image and runs the bootstrapper in it. It needs an Apple-silicon macOS 27 host, takes the identity of a Mac declared in `hosts/registry.nix`, and has one manual step in the guest (a Full Disk Access checkbox). It is the maintainer's proof of the owner route: it tests fleet or a fork, not a flake of your own. |

## A fresh Mac in one command

On a Mac you can afford to reconfigure, in Terminal:

```sh
curl -fsSLo bootstrap.sh https://raw.githubusercontent.com/ayush5harma/fleet/main/scripts/bootstrap.sh
bash bootstrap.sh --init
```

Read the script before the second line: it asks for your password along the
way. That address follows the `main` branch. To run exactly what you read on
another day, put a commit id in place of `main` and name the same commit as
the flake (`BOOTSTRAP_FLEET=github:ayush5harma/fleet/<commit> bash
bootstrap.sh --init`). There are no tagged releases yet.

It installs the Command Line Tools and Determinate Nix (a version-tagged
installer checked against a pinned SHA-256), asks before installing Rosetta,
then runs **fleet-init**: a checklist of every feature fleet has, grouped,
each with its description, its default and what it requires, plus the
presets `minimal`, `recommended` and `everything` and the vendor apps you can
skip. A feature that moves your files or opens access says so, and at the
interactive chooser it is turned on only when you type `yes`. Return at the
chooser takes `recommended`. Your choice is written to a flake of your own in
`~/Github/my-macs` (this Mac in its registry, the choices in
`hosts/<hostname>/default.nix`), locked, and switched once. Beyond what you
chose, a switch does the things listed in
[What every Mac gets, whatever you choose](#what-every-mac-gets-whatever-you-choose).

Unattended, the same run takes its choice from the environment and needs no
terminal. It does not ask for the typed `yes`: the variables you pass are the
confirmation, and the run prints each caution and goes on.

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

**A. A flake of your own, with fleet as an input.** A small folder holds only
your settings: which Macs you have, who you are on them and what you turn on.
It builds them with `fleet.lib.mkFleet`, the same function this flake builds
its own hosts with. The scripts, shared modules and MCP registry stay fleet's,
at the revision your `flake.lock` pins. The one-command path above writes this
folder, the upkeep commands (`nix-switch`, `nix-check`, `tools-update` and
`clone-repos`) work from it, and `bootstrap.sh` runs from the copy each switch
leaves in iCloud Drive.
[Your own settings](#your-own-settings-the-files-you-create) lists every file.

**B. A fork.** For changing fleet's shared modules or scripts themselves. Fork
this repository, then edit `hosts/registry.nix` and `hosts/owner.nix`, which in
the published repository are the examples
[`template/registry.nix`](template/registry.nix) and
[`template/owner.nix`](template/owner.nix) with invented values, and rename or
delete `hosts/example/` (a copy of
[`template/hosts/example/`](template/hosts/example/)). Your clone is the flake
that gets built, and taking fleet's later changes is a merge you do yourself.

[`docs/quickstart.md`](docs/quickstart.md) takes both routes from a fresh Mac
to a first switch, command by command.
[`docs/index.html`](docs/index.html) is the illustrated guide: the architecture,
every toggle you can choose or skip, customisation, the cache and the agents.
It is rendered at <https://ayush5harma.github.io/fleet/>.

## Your own settings: the files you create

A flake is a folder with a `flake.nix` that Nix builds from, and a
`flake.lock` that records the exact version of everything that `flake.nix`
takes in. Yours holds your settings and none of fleet's code. Keep it, in
iCloud Drive or in git, and the same folder rebuilds your Macs later. The lock
pins what Nix builds; vendor apps and the tools kept outside Nix are fetched
at their newest version ([What comes from where](#what-comes-from-where)).

To see the files with your own names in them before you make anything, open
[Start here](https://ayush5harma.github.io/fleet/#start) in the illustrated
guide.

**The short version.** You need an Apple silicon Mac signed in to iCloud, with
Nix installed. This keeps everything in one iCloud folder, `System`, with no
repository of your own:

```sh
C="$HOME/Library/Mobile Documents/com~apple~CloudDocs/System/Config"
nix run github:ayush5harma/fleet#init -- --dir "$C"   # asks what you want, writes your settings
open "$C"                                             # read owner.nix and registry.nix
sudo nix run "$C#darwin-rebuild" -- switch --flake "$C#<hostname>"
```

From then on, edit a file in `System/Config` and run `nix-switch`. Turn on
`sc.features.bootstrapCopy`, and `System/bootstrap.sh` rebuilds any of your
Macs from that folder. The rest of this section is the detail: each file, and
the same thing with a git repository instead.

```
<your folder>/
  flake.nix                            required: takes fleet in and builds your Macs
  flake.lock                           written by Nix; commit it
  registry.nix                         required: your Macs
  owner.nix                            required: what is true of you on all of them
  hosts/<hostname>/default.nix         optional: one Mac's system settings and toggles
  hosts/<hostname>/home.nix            optional: one Mac's user settings
  hosts/<hostname>/app-sources.json    optional: vendor apps for one Mac
  roles/<role>.nix                     optional: toggles for every Mac of one kind
  app-sources.json                     optional: vendor apps for every Mac
  repos.json                           optional: repositories to keep cloned
  secrets.env.age                      optional: your encrypted secrets
```

The folder's name and place are yours. `owner.nix` records the place, and the
commands look for it there: `cloud.config` for a folder in iCloud Drive,
`repoDir` for a git checkout. In a git checkout a flake reads only files git
tracks, so `git add` every new file; a folder in iCloud Drive is read whole.

### 1. Create the folder

Pick one of three ways.

**One command, on a Mac that may not have Nix yet.** `bash bootstrap.sh --init`
([A fresh Mac in one command](#a-fresh-mac-in-one-command)) installs Nix, asks
what you want, writes `~/Github/my-macs`, locks it and switches.

**With Nix installed.** In an empty folder under your home folder:

```sh
mkdir -p ~/Github/my-macs && cd ~/Github/my-macs
nix run github:ayush5harma/fleet#init
```

It writes the same folder, including `owner.nix` and `registry.nix` for this
Mac, runs `git init` and locks the flake. It does not switch.

After either of these, read `owner.nix` and `registry.nix`: the values are
filled in from this account and not verified. In a git checkout `repoUrl` is a placeholder:
replace it, or delete the line ([Keep it somewhere](#5-keep-it-somewhere)).
Then `git commit`, which neither does for you.

**By hand.**

```sh
mkdir -p ~/Github/my-macs && cd ~/Github/my-macs
nix flake init -t github:ayush5harma/fleet
mv hosts/my-mac hosts/<hostname>      # then edit owner.nix and registry.nix
git init -b main && git add -A
nix flake lock && git add flake.lock  # as yourself, so that root does not own the lock
git commit -m "My Macs"               # a new Mac: git first asks for your name and address
```

In a folder the template has already filled, `nix run
github:ayush5harma/fleet#init` treats it as your flake: it adds this Mac to
`registry.nix`, creates `hosts/<hostname>/` and writes your choices there. It
leaves `owner.nix` and the example `my-mac` (its registry entry and
`hosts/my-mac/`) for you to change.

### 2. The files

#### `flake.nix` (required)

The template's file, which you rarely edit. Without its comments:

```nix
{
  inputs.fleet.url = "github:ayush5harma/fleet";

  outputs = { self, fleet, ... }: let
    mine = fleet.lib.mkFleet {
      registry = import ./registry.nix;
      owner = import ./owner.nix;
      registryName = "registry.nix";    # the names an error message uses
      ownerName = "owner.nix";
      hostsDir = ./hosts;
      rolesDir = ./roles;
      appSources = ./app-sources.json;
      reposFile = ./repos.json;         # optional file; fleet's list until you write it
      rev = self.rev or self.dirtyRev or "dirty";
      shortRev = self.shortRev or "dirty";
    };
  in {
    inherit (mine) darwinConfigurations;
    apps = builtins.mapAttrs (system: ours: (fleet.apps.${system} or { }) // ours) mine.apps;
  };
}
```

The `hosts`, `roles` and `app-sources.json` lines can stay when you have no
such file. To move one of fleet's inputs on your own schedule, declare it here
and make fleet follow it:

```nix
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  inputs.fleet.inputs.nixpkgs.follows = "nixpkgs";
```

#### `flake.lock` (written by Nix)

The exact revision of fleet, and of everything fleet pins, that your Macs are
built from. Commit it. `nix flake update`, and so a plain `nix-switch`, moves
it.

#### `registry.nix` (required)

One entry for each Mac. The key is the Mac's hostname (letters, digits and
hyphens); the first switch renames the Mac to it.

```nix
{
  my-mac = {
    role = "mac";                        # a label; roles/mac.nix if you write one
    system = "aarch64-darwin";           # Apple silicon; no other value is accepted
    user = "you";                        # the account's short name (id -un)
    claudeAccount = "you@example.com";   # the Google account for this Mac's data
    personalAccount = "you@example.com"; # optional: your personal Google account
  };
}
```

`claudeAccount` is required even if you use no Drive feature: it is what the
Drive-backed features and the bootstrapper's Google Drive step use.
[Adding a machine](#adding-a-machine) has the rest.

#### `owner.nix` (required)

What is true of you on every Mac. A field it does not know is an error.

```nix
{
  labelPrefix = "com.example.you";   # reverse DNS; prefixes every background job, so keep it
  timeZone    = "Europe/London";     # a name `sudo systemsetup -listtimezones` prints
  repoDir     = "Github/my-macs";    # where this folder is, under your home folder
  repoUrl     = "git@github.com:you/my-macs.git";   # optional: its git remote
  git         = { name = "You"; email = "you@example.com"; };
  # workAccount = "you@employer.example";   # optional: an employer's Google account
  # sshKey      = "~/.ssh/id_ed25519";      # optional: SSH offers it, commits are signed with its .pub
  # cloud       = { system = "System"; bootstrap = "System"; apps = "System/Custom Apps"; config = "System/Config"; };   # optional, below
}
```

**Where fleet keeps its files in iCloud Drive.** fleet uses three folders
there, and `cloud` moves any of them. Each is a path below the iCloud Drive
folder, and a field you leave out keeps its default:

| Field | Default | What lives there |
| --- | --- | --- |
| `cloud.system` | `Documents/[90] System` | The age key, `SSH/`, `Credentials/`, `Certificates/`, `Flake/` (the copy of a folder kept on no git host) and `iOS Setup/`. |
| `cloud.bootstrap` | `Documents/[03] Reference Docs` | `bootstrap.sh`, republished by every switch, and the MDM profile a managed Mac is enrolled with. |
| `cloud.apps` | `Custom Apps` | Installers you hand over through iCloud. Declared as `SC_CUSTOM_APPS_DIR`, so an app entry can say `"path": "$SC_CUSTOM_APPS_DIR/MyTool.dmg"` and follow the folder. |
| `cloud.config` | none | Your settings themselves, when they are plain files in iCloud Drive and not a git checkout. Takes the place of `repoDir` and `repoUrl` ([Keep it somewhere](#5-keep-it-somewhere)). |

To keep all of it in one folder, name the same one each time, as the
commented line above does. The published `bootstrap.sh` carries the first two,
because it runs before your folder is cloned; so after changing them, move the
files, switch once, and use the `bootstrap.sh` that switch published. Filing
never touches these folders, wherever they are.

**Where Claude's folders go in Google Drive.** A Mac that keeps Claude's
conversations, artifacts and hive (its memory, rules and agents) in its own
Google Drive has them as three folders in `[01] Personal`.
`claudeFolder = "[01] Personal/[09] Claude";` in `owner.nix` puts all three in
one folder instead, as `[01] Claude Conversations`, `[02] Artifacts & Reports`
and `[03] Claude Hive`. Move the folders first and switch straight after:
`~/.claude` links into the hive, and the switch points those links at the new
place. A work account's Drive keeps its own layout.

#### `hosts/<hostname>/default.nix` and `home.nix` (optional)

`default.nix` is one Mac's system settings, where its toggles go; `home.nix`
is its user settings. A Mac without them gets fleet's two shared module trees.
A file you write replaces that, so it must import them:

```nix
# hosts/my-mac/default.nix
{ inputs, ... }: {
  imports = [ inputs.self.darwinModules.default ];   # inputs.self is fleet

  sc.features = {
    claudeCode = true;
    bootstrapCopy = true;   # keep bootstrap.sh in iCloud for the next fresh Mac
  };
}
```

```nix
# hosts/my-mac/home.nix
{ inputs, pkgs, ... }: {
  imports = [ inputs.self.homeModules.default ];
  home.packages = [ pkgs.hello ];   # any Home Manager option
}
```

The toggles are listed under [Roles and toggles](#roles-and-toggles).

#### `hosts/<hostname>/app-sources.json` (optional)

Vendor apps, outside nixpkgs, for this Mac alone. A key is the file name. Apps
are installed only with `sc.features.appInstallers = true`.

```json
{
  "apps": {
    "Example.dmg": {
      "resolver": "direct",
      "url": "https://example.com/Example.dmg",
      "produces": ["Example.app"],
      "team_id": "ABCDE12345"
    }
  }
}
```

An entry must say how it is trusted: `team_id` (the vendor's Apple Team ID),
`sha256`, or `"trust": "github-digest"`. The other fields are described at the
top of [`app-sources.json`](app-sources.json).

#### `roles/<role>.nix` (optional)

Defaults for every Mac whose `role` is that label. A Mac's own file overrides
them: a feature `fleet-init` wrote there as `true` or `false` stays that way
whatever the role says, and one it does not name is the role's to decide. A file named after one of fleet's roles (`personal`, `work`) replaces
that role.

```nix
# roles/mac.nix
{ lib, ... }: {
  sc.features = {
    claudeCode = lib.mkDefault true;
    devToolchains = lib.mkDefault true;
  };
}
```

#### `app-sources.json` (optional)

Vendor apps for every Mac, added to the list fleet ships. Here a key is
`common/<file name>`; a key fleet already has changes the fields you give. To
leave out an app of fleet's, use `sc.apps.skip = [ "Zoom" ];`.

```json
{
  "apps": {
    "common/Example.dmg": {
      "resolver": "direct",
      "url": "https://example.com/Example.dmg",
      "produces": ["Example.app"],
      "team_id": "ABCDE12345"
    }
  }
}
```

#### `repos.json` (optional)

The repositories `clone-repos` keeps cloned under `~/Github`: folder name to
clone address, grouped by `common` (every Mac), a role label or a hostname.
Without this file fleet's own [`repos.json`](repos.json) is read, which holds
an example. Do not list this folder in it.

```json
{
  "repos": {
    "common": { "notes": "git@github.com:you/notes.git" },
    "my-mac": { "site": "https://github.com/you/site.git" }
  }
}
```

The starter's `flake.nix` already names it (`reposFile = ./repos.json;`), so
`clone-repos` and the modules read the same list.
[`template/repos.json`](template/repos.json) shows the two optional keys,
`sides` and `cloneEveryScope`.

#### `secrets.env.age` (optional)

API tokens and other credentials, encrypted to an age key kept in iCloud Drive
and never in the folder. After the first switch, on one Mac only:

```sh
secrets-init      # makes the key and the encrypted file
secrets-edit      # fill in what you use
git add secrets.env.age && git commit -m "Add encrypted secrets"
```

[`docs/secrets.md`](docs/secrets.md) has the rest.

### 3. Check it, then switch the first time

```sh
cd ~/Github/my-macs
nix eval .#darwinConfigurations.<hostname>.system.drvPath   # an error names the file and the field
sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
```

The first line builds nothing. The second changes the Mac: read
[Before you run it](#before-you-run-it) and
[What every Mac gets, whatever you choose](#what-every-mac-gets-whatever-you-choose)
first. `bootstrap.sh --init` has already done this step.

### 4. Every later change

Edit, `git add` any new file, then:

```sh
nix-check                 # every Mac in the registry still evaluates
nix-switch --no-update    # build and activate exactly what flake.lock pins
git commit -am "What changed and why"
nix-switch                # later: also move fleet and the rest to their newest versions
```

If `nix-switch` in your folder stops because a file under `scripts/` is
missing, this Mac runs an older fleet: `nix flake update fleet`, then switch
once with the `darwin-rebuild` line above.

### 5. Keep it somewhere

The folder has to outlive the Mac. Choose one.

**A folder in iCloud Drive.** The settings are plain files there, and every
Mac you sign in to iCloud builds from the same ones: no repository, no copy on
any Mac. `cloud.config` in `owner.nix` names the folder, and `repoDir` and
`repoUrl` go away. `init -- --dir` writes this for you when the folder is
in iCloud Drive. To move an existing checkout, copy its files there without
`.git`, change `owner.nix`, and in that folder run
`nix-switch --this-checkout --no-update`.

- `nix-switch` updates `flake.lock` in place, so the other Mac builds the same
  versions once iCloud has synced. It asks iCloud for any file that is not on
  the Mac before it builds.
- There is no history. `sudo darwin-rebuild --rollback` still undoes a switch,
  and `sc.features.backups` keeps dated copies of the folder. If you want to
  see who changed what, use git.
- Nix copies the folder whole into its store, which every account on the Mac
  can read. Keep only settings in it: fleet refuses a `cloud.config`
  that holds the folder with the age key. `secrets.env.age` is encrypted and
  belongs in it, and then the key and the encrypted file are in one cloud
  account. If you do not accept that, use a git remote.

**A git remote** (a private repository on any git host). Name it in
`repoUrl`, and push. If the address is an SSH one, keep a key it accepts in
`Documents/[90] System/SSH/` in iCloud Drive, where a fresh Mac looks for it.

**A git checkout with no git host.** Leave `repoUrl` out, turn on both toggles in
`hosts/<hostname>/default.nix` (or a role), commit and run `nix-switch`:

```nix
  sc.features.bootstrapCopy = true;   # publishes bootstrap.sh
  sc.features.flakeBundle = true;     # publishes this folder
```

Every `nix-switch` then publishes the last commit into
`Documents/[90] System/Flake/` in iCloud Drive, the folder fleet keeps for
itself there: `my-macs.bundle`, one git bundle that a fresh Mac clones and
another Mac fetches, and `my-macs/`, a readable snapshot of the same commit
(edits there are overwritten). Only
committed work is published, and `pending` says when the copy is behind or the
folder has uncommitted changes. `flake-publish` does the same by hand; it does
not overwrite a copy that holds commits this folder lacks, and says how to take
them. The first switch made with `darwin-rebuild` or
`--init` does not publish the bundle, so run `nix-switch` once before you rely
on it.

One branch is published: the one checked out, in the folder `repoDir` names,
the first time. While another is checked out the copy is left as it is, and
`flake-publish --force` replaces it with that branch. A
folder that was not cloned from the bundle has no `origin`, so it does not
fetch what another Mac published: there `flake-publish` leaves the newer copy
alone and prints the `git pull --rebase` command that takes it.

The bundle holds everything you committed, including `secrets.env.age` if you
have one, and the age key that opens it is also in iCloud Drive. A folder kept
this way has the key and the encrypted file in the same cloud account. If you
do not accept that, use a private git remote in `repoUrl` and leave
`flakeBundle` off.

### 6. Get it back on a fresh or erased Mac

With `bootstrapCopy` on, every switch leaves a copy of `bootstrap.sh` in
iCloud Drive that knows your registry. Sign the Mac in to iCloud, then:

```sh
bash "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Documents/[03] Reference Docs/bootstrap.sh"
```

With `cloud.bootstrap = "System"` it is `System/bootstrap.sh`. The account's short name must equal `user` in the registry, and with this
copy on, every Mac in one registry must share that name. The script asks which
of your Macs this is when the name does not match, installs Nix, takes your
settings from the iCloud folder `cloud.config` names, or clones them from
`repoUrl` (or from the bundle in `[90] System/Flake/`, when there
is no remote or the clone fails), and switches. A clone from the bundle needs no SSH key, and
its `origin` is the bundle. Run the same copy later with `--status`, `--auths`
or `--switch`. It also asks for Full Disk Access and waits for
Google Drive to be signed in with the accounts that Mac declares
(`BOOTSTRAP_DRIVE_WAIT=0` skips that wait).
[The quickstart](docs/quickstart.md) lists what else it needs.

Without that copy, install Determinate Nix, clone the folder to the place
`repoDir` names (from your remote, or `git clone <name>.bundle`), and run the
first-switch line of step 3 in it.

## Layout

Every entry at the root of the repository, and when you would touch it. With a
flake of your own you edit [your files](#your-own-settings-the-files-you-create),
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
| `helpers/`, `overlays/` | The small C and Objective-C programs the flake builds (a TCC "disclaim" launcher, a Keychain writer, an audio router, display scaling and the Apple Watch PAM module) and the nixpkgs overlay that builds them. | You change one of those programs. Otherwise safe to ignore. |
| `checks/` | Helpers behind `nix flake check`: the MCP registry's schema and the check that every deployed script finds its libraries. | You add a flake check. |
| `template/` | The starter flake (`template/starter/`) and the example registry, owner and host files. | You change what a new user starts from. |
| `test/` | Offline test suites, one folder per area. Most folders have a `run-all.sh`; a few hold single scripts, which [CONTRIBUTING.md](CONTRIBUTING.md) and the CI workflow name. | You change a script ([CONTRIBUTING.md](CONTRIBUTING.md) says which suite). |
| `docs/` | The quickstart and secrets guides, and `index.html`, the illustrated guide. | You read them, or a change alters documented behaviour. |
| `.github/` | The CI workflows (`ci.yml`, `cache.yml` and `starter-e2e.yml`), the issue templates and the pull request template. | You want CI on a fork, or change what an issue or a pull request asks for. |
| `CLAUDE.md`, `AGENTS.md`, `.claude/settings.json` | Instructions and permission rules for a coding agent working in this repository. | You use Claude Code, Codex or agy on a fork. Safe to ignore otherwise. |
| `repos.json` | The repositories `clone-repos` keeps checked out on a Mac; the published file is the example from `template/repos.json`. | You want it to clone your own (a fork edits this file; a flake of your own writes its own). |
| `secrets.env.example` | The template of the encrypted secrets file that `secrets-init` creates. | You set up secrets ([docs/secrets.md](docs/secrets.md)). |
| `public-tree.json`, `public-tree.baseline` | Not in this repository. A fork that keeps private files beside fleet's writes them: which paths are private, and words that identify its owner. `scripts/public-tree-check.sh` reads them ([CONTRIBUTING.md](CONTRIBUTING.md), "The leak check"). | You keep a private fork and send changes back. |
| `README.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `LICENSE`, `.gitignore` | This file, how to contribute, how to behave, how to report a problem, the licence, and git's ignore list. | You send a change or report a problem. |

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
| `sc.features.nixTrustedUser` | Your user as a trusted user of the Nix daemon. Root-equivalent, so off unless a tool you use needs it; the shipped `work` role turns it on. |
| `sc.features.tailscale` | nixpkgs' `tailscaled` as a root daemon, so a phone reaches the Mac on a fixed tailnet address. |
| `sc.features.remoteShell` | Remote Login asserted on and hardened to keys only, plus the firewall allowance Mosh needs, and the tmux server started at login so a phone session finds Claude Code signed in. Both shipped roles turn it on. |
| `sc.features.sudoTouchId` | Manage sudo's PAM stack: Touch ID and `pam_reattach` through `/etc/pam.d/sudo_local`, with a load check at every switch. Off by default; both shipped roles turn it on. |
| `sc.features.watchIdSudo` | Apple Watch as the first `sudo` authenticator, before Touch ID and the password. Requires `sudoTouchId`; both shipped roles turn both on. |
| `sc.features.terminalProfile` | A dark Terminal.app profile ("Warp Dark") set as the default, with the JetBrains Mono Nerd Font it renders in, and Option sent as Meta. In the `recommended` preset. |
| `sc.features.terminalTmux` | A new Terminal.app window opens into tmux, with the Option-key splits and pane keys (see "Terminal and tmux" below); a Claude Code session in a pane answers to the one "Claude Code" privacy entry. Its keys need Option as Meta, so it wants `terminalProfile` or your own profile set that way (the build warns otherwise). In the `everything` preset and both shipped roles, not in `recommended`: inside a pane a command you type answers to tmux for macOS privacy, not to Terminal, so a `nix-switch` typed there runs without Terminal's Full Disk Access (detach with prefix then `d` for a plain shell that has it). |
| `sc.features.claudeCode` | Claude Code set up: the settings floor, hooks, status line, the second identity, shared agents and rules, the session helpers. |
| `sc.features.fleet` | The `fleet` routing, quota, ledger and memory wiring (sets `sc.fleet.enable`). |
| `sc.agy.accounts` | The agy accounts of this Mac, one `agy-<name>` alias each. |
| `sc.claude.*` | Claude Code's conversation archive mode, footer links and artifacts layout. |
| `sc.filing.*` | Expiry and apply switches for the Downloads and QuickShare sweeps, and `exempt`: folders of your own that filing leaves alone. |
| `sc.network.*` | TCP buffer and DNS settings. |
| `sc.resilience.destination` | Where the weekly resilience snapshot lands (`icloud` or `drive`). |
| `sc.credentials.*` | Local-only credential files kept inside the encrypted secrets file (see [secrets](docs/secrets.md)). |
| `sc.mcp.registryLayers` | Extra MCP registry files folded over `mcp-registry.json` for a role or a Mac. |
| `sc.installerRefreshHour` | The hour (default 4) of the weekly, Saturday installer pre-fetch. |

## Adding a machine

A Mac is one entry in `hosts/registry.nix`, or in a flake of your own in its
`registry.nix`. The
bootstrapper refuses a Mac the registry does not declare, so the entry comes
first, from a Mac that already runs the flake.

1. Add the entry. The key is the new Mac's hostname (letters, digits and
   hyphens); the first switch renames the Mac to it.

   ```nix
   NewMac = {
     role = "mac";                         # a label of your own; with no role file of that name the Mac gets the minimal base
     system = "aarch64-darwin";
     user = "you";                         # the admin account's short name, the same on every host
     claudeAccount = "you@example.com";    # the Google account that owns this Mac's hive, archive and artifacts
     personalAccount = "you@example.com";  # your personal Google account, named on every host
   };
   ```

   `personalAccount`, and the owner file's `workAccount`, may be left out: a
   Mac with no such account gets no Drive path for it and nothing that needs
   one. A host that wants a locale other than the system's sets
   `sc.locale.lang` (unset by default; `en_US.UTF-8` where `remoteShell` is on), and a flake built on `mkFleet` names
   its own repository list with `reposFile`.

   The example uses `mac`, the label the starter uses, because the two roles
   that ship are the maintainer's own choices, not defaults. `personal` turns
   on 48 toggles and `work` 44, beyond the two that are on by default
   (`modernCli` and `nixGc`). Both turn on remote login over SSH
   (`remoteShell`), a passwordless sudo grant for a Claude Code session after
   one administrator dialog (`claudeSudoSession`), tool calls approved without
   a prompt (`claudeAutoApprove`), Touch ID and the Apple Watch for sudo
   (`sudoTouchId`, `watchIdSudo`),
   and the clean-ups that delete files (`migrations`, `diskCleanup`);
   `personal` adds, among others, `messagesBackup`, `icloudMirror`,
   `icloudFiling` and `tailscale`. Of the 24 toggles `fleet-init` marks
   CAUTION (`antigravityCli`, `appInstallers`, `backups`, `claudeAutoApprove`,
   `claudeHive`, `claudeSudoSession`, `diskCleanup`, `downloadsSweep`,
   `filing`, `icloudFiling`, `icloudMirror`, `mcpConfigs`, `messagesBackup`,
   `migrations`, `nixTrustedUser`, `remoteShell`, `safariAutomation`,
   `safariBridge`, `sshKeySync`, `sudoTouchId`, `tailscale`, `toolsUpdate`,
   `watchIdSudo`,
   `wblock`), `personal` turns on 23 (all but `nixTrustedUser`) and `work`
   19 (not `antigravityCli`, `icloudFiling`, `icloudMirror`,
   `messagesBackup` or `tailscale`). Read the role file before you give a Mac
   its label. A host that takes a shipped role as it stands gets a build
   warning that names the role and what it turns on, until its own module
   sets `sc.acceptShippedRole = true;`.

   `nix flake check` names a missing, unknown or malformed field.

   Every host in one registry must share one `user` unless the published
   bootstrap copy is off: the copy checks a single short name before it knows
   the host, so a registry with different users fails to evaluate until each
   host sets `sc.features.bootstrapCopy = false` (both shipped roles turn it
   on).
2. Optional: `hosts/<name>/default.nix` and `home.nix` for what only this Mac
   needs, and a role file for a label of your own. `git add` every new file: in
   a git checkout a flake reads tracked files only, and an untracked role module
   is silently not applied.

   | | A flake of your own | A fork |
   | --- | --- | --- |
   | `default.nix` imports | `inputs.self.darwinModules.default` | `../common/default.nix` |
   | `home.nix` imports | `inputs.self.homeModules.default` | `../common/home.nix` |
   | Role file | `roles/<label>.nix` | `hosts/roles/<label>.nix` |
   | To copy from | [`template/starter/hosts/my-mac/`](template/starter/hosts/my-mac/) | [`template/hosts/example/`](template/hosts/example/) |
3. Optional: apps for this Mac alone in `hosts/<name>/app-sources.json`
   (`{"apps": {"<File>": {...}}}`, the same entry format as the root
   `app-sources.json`).
4. In a flake of your own there is no host block to paste. Set
   `sc.features.bootstrapCopy = true;` on a Mac you already have (the
   recommended set leaves it off), commit if the folder is a git checkout, and
   run `nix-switch` there: that publishes the bootstrapper with the new Mac in
   its list. Run that copy on the new Mac
   ([Get it back](#6-get-it-back-on-a-fresh-or-erased-mac)). Without
   `bootstrapCopy`, install Nix on the new Mac, bring the folder there and run
   `sudo nix run .#darwin-rebuild -- switch --flake .#<name>` in it.

   In a fork, run
   `nix flake check`. Its `bootstrap-block` check fails until the host
   block in `scripts/bootstrap.sh` matches the registry, and prints the lines
   to paste between the `# BEGIN host registry` and `# END host registry`
   markers. Commit, push, and `nix-switch` on a configured Mac: that switch
   republishes the bootstrapper with the new host in its list
   (`nix build .#bootstrap` shows the same file).
5. On a fork's new Mac, follow the fork route of the
   [quickstart](docs/quickstart.md) and type the new host's name when asked.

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
the [docs page](docs/index.html) say what each keeps and removes.

### What comes from where

| Source | Installed by | Examples |
| --- | --- | --- |
| `flake.nix`, host and home modules | The switch | Packages, macOS defaults, launchd agents, generated settings |
| `flake.lock` inputs | Nix build, then a writable copy for apps | Small menu-bar apps and the Safari extension, built from their own repositories |
| `app-sources.json`, and `hosts/<name>/app-sources.json` | The installer refresh on every switch | GUI apps and Xcode; only changed builds are installed |
| `scripts/tools-update.sh` | Every plain switch | Claude Code, Codex, agy, gcloud, the AWS CLI and other tools kept outside Nix. It also moves uv's managed Python 3.13 to its newest patch release (with `cloudClis` or `devToolchains` on), and uv-managed environments of 3.13 move with it |
| `secrets.env.age` and the age key | Activation and the secrets helpers | API tokens, kubeconfig, MCP credentials |

A new script referenced by the flake must be staged with `git add` before
building: a git flake copies tracked files only.

## Undoing it

This repository has no uninstaller and no test of one. What follows is read
from the code: the commands that exist, and a list of what a switch puts on
the Mac, so that you can check what is left.

**Before the first switch**, keep a copy of the preferences it will change.
macOS preferences are written, not layered: nothing below brings an old value
back by itself.

```sh
mkdir -p ~/Desktop/before-fleet && cd ~/Desktop/before-fleet
for d in com.apple.dock com.apple.finder com.apple.Safari com.apple.screencapture NSGlobalDomain; do
  defaults export "$d" "$d.plist"      # put one back with: defaults import <domain> <file>
done
```

Safari's needs Full Disk Access for the terminal. Time Machine, or any other
backup you trust, covers the rest.

### Roll back one switch

```sh
sudo darwin-rebuild --list-generations
sudo darwin-rebuild --rollback                # back to the previous generation
sudo darwin-rebuild --switch-generation <N>
```

Rolling back the system also restores that generation's Home Manager files.
Tools installed outside Nix and vendor apps are not part of a generation and
stay where they are. Daily upkeep keeps the two newest system generations, so
a rollback reaches one switch back. The `nix-gc` alias is
`sudo -H nix-collect-garbage -d`, which deletes every old generation, the two
newest included: after it there is nothing to roll back to. A failed build changes nothing: fix the error and run the same command.
For a lasting change, revert the commit in your own flake and switch again.

### Turn one piece off

Set its toggle to `false` in `hosts/<hostname>/default.nix` (or run
`fleet-init` again, which rewrites only its own marked block) and switch. The
module stops acting at the next switch. It does not take back what it already
wrote. Each toggle's description in
[`hosts/common/sc.nix`](hosts/common/sc.nix) says what it does when off.
Six of them, read from the modules and not run:

| Toggle | What stays after you turn it off |
| --- | --- |
| `appInstallers` | The switch installs no app and leaves `/Applications` alone, so the apps already installed stay. `sc.apps.skip` is the same for one app: a skipped app is never uninstalled. |
| `toolsUpdate` | Nothing is installed outside Nix any more. What it installed before (Claude Code, tools in `~/.local/bin`) stays, no longer updated. |
| `claudeCode` | Nothing of Claude Code is installed or configured any more. The `~/.claude/settings.json` the switch merged is a plain file, and the agents and rules it copied stay in `~/.claude`. |
| `mcpConfigs` | The switch skips its MCP step, so the config files it wrote stay in place. |
| `migrations` | Stops the one-time clean-ups. The files they already deleted are gone. |
| `macosDefaults`, `macosDock`, `macosTrackpad`, `macosScreenshots`, `safariSettings`, `terminalProfile` | Every preference stays as the last switch wrote it: the Dock's behaviour, Finder's views, dark mode, the black wallpaper, the display scaling, the keyboard and trackpad, Safari's settings. Change them in System Settings, or import the copy you made before the first switch. The same holds after a rollback, and after removing everything. |
| `terminalTmux` | The saved pane text stays in `~/.local/state/system-config/tmux-windows`, and nothing deletes it any more. Delete the folder. |

The things in
[What every Mac gets, whatever you choose](#what-every-mac-gets-whatever-you-choose)
have no toggle.

### Remove the whole thing

1. If `sc.features.remoteShell` was on, turn Remote Login off first: set it to
   `false` and switch once, or turn Remote Login off in System Settings >
   General > Sharing. The key-only sshd drop-in goes with the configuration,
   but only a switch with the toggle off turns sshd itself off, so without
   this step sshd stays on with Apple's defaults, password logins included.
2. Take back what you want from the files a switch moved aside: Home
   Manager's `<name>.bak` beside each file it took over (for example
   `~/.zshrc.bak`), and the `<file>.pre-switch.<epoch>` copies that
   `scripts/etc-preflight.sh` makes of `/etc` files nix-darwin would refuse
   to replace (it keeps three per file).
3. Look at `/etc/pam.d/sudo_local`. Where `sudoTouchId` is on a switch
   writes it, and it names modules
   in `/nix/store`. When a module cannot load, every `sudo` fails with
   "unable to initialize PAM". If the file is still there after nix-darwin is
   gone, remove it with the administrator dialog, which does not go through
   sudo (the line is in the comment at the top of `hosts/common/sudo.nix`):
   `osascript -e 'do shell script "/bin/rm -f /etc/pam.d/sudo_local" with administrator privileges'`.
4. Uninstall nix-darwin, then uninstall Determinate Nix, each with its own
   uninstaller (the nix-darwin README and the Determinate documentation
   describe them). This repository names neither command.
5. Delete what neither tool knows about:
   - the launchd jobs the flake declared, named `<labelPrefix>.<name>` after
     `labelPrefix` in your `owner.nix`: root daemons in
     `/Library/LaunchDaemons` and agents in `~/Library/LaunchAgents`
     (`launchctl list` shows the loaded ones);
   - `/etc/system-config`, `/var/db/system-config`, `/var/db/nix-app-installer`
     and `/Library/Logs/system-config`;
   - in your home folder, `~/.cache/system-config`, `~/.config/system-config`,
     `~/.local/state/system-config`, `~/.local/state/nix-app-installer` and
     the programs in `~/.local/bin`
     (Home Manager and `tools-update` both put files there);
   - the "Claude Code" entries in System Settings > Privacy & Security (Full
     Disk Access, Accessibility, Screen & System Audio Recording), with the
     pane's "-" button, and `~/.local/share/claude/bundles` if you turned on
     the per-version bundles experiment;
   - the vendor apps in `/Applications` that the app installer put there;
     neither uninstaller touches them;
   - what Determinate's installer wrote, if its uninstaller leaves it: the
     "Nix Store" APFS volume, the `nix` line in `/etc/synthetic.conf` and the
     mount line in `/etc/fstab`.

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
| Log out, restart, shut down | Ends; rebuilt when Terminal restores its window (below) | Ends; rebuilt when Terminal restores its window (below) |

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

A grant given to "Claude Code" carries to later versions, but a session that
was already running when Claude Code updated itself can lose its grants; until
that is solved, restart it. Running each version from a bundle of its own is an
experiment meant to fix this, and it is off by default: on macOS 27.4
(2026-12-23) such a bundle had worked, and 74 minutes after it was built, with
Claude Code updated in between, macOS killed it and showed a "damaged, move to
Trash" dialog. The cause is not established. `touch
~/.config/system-config/claude-bundles` turns the experiment on at that risk,
and `~/.config/system-config/no-claude-bundles` wins over it.

### What comes back after a restart

Terminal still decides which windows come back (macOS's window restoration),
and each restored window gets its own panes back. Terminal hands a restored
window the `TERM_SESSION_ID` it had before. The window's session is tagged with
that id, a launchd agent (`tmux-snapshot save`) writes each tagged session down
once a minute, and the shell hook rebuilds it (`tmux-snapshot restore`) before
it would make a new session.

- **Comes back:** the tmux windows, their splits and names, zoom, the active
  pane, each pane's directory and its last 2000 lines of text, then one line
  saying when that text was taken and what was running. For Claude Code that is
  `claude --resume <id>` where its session registry names the conversation, and
  the command line that ran where it does not. A session you renamed gets its
  name back when the name is free, and a restored pane ends in your
  `default-command` when your tmux has one.
- **Does not come back:** running programs. Nothing is started again, and what
  changed in the last minute before the restart can be missing.
- **Only Terminal windows' sessions.** A session you made yourself
  (`tmux new -s NAME`, `claude-session`) is not saved.
- **`main`** is saved as the session of the window that made it: close that
  window for good and no other window rebuilds it. If another window makes
  `main` first after a restart, the restored one comes back under a number.
  It still outlives its window, but the name is lost (`tmux rename-session`
  puts it back once the other has ended).
- **A window that does not get its snapshot** (reopened while its session is
  still alive, the opt-out file in place, or a rebuild that failed) gets a new
  session, and that session is not saved until its window is reopened, so the
  snapshot stays as it was. A failed rebuild says so in the pane and names the
  folder.
- **The text is on disk**, under
  `~/.local/state/system-config/tmux-windows`, readable by you only, with
  whatever was printed in a pane in it. The every-minute job deletes a snapshot
  14 days after its last save, so this needs the toggle on: **turning
  `terminalTmux` off leaves the folder**, delete it yourself. A long shutdown
  does not cost you what was open: when the job runs again after a gap (the Mac
  off, asleep or logged out), whatever it saved on its last run starts its 14
  days again. A window closed before then ages by the calendar.
  `touch ~/.config/system-config/no-tmux-restore` stops saving and restoring;
  old snapshots are still deleted.
- **The job sees** `xdg.stateHome` and `xdg.configHome` as Home Manager sets
  them. It does not see what only your shell exports: with a `TMUX_TMPDIR` set
  there, it finds no tmux server and saves nothing.

### Pick single pieces

Each piece below works alone. Turn on only what it needs in your own flake
(`fleet-init` writes the same toggles). Notes on the last two columns follow
the table.

| Piece | Toggles to set | What else must be on | What rides along that you might not expect | Your own flake or a fork |
| --- | --- | --- | --- | --- |
| Terminal into tmux, with the split keys | `terminalTmux`, `terminalProfile` | Nothing else. `terminalProfile` also sets Option as Meta, which the tmux pane keys need; without it, set that in your own Terminal profile. | `terminalProfile` makes the dark "Warp Dark" profile the Terminal default and installs the JetBrains Mono Nerd Font. For macOS privacy a command typed in a pane answers to tmux, not Terminal, so a `nix-switch` typed there runs without Terminal's Full Disk Access (see the section above). `touch ~/.config/system-config/no-terminal-tmux` turns it off on one Mac without a switch. | Your own flake |
| App installer | `appInstallers` | Nothing else. The switch offers the Xcode Apple sign-in, and the App Store entry needs an App Store sign-in; `pending` names either while it is missing. | Your `app-sources.json` is added to the shipped apps, not instead of them (note 1). It installs as root, and an app that leaves the manifest goes to the Trash. A weekly `installer-refresh` agent pre-fetches the same set. | Your own flake: `app-sources.json` at its root, `hosts/<name>/app-sources.json` for one Mac |
| Claude Code, with one macOS privacy identity across versions | `claudeCode`, `claudeRouter`; `toolsUpdate` for the program itself | Nothing else. Without `toolsUpdate`, install Claude Code yourself: `pending` says so while it is missing. `fleet` is optional. | The settings floor, a second profile directory and the agents and rules it copies (note 2). In a tmux pane, a session started by the launchers answers to the one "Claude Code" entry in System Settings (see "Terminal and tmux"). | Your own flake works; changing the floor needs a fork, because the base files are fleet's |
| MCP registry | `mcpConfigs` | Nothing. Codex and agy get files only with `codexCli` or `antigravityCli`. | The generator owns the agent CLIs' MCP files and rewrites them at every switch (note 3). | Your own flake can add servers with `sc.mcp.registryLayers`; the shipped registry is fleet's |
| Per-session MCP routing | `claudeCode`, `claudeRouter`, `fleet`, `mcpConfigs` | `mcpConfigs` supplies the generated catalogs the routing narrows. Without it the launcher never narrows: a session starts with whatever you configured. | `fleet` brings its command and four launchd agents (`fleet-quota`, `fleet-spare`, `fleet-inventory`, `fleet-rank`). | Your own flake |

1. **The app list.** The shipped `app-sources.json` holds ten apps: `Gemini`,
   `GoogleDrive`, `NetBird`, `Zoom`, `ClaudeDuet`, `IINA`, `JumpDesktopConnect`,
   `TablePro`, `AppleConfigurator` and `Xcode_27_beta`. Your own file layers over it and
   can add an app, change a field or, with `null`, remove one. To skip a
   shipped app by name, set `sc.apps.skip = [ "Zoom" ];` (the file stem, the
   file name or the full key): a skipped app is never fetched, installed,
   updated or uninstalled, and a copy already on the Mac is left alone. An app
   in `/Applications` that the flake did not install is only reported at every
   switch, by default. Set `"mode": "uninstall"` under `unmanaged.<hostname>`
   in `hosts/<hostname>/app-sources.json` and it is moved to the Trash, with
   its library state beside it, instead; that waits 24 hours after the first
   report, and it skips Apple's apps, App Store and Jamf installs, iOS apps
   and anything in the `leave` list. The Xcode beta is about 30 GB installed.
   The switch does not run Xcode's licence acceptance or first-launch tasks as
   root (root never executes anything from a bundle an administrator can
   replace): when they are not done it prints the one line to run yourself,
   `sudo xcode-select -s <Xcode.app>/Contents/Developer && sudo xcodebuild
   -license accept && sudo xcodebuild -runFirstLaunch`.
2. **What `claudeCode` writes.** The settings floor, merged into
   `~/.claude/settings.json` from `claude-settings.base.json`: 96 deny rules
   and 15 hook commands in 7 events (counted from the file). One of them, `claude-guard`, refuses a Bash command that names a credential store (`~/.aws/credentials`, an SSH private key, `~/.netrc` and the like), even in passing; it is a string match, not a sandbox ([SECURITY.md](SECURITY.md)). A key the floor
   names is reset by the next switch, so change it in the base file. The
   rules in `claude-rules/` and `agent-rules/` are copied into
   `~/.claude/rules` when that folder exists, and the agents into
   `~/.claude/agents`; otherwise the switch warns and copies nothing. A second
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
| A git configuration (your name and email from `owner.nix`; delta as pager where `modernCli` is on) and an `~/.ssh/config` | `hosts/common/home/git.nix`, `hosts/common/home/ssh.nix` | See their rows in the table. |
| Nix settings: `nix.enable = false` (Determinate runs the daemon); in `/etc/nix/nix.custom.conf`, `trusted-users = root` (your user too only with `nixTrustedUser`), `min-free = 0`, `keep-outputs`, `keep-derivations`, `max-substitution-jobs`, a bigger download buffer and `fallback = true`; `~/.config/nix/nix.conf` is replaced by a file with no settings | `hosts/common/default.nix`, `hosts/common/home/nix-conf.nix` | Not optional, except `sc.features.nixTrustedUser`. |
| nix-community's cache as a substituter (the project's own cache only where a host names it in `sc.cache.substituters`, which defaults to empty) | `/etc/nix/nix.custom.conf` | `sc.cache.community = [ ];` trusts none. |
| The time zone from `owner.nix`; the hostname, which is the registry key, so the first switch renames the Mac | `hosts/common/default.nix` | Not optional: set `timeZone` in `owner.nix` and rename the registry key. |
| Core packages: curl, wget, aria2, git, git-lfs, gh, jq, yq, tree, tmux, shellcheck, statix, deadnix, nix-output-monitor and nvd. Core scripts in `~/.local/bin`, which is put on `PATH`. `/etc/system-config/paths.env`. `~/Library` is unhidden. | `hosts/common/packages.nix`, `hosts/common/home/scripts.nix`, `hosts/common/paths-env.nix`, `hosts/common/activation.nix` | Not optional. |
| Five steps of every switch, none behind a toggle (none of them stops a switch when it fails; `scripts/lib/activation-steps.tsv` says what a failure means): as root, the removal of `__pycache__` files a `sudo` run left in your uv tool environments (it deletes caches and never changes an owner); as root, a Full Disk Access check, which opens that System Settings pane once, on the first miss, and points at `grant-fda`; as you, `restore-secrets` (decrypts `secrets.env.age` with the age key from iCloud and writes `~/.kube/config`; a key that is not there yet is left to `pending`) and `sync-credentials` (restores the local-only credentials this Mac's host declares); and the queued `--sidecars` Drive job, which writes nothing until a viewer is deployed for the account. A switch is also stopped, before anything changes, by a key that exists but does not decrypt. | `hosts/common/activation.nix`, `hosts/common/home/activation.nix` | Not optional. |
| Two root launchd daemons, `<labelPrefix>.nix-housekeeping` (daily Nix garbage collection) and `<labelPrefix>.nix-lowdisk-gc` (a low-disk check every five minutes). Their log and state folders, `/Library/Logs/system-config` and `/var/db/system-config`, exist either way. | `hosts/common/nix-gc.nix` | `sc.features.nixGc = false`. Default on. |
| The modern command-line set: ripgrep, fd, eza, bat, delta, fzf, zoxide, btop | `hosts/common/packages.nix` | `sc.features.modernCli = false`. Default on. |

Git and SSH in detail. `~/.gitconfig` gets your name and email from
`owner.nix`, `init.defaultBranch = main`, `pull.rebase = false`, `nvim` as the
editor and, where `modernCli` is on, `delta` as the pager, and `gh` is set to the SSH protocol.
`~/.ssh/config` gets one default block: add keys to the agent and use the
keychain. Neither names a key unless you do: with `sshKey = "~/.ssh/id_ed25519";`
in `owner.nix`, SSH offers that key (`IdentityFile`) and commits are signed
with its public half (`~/.ssh/id_ed25519.pub`); without it SSH keeps its own
default keys and commits are not signed. None of this is a toggle; an
existing `~/.gitconfig` or `~/.ssh/config` is moved to `.bak` like `~/.zshrc`.

The Nix daemon's settings (`/etc/nix/nix.custom.conf`) are the flake's too:
the caches above, a larger download buffer, `fallback = true`. Your user is
not a trusted user of the daemon unless you turn `sc.features.nixTrustedUser`
on, because Nix documents that as equivalent to root access; turn it on only
if a tool you use needs a flake's own `nixConfig` caches honoured.

`nixGc` and `modernCli` are the only toggles on by default. A Mac with no
role module gets just those two, which is the `minimal` preset.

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

`claude-session`, `codex-session` and `agy-session` start a session over Mosh
and tmux from a phone or tablet ("Terminal and tmux" below). `bash
test/fleet/run-all.sh` runs fleet's offline suite.

## Setting up an iPhone or iPad: the files you create

`ios-setup` brings a new or wiped device back to a declared state over USB.
What it declares lives in one folder of yours, the setup folder, and the same
folder serves every reset and every new device.
[`docs/ios-setup.md`](docs/ios-setup.md) is the full reference.

### What one run does

The stages run in this order. A stage that fails is reported and the later ones
still run, and running again does not redo what is already in place.

| Stage | What it does | What it cannot do |
| --- | --- | --- |
| `profiles` | Sends your configuration profiles. | You approve each one on the device. |
| `apps` | Signs your own `.ipa` files with your developer certificate and installs them. App Store apps are listed with links. | It installs from the App Store only if you opt in to `ipatool`, which signs in with your Apple Account; read [App Store apps](docs/ios-setup.md#app-store-apps) first. |
| `eider` | Only with `eider.handover`: gives the [Eider](https://github.com/ayush5harma/eider) app your sources and signing certificate, so it can update sideloaded apps on the device. | Eider must be in your app list. |
| `layout` | Writes the Home Screen pages, Dock and folders from a layout file. | Widgets already on the device are moved, not created. Gaps between icons, hidden pages, Today View and the Lock Screen are not written. |
| `settings` | Sets per-app notification and background options, if you turn that on, through WebDriverAgent. | Most of Settings is a checklist you work through (`ios-setup checklist --walk`). |
| `mail` | Only with `mail.enabled`: sends the Mac's Mail accounts as a profile and copies options. | Passwords are never carried, and swipe actions stay manual. |

A run does not back the device up: `ios-setup backup` does, and
`ios-setup restore` puts a backup back.

### The files

| File or folder | Required | Who writes it | Holds |
| --- | --- | --- | --- |
| The setup folder | Yes | You, or `capture` | The manifest and the layout files |
| `manifest.json` | Yes | `ios-setup capture`, then you | The apps, and every option |
| `layout-iphone.json`, `layout-ipad.json` | For the layout stage | `ios-setup capture` | One Home Screen |
| `.mobileconfig` profiles | No | Whoever issues them | Wi-Fi, VPN and similar |
| A folder of `.ipa` files | For your own apps | You | The apps to sign and install |
| A certificates folder | To sign apps | You | `.mobileprovision` files, and a `.p12` |
| A backup folder | For backup and restore | `ios-setup backup` | Encrypted backups |

**The setup folder** is the first of these that is set: `--dir <folder>`, the
`IOS_SETUP_DIR` variable, `SC_IOS_SETUP_DIR` in
`/etc/system-config/paths.env` (on fleet, `Documents/[90] System/iOS Setup` in
iCloud Drive unless `sc.iosSetup.dir` moves it), else `~/.config/ios-setup`.
`ios-setup doctor` prints the one in use. It names what is on your phone, so
keep it out of public repositories.

**`manifest.json`.** `capture` writes it from a connected device; you then
remove what a fresh device should not get and say where your own apps come
from. This one is made up:

```json
{
  "version": 1,
  "apps": {
    "Example Reader": "https://apps.apple.com/app/id123456789",
    "Field Notes": "${ICLOUD}/Apps/FieldNotes.ipa"
  },
  "signing": { "certificates_dir": "${ICLOUD}/Certificates" },
  "layout": { "iphone": "layout-iphone.json" },
  "profiles": ["${SETUP_DIR}/wifi.mobileconfig"],
  "backup": { "dir": "${ICLOUD}/iOS Backups" }
}
```

The other keys are `appstore` (how App Store apps are handled), `sources`
(AltStore-format addresses), `ipa_dirs` (folders searched for `.ipa` files),
`eider`, `layout_options`, `settings` (the checklist and
`settings.notifications`), `mail` and `devices` (changes for one device).
`${ICLOUD}`, `${HOME}` and `${SETUP_DIR}` stand for those folders.

**Layout files.** `capture` writes one for the kind of device connected, and
overwrites it each time, hand edits included.

```json
{
  "format": "ios-setup-layout",
  "version": 1,
  "dock": ["com.apple.mobilephone", "com.apple.mobilesafari"],
  "pages": [["com.apple.mobilecal", { "folder": "Work", "pages": [["com.example.notes"]] }]]
}
```

**Profiles** are `.mobileconfig` files as their issuer gives them to you,
signed or not. List each in `profiles`, as a path, or as
`{ "path": "...", "devices": ["iphone"] }` to limit it.

**Your own apps and certificates.** `ipa_dirs` are searched three folders
deep. To sign, you need a signing certificate with its private key in the login
keychain, and a `.mobileprovision` that names the device. The certificates
folder is `signing.certificates_dir`; on fleet, when the manifest names none,
it is `Documents/[90] System/Certificates` in iCloud Drive, and
`signing-import` loads the `.p12` from it.

```
Certificates/
  developer.p12                 the certificate and its key
  my-devices.mobileprovision    lists the device's UDID
Apps/
  FieldNotes.ipa
```

**The backup folder** is `backup.dir`, or on fleet `sc.iosSetup.backupDir`
(this Mac's Google Drive by default, and none where that Drive is a work
account's).

**Two passwords, by name.** `IOS_BACKUP_PASSWORD` (backup encryption and every
restore) and `SIGNING_P12_PASSWORD` (the Eider hand-over). Each is taken from
the environment variable, fleet's encrypted secrets, the login keychain or a
prompt, in that order. Never put one in the manifest:

```sh
secrets-edit --set-stdin IOS_BACKUP_PASSWORD                            # fleet's secrets
security add-generic-password -s ios-setup -a IOS_BACKUP_PASSWORD -w    # or the keychain
```

**Shipped files you do not edit.** [`ios-setup.json`](ios-setup.json) holds the
defaults your manifest is layered over, and
[`ios-checklist.json`](ios-checklist.json) the settings checklist
(`settings.skip` and `settings.extra` change it).

### From nothing to a prepared folder

1. On fleet, set `sc.features.iosSetup = true;` in
   `hosts/<hostname>/default.nix` and switch. `pymobiledevice3` comes with it
   only where `toolsUpdate` is on; otherwise
   `uv tool install pymobiledevice3`. Without fleet, clone this repository and
   run `python3 scripts/ios-setup.py` wherever this says `ios-setup`
   ([Using it without fleet](docs/ios-setup.md#using-it-without-fleet)).
2. Connect the device you want to copy by cable, unlock it and tap Trust.
3. `ios-setup doctor`, then `ios-setup capture`.
4. Edit `manifest.json`.
5. `ios-setup --dry-run`, then `ios-setup`.

For a reset or a new device: connect it, trust the Mac and run `ios-setup` with
the same folder. Apps you sign yourself need Developer Mode on the device, and
the notification and Mail options need
[WebDriverAgent](docs/ios-setup.md#webdriveragent).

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

See [CONTRIBUTING.md](CONTRIBUTING.md), the [code of
conduct](CODE_OF_CONDUCT.md) and [SECURITY.md](SECURITY.md). fleet is
developed in this repository. Until 22 December 2026 it was exported from a
private one, so a bare issue or pull request number in a code comment (for
example "issue #301") is from that repository and cannot be followed; this
repository's own are written `ayush5harma/fleet#12`.

## License

MIT, see [LICENSE](LICENSE).
