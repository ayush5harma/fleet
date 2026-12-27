"""The quota pace policy as pure functions: no I/O, no clock, plain dicts in and out.

An account's week is planned along one line: hold_percent used at drain_hours
before the reset, 100 at the reset. The caller reads the
files and the clock (cmd_quota.py) and hands over numbers, so every rule below
is tested by building a dict and a pinned `now`.

A record is what the collectors store plus three facts only the caller can
look up at the moment of the question:

    tool, account, automatic     the declaration
    read_at                      epoch of the reading, None when there is none
    source                       where it came from, shown and never interpreted
    windows                      {name: {"used": 0-100, "resets_at": epoch or None}}
                                 names: week, five_hour, month, week:<family>,
                                 five_hour:<family> (agy keeps one of each per group)
    used_since_read              a session ran on this login after `read_at`
    cooldown_until               epoch of the end of a cooldown, or None
    family_cooldown_until        {family: epoch} for a cooldown on one group
    extra_usage                  True when paid extra usage is enabled

A "pool" is one weekly (or monthly) window with the 5-hour window it is
spent from: the account's own week, a model family's share of it, or one of
agy's two groups. Each pool gets its own state.
"""
import math

STATES = ("out", "blind", "drain", "hold", "catch-up", "ahead", "on-pace")

# Where a state sits when accounts are put in order. States that may not take
# automatic work have no place in the order and come last only so that "best
# pool of an account" is defined for agy.
RANK = {"drain": 0, "catch-up": 1, "on-pace": 2, "ahead": 3, "hold": 4, "out": 5, "blind": 6}
WORKABLE = ("drain", "catch-up", "on-pace", "ahead")

# Codex reports its free-plan window as 43200 minutes; used when the reading
# does not say how long a month window is.
MONTH_HOURS = 720.0


def line(left_hours, policy, period_hours=None):
    """Where in its period an account should be: hold_percent at drain_hours
    before the reset, 100 at the reset, a straight run from 0 before that."""
    period = float(period_hours or policy["week_hours"])
    hold = float(policy["hold_percent"])
    drain = float(policy["drain_hours"])
    left = max(0.0, min(float(left_hours), period))
    if left > drain:
        return hold * (period - left) / (period - drain)
    if drain <= 0:
        return 100.0
    return hold + (100.0 - hold) * (drain - left) / drain


def reading_fresh(read_at, now, policy):
    """The reading is newer than blind_after_minutes."""
    return read_at is not None and now - read_at <= policy["blind_after_minutes"] * 60


def reading_usable(read_at, used_since_read, now, policy):
    """A reading is good for blind_after_minutes. After that it is still good
    while no session has run on THIS MAC since: use can only have stayed or
    reset, and the reset case is handled by the window's own resets_at.

    The second half is a guess about one Mac. The login may have been used on
    the other Mac or the phone, which no registry here can see, so it orders an
    interactive launch (a person is there to be told it is on pace) and nothing
    automatic: delegated and spare work need a fresh reading (`fresh` in the
    view, `order`), and `fleet quota collect` re-reads each login itself."""
    if read_at is None:
        return False
    if reading_fresh(read_at, now, policy):
        return True
    return not used_since_read


def _period_hours(name, window, policy):
    if name == "month":
        return float(window.get("hours") or MONTH_HOURS)
    return float(policy["week_hours"])


def _effective(window, now, usable, period_hours):
    """(used, resets_at) as of now; (None, None) when it cannot be known.

    A passed resets_at means a new window and used 0, but only on a reading
    that is usable: a stale reading of a login that has been used since cannot
    say how much of the new window is gone."""
    if not window or window.get("used") is None:
        return None, None
    used = float(window["used"])
    resets = window.get("resets_at")
    if resets is not None and resets <= now:
        if not usable:
            return None, None
        if period_hours:
            step = period_hours * 3600.0
            resets = resets + (math.floor((now - resets) / step) + 1) * step
        else:
            resets = None
        return 0.0, resets
    return used, resets


