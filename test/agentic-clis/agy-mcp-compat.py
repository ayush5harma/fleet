#!/usr/bin/env python3
"""Verify agy's discovery probe cannot block the ordinary MCP handshake."""
import json
import pathlib
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as temp:
    child = pathlib.Path(temp) / "server.py"
    child.write_text("""
import json, sys
for line in sys.stdin:
    request = json.loads(line)
    if request.get('id') is not None:
        result = {'protocolVersion': '2025-11-25'} if request['method'] == 'initialize' else {'tools': []}
        print(json.dumps({'jsonrpc': '2.0', 'id': request['id'], 'result': result}), flush=True)
""")
    process = subprocess.Popen(
        ["node", str(root / "scripts/agy-mcp-compat.js"), sys.executable, str(child)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    requests = [
        {"jsonrpc": "2.0", "id": 1, "method": "server/discover"},
        {"jsonrpc": "2.0", "id": 2, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/list", "params": {}},
    ]
    output, errors = process.communicate("".join(json.dumps(x) + "\n" for x in requests), timeout=10)
    assert process.returncode == 0, errors
    replies = {x["id"]: x for x in map(json.loads, output.splitlines())}
    assert replies[1]["error"]["code"] == -32601
    assert replies[2]["result"]["protocolVersion"] == "2025-11-25"
    assert replies[3]["result"]["tools"] == []

    # A proxy that exits while the client keeps stdin open must not strand the
    # wrapper or crash on EPIPE during a subsequent client write.
    child.write_text("import sys\nsys.exit(7)\n")
    process = subprocess.Popen(
        ["node", str(root / "scripts/agy-mcp-compat.js"), sys.executable, str(child)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    assert process.wait(timeout=5) == 7
    process.stdin.close()

    # The registry gives every mcp-remote entry MCP_REMOTE_CONFIG_DIR, the
    # absolute sign-in folder of the real home, so an agy profile started with a
    # different HOME shares it (2026-11-30). agy sets that in the entry's env and
    # this wrapper sits between agy and the proxy, so the proxy must see it.
    child.write_text("""
import json, os, sys
for line in sys.stdin:
    request = json.loads(line)
    if request.get('id') is not None:
        print(json.dumps({'jsonrpc': '2.0', 'id': request['id'],
                          'result': {'authDir': os.environ.get('MCP_REMOTE_CONFIG_DIR')}}), flush=True)
""")
    environment = dict(__import__("os").environ, MCP_REMOTE_CONFIG_DIR="/real/home/.mcp-auth")
    process = subprocess.Popen(
        ["node", str(root / "scripts/agy-mcp-compat.js"), sys.executable, str(child)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=environment,
    )
    output, errors = process.communicate(json.dumps({"jsonrpc": "2.0", "id": 9, "method": "ping"}) + "\n", timeout=10)
    assert json.loads(output.splitlines()[0])["result"]["authDir"] == "/real/home/.mcp-auth", output
