# Phone access

Attach to this Mac's tmux sessions from an iPhone or iPad: over SSH, with a key,
and only across a private network you choose. `phone-access` is the one command
for it, and what an app on the phone talks to.

It needs `sc.features.remoteShell` (Remote Login, key-only, and the tmux server
started at login). Without it the command is not installed.

## Choose a network

Until you do, sshd admits logins from any address, and `phone-access` has no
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

**NetBird connected but offered no devices** (`0/0` peers) means the server's
access rules let this Mac reach nobody, so the phone cannot reach it either.
Only whoever runs the server can change that. `phone-access status` and
`pending` say so.

## Check, pair, enrol

```sh
phone-access status     # exit 0 when a network is up and sshd answers
phone-access doctor     # the same, with the fix for each problem
phone-access pair       # a fleet-remote:// URL, and a QR code
```

`pair` prints this Mac's user, port, each network's address and name, and the
SHA256 fingerprints of its SSH host keys, so that the app can refuse a
different machine from the first connection. It holds no secret.

The phone makes its own key pair and keeps the private half. Copy its public
key on the phone and, with Universal Clipboard, run on the Mac:

```sh
phone-access add-key --clipboard     # or: pbpaste | phone-access add-key NAME
sync-ssh-keys                        # puts it in ~/.ssh/authorized_keys
phone-access keys                    # what is enrolled, by name and fingerprint
phone-access remove-key NAME
```

The key is kept as `authorized_keys.d/NAME.pub` in your SSH folder
(`SC_SSH_DIR`), which is what `sync-ssh-keys` builds `authorized_keys` from. A
switch runs that sync only with `sc.features.sshKeySync`; `add-key` says so when
it is off. The sync never writes an empty file, so withdrawing your only key
also means deleting its line from `~/.ssh/authorized_keys`.

## What an app uses

Over SSH, with the pinned host key:

```sh
~/.local/bin/phone-access sessions --json          # exec, no terminal needed
~/.local/bin/phone-access attach 'TARGET'          # exec WITH a terminal (ssh -t)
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
default, a non-login SSH command also finds `phone-access` by name, because
`/etc/zshenv` puts `~/.local/bin` first on its `PATH`.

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
