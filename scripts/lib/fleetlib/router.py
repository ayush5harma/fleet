"""Inventory, ranking and routing: what each tool offers, how its models
compare for a role, and which tool, login, model and effort a piece of work gets.

Three commands are thin shells over this file (cmd_inventory, cmd_rank,
cmd_route) so the same functions serve `fleet route` and `model-brain`.

Nothing here names a model. Roles come from fleet-roles.json, numbers from the
dated fleet-ranking.seed.json, models from the inventory; only the four Claude
aliases are spelled in config, because an alias follows its family's newest
model. Both files are read from the directory the flake rendered them to
(`common.config_dir()`) and, when that holds none, from the repo root.
"""
import hashlib
import json
import os
import re
import shutil
import sys

from fleetlib import common

HERE = os.path.dirname(os.path.realpath(__file__))
REPO = os.path.realpath(os.path.join(HERE, "..", "..", ".."))

# agy spells effort as the last word of the id. "extra-low" is its name for
# the one below low.
EFFORT_ORDER = ["minimal", "low", "medium", "high", "xhigh", "max"]
_EFFORT_TAIL = re.compile(r"-(extra-low|minimal|low|medium|high|xhigh|max)$")

# The pace states in which a login may take work, as fleetlib/pace.py names them.
WORKABLE_STATES = ("drain", "catch-up", "on-pace", "ahead")

# Costs of nothing: ordering needs a number for a model with no score, and a
# model with none must sort after every scored one in either direction.
NO_SCORE = -1e9


class RouteError(Exception):
    """The router cannot answer; callers fail open on status 1."""


# -- configuration -----------------------------------------------------------

def _config(rendered, shipped):
    for path in (os.path.join(common.config_dir(), rendered), os.path.join(REPO, shipped)):
        value = common.load_json(path, None)
        if isinstance(value, dict):
            return value
    return {}


def roles_config():
    cfg = _config("roles.json", "fleet-roles.json")
    cfg.setdefault("roles", {})
    cfg.setdefault("tools", {})
    return cfg


def seed_config():
    cfg = _config("ranking.seed.json", "fleet-ranking.seed.json")
    cfg.setdefault("sources", {})
    return cfg


# -- names -------------------------------------------------------------------

def slug(text):
    """Lower case, every run of other characters one hyphen: GPT-5.6 Terra -> gpt-5-6-terra."""
    return re.sub(r"[^a-z0-9]+", "-", str(text).lower()).strip("-")


def split_effort(model_id):
    """gemini-4-neon-high -> (gemini-4-neon, high). Only agy ids carry effort."""
    s = slug(model_id)
    match = _EFFORT_TAIL.search(s)
    if not match:
        return s, None
    effort = "minimal" if match.group(1) == "extra-low" else match.group(1)
    return s[:match.start()], effort


def family_key(text):
    """The key a model is matched on: claude-opus-5-5 and Opus 5.5 are both opus-5-5."""
    s = slug(text)
    return s[len("claude-"):] if s.startswith("claude-") else s


def vendor_of(tool, model_id):
    """Who made the model, which is what an independent review has to differ on.

    The tool says it for Claude Code, Codex and fm; agy serves several
    vendors' models, so its ids say it.
    """
    if tool == "claude":
        return "claude"
    if tool == "codex":
        return "openai"
    if tool == "fm":
        return "apple"
    first = slug(model_id).split("-")[0]
    return {"gpt": "openai", "claude": "claude"}.get(first, first)


def vendor_from_name(text, claude_aliases):
    """The vendor named by an --implementer-family value: a vendor, a tool, or a model."""
    s = slug(text)
    first = s.split("-")[0] if s else ""
    if first in claude_aliases or first in ("claude", "anthropic"):
        return "claude"
    if first in ("gpt", "openai", "codex"):
        return "openai"
    if first in ("gemini", "google", "agy"):
        return "gemini"
    return first


def nearest_effort(wanted, available):
    """The effort to use when the model lacks `wanted`: the highest below it, else the lowest above."""
    if wanted in available:
        return wanted
    order = {name: i for i, name in enumerate(EFFORT_ORDER)}
    rank = order.get(wanted, order["high"])
    known = sorted((e for e in available if e in order), key=lambda e: order[e])
    below = [e for e in known if order[e] <= rank]
    if below:
        return below[-1]
    return known[0] if known else None


# -- the seed ----------------------------------------------------------------

class SeedIndex:
    """Dated scores, matched to inventory models by normalised family name."""

    def __init__(self, seed):
        self.sources = {}
        for source_id, source in seed.get("sources", {}).items():
            lo, hi = source.get("scale", [0, 100])
            entries = []
            for entry in source.get("entries", []):
                entries.append({
                    "tool": entry.get("tool"),
                    "key": family_key(entry["model"]),
                    "raw": float(entry["score"]),
                    "name": entry["model"],
                })
            self.sources[source_id] = {
                "name": source.get("name", source_id),
                "tool_specific": source.get("kind") == "tool+model",
                "lo": float(lo), "hi": float(hi),
                "date": source.get("date") or seed.get("date"),
                "entries": entries,
            }

    @staticmethod
    def _version(key):
        return tuple(int(t) for t in key.split("-")[1:] if t.isdigit())

    def lookup(self, source_id, tool, family):
        """The score of (tool, family) on one source, or None when the source has no entry for it."""
        source = self.sources.get(source_id)
        if not source:
            return None
        pool = [e for e in source["entries"] if not source["tool_specific"] or e["tool"] == tool]
        hits = [e for e in pool if e["key"] == family]
        if not hits and tool == "claude" and re.fullmatch(r"[a-z]+", family):
            # An alias follows the newest version of its family.
            hits = [e for e in pool if e["key"].split("-")[0] == family]
            hits.sort(key=lambda e: self._version(e["key"]))
            hits = hits[-1:]
        if not hits:
            return None
        hit = hits[0]
        span = (source["hi"] - source["lo"]) or 100.0
        return {"raw": hit["raw"], "score": (hit["raw"] - source["lo"]) / span * 100.0,
                "source_id": source_id, "source": source["name"], "date": source["date"],
                "matched": hit["name"]}


