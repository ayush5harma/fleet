"""Shared pieces of the fleet command: where things live, the ledger, small I/O.

Standard library only. Every location can be redirected with an environment
variable so a test suite runs against a scratch directory and never against
the owner's state.

    FLEET_STATE_DIR    ledger and queues          ~/.local/state/system-config/fleet
    FLEET_CACHE_DIR    readings, inventory        ~/.cache/system-config/fleet
    FLEET_CONFIG_DIR   what the flake rendered    ~/.config/system-config/fleet
    FLEET_HIVE_DIR     this host's Drive hive     SC_HIVE_DIR from paths.env
    FLEET_PATHS_ENV    the paths file             /etc/system-config/paths.env
    FLEET_NOW          the clock, epoch seconds   time.time()
"""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time

# Starting values. The owner set hold_percent and drain_hours on 2026-11-30;
# the others are the plan's first guesses, to be tuned from run records.
DEFAULT_POLICY = {
    "hold_percent": 80,
    "drain_hours": 12,
    "pace_band_points": 10,
    "five_hour_delegate_cap_percent": 85,
    "blind_after_minutes": 60,
    "cooldown_minutes": [15, 120],
    "heavy_slots": 2,
    "week_hours": 168,
    "expired_unused_target_percent": 5,
}

EMPTY_ACCOUNTS = {"claude": [], "agy": [], "codex": []}


def expand(path):
    return os.path.expanduser(path) if path else path


def ensure_dir(path, mode=0o700):
    os.makedirs(path, mode=mode, exist_ok=True)
    return path


def state_dir():
    return os.environ.get("FLEET_STATE_DIR") or expand("~/.local/state/system-config/fleet")


def cache_dir():
    return os.environ.get("FLEET_CACHE_DIR") or expand("~/.cache/system-config/fleet")


def config_dir():
    return os.environ.get("FLEET_CONFIG_DIR") or expand("~/.config/system-config/fleet")


def paths_env(path=None):
    """The SC_* variables of paths.env as a dict; empty when the file is absent."""
    path = path or os.environ.get("FLEET_PATHS_ENV") or "/etc/system-config/paths.env"
    values = {}
    try:
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                if line.startswith("export "):
                    line = line[len("export "):]
                key, _, value = line.partition("=")
                value = value.strip()
                if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
                    value = value[1:-1]
                values[key.strip()] = value
    except OSError:
        pass
    return values


def hive_dir():
    """This host's Drive hive, or None when no cloud path is declared."""
    return os.environ.get("FLEET_HIVE_DIR") or paths_env().get("SC_HIVE_DIR") or None


def export_dir():
    hive = hive_dir()
    return os.path.join(hive, "fleet") if hive else None


def now():
    override = os.environ.get("FLEET_NOW")
    return float(override) if override else time.time()


def load_json(path, default=None):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return default


