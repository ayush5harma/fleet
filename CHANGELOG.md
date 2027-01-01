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

## 1 January 2027

### Changed: look at these before you update

- The bootstrapper asks before it waits for Full Disk Access on a Mac your
  registry declares, as it already did on a new Mac: `Grant it now? [Y/n]`.
  Return or yes is what the step always did (the pane opens and the run waits
  for the grant). No carries on without it: the switch leaves the settings
  macOS protects for later, `pending` lists them, and `grant-fda` then names
  the folders to give the terminal instead of the whole grant. One thing can
  still stop a switch after a no: with `macosDefaults` on it writes Reduce
  Motion, and a Mac that refuses that write stops there (seen on older macOS,
  not on 27.4). Until now this step could not be declined: the run waited
  30 minutes and stopped. With `BOOTSTRAP_UNATTENDED` set nothing is asked and
  the run waits, as before.

### Fixed

- `bootstrap.sh --switch` on a Mac that has no Nix yet says so at once and
  names the command to run instead (the script with no flag, which installs
  Nix and then switches). It used to ask for the host name, wait for iCloud,
  print `No such file or directory` for the missing `nix`, and then say fleet
  could not be found in the flake's inputs. A sign-in step of `--auths` that
  needs fleet's files on such a Mac gives the same reason instead of that one.
- With a flake of your own, `bootstrap.sh --status` and the Full Disk Access
  step count the folders your terminal can already read. They looked for the
  list of folders only in a clone of fleet, so on a settings folder or a
  starter flake nothing short of the whole grant was ever shown as done.
- The guide now says an app entry's `path` may name a folder in Google Drive
  (`"path": "$SC_MY_DRIVE/Installers/MyTool.dmg"`). Nothing in the code
  changed: the download of a file Drive has not kept on the Mac was written
  as never measured, and has been now from a terminal (macOS 27.4: 42 MB in
  11 s), though not yet from inside a switch.
- On a Mac with `sc.identities.claude.claudeSessions`, the grant steps ask for
  the app its sessions start in, not for Anthropic's "Claude Code" entry.
  `claude-tcc grant` (the step in `bootstrap --auths`) names Terminal and
  Claude Sessions for each list, and `bootstrap --status` and `pending` count
  what the app is missing. Until now a new Mac was walked through granting
  Anthropic's entry and then asked for the same again for the app, and a Mac
  whose owner removed Anthropic's entry after the move was told to put it
  back. On a new Mac these steps and the MCP consents now come after the
  second switch, which is the one that installs the identity apps, and the
  steps install the apps themselves where they are still missing. A row
  switched on for an older signature of the app is reported as an old row to
  remove and add again. On every Mac with `sc.features.identities`,
  `bootstrap --auths` has a step for what `privacy pending` lists and
  `--status` a row for it. Without identity apps nothing changes.

## 31 December 2026

### Changed: look at these before you update

- Login Items & Extensions ("Allow in the Background") lists each job under its
  own name, where every agent and daemon was "sh". A job now starts through a
  small script named after it, which still waits for the Nix store: your own
  home-manager `launchd.agents` and root `launchd.daemons` too. The scripts
  live in `~/Library/Application Support/system-config/launchd-jobs` and in the
  same folder under `/Library`. At the switch that brings this, every job is
  reloaded and macOS may say again that background items were added. Still
  "sh": Determinate's own `nix-installer.nix-hook`, and an agent declared
  through nix-darwin's `launchd.agents` or `launchd.user.agents` (fleet
  declares none).

### Fixed

- An identity app now becomes what macOS asks about in a pane of a tmux server
  whose starter has exited. There macOS reports every process as its own
  responsible process, under the path of the script that started the server,
  so the app's host concluded it had nothing to do: a session started "inside
  Claude Sessions" still answered to that script's `bash` in the Nix store,
  and the app's grants were not used. The host no longer asks: it takes that
  role for itself each time it starts.
- Google Chrome installs again from Google's own disk image. Its current build
  carries Finder info on every file, which the strict signature check refused:
  "Google Chrome.app is not validly signed by Developer ID team EQHXZ8M8AV",
  on every switch until Chrome was there some other way. An app whose only
  fault is Finder info is now installed with it removed, and the installed
  copy must pass the full check; a resource fork or a broken seal is refused
  as before.
- A switch that waits on the App Store now says so. `mas` prints nothing while
  the Store waits for you, and the wait came right after "sudo will prompt",
  so it looked like a hang at sudo for up to 15 minutes. The step says it is
  waiting for the App Store and not for sudo, counts the wait aloud, and when
  the Store gives no answer `pending` names the app and how to get it or
  leave it out.
- Cancelling a switch with Ctrl-C stops the command it was waiting on. A
  bounded command kept running after its switch was cancelled: three
  cancelled switches left three `mas get` behind.
