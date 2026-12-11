"""fleet export: write findings, run records, quota history and the spare queue to the hive.

Plain append-only files, one per month and kind, in <hive>/fleet/:

    findings-2026-11.jsonl     fleet finding list --json --since E
    runs-2026-11.jsonl         fleet run list --json --since E
    quota-history-2026-11.jsonl   state/quota-history.jsonl, from a byte offset
    spare-queue-2026-11.jsonl  fleet spare list --json: what is queued or running

Never a database and never a lock file in the hive: the ledger is sqlite and
stays local, and the single-flight lock lives in the state directory.

A record is written once. Three things guarantee it: a local cursor per kind
(the newest record time exported plus the hashes of the records at exactly that
time, because "since E" may include E; for run records the ledger's row id, which
is assigned in commit order, because a time is not; a byte offset for the local
quota file), a hash set of the month files about to be appended to (so a lost
cursor or a run killed between the append and the cursor write cannot repeat a
line), and the cursor moving only after the append was confirmed by the file's
size. The spare queue has no cursor: an item's line is written when it first
appears and again whenever its state changes, and the month file's hashes stop
every repeat. A month file whose last line was torn (no newline at the end) gets
a newline first, so the next record is never glued to the fragment.

The export runs where Drive can be listed and nowhere else. A launchd job can
stat a Drive folder but not list it or read what another process wrote
(measured 2026-11-30, scripts/lib/agent-hive.sh), so a process that cannot list
the hive refuses with status 3 instead of failing on the first read.

Bounds: --max records per kind per run (default 5000; the rest wait for the next
run, oldest first), 30 s for each call to another fleet command, 600 s for the
whole run, and at most 16 MiB of a month file is read back for its hashes.

A month file that is online-only in Drive and will not hydrate answers a read
with EDEADLK (errno 11 on macOS, "Resource deadlock avoided", no path in the
message; seen 2026-12-10 on every switch of the work Mac). The read-backs ask
for the bytes with a bounded one-byte read in a subprocess and retry; a file
that stays unreadable skips the kind with the path in the message, so the
cursor stays put and the next run repeats it.

Seams for tests: FLEET_FAKE_FINDING_LIST, FLEET_FAKE_RUN_LIST and
FLEET_FAKE_SPARE_LIST name JSON files used instead of `fleet finding list`,
`fleet run list` and `fleet spare list`; FLEET_FAKE_READ_FAULT (a count, or
`always`) makes that many reads of an existing month file raise EDEADLK, and
FLEET_FAKE_READ_FAULT_ONLY (`tail` or `hashes`) limits it to one of the two
reads; FLEET_EXPORT_RETRY_DELAY (seconds) replaces the backoff and
FLEET_EXPORT_HEAD the program of the one-byte probe.

Exit status: 0 done (nothing new is done too), 1 a kind failed, 2 bad usage,
3 refused (no hive declared, not mounted, or not listable from here).
"""
import datetime
import errno
import hashlib
import json
import os
import signal
import sqlite3
import subprocess
import sys
import time
import urllib.parse

from fleetlib import common

SUMMARY = "append findings, run records and quota history to <hive>/fleet/, once each"