def tier_for(score, roles):
    if score is None:
        return "unranked"
    for name, floor in roles.get("tiers", []):
        if score >= floor:
            return name
    return "unranked"


# -- the inventory -----------------------------------------------------------

def _find_binary(env_name, name):
    forced = os.environ.get(env_name)
    if forced:
        return forced if os.access(forced, os.X_OK) else None
    found = shutil.which(name)
    if found:
        return found
    local = os.path.expanduser("~/.local/bin/" + name)
    return local if os.access(local, os.X_OK) else None


def _version_of(binary):
    status, out, _ = common.run([binary, "--version"], timeout=5)
    line = out.strip().splitlines()[0] if status == 0 and out.strip() else None
    return line[:80] if line else None


def inventory_path():
    return os.path.join(common.cache_dir(), "inventory.json")


def ranking_path():
    return os.path.join(common.cache_dir(), "ranking.json")


def _collect_claude(roles, index, online):
    binary = _find_binary("FLEET_CLAUDE_BIN", "claude")
    models = []
    for alias in roles.get("tools", {}).get("claude", {}).get("aliases", []):
        hit = index.lookup(roles.get("general_score", "aa_index"), "claude", alias)
        models.append({"id": alias, "family": alias, "tier": tier_for(hit and hit["score"], roles)})
    return {"available": binary is not None, "version": _version_of(binary) if binary and online else None,
            "models": models if binary else []}


def _agy_models_runner(binary):
    """(runner, error): how `agy models` may be started without opening a browser
    and without touching a by-hand account, or None and why not.

    A signed-out agy in print mode opens a sign-in page and waits (60 s measured
    for `agy -p`), and an inventory collect runs at every switch and every login,
    so agy is called only for an account that is signed in. With agy accounts
    declared, the first AUTOMATIC one whose `agy-profile check` is ok is used and
    `models` runs through `agy-profile run NAME --`; a by-hand account (the
    primary) is never started, which the first real switch (2026-11-30) showed it
    was: the old rule took the first declared login that was signed in. With none
    declared (the work Mac, a fresh Mac) the real home is the one login there is,
    tested with the quota collector's own probe (the keychain item by attributes
    only, never a credential read) and started directly, as before."""
    from fleetlib import cmd_quota   # here and not above: quota is a command module that imports less than this one
    declared = common.accounts().get("agy")
    if not declared:
        home = os.path.expanduser("~")
        if cmd_quota.agy_signed_in({"name": None, "home": None}, home):
            return cmd_quota.AgyAs([binary], dict(os.environ, HOME=home)), None
        return None, "signed out; agy was not called"
    reasons = []
    for entry in declared:
        if not entry.get("automatic", True):
            continue
        runner, why = cmd_quota.agy_gate(entry, binary)
        if runner is not None:
            return runner, None
        reasons.append("%s: %s" % (entry.get("name"), why))
    return None, "no automatic agy account passed agy-profile check%s; agy was not called" % (
        " (%s)" % "; ".join(reasons) if reasons else "")


def _collect_agy(roles, index, online, previous):
    binary = _find_binary("FLEET_AGY_BIN", "agy")
    info = {"available": binary is not None, "version": None, "models": []}
    old = (previous or {}).get("tools", {}).get("agy")
    if not binary:
        return info
    info["models"] = list((old or {}).get("models", []))
    if not online:
        info["version"] = (old or {}).get("version")
        return info
    info["version"] = _version_of(binary)
    runner, error = _agy_models_runner(binary)
    if runner is None:
        # The last good list stands: no list at all would take agy out of every route.
        info["stale"] = True
        info["error"] = error
        return info
    # `agy models` costs nothing and prints `<id><TAB><label>` after a progress line.
    status, out, err = runner.run(["models"], timeout=45)
    models = []
    for line in out.splitlines():
        match = re.match(r"^(\S+)\t(.+)$", line)
        if not match:
            continue
        model_id, label = match.group(1), match.group(2).strip()
        family, effort = split_effort(model_id)
        hit = index.lookup(roles.get("general_score", "aa_index"), "agy", family_key(family))
        models.append({"id": model_id, "family": family_key(family), "effort": effort, "label": label,
                       "tier": tier_for(hit and hit["score"], roles)})
    if status == 0 and models:
        info["models"] = models
    else:
        # A failed read keeps the last good list: no list at all would silently
        # take agy out of every route until the next collect.
        info["stale"] = True
        info["error"] = (err.strip().splitlines() or ["no models listed"])[-1][:120]
    return info


def _collect_codex(roles, index, online):
    binary = _find_binary("FLEET_CODEX_BIN", "codex")
    home = os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    catalog = common.load_json(os.path.join(home, "models_cache.json"), {})
    models = []
    entries = catalog.get("models") if isinstance(catalog, dict) else None
    for entry in sorted(entries or [], key=lambda e: e.get("priority", 1e6) if isinstance(e, dict) else 1e6):
        if not isinstance(entry, dict) or not isinstance(entry.get("slug"), str) or entry.get("visibility") != "list":
            continue
        retire = (entry.get("upgrade") or {}).get("retirement_at")
        if isinstance(retire, str) and _epoch(retire) is not None and _epoch(retire) <= common.now():
            continue
        family = slug(entry["slug"])
        hit = index.lookup(roles.get("general_score", "aa_index"), "codex", family)
        levels = [l.get("effort") for l in entry.get("supported_reasoning_levels") or [] if isinstance(l, dict)]
        models.append({"id": entry["slug"], "family": family, "label": entry.get("display_name"),
                       "efforts": [l for l in levels if l], "default_effort": entry.get("default_reasoning_level"),
                       "tier": tier_for(hit and hit["score"], roles)})
    return {"available": binary is not None, "version": _version_of(binary) if binary and online else None,
            "models": models}


