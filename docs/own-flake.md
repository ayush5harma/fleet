# Your own settings: the files you create

## Two ways to use it

**A. A flake of your own, with fleet as an input.** A small folder holds only
your settings: which Macs you have, who you are on them and what you turn on.
It builds them with `fleet.lib.mkFleet`, the same function this flake builds
its own hosts with. The scripts, shared modules and MCP registry stay fleet's,
at the revision your `flake.lock` pins.
[The one-command path](../README.md#a-fresh-mac-in-one-command) writes this
folder, the upkeep commands (`nix-switch`, `nix-check`, `tools-update` and
`clone-repos`) work from it, and `bootstrap.sh` runs from the copy each switch
leaves in iCloud Drive. [2. The files](#2-the-files) lists every file.

**B. A fork.** For changing fleet's shared modules or scripts themselves. Fork
this repository, then edit `hosts/registry.nix` and `hosts/owner.nix`, which in
the published repository are the examples
[`template/registry.nix`](../template/registry.nix) and
[`template/owner.nix`](../template/owner.nix) with invented values, and rename or
delete `hosts/example/` (a copy of
[`template/hosts/example/`](../template/hosts/example/)). Your clone is the flake
that gets built, and taking fleet's later changes is a merge you do yourself.

[The quickstart](quickstart.md) takes both routes from a fresh Mac
to a first switch, command by command.
The [illustrated guide](https://ayush5harma.github.io/fleet/)
(`docs/index.html` here) shows the architecture, every toggle you can choose or
skip, customisation, the cache and the agents.

## What the folder is

A flake is a folder with a `flake.nix` that Nix builds from, and a
`flake.lock` that records the exact version of everything that `flake.nix`
takes in. Yours holds your settings and none of fleet's code. Keep it, in
iCloud Drive or in git, and the same folder rebuilds your Macs later. The lock
pins what Nix builds; vendor apps and the tools kept outside Nix are fetched
at their newest version ([What comes from where](reference.md#what-comes-from-where)).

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
Macs from that folder. The rest of this page is the detail: each file, and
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

## 1. Create the folder

Pick one of three ways.

**One command, on a Mac that may not have Nix yet.** `bash bootstrap.sh --init`
([A fresh Mac in one command](../README.md#a-fresh-mac-in-one-command)) installs Nix, asks
what you want, writes `~/Github/my-macs`, locks it and switches.

**With Nix installed.** In an empty folder under your home folder:

```sh
mkdir -p ~/Github/my-macs && cd ~/Github/my-macs
nix run github:ayush5harma/fleet#init
```

It writes the same folder, including `owner.nix` and `registry.nix` for this
Mac, runs `git init` and locks the flake. It does not switch.

Read `owner.nix` and `registry.nix` before the first switch (the one command
waits for you there, when it runs in a terminal): the values are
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
leaves `owner.nix` for you to fill in, and the example Mac for you to delete:
its `my-mac` entry in `registry.nix` and `hosts/my-mac/`. Left in, its user
`you` is a second user in your registry, which stops the evaluation once
`bootstrapCopy` is on.

## 2. The files

### `flake.nix` (required)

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

**A flake of someone else's, in your own files.** The `inputs` your
`hosts/<hostname>/` files receive are fleet's. Hand them yours under another
name, and set what only nixpkgs itself can be told (a host cannot, because
fleet imports nixpkgs once for all of them):

```nix
  inputs.sops-nix.url = "github:Mic92/sops-nix";
  outputs = { self, fleet, ... }@inputs: let
    mine = fleet.lib.mkFleet {
      # ... as above, and:
      specialArgs = { mine = inputs; };
      nixpkgsConfig.permittedInsecurePackages = [ "example-1.0" ];
    };
```

```nix
# hosts/<hostname>/default.nix
{ inputs, mine, ... }: {
  imports = [ inputs.self.darwinModules.default mine.sops-nix.darwinModules.sops ];
}
```

**What you set wins.** For fleet's preferences, write the plain nix-darwin or
Home Manager option in your files and it replaces fleet's value:
`system.stateVersion`, `system.defaults.dock.autohide`, `programs.git.settings`,
a shell alias. Write it plainly: a value in `lib.mkDefault` loses to fleet's.
Some values are part of how a feature works, and the `Custom...Preferences`
groups are set whole. There the build stops with "conflicting definition
values" and names the option; put `lib.mkForce` before your value.

### `flake.lock` (written by Nix)

The exact revision of fleet, and of everything fleet pins, that your Macs are
built from. Commit it. `nix flake update`, and so a plain `nix-switch`, moves
it.

### `registry.nix` (required)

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

### `owner.nix` (required)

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
| `cloud.apps` | `Custom Apps` | Installers you hand over through iCloud. Declared as `SC_CUSTOM_APPS_DIR`, so an app entry can say `"path": "$SC_CUSTOM_APPS_DIR/MyTool.dmg"` and follow the folder. An entry may name any other `$SC_*` folder of `paths.env` instead, one in Google Drive included (`"path": "$SC_MY_DRIVE/Installers/MyTool.dmg"`): a file the cloud has not kept on the Mac is asked for when the switch has to read it. |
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

### `hosts/<hostname>/default.nix` and `home.nix` (optional)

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

The toggles are listed under [Roles and toggles](features.md#roles-and-toggles).

### `hosts/<hostname>/app-sources.json` (optional)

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
top of [`app-sources.json`](../app-sources.json).

### `roles/<role>.nix` (optional)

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

### `app-sources.json` (optional)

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

### `repos.json` (optional)

The repositories `clone-repos` keeps cloned under `~/Github`: folder name to
clone address, grouped by `common` (every Mac), a role label or a hostname.
Without this file fleet's own [`repos.json`](../repos.json) is read, which holds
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
[`template/repos.json`](../template/repos.json) shows the two optional keys,
`sides` and `cloneEveryScope`.

### `secrets.env.age` (optional)

API tokens and other credentials, encrypted to an age key kept in iCloud Drive
and never in the folder. After the first switch, on one Mac only:

```sh
secrets-init      # makes the key and the encrypted file
secrets-edit      # read what is in it, and fill in what you use
git add secrets.env.age && git commit -m "Add encrypted secrets"   # not in an iCloud folder: it has no git
```

`secrets-init` fills some keys from this Mac by itself
([which](secrets.md#starting-your-own)). [`docs/secrets.md`](secrets.md) has the
rest.

## 3. Check it, then switch the first time

```sh
cd ~/Github/my-macs
nix eval .#darwinConfigurations.<hostname>.system.drvPath   # an error names the file and the field
sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
```

The first line builds nothing. The second changes the Mac: read
[Before you run it](before-you-run-it.md#before-you-run-it) and
[What every Mac gets, whatever you choose](before-you-run-it.md#what-every-mac-gets-whatever-you-choose)
first. `bootstrap.sh --init` has already done this step.

## 4. Every later change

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

## 5. Keep it somewhere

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

## 6. Get it back on a fresh or erased Mac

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
or `--switch`. It also asks whether to grant Full Disk Access (no carries on
without it; [what that leaves](quickstart.md#what-the-terminal-reads-and-granting-only-that))
and waits for
Google Drive to be signed in with the accounts that Mac declares
(`BOOTSTRAP_DRIVE_WAIT=0` skips that wait).
[The quickstart](quickstart.md) lists what else it needs.

Without that copy, install Determinate Nix, clone the folder to the place
`repoDir` names (from your remote, or `git clone <name>.bundle`), and run the
first-switch line of step 3 in it.

## Adding a machine

A Mac is one entry in `hosts/registry.nix`, or in a flake of your own in its
`registry.nix`. The
bootstrapper gives a Mac a declared host's configuration only when the registry
has it (an undeclared Mac is offered `fleet-init`'s chooser instead, or refused
when there is no terminal to ask on), so the entry comes first, from a Mac that
already runs the flake.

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
   on 49 toggles and `work` 44, beyond the two that are on by default
   (`modernCli` and `nixGc`). Both turn on remote login over SSH
   (`remoteShell`), a passwordless sudo grant for a Claude Code session after
   one administrator dialog (`claudeSudoSession`), tool calls approved without
   a prompt (`claudeAutoApprove`), Touch ID and the Apple Watch for sudo
   (`sudoTouchId`, `watchIdSudo`),
   and the clean-ups that delete files (`migrations`, `diskCleanup`);
   `personal` adds, among others, `messagesBackup`, `icloudMirror`,
   `icloudFiling` and `tailscale`. Of the 26 toggles `fleet-init` marks
   CAUTION (`antigravityCli`, `appInstallers`, `backups`, `claudeAutoApprove`,
   `claudeHive`, `claudeSudoSession`, `diskCleanup`, `downloadsSweep`,
   `filing`, `flakeBundle`, `icloudFiling`, `icloudMirror`, `mcpConfigs`, `messagesBackup`,
   `migrations`, `nixTrustedUser`, `phoneApproval`, `remoteShell`, `safariAutomation`,
   `safariBridge`, `sshKeySync`, `sudoTouchId`, `tailscale`, `toolsUpdate`,
   `watchIdSudo`,
   `wblock`), `personal` turns on 23 (all but `flakeBundle`, `nixTrustedUser` and `phoneApproval`) and `work`
   19 (not `antigravityCli`, `flakeBundle`, `icloudFiling`, `icloudMirror`,
   `messagesBackup`, `phoneApproval` or `tailscale`). Read the role file before you give a Mac
   its label. A host that carries `personal` or `work` does not build, with an
   error that says what the role turns on, until its own module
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
   | To copy from | [`template/starter/hosts/my-mac/`](../template/starter/hosts/my-mac/) | [`template/hosts/example/`](../template/hosts/example/) |
3. Optional: apps for this Mac alone in `hosts/<name>/app-sources.json`
   (`{"apps": {"<File>": {...}}}`, the same entry format as the root
   `app-sources.json`).
4. In a flake of your own there is no host block to paste. Set
   `sc.features.bootstrapCopy = true;` on a Mac you already have (the
   recommended set leaves it off), commit and push if the folder is a git
   checkout (the new Mac clones `repoUrl`), and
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
   [quickstart](quickstart.md) and type the new host's name when asked.
