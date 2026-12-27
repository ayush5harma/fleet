# Changelog

What changes for somebody who uses fleet, newest first. There are no tagged
releases: `main` is what the checks pass on, and your `flake.lock` holds the
exact commit your Macs are built from until you move it.

**Stay on one version.** `nix-switch --no-update` never moves the lock. To stay
even when you run a plain `nix-switch`, name a commit in your `flake.nix`:

```nix
inputs.fleet.url = "github:ayush5harma/fleet/<commit>";
```

**Look before you update.** `nix flake update fleet` moves only fleet, then
`nix run .#darwin-rebuild -- build --flake .#<hostname>` builds without
switching and `nvd diff /run/current-system ./result` lists the difference.
`git log <old>..<new>` in a clone of fleet has the reason for each change.

## 27 December 2026

### Changed: look at these before you update

- iOS apps left the app list. An entry ending in `.ipa` used to be built for
  the Mac by `ipa-install-on-mac`, a flake input.
  [Eider](https://github.com/ayush5harma/eider) replaced that tool, so the
  input, the `ipa-install-on-mac` command in `~/.local/bin` and the `.ipa` kind
  are gone. Install iOS apps with Eider: from its window, or with
  `eider install <file.ipa>`.
- What a switch does with an `.ipa` entry you still list: it skips it with a
  line that names Eider, and removes an `.ipa` an earlier switch left in the
  installer cache. Your own file is not touched.
- An app the old kind installed stays where it is, whether you keep its entry
  or take it out; taking it out drops the record and uninstalls nothing. Eider
  does not know such an app: to bring it under Eider, install the `.ipa` again
  with `eider install <file.ipa>`. Eider refuses to replace a bundle it did not
  install unless you add `--force`, and it leaves invisible characters out of
  the bundle's name, so an old copy under a different name stays until you
  remove it.

### Added

- `claudeFolder` in `owner.nix` puts Claude's conversations, artifacts and hive
  in one folder of your Google Drive. Left out, nothing moves.
- Reference pages under `docs/`. The README is now a short front page, so a
  bookmark to a section that moved lands at the top of the README or on the
  short section that links on.

### Fixed

- A switch started without a terminal asks for approval in the macOS
  administrator window, and that approval lasts 15 minutes. The 15 minutes now
  start when you approve. They used to start when the window opened, so
  approving it later than that ended in `sudo: a password is required`.

## 26 December 2026

### Changed: look at these before you update

- `macosDock` no longer pins apps. It used to replace your Dock's tiles with the
  maintainer's. Pin your own with nix-darwin's
  `system.defaults.dock.persistent-apps`. The shipped roles still pin theirs.
- `claudeCode` copies the shipped agents and working rules into `~/.claude`
  only where `claudeHive` is on too.
- `fleet-init` writes a line for what is on and for what you turned off by name,
  not one for every feature, so a line you add and a role file both work. A
  block it wrote before keeps its lines.
- A path or name with an apostrophe in it, in any option that scripts read, now
  fails the build and names the value. It used to break the scripts later.

### Added

- Settings can be a plain folder in iCloud Drive (`cloud.config` in
  `owner.nix`), with no git repository. The other iCloud folders fleet uses can
  be named too (`cloud.system`, `cloud.bootstrap`, `cloud.apps`).
- A flake of your own can be published as a git bundle in iCloud Drive
  (`flakeBundle`) and restored from it.
- `ios-setup`: apps, Home Screen, settings and notifications of an iPhone or
  iPad from one folder, with encrypted backups.
- A "Start here" tab in the guide that shows the files you would have.

### Fixed

- `secrets-init` could write over the encrypted secrets when the key was missing
  or wrong. It now stops and changes nothing.
- Secrets are restored when the age key is in a folder you named yourself.
- The root app installer no longer reads the user's `~/.jq`.
- `flake-publish` leaves the published copy alone while another branch is
  checked out.

## 22 December 2026

- Developed in the open from here on. Earlier history is a series of exports
  from a private repository.