def _epoch(text):
    import calendar
    import time
    try:
        base = re.sub(r"\.\d+", "", text).replace("+00:00", "Z")
        return calendar.timegm(time.strptime(base, "%Y-%m-%dT%H:%M:%SZ"))
    except ValueError:
        return None


def _collect_fm():
    path = os.environ.get("FLEET_FM_BIN") or "/usr/bin/fm"
    present = os.access(path, os.X_OK)
    return {"available": present, "version": None,
            "models": [{"id": "system", "family": "system", "tier": "local"}] if present else []}


def collect_inventory(online=False, previous=None):
    """What each tool offers now. Offline reads only local files, so it is safe on a launch path.

    Only `online` runs `agy models` and `--version`, which is what
    `fleet inventory collect` does and a route never does.
    """
    roles = roles_config()
    index = SeedIndex(seed_config())
    return {"collected_at": common.now(), "tools": {
        "claude": _collect_claude(roles, index, online),
        "agy": _collect_agy(roles, index, online, previous),
        "codex": _collect_codex(roles, index, online),
        "fm": _collect_fm(),
    }}


def load_inventory():
    cached = common.load_json(inventory_path(), None)
    if isinstance(cached, dict) and isinstance(cached.get("tools"), dict):
        return cached
    return collect_inventory(online=False)


# -- the ranking -------------------------------------------------------------

def _groups(inventory):
    """One group per (tool, family): agy lists a family once per effort, the rest once."""
    out = []
    for tool, info in inventory.get("tools", {}).items():
        if tool == "fm" or not info.get("available"):
            continue
        by_family = {}
        for model in info.get("models", []):
            group = by_family.get(model["family"])
            if group is None:
                group = {"tool": tool, "family": model["family"], "variants": [], "efforts": None,
                         "default_effort": None, "tier": model.get("tier"), "label": model.get("label")}
                by_family[model["family"]] = group
                out.append(group)
            group["variants"].append({"id": model["id"], "effort": model.get("effort")})
            if model.get("efforts"):
                group["efforts"] = model["efforts"]
                group["default_effort"] = model.get("default_effort")
        for group in by_family.values():
            group["vendor"] = vendor_of(tool, group["variants"][0]["id"])
    return out


def choose_variant(group, wanted):
    """The id and effort to run a group at, as near `wanted` as the model allows."""
    tagged = {v["effort"]: v["id"] for v in group["variants"] if v["effort"]}
    if tagged:
        effort = nearest_effort(wanted, list(tagged))
        return tagged[effort], effort
    model_id = group["variants"][0]["id"]
    if group["efforts"]:
        if wanted in group["efforts"]:
            return model_id, wanted
        return model_id, group["default_effort"] or nearest_effort(wanted, group["efforts"])
    return model_id, (wanted if group["tool"] == "claude" else None)


def _similarity(a, b):
    ta, tb = set(a.split("-")), set(b.split("-"))
    return len(ta & tb) / len(ta | tb)


def _role_candidates(role, rc, groups, index, roles, demotions):
    candidates = []
    for group in groups:
        scored = None
        for source_id in rc.get("scores", []):
            scored = index.lookup(source_id, group["tool"], group["family"])
            if scored:
                break
        general = index.lookup(roles.get("general_score", "aa_index"), group["tool"], group["family"])
        model_id, effort = choose_variant(group, rc.get("effort", "high"))
        ids = {v["effort"]: v["id"] for v in group["variants"] if v["effort"]} or None
        candidates.append({
            "tool": group["tool"], "family": group["family"], "vendor": group["vendor"],
            "model": model_id, "effort": effort, "ids": ids, "tier": group["tier"],
            "score": scored["score"] if scored else None,
            "raw": scored["raw"] if scored else None,
            "source": scored["source"] if scored else None,
            "source_id": scored["source_id"] if scored else None,
            "date": scored["date"] if scored else None,
            "general": general["score"] if general else None,
            "ranked": scored is not None,
            "placed_beside": None, "demoted": None, "pinned": False,
        })
    scored_set = [c for c in candidates if c["ranked"]]
    for c in candidates:
        if c["ranked"]:
            continue
        # Same vendor only: a new Gemini is compared with Gemini, never with a
        # model from a lab whose numbers say nothing about it. Of the closest
        # names the weakest wins, so an unknown model never outranks a known one.
        same = [s for s in scored_set if s["vendor"] == c["vendor"]]
        if not same:
            continue
        best = max(_similarity(c["family"], s["family"]) for s in same)
        near = min((s for s in same if _similarity(c["family"], s["family"]) == best),
                   key=lambda s: (s["score"], s["tool"], s["family"]))
        c["score"] = near["score"] - 0.001
        c["source"], c["source_id"], c["date"] = near["source"], near["source_id"], near["date"]
        c["general"] = near["general"] - 0.001 if near["general"] is not None else None
        c["placed_beside"] = "%s %s" % (near["tool"], near["family"])
    for d in demotions:
        for c in candidates:
            if (d["role"], d["tool"], d["family"]) == (role, c["tool"], c["family"]) and c["score"] is not None:
                c["score"] -= d["penalty"]
                c["demoted"] = {"runs": d["runs"], "failed": d["failed"], "penalty": d["penalty"]}
    floor = rc.get("floor", 0)
    for c in candidates:
        c["eligible"] = c["score"] is not None and c["score"] >= floor
    return candidates