def pools_of(windows):
    """{pool key: (week window name, 5-hour window name or None)}.

    The base pool (week or month) has the key ""; a family or agy group is
    keyed by its name. A family without a 5-hour window of its own spends the
    account's."""
    def has(name):
        return isinstance(windows.get(name), dict) and windows[name].get("used") is not None

    pools = {}
    for name in windows:
        if name in ("week", "month") and has(name):
            pools[""] = (name, "five_hour" if has("five_hour") else None)
        elif name.startswith("week:") and has(name):
            family = name[5:]
            own = "five_hour:" + family
            pools[family] = (name, own if has(own) else ("five_hour" if has("five_hour") else None))
    return pools


def _pool(week_name, five_name, windows, now, usable, cooled, policy):
    week = windows[week_name]
    period = _period_hours(week_name, week, policy)
    used, resets = _effective(week, now, usable, period)
    if five_name:
        five_used, _ = _effective(windows[five_name], now, usable, None)
    else:
        five_used = 0.0
    hold = float(policy["hold_percent"])
    drain = float(policy["drain_hours"])
    band = float(policy["pace_band_points"])

    left = period if resets is None else max(0.0, min(period, (resets - now) / 3600.0))
    pace_line = line(left, policy, period)
    gap = None if used is None else pace_line - used

    if cooled or (used is not None and used >= 100) or (five_used is not None and five_used >= 100):
        state = "out"
    elif not usable or used is None or five_used is None:
        state = "blind"
    elif left <= drain and resets is not None:
        state = "drain"
    elif used >= hold:
        state = "hold"
    elif used < pace_line - band:
        state = "catch-up"
    elif used > pace_line + band:
        state = "ahead"
    else:
        state = "on-pace"

    return {
        "state": state,
        "used": used,
        "line": pace_line,
        "gap": gap,
        "hours_left": None if resets is None else left,
        "drain_starts_at": None if resets is None else resets - drain * 3600.0,
        "five_hour_used": five_used if five_name else None,
    }


def refusal(record):
    """Why no automatic work may go to this account whatever its pace, or None."""
    if record.get("extra_usage") is True:
        return "extra-usage"
    if record.get("automatic") is False:
        return "not-automatic"
    return None


def _r(value):
    return None if value is None else round(value, 2)


def _rounded(pool):
    return {key: (_r(value) if isinstance(value, float) else value) for key, value in pool.items()}


def evaluate(record, policy, now):
    """The record as `fleet quota show` prints it: the reading plus the state."""
    windows = record.get("windows") or {}
    usable = reading_usable(record.get("read_at"), record.get("used_since_read"), now, policy)
    account_cooled = (record.get("cooldown_until") or 0) > now
    family_cooldowns = record.get("family_cooldown_until") or {}

    pools = {}
    for key, (week_name, five_name) in pools_of(windows).items():
        cooled = account_cooled or (family_cooldowns.get(key) or 0) > now
        pools[key] = _pool(week_name, five_name, windows, now, usable, cooled, policy)

    # A limit error noted against a model's share (agent-arm does, with the family
    # the router named) has to hold that share even when the reading carries no
    # window for it: Claude Code lists a weekly share only for the models that
    # have their own, so a cooldown on `sonnet` would otherwise change nothing.
    # Only on a login with a reading, or the cooldown alone would make a login
    # nobody has read look out.
    if pools:
        for key, until in family_cooldowns.items():
            if key and key not in pools and (until or 0) > now:
                pools[key] = {"state": "out", "used": None, "line": None, "gap": None, "hours_left": None,
                              "drain_starts_at": None, "five_hour_used": None}

    # The account's own figures come from its base pool. agy has none (two
    # groups, no whole-account week), so it takes the group that is best placed.
    if "" in pools:
        primary_key = ""
    elif pools:
        primary_key = min(pools, key=lambda k: _sort_key(pools[k], k))
    else:
        primary_key = None

    if primary_key is None:
        primary = {"state": "out" if account_cooled else "blind", "used": None, "line": None,
                   "gap": None, "hours_left": None, "drain_starts_at": None, "five_hour_used": None}
    else:
        primary = pools[primary_key]

    view = {
        "tool": record.get("tool"),
        "account": record.get("account"),
        "automatic": record.get("automatic") is not False,
        "read_at": record.get("read_at"),
        "fresh": reading_fresh(record.get("read_at"), now, policy),
        "source": record.get("source"),
        "windows": windows,
        "refusal": refusal(record),
        "cooldown_until": record.get("cooldown_until"),
        "pool": primary_key if primary_key else None,
        "families": {key: _rounded(pool) for key, pool in pools.items() if key != ""},
    }
    view.update(_rounded(primary))
    return view


