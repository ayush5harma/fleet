"""fleet memory: the same one-fact-per-file memory for Claude Code, Codex and agy.

The store is Claude Code's own: <hive>/memory/<project>/, one Markdown file per
fact with `name`, `description` and `metadata.type` frontmatter, and a MEMORY.md
index of one line per file. <project> is the folder name Claude Code gives a
working directory. Drive folders cannot be listed from agent processes today,
so nothing here lists a folder: the index names the files and each is opened by
its path.
"""
import fcntl
import json
import os
import re
import sys
import time

from fleetlib import common
from fleetlib.cmd_finding import words

SUMMARY = "shared memory: index, find, add and check one-fact-per-file notes in the hive"

TYPES = ("user", "feedback", "project", "reference")
INDEX_LIMIT = 200  # Claude Code loads only the first 200 lines of MEMORY.md
BODY_LIMIT = 8000
DESCRIPTION_LIMIT = 300
NEAR_DUPLICATE = 0.8
FIND_BUDGET_S = 3.0  # reading evicted Drive files can be slow; past this, match on the index line alone
FIND_LIMIT = 10
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,79}$")
# `- [name](name.md) - description`; the description may be separated by a
# hyphen, en dash or em dash, which Claude Code's own writer varies.
ENTRY_RE = re.compile(r"^- \[(?P<name>[^\]]+)\]\((?P<file>[^)]+)\)\s*(?:[-\u2013\u2014]+\s*)?(?P<description>.*?)\s*$")

USAGE = """usage: fleet memory index [--project KEY] [--json]
       fleet memory find WORDS... [--project KEY] [--json]
       fleet memory add [--project KEY] --name SLUG --type user|feedback|project|reference --description D  (body on stdin)
       fleet memory check [--project KEY]
KEY is Claude Code's folder name for a directory (its path with every character that is not a
letter or digit turned into a hyphen); the default is the current directory's.
"""


# Claude Code's folder name is the path with every other character turned into a
# hyphen, so it has a leading hyphen and nothing else. A value outside this reaches
# the filesystem as a path, and `../x` would write outside the store.
KEY_RE = re.compile(r"^-?[A-Za-z0-9-]+$")


def project_key(value=None):
    """Claude Code's folder name for a directory path, or `value` itself when it is already a name."""
    if value and not value.startswith("/"):
        if not KEY_RE.match(value):
            common.die("--project is a folder name (letters, digits and hyphens, as Claude Code writes it) "
                       "or an absolute path, not %r" % value, 2)
        return value
    return re.sub(r"[^A-Za-z0-9]", "-", value or os.getcwd())


def store_dir(key):
    hive = common.hive_dir()
    if not hive:
        common.die("no hive is declared (SC_HIVE_DIR in paths.env), so there is no memory store", 1)
    root = os.path.join(hive, "memory")
    store = os.path.join(root, key)
    # The check on the key already rules out a path; this one also covers a symlink
    # planted at <root>/<key>, which would send every write out of the store.
    real_root, real_store = os.path.realpath(root), os.path.realpath(store)
    if os.path.commonpath([real_root, real_store]) != real_root or real_store == real_root:
        common.die("the memory store for %s resolves outside %s" % (key, root), 1)
    return store


def read_text(path, limit=None):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read(limit) if limit else handle.read()
    except OSError:
        return None


def index_text_for_writing(store):
    """The index as it stands, "" when there is none; stops when it exists and cannot be read.

    A cloud folder keeps the name of a file whose contents it has moved off the Mac, and
    opening one can fail (EDEADLK, measured on Google Drive 2026-12-29). Read as "no index",
    that failure made `add` replace 105 entries with its own line.
    """
    path = os.path.join(store, "MEMORY.md")
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except FileNotFoundError:
        return ""
    except OSError as error:
        common.die("%s exists but cannot be read (%s), so nothing was added; if it is in a cloud folder, "
                   "download it first and try again" % (path, error.strerror or error), 1)


def read_index(store):
    """[(line_number, entry-or-None, raw)] for every non-blank line, or None when there is no index."""
    text = read_text(os.path.join(store, "MEMORY.md"))
    return None if text is None else parse_index(text)


def parse_index(text):
    lines = []
    for number, raw in enumerate(text.splitlines(), 1):
        if raw.strip():
            match = ENTRY_RE.match(raw)
            lines.append((number, match.groupdict() if match else None, raw))
    return lines


