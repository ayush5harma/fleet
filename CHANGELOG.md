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

- The `ipa-install-on-mac` flake input is gone, and so is the command of that
  name in `~/.local/bin`. [Eider](https://github.com/ayush5harma/eider) replaced
  that tool and carries the same installer. An app-list entry that ends in
  `.ipa` is now installed by the command line inside `Eider.app`
  (`eider install --dest <apps folder> <ipa_args> <file>`), so such an entry
  needs Eider installed on the Mac; without it the entry fails with a line that
  says so and the `.ipa` waits for the next switch.
- `ipa_args` are now Eider's options. `--mac-idiom`, `--no-keychain`, `--reset`,
  `--dylib` and `--force` mean what they did. `--scaled`, `--keep`, `--open`,
  `--playtools`, `--configure` and the key-mapping options are not Eider's: it
  refuses them, and the entry fails until you take them out (`eider install
  --help` lists what it takes; `--interface-size` sets how large an app draws).
- To run the installer by hand, use `eider install` in place of
  `ipa-install-on-mac`.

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
