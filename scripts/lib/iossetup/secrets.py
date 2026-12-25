"""Where a password comes from. Never an argument, never a file in the clear.

Order: the environment (for a one-off), fleet's encrypted secrets when this
runs on a fleet Mac, the login keychain (service `ios-setup`, account the
secret's name), then a prompt when a person is at the terminal. A value is
handed to a tool on its standard input only.
"""
from __future__ import annotations

import getpass
import os
import shutil
import sys
from pathlib import Path
from typing import Dict, Optional

from .util import Runner

KEYCHAIN_SERVICE = "ios-setup"
NAMES = {
    "SIGNING_P12_PASSWORD": "the password of the signing certificate (.p12)",
    "IOS_BACKUP_PASSWORD": "the password of the device's encrypted backup",
}


def from_fleet(name: str, runner: Runner) -> Optional[str]:
    """fleet keeps secrets in secrets.env.age and reads them through its own
    shell library, which sits beside this package wherever fleet put it."""
    lib = Path(__file__).resolve().parents[1]
    bash = shutil.which("bash")
    if not bash or not (lib / "secrets.sh").is_file() or not (lib / "paths.sh").is_file():
        return None
    script = '. "$1/paths.sh"; [ -f "$1/fs.sh" ] && . "$1/fs.sh"; . "$1/secrets.sh"; secrets_get "$2"'
    result = runner.read([bash, "-c", script, "ios-setup", str(lib), name], timeout=120)
    return result.out if result.ok and result.out else None


def from_keychain(name: str, runner: Runner) -> Optional[str]:
    security = shutil.which("security")
    if not security:
        return None
    result = runner.read([security, "find-generic-password", "-s", KEYCHAIN_SERVICE, "-a", name, "-w"], timeout=30)
    value = result.out.rstrip("\n")
    return value if result.ok and value else None


def lookup(name: str, runner: Runner, env: Optional[Dict[str, str]] = None, ask: bool = True) -> Optional[str]:
    env = env if env is not None else dict(os.environ)
    if env.get(name):
        return env[name]
    if env.get("IOS_SETUP_NO_SECRET_STORES") != "1":
        for source in (from_fleet, from_keychain):
            value = source(name, runner)
            if value:
                return value
    if ask and sys.stdin.isatty():
        value = getpass.getpass(f"  {NAMES.get(name, name)}: ")
        return value or None
    return None


def how_to_store(name: str) -> str:
    return (f"store it once with `secrets-edit --set-stdin {name}` on a fleet Mac, or in the keychain with "
            f"`security add-generic-password -s {KEYCHAIN_SERVICE} -a {name} -w` (it asks for the value)")