def _cost(c):
    """Cost proxy: a stronger model costs more, so cost rises with the general score."""
    if c["general"] is not None:
        return c["general"]
    return c["score"] if c["score"] is not None else -NO_SCORE


def order_candidates(candidates, rc):
    """Eligible first. Then strongest first, or for a `cheapest` role weakest first.

    A model below the floor stays listed, ordered the same way: `fleet rank
    show --tool codex` must still answer for a tool none of whose models
    clears the floor, and the answer a caller wants there is the same rule's.
    """
    if rc.get("pick") == "cheapest":
        key = lambda c: (not c["eligible"], _cost(c), c["tool"], c["family"])
    else:
        key = lambda c: (not c["eligible"], -(c["score"] if c["score"] is not None else NO_SCORE),
                         -(c["general"] or 0), c["tool"], c["family"])
    return sorted(candidates, key=key)


def _fingerprint(inventory, roles, seed):
    blob = json.dumps([inventory.get("tools"), roles, seed], sort_keys=True)
    return hashlib.sha256(blob.encode("utf-8")).hexdigest()[:16]


def build_ranking(inventory, demotions=None):
    roles = roles_config()
    seed = seed_config()
    index = SeedIndex(seed)
    groups = _groups(inventory)
    fm = inventory.get("tools", {}).get("fm", {})
    result = {"generated_at": common.now(), "seed_date": seed.get("date"),
              "inventory_at": inventory.get("collected_at"),
              "fingerprint": _fingerprint(inventory, roles, seed),
              "demotions": list(demotions or []), "roles": {}}
    for role, rc in roles["roles"].items():
        candidates = _role_candidates(role, rc, groups, index, roles, result["demotions"])
        ordered = order_candidates(candidates, rc)
        if rc.get("first") == "fm" and fm.get("available"):
            ordered.insert(0, {"tool": "fm", "family": "system", "vendor": "apple", "model": "system",
                               "effort": None, "ids": None, "tier": "local", "score": None, "raw": None,
                               "source": "role rule: first", "source_id": None, "date": None, "general": None,
                               "ranked": False, "placed_beside": None, "demoted": None, "pinned": True,
                               "eligible": True})
        for c in ordered:
            for key in ("score", "general"):
                if c[key] is not None:
                    # 65, not 65.0: the answer is read by people and by jq.
                    c[key] = round(c[key], 3)
                    c[key] = int(c[key]) if c[key] == int(c[key]) else c[key]
        result["roles"][role] = {"scores": rc.get("scores", []), "pick": rc.get("pick", "margin"),
                                 "margin": rc.get("margin"), "floor": rc.get("floor"),
                                 "effort": rc.get("effort"), "candidates": ordered}
    return result


def load_state():
    """(inventory, ranking). A cached ranking is used only while its inputs are the current ones."""
    inventory = load_inventory()
    fingerprint = _fingerprint(inventory, roles_config(), seed_config())
    cached = common.load_json(ranking_path(), None)
    if isinstance(cached, dict) and cached.get("fingerprint") == fingerprint:
        return inventory, cached
    # The inputs moved since the last refresh. Demotions come from run records
    # this call does not read, so carry the last ones while they are young.
    carried = []
    if isinstance(cached, dict) and common.now() - cached.get("generated_at", 0) < 7 * 86400:
        carried = cached.get("demotions") or []
    return inventory, build_ranking(inventory, carried)


# -- run records ---------------------------------------------------------------

def _passed(value):
    if value in (True, 1, "1", "true", "yes", "passed"):
        return True
    if value in (False, 0, "0", "false", "no", "failed"):
        return False
    return None


def run_records(since):
    fake = os.environ.get("FLEET_FAKE_RUN_LIST")
    if fake:
        data = common.load_json(fake, None)
    else:
        status, out, _ = common.run(_fleet_argv("run", "list", "--json", "--since", str(int(since))), timeout=20)
        data = None
        if status == 0:
            try:
                data = json.loads(out)
            except ValueError:
                data = None
    if isinstance(data, dict):
        data = data.get("runs")
    return [r for r in data if isinstance(r, dict)] if isinstance(data, list) else []


def demotions_from_runs(runs):
    cfg = roles_config().get("demotion", {})
    tally = {}
    for run in runs:
        passed = _passed(run.get("checks_passed"))
        if passed is None or not run.get("role") or not run.get("tool") or not run.get("model"):
            continue
        tool = run["tool"]
        family = family_key(split_effort(run["model"])[0]) if tool == "agy" else slug(run["model"])
        counts = tally.setdefault((run["role"], tool, family), [0, 0])
        counts[0] += 1
        counts[1] += 0 if passed else 1
    out = []
    for (role, tool, family), (runs_n, failed) in sorted(tally.items()):
        if runs_n >= cfg.get("min_runs", 3) and failed / runs_n >= cfg.get("fail_ratio", 0.5):
            out.append({"role": role, "tool": tool, "family": family, "runs": runs_n, "failed": failed,
                        "penalty": cfg.get("penalty", 15)})
    return out


# -- other commands ------------------------------------------------------------

def _fleet_argv(*words):
    script = os.path.join(REPO, "scripts", "fleet.py")
    if os.path.isfile(script):
        return [sys.executable or "python3", script] + list(words)
    return ["fleet"] + list(words)


