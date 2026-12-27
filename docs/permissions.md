# Privacy permissions: one app for each thing that asks

macOS privacy (Full Disk Access, Accessibility, Screen Recording, the folders
it asks about) gives a permission to the *responsible process*: the program
macOS holds answerable for what a process and its children do. For a command
line tool that program is often a file whose name changes:

- Claude Code is a file named after its version, `versions/2.1.354`. Each
  update is a new file, and rows called "2.1.354" pile up in the lists.
- A tmux server is its own responsible process, and its file is a path in the
  Nix store that the next rebuild replaces. tmux is in no list, so a command
  typed in a pane has no disk access.
- A scheduled job answers to `sh` or `bash`, which nothing can be granted to
  by name. A job that reads iCloud Drive is refused without a word.

With `sc.features.identities` on, fleet builds a small app for each of these,
signs it with a certificate this Mac makes for itself, and starts the tool as
the app's child. macOS then holds the app answerable: one name, one icon, one
signature, the same after every update and rebuild.

| App | What answers to it | Declared as |
| --- | --- | --- |
| tmux | Every command typed in a tmux pane, a switch run from one included | `sc.identities.tmux` |
| Claude Sessions | The Claude Code sessions the launchers start inside tmux | `sc.identities.claude` |
| Fleet | The scheduled jobs that read your cloud folders, Downloads and the Desktop | `sc.identities.fleet` |

The apps are installed in `/Applications/Fleet`. They have no window and no
Dock icon; they appear in System Settings and in the menu bar's privacy
indicator under their names.

## Turn it on

```nix
sc.features.identities = true;
```

At the next switch each app is built, copied to `/Applications/Fleet` and
signed. macOS may ask for the login password once ("codesign wants to sign
using key"): choose Always Allow. If signing cannot happen (a locked keychain,
a switch over ssh), nothing is installed, the switch says so in one warning and
everything keeps working the way it did. Nothing is ever signed ad hoc: such a
signature changes with every build and would lose its permissions each time.

Then grant each app what it needs, once:

```sh
privacy status          # what each app holds and what is missing
privacy grant           # what to grant, app by app, and where
privacy grant tmux --open    # the same for one app, and open the right list
```

In a list where the app is not shown yet, use the + button and choose the app
in `/Applications/Fleet`. `pending` lists what is still missing.

### Folders instead of Full Disk Access

macOS 27.3 and later can limit Full Disk Access to chosen folders, and for
Desktop, Documents, Downloads, iCloud Drive and a cloud drive macOS asks by
itself the first time an app reads one. `privacy grant` lists, per app, the
folders the features you turned on read (the list comes from
`scripts/lib/disk-access.sh`, the same table the switch checks its own terminal
against).

No command can read a folder permission back: macOS keeps those where nothing
may look. So the proof is a read made inside the app:

```sh
privacy grant fleet --check
```

reads each folder inside the app, says which are readable and which are
refused, and remembers the answer with its date. macOS may show its dialog
under the app's name when it does: allowing it is the grant. `privacy status`
and `pending` then report the remembered answer; they never read a folder
themselves.

## What changes for each tool

**tmux.** The `tmux-server` launchd agent runs a starter. If a server already
answers, it does nothing. Otherwise it starts the server inside the tmux app.
A new Terminal window, `tm` and an ssh login do the same before they make a
session. *A server that is already running is never restarted or moved*: it
keeps its old identity until it next starts, which is after a restart of the
Mac or after you end your sessions with `tmux kill-server`. `privacy status`
says which of the two the running server is.

**Claude Code sessions.** Inside tmux the launchers (`claude-launch`, which is
what `claude` runs, and `claude-team`) start a session inside Claude Sessions,
but only once that app
holds every permission Anthropic's own "Claude Code" entry holds. Until then
sessions answer to Anthropic's entry exactly as before, so nothing that works
today stops working because a new app was installed. Anthropic's app in
`~/.local/share/claude` is not modified, and stays what Claude Code's own
background sessions (`--bg`) answer to. `CLAUDE_TCC_INHERIT=1` still makes one
launch answer to whatever started it.