def entries_of(store):
    return [entry for _, entry, _ in (read_index(store) or []) if entry]


def unquote(value):
    value = value.strip()
    if value[:1] == '"':
        try:
            return json.loads(value)
        except ValueError:
            return value.strip('"')
    return value.strip("'")


def frontmatter(text):
    """({name, description, type}, body) from a memory file; the dict is None without frontmatter."""
    if not text.startswith("---\n"):
        return None, text
    end = text.find("\n---", 4)
    if end < 0:
        return None, text
    fields, in_metadata = {}, False
    for line in text[4:end].splitlines():
        if line.startswith("metadata:"):
            in_metadata = True
        elif line[:1] not in (" ", "\t") and ":" in line:
            in_metadata = False
            key, _, value = line.partition(":")
            fields[key.strip()] = unquote(value)
        elif in_metadata and ":" in line:
            key, _, value = line.strip().partition(":")
            if key == "type":
                fields["type"] = unquote(value)
    return fields, text[end + 4:].lstrip("\n")


# -- index and find ----------------------------------------------------------

def cmd_index(key, as_json):
    store = store_dir(key)
    entries = entries_of(store)
    if as_json:
        common.emit({"project": key, "store": store,
                     "entries": [{"name": e["name"], "file": e["file"], "description": e["description"]} for e in entries]})
    else:
        for e in entries:
            print("%s - %s" % (e["name"], e["description"]))
    return 0


def cmd_find(key, query, as_json):
    store = store_dir(key)
    wanted = words(query)
    deadline = time.monotonic() + FIND_BUDGET_S
    hits, unreadable = [], 0
    for entry in entries_of(store):
        name = os.path.basename(entry["file"])
        path = os.path.join(store, name)
        known = words(entry["name"] + " " + entry["description"])
        body, kind = "", None
        if time.monotonic() < deadline:
            text = read_text(path, 16384)
            if text is None:
                unreadable += 1
            else:
                fields, body = frontmatter(text)
                kind = (fields or {}).get("type")
        score = len(wanted & (known | words(body)))
        if wanted and score:
            hits.append({"name": entry["name"], "file": name, "path": path, "description": entry["description"],
                         "type": kind, "score": score})
    hits.sort(key=lambda h: (-h["score"], h["name"]))
    hits = hits[:FIND_LIMIT]
    if as_json:
        common.emit({"project": key, "entries": hits, "unreadable": unreadable})
    else:
        for h in hits:
            print("%s - %s\n    %s" % (h["name"], h["description"], h["path"]))
    return 0


# -- add ---------------------------------------------------------------------

def jaccard(a, b):
    return len(a & b) / float(len(a | b)) if a | b else 0.0


def cmd_add(key, name, kind, description, body, as_json):
    if not SLUG_RE.match(name or ""):
        common.die("--name is a slug: lower-case letters, digits and hyphens, up to 80 characters", 2)
    if kind not in TYPES:
        common.die("--type is one of %s" % ", ".join(TYPES), 2)
    description = " ".join((description or "").split())
    if not description or len(description) > DESCRIPTION_LIMIT:
        common.die("--description is one line of 1 to %d characters" % DESCRIPTION_LIMIT, 2)
    body = body.strip()
    if not body:
        common.die("the note's body is read from stdin and is empty", 2)
    if len(body) > BODY_LIMIT:
        common.die("the body is %d characters, over %d: a memory is one fact, not a transcript" % (len(body), BODY_LIMIT), 2)
    store = store_dir(key)
    os.makedirs(store, exist_ok=True)
    with open(os.path.join(common.ensure_dir(common.state_dir()), "memory-%s.lock" % key[-60:]), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        old = index_text_for_writing(store)
        index = parse_index(old)
        entries = [e for _, e, _ in index if e]
        file = name + ".md"
        path = os.path.join(store, file)
        for e in entries:
            if os.path.basename(e["file"]) == file or e["name"] == name:
                common.die("memory %s already exists in this project; edit that file instead" % name, 1)
        if os.path.exists(path):
            common.die("%s exists but is not in the index; add its line to MEMORY.md instead" % path, 1)
        mine = words(description)
        for e in entries:
            if jaccard(mine, words(e["description"])) >= NEAR_DUPLICATE:
                common.die("the description is nearly the same as %s (%s); update that memory instead" % (e["name"], e["file"]), 1)
        if len(index) >= INDEX_LIMIT:
            common.die("MEMORY.md already has %d lines and Claude Code loads only %d: merge or retire entries first" % (len(index), INDEX_LIMIT), 1)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(common.now()))
        note = "---\nname: %s\ndescription: %s\nmetadata:\n  node_type: memory\n  type: %s\n  modified: %s\n---\n\n%s\n" % (
            name, json.dumps(description, ensure_ascii=False), kind, stamp, body)
        line = "- [%s](%s) - %s\n" % (name, file, description)
        common.atomic_write_text(path, note)
        try:
            common.atomic_write_text(os.path.join(store, "MEMORY.md"), old + ("" if not old or old.endswith("\n") else "\n") + line)
        except BaseException:
            # The index is what the note is found through, so a note without its line is removed.
            try:
                os.unlink(path)
            except OSError:
                pass
            raise
    result = {"project": key, "name": name, "path": path, "type": kind}
    if as_json:
        common.emit(result)
    else:
        print("added %s to %s" % (name, key))
    return 0