def _json_from(fake_env, argv, timeout, inproc=None):
    """A sibling command's JSON: a fixture file when the seam names one, else
    the command's answer computed in this process (`inproc`), else the command
    itself.

    In process because `fleet route` sits on every interactive `claude`: the
    three sibling commands it asked as subprocesses were 240 of its 290 ms
    (measured 2026-12-05 on the personal Mac, cProfile, warm). `inproc` is the
    same function the command prints, and the answer goes through a JSON round
    trip so its types are exactly what the command's stdout would have parsed
    to. Any exception is "no answer", as a failed command was."""
    fake = os.environ.get(fake_env)
    if fake:
        return common.load_json(fake, None)
    if inproc is not None:
        try:
            return json.loads(json.dumps(inproc(), sort_keys=True))
        except Exception:  # noqa: BLE001 -- a failed sibling is no answer, never a failed route
            return None
    status, out, _ = common.run(argv, timeout=timeout)
    if status != 0:
        return None
    try:
        return json.loads(out)
    except ValueError:
        return None


def quota_rows(role, delegated, family=None):
    """`fleet quota order`: one object whose `accounts` are best first. Accounts on hold, out or blind are not in it."""
    argv = _fleet_argv("quota", "order", "--role", role) + (["--delegated"] if delegated else [])
    argv += (["--family", family] if family else []) + ["--json"]

    def inproc():   # what `fleet quota order` prints (cmd_quota.order)
        from fleetlib import cmd_quota, pace
        return {"accounts": pace.order(cmd_quota.views(), common.policy(), delegated=delegated, family=family)}
    data = _json_from("FLEET_FAKE_QUOTA_ORDER", argv, 15, inproc)
    if isinstance(data, dict):
        data = data.get("accounts")
    return [r for r in data if isinstance(r, dict)] if isinstance(data, list) else None


def quota_show_rows():
    def inproc():   # what `fleet quota show --json` prints (cmd_quota.show)
        from fleetlib import cmd_quota
        return {"accounts": cmd_quota.views()}
    data = _json_from("FLEET_FAKE_QUOTA_SHOW", _fleet_argv("quota", "show", "--json"), 15, inproc)
    if isinstance(data, dict):
        data = data.get("accounts")
    return [r for r in data if isinstance(r, dict)] if isinstance(data, list) else []


def profile_mcp(repo, task_file, delegated=False, transcript=None):
    """(servers, withheld) for a task, from `fleet profile`."""
    return profile_answer(repo, task_file, delegated, transcript)[:2]


def profile_answer(repo, task_file, delegated=False, transcript=None):
    """(servers, withheld, open) for a task, from `fleet profile`.

    `delegated` is every route that is not interactive: nobody is there to sign
    in or to answer a prompt, so `fleet profile --delegated` returns only the
    servers that work unattended and lists the rest under `withheld`, each
    `{"server", "reason"}`, which the answer carries so a caller can say so.
    `transcript` is the session a resume will load, read as the task it is;
    `open` is then the profile's reason why the list must not be enforced as
    the whole list (see `cmd_profile.open_reason`), else None."""
    if not repo and not task_file and not transcript:
        return [], [], None
    argv = _fleet_argv("profile")
    if repo:
        argv += ["--repo", repo]
    if task_file:
        argv += ["--task-file", task_file]
    if transcript:
        argv += ["--transcript", transcript]
    if delegated:
        argv += ["--delegated"]

    def inproc():
        # cmd_profile.main's own steps, without the skills and memory lines a
        # route never reads (the memory index sits in the Drive hive). No
        # registry is no answer, as the command's status 1 was.
        from fleetlib import cmd_profile, mcp_registry
        servers, _why = mcp_registry.load_servers()
        if servers is None:
            raise RuntimeError("the MCP registry cannot be read")
        where = os.path.realpath(common.expand(repo) if repo else os.getcwd())
        task = cmd_profile.read_task(task_file)
        said, used = cmd_profile.session_evidence(transcript)
        chosen, _matched, held = cmd_profile.choose(servers, cmd_profile.task_with(task, said),
                                                    cmd_profile.repo_strings(where), delegated, used)
        answer = {"mcp": chosen, "withheld": held} if delegated else {"mcp": chosen}
        why_open = cmd_profile.open_reason(servers, task, said, used, bool(transcript))
        if why_open:
            answer["open"] = why_open
        return answer
    data = _json_from("FLEET_FAKE_PROFILE", argv + ["--json"], 15, inproc)
    mcp = data.get("mcp") if isinstance(data, dict) else None
    held = data.get("withheld") if isinstance(data, dict) and delegated else None
    withheld = [{"server": h["server"], "reason": h.get("reason") if isinstance(h.get("reason"), str) else ""}
                for h in held or [] if isinstance(h, dict) and isinstance(h.get("server"), str)]
    why_open = data.get("open") if isinstance(data, dict) else None
    return (([m for m in mcp if isinstance(m, str)] if isinstance(mcp, list) else []), withheld,
            why_open if isinstance(why_open, str) and why_open else None)


# -- routing -------------------------------------------------------------------

def _declared(tool, name):
    for entry in common.accounts().get(tool, []):
        if entry.get("name") == name:
            return entry
    return {}


def _account(row):
    declared = _declared(row.get("tool"), row.get("account") or row.get("name"))
    merged = dict(declared)
    merged.update(row)
    merged["name"] = row.get("account") or row.get("name") or declared.get("name")
    merged.setdefault("state", "unknown")
    return merged


