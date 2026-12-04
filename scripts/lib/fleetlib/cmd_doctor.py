"""fleet doctor: everything durable, where it is, and whether it is in Drive.

One check per durable thing, each saying where it lives and whether that is in
Drive. The exit status is 1 when something that must be in Drive is not (a
`gap`); a `warn` is degraded but in Drive (the hive's files are not kept
downloaded, the last export is over a day old) and is what `pending` names; an
`unknown` is a check this process could not make (a launchd job cannot list a
Drive folder) and never fails the run.

    id                    what
    hive                  the hive is declared, mounted, readable, and in Drive
    hive-files            files this package names by path are downloaded
    hive-memory           every project's memory folder resolves into the hive
    claude-transcripts    Claude conversations not yet archived (the archive
                          script's own count)
    agent-hive-codex|agy|claude
                          the stamp of the last complete export against the
                          newest local session file of that tool (agy: the
                          primary account's and every extra account's home)
    fleet-export          the age of the last `fleet export`
    plans-bundle          the plans repository, bundled since its last change;
                          one of the other side is fine, kept in the legacy root
    resilience-unpublished
                          no weekly backup artefact is waiting, staged on this
                          Mac, for a destination it could not be written to
    hive-no-sqlite-lock   no sqlite or lock file among the paths written here
    agy-profiles, mcp-auth
                          sign-ins are NOT inside any Drive or iCloud path

Nothing here lists a Drive folder to count what is in it: files are named by
path and read through stat (`has_local_bytes`, scripts/lib/fs.sh). The one
bounded listing is the hive root, which is what `readable` means, and the
folders this package writes, which the sqlite-and-lock check scans only when
that listing is permitted.

Each run leaves its report in <cache>/doctor.json (what `pending` reads) and
`doctor=<epoch> gaps=<n>` in <cache>/durable-age (what the status line reads).

Seams for tests: FLEET_ARCHIVE_BIN (the archive command), AGENT_HIVE_STATE and
CODEX_HOME as the shell scripts use them, FLEET_PATHS_ENV for the declared
paths, and FLEET_NOW for the clock.
"""
import hashlib
import json
import os
import shutil
import socket
import sys
import time

from fleetlib import common
from fleetlib import cmd_export

SUMMARY = "everything durable and whether it is in Drive; non-zero when something is not"

DAY = 86400
SAMPLE_PER_SOURCE = 5
SCAN_CAP = 20000
LIB_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SQLITE_OR_LOCK = (".db", ".sqlite", ".sqlite3", "-wal", "-shm", "-journal", ".lock", ".lck")


def home():
    return os.path.expanduser("~")


def state_root():
    return os.environ.get("AGENT_HIVE_STATE") or os.path.join(home(), ".local/state/system-config/agent-hive")


def agy_profiles():
    """[(name, home)] of the declared agy accounts that live in a home of their own.

    Those are the accounts that take automatic work, and their brain and
    conversations are under their own home, not the real one. A name the export
    would not make a folder of (agent-hive.sh agent_hive_agy_sessions) is left out
    here too, so the two never disagree about what ought to be in the hive.
    """
    found = []
    for entry in common.accounts().get("agy", []):
        if not isinstance(entry, dict) or not entry.get("name") or not entry.get("home"):
            continue
        name = str(entry["name"])
        if name in (".", "..") or any(not (ch.isalnum() or ch in "._-") for ch in name):
            continue
        found.append((name, common.expand(entry["home"])))
    return found


def check(ident, what, where, in_drive, status, detail, **extra):
    row = {"id": ident, "what": what, "where": where, "in_drive": in_drive, "status": status, "detail": detail}
    row.update(extra)
    return row


# ---- where Drive and iCloud are ------------------------------------------------

def drive_roots(paths):
    keys = ("SC_MY_DRIVE", "SC_WORK_MY_DRIVE", "SC_PERSONAL_MY_DRIVE")
    return [os.path.realpath(paths[key]) for key in keys if paths.get(key)]