def _sort_key(pool, tiebreak=""):
    """Order inside one state: drain by soonest reset; the others by gap, the
    account furthest behind its line first, which for `ahead` is the smallest
    lead."""
    state = pool["state"]
    if state == "drain":
        spread = pool["hours_left"] if pool["hours_left"] is not None else 0.0
    else:
        spread = -(pool["gap"] if pool["gap"] is not None else 0.0)
    return (RANK[state], spread, tiebreak)


def _allows(pool, policy, delegated):
    if pool["state"] not in WORKABLE:
        return False
    if delegated and pool["state"] != "drain":
        if (pool.get("five_hour_used") or 0.0) >= policy["five_hour_delegate_cap_percent"]:
            return False
    return True


def order(views, policy, delegated=False, family=None):
    """The views that may take automatic work, best first.

    `family` asks about one model family (or agy group): the account must
    allow the work on its own pool and, when it has a base pool, on that too,
    and the family's pool decides where it sits."""
    keep = []
    for view in views:
        if view.get("refusal"):
            continue
        # Automatic work needs a reading newer than blind_after_minutes. The
        # idle-reading rule (reading_usable) is a guess about one Mac and stays
        # for a person's launch only.
        if delegated and not view.get("fresh"):
            continue
        shared = (view.get("families") or {}).get(family) if family else None
        if shared is not None:
            required = [shared] + ([view] if view.get("pool") is None else [])
            sorter = shared
        else:
            required = [view]
            sorter = view
        if not all(_allows(pool, policy, delegated) for pool in required):
            continue
        keep.append((_sort_key(sorter, "%s/%s" % (view["tool"], view["account"])), view))
    keep.sort(key=lambda pair: pair[0])
    return [view for _, view in keep]


def next_cooldown_minutes(previous_minutes, policy):
    """The first cooldown is the policy's first number; each further limit
    error doubles it up to the second."""
    start, cap = policy["cooldown_minutes"]
    if not previous_minutes:
        return start
    return min(cap, previous_minutes * 2)


# How far past its own wait a stored retry time may lie and still be believed.
BACKOFF_SLACK_SECONDS = 60


def backed_off_until(waiting, now):
    """When a login that timed out may next be asked, or None if it may be asked now.

    `waiting` is the record's `check_timeout`. A retry time further off than the
    wait it was written with came from a clock that was ahead: honouring it
    would leave the login off until that date."""
    if not isinstance(waiting, dict):
        return None
    until = waiting.get("retry_at") or 0
    if now < until <= now + (waiting.get("minutes") or 0) * 60 + BACKOFF_SLACK_SECONDS:
        return until
    return None


def cooldown_cleared(cooldown, record):
    """A cooldown ends for good when a reading taken after it expired exists.

    A cooldown stands in for a reading until one can be taken. Once a reading is
    newer than the cooldown's end it speaks for itself: a window still at its
    limit makes the pool `out` through the window (until its reset), and one that
    has reset is simply not at 100. The cooldown used to be kept while ANY window
    of the login sat at 100, whichever window it had been set for, so a cooldown
    for a model's share outlived it behind an unrelated full window."""
    read_at = record.get("read_at")
    if read_at is None or read_at < cooldown.get("until", 0):
        return False
    return bool(record.get("windows"))
