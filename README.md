# macOS System Configuration

This private Nix flake configures two Apple-silicon Macs with nix-darwin and
home-manager. It owns system packages, macOS defaults, apps, agents, shell and
editor tools, and the paths that keep each host's files in its own cloud.
The local clone on both Macs is `~/Github/system-config`.

| Role label | What its module turns on |
| --- | --- |
| `personal` | iCloud Documents and Desktop, a personal Drive for Claude data, selective VPN, Photos Backup.app from its latest macOS release |
| `work` | Work Drive Documents and Desktop, full conversation archive, Jira sprint tools |

A role is only a label a host declares in `hosts/registry.nix` (any name of the
form `[a-z][a-z0-9-]*`). When `hosts/roles/<label>.nix` exists, every host with
that label imports it and it sets the options and capability toggles
(`sc.features.*`, `sc.resilience.*`) the label stands for; a label with no file
is legal and turns nothing on. `personal` and `work` are the two labels shipped
here; the tables below say what a host gets from a capability, not from a name.

[One Flake, Two Macs](docs/architecture.html) explains the mechanisms with
visual diagrams and a host-by-host inventory. The [fresh Mac runbook](docs/fresh-mac.html)
covers prerequisites, the erase gate, bootstrap, sign-ins and verification.
Publish a final agent deliverable with
`artifact-publish --title "Descriptive Title" <file>`. It writes into this
host's declared `SC_ARTIFACTS_DIR`, keeps the folder flat, never overwrites a
different file, and adds the viewer URL beside a supported page after Drive
has assigned the file an id. Other documents, data files and images remain
published originals without a fake viewer link. Rerun a page publication when the sidecar is deferred. Keep signed
access links out of transcripts and Git; read the adjacent protected `.txt`
when a link is needed. The signed public viewer serves standalone HTML; its
owner and unsigned modes can also render Markdown.
`CLAUDE.md` and `.claude/rules/` hold the implementation decisions and measured
failure cases for contributors.

## Fresh Mac