def _fallback_accounts(inventory):
    """With no quota answer, for a person at the keyboard only: every declared login on a tool
    that is there, assumed on pace. Delegated work gets none: it needs positive evidence."""
    rows = []
    for tool, entries in common.accounts().items():
        if not inventory["tools"].get(tool, {}).get("available"):
            continue
        for entry in entries:
            rows.append({"tool": tool, "account": entry.get("name"), "state": "unknown"})
    if not rows:
        # Nothing declared (a fresh Mac): one anonymous login per tool that is there.
        rows = [{"tool": t, "account": None, "state": "unknown"}
                for t in ("claude", "agy", "codex") if inventory["tools"].get(t, {}).get("available")]
    return rows


def _share_name(candidate):
    """The weekly share a model draws on: its own family for Claude, one of agy's two groups for agy."""
    if candidate["tool"] == "claude":
        return candidate["family"]
    if candidate["tool"] == "agy":
        return "gemini" if candidate["vendor"] == "gemini" else "third-party"
    return None


def _share_blocked(account, candidate, policy, over, delegated):
    """Whether the login's weekly share for this model cannot take the work now.

    The quota command reports each share's state under `families`; a reading
    that carries only the raw window is judged by the same two lines. A share
    that is `out` or `blind` never takes work. One on `hold` takes it only in
    drain or with --over. For delegated work a share whose own 5-hour window is
    at the cap is passed over unless it is draining, the rule `order` applies to
    the account's pool (agy keeps a 5-hour window per group, so the pool that
    orders the account can be fine while the group a model draws on is spent).
    """
    name = _share_name(candidate)
    if not name:
        return False
    share = (account.get("families") or {}).get(name)
    state = share.get("state") if isinstance(share, dict) else None
    five = share.get("five_hour_used") if isinstance(share, dict) else None
    windows = account.get("windows") or {}
    if state is None:
        window = windows.get("week:" + name)
        used = window.get("used") if isinstance(window, dict) else None
        if isinstance(used, (int, float)):
            state = "out" if used >= 100 else ("hold" if used >= policy["hold_percent"] else None)
    if five is None:
        window = windows.get("five_hour:" + name) or windows.get("five_hour")
        five = window.get("used") if isinstance(window, dict) else None
    if state in ("out", "blind"):
        return True
    if state == "hold" and account["state"] != "drain" and not over:
        return True
    draining = (state or account["state"]) == "drain"
    return (delegated and not draining and isinstance(five, (int, float))
            and five >= policy["five_hour_delegate_cap_percent"])


def _strongest(cands):
    return max(cands, key=lambda c: (c["ranked"], c["score"], c["general"] or 0, c["tool"], c["family"]))


def _cheapest(cands):
    return min(cands, key=lambda c: (not c["ranked"], _cost(c), c["score"], c["tool"], c["family"]))


def _backed_off(account):
    """{tool, account, why} for a login the collector is leaving alone after a timeout, else None.

    The router reads it so that a delegated run does not wait out the check of a
    login that just timed out (2026-12-28: up to 60 s per account)."""
    from fleetlib import cmd_quota, pace
    waiting = account.get("check_timeout")
    until = pace.backed_off_until(waiting, common.now())
    if not until:
        return None
    return {"tool": account["tool"], "account": account["name"],
            "why": "%s, next check after %s" % (waiting.get("why") or "it timed out", cmd_quota._iso(until))}


def _hold_until(excluded, policy):
    """When the first excluded account may take work again, or one cooldown from now when no reading says."""
    times = []
    for account in excluded:
        windows = account.get("windows") or {}
        if _backed_off(account):
            times.append(account["check_timeout"]["retry_at"])
        if account["state"] == "hold":
            # Holds lift when the drain starts; failing that, at the weekly reset.
            times.append(account.get("drain_starts_at") or (windows.get("week") or {}).get("resets_at"))
        elif account["state"] == "out":
            times += [w.get("resets_at") for w in windows.values()
                      if isinstance(w, dict) and (w.get("used") or 0) >= 100]
    times = [t for t in times if isinstance(t, (int, float)) and t > common.now()]
    return int(min(times)) if times else int(common.now() + policy.get("cooldown_minutes", [15])[0] * 60)


class NoCandidate(RouteError):
    """No login has a model for the role: an answer about the role, not a failure to route."""


