"""What a Claude Code transcript says its session needs.

A resume has no launch prompt, so a profile made from the prompt alone answers
"no server" for a session that drove a browser for days (issue #378). The
transcript the resume will load holds two better signals, and `evidence` reads
both in one pass:

    text  the prompts a person typed, newest first until the limit is spent
    used  the names of the MCP servers the session called a tool of

Only what a person typed counts as text. A tool result, a hook's or a
harness's message, a slash command's echo, a task notification and a
compaction summary can all quote a page or a file, and a server must not
attach because of words nobody at the keyboard wrote. Since Claude Code marks
a typed prompt with `origin.kind == "human"` that mark decides; an entry from
a version without the mark counts unless it is flagged as meta or as a
summary, opens with the `<` or `[` of a wrapper, or belongs to a session an
SDK or a `claude -p` started (`entrypoint` beginning `sdk-`): the prompt of
such a session is usually a brief another agent wrote, quoting whatever it
had read. Measured 2026-12-10: of the 120 newest transcripts on one Mac 102
were such sessions and none of their prompts carried the mark, while every
prompt typed into an interactive one did.

A session that yields neither text nor a used server was not read, which is
not the same as needing nothing; `fleet profile` says so (`open`).

`used` is the server's name as Claude Code spells it in a tool name
(`mcp__<name>__<tool>`), which is the registry's `names.claude` or the id.

Measured 2026-12-10 on a 43 MB transcript of 924 user entries: 0.08 s, because
a line is parsed as JSON only when its bytes already show it is a candidate.
The caller's bound is two seconds, so of a transcript past `TAIL_BYTES` only
the end is read: the newest prompts are the ones that count, and a server used
only in the part skipped is the price.
"""
import json
import os

# About half a second of reading at the measured rate.
TAIL_BYTES = 256 * 1024 * 1024

# The cheap test before a line is parsed. It names no spacing, so a transcript
# written with `"type": "user"` is read like Claude Code's own compact one.
USER = b'"user"'
ASSISTANT = b'"assistant"'
TOOL_PREFIX = "mcp__"


def _typed_text(entry):
    """The text of a prompt a person typed, or None for any other user entry."""
    if entry.get("isSidechain") or entry.get("isMeta") or entry.get("isCompactSummary"):
        return None
    origin = entry.get("origin")
    if isinstance(origin, dict) and origin.get("kind") != "human":
        return None
    message = entry.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    if isinstance(content, list):
        if any(isinstance(block, dict) and block.get("type") == "tool_result" for block in content):
            return None
        content = "\n".join(block.get("text", "") for block in content
                            if isinstance(block, dict) and block.get("type") == "text"
                            and isinstance(block.get("text"), str))
    if not isinstance(content, str):
        return None
    content = content.strip()
    if not content:
        return None
    if not isinstance(origin, dict):
        entrypoint = entry.get("entrypoint")
        if content[0] in "<[" or (isinstance(entrypoint, str) and entrypoint.startswith("sdk-")):
            return None
    return content


def _servers_called(entry):
    message = entry.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    for block in content if isinstance(content, list) else []:
        name = block.get("name") if isinstance(block, dict) and block.get("type") == "tool_use" else None
        if isinstance(name, str) and name.startswith(TOOL_PREFIX):
            server = name[len(TOOL_PREFIX):].split("__", 1)[0]
            if server:
                yield server


def evidence(path, limit):
    """(text, used) from the transcript at `path`; ("", []) when it cannot be read."""
    prompts, used = [], []
    try:
        with open(path, "rb") as handle:
            if os.fstat(handle.fileno()).st_size > TAIL_BYTES:
                handle.seek(-TAIL_BYTES, os.SEEK_END)
                handle.readline()  # the rest of the line the seek landed in
            for line in handle:
                is_user = USER in line
                if not is_user and not (ASSISTANT in line and b"mcp__" in line):
                    continue
                try:
                    entry = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(entry, dict):
                    continue
                if entry.get("type") == "user":
                    text = _typed_text(entry)
                    if text:
                        prompts.append(text)
                elif entry.get("type") == "assistant":
                    for server in _servers_called(entry):
                        if server not in used:
                            used.append(server)
    except OSError:
        return "", []
    kept, room = [], limit
    for text in reversed(prompts):
        if room <= 0:
            break
        kept.append(text[:room])
        room -= len(text) + 1
    return "\n".join(reversed(kept)), used
