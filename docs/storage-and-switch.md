# Faster setup and bounded local storage

Updated 2026-09-23. Both hosts receive the same download and maintenance policy.

## Downloads and bootstrap

Nix already permits 32 simultaneous substitutions. Public vendor payloads now
use aria2 with up to 16 connections per server; this is segmented downloading
from the vendor, not 16 independent mirrors. Range support, file size and the
network determine the actual connection count and speed. Missing aria2 or a
failed transfer falls back to curl. Existing checksum, format, signing and
atomic-install checks remain at their respective installer boundaries.

The installer manifest processes up to four independent unattended entries
concurrently. Interactive/manual installation remains serial. Google Drive
sign-in can proceed while bootstrap installs Command Line Tools and Nix and
prepares the repository. Authentication and activation dependencies remain
ordered. A fresh Mac uses curl until the first closure supplies aria2. Activation applies Finder defaults without recursively deleting saved folder views: the old first-run Drive walk exceeded two minutes in the live switch and is now manual only.

## Daily maintenance

At 11:00 local time, launchd runs root Nix housekeeping and user cache cleanup
on both hosts. A sleeping Mac runs a missed calendar job after waking.

- Nix retains two generations in system and discovered user/default profiles, plus all live GC roots; unreachable store
  paths are collected. Store hard-link optimisation runs at most weekly.
- A shared maintenance lock keeps scheduled Nix GC out of `nix-switch`.
- Between the daily runs, a root `nix-lowdisk-gc` check every five minutes
  collects unreachable store paths up to 25 GiB free whenever `/nix` has less
  than 10 GiB, under the same lock, bounded at 30 minutes, with a cooldown of
  30 minutes (6 hours after a pass that freed under 1 GiB); it logs what
  it freed to `/Library/Logs/system-config/nix-lowdisk-gc.log` and writes
  nothing when there is room.
  `nix-switch` applies the same floor before an update. The Nix daemon's own
  `min-free` auto-GC is off: it deadlocked any client adding to the store while
  the disk was under the floor (2026-10-07).
- Cache cleanup defaults to dry-run; the scheduled job supplies `--apply`.
- Old system-config source copies are eligible after 21 days, excluding the
  currently declared inputs and locked copies. Abandoned installer transfers
  are eligible after three days. Successful installs already delete their installer cache files unless explicitly kept. Failed or explicitly kept completed installers remain available.
- `uv cache prune` and `npm cache verify` use their own metadata to reclaim
  redundant package-cache entries. They do not uninstall project dependencies.
- Cloud documents, Downloads, Trash, credentials, agent transcripts, simulator
  devices/runtimes, project files and unknown caches are excluded. Being under
  a cloud path is not proof that an upload completed.

Inspect `~/.cache/system-config/disk-cleanup.log` and
`/Library/Logs/system-config/nix-housekeeping.log` (the root daemon's; a run by
the user keeps its own in `~/.cache/system-config`). `disk-cleanup --dry-run` prints the
log location; `disk-cleanup --apply` performs the allowlisted pass. The explicit
`nix-gc` alias is more aggressive than the schedule: it deletes older rollback
generations, so it is not the daily job.

## Agent worktrees

Only enrolled, non-primary task worktrees are eligible for automatic closure.
Run `agent-worktree-lifecycle begin` in a clean linked worktree, then start or
resume the agent there so its session is bound. Claude Code and Codex use native
session end hooks; `agy-session` uses a successful CLI process exit. The lifecycle
helper binds the worktree to its agent session; an overlapping session,
a primary checkout, main/master, detached HEAD, untracked files or unknown
ignored files prevents removal. Tracked changes are scanned for secrets before
a checkpoint commit. A failed scan, commit, push or remote verification keeps
the local worktree. The remote branch must contain the exact local HEAD before
eligible generated dependencies and the worktree can be removed. Root
`node_modules/` is eligible only with a tracked package manifest and lockfile.
Failed closes are recorded in the private, rotated
`~/.cache/system-config/agent-worktree-close/close.log`.

Remote branches remain available for restoration with `git fetch origin` and
`git worktree add <path> <branch>`. Local branch names are retained. Cloud-backed
agent transcripts are not pruned by this policy. Abrupt process termination may
skip closure; preservation takes priority over forcing disk reclamation.

## Other sources of disk growth

Nix dev-shell GC roots and retained derivations deliberately keep active build
dependencies. Removing them blindly would cause repeated expensive rebuilds.
Simulator runtimes, Docker images/volumes, Android SDKs and IDE state may contain
useful offline environments or data, so they need tool-specific review rather
than blanket deletion. Google Drive should use Stream files and macOS should
use Optimize Mac Storage where appropriate; this job does not delete cloud
files to try to evict their local bytes. Repo script logs rotate at 5 MiB;
launchd stderr sidecars remain diagnostic evidence and are not truncated while
writers may have them open. Pip/model caches, npm’s executable cache, failed
installers and abandoned unenrolled worktrees remain inspection targets, not
blanket deletion targets. On this personal host the read-only inventory found
20 GiB in `/nix`, 672 MiB in `~/.cache`, 374 MiB in npm’s cache, 231 MiB in uv’s
cache and 2.5 GiB of CoreSimulator data. Another host needs its own inventory;
these are not estimates of its usage.

## Verification on the personal Mac

The two host closures build from the same pinned flake; static Nix/shell lint
and the focused installer, interruption, cleanup, session and hook tests are
run before handoff. The real aria2 range test downloaded 32 MiB with matching
SHA and seven distinct range starts. A deliberately interrupted download
returned status 7 with a partial-control file, exercising the fallback boundary.
The installer fixture verified six fetched ZIP payloads. Interruption fixtures
prove downloader descendants terminate under both macOS Bash 3.2 and Nix Bash.

The live cache pass reclaimed 684,238 bytes reported by npm. uv was busy with
active processes, so the 60-second bound skipped it without forcing removal.
No filesystem cache candidates qualified on this Mac. A disposable real Nix
profile test retained generations 2 and 3 while removing 1. The fresh-Mac VM
status reports no prepared seed or VM, so pristine bootstrap has not been run.
The first live switch activated generation 5: both 11:00 jobs were loaded,
aria2 was on PATH, and morning brief was absent. A real Claude session pushed
its disposable branch and removed its worktree. The Agy wrapper now waits for
cleanup before exiting; its real process-exit probe also pushed and removed
the disposable worktree. Codex's headless smoke session did not fire the new
hooks. Review/enable the installed entries in `/hooks` before depending on
native Codex closure: unmanaged hooks require current-definition trust
(https://learn.chatgpt.com/docs/hooks). No trust bypass was used.
The final activation result is recorded in the accompanying handoff artifact.

## Work-Mac handoff

Fetch the task branch and create a separate worktree. Run `nix-check` there,
then `nix-switch --no-update`. Verify both 11:00 launchd calendars, absence of
the `morning-brief` launchd job, and `command -v aria2c`. Run
`disk-cleanup --dry-run`, inspect its log, then run `disk-cleanup --apply`.
Test a disposable agent task branch with a recoverable remote: close normally,
verify the branch exists remotely, and recreate its worktree. Failed pushes or
untracked/unknown ignored files must leave the worktree on disk. Work-only apps,
corporate sign-ins and the work host's smaller disk still require that Mac's
validation.
