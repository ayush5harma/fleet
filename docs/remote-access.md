# Remote access

Attach to this Mac's tmux sessions from an iPhone or iPad: over SSH, with a key,
and only across a private network you choose. `remote-access` is the one command
for it, and what an app on the phone talks to.

It needs `sc.features.remoteShell` (Remote Login, key-only, and the tmux server
started at login). Without it the command is not installed.

## Choose a network

Until you do, sshd admits logins from any address, and `remote-access` has no
network to report or pair over. Set it, with one of these lines:

```nix
# hosts/<hostname>/default.nix
sc.remoteShell.networks = [ "tailscale" ];
sc.remoteShell.networks = [ "netbird" ];
sc.remoteShell.networks = [ "tailscale" "netbird" ];   # both
```

sshd then admits logins only from the networks named (and from the Mac itself),
so SSH from your local network stops working unless you add it to `allowFrom`,
below.

| Network | What it takes |
| --- | --- |
| `tailscale` | `sc.features.tailscale = true;`, a switch, then `sudo tailscale up --accept-dns=false`. |
| `netbird` | Your organisation's NetBird client, installed and signed in by you. fleet never installs, configures or signs it in; it only asks the client what it says. |

Both give devices addresses in `100.64.0.0/10`, so that one range is what sshd
admits for either (plus Tailscale's IPv6 range). NetBird's IPv6 overlay is not
included. A range of your own, such as a home LAN:

```nix
sc.remoteShell.allowFrom = [ "192.0.2.0/24" ];
```

## NetBird: what to check when two devices do not see each other

- **Connected is not the same as reachable.** Two devices can each say
  "Connected" and still not reach each other: the NetBird server links only the
  devices that one of its access policies connects. Look at the Peers list on
  both. If neither lists the other, only the server's administrator can change
  it.
- **A posture check can hide every device.** A server can require something of
  a computer, for example that a named process is running. A Mac that fails the
  check stays connected and is offered no devices (`0/0` peers), and
  `remote-access status` and `pending` say it is connected with no devices
  offered. fleet never works around such a check.
- **NetBird's App Store app is invisible to fleet.** `remote-access` reads
  NetBird's state from the `netbird` command, which that app does not have. So
  fleet reports the client as not installed while the app is connected, and
  `pair` puts no NetBird address in its URL. sshd still admits NetBird's
  addresses when `sc.remoteShell.networks` lists `netbird`, because the range
  is the same.
- **One VPN at a time.** An iPhone runs one, so a phone uses Tailscale or
  NetBird at a given moment, not both.

## Check, pair, enrol

```sh
remote-access status     # exit 0 when a network is up and sshd answers
remote-access doctor     # the same, with the fix for each problem
remote-access pair       # a fleet-remote:// URL, and a QR code
```

`pair` prints this Mac's user, port, each network's address and name, and the
SHA256 fingerprints of its SSH host keys, so that the app can refuse a
different machine from the first connection. It holds no secret.

The phone makes its own key pair and keeps the private half. Copy its public
key on the phone and, with Universal Clipboard, run on the Mac:

```sh
remote-access add-key --clipboard     # or: pbpaste | remote-access add-key NAME
sync-ssh-keys                        # puts it in ~/.ssh/authorized_keys
remote-access keys                    # every key in the folder, with its fingerprint
remote-access remove-key NAME         # or SHA256:...
```

Accepted: `ssh-ed25519`, ECDSA (nistp256, 384, 521), the security-key forms
`sk-ssh-ed25519@openssh.com` and `sk-ecdsa-sha2-nistp256@openssh.com`, and
`ssh-rsa` of 2048 bits or more. Options and certificates are refused.

The key is kept as `authorized_keys.d/NAME.pub` in your SSH folder
(`SC_SSH_DIR`), which is what `sync-ssh-keys` builds `authorized_keys` from,
taking every line of every file. A switch runs that sync only with
`sc.features.sshKeySync`; `add-key` says so when it is off.

### A lost phone

```sh
remote-access keys                    # find its fingerprint
remote-access remove-key SHA256:...
```

`remove-key` deletes every file in the folder that holds that key (a conflict
copy such as `phone 2.pub` included), rebuilds `authorized_keys` when
`sshKeySync` is on, and says `Removed` only after it has seen the key gone from
that file. Otherwise it exits non-zero and says what is left to do: the sync
never writes an empty file, so withdrawing your only key means deleting its line
by hand.

**Other Macs that share the folder still accept the key until their own next
sync.** Run `sync-ssh-keys` on each (or `nix-switch`), and remove the phone from
the private network, which shuts it out at once.

## The app

[Fleet Remote](https://github.com/ayush5harma/fleet-remote) is the companion app
for iPhone and iPad: it lists the tmux panes and attaches to one. It is not in
the App Store; its README says what it needs and how to install it.

To pair a phone that is new to this Mac, with a network chosen
([above](#choose-a-network)):

1. In the app, tap **+** and **Copy This Device's Key**.
2. With Universal Clipboard, run on the Mac `remote-access add-key --clipboard`,
   then `sync-ssh-keys`.
3. On the Mac, run `remote-access pair`, and scan the QR code with the app. The
   app checks the Mac's host key against the fingerprints in the code, logs in
   with a key held in the phone's Secure Enclave, and attaches to the pane you
   pick.

A key that is not enrolled yet is refused: "The Mac does not accept this
device's key yet". Do step 2, then try again.

Tested: pairing over Tailscale from a real iPhone (by the code) and a real iPad
(by a link). Not tested: NetBird from one device to another, which the network
available did not allow. The
[app's README](https://github.com/ayush5harma/fleet-remote#what-was-tested)
says what was tried in each version.

## Approve sudo from the phone

With `sc.features.phoneApproval`, off unless you turn it on, a `sudo` waiting
on the Mac appears in the app and Face ID approves that one request, with no
password stored or typed: [Approve sudo from the phone](phone-approval.md).

## What an app uses

Over SSH, with the pinned host key:

```sh
~/.local/bin/remote-access sessions --json          # exec, no terminal needed
~/.local/bin/remote-access attach 'TARGET'          # exec WITH a terminal (ssh -t)
```

`TARGET` is a session's whole name or its id, `@window` or `%pane`; quote it,
since a session id is `$0`. `attach` starts the tmux server in the login session
first when there is none, so that Claude Code finds its Keychain, and never
starts one any other way.

| Exit | `sessions --json` | `attach` |
| --- | --- | --- |
| 0 | The document is on stdout; with no server, `sessions` is `[]` | Detached, or the session ended |
| 1 | The server did not answer, or could not be read; reason on stderr | No server, no session of exactly that name or no such id, or no terminal was requested |
| 2 | Unknown argument | No `TARGET`, or an unknown option |
| 127 | The command is not installed (`remoteShell` off) | The same |

The full path works whatever the account's login shell is. With zsh, the macOS
default, a non-login SSH command also finds `remote-access` by name, because
`/etc/zshenv` puts `~/.local/bin` first on its `PATH`.

The command was `phone-access` until 29 December 2026.
`~/.local/bin/phone-access` is still installed and is the same file, so an app
that runs that path keeps working. A new app should run `remote-access`.

### The pairing URL

`fleet-remote://pair?v=1&host=...&user=...&port=22&...`. Every value is
percent-encoded, all but letters, digits and `-_.~`, so a fingerprint's `:`,
`+` and `/` arrive as `%3A`, `%2B` and `%2F`. `pair` needs a chosen network that
gives this Mac an address or a name, and exits 1 otherwise.

| Parameter | Value |
| --- | --- |
| `v` | `1` |
| `host`, `user`, `port` | This Mac's fleet host name, the account and the SSH port |
| `tailscale.address`, `tailscale.dnsName`, `netbird.address`, `netbird.dnsName` | Each chosen network's IPv4 address and name, in the order of `networks`, left out when the client gives none |
| `hostkey` | `SHA256:...`, repeated once for each host key, ed25519 first |

### `sessions --json`

```json
{ "version": 1,
  "host": "testhost",
  "networks": [
    { "name": "tailscale", "state": "up", "address": "100.64.0.10", "dnsName": "testhost.example.ts.net" }
  ],
  "sessions": [
    { "id": "$0", "name": "main", "attached": false,
      "windows": [
        { "index": 0, "name": "zsh",
          "panes": [
            { "id": "%0", "title": "fix the parser", "command": "claude", "state": "working",
              "activity": 1798398641, "width": 90, "height": 30 }
          ] } ] } ] }
```

- `networks` lists the chosen networks only. `state` is `up`, `down`,
  `signed-out`, `absent` (no client here) or `no-peers`; only `up` carries a
  session. `address` and `dnsName` can be `null`.
- Sessions are ordered by name, windows by index and panes by their position.
  With no tmux server, `sessions` is `[]`.
- `state` of a pane is its tmux option `@fleet_state` when that is `working`,
  `needs-you` or `done`, else `null`. Control characters are left out of every
  name, title and command.
- Titles, names and commands are the real strings: tmux prints a backslash
  doubled, and the doubling is undone here.
- `activity` is in seconds since 1970 and is the pane's **window's** last
  activity: tmux keeps none per pane.

A field may be added without changing `version`; renaming one or changing its
type raises it.

## Security

- **Keys only.** Password and keyboard-interactive logins are off, and only the
  primary user may log in.
- **Only from the private network, once you choose one.** sshd's `AllowUsers`
  admits the chosen networks' ranges, `allowFrom` and this Mac itself. It decides who may log in,
  not who may connect: sshd still answers on every address, and this is not a
  firewall.
- **The range is shared.** `100.64.0.0/10` is also the carrier-grade NAT range,
  and while both clients run, choosing either network admits the other's devices
  too. A key is still required.
- **The phone pins the host key** from the pairing URL.
- **Nothing new listens.** No server or port is added: Remote Login, and tmux
  on its local socket.
- **An enrolled key is a full shell as you.** Remove the key of a lost phone,
  and remove the phone from the private network.
- **Before the first login after a restart**, a Mac with FileVault offers
  password unlock over SSH, and none of the above applies to it: macOS cannot
  read its SSH configuration until the disk is unlocked
  (`man apple_ssh_and_filevault`).