KINDS = ("findings", "runs", "quota-history", "spare-queue")
# added_at is before started_at: a queued item's month is the month it was added in.
TIME_KEYS = ("at", "created_at", "recorded_at", "read_at", "added_at", "started_at", "ts", "time", "timestamp")
LIST_KEYS = ("findings", "runs", "records", "items", "results", "queue")
SEAMS = {"findings": "FLEET_FAKE_FINDING_LIST", "runs": "FLEET_FAKE_RUN_LIST", "spare-queue": "FLEET_FAKE_SPARE_LIST"}
COMMANDS = {"findings": ["finding", "list"], "runs": ["run", "list"], "spare-queue": ["spare", "list"]}
# `fleet run list` filters by time only, so the fetch reaches this far below the
# newest time exported; which of those rows are new is decided by their ids.
RUN_FETCH_MARGIN = 86400
DEFAULT_MAX = 5000
CALL_TIMEOUT = 30
RUN_TIMEOUT = 600
READ_BACK_CAP = 16 * 1024 * 1024
# An online-only month file: probe it with a bounded one-byte read, and read it
# for real only after a probe came back; at most this many tries, with this
# backoff between them.
HYDRATE_RETRIES = 3
HYDRATE_ASK_TIMEOUT = 15
HYDRATE_HEAD_DEFAULT = "/usr/bin/head"
HYDRATE_BACKOFF = (1.0, 3.0, 6.0)
UNREADABLE = (errno.EDEADLK, errno.ETIMEDOUT)
UNTIMED_KEEP = 2000
FLEET_PY = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "fleet.py")
LIB_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# The repo's own lock helper (scripts/lib/proc.sh), run in a wrapper that owns
# the lock for as long as the real run lasts. 0 held, 1 another run is alive.
LOCK_SH = r'''
. "$1/proc.sh" || exit 1
lock="$2"; shift 2
note() { printf 'fleet export: %s\n' "$*" >&2; }
single_flight_lock "$lock" note; rc=$?
case "$rc" in
  0) trap 'single_flight_release "$lock"' EXIT ;;
  1) note "another export (pid ${SFL_PID:-?}) is running; skipping this one"; exit 0 ;;
  *) note "could not take the single-flight lock"; exit 1 ;;
esac
"$@"
'''


# ---- the age file the status line reads ------------------------------------

def age_file():
    return os.path.join(common.cache_dir(), "durable-age")


def read_age():
    """The status line's file: one line of key=value words, or {} when absent."""
    values = {}
    try:
        with open(age_file(), encoding="utf-8") as handle:
            for word in handle.read().split():
                key, _, value = word.partition("=")
                try:
                    values[key] = float(value)
                except ValueError:
                    pass
    except OSError:
        pass
    return values


def write_age(**updates):
    """Merge `updates` into the one-line age file. Best effort: never fails a command.

    `export=<epoch>` is the last good export, `doctor=<epoch>` the last doctor run
    and `gaps=<n>` what it found; a status line computes the age from the epoch.
    """
    try:
        values = read_age()
        values.update({key: value for key, value in updates.items() if value is not None})
        line = " ".join("%s=%d" % (key, int(values[key])) for key in sorted(values))
        common.atomic_write_text(age_file(), line + "\n", mode=0o644)
    except OSError:
        pass


# ---- records ----------------------------------------------------------------

def parse_time(value):
    if isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        number = float(value)
        return number / 1000.0 if number > 1e12 else number
    if isinstance(value, str):
        text = value.strip()
        try:
            return parse_time(float(text))
        except ValueError:
            pass
        try:
            parsed = datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))
        except ValueError:
            return None
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=datetime.timezone.utc)
        return parsed.timestamp()
    return None


def record_time(record):
    for key in TIME_KEYS:
        if key in record:
            parsed = parse_time(record[key])
            if parsed is not None:
                return parsed
    return None


