"""The MCP registry as `fleet profile` and `fleet mcp-config` read it.

Two places, in this order: the copy the flake renders to
~/.config/system-config/fleet/mcp-registry.json (so the command reads what the
last switch activated, wherever the scripts live), then the file beside the
scripts, for a checkout that has not been switched yet. A server that declares a
`host` is only offered on that host, and one that declares a `role` only on a
Mac of that role, the way generate-mcp-config.sh gates them.
"""
import hashlib
import os
import re
import socket
import sys

from fleetlib import common

# scripts/lib/fleetlib/mcp_registry.py -> scripts/
SCRIPTS = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))


def registry_path():
    candidates = [
        os.path.join(common.config_dir(), "mcp-registry.json"),
        os.path.join(SCRIPTS, "mcp-registry.json"),
        os.path.join(os.path.dirname(SCRIPTS), "mcp-registry.json"),
    ]
    for candidate in candidates:
        if os.path.isfile(candidate):
            return candidate
    return None


def host():
    """The declared host name: FLEET_HOST (tests), SC_HOST from paths.env, then the machine's."""
    for value in (os.environ.get("FLEET_HOST"), os.environ.get("SC_HOST"), common.paths_env().get("SC_HOST")):
        if value:
            return value
    return socket.gethostname().split(".")[0]


def role():
    """The declared role: FLEET_ROLE (tests), SC_ROLE from the environment or paths.env; "" when unknown."""
    for value in (os.environ.get("FLEET_ROLE"), os.environ.get("SC_ROLE"), common.paths_env().get("SC_ROLE")):
        if value:
            return value
    return ""


def load_servers():
    """(servers, None) in registry order for this host, or (None, why) when unusable."""
    path = registry_path()
    if path is None:
        return None, "no mcp-registry.json in %s or beside the scripts" % common.config_dir()
    data = common.load_json(path)
    if not isinstance(data, dict) or not isinstance(data.get("servers"), list):
        return None, "%s is not a registry (no `servers` list)" % path
    here = host()
    mine = role()
    servers = []
    for server in data["servers"]:
        if not isinstance(server, dict) or not isinstance(server.get("id"), str):
            continue
        # A gate counts when the key is present, whatever it holds: a null or
        # empty `host` or `role` is a typo, and a typo closes the server. An
        # unknown role therefore offers no role-gated server either: a
        # personal-side one must not reach a Mac that cannot say it is personal.
        # An empty value on this side never matches either.
        if "host" in server and (not here or server["host"] != here):
            continue
        if "role" in server and (not mine or server["role"] != mine):
            continue
        servers.append(server)
    return servers, None


def _version_key(text):
    return tuple(int(part) for part in text.split("."))


def mcp_remote_pin():
    """The mcp-remote version the generated configs name, as pending-setup.sh works it out.

    The floor on the generator's MCP_REMOTE line, or the newest release
    mcp-remote-latest.sh cached when that is a plain x.y.z at or above it.
    """
    floor = _mcp_remote_floor()
    try:
        with open(os.path.expanduser("~/.cache/system-config/mcp-remote-version"), encoding="utf-8", errors="replace") as handle:
            seen = handle.readline().rstrip("\n")
    except OSError:
        seen = ""
    # ASCII digits and no stray whitespace, as the shell readers' grep requires.
    plain = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
    if floor and plain.fullmatch(floor) and plain.fullmatch(seen) and _version_key(seen) >= _version_key(floor):
        return seen
    return floor


def _mcp_remote_floor():
    for path in (
        os.path.expanduser("~/.local/bin/generate-mcp-config"),
        os.path.join(SCRIPTS, "generate-mcp-config.sh"),
    ):
        try:
            with open(path, encoding="utf-8", errors="replace") as handle:
                found = re.search(r'^MCP_REMOTE="mcp-remote@([^"]+)"', handle.read(), re.MULTILINE)
        except OSError:
            continue
        if found:
            return found.group(1)
    return None


def mcp_remote_grant(server):
    """What a server that signs in through mcp-remote needs on disk.

    None when the server does not use mcp-remote. Otherwise (path, why): the
    token file mcp-remote writes once someone has approved the sign-in in a
    browser, named as pending-setup.sh names it (the md5 of the server URL in
    `mcp-remote-v1`, the one folder every version since 0.2 uses; a 0.1.x
    version named in the registry keeps its own per-version folder), and `why`
    when that path cannot be worked out.
    """
    args = [a for a in (server.get("args") or []) + ((server.get("agy") or {}).get("args") or []) if isinstance(a, str)]
    package = next((a for a in args if a == "$mcp_remote" or a.startswith("mcp-remote@")), None)
    if package is None and server.get("single_sign_in") is True:
        package = "$mcp_remote"
    if package is None:
        return None
    version = mcp_remote_pin() if package == "$mcp_remote" else package.split("@", 1)[1]
    url = next((a for a in args if re.match(r"https?://", a)), None) or server.get("url")
    if not version or not isinstance(url, str) or not url:
        return None, "its mcp-remote version or URL cannot be worked out"
    base = os.environ.get("MCP_REMOTE_CONFIG_DIR") or os.path.expanduser("~/.mcp-auth")
    digest = hashlib.md5(url.encode("utf-8"), usedforsecurity=False).hexdigest()
    folder = "mcp-remote-%s" % version if version.startswith("0.1.") else "mcp-remote-v1"
    return os.path.join(base, folder, "%s_tokens.json" % digest), None


def grant_exists(path):
    """True when the token file is there and not empty. A stat: the file is never opened."""
    try:
        return os.stat(path).st_size > 0
    except OSError:
        return False


def headless_refusal(server):
    """Why a run with nobody at the keyboard may not have this server, or None.

    A task's own words must not attach a credentialed server to a delegated run:
    the registry has to say the server works unattended (`headless`), and one
    that signs in through mcp-remote opens a browser when no grant exists, which
    nobody is there to approve.
    """
    if server.get("headless") is not True:
        return "not marked headless in the registry, so it needs a person present"
    grant = mcp_remote_grant(server)
    if grant is not None:
        path, why = grant
        if path is None:
            return why
        if not grant_exists(path):
            return "its mcp-remote sign-in has not been approved yet, and an unattended run would open a browser for it"
    return None


def warn(message):
    sys.stderr.write("fleet: %s\n" % message)