def atomic_write_text(path, text, mode=0o600):
    """Write through a temp file in the same directory, then rename."""
    directory = ensure_dir(os.path.dirname(path) or ".")
    fd, temp = tempfile.mkstemp(prefix=".fleet-", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.chmod(temp, mode)
        os.replace(temp, path)
    except BaseException:
        try:
            os.unlink(temp)
        except OSError:
            pass
        raise


def atomic_write_json(path, value, mode=0o600):
    atomic_write_text(path, json.dumps(value, indent=2, sort_keys=True) + "\n", mode)


def policy():
    merged = dict(DEFAULT_POLICY)
    rendered = load_json(os.path.join(config_dir(), "policy.json"), {})
    if isinstance(rendered, dict):
        merged.update(rendered)
    return merged


def accounts():
    """Declared logins per tool, as the flake rendered them."""
    declared = load_json(os.path.join(config_dir(), "accounts.json"), None)
    merged = {tool: list(entries) for tool, entries in EMPTY_ACCOUNTS.items()}
    if isinstance(declared, dict):
        for tool, entries in declared.items():
            if isinstance(entries, list):
                merged[tool] = entries
    return merged


def paused():
    """True while `fleet pause` is in force: no automatic work, launchers bypass fleet."""
    return os.path.exists(os.path.join(state_dir(), "paused"))


# How long a first use of the ledger waits for another process that is
# creating it, in seconds.
LEDGER_OPEN_S = 10


def retry_locked(step):
    """Run step(); run it again while sqlite reports the database locked.

    busy_timeout does not cover everything a first use does: the switch to WAL
    and a read that turns into a write fail at once with "database is locked"
    when another process holds the file, and five sessions asking `fleet up`
    of a ledger that did not exist yet lost one of them that way (7 runs in
    20 of test/fleet/up-race.sh on the personal Mac, 2026-12-20).
    """
    deadline = time.monotonic() + LEDGER_OPEN_S
    delay = 0.01
    while True:
        try:
            return step()
        except sqlite3.OperationalError as error:
            if "locked" not in str(error) or time.monotonic() >= deadline:
                raise
            time.sleep(delay)
            delay = min(delay * 2, 0.2)


def db():
    """The live ledger. Local only: sqlite does not belong on a synced folder."""
    path = os.path.join(ensure_dir(state_dir()), "ledger.db")
    conn = sqlite3.connect(path, timeout=5)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA busy_timeout=5000")

    def prepare():
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("CREATE TABLE IF NOT EXISTS schema_versions (module TEXT PRIMARY KEY, version INTEGER NOT NULL)")

    retry_locked(prepare)
    return conn


def ensure_schema(conn, module, migrations):
    """Apply a module's migrations once each.

    `migrations` is a list of (version, [sql, ...]) in ascending order. Each
    command file owns its own tables under its own module name, so two
    commands never edit one schema list.

    Each version is applied under the write lock, with the stored version read
    again inside it: two processes that both read "not applied" used to both
    apply it, and the one that lost the lock failed instead of waiting.
    """
    def stored():
        row = conn.execute("SELECT version FROM schema_versions WHERE module = ?", (module,)).fetchone()
        return row["version"] if row else 0

    def apply(version, statements):
        conn.execute("BEGIN IMMEDIATE")
        try:
            if stored() < version:
                for statement in statements:
                    conn.execute(statement)
                conn.execute(
                    "INSERT INTO schema_versions (module, version) VALUES (?, ?) "
                    "ON CONFLICT(module) DO UPDATE SET version = excluded.version",
                    (module, version),
                )
            conn.execute("COMMIT")
        except BaseException:
            conn.execute("ROLLBACK")
            raise

    current = retry_locked(stored)
    for version, statements in migrations:
        if version <= current:
            continue
        # Explicit transactions for the migration: the module's default mode
        # would not put the DDL inside one.
        mode = conn.isolation_level
        conn.isolation_level = None
        try:
            retry_locked(lambda v=version, st=statements: apply(v, st))
        finally:
            conn.isolation_level = mode
        current = version
    return current


def emit(value, stream=None):
    (stream or sys.stdout).write(json.dumps(value, sort_keys=True) + "\n")


def run(argv, timeout=20, env=None, input_text=None):
    """Run a command with a bound. Returns (status, stdout, stderr); 124 on timeout, 127 if absent."""
    try:
        done = subprocess.run(
            argv, capture_output=True, text=True, timeout=timeout, env=env, input=input_text, check=False
        )
        return done.returncode, done.stdout, done.stderr
    except subprocess.TimeoutExpired as error:
        return 124, error.stdout or "", error.stderr or ""
    except FileNotFoundError:
        return 127, "", "%s: not found" % argv[0]


def log_event(kind, **fields):
    """Append one line to the event log. Best effort: logging never fails a command."""
    try:
        record = dict(fields, kind=kind, at=now())
        with open(os.path.join(ensure_dir(cache_dir()), "events.jsonl"), "a", encoding="utf-8") as handle:
            handle.write(json.dumps(record, sort_keys=True) + "\n")
    except OSError:
        pass


def die(message, code=2):
    sys.stderr.write("fleet: %s\n" % message)
    sys.exit(code)