def cloud_roots(paths):
    roots = drive_roots(paths)
    if paths.get("SC_ICLOUD"):
        roots.append(os.path.realpath(paths["SC_ICLOUD"]))
    return roots


def inside(path, root):
    return path == root or path.startswith(root.rstrip("/") + "/")


def cloud_of(path, paths):
    """The cloud (a root, or a mount marker) `path` resolves into, or None."""
    real = os.path.realpath(path)
    for root in cloud_roots(paths):
        if inside(real, root):
            return root
    for marker in ("/Library/CloudStorage/", "/Library/Mobile Documents/"):
        if marker in real + "/":
            return real.split(marker)[0] + marker.rstrip("/")
    return None


def in_drive(path, paths):
    real = os.path.realpath(path)
    return any(inside(real, root) for root in drive_roots(paths)) or "/Library/CloudStorage/" in real + "/"


# ---- local sources -------------------------------------------------------------

def walk_files(roots, skip):
    """(count, newest mtime, [(mtime, path)]) of the files under `roots`, bounded."""
    found = []
    for root in roots:
        if os.path.isfile(root):
            found.append((os.stat(root).st_mtime, root))
            continue
        for directory, names, files in os.walk(root):
            names[:] = [name for name in names if not name.startswith(".")]
            for name in files:
                full = os.path.join(directory, name)
                if skip(full) or os.path.islink(full):
                    continue
                try:
                    found.append((os.stat(full).st_mtime, full))
                except OSError:
                    continue
                if len(found) >= SCAN_CAP:
                    return found
    return found


def skip_codex(path):
    name = os.path.basename(path)
    return name.startswith(".") or "-wal" in name or "-shm" in name or ".db-" in name


def skip_agy(path):
    name = os.path.basename(path)
    return name.startswith(".") or ".db-" in name or (os.sep + "brain" + os.sep in path and name.endswith(".db"))


def skip_claude(path):
    return os.path.basename(path) in (".lock",) or path.endswith(".lock")


def sources():
    """tool -> (declared key, roots, skip, hive-relative mapping)."""
    codex = os.environ.get("CODEX_HOME") or os.path.join(home(), ".codex")
    agy = os.path.join(home(), ".gemini/antigravity-cli")
    agy_roots = [os.path.join(agy, "conversations"), os.path.join(agy, "brain")]
    for _, profile in agy_profiles():
        agy_roots += [os.path.join(profile, ".gemini/antigravity-cli", sub) for sub in ("conversations", "brain")]
    return {
        "codex": ("SC_CODEX_CLI", [os.path.join(codex, "sessions"), os.path.join(codex, "archived_sessions")], skip_codex),
        "agy": ("SC_ANTIGRAVITY_CLI", agy_roots, skip_agy),
        "claude": (
            None,
            [os.path.join(home(), ".claude/history.jsonl"), os.path.join(home(), ".claude/tasks"),
             os.path.join(home(), ".claude-personal/tasks")],
            skip_claude,
        ),
    }


