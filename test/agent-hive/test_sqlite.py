#!/usr/bin/env python3
"""Focused checks for live agy conversation snapshots."""

import importlib.util
from contextlib import closing
import os
from pathlib import Path
import sqlite3
import sys
sys.dont_write_bytecode = True
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/lib/agent-hive-sqlite.py"
spec = importlib.util.spec_from_file_location("agent_hive_sqlite", SCRIPT)
archive = importlib.util.module_from_spec(spec)
spec.loader.exec_module(archive)


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        root = Path(self.scratch.name).resolve()
        self.source = root / "source"
        self.target = root / "target"
        self.source.mkdir()

    def rows(self, path):
        with sqlite3.connect(path) as db:
            return db.execute("SELECT value FROM entries ORDER BY value").fetchall()

    def test_live_wal_content_and_removed_sources(self):
        path = self.source / "conversation.db"
        with sqlite3.connect(path) as db:
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("CREATE TABLE entries(value TEXT)")
            db.execute("INSERT INTO entries VALUES ('first')")
            db.commit()
            self.assertTrue(Path(str(path) + "-wal").exists())
            self.assertEqual(0, archive.archive(self.source, self.target, timeout=1))
            self.assertFalse((self.target / (path.name + "-wal")).exists())
            self.assertEqual([("first",)], self.rows(self.target / path.name))
            self.assertEqual(0o600, (self.target / path.name).stat().st_mode & 0o777)
            db.execute("INSERT INTO entries VALUES ('second')")
            db.commit()
            self.assertEqual(0, archive.archive(self.source, self.target, timeout=1))
            self.assertEqual([("first",), ("second",)], self.rows(self.target / path.name))
        path.unlink()
        self.assertEqual(0, archive.archive(self.source, self.target, timeout=1))
        self.assertEqual([("first",), ("second",)], self.rows(self.target / path.name))

    def test_closed_wal_source_stays_query_only(self):
        path = self.source / "closed.db"
        with closing(sqlite3.connect(path)) as db:
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("CREATE TABLE entries(value TEXT)")
            db.execute("INSERT INTO entries VALUES ('closed')")
            db.commit()
            db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        for suffix in ("-wal", "-shm"):
            Path(str(path) + suffix).unlink(missing_ok=True)
        self.assertFalse(Path(str(path) + "-wal").exists())
        before = path.read_bytes()
        with closing(archive.open_source(path, 0.1)) as db:
            with self.assertRaises(sqlite3.OperationalError):
                db.execute("INSERT INTO entries VALUES ('forbidden')")
        self.assertEqual(0, archive.archive(self.source, self.target, timeout=1))
        self.assertEqual(before, path.read_bytes())
        self.assertEqual([("closed",)], self.rows(self.target / path.name))

    def test_corrupt_and_locked_source_keep_last_good_snapshot(self):
        path = self.source / "conversation.db"
        with sqlite3.connect(path) as db:
            db.execute("CREATE TABLE entries(value TEXT)")
            db.execute("INSERT INTO entries VALUES ('good')")
        self.assertEqual(0, archive.archive(self.source, self.target, timeout=1))
        path.write_bytes(b"not a SQLite database")
        self.assertEqual(1, archive.archive(self.source, self.target, timeout=0.2))
        self.assertEqual([("good",)], self.rows(self.target / path.name))
        path.unlink()
        with sqlite3.connect(path) as db:
            db.execute("CREATE TABLE entries(value TEXT)")
            db.execute("INSERT INTO entries VALUES ('new')")
        lock = sqlite3.connect(path, timeout=0)
        try:
            lock.execute("BEGIN EXCLUSIVE")
            self.assertEqual(1, archive.archive(self.source, self.target, timeout=0.2))
            self.assertEqual([("good",)], self.rows(self.target / path.name))
        finally:
            lock.rollback()
            lock.close()

    def test_destination_symlinks_are_rejected(self):
        path = self.source / "conversation.db"
        with sqlite3.connect(path) as db:
            db.execute("CREATE TABLE entries(value TEXT)")
        other = Path(self.scratch.name) / "elsewhere"
        other.mkdir()
        self.target.symlink_to(other, target_is_directory=True)
        self.assertEqual(1, archive.archive(self.source, self.target, timeout=1))
        self.assertFalse((other / path.name).exists())
        self.target.unlink()
        self.target.mkdir()
        (self.target / path.name).symlink_to(other / "stolen.db")
        self.assertEqual(1, archive.archive(self.source, self.target, timeout=1))
        self.assertFalse((other / "stolen.db").exists())


if __name__ == "__main__":
    unittest.main()