def route(request):
    """Returns (status, answer). Status 0 routed, 3 every candidate on hold, RouteError otherwise."""
    role = request["role"]
    roles = roles_config()
    rc = roles["roles"].get(role)
    if rc is None:
        raise RouteError("unknown role: %s" % role)
    interactive = bool(request.get("interactive"))
    over = bool(request.get("over"))
    policy = common.policy()
    inventory, ranking = load_state()
    claude_aliases = roles["tools"].get("claude", {}).get("aliases", [])

    # An interactive session's main model is Claude's and the best thinker,
    # whatever it was opened for.
    candidates = ranking["roles"].get("think" if interactive else role, {}).get("candidates", [])

    size = None
    if request.get("task_file"):
        try:
            size = os.path.getsize(request["task_file"])
        except OSError:
            size = None
    agy_min = roles["tools"].get("agy", {}).get("min_task_bytes", 0)
    fm_max = roles["tools"].get("fm", {}).get("max_task_bytes")

    # An interactive session orders logins by the share of the model it will
    # open on, which is a Claude family's own weekly window (Fable has one).
    family = None
    if interactive:
        family = next((c["family"] for c in candidates if c["tool"] == "claude" and c["eligible"]), None)
    rows = quota_rows(role, not interactive, family)
    quota_known = rows is not None
    if rows is None:
        # `fleet quota order` gave no answer (a broken install, a call past its
        # bound). A person is routed from the declared logins, assumed on pace.
        # Automatic work is not: assuming every login on pace spends a reserve
        # the policy holds, so there are no logins and the route is a hold.
        rows = _fallback_accounts(inventory) if interactive else []

    def in_scope(account):
        if request.get("account") and account["name"] != request["account"]:
            return False
        return not interactive or account["tool"] == "claude"

    accounts = [a for a in map(_account, rows) if in_scope(a)]
    listed = {(a["tool"], a["name"]) for a in map(_account, rows)}
    unlisted = []

    def not_listed():
        """Logins the order left out (hold, out, blind), from `fleet quota show`, read at most once."""
        if not unlisted:
            found = [a for a in map(_account, quota_show_rows())
                     if (a["tool"], a["name"]) not in listed and in_scope(a)]
            # Delegated work is not given a login whose reading is old: `quota show`
            # keeps it on pace for a person (the idle rule), the order leaves it
            # out, and here it is what it is for automatic work, a login with no
            # reading anyone can vouch for.
            unlisted.append([dict(a, state="blind") if (not interactive and a.get("fresh") is False
                                                         and a["state"] in WORKABLE_STATES) else a
                             for a in found])
        return unlisted[0]

    if over:
        accounts += [a for a in not_listed() if a["state"] == "hold"]
    # A backed-off login whose last reading is old is not in the order at all; a
    # caller that names its tool is still told why it got nothing.
    wanted = request.get("prefer_tool")
    if wanted and not any(a["tool"] == wanted for a in accounts):
        accounts += [a for a in not_listed() if a["tool"] == wanted and _backed_off(a)]
    unreadable = not quota_known and not interactive
    if request.get("account") and not accounts and not unreadable and not not_listed():
        raise RouteError("no declared account named %s" % request["account"])

    implementer = None
    if rc.get("different_family") and request.get("implementer_family"):
        implementer = vendor_from_name(request["implementer_family"], claude_aliases)

    mcp, withheld, mcp_open = profile_answer(request.get("repo"), request.get("task_file"), delegated=not interactive,
                                             transcript=request.get("transcript"))

    def build(accounts):
        """(entries, excluded) for these accounts: the routed answers best first, and who was turned away."""
        usable, excluded, skipped = [], [], []
        for account in accounts:
            waiting = _backed_off(account)
            if waiting:
                skipped.append(waiting)
                excluded.append(account)
                continue
            # `blind` stops delegated work only. A person at the keyboard is not
            # automatic work: a login nobody could read is still a login, and the
            # one that must never block a Mac whose collector has not run yet.
            if (account["state"] == "out" or (account["state"] == "hold" and not over)
                    or (account["state"] == "blind" and not interactive)):
                excluded.append(account)
            elif account.get("refusal") and not interactive:
                continue  # extra usage is on, or the login is declared non-automatic: a person may still start it
            elif account["tool"] in ("claude", "agy", "codex"):
                usable.append(account)

        def eligible_for(account, relax_family=False):
            out = []
            for c in candidates:
                if c["tool"] != account["tool"] or c.get("pinned") or not c["eligible"]:
                    continue
                if c["tool"] == "agy" and size is not None and size < agy_min:
                    continue
                if implementer and not relax_family and c["vendor"] == implementer:
                    continue
                if _share_blocked(account, c, policy, over, not interactive):
                    continue
                out.append(c)
            return out

        notes = ["%s %s skipped: %s" % (s["tool"], s["account"], s["why"]) for s in skipped]
        per_account = [(a, eligible_for(a)) for a in usable]
        if implementer and not any(cs for _, cs in per_account):
            per_account = [(a, eligible_for(a, relax_family=True)) for a in usable]
            if any(cs for _, cs in per_account):
                notes.append("no other model family is available, so the review is not independent")
        pool = [c for _, cs in per_account for c in cs if c["ranked"]] or [c for _, cs in per_account for c in cs]
        best = max((c["score"] for c in pool), default=None)

        def pick(account, cands, alternate=False):
            """The login's model for the role, with the line that says why.

            A login with no candidate within the margin of the best is skipped
            (a person who named the login, or an alternate on the same login,
            gets its strongest instead).
            """
            if not cands:
                return None, ""
            source = lambda c: c["source"] or "no score"
            if interactive:
                c = _strongest(cands)
                return c, "interactive session on the best think model (%s %s)" % (source(c), _num(c["raw"], c["score"]))
            if account["state"] == "drain":
                c = _strongest(cands)
                return c, "drain: the account's quota expires soon, so the strongest %s model (%s %s)" % (
                    role, source(c), _num(c["raw"], c["score"]))
            if rc.get("pick") == "cheapest":
                c = _cheapest(cands)
                return c, "cheapest model above the %s floor of %s (%s %s)" % (
                    role, rc.get("floor"), source(c), _num(c["raw"], c["score"]))
            margin = rc.get("margin", 0)
            near = [c for c in cands if best is not None and c["score"] >= best - margin]
            if not near:
                if not (alternate or request.get("account")):
                    return None, ""
                c = _strongest(cands)
                return c, "the strongest %s model left (%s %s)" % (role, source(c), _num(c["raw"], c["score"]))
            c = _cheapest(near)
            return c, "cheapest %s model within %s points of the best (%s %s)" % (
                role, margin, source(c), _num(c["raw"], c["score"]))

        picks = []
        for account, cands in per_account:
            chosen, why = pick(account, cands)
            if chosen:
                picks.append((account, chosen, why, cands))
        if request.get("prefer_tool"):
            picks.sort(key=lambda p: p[0]["tool"] != request["prefer_tool"])

        def entry(account, candidate, why):
            # `family` is the weekly share the model draws on (a Claude alias, one of
            # agy's two groups, None for Codex): a caller that hits a limit reports it
            # against that share, not against the whole login.
            base = {"tool": candidate["tool"], "account": account["name"],
                    "config_dir": common.expand(account.get("config_dir")) if account.get("config_dir") else None,
                    "model": candidate["model"], "effort": candidate["effort"], "family": _share_name(candidate),
                    "mcp": mcp, "withheld": withheld,
                    "state": account["state"],
                    "reason": why + _suffix(candidate, notes, quota_known, over and account["state"] == "hold",
                                            _blind_note(account)),
                    "fallbacks": []}
            if mcp_open:
                # A caller that enforces `mcp` as the whole list must not here.
                base["mcp_open"] = mcp_open
            if account["tool"] == "agy":
                base["home"] = common.expand(account.get("home")) if account.get("home") else None
            return base

        entries = [entry(a, c, why) for a, c, why, _ in picks]
        # A second choice on the same login, so a single account still has a fallback.
        for account, chosen, why, cands in picks[:1]:
            rest = [c for c in cands if c is not chosen]
            alt, alt_why = pick(account, rest, alternate=True)
            if alt:
                entries.append(entry(account, alt, "next on this login: " + alt_why))
        if entries and skipped:
            # A field of its own too: a caller that named the skipped tool gets
            # none of these entries and still has to say why.
            entries[0]["skipped"] = skipped
        return entries, excluded

    entries, excluded = build(accounts)
    if not entries and interactive:
        # Nothing the order named can take the session: every one of its logins
        # is held or out, or a model share left no model, or the quota table has
        # no reading at all. The logins left are the ones the order does not list
        # (extra usage on, a stale reading, no reading yet), read from `quota
        # show` and tried last. `hold` is not among them: that one asks --over.
        last = [a for a in not_listed() if a["state"] == "blind" or a["state"] in WORKABLE_STATES]
        last.sort(key=lambda a: a["state"] == "blind")
        if last:
            entries, excluded = build(accounts + last)

    fm_entry = None
    fm_ok = (rc.get("first") == "fm" and not interactive and inventory["tools"].get("fm", {}).get("available")
             and (size is None or fm_max is None or size <= fm_max)
             and not request.get("account") and request.get("prefer_tool") in (None, "fm"))
    if fm_ok:
        fm_entry = {"tool": "fm", "account": None, "config_dir": None, "model": "system", "effort": None,
                    "mcp": [], "withheld": [], "state": "on-device",
                    "reason": "%s goes to the on-device model first, no quota spent" % role, "fallbacks": []}
    if fm_entry:
        entries.insert(0, fm_entry)

    if not entries and unreadable:
        return 3, {"tool": None, "hold_until": int(common.now() + policy.get("cooldown_minutes", [15])[0] * 60),
                   "reason": "the quota order could not be read, and delegated work needs positive evidence of "
                             "allowance; `fleet quota show` says why and `fleet quota collect` reads every login again"}

    if not entries:
        excluded += [a for a in not_listed() if a not in excluded and not (over and a["state"] == "hold")]

        def stops(account):
            """Whether this login is really why nothing can run, which is what status 3 says.

            A person is stopped only by a hold or a login at its limit. Delegated
            work is also stopped by a login nobody could read and by one the policy
            refuses (extra usage, not automatic): it needs positive evidence.
            A login backed off after a timeout stops either."""
            if account["state"] in ("hold", "out") or _backed_off(account):
                return True
            return not interactive and (account["state"] == "blind" or bool(account.get("refusal")))

        if any(stops(a) for a in excluded):
            def said(account):
                waiting = _backed_off(account)
                if waiting:
                    state = "backed off (%s)" % waiting["why"]
                else:
                    state = "refused (%s)" % account["refusal"] if account.get("refusal") else account["state"]
                return "%s %s %s" % (account["tool"], account["name"] or "-", state)

            # A timeout is a wait, so it is not worded as a hold or a limit.
            late = any(_backed_off(a) for a in excluded)
            reason = ("no login can take the work now: " if late else "every candidate is on hold or out: ") + ", ".join(
                map(said, excluded))
            if any(a["state"] == "blind" for a in excluded):
                # Blind is not a hold: nothing was read, so nothing can be judged.
                reason += "; blind means there is no usable quota reading, run `fleet quota collect`"
            return 3, {"tool": None, "hold_until": _hold_until(excluded, policy), "reason": reason}
        # Nothing is held and still no login has a model for the role: an
        # inventory collected before the tool was installed, or one that lists no
        # model for it. Not a hold, so the launcher must not refuse: status 1
        # makes it fail open, and the line says what refreshes the inventory.
        raise NoCandidate("no candidate for role %s: no usable login has a model for it; `fleet inventory collect` "
                         "refreshes what each tool offers" % role)
    primary = entries[0]
    primary["fallbacks"] = entries[1:5]
    return 0, primary


def _num(raw, score):
    value = raw if raw is not None else score
    return "-" if value is None else ("%g" % round(value, 1))


def _blind_note(account):
    """What a person is told when a login with no judgeable state starts their session."""
    if account["state"] != "blind":
        return None
    if account.get("read_at") is None:
        return "no quota reading exists yet, so the login is used unchecked; `fleet quota collect` reads it"
    return "its quota reading is stale and the login was used since, so its state is unknown"


def _suffix(candidate, notes, quota_known, over_hold, blind=None):
    parts = []
    if not candidate["ranked"]:
        parts.append("unranked, placed beside %s" % candidate["placed_beside"])
    if candidate["demoted"]:
        parts.append("demoted: %d of %d recent checks failed" % (candidate["demoted"]["failed"], candidate["demoted"]["runs"]))
    parts += notes
    if blind:
        parts.append(blind)
    if over_hold:
        parts.append("hold passed with --over")
    if not quota_known:
        parts.append("no quota answer, account assumed on pace")
    return " [" + "; ".join(parts) + "]" if parts else ""