def canonical(record):
    return json.dumps(record, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def digest(line):
    return hashlib.sha256(line.encode("utf-8")).hexdigest()


def month_of(moment):
    return time.strftime("%Y-%m", time.gmtime(moment))


def as_records(payload):
    """The list of dict records inside what a `fleet ... list --json` printed."""
    if isinstance(payload, dict):
        for key in LIST_KEYS:
            if isinstance(payload.get(key), list):
                payload = payload[key]
                break
        else:
            lists = [value for value in payload.values() if isinstance(value, list)]
            payload = lists[0] if len(lists) == 1 else []
    return [item for item in payload if isinstance(item, dict)] if isinstance(payload, list) else []


class Unavailable(Exception):
    """The other package's command is not there yet: skip the kind, carry on."""


def fetch(kind, since):
    seam = os.environ.get(SEAMS[kind])
    if seam:
        payload = common.load_json(seam, None)
        if payload is None:
            raise Unavailable("%s names no readable JSON" % SEAMS[kind])
        return as_records(payload)
    if kind == "spare-queue" and not os.path.exists(os.path.join(common.state_dir(), "ledger.db")):
        return []  # no ledger, nothing queued; listing would create an empty ledger
    argv = COMMANDS[kind] + ["--json"] + ([] if kind == "spare-queue" else ["--since", str(int(since))])
    status, out, err = common.run([sys.executable, FLEET_PY] + argv, timeout=CALL_TIMEOUT)
    if status == 2 and "no such command" in err:
        raise Unavailable("fleet %s is not installed" % " ".join(COMMANDS[kind]))
    if status != 0:
        raise RuntimeError("fleet %s exited %d: %s" % (" ".join(COMMANDS[kind]), status, err.strip()[-200:]))
    try:
        records = as_records(json.loads(out))
    except ValueError as error:
        raise RuntimeError("fleet %s printed no JSON: %s" % (" ".join(COMMANDS[kind]), error))
    return with_prompts(records) if kind == "spare-queue" else records


def with_prompts(records):
    """Add what `fleet spare list --json` leaves out, from the ledger, read-only.

    The listing names an item and its state but not its prompt, model, effort or
    mode, and the prompt is the one thing that exists nowhere else. A row that
    already carries a prompt (a later `fleet spare list`, a fixture) is left as
    it is. The ledger is opened read-only: an export never writes it.
    """
    need = [record["id"] for record in records if "prompt" not in record and isinstance(record.get("id"), int)]
    if not need:
        return records
    path = os.path.join(common.state_dir(), "ledger.db")
    try:
        conn = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(path), uri=True, timeout=5)
        try:
            marks = ",".join("?" * len(need))
            rows = {row[0]: row[1:] for row in conn.execute(
                "SELECT id, prompt, model, effort, mode FROM spare_queue WHERE id IN (%s)" % marks, need)}
        finally:
            conn.close()
    except sqlite3.Error as error:
        raise Unavailable("the queued prompts are not in `fleet spare list --json` and the ledger could not be read: %s" % error)
    joined = []
    for record in records:
        extra = rows.get(record.get("id"))
        if extra:
            record = dict(record, prompt=extra[0], model=extra[1], effort=extra[2], mode=extra[3])
        joined.append(record)
    return joined


def read_quota(offset, limit):
    """Complete lines of state/quota-history.jsonl from `offset`; (records, new offset, invalid)."""
    path = os.path.join(common.state_dir(), "quota-history.jsonl")
    try:
        size = os.stat(path).st_size
    except OSError:
        return [], 0, 0
    if size < offset:
        offset = 0  # rotated or truncated: start over, the month files' hashes stop repeats
    records, invalid = [], 0
    with open(path, "rb") as handle:
        handle.seek(offset)
        while len(records) + invalid < limit:
            line = handle.readline()
            if not line.endswith(b"\n"):
                break  # a half-written last line waits for the next run
            offset += len(line)
            try:
                parsed = json.loads(line.decode("utf-8"))
            except ValueError:
                invalid += 1
                continue
            if isinstance(parsed, dict):
                records.append(parsed)
            else:
                invalid += 1
    return records, offset, invalid


# ---- the month files ---------------------------------------------------------

_fault_reads = [0]


def injected_fault(which):
    """Tests only: raise EDEADLK for the first N guarded reads (FLEET_FAKE_READ_FAULT)."""
    spec = os.environ.get("FLEET_FAKE_READ_FAULT", "")
    only = os.environ.get("FLEET_FAKE_READ_FAULT_ONLY", "")
    if not spec or (only and only != which):
        return
    _fault_reads[0] += 1
    if spec == "always" or (spec.isdigit() and _fault_reads[0] <= int(spec)):
        raise OSError(errno.EDEADLK, os.strerror(errno.EDEADLK))


def retry_delay(attempt):
    raw = os.environ.get("FLEET_EXPORT_RETRY_DELAY")
    if raw is not None:
        try:
            return max(0.0, float(raw))
        except ValueError:
            pass
    return HYDRATE_BACKOFF[min(attempt, len(HYDRATE_BACKOFF) - 1)]


def probe(path):
    """One byte of path through a bounded subprocess; True when it came back."""
    head = os.environ.get("FLEET_EXPORT_HEAD") or HYDRATE_HEAD_DEFAULT
    return common.run([head, "-c", "1", path], timeout=HYDRATE_ASK_TIMEOUT)[0] == 0


