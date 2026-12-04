#!/usr/bin/env python3
"""Symlink-safe hashing and exclusive artifact publication. Prints no content."""

import hashlib
import fcntl
import os
import stat
import sys
from contextlib import contextmanager


DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
FILE_FLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC


@contextmanager
def root_lock(root: str):
    lock_dir = "/private/tmp/system-config-artifact-locks"
    try:
        os.mkdir(lock_dir, 0o700)
    except FileExistsError:
        pass
    info = os.lstat(lock_dir)
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
        raise OSError("unsafe lock directory")
    key = hashlib.sha256(os.path.abspath(root).encode()).hexdigest()
    dir_fd = os.open(lock_dir, DIR_FLAGS)
    try:
        fd = os.open(
            key,
            os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC,
            0o600,
            dir_fd=dir_fd,
        )
    finally:
        os.close(dir_fd)
    try:
        lock_info = os.fstat(fd)
        if not stat.S_ISREG(lock_info.st_mode) or lock_info.st_uid != os.getuid():
            raise OSError("unsafe lock file")
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def open_parent(path: str):
    absolute = os.path.abspath(path)
    parts = [part for part in absolute.split(os.sep) if part]
    if not parts:
        raise OSError("path has no file component")
    fd = os.open(os.sep, DIR_FLAGS)
    try:
        for part in parts[:-1]:
            next_fd = os.open(part, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd, parts[-1]
    except Exception:
        os.close(fd)
        raise


def open_directory(path: str):
    absolute = os.path.abspath(path)
    parts = [part for part in absolute.split(os.sep) if part]
    fd = os.open(os.sep, DIR_FLAGS)
    try:
        for part in parts:
            next_fd = os.open(part, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd
    except Exception:
        os.close(fd)
        raise


def open_regular(path: str):
    parent_fd, name = open_parent(path)
    try:
        fd = os.open(name, FILE_FLAGS, dir_fd=parent_fd)
    finally:
        os.close(parent_fd)
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode):
        os.close(fd)
        raise OSError("source is not regular")
    return fd, info


def digest(path: str):
    fd, _ = open_regular(path)
    hashed = hashlib.sha256()
    try:
        while True:
            chunk = os.read(fd, 1024 * 1024)
            if not chunk:
                break
            hashed.update(chunk)
    finally:
        os.close(fd)
    print(hashed.hexdigest())


def digest_at_root(path: str, root: str):
    with root_lock(root):
        digest(path)


def same_file(a, b):
    return (a.st_dev, a.st_ino, a.st_size, a.st_mtime_ns) == (
        b.st_dev, b.st_ino, b.st_size, b.st_mtime_ns
    )


def unlink_owned(root_fd, name, dest_info):
    try:
        current = os.stat(name, dir_fd=root_fd, follow_symlinks=False)
        if current.st_dev == dest_info.st_dev and current.st_ino == dest_info.st_ino:
            os.unlink(name, dir_fd=root_fd)
    except FileNotFoundError:
        pass


def unlink_matching(path: str, expected: str):
    parent_fd, name = open_parent(path)
    try:
        fd = os.open(name, FILE_FLAGS, dir_fd=parent_fd)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode):
                return 4
            hashed = hashlib.sha256()
            while True:
                chunk = os.read(fd, 1024 * 1024)
                if not chunk:
                    break
                hashed.update(chunk)
            after = os.fstat(fd)
            current = os.stat(name, dir_fd=parent_fd, follow_symlinks=False)
            if hashed.hexdigest() != expected or not same_file(before, after) or not same_file(before, current):
                return 5
            os.unlink(name, dir_fd=parent_fd)
            return 0
        finally:
            os.close(fd)
    finally:
        os.close(parent_fd)


def copy_exclusive(source: str, root: str, name: str, expected: str, mode: int):
    if not name or name in (".", "..") or os.sep in name:
        return 4
    source_fd, source_before = open_regular(source)
    root_fd = open_directory(root)
    dest_fd = None
    dest_info = None
    complete = False
    try:
        try:
            dest_fd = os.open(
                name,
                os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                mode,
                dir_fd=root_fd,
            )
        except FileExistsError:
            return 3
        dest_info = os.fstat(dest_fd)
        hashed = hashlib.sha256()
        while True:
            chunk = os.read(source_fd, 1024 * 1024)
            if not chunk:
                break
            hashed.update(chunk)
            view = memoryview(chunk)
            while view:
                written = os.write(dest_fd, view)
                view = view[written:]
        source_after = os.fstat(source_fd)
        if hashed.hexdigest() != expected or not same_file(source_before, source_after):
            unlink_owned(root_fd, name, dest_info)
            return 5
        os.fsync(dest_fd)
        os.fchmod(dest_fd, mode)
        current = os.stat(name, dir_fd=root_fd, follow_symlinks=False)
        if (
            not stat.S_ISREG(current.st_mode)
            or current.st_dev != dest_info.st_dev
            or current.st_ino != dest_info.st_ino
        ):
            return 4
        complete = True
        return 0
    finally:
        if dest_info is not None and not complete:
            unlink_owned(root_fd, name, dest_info)
        os.close(source_fd)
        os.close(root_fd)
        if dest_fd is not None:
            os.close(dest_fd)


def main():
    try:
        if len(sys.argv) == 3 and sys.argv[1] == "digest":
            digest(sys.argv[2])
            return 0
        if len(sys.argv) == 7 and sys.argv[1] == "copy":
            with root_lock(sys.argv[3]):
                return copy_exclusive(
                    sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], int(sys.argv[6], 8)
                )
        if len(sys.argv) == 4 and sys.argv[1] == "unlink-matching":
            return unlink_matching(sys.argv[2], sys.argv[3])
        if len(sys.argv) == 4 and sys.argv[1] == "digest-root":
            digest_at_root(sys.argv[2], sys.argv[3])
            return 0
    except (OSError, ValueError):
        return 4
    return 2


if __name__ == "__main__":
    sys.exit(main())
