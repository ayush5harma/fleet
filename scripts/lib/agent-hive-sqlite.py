#!/usr/bin/env python3
"""Archive live SQLite databases with consistent, atomic snapshots."""

import argparse
from contextlib import closing
import os
from pathlib import Path
import shutil
import sqlite3
import sys
import tempfile
import time


def safe_destination(path):
    """Reject links in the destination path and nonregular existing targets."""
    current = Path(path).absolute()
    for part in (current, *current.parents):
        if part.is_symlink():
            raise ValueError("destination contains a symbolic link")
    if current.exists() and not current.is_dir():
        raise ValueError("destination is not a directory")


def open_source(source, timeout):
    uri = source.as_uri()
    live = sqlite3.connect(uri + "?mode=ro", uri=True, timeout=timeout)
    try:
        live.execute("PRAGMA schema_version")
    except sqlite3.OperationalError:
        live.close()
        # Apple's SQLite needs writable WAL sidecars for a closed WAL DB
        # (2026-09-27). Query-only blocks application writes on this fallback.
        live = sqlite3.connect(uri + "?mode=rw", uri=True, timeout=timeout)
        try:
            live.execute("PRAGMA query_only=ON")
        except sqlite3.Error:
            live.close()
            raise
    except sqlite3.Error:
        live.close()
        raise
    return live


def snapshot(source, target, scratch, timeout):
    deadline = time.monotonic() + timeout
    local = scratch / source.name
    temporary = None

    def progress(_status, _remaining, _total):
        if time.monotonic() >= deadline:
            raise TimeoutError("SQLite backup timed out")

    try:
        # 2026-09-27: online backup includes committed WAL pages while agy keeps its DB open.
        with closing(open_source(source, min(timeout, 0.1))) as live:
            with closing(sqlite3.connect(local)) as copy:
                os.chmod(local, 0o600)
                live.backup(copy, pages=64, progress=progress, sleep=0.05)
        if time.monotonic() >= deadline:
            raise TimeoutError("SQLite backup timed out")
        # Apple's SQLite 3.54 cannot reopen this completed WAL-format snapshot
        # without sidecars (2026-09-27). Only this private copy is immutable;
        # the live source must still participate in WAL locking and backup.
        with closing(sqlite3.connect(local.as_uri() + "?mode=ro&immutable=1", uri=True)) as copy:
            if copy.execute("PRAGMA quick_check").fetchone() != ("ok",):
                raise sqlite3.DatabaseError("snapshot failed integrity check")
        fd, name = tempfile.mkstemp(prefix=".agent-hive-", suffix=".tmp", dir=target.parent)
        temporary = Path(name)
        with os.fdopen(fd, "wb") as output, local.open("rb") as input_file:
            shutil.copyfileobj(input_file, output)
            output.flush()
            os.fsync(output.fileno())
        if target.is_symlink() or (target.exists() and not target.is_file()):
            raise ValueError("destination file is unsafe")
        os.replace(temporary, target)
        temporary = None
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def archive(source_dir, destination_dir, timeout=5.0):
    source_dir = Path(source_dir).absolute()
    destination_dir = Path(destination_dir)
    if timeout <= 0:
        raise ValueError("timeout must be positive")
    if not source_dir.exists():
        print(f"source absent: {source_dir}")
        return 0
    if source_dir.is_symlink() or not source_dir.is_dir():
        print(f"unsafe source: {source_dir}", file=sys.stderr)
        return 1
    try:
        safe_destination(destination_dir)
        destination_dir.mkdir(parents=True, exist_ok=True)
        safe_destination(destination_dir)
    except (OSError, ValueError) as error:
        print(f"unsafe destination: {destination_dir}: {error}", file=sys.stderr)
        return 1

    errors = 0
    with tempfile.TemporaryDirectory(prefix="agent-hive-sqlite-") as scratch_name:
        scratch = Path(scratch_name)
        for source in sorted(source_dir.iterdir()):
            if not source.name.endswith(".db"):
                continue
            if source.is_symlink() or not source.is_file():
                print(f"skipped unsafe source: {source.name}", file=sys.stderr)
                errors += 1
                continue
            target = destination_dir / source.name
            try:
                if target.is_symlink() or (target.exists() and not target.is_file()):
                    raise ValueError("destination file is unsafe")
                snapshot(source, target, scratch, timeout)
                print(f"archived: {source.name}")
            except (OSError, sqlite3.Error, TimeoutError, ValueError) as error:
                print(f"archive failed: {source.name}: {type(error).__name__}", file=sys.stderr)
                errors += 1
    return int(errors != 0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source_dir", type=Path)
    parser.add_argument("destination_dir", type=Path)
    parser.add_argument("--timeout", type=float, default=5.0,
                        help="maximum seconds per database backup (default: 5)")
    args = parser.parse_args()
    try:
        return archive(args.source_dir, args.destination_dir, args.timeout)
    except ValueError as error:
        parser.error(str(error))


if __name__ == "__main__":
    sys.exit(main())