def read_hydrating(path, which, reader):
    """reader() reading an existing month file; an online-only file is asked for, then read again.

    EDEADLK or ETIMEDOUT means Drive has not served the bytes. A one-byte read in
    a subprocess (bounded, so a wedged provider cannot hang the run) is the
    probe: it makes the same read(2) as reader(), so its only worth is the
    bound. reader() runs again only right after a probe came back; a probe that
    fails or times out is a failed try (back off, next try), so the unbounded
    read never meets a file the bounded one just failed on. A file that is
    still unreadable after HYDRATE_RETRIES retries raises Unavailable WITH the
    path (the errno's own text has none): the kind is skipped, its cursor stays,
    the next run repeats it.
    Any other OSError is the caller's, as before.
    """
    last = None
    probe_ok = True
    for attempt in range(HYDRATE_RETRIES + 1):
        if probe_ok:
            try:
                injected_fault(which)
                return reader()
            except OSError as error:
                if error.errno not in UNREADABLE:
                    raise
                last = error
        if attempt < HYDRATE_RETRIES:
            probe_ok = probe(path)
            time.sleep(retry_delay(attempt))
    raise Unavailable("%s is online-only and Drive did not serve it after %d tries (%s); the next run repeats it" % (
        path, HYDRATE_RETRIES + 1, os.strerror(last.errno)))


def month_hashes(path):
    """Hashes of the lines already in a month file, reading back at most READ_BACK_CAP bytes."""
    try:
        size = os.stat(path).st_size
    except FileNotFoundError:
        return set(), 0

    def read_back():
        with open(path, "rb") as handle:
            if size > READ_BACK_CAP:
                handle.seek(size - READ_BACK_CAP)
                handle.readline()  # drop the partial line the cut landed in
            return handle.read().decode("utf-8", "replace")

    text = read_hydrating(path, "hashes", read_back)
    return {digest(line) for line in text.split("\n") if line}, size


def append_lines(path, lines):
    """Append whole lines and confirm by the file's size. Returns the bytes added.

    A month file whose last byte is not a newline was cut short (a run killed
    between two writes, a sync client that lost the tail): the payload then
    starts with a newline, so the fragment stays a line of its own and the new
    record is not glued onto it.
    """
    payload = ("\n".join(lines) + "\n").encode("utf-8")
    try:
        before = os.stat(path).st_size
    except FileNotFoundError:
        before = 0
    if before:
        def last_byte():
            with open(path, "rb") as handle:
                handle.seek(before - 1)
                return handle.read(1)

        if read_hydrating(path, "tail", last_byte) != b"\n":
            payload = b"\n" + payload
    with open(path, "ab") as handle:
        handle.write(payload)
        handle.flush()
        os.fsync(handle.fileno())
    after = os.stat(path).st_size
    if after < before + len(payload):
        raise OSError("%s holds %d bytes after appending %d to %d" % (path, after, len(payload), before))
    return len(payload)


def write_records(directory, kind, items):
    """items: [(time or None, line)] sorted. Append each to its month file once.

    Returns (written, duplicates). Raises on any failure so the cursor stays put.
    """
    by_month = {}
    for moment, line in items:
        by_month.setdefault(month_of(moment if moment is not None else common.now()), []).append(line)
    written = duplicates = 0
    for month in sorted(by_month):
        path = os.path.join(directory, "%s-%s.jsonl" % (kind, month))
        seen, _ = month_hashes(path)
        fresh = []
        for line in by_month[month]:
            key = digest(line)
            if key in seen:
                duplicates += 1
                continue
            seen.add(key)
            fresh.append(line)
        if fresh:
            common.ensure_dir(directory, 0o755)
            append_lines(path, fresh)
            written += len(fresh)
    return written, duplicates


# ---- one kind ----------------------------------------------------------------

def select(records, cursor, limit):
    """Records not exported yet, oldest first, at most `limit`: [(time, line)], deferred."""
    since = float(cursor.get("since", 0))
    at_since = set(cursor.get("at", []))
    untimed_seen = set(cursor.get("untimed", []))
    chosen = []
    for record in records:
        line = canonical(record)
        moment = record_time(record)
        key = digest(line)
        if moment is None:
            if key in untimed_seen:
                continue
        elif moment < since or (moment == since and key in at_since):
            continue
        chosen.append((moment, line, key))
    chosen.sort(key=lambda item: (item[0] if item[0] is not None else float("inf"), item[1]))
    deferred = max(0, len(chosen) - limit)
    return chosen[:limit], deferred