def ago(seconds):
    seconds = int(seconds)
    if seconds < 3600:
        return "%d min" % (seconds // 60)
    if seconds < 2 * DAY:
        return "%d h" % (seconds // 3600)
    return "%d days" % (seconds // DAY)


# ---- the checks ---------------------------------------------------------------

def check_hive(paths, hive):
    what = "the hive is declared, mounted, readable and in Drive"
    if not hive:
        return check("hive", what, None, False, "gap", "no hive is declared (SC_HIVE_DIR): memory, rules and exports have no Drive home")
    if not in_drive(hive, paths):
        return check("hive", what, hive, False, "gap", "the declared hive is not inside a Google Drive folder")
    if not os.path.isdir(hive):
        return check("hive", what, hive, True, "gap", "not mounted: Google Drive is not running or not signed in")
    status, _, err = common.run(["/bin/ls", hive], timeout=10)
    if status != 0:
        return check("hive", what, hive, True, "unknown",
                     "mounted, but this process cannot list it (exit %d): a launchd job has no Full Disk Access" % status)
    return check("hive", what, hive, True, "ok", "declared, mounted and listable")


def named_files(paths, hive):
    """Files this package names by path: the fleet month files, Claude's history,
    the plans bundle, and the hive copy of each recent local session file."""
    files = []
    now = time.gmtime(common.now())
    for back in range(3):
        index = now.tm_year * 12 + (now.tm_mon - 1) - back
        month = "%04d-%02d" % (index // 12, index % 12 + 1)
        for kind in cmd_export.KINDS:
            files.append(os.path.join(hive, "fleet", "%s-%s.jsonl" % (kind, month)))
    files.append(os.path.join(hive, "claude", "history.jsonl"))
    files.append(os.path.join(hive, "plans-history", "plans.bundle"))
    mapping = {
        "codex": [(os.path.join(os.environ.get("CODEX_HOME") or os.path.join(home(), ".codex"), name), "codex/" + name)
                  for name in ("sessions", "archived_sessions")],
        "agy": [(os.path.join(home(), ".gemini/antigravity-cli/conversations"), "agy/conversations"),
                (os.path.join(home(), ".gemini/antigravity-cli/brain"), "agy/brain")]
        + [(os.path.join(profile, ".gemini/antigravity-cli", sub), "agy/profiles/%s/%s" % (name, sub))
           for name, profile in agy_profiles() for sub in ("conversations", "brain")],
        "claude": [(os.path.join(home(), ".claude/tasks"), "claude/tasks"),
                   (os.path.join(home(), ".claude-personal/tasks"), "claude/tasks-personal")],
    }
    skips = {"codex": skip_codex, "agy": skip_agy, "claude": skip_claude}
    for tool, pairs in mapping.items():
        for local, relative in pairs:
            if not os.path.isdir(local):
                continue
            newest = sorted(walk_files([local], skips[tool]), reverse=True)[:SAMPLE_PER_SOURCE]
            for _, path in newest:
                files.append(os.path.join(hive, relative, os.path.relpath(path, local)))
    projects = os.path.join(home(), ".claude/projects")
    if os.path.isdir(projects):
        root = os.path.realpath(hive)
        for name in sorted(os.listdir(projects))[:200]:
            entry = os.path.join(projects, name, "memory", "MEMORY.md")
            # Only a memory folder that is IN the hive is a hive file to sample: a
            # local one is no evidence the hive holds anything (check_hive_memory
            # reports it).
            if os.path.exists(entry) and inside(os.path.realpath(entry), root):
                files.append(entry)
                if sum(1 for path in files if path.endswith("MEMORY.md")) >= 10:
                    break
    return files


def check_hive_files(paths, hive):
    what = "files this package names are downloaded (not online-only stubs)"
    if not hive or not os.path.isdir(hive):
        return check("hive-files", what, hive, None, "unknown", "no mounted hive to sample")
    present = [path for path in dict.fromkeys(named_files(paths, hive)) if os.path.isfile(path)]
    if not present:
        return check("hive-files", what, hive, True, "ok", "no named file is in the hive yet", sampled=0, online_only=0)
    script = '. "$1"; shift; for f in "$@"; do has_local_bytes "$f" || printf "%s\\n" "$f"; done'
    status, out, err = common.run(["/bin/bash", "-c", script, "has-local-bytes", os.path.join(LIB_DIR, "fs.sh")] + present, timeout=30)
    if status != 0:
        return check("hive-files", what, hive, True, "unknown", "could not test the sampled files (exit %d)" % status, sampled=len(present))
    stubs = [line for line in out.splitlines() if line]
    if stubs:
        return check(
            "hive-files", what, hive, True, "warn",
            "%d of %d sampled hive files are online-only; mark the hive folder Available offline in Finder (first: %s)"
            % (len(stubs), len(present), os.path.relpath(stubs[0], hive)),
            sampled=len(present), online_only=len(stubs),
        )
    return check("hive-files", what, hive, True, "ok", "%d sampled files, all downloaded" % len(present),
                 sampled=len(present), online_only=0)


def check_hive_memory(hive):
    what = "every project's memory folder resolves into the hive"
    projects = os.path.join(home(), ".claude/projects")
    if not hive or not os.path.isdir(hive):
        return check("hive-memory", what, projects, None, "unknown", "no mounted hive to compare the memory folders with")
    try:
        names = sorted(os.listdir(projects))
    except OSError:
        return check("hive-memory", what, projects, True, "ok", "no Claude projects on this Mac")
    root = os.path.realpath(hive)
    stray = [name for name in names
             if os.path.lexists(os.path.join(projects, name, "memory"))
             and not inside(os.path.realpath(os.path.join(projects, name, "memory")), root)]
    if stray:
        return check("hive-memory", what, projects, False, "gap",
                     "%d Claude project memory folder(s) are not in the hive, so their notes exist only on this Mac "
                     "(first: %s); claude-hive from a terminal adopts them" % (len(stray), ", ".join(stray[:3])),
                     stray_memory=len(stray))
    return check("hive-memory", what, projects, True, "ok", "%d memory folder(s), every one resolves into the hive" % len(
        [name for name in names if os.path.lexists(os.path.join(projects, name, "memory"))]), stray_memory=0)


def archive_command():
    explicit = os.environ.get("FLEET_ARCHIVE_BIN")
    if explicit:
        return explicit
    seeded = os.pathsep.join([os.path.join(home(), ".local/bin"), os.environ.get("PATH", "")])
    found = shutil.which("archive-conversation", path=seeded)
    if found:
        return found
    sibling = os.path.join(os.path.dirname(LIB_DIR), "archive-conversation.sh")
    return sibling if os.path.isfile(sibling) else None


def check_transcripts(paths):
    what = "Claude conversations are archived to Drive"
    where = paths.get("SC_ARCHIVE_DIR")
    command = archive_command()
    if not command:
        return check("claude-transcripts", what, where, None, "unknown", "no archive-conversation command to count with")
    env = dict(os.environ, ARCHIVE_SKIP_SESSION="none")
    status, out, _ = common.run(["/bin/bash", command, "--backfill", "--count"], timeout=300, env=env)
    digits = "".join(ch for ch in (out.strip().splitlines() or [""])[-1] if ch.isdigit())
    if status != 0 or not digits:
        return check("claude-transcripts", what, where, None, "unknown",
                     "archive-conversation --backfill --count failed or timed out (exit %d)" % status)
    count = int(digits)
    if count:
        return check("claude-transcripts", what, where, False, "gap",
                     "%d Claude session(s) exist only on this Mac; archive-conversation --backfill archives them" % count, unarchived=count)
    return check("claude-transcripts", what, where, True, "ok", "every closed session is archived", unarchived=0)


def check_agent(tool, paths, hive):
    declared_key, roots, skip = sources()[tool]
    what = "the last complete %s export is newer than every local %s session file" % (tool, tool)
    stamp = os.path.join(state_root(), tool + ".exported")
    files = walk_files([root for root in roots if os.path.exists(root)], skip)
    where = os.path.join(hive, tool) if hive else stamp
    if not files:
        return check("agent-hive-" + tool, what, where, True, "ok", "no local %s session files" % tool, sessions=0)
    if declared_key and paths.get(declared_key, "0") != "1":
        return check("agent-hive-" + tool, what, stamp, False, "gap",
                     "%d %s session file(s) exist only on this Mac: the hive export is off on this host (%s)"
                     % (len(files), tool, declared_key), sessions=len(files))
    newest = max(moment for moment, _ in files)
    try:
        stamped = os.stat(stamp).st_mtime
    except OSError:
        return check("agent-hive-" + tool, what, stamp, False, "gap",
                     "never exported: %d %s session file(s) exist only on this Mac (claude-hive --export-only from a terminal)"
                     % (len(files), tool), sessions=len(files))
    newer = sum(1 for moment, _ in files if moment > stamped)
    age = max(0, common.now() - stamped)
    if newer:
        return check("agent-hive-" + tool, what, stamp, False, "gap",
                     "%d %s session file(s) are newer than the last complete export (%s old); newest is %s newer"
                     % (newer, tool, ago(age), ago(newest - stamped)),
                     sessions=len(files), newer=newer, stamp_age=int(age))
    return check("agent-hive-" + tool, what, stamp, True, "ok",
                 "exported %s ago, newer than all %d local file(s)" % (ago(age), len(files)),
                 sessions=len(files), newer=0, stamp_age=int(age))


def check_export_age(hive):
    what = "fleet export has run in the last day"
    where = os.path.join(hive, "fleet") if hive else None
    record = common.load_json(os.path.join(common.state_dir(), "export.json"), {})
    when = record.get("at") if isinstance(record, dict) else None
    if not isinstance(when, (int, float)):
        quota = os.path.join(common.state_dir(), "quota-history.jsonl")
        has_data = os.path.exists(os.path.join(common.state_dir(), "ledger.db")) or (
            os.path.exists(quota) and os.path.getsize(quota) > 0)
        if has_data:
            return check("fleet-export", what, where, False, "gap",
                         "fleet export has never run: findings, run records and quota history exist only on this Mac")
        return check("fleet-export", what, where, True, "ok", "nothing to export yet")
    age = max(0, common.now() - when)
    if age > DAY:
        return check("fleet-export", what, where, True, "warn", "the last export was %s ago (over a day)" % ago(age), age=int(age))
    return check("fleet-export", what, where, True, "ok", "last export %s ago" % ago(age), age=int(age))


def plans_fingerprint(git_dir):
    git = shutil.which("git") or "/usr/bin/git"
    status, out, _ = common.run([git, "--git-dir=" + git_dir, "for-each-ref", "--format=%(refname) %(objectname)"], timeout=20)
    if status != 0 or not out:
        return None
    return hashlib.sha256(out.encode("utf-8")).hexdigest()


def repo_side(kind, git_dir, paths):
    """(side, legacy root, newest legacy snapshot holding plans.bundle) of one repository.

    Asked of the shell function the writers use (resilience_repo_side in
    scripts/lib/resilience.sh, which is git_wip_side), with the role and the owner
    table from the declared paths, so the doctor can never judge a repository by a
    different rule from the one that decided where it was written. side is None
    when the question could not be asked.
    """
    script = ('. "$1/resilience.sh"; shift; legacy="$(resilience_legacy_root)"; '
              'printf "%s\\n%s\\n%s\\n" "$(resilience_repo_side "$1" "$2")" "$legacy" '
              '"$(resilience_newest_with "$legacy" "$3" plans.bundle)"')
    env = dict(os.environ)
    for key in ("SC_ROLE", "SC_GIT_OWNERS", "SC_GIT_WIP_SIDES", "SC_ICLOUD_BACKUPS"):
        if key in paths:
            env[key] = paths[key]
    host = paths.get("SC_HOST") or os.environ.get("SC_HOST") or socket.gethostname().split(".")[0]
    status, out, _ = common.run(["/bin/bash", "-c", script, "side", LIB_DIR, kind, git_dir, host], timeout=30, env=env)
    lines = out.split("\n")
    if status != 0 or len(lines) < 3 or not lines[0]:
        return None, None, None
    return lines[0], lines[1], lines[2]


def check_plans(paths, hive):
    what = "the plans repository is bundled into the hive since its last change"
    git_dir = paths.get("SC_PLANS_GIT_DIR") or os.path.join(home(), "Github/plans.git")
    bundle = os.path.join(hive, "plans-history", "plans.bundle") if hive else None
    if not os.path.isdir(git_dir):
        return check("plans-bundle", what, bundle, True, "ok", "no plans repository on this Mac")
    refs = plans_fingerprint(git_dir)
    if refs is None:
        return check("plans-bundle", what, bundle, True, "ok", "the plans repository has no history to bundle")
    # WHOSE REPOSITORY IS IT? Only this host's own side is bundled into this host's
    # Drive (agent-hive.sh agent_hive_plans); the plans history is personal, so on
    # the work Mac it is not there, and that is the rule working, not a gap. Its
    # bundle is in the legacy backup root, where resilience-backup puts every
    # repository that is not of this side.
    side, legacy, newest = repo_side("bare", git_dir, paths)
    if side is None:
        return check("plans-bundle", what, bundle, None, "unknown", "could not ask whose repository the plans history is")
    role = paths.get("SC_ROLE", "")
    if not role or side != role:
        host = paths.get("SC_HOST") or os.environ.get("SC_HOST") or socket.gethostname().split(".")[0]
        kept = os.path.join(legacy, host)
        where_now = ("its newest bundle is %s/plans.bundle" % newest) if newest else \
            "no plans.bundle is there yet; the next weekly resilience-backup run writes one"
        return check("plans-bundle", what, kept, False, "ok",
                     "the plans history is a %s repository on a %s Mac, so it is not bundled into this Drive; "
                     "resilience-backup keeps it in %s (%s)" % (side, role or "host of no declared role", kept, where_now),
                     side=side, kept_in=kept)
    if not bundle or not os.path.isfile(bundle) or os.path.getsize(bundle) == 0:
        return check("plans-bundle", what, bundle, False, "gap",
                     "the plans history (%s) has no bundle in the hive; claude-hive --export-only writes it" % git_dir)
    try:
        with open(os.path.join(state_root(), "plans.bundled"), encoding="utf-8") as handle:
            last = handle.read().strip()
    except OSError:
        last = ""
    if last != refs:
        return check("plans-bundle", what, bundle, False, "gap",
                     "the plans history changed since the last bundle; claude-hive --export-only rewrites it")
    return check("plans-bundle", what, bundle, True, "ok", "bundled, and no ref has moved since")


def unpublished_root():
    return os.path.join(home(), ".local/state/system-config/resilience-backup/unpublished")


def check_unpublished():
    what = "no weekly backup artefact is waiting on this Mac for a destination it could not be written to"
    root = unpublished_root()
    staged = []
    try:
        folders = sorted(os.listdir(root))
    except OSError:
        folders = []
    for folder in folders:
        full = os.path.join(root, folder)
        if not os.path.isdir(full):
            continue
        staged += [name for name in sorted(os.listdir(full)) if name != "DEST" and not name.startswith(".")]
    if staged:
        return check("resilience-unpublished", what, root, False, "gap",
                     "%d weekly-backup artefact(s) exist only on this Mac (%s): their snapshot folder could not be "
                     "written; resilience-backup --hive-only, or the next nix-switch, publishes them"
                     % (len(staged), ", ".join(staged[:4])), unpublished=len(staged))
    return check("resilience-unpublished", what, root, True, "ok", "nothing is waiting to be published", unpublished=0)


def raise_error(error):
    raise error


def check_no_sqlite_lock(hive):
    what = "no sqlite or lock file among the paths this package writes"
    where = hive
    if not hive or not os.path.isdir(hive):
        return check("hive-no-sqlite-lock", what, where, None, "unknown", "no mounted hive to look in")
    bad, scanned = [], 0
    for sub in ("fleet", "claude", "plans-history"):
        top = os.path.join(hive, sub)
        if not os.path.isdir(top):
            continue
        try:
            for directory, _, files in os.walk(top, onerror=raise_error):
                for name in files:
                    scanned += 1
                    lowered = name.lower()
                    if lowered == ".lock" or lowered.endswith(SQLITE_OR_LOCK):
                        bad.append(os.path.relpath(os.path.join(directory, name), hive))
                if scanned > SCAN_CAP:
                    break
        except PermissionError:
            return check("hive-no-sqlite-lock", what, where, None, "unknown",
                         "this process cannot list %s: a launchd job has no Full Disk Access" % sub)
    if bad:
        return check("hive-no-sqlite-lock", what, where, True, "gap",
                     "%d sqlite or lock file(s) in the hive; they corrupt or conflict on a synced folder (first: %s)" % (len(bad), bad[0]),
                     files=bad[:10])
    return check("hive-no-sqlite-lock", what, where, True, "ok",
                 "%d file(s) in fleet/, claude/ and plans-history/, none sqlite or lock "
                 "(agy/conversations holds read-only snapshots of agy's own databases, a deliberate exception)" % scanned)


def check_credential_folder(ident, label, folders, paths):
    what = "%s is not inside any Drive or iCloud path" % label
    existing = [folder for folder in folders if os.path.lexists(folder)]
    if not existing:
        return check(ident, what, folders[0], False, "ok", "absent on this Mac")
    for folder in existing:
        targets = [folder]
        if os.path.isdir(folder):
            targets += [os.path.join(folder, name) for name in sorted(os.listdir(folder))[:200]]
        for target in targets:
            cloud = cloud_of(target, paths)
            if cloud:
                return check(ident, what, target, True, "gap",
                             "%s resolves into %s: sign-ins must stay on this Mac, move them out of the cloud"
                             % (target, cloud))
    return check(ident, what, existing[0], False, "ok", "on this Mac only")


def agy_profile_folders():
    folders = [os.path.join(home(), ".agy-profiles")]
    for entry in common.accounts().get("agy", []):
        folder = entry.get("home") if isinstance(entry, dict) else None
        if folder:
            folders.append(common.expand(folder))
    return folders


def run_checks():
    paths = common.paths_env()
    hive = common.hive_dir()
    rows = [check_hive(paths, hive), check_hive_files(paths, hive), check_hive_memory(hive), check_transcripts(paths)]
    rows += [check_agent(tool, paths, hive) for tool in ("codex", "agy", "claude")]
    rows += [
        check_export_age(hive),
        check_plans(paths, hive),
        check_unpublished(),
        check_no_sqlite_lock(hive),
        check_credential_folder("agy-profiles", "the agy profile folders", agy_profile_folders(), paths),
        check_credential_folder("mcp-auth", "~/.mcp-auth", [os.path.join(home(), ".mcp-auth")], paths),
    ]
    return rows


def main(argv):
    as_json = False
    for word in argv:
        if word == "--json":
            as_json = True
        elif word in ("-h", "--help"):
            print("usage: fleet doctor [--json]")
            return 0
        else:
            sys.stderr.write("usage: fleet doctor [--json]\n")
            return 2
    rows = run_checks()
    counts = {name: sum(1 for row in rows if row["status"] == name) for name in ("gap", "warn", "unknown")}
    ok = counts["gap"] == 0
    cmd_export.write_age(doctor=common.now(), gaps=counts["gap"])
    report = {"ok": ok, "at": common.now(), "gaps": counts["gap"], "warnings": counts["warn"],
              "unknown": counts["unknown"], "checks": rows}
    # What `pending` reads: it must stay fast and network-free, so it never runs
    # the doctor itself (the archive count alone is a second of work).
    try:
        common.atomic_write_json(os.path.join(common.cache_dir(), "doctor.json"), report, mode=0o644)
    except OSError:
        pass
    if as_json:
        common.emit(report)
    else:
        print("fleet doctor: %d gap(s), %d warning(s), %d unknown" % (counts["gap"], counts["warn"], counts["unknown"]))
        for row in rows:
            print("  %-8s %-22s %s" % (row["status"].upper() if row["status"] == "gap" else row["status"], row["id"], row["detail"]))
            if row["where"] and row["status"] != "ok":
                print("  %-8s %-22s at %s" % ("", "", row["where"]))
    return 0 if ok else 1
