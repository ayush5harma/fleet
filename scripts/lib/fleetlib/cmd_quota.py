"""fleet quota: read every declared login, keep the readings, put accounts in order.

    fleet quota collect [--now]
    fleet quota show [--json]
    fleet quota order --role R [--delegated] [--family F]
    fleet quota note-limit --tool T --account A [--family F]
    fleet quota ingest-statusline --account NAME      (payload on stdin)

`collect` reads each login's own files and agy's and Codex's meters, and asks a
Claude login whose reading is older than half of blind_after_minutes for a fresh
one (`claude -p "/usage"`, which spends nothing). `show` and `order` never call
a tool: they take the last reading from cache/quota.json and apply the pace
policy at the moment of the question (pace.py), so a reset that passed since the
reading is seen without waiting for the next collect. `order --delegated`
leaves out a login whose reading is not fresh.
"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
from datetime import datetime, timezone

from fleetlib import common, pace

SUMMARY = "read every login's usage; show, order accounts by pace, note a limit"

# A session registry file is touched a little after the turn it belongs to ends.
# Without slack the reading the status line took at the end of a turn would
# always look older than the session that made it.
SESSION_SLACK_SECONDS = 60

SECURITY = "/usr/bin/security"

HERE = os.path.dirname(os.path.realpath(__file__))
CLAUDE_BIN_LIB = os.path.join(HERE, "..", "claude-bin.sh")

# `claude -p "/usage"` is how the collector asks a login for a fresh reading.
# Measured on this Mac on 2026-11-30 against the real 2.1.x binary: with
# --output-format json, --strict-mcp-config, an empty --mcp-config and
# --no-session-persistence it printed a result with num_turns 0 and
# total_cost_usd 0 and no model (no model was called), and it rewrote
# `cachedUsageUtilization` in the login's own global config file, which is the
# reading collect_claude then re-reads. Claude Code refreshes that key only when
# a session runs, so a login used on the other Mac or the phone otherwise keeps
# an old reading here for ever.
USAGE_ARGV = ["-p", "/usage", "--output-format", "json", "--strict-mcp-config",
              "--mcp-config", '{"mcpServers":{}}', "--no-session-persistence"]
USAGE_BOUND_SECONDS = 60

_FRACTION = re.compile(r"(\.\d{6})\d+")


def quota_path():
    return os.path.join(common.cache_dir(), "quota.json")


def history_path():
    return os.path.join(common.state_dir(), "quota-history.jsonl")


def cooldown_path():
    return os.path.join(common.state_dir(), "quota-cooldowns.json")


def statusline_path(account):
    return os.path.join(common.cache_dir(), "statusline-%s.json" % account)


# ---------------------------------------------------------------- parsing

def to_epoch(value):
    """Epoch seconds from ISO text, epoch seconds or epoch milliseconds; None
    for anything else and for 1970, which agy uses for a window not started."""
    if value is None or isinstance(value, bool):
        return None
    stamp = None
    if isinstance(value, (int, float)):
        stamp = float(value)
    elif isinstance(value, str):
        text = value.strip()
        try:
            stamp = float(text)
        except ValueError:
            text = _FRACTION.sub(r"\1", text[:-1] + "+00:00" if text.endswith("Z") else text)
            try:
                parsed = datetime.fromisoformat(text)
            except ValueError:
                return None
            if parsed.tzinfo is None:
                parsed = parsed.replace(tzinfo=timezone.utc)
            stamp = parsed.timestamp()
    if stamp is None:
        return None
    if stamp > 1e11:
        stamp /= 1000.0
    return stamp if stamp >= 365 * 86400 else None


def _number(value):
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def family_slug(display_name):
    slug = re.sub(r"[^a-z0-9.]+", "-", str(display_name or "").lower()).strip("-")
    return slug or None


def newest_mtime(path):
    """Newest mtime of a file, or of a directory and its entries (one level)."""
    try:
        newest = os.stat(path).st_mtime
        if os.path.isdir(path):
            with os.scandir(path) as entries:
                for entry in entries:
                    try:
                        newest = max(newest, entry.stat().st_mtime)
                    except OSError:
                        pass
        return newest
    except OSError:
        return None


# ------------------------------------------------------------------ claude

def claude_cache(config_dir):
    """The `cachedUsageUtilization` key of a login's global config file.

    With CLAUDE_CONFIG_DIR unset Claude Code keeps that file at ~/.claude.json,
    not inside ~/.claude (measured on this Mac: ~/.claude/.claude.json is a
    1 KB leftover with no such key). So the extended login, whose directory is
    ~/.claude, reads ~/.claude.json first. The file holds megabytes of other
    data; it is parsed once and one key is kept."""
    folder = os.path.realpath(common.expand(config_dir))
    inside = os.path.join(folder, ".claude.json")
    if folder == os.path.realpath(common.expand("~/.claude")):
        candidates = [common.expand("~/.claude.json"), inside]
    else:
        candidates = [inside]
    for path in candidates:
        loaded = common.load_json(path, None)
        value = loaded.get("cachedUsageUtilization") if isinstance(loaded, dict) else None
        if isinstance(value, dict):
            return value
    return None


def claude_windows(cached):
    util = cached.get("utilization") if isinstance(cached.get("utilization"), dict) else {}
    windows = {}
    for name, key in (("five_hour", "five_hour"), ("week", "seven_day")):
        raw = util.get(key)
        if isinstance(raw, dict) and _number(raw.get("utilization")) is not None:
            windows[name] = {"used": float(raw["utilization"]), "resets_at": to_epoch(raw.get("resets_at"))}
    for entry in util.get("limits") or []:
        if not isinstance(entry, dict) or entry.get("kind") != "weekly_scoped":
            continue
        scope = entry.get("scope") if isinstance(entry.get("scope"), dict) else {}
        model = scope.get("model") if isinstance(scope.get("model"), dict) else {}
        family = family_slug(model.get("display_name"))
        percent = _number(entry.get("percent"))
        if family is None or percent is None:
            continue
        name = "week:" + family
        if name not in windows or percent > windows[name]["used"]:
            windows[name] = {"used": percent, "resets_at": to_epoch(entry.get("resets_at"))}
    return windows


def overlay_statusline(record):
    """Prefer the status line's reading when it is newer than the cached one.

    Claude Code refreshes cachedUsageUtilization only now and then, while the
    status line payload carries the two windows after every turn. Model family
    shares exist only in the cache, so they are kept; they can be older than
    `read_at`, which only matters for a family sitting just under its hold."""
    fresh = common.load_json(statusline_path(record["account"]), None)
    if not isinstance(fresh, dict) or not isinstance(fresh.get("at"), (int, float)):
        return record
    if record.get("read_at") is not None and fresh["at"] <= record["read_at"]:
        return record
    windows = dict(record.get("windows") or {})
    for name in ("five_hour", "week"):
        if isinstance(fresh.get(name), dict) and fresh[name].get("used") is not None:
            windows[name] = fresh[name]
    merged = dict(record, windows=windows, read_at=float(fresh["at"]), source="statusline")
    return merged


def read_claude(entry):
    config_dir = entry.get("config_dir") or "~/.claude"
    record = {
        "tool": "claude", "account": entry["name"], "automatic": entry.get("automatic", True),
        "read_at": None, "source": "claude-cache", "windows": {}, "extra_usage": None,
        "activity_paths": [os.path.join(common.expand(config_dir), "sessions")],
    }
    cached = claude_cache(config_dir)
    if cached is not None:
        fetched = _number(cached.get("fetchedAtMs"))
        record["read_at"] = fetched / 1000.0 if fetched else None
        record["windows"] = claude_windows(cached)
        extra = (cached.get("utilization") or {}).get("extra_usage")
        if isinstance(extra, dict) and isinstance(extra.get("is_enabled"), bool):
            record["extra_usage"] = extra["is_enabled"]
    return overlay_statusline(record)


def claude_binary():
    """The Claude Code executable to run, the way every other caller resolves it.

    FLEET_CLAUDE_BIN names one outright (the inventory reads it too, and tests
    point it at a stub). Otherwise `sc_claude_bin` (scripts/lib/claude-bin.sh)
    answers, so a launchd run, whose PATH has no ~/.local/bin, starts the
    ClaudeCode.app executable like a launcher does and not a version-named path
    TCC would record. None when nothing runs."""
    forced = os.environ.get("FLEET_CLAUDE_BIN")
    if forced:
        return forced if os.access(forced, os.X_OK) else None
    found = None
    library = CLAUDE_BIN_LIB if os.path.isfile(CLAUDE_BIN_LIB) else None
    if library:
        # Above sc_claude_bin's own 60 s, so that its bound and fallback decide.
        status, out, _ = common.run(["/bin/bash", "-c", '. "$1" && sc_claude_bin', "bash", library], timeout=65)
        lines = out.strip().splitlines() if status == 0 else []
        found = lines[-1] if lines else None
    if found and not os.path.isabs(found):
        found = shutil.which(found)
    if not (found and os.access(found, os.X_OK)):
        found = shutil.which("claude") or common.expand("~/.local/bin/claude")
    return found if os.access(found, os.X_OK) else None


def refresh_claude(entry):
    """Ask the login itself for a fresh reading. None on success, else why not.

    The personal login is the one with CLAUDE_CONFIG_DIR set, the extended one
    the one with it UNSET: set to ~/.claude, even exactly, Claude Code picks a
    different Keychain item and reports logged out. CLAUDE_ARCHIVE_SKIP keeps the
    SessionEnd archive hook from filing this call as a conversation."""
    binary = claude_binary()
    if binary is None:
        return "claude not found; the login was not refreshed"
    config_dir = entry.get("config_dir") or "~/.claude"
    env = dict(os.environ, CLAUDE_ARCHIVE_SKIP="1")
    if os.path.realpath(common.expand(config_dir)) == os.path.realpath(common.expand("~/.claude")):
        env.pop("CLAUDE_CONFIG_DIR", None)
    else:
        env["CLAUDE_CONFIG_DIR"] = common.expand(config_dir)
    # Its own process group, so the bound can take the hooks and children a
    # Claude Code start spawns along with it.
    try:
        proc = subprocess.Popen([binary] + USAGE_ARGV, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, cwd=common.ensure_dir(common.cache_dir()),
                                start_new_session=True)
    except OSError as error:
        return "refresh could not start: %s" % error.strerror
    try:
        proc.wait(timeout=USAGE_BOUND_SECONDS)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            proc.kill()
        proc.wait()
        return "refresh timed out after %ds" % USAGE_BOUND_SECONDS
    return None if proc.returncode == 0 else "refresh failed (exit %d)" % proc.returncode


def collect_claude(entry):
    """One Claude login's reading, refreshed through the login when it is getting old.

    A reading older than half of blind_after_minutes is renewed before it can
    go stale for delegated work (which needs one newer than blind_after_minutes)
    or be taken for current when it is not. A failed refresh keeps the old
    reading and says why."""
    record = read_claude(entry)
    half = common.policy()["blind_after_minutes"] * 60 / 2.0
    if record["read_at"] is None or common.now() - record["read_at"] > half:
        error = refresh_claude(entry)
        if error is None:
            record = read_claude(entry)
        else:
            record["error"] = error
    return record


# --------------------------------------------------------------------- agy

AGY_METRICS = (("week", "weekly"), ("five_hour", "five hour"))


def _agy_group(label):
    label = label.lower()
    if "gemini" in label:
        return "gemini"
    if "claude" in label or "gpt" in label:
        return "third-party"
    return None


def parse_agy_usage(text):
    """Windows from the tab-separated rows `agy -p "/usage"` prints:

        Gemini Models<TAB>Weekly Limit Remaining<TAB>100%<TAB>2026-12-06T23:12:48Z

    agy reports what is LEFT; used is 100 minus it. A 1970 time means the
    window has not started: used is as given and the reset is unknown."""
    windows = {}
    for row in text.splitlines():
        cols = [col.strip() for col in row.split("\t")]
        if len(cols) < 4:
            continue
        group = _agy_group(cols[0])
        metric = next((key for key, word in AGY_METRICS if word in cols[1].lower()), None)
        left = re.match(r"^(\d+(?:\.\d+)?)\s*%$", cols[2])
        if not (group and metric and left):
            continue
        used = max(0.0, min(100.0, 100.0 - float(left.group(1))))
        windows["%s:%s" % (metric, group)] = {"used": used, "resets_at": to_epoch(cols[3])}
    return windows


class CheckTimedOut(str):
    """Why agy_gate gave no runner when the answer never came. A str, so every
    caller that prints a reason still can; its own type, so a slow login is
    never handled as a refused one."""


def agy_signed_in(entry, home):
    """Whether calling agy for this profile is safe. None, which is not safe
    either, when the keychain probe did not answer in time. A signed-out agy in print
    mode opens a browser sign-in, so this is checked first and never answered
    by reading a credential: a profile's token file is tested for existence
    only, a keychain item by attributes only (no -w). A profile home that has a
    keychain of its own (agy-profile's ensure_keychain) holds the token there
    and may have no file, so that keychain is asked the same question, through
    the HOME that selects it."""
    binary = os.environ.get("FLEET_SECURITY_BIN") or SECURITY
    probe = [binary, "find-generic-password", "-s", "gemini", "-a", "antigravity"]
    if entry.get("home"):
        if os.path.exists(os.path.join(home, ".gemini", "antigravity-cli", "antigravity-oauth-token")):
            return True
        if not os.path.isfile(os.path.join(home, "Library", "Keychains", "login.keychain-db")):
            return False
        status, _, _ = common.run(probe, timeout=10, env=dict(os.environ, HOME=home))
    else:
        status, _, _ = common.run(probe, timeout=10)
    return None if status == 124 else status == 0


def agy_binary():
    """agy: FLEET_AGY_BIN, else PATH, else where the installer puts it (a launchd job has no ~/.local/bin on its PATH)."""
    forced = os.environ.get("FLEET_AGY_BIN")
    if forced:
        return forced if os.access(forced, os.X_OK) else None
    fallback = common.expand("~/.local/bin/agy")
    return shutil.which("agy") or (fallback if os.access(fallback, os.X_OK) else None)


def agy_profile_argv():
    """How to start agy-profile, as an argv prefix, or None: FLEET_AGY_PROFILE_BIN,
    else `agy-profile` on PATH, else ~/.local/bin/agy-profile (a launchd job has no
    ~/.local/bin on its PATH), else scripts/agy-profile.sh beside this package,
    run with bash. Shared with the inventory collector (router.py), which imports
    this module where it needs it rather than the other way round."""
    forced = os.environ.get("FLEET_AGY_PROFILE_BIN")
    if forced:
        return [forced] if os.access(forced, os.X_OK) else None
    found = shutil.which("agy-profile")
    if found:
        return [found]
    local = common.expand("~/.local/bin/agy-profile")
    if os.access(local, os.X_OK):
        return [local]
    script = os.path.normpath(os.path.join(HERE, "..", "..", "agy-profile.sh"))
    return ["/bin/bash", script] if os.path.isfile(script) else None


class AgyAs(object):
    """agy started as one account: through `agy-profile run NAME --`, or, for the
    one login of a Mac that declares no agy account, directly."""

    def __init__(self, argv, env):
        self.argv, self.env = argv, env

    def run(self, args, timeout, input_text=None):
        return common.run(self.argv + list(args), timeout=timeout, env=self.env, input_text=input_text)


# `agy-profile check` starts `agy models` itself (bounded at 30 s inside). Under
# heavy load a whole check was measured at 71 s (2026-12-27). The bound is not
# raised for that: running out is its own outcome (CheckTimedOut), which keeps
# the last reading and waits before asking again.
AGY_PROFILE_CHECK_SECONDS = 60


def agy_gate(entry, binary=None):
    """(runner, why): an AgyAs for a declared automatic account when agy may be
    started for it, else (None, why) with a short reason; a CheckTimedOut when
    nothing answered in time.

    The rule (the owner's, 2026-11-30: "all except the primary account, keep that
    manual"): agy is started for an account only when `agy-profile check NAME
    --json` answers ok, and then only through `agy-profile run NAME --`. The cheap
    signed-out test comes first, so a signed-out profile costs no process start
    (a signed-out agy in print mode opens a browser and waits). `check` itself
    refuses the undeclared, the by-hand, the mismatched and the shared account;
    the first real switch showed the collectors starting agy on the primary,
    because they asked only whether it was signed in."""
    name = entry.get("name")
    home = common.expand(entry["home"]) if entry.get("home") else os.path.expanduser("~")
    signed_in = agy_signed_in(entry, home)
    if signed_in is None:
        return None, CheckTimedOut("the keychain probe timed out (not a refusal)")
    if not signed_in:
        return None, "signed out"
    binary = binary or agy_binary()
    if binary is None:
        return None, "agy not found"
    argv = agy_profile_argv()
    if argv is None:
        return None, "agy-profile not found"
    # agy-profile finds agy and the keychain probe by its own variables and PATH,
    # and under launchd neither ~/.local/bin nor a seam of the tests is on it.
    env = dict(os.environ, AGY_PROFILE_AGY=binary)
    if os.environ.get("FLEET_SECURITY_BIN"):
        env["AGY_PROFILE_SECURITY"] = os.environ["FLEET_SECURITY_BIN"]
    status, out, _ = common.run(argv + ["check", name, "--json"], timeout=AGY_PROFILE_CHECK_SECONDS,
                                env=env, input_text="")
    # 124 is this bound, or one of agy-profile's own ("timed-out").
    if status == 124:
        return None, CheckTimedOut("agy-profile check timed out (not a refusal)")
    try:
        answer = json.loads(out)
    except ValueError:
        answer = None
    if isinstance(answer, dict) and answer.get("ok") is True:
        return AgyAs(argv + ["run", name, "--"], env), None
    if isinstance(answer, dict) and answer.get("reason"):
        why = str(answer["reason"])[:60]
        if answer.get("shared_with"):
            why += " with %s" % str(answer["shared_with"])[:60]
    else:
        why = "no answer, exit %s" % status
    return None, "agy-profile check refused (%s)" % why


def _agy_kept(record, previous, why, waiting):
    """The record of a login that did not answer in time: the last good reading,
    marked stale and said with its age, and when it will be asked again. The
    reading keeps its own read_at, so the pace policy judges it by that age."""
    record["check_timeout"] = waiting
    if previous.get("windows") and previous.get("read_at") is not None:
        record.update(windows=previous["windows"], read_at=previous["read_at"], source=previous.get("source"),
                      stale=True)
        reading = "last reading kept, %d min old" % ((common.now() - previous["read_at"]) // 60)
    else:
        reading = "no earlier reading"
    record["error"] = "%s; %s; next check after %s" % (why, reading, _iso(waiting["retry_at"]))
    return record


# What `agy-profile run` exits when its sign-in probe never answered (agy not started).
AGY_PROBE_TIMED_OUT = 75

# Timeouts in a row after which a sign-in is suspected. A revoked login whose
# `agy models` hangs reads as slow every time, so it would otherwise be backed
# off and retried for ever with nothing said.
SIGN_IN_AFTER_TIMEOUTS = 3


def _agy_slow(record, previous, why):
    """Note a timeout and back off: the wait is the policy's cooldown, doubled
    for each timeout in a row, so the ten-minute job does not ask a login that
    just timed out on its next run."""
    before = previous.get("check_timeout") or {}
    minutes = pace.next_cooldown_minutes(before.get("minutes"), common.policy())
    count = (before.get("count") or 0) + 1
    return _agy_kept(record, previous, why,
                     {"why": str(why), "minutes": minutes, "retry_at": common.now() + minutes * 60,
                      "count": count, "may_need_sign_in": count >= SIGN_IN_AFTER_TIMEOUTS})


def collect_agy(entry, previous, ask_now=False):
    home = common.expand(entry["home"]) if entry.get("home") else os.path.expanduser("~")
    base = os.path.join(home, ".gemini", "antigravity-cli")
    record = {
        "tool": "agy", "account": entry["name"], "automatic": entry.get("automatic", True),
        "read_at": None, "source": "agy-usage", "windows": {}, "home": entry.get("home"),
        "activity_paths": [os.path.join(base, "log"), os.path.join(base, "conversations")],
    }
    # No agy call and no carried-over reading in either refusal below: a reading
    # taken while the account was something else (the by-hand primary, or another
    # account's sign-in) is not this account's.
    if not entry.get("automatic", True):
        record["error"] = "by hand only; agy is never started for this account automatically"
        return record
    previous = previous or {}
    waiting = previous.get("check_timeout") or {}
    if not ask_now and pace.backed_off_until(waiting, common.now()):
        # No call of any kind for this login, the keychain probe included.
        return _agy_kept(record, previous, waiting.get("why"), waiting)
    runner, why = agy_gate(entry)
    if runner is None:
        if isinstance(why, CheckTimedOut):
            return _agy_slow(record, previous, why)
        record["error"] = "%s; agy was not called" % why
        return record
    status, out, _ = runner.run(["-p", "/usage", "--print-timeout", "60s"], timeout=90, input_text="")
    if status == 124:
        return _agy_slow(record, previous, "agy /usage timed out (not a refusal)")
    if status == AGY_PROBE_TIMED_OUT:
        return _agy_slow(record, previous, "the sign-in probe timed out (not a refusal)")
    windows = parse_agy_usage(out) if status == 0 else {}
    if windows:
        record.update(windows=windows, read_at=common.now())
        return record
    # An unreadable answer keeps the last reading, which the idle rule then
    # judges on its age, rather than turning a working account blind. Only here:
    # the account passed agy-profile check a moment ago, so the old reading was
    # taken on this same account.
    record["error"] = "usage unreadable (exit %s)" % status
    if previous.get("windows"):
        record.update(windows=previous["windows"], read_at=previous.get("read_at"), source=previous.get("source"))
    return record


# ------------------------------------------------------------------- codex

def codex_windows(payload):
    """Windows from the usage-meter's cached Codex reading, named by length:
    the free plan has one 30-day window, paid plans a 5-hour and a weekly."""
    data = payload.get("data") if isinstance(payload.get("data"), dict) else {}
    limits = ((data.get("usage") or {}).get("rateLimits") or {}) if isinstance(data.get("usage"), dict) else {}
    windows = {}
    for key in ("primary", "secondary"):
        raw = limits.get(key)
        if not isinstance(raw, dict) or _number(raw.get("usedPercent")) is None:
            continue
        minutes = _number(raw.get("windowDurationMins")) or 0
        name = "five_hour" if minutes <= 360 else ("week" if minutes <= 8 * 1440 else "month")
        window = {"used": float(raw["usedPercent"]), "resets_at": to_epoch(raw.get("resetsAt"))}
        if name == "month" and minutes:
            window["hours"] = minutes / 60.0
        windows[name] = window
    return windows


def collect_codex(entry, index):
    record = {
        "tool": "codex", "account": entry["name"], "automatic": entry.get("automatic", True),
        "read_at": None, "source": "usage-meter", "windows": {},
        # Codex keeps no registry of running sessions that is cheap to read, so
        # an old reading is never assumed idle: it goes blind, which is safe.
        "activity_unknown": True,
    }
    # One reading file exists, for the one Codex login on this Mac.
    payload = common.load_json(common.expand("~/.cache/usage-meter/codex-usage.json"), None) if index == 0 else None
    if isinstance(payload, dict):
        record["windows"] = codex_windows(payload)
        record["read_at"] = _number(payload.get("fetched_at")) if record["windows"] else None
    return record


# ---------------------------------------------------------------- cooldowns

def cooldown_key(tool, account, family=None):
    return "%s/%s%s" % (tool, account, ":" + family if family else "")


def load_cooldowns():
    value = common.load_json(cooldown_path(), {})
    return value if isinstance(value, dict) else {}


# ------------------------------------------------------------------ collect

def collect(ask_now=False):
    now = common.now()
    declared = common.accounts()
    cached = common.load_json(quota_path(), {})
    previous = {(r.get("tool"), r.get("account")): r for r in (cached.get("accounts") or [])
                if isinstance(r, dict)} if isinstance(cached, dict) else {}
    records = [collect_claude(e) for e in declared["claude"]]
    records += [collect_agy(e, previous.get(("agy", e["name"])), ask_now) for e in declared["agy"]]
    records += [collect_codex(e, i) for i, e in enumerate(declared["codex"])]

    before = load_cooldowns()
    cooldowns = dict(before)
    for record in records:
        owner = "%s/%s" % (record["tool"], record["account"])
        for key in list(cooldowns):
            if key.split(":")[0] == owner and pace.cooldown_cleared(cooldowns[key], record):
                del cooldowns[key]
    if cooldowns != before:
        common.atomic_write_json(cooldown_path(), cooldowns)

    # The status line draws one word per login from this file and may not pay a
    # `fleet quota show` per refresh, so the file carries the state and the hours
    # to the weekly reset as they stood at this collect. `show` and `order` never
    # read them: they judge the stored reading again at the moment they are asked.
    judged = {(v["tool"], v["account"]): v for v in views(now, records)}
    for record in records:
        view = judged.get((record["tool"], record["account"]))
        if view:
            record["state"], record["hours_left"] = view["state"], view["hours_left"]
    common.atomic_write_json(quota_path(), {"collected_at": now, "accounts": records})
    common.ensure_dir(common.state_dir())
    with open(history_path(), "a", encoding="utf-8") as handle:
        for record in records:
            handle.write(json.dumps({
                "at": now, "tool": record["tool"], "account": record["account"],
                "read_at": record["read_at"], "source": record["source"],
                "windows": record["windows"], "extra_usage": record.get("extra_usage"),
            }, sort_keys=True) + "\n")
    for record in records:
        if record["read_at"] is None:
            detail = "no reading" + (" (%s)" % record["error"] if record.get("error") else "")
        else:
            detail = "read %s via %s" % (_iso(record["read_at"]), record["source"])
            if record.get("error"):
                detail += " (%s)" % record["error"]
        print("%s/%s: %s" % (record["tool"], record["account"], detail))
    return 0


def _iso(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# -------------------------------------------------------------- evaluation

def used_since_read(record):
    if record.get("read_at") is None:
        return False
    if record.get("activity_unknown"):
        return True
    newest = [m for m in (newest_mtime(p) for p in record.get("activity_paths") or []) if m is not None]
    return bool(newest) and max(newest) > record["read_at"] + SESSION_SLACK_SECONDS


def views(now=None, records=None):
    """One evaluated view per declared account, in declaration order.

    `records` are readings not yet written (a collect judging its own); by
    default the last stored ones."""
    now = common.now() if now is None else now
    policy = common.policy()
    cached = {"accounts": records} if records is not None else common.load_json(quota_path(), {})
    stored = {(r.get("tool"), r.get("account")): r for r in (cached.get("accounts") or [])
              if isinstance(r, dict)} if isinstance(cached, dict) else {}
    cooldowns = load_cooldowns()
    out = []
    for tool, entries in common.accounts().items():
        for entry in entries:
            name = entry.get("name")
            record = dict(stored.get((tool, name)) or {"windows": {}, "read_at": None, "source": None})
            record.update(tool=tool, account=name, automatic=entry.get("automatic", True))
            if tool == "claude":
                record = overlay_statusline(record)
            record["used_since_read"] = used_since_read(record)
            record["cooldown_until"] = (cooldowns.get(cooldown_key(tool, name)) or {}).get("until")
            prefix = cooldown_key(tool, name) + ":"
            record["family_cooldown_until"] = {k[len(prefix):]: v.get("until") for k, v in cooldowns.items()
                                               if k.startswith(prefix)}
            view = pace.evaluate(record, policy, now)
            view["check_timeout"] = record.get("check_timeout")
            out.append(view)
    return out


# ----------------------------------------------------------------- commands

def _flags(argv, valued, bare=()):
    """Tiny parser: {flag: value} for the valued flags, {flag: True} for bare
    ones, None on anything unknown."""
    found = {}
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in bare:
            found[arg] = True
        elif arg in valued and i + 1 < len(argv):
            found[arg] = argv[i + 1]
            i += 1
        else:
            return None
        i += 1
    return found


def _usage(text):
    sys.stderr.write("usage: fleet quota %s\n" % text)
    return 2


def _hours(value):
    return "-" if value is None else "%.1fh" % value


def _pct(value):
    return "-" if value is None else "%.0f%%" % value


def collect_command(argv):
    """`--now` asks a login that is backed off after a timeout, without waiting."""
    flags = _flags(argv, (), ("--now",))
    if flags is None:
        return _usage("collect [--now]")
    return collect("--now" in flags)


def show(argv):
    flags = _flags(argv, (), ("--json",))
    if flags is None:
        return _usage("show [--json]")
    accounts = views()
    if "--json" in flags:
        common.emit({"accounts": accounts})
        return 0
    if not accounts:
        print("no accounts declared")
    for view in accounts:
        note = ("  [%s]" % view["refusal"]) if view["refusal"] else ""
        if not view["fresh"] and view["read_at"] is not None:
            note += "  [reading stale: automatic work waits for a fresh one]"
        if view["check_timeout"]:
            age = "no reading" if view["read_at"] is None else "reading %d min old" % ((common.now() - view["read_at"]) // 60)
            note += "  [last check timed out, %s]" % age
            if view["check_timeout"].get("may_need_sign_in"):
                note += "  [%d timeouts in a row, may need sign-in: check with `agy-profile run %s`]" % (
                    view["check_timeout"]["count"], view["account"])
        print("%-6s %-10s %-9s used %-4s line %-4s left %-8s read %s%s" % (
            view["tool"], view["account"], view["state"], _pct(view["used"]), _pct(view["line"]),
            _hours(view["hours_left"]), "-" if view["read_at"] is None else _iso(view["read_at"]), note))
        for family, pool in sorted(view["families"].items()):
            print("         %-10s %-9s used %-4s line %-4s" % (family, pool["state"], _pct(pool["used"]), _pct(pool["line"])))
    return 0


def order(argv):
    flags = _flags(argv, ("--role", "--family"), ("--delegated", "--json"))
    if flags is None or not flags.get("--role"):
        return _usage("order --role R [--delegated] [--family F]")
    ranked = pace.order(views(), common.policy(), delegated="--delegated" in flags, family=flags.get("--family"))
    common.emit({"role": flags["--role"], "delegated": "--delegated" in flags,
                 "family": flags.get("--family"), "accounts": ranked})
    return 0


def note_limit(argv):
    flags = _flags(argv, ("--tool", "--account", "--family"), ("--json",))
    if flags is None or not flags.get("--tool") or not flags.get("--account"):
        return _usage("note-limit --tool T --account A [--family F]")
    key = cooldown_key(flags["--tool"], flags["--account"], flags.get("--family"))
    if not any(e.get("name") == flags["--account"] for e in common.accounts().get(flags["--tool"], [])):
        sys.stderr.write("fleet: %s/%s is not a declared account; noted anyway\n" % (flags["--tool"], flags["--account"]))
    cooldowns = load_cooldowns()
    now = common.now()
    # "A second one while it runs doubles": only a cooldown still running counts.
    # One that ended is over, and a limit hit hours later starts at the first
    # number again (it doubled from the expired one, so a lone error after a
    # quiet day cost two hours).
    previous = cooldowns.get(key) or {}
    running = (previous.get("until") or 0) > now
    minutes = pace.next_cooldown_minutes(previous.get("minutes") if running else None, common.policy())
    cooldowns[key] = {"noted_at": now, "until": now + minutes * 60, "minutes": minutes}
    common.atomic_write_json(cooldown_path(), cooldowns)
    common.log_event("quota-limit", key=key, minutes=minutes)
    if "--json" in flags:
        common.emit({"key": key, "minutes": minutes, "until": now + minutes * 60})
    else:
        print("fleet: %s is cooling down for %d minutes" % (key, minutes))
    return 0


def ingest_statusline(argv):
    """Store the status line's rate limits as a fresher reading. It runs on
    every status line refresh, so it does one small write and never fails."""
    flags = _flags(argv, ("--account",))
    name = (flags or {}).get("--account", "")
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", name):
        return _usage("ingest-statusline --account NAME  (payload on stdin)")
    try:
        limits = json.loads(sys.stdin.read())["rate_limits"]
        reading = {"at": common.now()}
        for window, key in (("five_hour", "five_hour"), ("week", "seven_day")):
            raw = limits.get(key)
            if isinstance(raw, dict) and _number(raw.get("used_percentage")) is not None:
                reading[window] = {"used": float(raw["used_percentage"]), "resets_at": to_epoch(raw.get("resets_at"))}
        if "five_hour" not in reading and "week" not in reading:
            return 0
        path = statusline_path(name)
        before = common.load_json(path, None)
        if isinstance(before, dict) and reading["at"] - (before.get("at") or 0) < 20 and \
                all(before.get(k) == reading.get(k) for k in ("five_hour", "week")):
            return 0
        common.atomic_write_json(path, reading)
    except Exception:  # the status line is drawn by this call's caller; it must not fail
        pass
    return 0


COMMANDS = {
    "collect": collect_command,
    "show": show,
    "order": order,
    "note-limit": note_limit,
    "ingest-statusline": ingest_statusline,
}


def main(argv):
    if not argv or argv[0] not in COMMANDS:
        return _usage("collect [--now] | show [--json] | order --role R [--delegated] | note-limit --tool T --account A "
                      "| ingest-statusline --account NAME")
    return COMMANDS[argv[0]](argv[1:])