- An app skipped with `sc.apps.skip` no longer fails the install step when its
  installer was already in the cache. The entry was gone from the manifest,
  so the installer was refused on every switch and a bootstrap ran the switch
  again without end. Such an installer is now said once and removed
  (`--keep` and `--adopt` leave it), and a skipped App Store app is no longer
  asked for: `pending` drops its reminder and bootstrap's App Store step
  counts it as done.
- A Chrome web app's Dock tile no longer stays "?" until the next switch.
  Chrome builds an app's shim when it likes (a first sign-in, an update) and
  names it after the page, and only a switch gave it the declared name. The
  watcher of the shims folder (`chrome-web-app-icons.sh --watch`) now names
  it first (`chrome-web-apps.sh --adopt`), then puts its icon back.

## 29 December 2026

### Changed: look at these before you update

- `phone-access` is now `remote-access`: the same commands and output, and the
  guide is [Remote access](docs/remote-access.md). `~/.local/bin/phone-access`
  stays installed as the same file, so the app on a phone and a script of yours
  that runs the old name keep working; messages now begin `remote-access:`.
- `bootstrap.sh` no longer installs Rosetta on a Mac that already has settings:
  every app and installer fleet ships is native. Set `BOOTSTRAP_ROSETTA=1` or
  run `bootstrap.sh --rosetta` if a program of yours is Intel-only. `pending`
  no longer lists it, and a first setup still asks.
- Xcode is now the very latest, beta or stable: the highest version number,
  not whatever was published last. A Mac whose Xcode is another build downloads
  that one at its next switch. The app is still named `Xcode_27_beta`, so your
  `sc.apps.skip` keeps working; `"channel": "prerelease"` and `"release"` in
  your own file behave as before.
- Python is now 3.15, the newest stable release: `python3.15` appears in
  `~/.local/bin`, `uvx` and `uv run` take it where nothing pins another, and
  `pymobiledevice3` and the Google Photos server are rebuilt on it at the next
  switch. 3.13 stays installed but gets no newer patches, and a venv of your own
  stays on it until you rebuild it (`uv venv --clear --python 3.15`).
- gcloud moves to Python 3.14, not 3.15, because its `gsutil` does not run on
  3.15. With `cloudClis` on, `python3.14` appears in `~/.local/bin` too.
- `ios-setup` (the full run) exits 1, not 0, when Eider does not confirm the
  hand-over or is not on the device, an app of yours has no install file, or an
  app did not get its notification settings. An unattended job that runs it may
  start reporting failure.
- `ios-setup` renames its records of earlier runs, and says so, when the device
  looks erased since they were made. It also leaves an empty file in the
  device's media folder to tell that by.
- `ios-setup` no longer warns that nothing backs a device up merely because
  iCloud Backup is off: a computer backup under 30 days old counts, for the
  warning and for the checklist.

### Added

- `sc.apps.iosFromAppStore` names iPhone and iPad apps this Mac should have from
  the App Store. No tool can install those, so `pending` opens the page of each
  one that is missing. A Mac that skips the NetBird package is no longer asked
  to run `netbird up`.
- `ios-setup --fresh` for an erased iPhone or iPad. A full run now begins with
  what is missing and ends with what is still yours to do. See "On a freshly
  erased iPhone" in `docs/ios-setup.md`.
- A Claude Code skill in the repository, `/build-my-fleet`: run `claude` in a
  clone and it asks a few questions, writes your own settings folder with
  `fleet-init`, checks that it evaluates and stops before the switch.

### Fixed

- A switch typed in a tmux pane that macOS refuses a folder now says why on
  screen. The line that names tmux was hidden unless you passed `--verbose`, so
  the warnings appeared without their cause. `grant-fda` in a pane no longer
  tells you to allow your terminal, which changes nothing there: it names the
  tmux app when `sc.features.identities` has installed one, and otherwise the
  plain shell (prefix, `d`).
- `ios-setup` takes the newest version from a source that lists each release as
  an entry of its own. It took the last entry, which in such a source is the
  oldest. `listed_as` and `source_url` choose between builds of one app.
- `ios-setup` tells Eider about every app one of your sources lists, also those
  installed from an `.ipa` of your own and when only the Eider stage runs, so
  Eider's Updates tab follows them.
- `fleet memory add` no longer replaces a project's whole memory index with one
  line when the index is in a cloud folder that refuses to open it. It stops,
  writes nothing and names the file to download.
- The Xcode download asks `xcodes` for the version that was found. A final
  release used to be asked for as a prerelease, which fetched an older Xcode.

## 28 December 2026

### Changed: look at these before you update

- tmux (`terminalTmux` or `remoteShell`): each pane has a title line above it,
  so a pane is one row shorter. The bottom line counts the Claude Code panes
  that need you, are working or are done, and Terminal tabs are titled from
  the session and its active pane.
