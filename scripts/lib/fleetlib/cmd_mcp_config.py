"""fleet mcp-config: the per-session MCP file for one client, from the catalogs.

    fleet mcp-config --client claude --servers atlassian,context7 --out FILE
    fleet mcp-config --client agy    --servers grafana --out WORKSPACE/.agents/mcp_config.json
    fleet mcp-config --client codex  --servers atlassian

`--servers` takes the registry ids `fleet profile` returns; an empty list is
valid and means no server. claude and agy merge the per-server files that
generate-mcp-config.sh writes under ~/.config/system-config/mcp/<client>/ into
one `{"mcpServers": {...}}` file (0600): for claude it is what `--mcp-config`
reads, for agy what a workspace `.agents/mcp_config.json` holds. Neither file
carries a credential: a server that needs one starts through
scripts/mcp-secret-launcher.sh. codex has no file: it prints one
`mcp_servers.<name>.enabled=true|false` line per server this host knows, for
`codex -c` overrides, true for the chosen ones, so a session turns off the local
servers it does not need as well as on the ones it does.

An id the client has no entry for is an error that names it (status 2), and
nothing is written.
"""
import argparse
import json
import os
import re

from fleetlib import common, mcp_registry

SUMMARY = "write the per-session MCP file: --client claude|codex|agy --servers a,b --out FILE"

ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]*$")
BARE_KEY = re.compile(r"^[A-Za-z0-9_-]+$")


def catalog_dir():
    return os.environ.get("FLEET_MCP_CATALOG_DIR") or common.expand("~/.config/system-config/mcp")


def split_ids(value):
    ids = []
    for item in value.split(","):
        item = item.strip()
        if item and item not in ids:
            ids.append(item)
    return ids


def merged_catalog(client, ids):
    """({name: entry}, [unknown ids]) from <catalog>/<client>/<id>.json."""
    root = os.path.join(catalog_dir(), client)
    merged, unknown = {}, []
    for server_id in ids:
        data = common.load_json(os.path.join(root, server_id + ".json")) if ID.match(server_id) and server_id != "all" else None
        servers = data.get("mcpServers") if isinstance(data, dict) else None
        if not isinstance(servers, dict):
            unknown.append(server_id)
            continue
        merged.update(servers)
    return merged, unknown


def toml_key(name):
    return name if BARE_KEY.match(name) else json.dumps(name)


def codex_lines(ids):
    servers, why = mcp_registry.load_servers()
    if servers is None:
        common.die("mcp-config: %s" % why, 1)
    names = {server["id"]: (server.get("names") or {}).get("codex") or server["id"] for server in servers}
    unknown = [server_id for server_id in ids if server_id not in names]
    if unknown:
        common.die("unknown server for codex: %s" % ", ".join(unknown))
    return ["mcp_servers.%s.enabled=%s" % (toml_key(name), "true" if server_id in ids else "false")
            for server_id, name in names.items()]


def main(argv):
    parser = argparse.ArgumentParser(prog="fleet mcp-config", description=__doc__.split("\n")[0])
    parser.add_argument("--client", required=True, choices=("claude", "codex", "agy"))
    parser.add_argument("--servers", required=True, help="comma-separated registry ids; empty for none")
    parser.add_argument("--out", default=None, help="the file to write (required for claude and agy)")
    args = parser.parse_args(argv)
    ids = split_ids(args.servers)

    if args.client == "codex":
        text = "\n".join(codex_lines(ids)) + "\n"
        print(text, end="")
        if args.out:
            common.atomic_write_text(args.out, text)
        return 0

    if not args.out:
        parser.error("--out is required for --client %s" % args.client)
    merged, unknown = merged_catalog(args.client, ids)
    if unknown:
        common.die("unknown server for %s: %s (no entry on this host)" % (args.client, ", ".join(unknown)))
    # Compact, so an empty list is exactly {"mcpServers":{}}.
    common.atomic_write_text(args.out, json.dumps({"mcpServers": merged}, sort_keys=True, separators=(",", ":")) + "\n")
    return 0
