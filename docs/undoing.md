# Undoing it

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

## Roll back one switch

```sh
sudo darwin-rebuild --list-generations
sudo darwin-rebuild --rollback                # back to the previous generation
sudo darwin-rebuild --switch-generation <N>
```

Rolling back the system also restores that generation's Home Manager files.
Tools installed outside Nix and vendor apps are not part of a generation and
stay where they are. Daily upkeep keeps the two newest system generations, so
a rollback reaches one switch back. The `nix-gc` alias is
`sudo -H nix-collect-garbage -d && nix store optimise`, which deletes every old generation, the two
newest included: after it there is nothing to roll back to. A failed build changes nothing: fix the error and run the same command.
For a lasting change, revert the commit in your own flake and switch again.

## Turn one piece off

Set its toggle to `false` in `hosts/<hostname>/default.nix` (or run
`fleet-init` again, which rewrites only its own marked block) and switch. The
module stops acting at the next switch. It does not take back what it already
wrote. Each toggle's description in
[`hosts/common/sc.nix`](../hosts/common/sc.nix) says what it does when off.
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
[What every Mac gets, whatever you choose](before-you-run-it.md#what-every-mac-gets-whatever-you-choose)
have no toggle.

## Remove the whole thing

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
