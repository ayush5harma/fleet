# Quickstart: from a fresh Mac to a first switch

Two routes. **A** keeps fleet as a flake input and holds only your own files;
**B** is your own copy of the whole repository. Both need an Apple-silicon Mac, an
administrator account, and a network connection.
[Two ways to use it](own-flake.md#two-ways-to-use-it) says what each route
gives you.

Nothing below erases a disk. The Determinate installer the bootstrapper runs
does add an APFS volume named "Nix Store" and edit `/etc/synthetic.conf` and
`/etc/fstab` ([Before you run it](before-you-run-it.md) says what the
one-command route does to the Mac, row by row). A toggle you skip adds nothing of its own, but a switch
also does what [every Mac gets, whatever you
choose](before-you-run-it.md#what-every-mac-gets-whatever-you-choose): it replaces
`/etc/zshrc`, your zsh files (`~/.zprofile`, where Homebrew keeps its `PATH`
line, among them), `~/.ssh/config`, `~/.config/git/config` and
`~/.config/nix/nix.conf`, renames the Mac to its registry key, sets the time
zone, installs a core set of packages and, unless you turn `nixGc` off, runs
two root launchd daemons for Nix store housekeeping. If you turn on `sc.features.appInstallers` (off unless you
choose it, see "App installers" below) it also installs the apps the
manifests declare. Try it on a Mac you can afford to reconfigure. To take it
off again, see [Undoing it](undoing.md).

## The short way: one command, and choose what you get

Route A without the typing. In Terminal on the new Mac, from the account
you will use (an administrator):

```sh
curl -fsSLo bootstrap.sh https://raw.githubusercontent.com/ayush5harma/fleet/main/scripts/bootstrap.sh
bash bootstrap.sh --init
```

That address follows the `main` branch, and the script asks for your password
along the way, so read it before the second line. To run exactly what you
read on another day, put a commit id in place of `main` in the address and
name the same commit as the fleet flake
(`BOOTSTRAP_FLEET=github:ayush5harma/fleet/<commit> bash bootstrap.sh
--init`), so the script and the configuration your flake takes are that one
revision. There are no tagged releases yet.

In order, each step skipped when it is already done (re-run the same command
after any interruption):

1. Full Disk Access for the terminal, if you grant it (the first switch
   writes defaults macOS protects; without it they wait, and `pending` says
   so; with `macosDefaults` on the switch also writes Reduce Motion, and a Mac
   that refuses that write stops there).
2. The Command Line Tools, headlessly where macOS allows it.
3. Rosetta 2, only if you say yes (installing it accepts Apple's licence).
4. Determinate Nix, from a version-tagged installer whose SHA-256 is pinned in
   the script. Exit status 75 means "restart, then run the same command".
5. **fleet-init** (`nix run github:ayush5harma/fleet#init`). It lists every
   feature in fleet's catalogue by group with its description, default and
   requirements, and the vendor apps. Type numbers to toggle, `p minimal`,
   `p recommended` or `p everything` for a preset, `? N` for the full
   description, Return to accept. Turning a feature on turns on what it
   requires (it says so); turning one off turns off what requires it. Return
   at the chooser takes `recommended`. A
   feature marked CAUTION (it moves or deletes your files, or opens access)
   needs a typed `yes`. It then writes `~/Github/my-macs`: the starter flake
   with this Mac in `registry.nix`, you in `owner.nix`, and your choices in
   `hosts/<hostname>/default.nix` between `# BEGIN fleet-init choices` and
   `# END fleet-init choices`: what is on, and what you turned off.
   The flake is a git repository and is locked as you, before anything runs
   as root. It also prints a "Review before the first switch" list of the
   values it filled in for you and where each came from: your git address
   (copied into the two Google account fields unless it is a GitHub no-reply
   address, in which case they hold the placeholder `you@example.com`), a
   `labelPrefix` it invented from your user name (it names every launchd job
   and is meant to be kept for good), and the placeholder `repoUrl` in
   `owner.nix`. None is verified. Without a git address on this Mac,
   `git.email` is invented as `<user>@example.com`. In a terminal the run then
   waits for Return, so that you can correct them first; an unattended run
   goes on.
6. The first switch:
   `sudo nix run ~/Github/my-macs#darwin-rebuild -- switch --flake ~/Github/my-macs#<hostname>`,
   the `darwin-rebuild` of the fleet your lock pins. It prints its wall time.

Without a terminal, or to script it, put the choice in the environment:

| Variable | Means |
|---|---|
| `BOOTSTRAP_PRESET` | `minimal`, `recommended` or `everything` |
| `BOOTSTRAP_ENABLE`, `BOOTSTRAP_DISABLE` | comma lists of feature names, on top of the preset |
| `BOOTSTRAP_SKIP_APPS` | comma list of app names not to install |
| `BOOTSTRAP_FLAKE_DIR` | where the flake goes (default `~/Github/my-macs`) |
| `BOOTSTRAP_HOSTNAME` | the registry key; the first switch renames the Mac to it |
| `BOOTSTRAP_ROSETTA=1` | install Rosetta unattended |
| `BOOTSTRAP_FLEET` | another fleet flake (a fork, a branch, `path:` to a checkout) |

Any of the first three on a Mac the bootstrapper does not know picks this
route even without `--init`. An unknown feature or app name stops the run
before anything is switched. For example:

```sh
BOOTSTRAP_PRESET=minimal BOOTSTRAP_ENABLE=tailscale BOOTSTRAP_SKIP_APPS=Zoom bash bootstrap.sh --init
```

An unattended run does not ask for the typed `yes`: the variables you pass are
the confirmation, and the run prints each caution and goes on.

A Mac whose name the bootstrapper's own registry declares keeps the full
owner's path ([Every later Mac](#every-later-mac-the-bootstrapper)); any other
Mac is offered this one at its host prompt (type `new`).

Afterwards `fleet-init` is on your `PATH`. Run it in `~/Github/my-macs` to
choose again (it edits only the marked block, starting from what the block
says, so hand edits there are kept), then switch with the line in step 6.
`nix run .#init` in your flake does the same at the fleet revision it pins.
`fleet-init --help` lists its flags: `--dir`, `--host`, `--preset`,
`--enable`, `--disable`, `--skip-apps`, `--yes`, `--catalogue FILE` (a saved
copy of the catalogue instead of asking the flake), `--fleet FLAKEREF` (the
`fleet` input a new flake points at), `--email`, `--name` (your git identity)
and `--account` (the Google account whose Drive holds this Mac's data).

The longer routes below do the same by hand.
[Your own settings](own-flake.md) lists every file of a route A folder, with an
example of each.

**Or be asked.** With Claude Code and Nix installed, clone fleet, run `claude`
in the clone and type `/build-my-fleet`
([the skill](../.claude/skills/build-my-fleet/SKILL.md)): it asks a few
questions, writes your settings folder with `fleet-init`, checks that it
evaluates and stops before the switch. It also changes a folder you have and
says how to bring it to another Mac.

## Before either route

1. **Pick the account.** Every path the flake computes starts at
   `/Users/<user>`, and `user` in your registry must be this account's short
   name (`id -un`). Use an administrator account.
2. **Name the Mac.** The registry key is the Mac's hostname
   (`scutil --get LocalHostName`). You can pick a new name instead; the first
   switch renames the Mac to its registry key.
3. **iCloud Drive (optional).** Sign in to iCloud in System Settings and turn
   iCloud Drive on if you will use [secrets](secrets.md): the age key lives
   there unless you keep it elsewhere (`SC_AGE_KEY`). Leave **Desktop &
   Documents Folders** as you have it. Only a host that turns on the Finder
   filing tree (`finderTree.enable` in its own `default.nix`; no preset and
   no starter does) needs that setting off: the tree links `~/Documents` and
   `~/Desktop` into a cloud folder and refuses to convert them while iCloud
   owns them.
4. **Full Disk Access for your terminal.** System Settings > Privacy &
   Security > Full Disk Access, turn your terminal app on. The first switch
   writes defaults that macOS protects. macOS quits the terminal when you
   grant it; reopen it. You can [narrow the grant](#what-the-terminal-reads-and-granting-only-that)
   to the folders your features need once that switch has run.
   With Terminal opening into tmux, Claude Code sessions use the "Claude Code"
   entry instead (a first prompt per service, answered once), and a command
   you type by hand in a pane is not covered by Terminal's grant.
5. **Command Line Tools** (git, and the Swift compiler a few small apps are
   built with):

   ```sh
   xcode-select --install
   ```

6. **Determinate Nix.** Follow
   [Determinate Systems' installer](https://docs.determinate.systems/). Their
   documented command pipes the installer script into a shell; the same
   script, saved first so you can read what you run:

   ```sh
   curl -fsSLo nix-installer.sh https://install.determinate.systems/nix
   less nix-installer.sh
   sh nix-installer.sh install
   ```

   The bootstrapper of the short way does not do this either: it downloads
   one version-tagged installer binary and runs it only when its SHA-256
   matches the one written in the script (`NIX_INSTALLER_VERSION` and
   `NIX_INSTALLER_SHA256` near its top).

   Open a new terminal afterwards so `nix` is on your `PATH`.

## Route A: the starter template

```sh
mkdir -p ~/Github/my-macs && cd ~/Github/my-macs
nix flake init -t github:ayush5harma/fleet
git init -b main && git add -A
```

This writes `flake.nix`, `owner.nix`, `registry.nix` and `hosts/my-mac/`
([`template/starter/`](../template/starter/README.md) in this repository).

1. Edit `owner.nix`: a launchd label prefix you will keep (reverse DNS), your
   time zone, where this folder is under your home folder (`repoDir`), and
   your git name and email. `repoUrl` (its git remote) and `workAccount` (an
   employer's Google account) are optional: delete the line of one you do not
   have.
2. Edit `registry.nix`: rename the `my-mac` key to your hostname, and set
   `user`, `role` (any label; `mac` turns nothing on, and
   `roles/<label>.nix` says what a label of yours does. `personal` and `work`
   are the maintainer's own Macs, remote login and passwordless `sudo`
   included, and stop the build until you accept them), `claudeAccount` and `personalAccount`.
3. Rename `hosts/my-mac/` to `hosts/<hostname>/`, or delete it to take
   fleet's shared modules with no overrides. Then `git add -A` again: a flake
   sees tracked files only. `nix run .#init` chooses the features for you
   instead (the checklist of "The short way", step 5).
4. Evaluate, lock as yourself (a lock written under `sudo` below would
   belong to root) and commit. An error names the file and the field.

   ```sh
   nix eval .#darwinConfigurations.<hostname>.system.drvPath
   nix flake lock && git add flake.lock
   git commit -m "My Macs"      # a new Mac: git first asks for your name and address
   ```

5. Switch, with the nix-darwin revision your `flake.lock` pins (the starter
   re-exports fleet's `darwin-rebuild`):

   ```sh
   sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
   ```

6. Open a new terminal and run `pending`, which lists what only you can do
   (sign-ins, privacy grants, the secrets key).

Later switches are `nix-switch`, which also moves fleet and everything it pins
to their newest versions, or `nix-switch --no-update`, which activates exactly
what `flake.lock` pins. `nix-check`, `tools-update` and `clone-repos` work from
this folder too: they act on the clone `repoDir` names, with fleet's scripts
from the revision your lock pins.

### Keep it, and rebuild a Mac from it

Turn on `sc.features.bootstrapCopy`, so that every switch leaves a
`bootstrap.sh` that knows your registry in iCloud Drive. Then keep the
settings themselves there too, as plain files with no git
(`cloud.config` in `owner.nix`; `nix run github:ayush5harma/fleet#init --
--dir <a folder in iCloud Drive>` starts that way), or name a
private git remote in `repoUrl` and push, or turn on
`sc.features.flakeBundle`, which publishes the folder's last commit beside
that script at each `nix-switch`.
[Keep it somewhere](own-flake.md#5-keep-it-somewhere) says what that puts in
your iCloud account, and
[Get it back](own-flake.md#6-get-it-back-on-a-fresh-or-erased-mac) is the
command for a fresh or erased Mac.

## Route B: a fork

### The first Mac

1. Make your copy. **GitHub's Fork button makes a public repository**, and a
   fork cannot be made private: your account addresses, the names of your Macs
   and your encrypted secrets would be there for anyone to read. For a private
   one, create an empty private repository and push a clone to it. Put the
   clone where `hosts/owner.nix` will say it lives (`repoDir`, relative to your
   home directory; the example is `Github/fleet`):

   ```sh
   git clone https://github.com/ayush5harma/fleet.git ~/Github/fleet
   cd ~/Github/fleet
   git remote rename origin upstream      # fleet, for its later changes: git fetch upstream && git merge upstream/main
   git remote add origin https://github.com/<you>/<your private repository>.git
   git push -u origin main
   ```

   This page says "fork" for either kind.

2. Edit `hosts/owner.nix` (fields as in route A, plus `repoUrl`: your fork's
   URL, which a fresh Mac clones from) and `hosts/registry.nix` (rename the
   `example` entry to your hostname and fill in its fields). Each file's
   header comment explains every field.
3. Rename the per-Mac folder, or delete it to take the shared modules and
   your role's defaults alone:

   ```sh
   git mv hosts/example hosts/<hostname>
   ```

4. Review what the shipped choices would install: `hosts/roles/<role>.nix`
   (which toggles your role turns on), `app-sources.json` (the vendor apps a
   Mac with `appInstallers` on takes), `repos.json` (repositories `clone-repos` checks out) and
   `mcp-registry.json` (MCP servers). Trim what you do not want.
5. Check the configuration without building it:

   ```sh
   nix flake check --no-build
   ```

   On a machine that has never built fleet this can stop with
   `path ... is not valid` (it evaluates read-only, and one filtered source is
   not in the store yet). Then evaluate the way fleet's CI does:

   ```sh
   nix eval --json .#checks --apply 'builtins.mapAttrs (_: builtins.mapAttrs (_: c: c.drvPath))'
   ```

   The `bootstrap-block` check fails until the host block in
   `scripts/bootstrap.sh` matches your registry; its error prints the lines to
   paste between `# BEGIN host registry` and `# END host registry`. Paste
   them and run the check again.
6. Commit, so the flake sees every file:

   ```sh
   git add -A && git commit -m "My Macs"
   ```

7. Switch. This is the command the bootstrapper itself runs for a first
   switch; it builds what `flake.lock` pins, asks for your password once, and
   renames the Mac to `<hostname>`:

   ```sh
   SC_HOST=<hostname> bash scripts/nix-switch.sh --no-update
   ```

   If it stops at "setting up /run via /etc/synthetic.conf", restart the Mac
   once and run it again. The output is saved in
   `~/.cache/system-config/nix-switch.log`.
8. Open a new terminal. `nix-switch`, `pending`, `nix-check` and the other
   [daily commands](reference.md#daily-operation) are now on your `PATH`. Run `pending` and work
   through what it lists.
9. Create your secrets key and file with `secrets-init`, then commit
   `secrets.env.age` ([secrets](secrets.md) explains both, and what the switch
   does until you have them).

From now on, `nix-switch` updates the inputs and rebuilds;
`nix-switch --no-update` rebuilds exactly what the lock pins; activation still
installs the declared apps and refreshes stale tools kept outside Nix. It says
so when the nixpkgs pin is over 7 days old (`SC_SWITCH_STALE_DAYS`; 0 is off)
or Determinate Nix has a newer release.

### Every later Mac: the bootstrapper

`scripts/bootstrap.sh` takes a fresh Mac from "signed in to iCloud" to a
configured system in one resumable run: it asks whether to grant Full Disk
Access (no carries on without it;
[what that leaves](#what-the-terminal-reads-and-granting-only-that)), waits for the
Google Drive accounts the host declares, installs the Command Line Tools
and Determinate Nix, restores `~/.ssh` from iCloud, clones your fork,
offers the Xcode sign-in, runs the first switch, and then walks the one-time
sign-ins. Re-run the same command after any interruption; it skips what it
can prove is done.

It needs, before it starts:

- The Mac declared in `hosts/registry.nix`, committed and pushed
  ([Adding a machine](own-flake.md#adding-a-machine)). For a Mac whose name matches none it asks which declared
  host this is, or `new` for the short way's chooser instead.
- The age key (`age-key.txt`) and an SSH key (`SSH/id_ed25519` or
  `SSH/id_rsa`) in iCloud Drive under `Documents/[90] System/`. `secrets-init`
  puts the key there on your first Mac; copy an SSH key into
  `Documents/[90] System/SSH/` from that Mac yourself. The bootstrapper waits
  for them (`BOOTSTRAP_SECRETS_GRACE`, 180 s by default, for iCloud to list
  them). When neither exists it says so and continues without secrets; when
  one exists, the old rules apply and it waits for what is missing. With your
  flake's bundle in `Documents/[90] System/Flake/` (`sc.features.flakeBundle`),
  a missing SSH key is only a note: the clone comes from the bundle and needs none.

With `sc.features.bootstrapCopy` on (both shipped roles turn it on; it is off
otherwise), every switch publishes the current bootstrapper to iCloud Drive at
`Documents/[03] Reference Docs/bootstrap.sh`, so on the new Mac, once iCloud
is signed in:

```sh
bash "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Documents/[03] Reference Docs/bootstrap.sh"
```

Or fetch it from your fork (only a public one answers at this address):

```sh
curl -fsSLO https://raw.githubusercontent.com/<you>/fleet/main/scripts/bootstrap.sh
bash bootstrap.sh
```

Afterwards:

```sh
bash ~/Github/fleet/scripts/bootstrap.sh --status   # the whole checklist, changes nothing
bash ~/Github/fleet/scripts/bootstrap.sh --auths    # the one-time sign-ins again
secrets-doctor
pending
```

`bootstrap.sh --switch` runs one more lock-pinned switch, `--rosetta`
installs Rosetta (nothing fleet ships needs it, so no other run does unless
`BOOTSTRAP_ROSETTA=1` is set), and `--help` prints the full description. Exit status 75 means
"restart this Mac, then run me again": macOS could not create `/nix` on this
boot.

## When something fails

- A build failure changes nothing: fix the error and run the same command.
- Activation runs many independent steps; a failed step is reported and the
  rest go on. Only two stop a switch before anything changes: the `/etc`
  preflight and a secrets file that the key present on this Mac cannot
  decrypt ([secrets](secrets.md) has the override).
- `pending` names the steps the last switch could not run.
- To take fleet off a Mac again, or to turn one piece off, follow
  [Undoing it](undoing.md): it lists what a switch puts on the Mac. There is no uninstaller, and the list is read from the
  code, not tested.

## What the terminal reads, and granting only that

The terminal you switch from reads or writes a few places macOS protects. Which
ones depends on the features that are on:

| Folder | Features that need it | What it is for |
|---|---|---|
| `~/Library/Containers/com.apple.Safari` | `safariSettings` | Safari's settings |
| `~/Library/Containers/com.apple.TextEdit` | `macosDefaults` | TextEdit's plain-text settings |
| `/Library/Preferences` | `macosDefaults` | turning off Time Machine's new-disk prompt |
| `~/Library/Preferences` | `macosDefaults` | Reduce Motion; a refusal stops the switch, and only the whole grant is known to cover it |
| `~/Library/Containers/com.apple.notificationcenterui` | `finderDefaults` | removing desktop widgets |
| `~/Library/Messages` and its `Attachments` | `messagesBackup` | the Messages backup |
| this Mac's Google Drive folder | `claudeCode`, `claudeHive`, `filing`, `backups` (whatever the destination), `fleet`, `messagesBackup` when the copy is kept there, `finderTree`, and viewer links beside pages once a viewer is deployed | the artifacts folder and conversation archive, agent memory, filing, the backup copies |
| iCloud Drive | `icloudFiling` with `filing`, `bootstrapCopy`, `sshKeySync`, `backups` to iCloud, `messagesBackup` when the copy is kept there, `safariBridge` or `wblock`, `safariIosExport`, secrets, `finderTree` | the copies and keys the switch takes from or puts there |
| `~/Desktop`, `~/Documents` | `finderTree.enable`, until they have become links | moving them into the filing tree |
| `~/Downloads` | `finderTree.enable` | restoring the inbox |

Nothing here reads Mail's folder, and no launchd job is granted anything.

`grant-fda` lists the folders this Mac needs, with why, and opens the pane.
In a tmux pane it first says that the grant to give is not the terminal's:
macOS holds tmux answerable for a pane, so a switch typed there is refused
whatever the terminal holds. It names the tmux app where
`sc.features.identities` has installed one ([permissions](permissions.md)), and
otherwise the plain shell (prefix, `d`). A switch that is refused a folder says
the same in one line.
`grant-fda --check`, run in a terminal, asks macOS about each one and names it
by a short label. Its exit status:

- `0`: every folder needed is readable, or absent (an app never opened has no
  container, and a link whose target is not there counts as absent);
- `1`: at least one is refused (a link into a refused folder, and a folder
  inside one, are refused, not absent);
- `2`: none is refused, but one could not be told: no answer in time, not
  checked, an error that is not a refusal, or Reduce Motion without the whole
  grant. The last line names them. Nothing is read after a folder that does
  not answer, so a refusal behind it also shows as `2`, never as `0`.

A terminal holding the whole grant has one read made, of the privacy database
that only that grant opens, and every folder is reported readable without being
opened. Otherwise the switch and `pending` name each folder macOS refuses and
what was skipped because of it, and say nothing about a folder that can be read.

What is asked when depends on what macOS does without the grant:

- **Safari, Messages and its attachments, and Time Machine's preferences** are
  refused without a dialog, so every switch and every `pending` asks about
  them. (Safari's container is assumed to behave as Safari's own folder, which
  earlier versions read on every switch did; that is not measured.)
- **Another app's container (TextEdit, the Notification Center), Desktop,
  Documents, Downloads, iCloud Drive and the Google Drive folder** are places
  macOS can ask about with a dialog, so they are opened only from a terminal
  somebody is at. A switch prints one line saying how many it did not check,
  and `pending` there lists them.

Whether asking about the second group raises a dialog on a Mac that declined the
grant has not been measured. Neither has whether macOS can refuse a write where
the read it is checked with succeeds (TextEdit, Time Machine, the widgets).

macOS 27.3 or later is reported to let you grant only those: in Full Disk
Access remove your terminal, add it again with **+**, pick **Choose Folder**
and add each folder. It is then listed under Files & Folders. macOS quits the
terminal when its grant changes. If a folder grant does not work, or on older
macOS, turn the whole grant on instead.

Reported about the folder choice and not verified by this project, so check
with `grant-fda --check`:

- the link that should open the Full Disk Access pane opens only Privacy &
  Security on 27.3; choose Full Disk Access there;
- choosing a folder can answer "This protected folder contains too many other
  folders";
- a folder grant on Messages reached the database but not the attachments;
- whether a folder grant covers another app's container (Safari's, TextEdit's)
  is not known.

Reduce Motion needs the whole grant: it cannot be checked without writing it,
and a switch refused it stops at "Could not write domain
com.apple.universalaccess".

## Permissions macOS asks for (the consent table)

macOS has no headless grant for any of these: each is one click by a person.
`scripts/bootstrap.sh --auths` opens each pane in turn, and
`scripts/bootstrap.sh --status` and `pending` report what is still open.
For the per-app rows (Claude Code's grants, Accessibility, Screen Recording
and the like) both read the system privacy database, which only a terminal with
the whole of Full Disk Access can read. Without that a row shows as `[ ? ]` or
is left out, never as open. Folder access is asked of each folder, which needs
no such grant. A few consents macOS hides from every reader (Automation, Reminders,
Calendars, Contacts, Bluetooth, Notifications, the Safari extension) stay
`[ ? ]` for good.

| Consent | What it gains |
|---|---|
| Full Disk Access for the terminal you switch from, or [only the folders it needs](#what-the-terminal-reads-and-granting-only-that) | The first switch's writes to protected preferences and any backup that reads protected folders; a launchd agent cannot hold this grant itself. Inside tmux a pane answers to the tmux binary, so a command typed by hand there is not covered by it |
| `claude-tcc grant`: Full Disk Access, Accessibility and Screen Recording for the terminal and for Claude Code (for the app its sessions start in, on a Mac with `sc.identities.claude.claudeSessions`) | Agent sessions that read protected folders and drive the screen, under one identity that carries to new Claude Code versions (a session already running during an update may need a restart) |
| `privacy grant --open`, with `identities` on: what the apps tmux, Claude Sessions and Fleet each need | Permissions that stay with one name, icon and signature across updates, instead of going to files whose names change ([Privacy permissions](permissions.md)) |
| Accessibility for `WorkflowServiceRunner.xpc` | Keyboard shortcuts that run Shortcuts actions (the Mail filing keys) |
| Screen Recording for the terminal | Tools built on `screencapture` |
| Screen Recording and Accessibility for AgenticScreens; Automation for Safari and System Events | Agent screens (`agent-screen selftest` checks them all); offered only when AgenticScreens is installed |
| Automation prompts during the first switch (System Events, Mail, Google Chrome) | The generated wallpaper, the Mail filing mailboxes, and Chrome web apps on a host that declares them |
| Reminders, Calendars, Contacts, and Automation for Mail, Notes and Messages | The `apple` and `apple-events` MCP servers. Raise each prompt once by asking a session for counts only (lists, calendars, contacts, mailboxes, folders, chats) without opening any item |
| Safari > Settings > Extensions > Claude for Safari: enable, Always Allow | The in-page chat panel and the per-site user agent; needs the wrapper app, which `tools-update` builds once Xcode and a signing certificate exist |
| Apple Account > iCloud > Optimize Mac Storage | Lets macOS move cloud files off the disk; nothing declarative can set it |

## App installers

The flake installs vendor apps from `app-sources.json` (downloads from
upstream, the Mac App Store through `mas`, Xcode). That needs an App Store
sign-in and takes time. `sc.features.appInstallers` is off unless you choose
it: the `everything` preset, a role module that turns it on (both roles
shipped in `hosts/roles/`, personal and work, do) or
`sc.features.appInstallers = true;` in the host's `default.nix` turns the
whole pipeline on. A first switch, a headless Mac or CI leaves it off, which
is also what the `minimal` and `recommended` presets give you. The
repository's own `starter-e2e` workflow keeps it off on a fresh GitHub macOS
runner, even under the `everything` preset.
