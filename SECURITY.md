# Security policy

## Reporting a vulnerability

Please report security problems privately, through GitHub's private
vulnerability reporting: on
[ayush5harma/fleet](https://github.com/ayush5harma/fleet), open the
**Security** tab and choose **Report a vulnerability**
([direct link](https://github.com/ayush5harma/fleet/security/advisories/new)).
Do not open a public issue or pull request for it.

Include what you found, the file and revision, how to reproduce it, and what
an attacker could do with it. The report stays private between you and the
maintainer until a fix is ready; the advisory is then published, with credit
to you unless you prefer otherwise.

## Scope

In scope: anything in this repository that runs on a Mac it configures, in
particular

- the activation scripts, which run as root during a switch;
- the secrets pipeline (`scripts/lib/secrets.sh`, `secrets-edit`,
  `restore-secrets`, `sync-credentials`, `mcp-secret-launcher`), including
  any path by which plaintext could reach a log, a command line or a
  world-readable file;
- the installers (`scripts/fetch-installers.sh`, `scripts/install-apps.sh`),
  which download and install software, some of it as root;
- generated agent settings and MCP configuration that could grant a tool
  more than it declares;
- the remote-shell hardening (`hosts/common/remote-shell.nix`).

What the installers check before installing, so a report can say which
check failed (`scripts/lib/installer-trust.sh` has the detail):

- a vendor `.pkg`, `.dmg`, `.iso` or `.zip` entry must declare a `team_id`
  or a `sha256`, and is refused otherwise; with a team, every app is checked
  with `codesign --verify --deep --strict` against an Apple-anchored
  requirement naming it, `spctl`, and its TeamIdentifier, and every pkg with
  `pkgutil --check-signature` and `spctl -t install`. Finder info on an
  app's files is the one thing `--strict` refuses that is let through: the
  app must pass with only that test left out, and the installed copy, its
  Finder info removed, must pass the full check;
- a GitHub release with no Developer ID may instead declare
  `"trust": "github-digest"`: root reads the asset's sha256 `digest` from
  GitHub's releases API itself and installs only bytes that match it. That
  proves the file is the repository owner's upload, not that Apple notarised
  it;
- root verifies and installs a copy staged in a root-owned directory, and
  keeps its install records in `/var/db/nix-app-installer`, never in the
  user's home;
- `tools-update` installs Claude Code only after the binary matches the
  release manifest and Anthropic's Developer ID, and the AWS CLI only from a
  notarised AWS Developer ID Installer package; the Google Cloud SDK tarball
  has no published checksum or signature, so it rests on HTTPS alone;
- `nix-switch` runs only the declared clone or one of its worktrees unless
  `--this-checkout` is given, and its root block runs nothing from the
  checkout. On a Mac's first switch root also fetches the system from the
  declared binary caches; it is handed a store derivation the user has
  already evaluated and runs from `/`, so it does not evaluate or open the
  checkout there either.

## What you trust when you turn a piece on

Every toggle below except `claudeCode`, `devToolchains` and `cloudClis` carries a caution
in `hosts/common/catalogue.nix`, which `fleet-init` shows and, at its
interactive chooser, asks you to type `yes` to (an unattended run prints the
caution and goes on); none of those is in the `recommended` preset. The
exceptions have no caution of their own, and `claudeCode` and `devToolchains`
are in `recommended`; what the last two download at their newest release
happens only together with `toolsUpdate`, which carries a caution and is not
in it. The binary cache is an option, not a toggle, and none is named by
default. The shipped `personal` and `work` roles
and the `everything` preset turn most of them on, because they describe the
maintainer's own Macs: read a role before you take it. These are decisions, stated so you can make your own, and a
report that one of them is unsafe as documented is an ordinary issue.

- **This repository and the maintainer's other ones.** A starter's
  `inputs.fleet` is code that root activates, and three flake inputs are the
  maintainer's own repositories (the usage meter, the stay-awake app and the
  Safari extension), built on your Mac. `flake.lock`
  pins all of them, and `nix-switch` moves the lock forward unless you pass
  `--no-update`: read the lock's diff, or pin the inputs, if you want to
  decide when.
- **Your settings, wherever you keep them.** Root activates what they say, so
  whoever can write that folder decides what runs on every Mac built from it.
  For a folder in iCloud Drive (`cloud.config`) that is anyone signed in to
  your Apple Account and every device that syncs it, and there is no commit to
  review: use a strong password and two-factor authentication, or keep the
  settings in a private git repository, where a change shows as a diff.
- **A binary cache you name.** `sc.cache.substituters` is empty by default. If
  you add this project's cache, the Nix daemon accepts store paths signed with
  its key as it accepts cache.nixos.org's, and whoever holds that key can hand
  your Mac a system closure. The nix-community cache is on by default
  (`sc.cache.community = [ ]` drops it), and
  `FLEET_NO_CACHE=1` keeps the starter's first switch off it too
  ([what it assumes](docs/before-you-run-it.md#what-it-assumes)).
- **A trusted Nix user** (`nixTrustedUser`, off unless a role or preset
  turns it on; the `work` role and the `everything` preset do). Nix documents a trusted user as equivalent to root:
  any program running as you can have the daemon run a command as root with
  no prompt. Off, the daemon takes its settings from this flake alone.
- **Software that follows its upstream's newest release** (`toolsUpdate` and
  the toggles under it). On every switch, outside Nix and so outside
  `flake.lock`: the agent CLIs and cloud CLIs at their vendors' latest
  versions (the list above says what each download is checked against; for
  Codex, agy and Vault the checksum comes from the same origin as the
  binary, which proves the transfer and not the publisher, and the cloud
  toolbox is checked only for being a Mach-O binary); `pymobiledevice3` at
  the newest PyPI release (`devToolchains`); each MCP server
  the registry lists at the newest npm or PyPI release, resolved at the
  switch (`mcpConfigs`); wBlock built from its newest upstream tag with that
  repository's own build scripts (`wblock`); and the agent-screen helper
  built from the newest commit of the default branch of
  `ayush5harma/agentic-screens` (`safariBridge`; `scripts/agentic-screens.pin`
  is only what a Mac builds before it has asked). The last two are compiled
  on your Mac and signed with your own development identity from the login
  keychain, and the agent-screen helper is the app you then grant Screen
  Recording and Accessibility. A compromise of
  any of those upstreams reaches a Mac at its next switch. This is the
  maintainer's stated policy (everything installed follows its latest), not
  an oversight; pinning them in your own fork, or leaving the toggle off, is
  the way to decline it.
- **Remote Login** (`remoteShell`). sshd is turned on for every interface,
  with password and keyboard-interactive logins off. The macOS application
  firewall is not turned on for you, and on a network you do not control the
  port is reachable. Turning the toggle off again turns Remote Login off at
  the next switch, on a Mac whose running generation had the toggle on (run
  that switch at the Mac or inside tmux: it ends SSH sessions). A Mac that
  turned the toggle off under an older revision of fleet may still have
  sshd on with Apple's defaults, password logins included; its next switch
  says so once and changes nothing. If turning it off fails, every switch
  warns until it is off.
- **SSH keys from iCloud** (`sshKeySync`). Private keys and `known_hosts`
  are restored from a folder in iCloud Drive, and every plain public key in
  it becomes a line of `authorized_keys` (a line carrying options, a
  certificate or a `cert-authority` marker is refused). Whoever can write
  that folder (anyone who can sign in to your Apple Account, and any program
  running as you on any Mac signed in to it) can log in over SSH to every Mac
  with this toggle and Remote Login on, can replace `known_hosts` (so a
  server you trust can be impersonated to you), and can plant a private key.
- **The age key in iCloud Drive** (no toggle: `secrets-init`, and everything
  that opens `secrets.env.age`). `secrets-init` writes the age identity as a
  plain file, mode 600 and with no passphrase, into `Documents/[90] System/`
  in iCloud Drive, so that your other Macs receive it. That one file decrypts
  every secret in `secrets.env.age`. Whoever can sign in to your Apple
  Account, and any program running as you on a Mac signed in to it, can read
  it. Setting `SC_AGE_KEY` to a full path before `secrets-init` keeps it
  somewhere else; `docs/secrets.md` says what a switch then skips. A
  repository with no `secrets.env.age` has no key and none of this.
- **Claude Code's permission floor** (`claudeCode`, `claudeAutoApprove`,
  `claudeSudoSession`). The deny rules and the `claude-guard` hook stop the
  plain ways of reading a credential store or running a destructive command.
  They are string matches, not a sandbox: a path assembled at run time, a
  glob or an interpreter gets past them, a store that is not on the list is
  not covered at all, a kubeconfig handed to a tool with `--kubeconfig` is
  let through as a use, and `scripts/claude-guard.sh` lists what it does not
  catch. With `claudeAutoApprove` on, tool calls are not
  confirmed one by one. With `claudeSudoSession` on, approving one
  administrator dialog (it shows the command that asked) gives every program
  running as you password-free sudo for up to an hour.
- **Terminal pane text on disk** (`terminalTmux`). The text of every pane of a
  Terminal window's tmux session (the last 2000 lines), its directory and what
  was running in it are written to
  `~/.local/state/system-config/tmux-windows`, checked once a minute, so a
  restart can rebuild the window. Whatever was printed or typed there is in
  those files, a secret included, as is a secret passed as a command-line
  argument. Directories are 0700 and files 0600, nothing is encrypted beyond
  what FileVault does, and a backup of your home directory carries them. The
  every-minute job deletes a snapshot 14 days after its last save (a closed
  window's therefore stays up to that long; what was open when the job last ran
  starts its 14 days again after a time it was not running, so a long shutdown
  does not delete it), and only while the toggle is on:
  turning `terminalTmux` off leaves the folder, so delete it yourself.
  `touch ~/.config/system-config/no-tmux-restore` stops saving and restoring;
  old snapshots are still deleted.
- **agy without confirmation** (`antigravityCli`). `agy-settings.base.json`
  sets agy to run tools without asking and with its terminal sandbox off.
- **The Safari bridge** (`safariBridge`, `safariAutomation`). A local server
  lets agent sessions read and act in your signed-in Safari tabs.

What is still open, and known: root installs Xcode into `/Applications`, a
folder any administrator can write to, only after the signature check
described above, and nothing re-checks the bundle at each later use. That
check has no version floor either: an older, genuinely Apple-signed Xcode
passes it. A switch no longer runs `xcodebuild` or `xcode-select -s` as root
(it checks the first-launch status as you, and when the developer directory
or the first-launch tasks need root it prints the `sudo` line for you to run
once), so a swapped `Xcode.app` is not executed by root; it is still what
your own `xcodebuild` and a `sudo` you type yourself would run. When an app
this installer installed is uninstalled, root still moves aside
`/Library/Application Support/<the app's file name>`, a folder chosen by the
name alone; for an app it did not install (the unmanaged sweep) root moves
nothing under `/Library` and boots out no launchd job, and nothing keyed by a
bundle id that another installed app also carries is moved for either.
System-wide state is moved only under the bundle id root recorded when it
installed the app, and only while the bundle on disk still carries that id;
an app installed before those ids were recorded keeps its `/Library` state
when it is removed. Moving an item to the Trash, root never acts on a path
under your home that your own move refused, hands over only what root itself
owns and that holds no hard-linked file, puts a refused item back by a
plain rename, and takes nothing back once an item has been handed over. None of this has been exercised under a real root run; the
tests replace `sudo`, `chown` and the caller's uid with stand-ins.

Out of scope: vulnerabilities in the upstream projects fleet uses (nixpkgs,
nix-darwin, Home Manager, the agent CLIs, the vendor apps); report those to
their maintainers. A configuration choice that is documented and deliberate
is not a vulnerability, though a better default is welcome as an ordinary
issue.

## Supported versions

Only the latest commit on `main` is supported.