- The flake's Terminal profile no longer puts the running command, its
  arguments or the Command key in window and tab titles. A title you liked
  from that is gone; a copy of the profile keeps your own settings.
- Three new keys: Option + `s` picks a pane, Option + `a` goes to the next one
  that needs you, Option + `=` tiles. Inside tmux, zsh no longer gets
  Option + `s` or Option + `a`.
- Claude Code's status line is one row in a small tmux pane (under 30 rows, or
  under 40 in a split window); a limit at its warning colour stays in it.
  `SC_STATUSLINE_FULL=1` keeps the full block. Outside tmux and in a large pane
  it is as before.

### Added

- `sc.features.phoneApproval`, off unless you turn it on: approve a waiting
  `sudo` from your phone with Face ID, with no password stored or typed
  ([Approve sudo from the phone](docs/phone-approval.md)). With it `sudo`
  remembers no authentication, so Watch, Touch ID and the password are asked
  every time too (`sc.phoneApproval.sudoRemembers` turns that back). The app
  also shows who seems to be asking and, for Claude Code, what the session says
  it is for. Up to eight requests wait at once, each for 90 seconds.
- With `devToolchains`, which the `recommended` preset has: the .NET 9 SDK, and
  `DOTNET_ROOT` pointing at it.
- **Stay Awake can lock the screen.** Its menu has a second mode, *Stay awake +
  lock*: work and SSH carry on behind the lock screen, and moving the lid locks
  again, as does losing the last monitor while the lid is closed. The mode you
  had stays.
- Claude Code sessions in tmux panes show `working`, `needs you` or `done`,
  set by hooks through the new `tmux-pane-state` command
  ([Terminal and tmux](docs/terminal-and-tmux.md)).
- `sc.agenticScreens.repo` names the GitHub repository Agentic Screens is
  built from. [How](docs/features.md#agent-tooling).
- [`phone-access`](docs/remote-access.md), with `remoteShell`: what can carry a
  session from a phone, a pairing URL and QR code, enrolment of the phone's
  public key, and every tmux session as JSON.
- Phone access was tested end to end from an iPhone over Tailscale with
  [Fleet Remote](https://github.com/ayush5harma/fleet-remote)
  ([Phone access](docs/remote-access.md#the-app)).
- `sc.remoteShell.networks`: name Tailscale, NetBird or both, and sshd admits
  logins only from them, the Mac itself and `sc.remoteShell.allowFrom`. Empty
  unless you set it, which leaves sshd as it was. fleet does not install or set
  up a NetBird client.
- `pending` names a chosen network that is absent, signed out, or (NetBird)
  connected with no devices offered.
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
- `claude-sessions`, where `sc.claude.archiveMode` is `"full"`: every Claude
  Code session, its subagents and tool results included, as one file in your
  Drive that can be resumed. A session is packed when it closes and at each
  switch; the first switch on a new Mac that finds Google Drive signed in
  brings back the ones Claude Code would still keep (`cleanupPeriodDays`), and
  `claude-sessions --restore <words of its title>` an older one.
  `erase-readiness` counts the sessions not packed yet.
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

### Fixed

- **The first switch on a second Mac no longer fetches settings one file at a
  time.** `bootstrap.sh` asks iCloud for the whole settings folder before it
  waits for the first file.
- `phone-access remove-key`, once installed, could not find the
  key sync (only the checkout's file name was tried), so a withdrawn key stayed
  in `~/.ssh/authorized_keys` until `sync-ssh-keys` was run by hand. A
  `sync-ssh-keys` run by hand with no folder now reads the declared one
  instead of a retired location.
- Agentic Screens was never built or updated on a Mac whose settings are plain
  files in a cloud folder: the repository's owner was read from the git
  address of your flake, and such settings have none. Set the option above.
- A Codex delegate (`agent-arm`) now runs at the effort the router chose. It
  used to start at whatever `~/.codex/config.toml` sets.
- A slow agy login is no longer treated as a refused one. `fleet quota collect`
  keeps the last reading, says how old it is, and waits (15 minutes, doubling
  to 120) before asking that login again. `agy-profile check` exits 124 when
  one of its own time limits runs out, and `agent-arm` says "timed out". A
  delegated run skips a login that is backed off and says so;
  `fleet quota collect --now` asks it again at once. After three timeouts in a
  row `fleet quota show` and `pending` say it may need sign-in. A keychain
  probe that times out in `agy-profile run`, `pin`, `list` or `doctor` is no
  longer reported as signed out, and `agent-arm` moves to the next candidate.
- `agent-arm --list` now shows the model the router picks for each role (or
  `none`/`hold`), not the declared tier, so the two no longer disagree.
  `model-brain show` says its brain and tiers are the unrouted defaults.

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