def has_ids(records):
    return bool(records) and all(isinstance(r.get("id"), int) and not isinstance(r.get("id"), bool) for r in records)


def select_by_id(records, cursor, limit):
    """Run records, by the ledger's row id: [(time, line, hash, id)], deferred.

    A row id is assigned when the row is inserted, under sqlite's one write lock,
    so ids rise in commit order. A time does not: two recorders waiting on the
    ledger lock commit in the order they got it, with the times they took before
    waiting, and the later commit can carry the earlier time. A record is new when
    its id is above the last exported one OR its time is above the cursor's (a
    ledger that was recreated starts its ids again); the month files' hashes catch
    the rest. They are written lowest id first, so what --max leaves waiting is
    always above what it wrote.
    """
    last = cursor.get("last_id")
    since = float(cursor.get("since", 0))
    chosen = []
    for record in records:
        moment = record_time(record)
        if isinstance(last, int) and record["id"] <= last and (moment is None or moment <= since):
            continue
        line = canonical(record)
        chosen.append((moment, line, digest(line), record["id"]))
    chosen.sort(key=lambda item: item[3])
    deferred = max(0, len(chosen) - limit)
    return chosen[:limit], deferred


def advance(cursor, exported, last_id=None):
    """The cursor after `exported` [(time, line, hash, ...)] was written."""
    since = float(cursor.get("since", 0))
    at = set(cursor.get("at", []))
    untimed = list(cursor.get("untimed", []))
    for moment, _, key, *_ in exported:
        if moment is None:
            untimed.append(key)
        elif moment > since:
            since, at = moment, {key}
        elif moment == since:
            at.add(key)
    result = {"since": since, "at": sorted(at), "untimed": untimed[-UNTIMED_KEEP:]}
    if last_id is not None:
        result["last_id"] = last_id
    return result


def export_kind(kind, directory, cursors, limit):
    """Returns a dict of counts for the report; raises on failure (cursor untouched)."""
    cursor = cursors.get(kind, {})
    if kind == "quota-history":
        records, offset, invalid = read_quota(int(cursor.get("offset", 0)), limit)
        items = [(record_time(record), canonical(record)) for record in records]
        items.sort(key=lambda item: (item[0] if item[0] is not None else float("inf"), item[1]))
        written, duplicates = write_records(directory, kind, items)
        cursors[kind] = {"offset": offset}
        return {"written": written, "duplicates": duplicates, "invalid": invalid, "deferred": 0}
    if kind == "spare-queue":
        records = sorted(fetch(kind, 0), key=lambda record: record.get("id") if isinstance(record.get("id"), int) else 0)
        items = [(record_time(record), canonical(record)) for record in records]
        written, duplicates = write_records(directory, kind, items[:limit])
        return {"written": written, "duplicates": duplicates, "invalid": 0, "deferred": max(0, len(items) - limit)}
    since = float(cursor.get("since", 0))
    records = fetch(kind, max(0.0, since - RUN_FETCH_MARGIN) if kind == "runs" and since else since)
    if kind == "runs" and has_ids(records):
        chosen, deferred = select_by_id(records, cursor, limit)
        top = max([cursor.get("last_id", 0)] + [item[3] for item in chosen]) if chosen else cursor.get("last_id")
        written, duplicates = write_records(directory, kind, [(item[0], item[1]) for item in chosen])
        cursors[kind] = advance(cursor, chosen, top)
    else:
        chosen, deferred = select(records, cursor, limit)
        written, duplicates = write_records(directory, kind, [(moment, line) for moment, line, _ in chosen])
        cursors[kind] = advance(cursor, chosen)
    return {"written": written, "duplicates": duplicates, "invalid": 0, "deferred": deferred}


# ---- the command --------------------------------------------------------------

def refuse(message, as_json):
    if as_json:
        common.emit({"ok": False, "refused": message})
    sys.stderr.write("fleet export: %s\n" % message)
    return 3


