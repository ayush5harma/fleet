# Approve sudo from the phone

A `sudo` waiting on the Mac, in a tmux pane or inside a Claude Code session
with no terminal, appears on your phone. Face ID approves that one request,
and that one command: sudo keeps no memory of it. Off unless you turn it on.

No password is stored on the phone or typed into a pane. Any program in a pane
can print a `Password:` prompt and keep what is typed into it, and your login
password also opens the keychain and the disk. Here the phone signs the exact
request with a key that never leaves its Secure Enclave, and a PAM module in
sudo's stack checks the signature against a public key only root can write.

## Turn it on

It needs [remote access](remote-access.md) and fleet's sudo stack:

```nix
# hosts/<hostname>/default.nix
sc.features.remoteShell = true;
sc.features.sudoTouchId = true;
sc.features.phoneApproval = true;
```

After the switch, `sudo` asks in this order: the phone, Apple Watch (where
`watchIdSudo` is on), Touch ID, the password. The phone is asked only while it
is listening and a key is enrolled; otherwise that step passes at once. sshd
also gains a keepalive (`ClientAliveInterval 15`, three tries) for every
session, so that a phone that drops off the network stops counting as
listening.

### `sudo` then asks every time

The feature also installs `Defaults timestamp_timeout=0`
(`/etc/sudoers.d/zz-fleet-phone-approve`, checked by `visudo` at the switch), so
that an approval is not remembered for the next command. sudo has one memory
for every way of authenticating, so **Apple Watch, Touch ID and the password
are asked for every `sudo` too**. `nix-switch` asks at activation instead of at its
start, `install-apps` and `bootstrap.sh` ask for each command of theirs, and
`tools-update` run by hand can no longer use a ticket to reclaim files root
owns (it prints the command instead).

```nix
sc.phoneApproval.sudoRemembers = true;   # sudo's own five minutes again
```

With that, an approval also covers every further `sudo` in that terminal (or,
with none, from the same parent process) for five minutes, and nobody is asked.

## First run

The module has run inside Apple's `sudo` on one Mac (29 December 2026, with
Fleet Remote on an iPhone): its log holds approvals, a deny, a Ctrl+C and a
phone that went away. That is one Mac and one build of macOS, and the tests in
this repository never run a real `sudo`. Until you have been through this list
on your own Mac, treat it as untested there.

First open another terminal window, run `/usr/bin/sudo -i` there and leave it: that root
shell is your way back. If `sudo` misbehaves, type this in it:

```sh
rm -f /etc/pam.d/sudo_local /etc/sudoers.d/zz-fleet-phone-approve
```

`sudo` is then as macOS ships it, asking for your password. Set
`sc.features.phoneApproval = false;` and run `nix-switch` as yourself, in an
ordinary window, which also puts Touch ID and the Watch back. Never run
`nix-switch` from the root shell; it refuses root.