Read the [pre-erase checklist](docs/fresh-mac.html#erase) on the old Mac before
wiping it. A clean install needs an administrator account whose short name is
the registry's `user`. Under any name that is not a host
declared in `hosts/registry.nix`, the bootstrapper asks for one of those host
names typed in full, warns that this Mac will become it, and the first switch
renames the Mac to it; a Mac that is none of them is declared first, as
[Adding a machine](#adding-a-machine) describes.

1. Sign into the personal Apple Account and enable iCloud Drive. Turn **Desktop
   & Documents Folders** off; the flake links those folders into its own filing
   tree. Wait until `brctl status com.apple.CloudDocs` reports `caught-up`.
2. Confirm that iCloud has the age key and SSH identity. During the two-Mac
   migration, they may still be at the iCloud root; the bootstrapper accepts
   either that layout or `Documents/[90] System/`. Check file metadata with
   `ls -lO` before reading an iCloud file: a `dataless` stub has no local bytes.
   Never run `secrets-init` on a Mac joining this fleet. It would create a new
   key that cannot decrypt the committed `secrets.env.age`.
3. Run the bootstrapper delivered through iCloud:

   ```bash
   bash "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Documents/[03] Reference Docs/bootstrap.sh"
   ```

   It waits for Full Disk Access, this Mac's Google Drive accounts (the work
   account on every Mac, any further account only on a Mac that declares it), Command Line
   Tools, an Apple sign-in for Xcode, Nix, the SSH restore and the private clone.
   It then builds and activates the host. Re-run the same command after an
   interruption; it resumes from the checks it can prove.
4. Finish the sign-ins and read the remaining work:

   ```bash
   bash ~/Github/system-config/scripts/bootstrap.sh --auths
   bash ~/Github/system-config/scripts/bootstrap.sh --status
   secrets-doctor
   pending
   ```

The runbook gives the exact UI steps, the commands that verify each result,
and measurements from two factory macOS guests.

For the file layout, iPhone/iPad Files Favorites, Widgy, Apple Notes and the
recorded device performance settings, check each device by hand: the Mac
configuration is rebuilt by this flake, while cloud data, device backups and
settings need verification on each device (the apple-data-recovery skill that
used to walk this was removed on 2026-11-30). A Mac
switch does not restore iPhone settings or prove that a backup completed.

The [agent workflow](docs/architecture.html#workflow) explains the agent desk, model roles, and computer control.
Each CLI resolves its own best reachable brain automatically from `model-brain.json`
(`model-brain show` says which one and why) rather than a name pinned here; Claude
runs it in Auto mode, Codex with automatic approval review, and Agy proceeds inside
its sandbox. Lower-cost workers handle bounded search, implementation and review.
[Agent settings and research](docs/agent-productivity.md) explain the modes,
selected skills and validation limits.

For a phone or iPad, use Mosh + tmux over NetBird (SSH fallback) with any SSH
client, and start `claude-session`, `codex-session` or `agy-session`. The
flake supplies SSH hardening, Mosh and tmux; authorizing the phone's key
remains per-device setup. Terminal.app is the terminal on both Macs, with a
"Warp Dark" profile and Option-key tmux splits (cheat sheet in
`.claude/rules/remote-shell.md`). See the
[remote-access steps](docs/agent-productivity.md#phone-and-ipad-access).

One `mcp-registry.json` is the source for Claude Code, Codex and agy (a host
may add servers of its own with `sc.mcp.registryLayers`);
the generator emits each client's format, permissions and server selection.
Claude's two identities retain separate native OAuth state. Agy's Atlassian,
Groww and INDmoney adapters share the existing mcp-remote cache;
Codex shares that cache for Groww and uses native OAuth for its other remote
servers. Codex and agy are enabled only on a host that declares
`sc.features.codexCli` or `sc.features.antigravityCli` (the `personal` role's
module turns both on). The Codex desktop
app and Safari panel provider follow the same toggle; the Safari MCP itself is
shared by all clients. The Antigravity IDE is not part of this fleet.
Servers that authenticate are off by default in every client. Claude Code
lists them in `/mcp` as disabled for the project; enable one there, and the
next fresh interactive launch through `claude-launch` in that project turns it
off again (not while another session is still running there). Codex takes
`-c mcp_servers.<id>.enabled=true` per invocation; the agy route is
in `.claude/rules/mcp.md`.

## Adding a machine

A Mac is one entry in [`hosts/registry.nix`](hosts/registry.nix), plus the
host-block lines `nix flake check` prints for `scripts/bootstrap.sh`. `flake.nix`
derives everything per host from it: `darwinConfigurations.<name>`, its
`nix flake check` check, the host list in the bootstrapper every switch
publishes to iCloud, and the hosts CI evaluates. The bootstrapper refuses a
Mac the registry does not declare, so the entry comes first, from a Mac that
already runs the flake.

1. Add the entry. The key is the new Mac's hostname (letters, digits and
   hyphens); the first switch renames the Mac to it.

   ```nix
   NewMac = {
     role = "personal";                    # a label of your own; hosts/roles/<role>.nix says what it turns on
     system = "aarch64-darwin";
     user = "you";                         # the admin account's short name, the same on every host
     claudeAccount = "you@example.com";    # the Google account that owns this Mac's hive, archive and artifacts
     personalAccount = "you@example.com";  # the personal Google account, named on every host
   };
   ```

   `nix flake check` names a missing, unknown or malformed field.
2. Optional: `hosts/<name>/default.nix` and `home.nix` for what only this Mac
   needs, importing `../common/default.nix` and `../common/home.nix` as the two
   existing hosts do. Without them the Mac gets `hosts/common/` and what its
   role's module turns on. A role is any label (lowercase letters, digits,
   hyphens): `personal` and `work` are the two this tree uses, each a short
   module in `hosts/roles/`. For a label of your own, write
   `hosts/roles/<label>.nix` (it sets `sc` options as defaults), or none: a
   label without a module still gates MCP servers and picks its `repos.json`
   scope, and is a git-snapshot side once that file's `sides` names its
   scopes (`clone-repos` clones those scopes on its Macs too). `git add` the
   file: the flake reads tracked files only, and an
   untracked role module is silently not applied. A role may bring MCP
   servers of its own as a registry layer its module adds
   (`hosts/roles/personal.mcp-registry.json` is the shipped one); the shared
   `mcp-registry.json` gates nothing by role. The local-only credential
   files a fresh Mac cannot recreate are declared the same way
   (`sc.credentials.files = [ { name = "npmrc"; path = ".npmrc"; } ];` in a
   role's module or a host's folder): `sync-credentials` round-trips each
   through `secrets.env.age`, and none is built in. One thing still assumes
   the two shipped labels: the layout migration with its `pending` item
   compares the label with `personal` or `work`.
3. Optional: vendor apps for this Mac alone in `hosts/<name>/app-sources.json`
   (`{"apps": {"<File>": {...}}}`, the same entry format as the root
   `app-sources.json`, whose `common/` entries install everywhere).
4. Run `nix flake check`. Its `bootstrap-block` check fails until the host
   block in `scripts/bootstrap.sh` matches the registry, and prints the lines
   to paste between the `# BEGIN host registry` / `# END host registry`
   markers: the checkout's copy is the one step 4 of Fresh Mac runs, so it
   must not lag. Commit and push, then `nix-switch` on a configured Mac. That
   switch republishes the bootstrapper with the new host in its list;
   `nix build .#bootstrap` shows the same file.
5. On the new Mac, follow [Fresh Mac](#fresh-mac) and type the new host's name.

The bootstrapper waits for the Google accounts the new host mounts: its own
`claudeAccount` and the work account (the personal Drive mounts only where it
is the host's own, the owner's decision of 2026-10-07).

### From a flake of your own

`nix flake init -t github:ayush5harma/fleet` writes a small flake
([`template/starter/`](template/starter/README.md)) that keeps only your
`registry.nix`, `owner.nix` and `hosts/<name>/`, and builds them with
`fleet.lib.mkFleet { registry; owner; hostsDir; rev; shortRev; }`, the same
function this flake builds its own hosts with. A host's files import
`darwinModules.default` and `homeModules.default` (everything
`hosts/common/` holds) or slices of them by file name (`sc` and
`mcp-registry` always among the system ones). The modules take the
arguments mkFleet computes (`paths`, `owner`, `scriptsDir`, ...), so they
are not meant for a `darwinSystem` of your own; the scripts, roles and MCP
registry stay this flake's at the revision your lock pins.
`template/registry.nix`, `template/owner.nix`, `template/repos.json` and
`template/hosts/example/` are the public examples of the private files, and
`test/public-template/run-all.sh` evaluates the tree with only them.

## Daily operation

| Command | Effect |
| --- | --- |
| `nix-switch` | Update flake inputs and Determinate Nix, build and activate this host, refresh external tools and app installers, then record a working lockfile update when the checkout is clean. |
| `nix-switch --no-update` | Rebuild exactly what `flake.lock` pins. Use while testing a local change. |
| `pending` | Show actions a person must take, including sign-ins and privacy grants. It runs at the end of a switch. |
| `health` | Instant disk, memory-pressure and swap snapshot. |
| `nix flake check` | Build both host closures and run statix, deadnix and shellcheck before a PR. |
| `aliases` | List the helpers installed by the flake. |

Installer fetches now overlap up to four independent entries. Large public vendor
payloads use aria2 with up to 16 connections per server, falling back to curl;
actual concurrency depends on payload size and server range support. Bootstrap
continues Command Line Tools, Nix and checkout setup while you sign into Drive.

Both hosts run disk maintenance daily at 11:00 local time (or after waking from
sleep). `disk-cleanup --dry-run` reports the allowlisted cache plan; `--apply`
executes it. Root Nix housekeeping retires old generations and periodically
optimises the store. Cloud documents, downloads, transcripts, credentials and
simulator data are excluded. See the [alias reference](docs/architecture.html#aliases)
and [maintenance policy](docs/storage-and-switch.md) for retention and recovery.

A build is pure: it can fail without changing the running generation.
Activation applies many idempotent steps, reports failures, and can be run
again. `nix-switch` shows a bar of completed stages and each stage's elapsed
time; the bar reaches 100% only after a successful run. `--verbose` shows
build and activation detail as it arrives. The full output is saved in
`~/.cache/system-config/nix-switch.log`.

### What comes from where

| Source | Installed by | Examples |
| --- | --- | --- |
| `flake.nix`, host and home modules | Nix switch | Packages, macOS defaults, launchd jobs, generated settings, shell paths |
| `flake.lock` inputs | Nix build, then a writable build copy for apps | Usage Meter, Stay Awake, Claude for Safari |
| `app-sources.json`, and each Mac's own `hosts/<host>/app-sources.json` | Installer refresh on every switch | GUI apps and Xcode; a Mac's own apps (for example Photos Backup) in its file; only changed builds are installed |
| `scripts/tools-update.sh` | Every plain switch, or its own activation pass | Claude Code, Codex, agy, gcloud, AWS CLI and other tools kept outside Nix |
| `secrets.env.age` plus the iCloud key | Activation and secrets helpers | AWS, kubeconfig, MCP credentials and host-specific config |

Side projects follow their upstream branch but run at the revision in
`flake.lock`. The switch records a successful relock so the other Mac can build
the same sources. A new script referenced by the flake must be staged with
`git add` before building: git flakes copy tracked files only.

## Fleet

`fleet` is one command that decides which tool, login, model and effort a piece
of work gets, and that lets Claude Code, Codex and agy sessions see what the
others are doing. You mostly meet it through the launchers:

| Alias | Effect |
| --- | --- |
| `claude` | Starts Claude Code on whichever login has the most allowance to spare, with the model and the MCP servers the task needs. |
| `claude-personal`, `claude-extended` | Name the login. A login that is on hold asks you to pass `--over`. |
| `agy-primary`, `agy-secondary` (one per declared account) | Start agy as that Google account. |
| `claude-task "<task>"` | Dispatch a background session on the login the router picks. |
| `claude-task --when-spare "<task>"` | File the task in the spare queue instead: it starts by itself when a login is about to lose allowance (see below). |
| `fleet quota show` | Each login's use, where it should be on its weekly line, its state, and whether its reading is fresh. |

Each weekly window is planned along one line: 80% used twelve hours before the
reset, 100% at the reset. A login at or past 80% earlier than that is on hold:
new automatic work goes to another login, and an interactive launch asks for
`--over` (a person is never refused for a login nobody could read, so a Mac
whose collector has not run yet still starts Claude). In the last 12 hours
before a reset a login is draining: it is the first choice and gets the
strongest model, because what is left expires. A model's own weekly share and
each agy account's two groups follow the same rule. A login with paid extra
usage enabled, and the primary agy account, never get automatic work.

Automatic work (a delegated task, the spare queue) also needs a reading taken in
the last hour, because the login may have been used on the other Mac or the
phone; `fleet quota collect` refreshes each Claude login itself, at no cost. An
interactive launch is never held up by that. Such work is attached only the MCP
servers marked as working unattended, so a task that names a ticket or a GitHub
link does not start a browser sign-in nobody is there to approve; the run says
which servers it left out.

**The spare queue.** `claude-task --when-spare` (or `fleet spare add`) files a
task. `fleet spare run`, a launchd job every ten minutes, starts queued tasks one
at a time, only while a Claude login is draining or behind its line, and puts a
task back in the queue when the router will not place it. `fleet spare list`
shows the queue and the standing upkeep list. Nothing runs under `fleet pause`.

| Command | Effect |
| --- | --- |
| `fleet pause` | Stop all automatic work and make every launcher start its tool the way it did before fleet existed. `fleet pause --off` resumes. |
| `fleet doctor` | List everything durable, where it lives and whether it is in Drive; it exits non-zero when something that should be in Drive is not. `fleet export` writes findings, run records, quota history and the spare queue to the hive. |
| `fleet quota collect` | Read every login now (a launchd job does it every few minutes). |
| `fleet spare list` | The queue of work waiting for spare allowance, and the standing upkeep list. |

**After the first switch**, three things only you can do:

1. Sign each agy account in with its own alias (`agy-secondary`, and so on;
   macOS shows "Keychain Not Found" once, answer Cancel), then run
   `agy-profile doctor` and read what it says.
2. Authorise Atlassian once: it signs in through one shared `~/.mcp-auth` folder,
   and `pending` prints the command. Until then an unattended run does not get it.
3. Rotate the GitHub token and the Prometheus password. Their values were written
   into generated config files until this change; the MCP servers now read them
   from `secrets.env.age` when they start (`secrets-edit`), so a rotation is one
   edit.

The rules and every command's output are in `.claude/rules/fleet.md`.
`bash test/fleet/run-all.sh` runs the offline suite, and `test/fleet/integration.sh`
runs the real commands together against stub tools.

## Files and identity

The host's cloud account is declared in `flake.nix` and exported through
`/etc/system-config/paths.env`. Scripts use those paths; they do not guess a
`GoogleDrive-*` mount. Each host uses its own Drive account for its Claude hive,
artifacts and Downloads (and, where its role declares the full archive, its
transcripts); the account is the one the host's declaration names. iCloud carries the shared age key, SSH restore and bootstrapper. The age
key and encrypted repo file stay in separate places.

`claude-hive` also exports Codex and agy reusable tooling when their host
feature flags are enabled. The existing `SC_HIVE_DIR` contains separate
`codex/` and `agy/` folders: Codex instructions, agents, skills and references;
agy rules, workflows and registered skill packs. Exports contain real files
rather than Nix store links; the local tools and the flake retain ownership.
The Hive also preserves Codex session JSONL files, prompt history and session
index, plus agy conversation snapshots and task artifacts from `brain/`.
History copies retain files removed locally; agy's live conversation databases
are backed up through SQLite before publishing a complete snapshot to Drive.
These are recovery copies; each CLI continues writing locally. Credentials,
generated settings, caches and unrelated runtime databases are excluded.
The normal switch and daily Hive run refresh them; `claude-hive --dry-run`
previews the work without changing knowledge files.

To recover, copy selected files from the tool's Hive folder back to their
matching local paths with that CLI closed. Agy skill-pack exports include
their references; register their recovered paths in agy's `skills.json`.
Codex's runtime databases are not archived, so recovery of every native UI
thread listing is not guaranteed. The archive preserves the session files.

Every Mac must run a generation that understands the new iCloud layout before
moving the key and SSH folder from the iCloud root. Until then,
`cloud-layout-migrate --move-secrets --dry-run` previews the move and the
readers accept either location. The move is a deliberate one-time command,
never an automatic switch step.

The `~/Downloads` directory is a local inbox; its sweep moves settled,
non-sensitive items into this host's Drive. `~/Documents` and `~/Desktop`
point at the host's declared cloud tree. Weekly resilience backups follow the
host's declared destination (`sc.resilience.destination`): `icloud` puts repo
bundles and agent state in iCloud and takes the other provider from the Drive
hive; `drive` puts them in the host's own Drive, and a repository owned by a
side the host does not hold is never written there. See the [cloud flow](docs/architecture.html#clouds)
for the exact boundaries.

## Human steps after a switch

macOS privacy grants and browser sign-ins cannot be declared. `pending` names
what remains on this Mac. Claude Code's personal and work identities each need
their own per-server MCP grants. Codex has its own account login and native MCP state, except that Groww
uses the same registry-declared proxy cache as agy. Agy also
shares proxy grants for Atlassian and INDmoney. `mcp-auth-warm` checks
configured servers and records connected, needs-auth or failed state; it does
not refresh native grants or open a browser. The Usage Meter menu-bar app
reports the usage each service exposes, including free and paid plans; it also
reads agy's documented statusline quota through the Usage Meter stdin cache. Its compact
84-point menu-bar item shows **Cl · Cx · Agy**, with short-window usage above
weekly usage. Full provider names, percentages and reset times appear on hover
and in the dropdown. A small dot marks stale data; missing windows remain
unavailable rather than showing zero.

Do not treat every `pending` item as an erase blocker. The old Mac's iCloud key,
SSH identity, pushed repo and cloud upload state are the preservation gate;
new-Mac sign-ins are expected after bootstrap. The runbook separates those two
sets of checks.

## Working on the flake

Use a task branch and worktree. Keep `main` for the known-good generation. Read
`AGENTS.md`, `CLAUDE.md` and the relevant `.claude/rules/` file before editing.
Run focused tests, then `nix flake check`; verify a system change by its effect
on the running host. A change meant for one role should leave the closures of
the hosts of every other role unchanged, checked with `nix store diff-closures`.

The entry points are `flake.nix`, `hosts/common/`, each host's `hosts/<host>/`,
`scripts/`, `app-sources.json` and `test/`.
The [architecture guide](docs/architecture.html) is the readable inventory;
the [fresh Mac runbook](docs/fresh-mac.html) is the recovery path.

## License

MIT, see `LICENSE`.
