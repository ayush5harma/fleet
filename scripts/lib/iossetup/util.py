"""Shared plumbing for ios-setup: output, process running, tool discovery, paths.

Standard library only, so `python3 scripts/ios-setup.py` works on a Mac that
has none of fleet installed. Everything that talks to a device goes through an
external tool found by `Tools`, never through an import, because the tool that
knows the device protocols (pymobiledevice3) lives in an environment of its own
(a uv tool, scripts/tools-update.sh) and not in this interpreter.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence

PATHS_ENV = "/etc/system-config/paths.env"
ICLOUD_DRIVE = "Library/Mobile Documents/com~apple~CloudDocs"


class SetupError(Exception):
    """A failure with a message a person can act on; the CLI prints it and exits 1."""


# ── Output ──────────────────────────────────────────────────────────────────
class Ui:
    """Line-oriented output with stable prefixes, so a run reads the same in a
    terminal, a log and a test. `quiet` keeps only warnings and failures."""

    def __init__(self, stream=None, quiet: bool = False, interactive: Optional[bool] = None):
        self.out = stream or sys.stdout
        self.quiet = quiet
        self.interactive = sys.stdin.isatty() if interactive is None else interactive
        self.warnings: List[str] = []
        self.failures: List[str] = []
        self.todos: List[str] = []   # what a full run ends by listing as still the person's

    def _emit(self, text: str) -> None:
        self.out.write(text + "\n")
        self.out.flush()

    def stage(self, title: str) -> None:
        if not self.quiet:
            self._emit(f"==> {title}")

    def info(self, text: str) -> None:
        if not self.quiet:
            self._emit(f"  {text}")

    def ok(self, text: str) -> None:
        if not self.quiet:
            self._emit(f"  ok    {text}")

    def would(self, text: str) -> None:
        self._emit(f"  would {text}")

    def todo(self, text: str, short: Optional[str] = None) -> None:
        """`short` is the line for the closing list; "" leaves it out of it."""
        line = text if short is None else short
        if line and line not in self.todos:
            self.todos.append(line)
        self._emit(f"  todo  {text}")

    def warn(self, text: str) -> None:
        self.warnings.append(text)
        self._emit(f"  WARN  {text}")

    def fail(self, text: str) -> None:
        self.failures.append(text)
        self._emit(f"  FAIL  {text}")

    def ask(self, question: str, default: bool = False) -> bool:
        """A yes/no question. Without a terminal the default is the answer, so
        an unattended run never blocks and never takes a `yes` nobody gave."""
        if not self.interactive:
            return default
        hint = "[Y/n]" if default else "[y/N]"
        try:
            reply = input(f"  {question} {hint} ").strip().lower()
        except EOFError:
            return default
        if not reply:
            return default
        return reply in ("y", "yes")

    def pause(self, text: str) -> None:
        if not self.interactive:
            return
        try:
            input(f"  {text} (Return to continue) ")
        except EOFError:
            pass


# ── Processes ───────────────────────────────────────────────────────────────
class Result:
    def __init__(self, argv: Sequence[str], code: int, out: str, err: str):
        self.argv, self.code, self.out, self.err = list(argv), code, out, err

    @property
    def ok(self) -> bool:
        return self.code == 0

    def tail(self, lines: int = 4) -> str:
        """The end of what the tool said, for an error line. stderr first: the
        device tools print progress on stdout and the reason on stderr."""
        text = (self.err.strip() or self.out.strip()).splitlines()
        return " | ".join(line.strip() for line in text[-lines:] if line.strip())


class Runner:
    """Runs external commands. `read` always runs; `act` is skipped under
    --dry-run and reported, so a dry run shows every change it would make and
    makes none. Nothing goes through a shell, and a secret is only ever passed
    as `input` (stdin), never in argv."""

    def __init__(self, ui: Ui, dry_run: bool = False, env: Optional[Dict[str, str]] = None):
        self.ui = ui
        self.dry_run = dry_run
        self.env = dict(env if env is not None else os.environ)

    def read(self, argv: Sequence[str], timeout: Optional[float] = 120, input: Optional[str] = None,
             env: Optional[Dict[str, str]] = None, cwd: Optional[str] = None) -> Result:
        return self._run(argv, timeout, input, env, cwd)

    def act(self, what: str, argv: Sequence[str], timeout: Optional[float] = 600,
            input: Optional[str] = None, env: Optional[Dict[str, str]] = None,
            cwd: Optional[str] = None) -> Optional[Result]:
        if self.dry_run:
            self.ui.would(what)
            return None
        return self._run(argv, timeout, input, env, cwd)

    def stream(self, argv: Sequence[str], on_line, input: Optional[str] = None,
               env: Optional[Dict[str, str]] = None) -> Result:
        """Run to the end, handing each line of output to `on_line` as it
        arrives: a backup runs for an hour, and silence for an hour reads as
        a hang. Returns the last lines, which is where a tool puts its verdict."""
        full_env = dict(self.env)
        if env:
            full_env.update(env)
        try:
            proc = subprocess.Popen(list(argv), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, env=full_env, errors="replace")
        except FileNotFoundError:
            return Result(argv, 127, "", f"{argv[0]}: not found")
        assert proc.stdin is not None and proc.stdout is not None
        try:
            if input is not None:
                proc.stdin.write(input)
            proc.stdin.close()
        except BrokenPipeError:
            pass
        kept: List[str] = []
        for line in proc.stdout:
            line = line.rstrip("\n")
            kept = (kept + [line])[-40:]
            on_line(line)
        return Result(argv, proc.wait(), "\n".join(kept), "")

    def spawn(self, argv: Sequence[str], log: Path, env: Optional[Dict[str, str]] = None):
        """Start a helper that has to stay up (a port forward, a test runner).
        Its output goes to `log`; the caller stops it. None when it is absent."""
        full_env = dict(self.env)
        if env:
            full_env.update(env)
        log.parent.mkdir(parents=True, exist_ok=True)
        try:
            with open(log, "ab") as handle:
                return subprocess.Popen(list(argv), stdin=subprocess.DEVNULL, stdout=handle,
                                        stderr=subprocess.STDOUT, env=full_env, start_new_session=True)
        except (FileNotFoundError, PermissionError):
            return None

    def _run(self, argv: Sequence[str], timeout: Optional[float], input: Optional[str],
             env: Optional[Dict[str, str]], cwd: Optional[str] = None) -> Result:
        full_env = dict(self.env)
        if env:
            full_env.update(env)
        try:
            proc = subprocess.run(
                list(argv), input=input, capture_output=True, text=True, timeout=timeout,
                env=full_env, errors="replace", cwd=cwd,
            )
            return Result(argv, proc.returncode, proc.stdout, proc.stderr)
        except FileNotFoundError:
            return Result(argv, 127, "", f"{argv[0]}: not found")
        except subprocess.TimeoutExpired as exc:
            out = exc.stdout if isinstance(exc.stdout, str) else (exc.stdout or b"").decode("utf-8", "replace")
            return Result(argv, 124, out, f"timed out after {int(timeout or 0)}s")


def retry(fn, attempts: int = 3, delay: float = 2.0, backoff: float = 2.0):
    """Call fn until it returns something truthy. Device services drop a
    connection now and then (a relock, a USB renegotiation); a short, bounded
    retry is the difference between a flaky run and a finished one."""
    wait = delay
    last = None
    for attempt in range(attempts):
        last = fn()
        if last:
            return last
        if attempt + 1 < attempts:
            time.sleep(wait)
            wait *= backoff
    return last


# ── Tools ───────────────────────────────────────────────────────────────────
class Tools:
    """Finds the external tools. Order: IOS_SETUP_<NAME> (one tool, by path),
    then IOS_SETUP_TOOL_PATH (directories fleet's wrapper names by store path),
    then PATH. A missing tool is None, and each stage says which one it needs."""

    KNOWN = ("pymobiledevice3", "ideviceinstaller", "ios", "ipatool", "iproxy", "codesign",
             "security", "xcrun", "ditto", "zip", "tar", "signing-import", "plutil")

    def __init__(self, env: Optional[Dict[str, str]] = None):
        self.env = dict(env if env is not None else os.environ)
        self._cache: Dict[str, Optional[str]] = {}

    def find(self, name: str) -> Optional[str]:
        if name in self._cache:
            return self._cache[name]
        override = self.env.get("IOS_SETUP_" + re.sub(r"[^A-Z0-9]", "_", name.upper()))
        path: Optional[str] = None
        if override:
            path = override if os.access(override, os.X_OK) else None
        else:
            search = os.pathsep.join(p for p in (self.env.get("IOS_SETUP_TOOL_PATH"), self.env.get("PATH")) if p)
            path = shutil.which(name, path=search)
        self._cache[name] = path
        return path

    def need(self, name: str, why: str) -> str:
        path = self.find(name)
        if not path:
            raise SetupError(f"{name} is not installed ({why}); `ios-setup doctor` lists what is missing")
        return path

    def pmd3_python(self) -> Optional[str]:
        """The interpreter pymobiledevice3 runs in, for the one helper that
        needs its Python API (pmd3_helper.py). A uv or pipx tool starts with a
        shebang naming its own environment's python."""
        override = self.env.get("IOS_SETUP_PMD3_PYTHON")
        if override:
            return override if os.access(override, os.X_OK) else None
        exe = self.find("pymobiledevice3")
        if not exe:
            return None
        try:
            with open(os.path.realpath(exe), "rb") as handle:
                first = handle.readline(512).decode("utf-8", "replace").strip()
        except OSError:
            return None
        if not first.startswith("#!"):
            return None
        parts = first[2:].split()
        if not parts:
            return None
        # `#!/usr/bin/env python3` names no environment; only an absolute
        # interpreter inside the tool's own venv is safe to import from.
        if os.path.basename(parts[0]) == "env":
            return None
        return parts[0] if os.access(parts[0], os.X_OK) else None


# ── Paths ───────────────────────────────────────────────────────────────────
def read_paths_env(path: Optional[str] = None) -> Dict[str, str]:
    """KEY='value' lines of fleet's paths.env. Absent on a Mac without fleet:
    then nothing is declared and every path comes from the manifest."""
    target = path or os.environ.get("SC_PATHS_ENV") or PATHS_ENV
    values: Dict[str, str] = {}
    try:
        with open(target, "r", encoding="utf-8") as handle:
            for line in handle:
                match = re.match(r"\s*([A-Z][A-Z0-9_]*)='(.*)'\s*$", line)
                if match:
                    values[match.group(1)] = match.group(2)
    except OSError:
        pass
    return values


def variables(setup_dir: Optional[Path], env: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    """What `${NAME}` may stand for in a manifest path: HOME, ICLOUD (iCloud
    Drive's root), SETUP_DIR (the folder the manifest is in) and every SC_*
    path fleet declares for this Mac."""
    env = env if env is not None else dict(os.environ)
    home = env.get("HOME") or str(Path.home())
    values = dict(read_paths_env(env.get("SC_PATHS_ENV")))
    values["HOME"] = home
    values["ICLOUD"] = os.path.join(home, ICLOUD_DRIVE)
    if setup_dir is not None:
        values["SETUP_DIR"] = str(setup_dir)
    return values


def expand(text: str, values: Dict[str, str], base: Optional[Path] = None) -> Path:
    """Expand `${NAME}` and a leading `~`, then make a relative path relative
    to the manifest's folder. An undeclared variable is an error, never an
    empty string: `${SC_X}/file` silently becoming `/file` is how a path ends
    up somewhere nobody meant."""
    def sub(match):
        name = match.group(1)
        if name not in values or values[name] == "":
            raise SetupError(f"`${{{name}}}` in `{text}` is not declared on this Mac")
        return values[name]

    out = re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", sub, text)
    if out.startswith("~"):
        out = values.get("HOME", str(Path.home())) + out[1:]
    path = Path(out)
    if not path.is_absolute() and base is not None:
        path = base / path
    return path


# ── Files a cloud client has not put on this Mac ────────────────────────────
# The setup folder, the .ipa files and the certificates usually sit in a cloud
# folder, and its client keeps a file there as a placeholder until something
# asks for it: every file on a Mac that was just set up, and any file it later
# evicts to free disk space. Measured 2026-12-26 on macOS 27.4 with iCloud
# Drive: a manifest written an hour earlier had become a placeholder
# (st_flags carried SF_DATALESS), reading it from a process the client does not
# fetch for failed at once with EDEADLK ("Resource deadlock avoided"), and
# `brctl download <path>` brought it back in under six seconds. So every file
# of the user's is asked for before it is opened, with a bound, and a file that
# does not arrive is an error that says what to do.
SF_DATALESS = 0x40000000   # <sys/stat.h>; stat.SF_DATALESS from Python 3.13
CLOUD_WAIT_FLOOR = 120.0   # seconds a small file is waited for
CLOUD_WAIT_CEILING = 1800.0
CLOUD_BYTES_PER_SECOND = 400_000   # the slowest download still waited for
READ_PROBE = ["/usr/bin/head", "-c", "1"]   # a read in another process, so that it can be given a bound


def is_dataless(path: Path) -> bool:
    """Whether the file is a placeholder whose content is not on this Mac."""
    try:
        return bool(getattr(os.stat(path), "st_flags", 0) & SF_DATALESS)
    except OSError:
        return False


def ensure_local(path: Path, say=None, wait: Optional[float] = None, env: Optional[Dict[str, str]] = None) -> Path:
    """Return `path` once its content is on this Mac. A file that is already
    here, or does not exist, costs one stat. `say` is told once when there is
    something to wait for."""
    path = Path(path)
    if not is_dataless(path):
        return path
    values = env if env is not None else os.environ
    try:
        size = os.stat(path).st_size
    except OSError:
        size = 0
    limit = wait if wait is not None else float(values.get("IOS_SETUP_CLOUD_WAIT") or 0) or min(
        CLOUD_WAIT_CEILING, CLOUD_WAIT_FLOOR + size / CLOUD_BYTES_PER_SECOND)
    if say:
        say(f"{path.name} is in a cloud folder and not on this Mac yet; asking for it (up to {int(limit)} s)")
    # iCloud Drive fetches on request. Another client fetches when the file is
    # read, which the bounded read below does; a read in this process could
    # block with no bound.
    brctl = values.get("IOS_SETUP_BRCTL") or "/usr/bin/brctl"
    deadline = time.monotonic() + limit
    pause = 0.5
    asked = False
    while True:
        if not asked and os.access(brctl, os.X_OK):
            asked = True
            try:
                subprocess.run([brctl, "download", str(path)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=30, check=False)
            except (OSError, subprocess.SubprocessError):
                pass
        if not is_dataless(path):
            return path
        left = deadline - time.monotonic()
        if left <= 0:
            break
        try:
            subprocess.run(READ_PROBE + [str(path)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=min(30.0, max(1.0, left)), check=False)
        except (OSError, subprocess.SubprocessError):
            pass
        if not is_dataless(path):
            return path
        time.sleep(min(pause, max(0.0, deadline - time.monotonic())))
        pause = min(pause * 1.5, 5.0)
    raise SetupError(f"{path} is in a cloud folder and did not arrive on this Mac within {int(limit)} s: "
                     "open its folder in Finder, download it there, then run this again")


def sha256_file(path: Path, chunk: int = 1 << 20) -> str:
    ensure_local(path)
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(chunk), b""):
            digest.update(block)
    return digest.hexdigest()


def read_json(path: Path) -> Any:
    ensure_local(path)
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except OSError as exc:
        raise SetupError(f"cannot read {path}: {exc.strerror or exc}") from exc
    except ValueError as exc:
        raise SetupError(f"{path} is not valid JSON: {exc}") from exc


def write_json(path: Path, value: Any) -> None:
    """Write beside the target and rename, so a reader never sees half a file
    and an interrupted run leaves the previous one."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=2, ensure_ascii=False, sort_keys=False)
        handle.write("\n")
    os.replace(tmp, path)


def state_dir(env: Optional[Dict[str, str]] = None) -> Path:
    env = env if env is not None else dict(os.environ)
    root = env.get("IOS_SETUP_STATE_DIR")
    if root:
        return Path(root)
    return Path(env.get("HOME") or str(Path.home())) / ".local" / "state" / "ios-setup"


def cache_dir(env: Optional[Dict[str, str]] = None) -> Path:
    env = env if env is not None else dict(os.environ)
    root = env.get("IOS_SETUP_CACHE_DIR")
    if root:
        return Path(root)
    return Path(env.get("HOME") or str(Path.home())) / ".cache" / "ios-setup"


def version_key(text: str) -> List[Any]:
    """Compare versions the way people read them: 1.10 after 1.9, 2.0 after
    2.0b1. Numbers compare as numbers, the rest as text."""
    parts: List[Any] = []

    def trim() -> None:  # trailing zeros say nothing: 2.0.0 is 2
        while parts and parts[-1] == (1, 0):
            parts.pop()

    for piece in re.findall(r"\d+|[A-Za-z]+", text or ""):
        if piece.isdigit():
            parts.append((1, int(piece)))
        else:
            trim()
            parts.append((-1, piece.lower()))
    trim()
    # An explicit end mark, ranked above text and below any further number.
    # Without it "2.0" is a prefix of "2.0b1" and so sorts before its own beta.
    parts.append((0, 0))
    return parts


def chunks(items: Sequence[Any], size: int) -> Iterable[Sequence[Any]]:
    for start in range(0, len(items), size):
        yield items[start:start + size]
