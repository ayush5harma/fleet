---
name: build-my-fleet
description: Build your own variant of fleet from a clone of it, change one you have, or bring it to another Mac. Asks a few questions, writes your settings folder with fleet-init, checks that it evaluates and stops before the switch.
---

# Build your own fleet

Everything personal goes into one settings folder that is the person's own.
This clone stays as it is. [Your own settings](../../../docs/own-flake.md)
says what is in the folder.

## Rules

- **Never switch.** No `sudo`, no `darwin-rebuild`, no `nix-switch` without
  `--dry-run`, no `scripts/bootstrap.sh` except `--status`. The person runs the
  first switch.
- **Never handle a secret.** Do not read, print, copy or make an age key, an
  SSH key, a password or a decrypted value, and do not run `secrets-init` or
  `secrets-edit`. The person does ([Secrets](../../../docs/secrets.md)).
- Names, accounts, addresses and host names go only into the settings folder.
  At the end `git status --short` in this clone shows what it showed before.
- Ask one plain question at a time, and never one the Mac can answer.
- `scripts/fleet-init.sh` writes the folder. Edit by hand only what it does not.

## 1. Look first

`uname -m` (it must say `arm64`), `id -un`, `scutil --get LocalHostName`,
`git config --global user.name`, `git config --global user.email`,
`xcode-select -p`, `command -v nix git jq`,
`ls -d "$HOME/Library/Mobile Documents/com~apple~CloudDocs"` and
`grep SC_SYSTEM_REPO /etc/system-config/paths.env`.

- `paths.env` names a folder: this Mac runs fleet already. Go to
  [Change it](#change-it).
- No Command Line Tools or no `nix`: the person installs them
  ([Before either route](../../../docs/quickstart.md#before-either-route)),
  opens a new terminal and starts again.

Say first that a switch renames the Mac and changes some things
[whatever is chosen](../../../docs/before-you-run-it.md#what-every-mac-gets-whatever-you-choose).

## 2. Ask

1. Which Macs, and what is each for? A name for each (the switch renames the
   Mac to it).
2. Where should the settings live?
   - iCloud Drive: plain files, no history, and the encrypted secrets and their
     key end up in one cloud account.
   - A private git repository, checked out under the home folder, such as
     `~/Github/my-macs`.
   - Another synced folder (Dropbox, Google Drive) is not a place fleet knows,
     and git inside one gets damaged: choose one of the two
     ([Keep it somewhere](../../../docs/own-flake.md#5-keep-it-somewhere)).
3. Are the git name and address read above right? A Google account only for a
   feature that uses Drive.
4. Which features and apps (below).
5. Should a phone reach this Mac
   ([Remote access](../../../docs/remote-access.md))? Offer approving `sudo` from
   the phone only if the catalogue has a feature for it.
6. Set up an iPhone or iPad from this Mac
   ([ios-setup](../../../docs/ios-setup.md))?

## 3. Features: start small

The full list, with what each needs and its caution:

```sh
nix eval --json .#fleetCatalogue | jq -r '.features | to_entries[] | [.key, (.value.requires // [] | join(",")), .value.caution // "", (.value.description | split("\n")[0])] | @tsv'
```

Offer only what the answers call for, each with one line on what it costs:

| Feature | Costs or needs |
| --- | --- |
| `modernCli` | nothing much; on in `minimal` |
| `nixGc` | root jobs that delete old Nix generations; on in `minimal` |
| `devToolchains` | a large download |
| `claudeCode` | Claude Code's settings; the program needs `toolsUpdate` or your own install |
| `toolsUpdate` | downloads vendors' latest releases at every switch |
| `macosDefaults` | changes many macOS preferences, which undoing does not restore |
| `sudoTouchId` | takes over sudo's PAM file |
| `remoteShell` | turns on Remote Login (SSH, keys only) |
| `tailscale` | joins your Tailscale network, which you sign in to |
| `iosSetup` | a developer certificate, to sign your own apps |
| `appInstallers` | installs apps as root and trashes ones its list drops; App Store sign-in |

`--yes` asks about no caution. Quote each caution to the person, and enable
that feature only on their yes.

Apps come only with `appInstallers`, which installs every app in the
catalogue that is not skipped. `fleet-init` prints the ones it skips; name the
other unwanted ones to `--skip-apps`. Apps of their own go in the folder's
[app-sources.json](../../../docs/own-flake.md#hostshostnameapp-sourcesjson-optional).

## 4. Write the folder

```sh
bash scripts/fleet-init.sh --dir "<folder>" --host <name> --preset minimal \
  --enable <a,b> --email <address> --name "<full name>" --account <google account> --yes
```

For iCloud Drive the folder is
`"$HOME/Library/Mobile Documents/com~apple~CloudDocs/System/Config"`.
Without a Drive feature leave `--account` out.

- Read its "Review before the first switch" list to the person, and correct
  `owner.nix` and `registry.nix`. In a git folder set `repoUrl` to their private
  remote, or delete the line.
- For remote access add `sc.remoteShell.networks = [ "tailscale" ];` to
  `hosts/<name>/default.nix`, below `# END fleet-init choices`.

## 5. Check

For every Mac in `registry.nix`:

```sh
nix eval "<folder>#darwinConfigurations.<name>.system.drvPath"
```

An error names the file and the field: fix it in the folder, never in this
clone. A git folder shows Nix only tracked files (`git -C "<folder>" add -A`).
"Resource deadlock avoided" means iCloud has not downloaded the files to this
Mac: run the line from Terminal.

## 6. Show what a switch would do, and stop

- What is on, with its cautions.
- `nix build --dry-run "<folder>#darwinConfigurations.<name>.system"` lists what
  would be built and downloaded, and changes nothing.
- [Before you run it](../../../docs/before-you-run-it.md) and
  [Undoing it](../../../docs/undoing.md).

Give them the switch command `fleet-init` printed, and stop. After it, `pending`
lists what only they can do, and `secrets-init` then `secrets-edit`, on one Mac
only, set up secrets.

## Change it

The folder is what `SC_SYSTEM_REPO` names. Then check it (section 5), and show
`nix-switch --no-update --dry-run` in place of section 6.

- A feature: `bash scripts/fleet-init.sh --dir "<folder>" --enable <a> --yes`,
  or `--disable`. What the folder already says stays.
- An app: `--skip-apps`, or the folder's `app-sources.json`.
- Another Mac: section 4's line with `--host <new name>`. Then correct that
  Mac's `user` in `registry.nix`, which the script fills in from this one, and
  its accounts ([Adding a machine](../../../docs/own-flake.md#adding-a-machine)).

## Move to a new Mac

The folder is the whole variant. Have it on the new Mac (iCloud brings it; a git
folder is pushed here and cloned there), then
[bootstrap it](../../../docs/own-flake.md#6-get-it-back-on-a-fresh-or-erased-mac).
The secrets key travels by its own route, not through this skill.