# -- check -------------------------------------------------------------------

def check(key):
    """A list of problems with the store's format; empty when it is sound."""
    store = store_dir(key)
    index = read_index(store)
    if index is None:
        return ["MEMORY.md is missing or unreadable in %s" % store], 0
    problems, seen = [], {}
    if len(index) > INDEX_LIMIT:
        problems.append("MEMORY.md has %d lines; Claude Code loads only the first %d" % (len(index), INDEX_LIMIT))
    count = 0
    for number, entry, raw in index:
        if not entry:
            problems.append("MEMORY.md line %d is not an index entry: %s" % (number, raw[:60]))
            continue
        count += 1
        file = entry["file"]
        if "/" in file or not file.endswith(".md"):
            problems.append("line %d: %s is not a plain .md file name" % (number, file))
            continue
        if file in seen:
            problems.append("line %d: %s is already indexed on line %d" % (number, file, seen[file]))
        seen[file] = number
        text = read_text(os.path.join(store, file), 16384)
        if text is None:
            problems.append("line %d: %s cannot be read" % (number, file))
            continue
        fields, _ = frontmatter(text)
        if fields is None:
            problems.append("%s has no frontmatter" % file)
            continue
        if fields.get("name") != file[:-3]:
            problems.append("%s: frontmatter name is %r, not %r" % (file, fields.get("name"), file[:-3]))
        if not fields.get("description"):
            problems.append("%s: no description" % file)
        if fields.get("type") not in TYPES:
            problems.append("%s: metadata.type is %r, not one of %s" % (file, fields.get("type"), ", ".join(TYPES)))
    return problems, count


def main(argv):
    if not argv or argv[0] not in ("index", "find", "add", "check"):
        sys.stderr.write(USAGE)
        return 2
    action, rest = argv[0], argv[1:]
    options, positional, i = {}, [], 0
    while i < len(rest):
        if rest[i] == "--json":
            options["--json"] = True
            i += 1
        elif rest[i] in ("--project", "--name", "--type", "--description") and i + 1 < len(rest):
            options[rest[i]] = rest[i + 1]
            i += 2
        elif rest[i].startswith("--"):
            sys.stderr.write(USAGE)
            return 2
        else:
            positional.append(rest[i])
            i += 1
    key = project_key(options.get("--project"))
    as_json = "--json" in options
    if action == "index":
        return cmd_index(key, as_json)
    if action == "find":
        if not positional:
            sys.stderr.write(USAGE)
            return 2
        return cmd_find(key, " ".join(positional), as_json)
    if action == "add":
        if sys.stdin.isatty():
            common.die("the note's body is read from stdin", 2)
        try:
            return cmd_add(key, options.get("--name"), options.get("--type"), options.get("--description"), sys.stdin.read(), as_json)
        except OSError as error:
            common.die("could not write the memory (%s); nothing was added" % error, 1)
    problems, count = check(key)
    if as_json:
        common.emit({"project": key, "entries": count, "problems": problems})
    else:
        for p in problems:
            print(p)
        if not problems:
            print("%s: %d entries, no problems" % (key, count))
    return 1 if problems else 0