Then enrol the phone, compare its fingerprint from that root shell
([Enrol a phone](#enrol-a-phone)) and, with the app open:

1. **Approve.** `sudo true` shows on the phone with that command; approve it,
   and `sudo` returns with no password asked. If nothing shows, look for
   `cannot-read` in the log (step 6) and stop there.
2. **Once only.** `sudo true` again shows a second request.
3. **Deny.** Deny it: the next method (Touch ID or the password) asks.
4. **Ctrl+C** while it waits: the wait ends within a second or so.
5. **No listener.** Close the app: `sudo true` behaves as before, at once.
6. **The log.** `remote-access approvals log` names each of the above.

Only then close the root shell.

## Enrol a phone

Copy the phone's approval public key from the app (an `ecdsa-sha2-nistp256`
line; it is not the key the app logs in with). Then, at the Mac:

```sh
/usr/bin/sudo /run/current-system/sw/bin/fleet-approver add my-phone --clipboard
```

Type it as it stands. `fleet-approver` is `remote-access approver` in root's own
copy, in the system profile while the feature is on: it starts with an empty
environment and reads nothing of yours. `~/.local/bin/remote-access` is yours to
write, so any program of yours could put its own script there for `sudo` to
run; as root it refuses to enrol or remove from there.

**Your shell stays a limit.** An alias or a function named `sudo`, or anything
else in your shell's start files, sees what you type before `sudo` does, and
the full path only makes that harder. Hence a fresh window for this, and the
comparison in a root shell below.

The command takes the key once into a file of root's that sudo does not read
yet, shows its fingerprint without the last 12 characters, and asks you to type
them **as the phone shows them**. Only then does the key get its name. That
catches a key that something put in the clipboard or the pipe in place of the
phone's. It does not by itself catch a program that can also type into your
terminal, which knows how its own key's fingerprint ends. So `approver add`
refuses under tmux or screen, and in a terminal that any other program is on:
use a new Terminal window, and where new windows open into tmux
(`sc.features.terminalTmux`) detach first (the prefix key, then `d`).

The window itself must be held by a terminal it knows, judged by the program's
real path and not by its name: Terminal, or iTerm or Ghostty in
`/Applications` with their own signatures (the list is `TERMINAL_APPS` in
`scripts/remote-access.sh`). Anything else is refused, ssh and editors'
terminals included.

It cannot see a program that macOS lets drive Terminal or the keyboard
(Automation or Accessibility), which can type there from outside. And where it
cannot tell what is on the terminal, it refuses.

**So the comparison that counts is one you make yourself, somewhere the
enrolling window cannot draw on.** Before enrolling, open a second window and
run `/usr/bin/sudo -i` there: it takes root's start files, where `sudo -s` would
run yours as root. Afterwards, in that root shell, read the key from the file
`sudo` reads:

```sh
/usr/bin/ssh-keygen -lf /var/db/fleet-approve/approvers/my-phone.pub
```

Compare all of it with the phone's, not what the enrolling window printed: a
program that can type there can also write there. If any of it differs, remove
that file in the root shell. `ls /var/db/fleet-approve/approvers` there names
every key that can approve.

The name is `a-z`, `0-9` and `-`; a key already enrolled under another name is
refused. `status` and `pending` say when the feature is on and no phone is
enrolled.

This is the one way to enrol: a key copied into `approvers/` by hand is checked
by nobody. `remote-access approver list`, without `sudo`, shows what was
enrolled, and `ls /var/db/fleet-approve/approvers` shows it without that
script.

## Remove a phone

```sh
/usr/bin/sudo /run/current-system/sw/bin/fleet-approver remove my-phone
```

A removed key approves nothing from that moment. For a lost phone also remove
its login key and take it off the private network
([A lost phone](remote-access.md#a-lost-phone)). Turning the feature off takes
the module out of sudo at the next switch, with the sudoers rule and everything
in `/var/db/fleet-approve` but `approvers/`. **The enrolled keys stay**: the
switch that turns it on again names each one, and they approve at once.

Only a switch to a generation that has this feature, turned off, cleans up.
Going back to one without it (a rollback, or a checkout from before it) leaves
`/etc/sudoers.d/zz-fleet-phone-approve`, so `sudo` goes on asking every time,
and leaves `/var/db/fleet-approve`. Turn the feature off and switch first, or
remove the rule by hand with `sudo rm /etc/sudoers.d/zz-fleet-phone-approve`.

## What happens at a sudo

1. No phone enrolled or listening: nothing, and the usual methods follow.
2. Otherwise the request is written and the module waits up to 90 seconds,
   long enough to look at one of several. An owner at the Mac with the app open
   presses Ctrl+C to go straight to Touch ID. Claude Code gives a Bash command
   two minutes unless it asks for more, so a `sudo` approved late still has
   about 30 seconds to run: for a longer command, answer early or have the
   session allow it longer.
   Nothing is printed in the terminal while it waits.
3. Approve: `sudo` runs the command. Deny, a bad answer, no answer or a phone
   that goes away: the usual methods follow. A Deny does not stop `sudo`; it
   only withholds the phone's approval.
4. Ctrl+C ends the wait within a second, and `sudo` goes on to its next
   method. Press it again at the password prompt to end `sudo`.

What was found about Ctrl+C: `sudo` blocks SIGINT and SIGQUIT while it
authenticates and unblocks them only while it reads a password (read in the
source of sudo 1.9.17p2, `plugins/sudoers/auth/sudo_auth.c`; Apple's build was
not measured). So a Ctrl+C there does not interrupt anything by itself. The
module looks for the pending signal every 200 ms, and for HUP and TERM, then
removes its request and steps aside. It changes no handler or mask, so the
signal is still `sudo`'s to act on when it unblocks it.

**Editing files.** Under the name `sudoedit` (a link of that name is enough),
`sudo` edits files, and its command line need not say so: macOS takes the name
from the file that was run, not from `argv[0]`. No phone is asked then; the log
says `not-run-as-sudo`, as it does for a link by any other name. `sudo -e`, or
`--edit`, does ask, with the option in `argv`.

A Claude Code session with `claudeSudoSession` raises its administrator dialog
only when no phone is listening. While a grant from an earlier dialog lasts,
`sudo` needs no authentication, so neither the phone nor anything else is asked.

## Read the request before you approve it

- **It is the command as typed, not the file that will run.** A bare name such
  as `brew` is looked up in the `PATH` of whoever ran `sudo` (macOS sets no
  `secure_path`), so `env.PATH` decides which file that is. A script is
  approved by its path, and can change before it runs. What is piped into a
  command (`curl ... | sudo sh`) is not shown.
- `sudo -s`, `sudo -i` or a `sudo` of an interpreter hands over a root shell;
  `sudo -v` approves nothing further, unless `sudoRemembers`.
- **The environment can change what an approved command does.** `sudo` keeps
  `HOME`, `EDITOR`, `VISUAL` and `PATH`, so `sudo visudo` runs `EDITOR` as
  root and `sudo git` reads `$HOME/.gitconfig`, which can name programs to run.
  `sudo -e` takes its editor from `SUDO_EDITOR`, `VISUAL` or `EDITOR`, and what
  that editor leaves is written as root.
  The request shows those five in `env`. It does not show the rest of what
  `sudo` keeps (Apple's `/etc/sudoers` lists `SSH_AUTH_SOCK`, `TZ`, `DISPLAY`,
  `XAUTHORITY`, the locale variables and more), and `-E` or `--preserve-env`
  on the command line carries variables that are not shown either.
- **What the caller chooses:** `argv`, `env`, `cwd`, `parent`, `pane` and,
  by opening a terminal of its own, `tty`. They are information, not proof.
  `user`, `uid`, `host`, `created` and `expires` are not the caller's to set.
- When the command line, the environment, the directory or the parent cannot be
  read whole, the phone is not asked: a variable set twice, a directory since
  deleted, `--preserve-env=A,B` (which `sudo` splits where it stands). The log
  says `cannot-read`.
- With `sc.phoneApproval.sudoRemembers`, `sudo` remembers the approval for five
  minutes ([above](#sudo-then-asks-every-time)).

## Who can do what

| Who | Can | Cannot |
| --- | --- | --- |
| Someone holding the phone | Log in as you, if the app lets them ([Security](remote-access.md#security)); deny requests | Approve without passing the app's Face ID check for each signature |
| A program running as you, in a pane or anywhere | Run its own `sudo` and hope you approve it unread; read your pending requests; deny them; hold the listener lock so that a `sudo` waits out its timeout | Approve anything, or make your approval of one request count for another (unless `sudoRemembers`): the module hashes the bytes it wrote, not the file |
| A replaced `remote-access` or a rewritten request file | Show the phone something else | Turn that signature into an approval: it matches no request |
| Someone replaying an answer | Nothing: each `sudo` has a new id and nonce, and an answer is deleted once read | |
| Another account on the Mac | Stop approvals from working, by creating your lock file or an answer's name before you do | Read your requests, approve them, or make your `sudo` wait for a phone that is not there |
| Root, or anything already running as root | Everything, as before | |

The phone holds no password, and the Mac stores only public keys.

## What it does not cover

- macOS's own administrator dialogs (System Settings, installers, the Claude
  Code sudo dialog): they do not go through sudo's PAM stack.
- `su`, `login`, ssh key passphrases and keychain prompts.
- `sudo -n`, a `NOPASSWD` rule (the Claude session grant is one) and, with
  `sudoRemembers`, a remembered approval: none of them authenticates, so nothing
  is asked.

## The audit log

```sh
remote-access approvals log     # the last 50, from the last 24 hours
remote-access approvals list    # the requests waiting now
```

One line per request: its id (`-` when nothing was written), the user id, the
result (`approved`, `denied`,
`expired`, `listener-gone`, `interrupted`, `bad-signature`, `unknown-key`,
`bad-response`, `too-many-pending`, `cannot-read`, `not-run-as-sudo`,
`error`), the approver's name and the first
200 bytes of the command. The signature is never logged. Reading it needs an
administrator account. It comes from the unified log, which macOS keeps for a
limited time.

## Protocol, version 1

What the module, `remote-access` and the app agree on. A change to any of it
raises `v`.

### The state directory

`/var/db/fleet-approve`, root:wheel 0755, made at the switch.

| Path | Mode | Holds |
| --- | --- | --- |
| `approvers/NAME.pub` | root:wheel 0644 in a 0755 directory | One line, `ecdsa-sha2-nistp256 <base64> [comment]`, at most 1024 bytes. `NAME` is `[a-z0-9][a-z0-9-]{0,40}` |
| `requests/ID.req` | the invoking user, 0400, in a root 0755 directory | One request, written by the module |
| `responses/ID.rsp` | the invoking user, in a root 1733 directory | One answer |
| `listeners/UID.lock` | the user, 0600, in a root 1777 directory | Held with an exclusive `flock` for as long as a phone listens |

### The request

One line of UTF-8 JSON ending in a newline, its keys in this order:

| Key | Value |
| --- | --- |
| `v` | `1` |
| `id` | 32 lowercase hex digits, the file's name |
| `nonce` | 64 lowercase hex digits, random |
| `created`, `expires` | Seconds since 1970, by the Mac's clock, which alone decides when a request has expired |
| `host` | This Mac's fleet host name, as in the pairing URL: a name to show, never an identity |
| `user`, `uid` | Who ran `sudo` |
| `pid` | `sudo`'s own process id, from the kernel: where `watch` starts looking for who asks |
| `service` | `"sudo"` |
| `tty` | `/dev/ttys003`, or `""` with no terminal |
| `cwd` | The working directory |
| `argv` | `sudo`'s own command line, `argv[0]` included: at most 64 items and 4096 bytes in all |
| `env` | An object, `{}` when empty, of those set among `HOME`, `EDITOR`, `VISUAL`, `SUDO_EDITOR`, `PATH`, in that order; `HOME` only when it is not the account's home directory. Its values are at most 4096 bytes in all: the one that passes it is cut, and those after it are `""` |
| `truncated` | `true`, present only when `argv` or `env` was cut |
| `pane` | `TMUX_PANE` when it is `%` and digits, else `""` |
| `parent` | The name of the parent process, as the kernel keeps it (at most 32 bytes) |

Control characters and characters that show nothing or reorder text (bidi
marks, zero widths, soft hyphen, fillers, variation selectors, tags and
Unicode's other default-ignorables) are written as `\u` escapes, above U+FFFF
as a surrogate pair, and a byte that is not UTF-8 becomes U+FFFD, so nothing
raw and invisible stands in the file. A JSON parser turns the escapes back into the
characters, so an app shows them as visible marks, and shows the items of
`argv` apart from each other.

### The answer

One line of JSON, at most 4096 bytes, with no key but these and each once:

```json
{"v":1,"id":"<id>","decision":"approve","key":"SHA256:<43 characters>","sig":"<base64>"}
{"v":1,"id":"<id>","decision":"deny"}
```

Strings are printable ASCII; the only escapes read are `\/`, `\\` and `\"`.
`key` is the fingerprint as `ssh-keygen -l` prints it. `sig` is an ECDSA P-256
SHA-256 signature, X9.62 DER, in base64. The file must appear whole (write it
under another name, then rename).

The signed message is these bytes, where the hash is the SHA-256 of the request
file exactly as it is, its newline included, in lowercase hex:

```
fleet-approve-v1\n<id>\n<hash>\napprove\n
```

The module accepts it only from the invoking user's own regular file with one
name (no hard link), with a key in `approvers/`, up to `expires`. It deletes the request and the answer
before it returns. A user has at most eight requests waiting.

### For the app

```sh
~/.local/bin/remote-access approvals watch --json [--key=SHA256:...]   # exec, stdin kept open
~/.local/bin/remote-access approvals respond        # exec, one answer on stdin
~/.local/bin/remote-access approver list --json     # who can approve
```

`~/.local/bin/phone-access`, the command's name until 29 December 2026, is the
same file and takes the same three.

`approver list --json` prints an array, `[]` when nothing is enrolled, of
`{"name":"my-phone","fingerprint":"SHA256:...","added":<seconds since 1970>}`.
`fingerprint` is `null` for a file that is no key. An app should show its owner
every entry whose fingerprint is not this device's.

`watch` prints `{"heartbeat":<seconds since 1970>}` at once and every 15 s, and
`{"id":"...","request":"<base64 of the file's bytes>"}` once for each request,
those already waiting included. A heartbeat's time is the Mac's clock as it
sends it: count down to `expires` from that, not from the phone's clock. It
ends when its stdin does, which frees the lock. Its exit status:

| Status | Means |
| --- | --- |
| 0 | The input ended |
| 2 | Not a command this `remote-access` knows |
| 3 | Phone approval is not on for this Mac |
| 4 | This user already has a watcher |
| 5 | The key given with `--key` is not enrolled. Without `--key` the key is not checked |
| 1 | Anything else, with the reason on stderr |

After the requests, within about a second, `watch` prints one more line for
each, saying who seems to be asking:

```json
{"about":"<id>","tool":"Claude Code","session":"<name>","pane":"<session:window.pane>","title":"<pane title>","why":"<text>"}
```

Every value is a string, `""` for what it cannot find, at most 128 bytes (`why`
200), escaped as the request is. `watch` starts from the request's `pid`, which has
to be a `sudo` that started no later than the request, and walks up. `tool` is
the nearest of Claude Code, `Codex` or `agy` above it. `session` is the name
Claude Code wrote in `<config>/sessions/<pid>.json` for that process, in a
`~/.claude*` folder. `pane` and `title` are the tmux pane of the first terminal
from `sudo` upward, so a session in the background names none. Nothing of a
prompt or a transcript is read.

`why` is the description Claude Code gave with the Bash call that ran `sudo`:
**what the session says it is for, not proof of it.** A hook
(`claude-sudo-why`, installed while the feature is on) keeps, for a command
with `sudo` in it, the session's id, that description and a hash of each
`sudo`'s arguments, in `~/.cache/fleet/sudo-why` (yours alone), until the call
ends; one that was refused or interrupted stays until an hour has passed and a
later call with `sudo` sweeps it. Never the command, a prompt or a transcript.
The hash is unsalted: whoever can read that folder can test a guess at the
arguments against it. `watch` says `why` only when exactly one kept call of
that session has a `sudo` with the request's own arguments, and the asking
`sudo` is the call's shell or its child. A later call of the session retires
the earlier ones, except for a `sudo` whose shell was already running. It is
`""` otherwise: while a call of the session has a `sudo` that cannot be read
(built from a variable, a glob, a `~` or a substitution, run through another
command, or in a command with a here-document), for a `sudo` run by a script,
two calls that could both have made it, a request that was cut, and always for
Codex and agy.

**It helps to tell requests apart and proves nothing.** The names come from
files, process names and tmux, which any program of yours can change, so a
request can be made to look like another session's. The signature covers the
request alone, and an app shows these beside it, never in place of it. Two
sessions can go by one name: the pane tells them apart.

When a request it printed stops waiting, however that happens, `watch` prints
`{"gone":"<id>"}` within about a second: once for each id, and only for ids it
printed on this watch. A `sudo` killed outright leaves its file behind, and is
then told when its time passes. The line is information, not proof. It carries
nothing but the id, and an app may only close or mark what it shows with it,
never approve. It is not the outcome: that stays in the module's log, and the
answers' directory is written by the user's side. An app knows what it answered,
and `respond` exiting 0 is not `sudo` accepting the answer.

`respond` exits 0 once the answer is in place and 1, with the reason on stderr,
when it is not. It does not check the signature: the module does.

An app must:

- hash the bytes it decodes and shows, and never sign a hash sent by the Mac;
- check that `id` matches, `service` is `sudo` and `expires` is ahead;
- tell Macs apart by the pinned ssh host key, never by `host`. Comparing
  `host` with the name paired under still catches a request passed on from
  another Mac, which cannot be renamed without breaking its signature, but two
  Macs may go by one name;
- ask for Face ID for every signature;
- say plainly when a request is `truncated`; an empty value in `env` may then
  be one that was cut away, not one set to nothing;
- word `sudo -e` or `--edit` (also inside a group such as `-He`) as editing
  files, not as running a command;
- warn when `argv` has `-E` (also inside a group such as `-HE`) or
  `--preserve-env`: variables then reach the command that the request does not
  show;
- show `env` with the command, and show hidden characters as visible marks.