def can_list(directory):
    status, _, _ = common.run(["/bin/ls", directory], timeout=15)
    return status == 0


def do_export(limit, as_json):
    hive = common.hive_dir()
    if not hive:
        return refuse("no hive is declared (SC_HIVE_DIR in paths.env, or FLEET_HIVE_DIR); nothing exported", as_json)
    if not os.path.isdir(hive):
        return refuse("the hive is not there (%s): Drive not mounted? nothing exported" % hive, as_json)
    if not can_list(hive):
        return refuse(
            "this process cannot list the hive (%s). A launchd job has no Full Disk Access; "
            "run fleet export from a terminal or a session end. Nothing exported" % hive,
            as_json,
        )
    directory = common.export_dir()
    cursor_path = os.path.join(common.state_dir(), "export-cursor.json")
    cursors = common.load_json(cursor_path, {})
    if not isinstance(cursors, dict):
        cursors = {}
    report, errors, skipped = {}, [], {}
    for kind in KINDS:
        try:
            report[kind] = export_kind(kind, directory, cursors, limit)
        except Unavailable as error:
            skipped[kind] = str(error)
        except (OSError, RuntimeError) as error:
            errors.append("%s: %s" % (kind, error))
        else:
            common.atomic_write_json(cursor_path, cursors)  # after each kind, so a later failure keeps this one
    ok = not errors
    now = common.now()
    if ok:
        common.atomic_write_json(os.path.join(common.state_dir(), "export.json"), {"at": now, "dir": directory})
        write_age(export=now)
    result = {
        "ok": ok,
        "dir": directory,
        "written": {kind: counts["written"] for kind, counts in report.items()},
        "duplicates": {kind: counts["duplicates"] for kind, counts in report.items() if counts["duplicates"]},
        "deferred": {kind: counts["deferred"] for kind, counts in report.items() if counts["deferred"]},
        "skipped": skipped,
        "errors": errors,
    }
    common.log_event("export", ok=ok, written=result["written"])
    if as_json:
        common.emit(result)
    else:
        total = sum(result["written"].values())
        words = ", ".join("%s +%d" % (kind, count) for kind, count in result["written"].items())
        print("fleet export: %s (%s) -> %s" % ("nothing new" if total == 0 and ok else "done", words, directory))
        for kind, reason in skipped.items():
            print("fleet export: skipped %s: %s" % (kind, reason))
        for kind, count in result["deferred"].items():
            print("fleet export: %d %s record(s) wait for the next run (--max %d)" % (count, kind, limit))
        for message in errors:
            sys.stderr.write("fleet export: FAILED %s\n" % message)
    return 0 if ok else 1


def run_locked(argv):
    """Re-run this command under proc.sh's single-flight lock; the lock is local."""
    common.ensure_dir(common.state_dir())
    command = [
        "/bin/bash", "-c", LOCK_SH, "fleet-export", LIB_DIR,
        os.path.join(common.state_dir(), "export.lock"), sys.executable, FLEET_PY, "export",
    ] + argv
    child = subprocess.Popen(command, env=dict(os.environ, FLEET_EXPORT_LOCKED="1"), start_new_session=True)
    try:
        return child.wait(timeout=RUN_TIMEOUT)
    except subprocess.TimeoutExpired:
        os.killpg(child.pid, signal.SIGKILL)
        child.wait()
        sys.stderr.write("fleet export: still running after %d s; killed. The next run reclaims the lock\n" % RUN_TIMEOUT)
        return 1


def main(argv):
    as_json, limit, rest = False, DEFAULT_MAX, list(argv)
    while rest:
        word = rest.pop(0)
        if word == "--json":
            as_json = True
        elif word == "--max" and rest and rest[0].isdigit() and int(rest[0]) > 0:
            limit = int(rest.pop(0))
        elif word in ("-h", "--help"):
            print("usage: fleet export [--json] [--max N]")
            return 0
        else:
            sys.stderr.write("usage: fleet export [--json] [--max N]\n")
            return 2
    if os.environ.get("FLEET_EXPORT_LOCKED") != "1":
        return run_locked(argv)
    return do_export(limit, as_json)
