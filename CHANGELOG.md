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

## 28 December 2026

### Added

- `sc.features.identities`, off unless you turn it on: three small apps this
  Mac builds and signs for itself (tmux, Claude Sessions, Fleet), so that
  macOS privacy lists tmux, the Claude Code sessions started in a pane and the
  scheduled jobs each under one name, icon and signature. Until now those
  answered to files whose names change: a Claude Code version file (the rows
  called "2.1.354" under Screen Recording), a tmux path in the Nix store that
  is in no list, and `sh` for a launchd job. Each app needs its permissions
  granted once, by hand. [docs/permissions.md](docs/permissions.md) has the
  whole of it, and how to rename an app or give it your own icon
  (`sc.identities.<key>`).
- `privacy status`, `privacy grant` and `privacy clean`, installed with that
  toggle: what each app holds and still needs, where to grant it, and the old
  rows to remove by hand. `pending` lists what is missing.

With the toggle on, look at these:

- The apps are installed in `/Applications/Fleet` and signed with a
  self-signed certificate in your login keychain; macOS may ask for the login
  password once at the switch.
- A tmux server that is already running is left alone. It moves into the tmux
  app the next time it starts: after a restart of the Mac, or after
  `tmux kill-server`.
- Installing the apps moves nothing by itself. The scheduled jobs run inside
  Fleet only once it holds Full Disk Access or `privacy grant fleet --check`
  has read their folders inside it; until then they run as before. Claude
  Code sessions move to Claude Sessions only if you set
  `sc.identities.claude.claudeSessions = true;`, because macOS cannot be asked
  which Automation, Calendar, microphone or folder permissions the "Claude
  Code" entry holds, and those have to be granted to the new app again.
- An app that does not run (damaged, or blocked by macOS) is passed over: the
  job, the session or the tmux server starts the way it did before, one line
  says why, and `pending` shows it.
- Fleet runs only the scheduled jobs it was built with and refuses any other
  command. The tmux and Claude Sessions apps run any command, like a
  terminal: every program of your user can use what you grant them, as it can
  with a terminal that holds the same permission. Prefer the folders to Full
  Disk Access for Fleet.
- Claude Code sessions in a pane keep answering to Anthropic's "Claude Code"
  entry until the Claude Sessions app holds the same permissions, so nothing
  stops working in between.
- The scheduled jobs that read a cloud folder, Downloads or the Desktop answer
  to the Fleet app from the first switch on. Grant it Full Disk Access, or its
  folders (`privacy grant fleet`), or those jobs are refused as `sh` was.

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
- The roles `personal` and `work` describe the maintainer's own Macs. A Mac
  that carries one no longer builds until its `default.nix` says
  `sc.acceptShippedRole = true;`. It was a warning, and the switch went on to
  turn on remote login, passwordless `sudo` and the clean-ups that delete files.
- `safariAutomation` needs `safariSettings`. Without it the toggle did nothing;
  now the build says so.
- `androidSdk` installs the newest SDK, build-tools and NDK only. For projects
  that pin older ones, list them in `mobile.android.extraPlatforms`,
  `extraBuildTools` and `extraNdks`.
- The alias `nix-build` is `darwin-build` now: it hid Nix's own command. The
  aliases `install-apps`, `update-apps` and `xcode-signin` come with
  `appInstallers` only.
- `secrets-init` run again fills blank keys only. It used to put old Keychain
  values over newer ones.
- `secrets-doctor` succeeds when a variable you do not use is blank. It still
  lists it.
- An app that will not go to the Trash stays, and the next switch tries again.
  It used to be deleted.
- Commands refuse a flag they do not know, and each answers `--help`. Several
  used to run instead.

### Added

- `lib.mkFleet` takes `specialArgs`, for your own flake's inputs, and
  `nixpkgsConfig`. [How](docs/own-flake.md#flakenix-required).
- What a Mac's own files set wins over fleet's preferences. Setting
  `system.stateVersion`, a git option or a Dock preference used to stop with
  "conflicting definition values".
- A build warning when a Mac was renamed in the registry and its folder in
  `hosts/` was not.
- The bootstrapper waits before a new Mac's first switch, so that you can
  correct what it filled in.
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
- The first switch of a Mac your registry already declares, such as an erased
  one, stopped with `line 1131: syntax error` before it changed anything:
  `nix-switch` did not run under macOS's own bash.
- Your secrets could be replaced with an empty file: by Ctrl-C or a value over
  1 MB in `secrets-init`, and by the wrong key or an editor that failed in
  `secrets-edit`. All of these now leave the file alone.
- Each slice in `darwinModules` and `homeModules` works without the others.
- The guides said a switch replaces `~/.gitconfig`. It does not, and that file
  wins over fleet's git settings. It does replace `~/.zprofile`, where Homebrew
  keeps its `PATH` line:
  [put it back](docs/before-you-run-it.md#homebrew-and-your-shell-files).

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