**Scheduled jobs.** The agents that read a protected folder
(`downloads-sweep`, `filing-sweep`, `resilience-backup`, `git-wip-backup`,
`claude-hive`, `archive-backfill`, `icloud-drive-mirror`) run through
`identity-run fleet`, which starts the job inside the Fleet app when it is
installed and plainly when it is not.

## Rename an app, change its icon, add one

Each identity is three values:

```nix
sc.identities.claude.name = "Claude in tmux";      # the name in every list
sc.identities.fleet.icon = ./my-fleet.svg;         # a square .svg, or a finished .icns
sc.identities.tmux.bundleId = "org.example.tmux";  # default: <owner.labelPrefix>.<key>
```

What you set wins; the fields you leave alone keep fleet's values. A new name
is a new app in `/Applications/Fleet` with the same bundle id and the same
signature, which are what macOS keeps a permission under. The app under the
old name is moved to `/Applications/Fleet/.replaced`, and the first switch
after the Mac has restarted removes it. A new bundle id is a new identity to
macOS: it starts with no permission, and the old id's rows show up in
`privacy clean`.

An identity of your own is one more entry, for a tool you start yourself:

```nix
sc.identities.backup = { name = "My Backup"; icon = ./backup.svg; };   # both are needed
```

```sh
identity-run backup /path/to/my-backup-job
```

The shipped icons are in `assets/identities/`. They are original drawings; use
your own artwork rather than another project's logo.

## Old rows

```sh
privacy clean
```

lists the rows that no longer belong to anything: rows named after one version
of Claude Code or one build in the Nix store, rows for a file that is gone,
and rows for a bundle id no app on this Mac has. Each is shown under the list
it is in, with the name the list shows. macOS does not let a command remove a
row keyed by a path (`tccutil reset` answers error -10814), so these are
removed by hand: select the row and press the minus button. The command
removes nothing itself.

## Limits

- **A first grant is always a click.** No command can give an app a privacy
  permission, and this does not try.
- **Old rows are removed by hand**, as above.
- **A running tmux server is adopted only at its next start.** Until then its
  panes answer to the tmux binary, as before.
- **A bare `tmux` typed with no server running starts one the plain way**:
  nothing stands in front of the tmux command itself. A new Terminal window,
  `tm`, the phone sessions and (with `remoteShell`) the login agent all start
  it inside the app, so this only happens after a `tmux kill-server` followed
  by `tmux` typed by hand; `tmux-server-start` first avoids it.
- **`privacy status` needs a terminal that can read the privacy database**,
  which means one with Full Disk Access. From anywhere else it says "cannot
  tell" for every permission rather than "missing".
- **Folder permissions cannot be read back**; `privacy grant KEY --check` is
  the proof.
- **The per-user permissions** (Automation, Calendars, Camera and the like)
  cannot be read back on macOS 27 either. An app asks for one the first time
  the tool inside it needs it.
- **Turning the toggle off** puts every caller back on its plain command at
  the next switch. The apps stay in `/Applications/Fleet` and their rows stay
  in the lists; move the folder to the Trash and remove the rows if you want
  them gone.

## What was measured, and what was not

Measured on macOS 27.4 with the privacy daemon's own log (2026-12-27 and
2026-12-28):

- A program started as the child of an identity app is attributed to the app's
  bundle id.
- A tmux server started detached inside the app with `tmux -D` has the app as
  its responsible process, and so does a command run in one of its panes.
- `tccutil reset <service> <path>` fails with -10814 for a row keyed by a
  path.

Not measured, because doing so needs a permission to be granted to a new app:

- that macOS shows its folder dialog under the app's name for a job started
  by launchd inside the app;
- that a process keeps its permissions when the copy of the app it runs from
  has been moved to `.replaced` by an update, and that a renamed app is
  recognised as the one the permission was given to;
- how macOS 27.3 and later record a Full Disk Access grant limited to folders
  (no such row was found in the system database on 27.4).

The mechanism is `helpers/identity-host.c` (the app's executable),
`hosts/common/identity-apps.nix` (the build), `scripts/identity-install.sh`
(the copy and the signature) and `scripts/lib/identity.sh` (where every caller
asks whether an app is there). `bash test/identities/run-all.sh` is the suite.
