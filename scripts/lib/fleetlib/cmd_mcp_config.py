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

    fleet mcp-config --client claude --servers atlassian --agents-out FILE

`--agents-out` (claude only, with or without `--out`) writes what `claude
--agents` takes: one subagent for each registry server that declares an
`agent` and is NOT among `--servers`, carrying that server inline. Claude Code
cannot connect a server to a running session, and under --strict-mcp-config a
subagent definition on disk cannot bring one either (measured on 2.1.341, and
the documented behaviour since 2.1.153); a definition passed on the command
line can. So a session that started without the browser can still hand a page
to the `browser` agent, which is the only way a need found after launch is
met (issue #378). `{}` when no server qualifies. Only `claude-launch` asks
for it, and its routes are a person's own launches; `agent-arm`, whose runs
are unattended, never does, so a server the registry keeps from an unattended
run does not reach one this way.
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


def has_catalog(client):
    """Whether this Mac has a generated catalog for `client`: one per-server file.

    `all.json` alone is the generator's file for a registry with no server for
    the client, so it does not count: there is then nothing the flake generated
    to narrow. This is the single definition of where a catalog is read from;
    `fleet profile` asks it (see `cmd_profile.open_reason`) so a session is
    never held to a list of servers this Mac has no generated copy of."""
    root = os.path.join(catalog_dir(), client)
    try:
        names = os.listdir(root)
    except OSError:
        return False
    return any(name.endswith(".json") and name != "all.json" for name in names)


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


def delegate_agents(ids):
    """{agent name: definition} for the servers that declare an `agent` and are not in `ids`."""
    servers, why = mcp_registry.load_servers()
    if servers is None:
        common.die("mcp-config: %s" % why, 1)
    agents = {}
    for server in servers:
        agent = server.get("agent")
        if server["id"] in ids or not isinstance(agent, dict):
            continue
        if not all(isinstance(agent.get(key), str) and agent[key] for key in ("name", "description", "prompt")):
            continue
        entries, unknown = merged_catalog("claude", [server["id"]])
        if unknown or not entries:
            continue  # this host has no entry for it, so there is nothing to carry
        definition = {
            "description": agent["description"],
            "prompt": agent["prompt"],
            # The server's own tools, then the few built-in ones the registry names.
            "tools": ["mcp__%s__*" % name for name in entries]
                     + [tool for tool in agent.get("tools") or [] if isinstance(tool, str) and tool],
            "mcpServers": [{name: entry} for name, entry in entries.items()],
        }
        if isinstance(agent.get("model"), str) and agent["model"]:
            definition["model"] = agent["model"]
        agents[agent["name"]] = definition
    return agents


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
    parser.add_argument("--agents-out", default=None,
                        help="claude only: write the delegate subagents for the servers left out, as `claude --agents` takes them")
    args = parser.parse_args(argv)
    ids = split_ids(args.servers)
    if args.agents_out and args.client != "claude":
        parser.error("--agents-out is for --client claude")

    if args.client == "codex":
        text = "\n".join(codex_lines(ids)) + "\n"
        print(text, end="")
        if args.out:
            common.atomic_write_text(args.out, text)
        return 0

    if not args.out and not args.agents_out:
        parser.error("--out is required for --client %s" % args.client)
    merged, unknown = merged_catalog(args.client, ids)
    if unknown:
        common.die("unknown server for %s: %s (no entry on this host)" % (args.client, ", ".join(unknown)))
    # Compact, so an empty list is exactly {"mcpServers":{}}. The session file
    # is written before the delegates are worked out: a caller that is stopped
    # at its bound while they are has the file it cannot start without.
    if args.out:
        common.atomic_write_text(args.out, json.dumps({"mcpServers": merged}, sort_keys=True, separators=(",", ":")) + "\n")
    if args.agents_out:
        common.atomic_write_text(args.agents_out, json.dumps(delegate_agents(ids), sort_keys=True, separators=(",", ":")) + "\n")
    return 0
