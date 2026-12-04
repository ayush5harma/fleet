#!/usr/bin/env bash
#
# The pace policy (scripts/lib/fleetlib/pace.py): pure functions, a pinned clock,
# no files. Each case builds a record as a dict and reads the state back.
#
#   bash test/fleet/pace.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# One account at a given hour of a 168-hour week. Defaults: a fresh reading of
# a login 90 hours from its reset (so its line is exactly 40), five-hour window
# at 0, nothing declared against it.
PRE='
from fleetlib import pace
POL = {"hold_percent": 80, "drain_hours": 12, "pace_band_points": 10, "five_hour_delegate_cap_percent": 85,
       "blind_after_minutes": 60, "cooldown_minutes": [15, 120], "week_hours": 168, "expired_unused_target_percent": 5}
NOW = 1796000000.0
H = 3600.0
def rec(used=40, left=90, five=0, read_ago=60, since=False, extra=None, auto=True, fam=None, name="a",
        tool="claude", cooldown=None, week_reset=None, read_at="default", five_left=3):
    w = {"week": {"used": used, "resets_at": NOW + left * H if week_reset is None else week_reset}}
    if five is not None:
        w["five_hour"] = {"used": five, "resets_at": NOW + five_left * H}
    for k, v in (fam or {}).items():
        w["week:" + k] = {"used": v, "resets_at": NOW + left * H}
    return {"tool": tool, "account": name, "automatic": auto, "source": "test",
            "read_at": NOW - read_ago if read_at == "default" else read_at,
            "windows": w, "used_since_read": since, "extra_usage": extra, "cooldown_until": cooldown}
def ev(**k): return pace.evaluate(rec(**k), POL, NOW)
def st(**k): return ev(**k)["state"]
def names(views): return " ".join(v["account"] for v in views)
'
py() { PYTHONPATH="$REPO/scripts/lib" python3 -c "$PRE
$1"; }

# --- the line --------------------------------------------------------------
is "line at the start of a week is 0" "$(py 'print(pace.line(168, POL))')" "0.0"
is "line 12 hours in (156 left)" "$(py 'print(round(pace.line(156, POL), 2))')" "6.15"
is "line at 90 hours left is 40" "$(py 'print(pace.line(90, POL))')" "40.0"
is "line at the drain boundary is hold" "$(py 'print(pace.line(12, POL))')" "80.0"
is "line 6 hours before the reset is 90" "$(py 'print(pace.line(6, POL))')" "90.0"
is "line at the reset is 100" "$(py 'print(pace.line(0, POL))')" "100.0"
is "line is clamped past the ends of the week" "$(py 'print(pace.line(500, POL), pace.line(-5, POL))')" "0.0 100.0"
is "a month window uses its own length" "$(py 'print(pace.line(360, POL, 720) < pace.line(90, POL, 720))')" "True"
is "the view carries the line and gap" "$(py 'v = ev(used=25); print(v["line"], v["gap"], v["hours_left"])')" "40.0 15.0 90.0"
is "drain_starts_at is drain_hours before the reset" "$(py 'print(int(ev()["drain_starts_at"] - NOW))')" "$(( (90 - 12) * 3600 ))"

# --- the seven states ------------------------------------------------------
is "state out: used 100" "$(py 'print(st(used=100))')" "out"
is "state out: inside a cooldown" "$(py 'print(st(cooldown=NOW + 600))')" "out"
is "a cooldown that ended no longer holds" "$(py 'print(st(cooldown=NOW - 1))')" "on-pace"
is "state out: five-hour window at 100" "$(py 'print(st(five=100))')" "out"
is "state blind: no reading at all" "$(py 'print(st(read_at=None))')" "blind"
is "state blind: a stale reading and a session since" "$(py 'print(st(read_ago=3 * 3600, since=True))')" "blind"
is "state drain: 10 hours left" "$(py 'print(st(left=10, used=70))')" "drain"
is "state drain at exactly drain_hours" "$(py 'print(st(left=12, used=70))')" "drain"
is "state hold: 85 percent with a week to go" "$(py 'print(st(used=85))')" "hold"
is "hold begins at hold_percent" "$(py 'print(st(used=80, left=40))')" "hold"
is "state catch-up: 20 against a line of 40" "$(py 'print(st(used=20))')" "catch-up"
is "state ahead: 60 against a line of 40" "$(py 'print(st(used=60))')" "ahead"
is "state on-pace: on the line" "$(py 'print(st(used=40))')" "on-pace"
is "the band is inclusive below" "$(py 'print(st(used=30), st(used=29.9))')" "on-pace catch-up"
is "the band is inclusive above" "$(py 'print(st(used=50), st(used=50.1))')" "on-pace ahead"
is "a week with an unknown reset is on-pace at 0" "$(py 'r = rec(used=0); r["windows"]["week"]["resets_at"] = None; v = pace.evaluate(r, POL, NOW); print(v["state"], v["hours_left"], v["drain_starts_at"])')" "on-pace None None"

# --- precedence: first match wins -----------------------------------------
is "out beats blind" "$(py 'print(st(cooldown=NOW + 600, read_ago=3 * 3600, since=True))')" "out"
is "out from a stale reading holds until its reset" "$(py 'print(st(used=100, read_ago=3 * 3600, since=True))')" "out"
is "blind beats drain" "$(py 'print(st(left=10, read_ago=3 * 3600, since=True))')" "blind"
is "drain lifts the hold" "$(py 'print(st(left=6, used=95))')" "drain"
is "hold beats catch-up and ahead" "$(py 'print(st(used=90, left=30))')" "hold"

# --- the idle-reading rule, both directions --------------------------------
is "stale and idle: still usable" "$(py 'print(st(read_ago=3 * 3600, since=False, used=40))')" "on-pace"
is "stale and used since: blind" "$(py 'print(st(read_ago=3 * 3600, since=True, used=40))')" "blind"
is "fresh and used since: still usable" "$(py 'print(st(read_ago=600, since=True, used=40))')" "on-pace"
is "the freshness bound is blind_after_minutes" "$(py 'print(st(read_ago=3600, since=True), st(read_ago=3601, since=True))')" "on-pace blind"

# --- automatic work needs a fresh reading -----------------------------------
# The idle rule above is a guess about this Mac: the login may have been used on
# the other Mac or the phone. It orders a person's launch and nothing else.
is "fresh means newer than blind_after_minutes, inclusive; no reading is not fresh" "$(py 'print(ev(read_ago=3600)["fresh"], ev(read_ago=3601)["fresh"], ev(read_at=None)["fresh"])')" "True False False"
is "a stale idle login: on its line for a person, in the order for work a person starts" "$(py '
v = pace.evaluate(rec(name="old", read_ago=3 * 3600, since=False), POL, NOW)
print(v["state"], names(pace.order([v], POL)))')" "on-pace old"
is "...and out of the order for delegated work" "$(py '
v = pace.evaluate(rec(name="old", read_ago=3 * 3600, since=False), POL, NOW)
print(repr(names(pace.order([v], POL, delegated=True))))')" "''"
is "...in drain too: drain does not excuse an old reading" "$(py '
v = pace.evaluate(rec(name="old", left=6, used=70, read_ago=3 * 3600, since=False), POL, NOW)
print(v["state"], repr(names(pace.order([v], POL, delegated=True))), names(pace.order([v], POL)))')" "drain '' old"
is "...and for a family's own order" "$(py '
v = pace.evaluate(rec(name="old", fam={"fable": 10}, read_ago=3 * 3600, since=False), POL, NOW)
print(repr(names(pace.order([v], POL, delegated=True, family="fable"))), names(pace.order([v], POL, family="fable")))')" "'' old"
is "a fresh reading is in both" "$(py '
v = pace.evaluate(rec(name="new", read_ago=600), POL, NOW)
print(names(pace.order([v], POL, delegated=True)), names(pace.order([v], POL)))')" "new new"

# --- a passed resets_at is a new week -------------------------------------
is "a passed reset on an idle stale reading: new week, used 0" "$(py '
v = ev(used=95, read_ago=3 * 3600, since=False, week_reset=NOW - 3600)
print(v["state"], v["used"], round(v["hours_left"], 1))')" "on-pace 0.0 167.0"
is "a passed reset does not leave a full account out" "$(py 'print(st(used=100, read_ago=3 * 3600, week_reset=NOW - 60))')" "on-pace"
is "a passed reset cannot be trusted once a session ran since" "$(py 'print(st(used=10, read_ago=3 * 3600, since=True, week_reset=NOW - 3600))')" "blind"
is "a passed reset is rolled forward by whole weeks" "$(py 'v = ev(read_ago=3 * 3600, week_reset=NOW - 8 * 24 * 3600); print(round(v["hours_left"], 1))')" "144.0"
is "a passed five-hour reset frees the five-hour window" "$(py 'print(st(five=100, five_left=-1, read_ago=3 * 3600))')" "on-pace"

# --- the five-hour rule for delegated work --------------------------------
is "delegated work stops at the cap" "$(py '
a = pace.evaluate(rec(name="lo", five=84), POL, NOW); b = pace.evaluate(rec(name="eq", five=85), POL, NOW)
print(names(pace.order([a, b], POL, delegated=True)), "|", names(pace.order([a, b], POL)))')" "lo | eq lo"
is "the cap is lifted in drain" "$(py '
d = pace.evaluate(rec(name="d", left=6, used=70, five=90), POL, NOW)
print(names(pace.order([d], POL, delegated=True)), "|", d["state"])')" "d | drain"
is "a full five-hour window is out even in drain" "$(py '
d = pace.evaluate(rec(name="d", left=6, used=70, five=100), POL, NOW)
print(repr(names(pace.order([d], POL, delegated=True))), d["state"])')" "'' out"

# --- the order with accounts in every state --------------------------------
ORDER='
v = [
  rec(name="ahead-big", used=55), rec(name="ahead-small", used=51),
  rec(name="pace-flat", used=40), rec(name="pace-behind", used=35),
  rec(name="catch-small", used=20), rec(name="catch-big", used=10),
  rec(name="drain-late", left=10, used=70), rec(name="drain-soon", left=4, used=70),
  rec(name="hold", used=85), rec(name="out", used=100),
  rec(name="blind", read_at=None), rec(name="manual", auto=False), rec(name="paid", extra=True),
]
views = [pace.evaluate(r, POL, NOW) for r in v]
'
is "every state in one order" "$(py "$ORDER"'print(names(pace.order(views, POL)))')" \
  "drain-soon drain-late catch-big catch-small pace-behind pace-flat ahead-small ahead-big"
is "the states of those accounts" "$(py "$ORDER"'print(" ".join(x["state"] for x in views))')" \
  "ahead ahead on-pace on-pace catch-up catch-up drain drain hold out blind on-pace on-pace"
is "order is stable when two accounts tie" "$(py '
a = pace.evaluate(rec(name="b"), POL, NOW); b = pace.evaluate(rec(name="a", tool="agy"), POL, NOW)
print(names(pace.order([a, b], POL)))')" "a b"

# --- a family share --------------------------------------------------------
FAM='
f = pace.evaluate(rec(name="f", used=50, fam={"fable": 80}), POL, NOW)
g = pace.evaluate(rec(name="g", used=50, fam={"fable": 20}), POL, NOW)
'
is "the account is on-pace while its Fable share is in hold" "$(py "$FAM"'print(f["state"], f["families"]["fable"]["state"])')" "on-pace hold"
is "a family at 80 percent keeps work for that family away" "$(py "$FAM"'print(names(pace.order([f, g], POL, family="fable")))')" "g"
is "without a family the account still takes work" "$(py "$FAM"'print(names(pace.order([f, g], POL)))')" "f g"
is "another family is not held by Fable's share" "$(py "$FAM"'print(names(pace.order([f, g], POL, family="opus")))')" "f g"
is "a family has its own line and state" "$(py "$FAM"'print(g["families"]["fable"]["state"], g["families"]["fable"]["line"])')" "catch-up 40.0"
is "the family's pool decides the order" "$(py '
x = pace.evaluate(rec(name="x", used=40, fam={"fable": 5}), POL, NOW)
y = pace.evaluate(rec(name="y", used=30, fam={"fable": 35}), POL, NOW)
print(names(pace.order([y, x], POL, family="fable")), "|", names(pace.order([y, x], POL)))')" "x y | y x"
is "a family inherits the account five-hour window" "$(py 'print(st(fam={"fable": 10}, five=100), pace.evaluate(rec(fam={"fable": 10}, five=100), POL, NOW)["families"]["fable"]["state"])')" "out out"
is "an agy group is a pool with its own five-hour window" "$(py '
w = {"week:gemini": {"used": 0, "resets_at": NOW + 90 * H}, "five_hour:gemini": {"used": 100, "resets_at": NOW + H},
     "week:third-party": {"used": 0, "resets_at": None}, "five_hour:third-party": {"used": 0, "resets_at": None}}
r = {"tool": "agy", "account": "s", "automatic": True, "read_at": NOW - 5, "source": "t", "windows": w}
v = pace.evaluate(r, POL, NOW)
print(v["families"]["gemini"]["state"], v["families"]["third-party"]["state"], v["state"], v["pool"],
      names(pace.order([v], POL, family="gemini")) or "none", names(pace.order([v], POL, family="third-party")))')" \
  "out on-pace on-pace third-party none s"
is "a codex month window is read as a base pool" "$(py '
r = {"tool": "codex", "account": "d", "automatic": True, "read_at": NOW - 5, "source": "t",
     "windows": {"month": {"used": 35, "resets_at": NOW + 360 * H, "hours": 720}}}
v = pace.evaluate(r, POL, NOW); print(v["state"], v["pool"], v["line"])')" "on-pace None 40.68"

# --- the two refusals ------------------------------------------------------
is "extra usage enabled: no automatic work, state still shown" "$(py '
v = ev(extra=True); print(v["refusal"], v["state"], repr(names(pace.order([v], POL))))')" "extra-usage on-pace ''"
is "extra usage disabled is not a refusal" "$(py 'print(ev(extra=False)["refusal"])')" "None"
is "automatic false: no automatic work, state still shown" "$(py '
v = ev(auto=False); print(v["refusal"], v["state"], v["automatic"], repr(names(pace.order([v], POL))))')" "not-automatic on-pace False ''"

# --- the cooldown ----------------------------------------------------------
is "the cooldown starts at 15 minutes and doubles to 2 hours" "$(py '
m = None; seen = []
for _ in range(6):
    m = pace.next_cooldown_minutes(m, POL); seen.append(m)
print(seen)')" "[15, 30, 60, 120, 120, 120]"
is "a family cooldown holds that pool only" "$(py '
r = rec(fam={"fable": 10}); r["family_cooldown_until"] = {"fable": NOW + 60}
v = pace.evaluate(r, POL, NOW); print(v["state"], v["families"]["fable"]["state"])')" "on-pace out"
is "a cooldown on a share the reading has no window for still holds that share, and only it" "$(py '
r = rec(); r["family_cooldown_until"] = {"sonnet": NOW + 60}
v = pace.evaluate(r, POL, NOW)
w = rec(name="b"); x = pace.evaluate(w, POL, NOW)
print(v["state"], v["families"]["sonnet"]["state"], names(pace.order([v], POL, family="sonnet")) or "none", names(pace.order([v], POL)), names(pace.order([v, x], POL, family="sonnet")))')" "on-pace out none a b"
is "...and one that ended holds nothing" "$(py '
r = rec(); r["family_cooldown_until"] = {"sonnet": NOW - 1}
print(sorted(pace.evaluate(r, POL, NOW)["families"]))')" "[]"
is "...and a login nobody has read is not made to look out by one" "$(py '
r = rec(read_at=None); r["windows"] = {}; r["family_cooldown_until"] = {"sonnet": NOW + 60}
v = pace.evaluate(r, POL, NOW); print(v["state"], v["families"])')" "blind {}"
is "a reading taken after the cooldown ended clears it, one taken before does not, nor does no reading" "$(py '
cd = {"until": NOW - 100}
print(pace.cooldown_cleared(cd, rec(read_at=NOW - 50)), pace.cooldown_cleared(cd, rec(read_at=NOW - 200)),
      pace.cooldown_cleared(cd, rec(read_at=None)))')" "True False False"
# The cooldown stood in for a reading. A window still at 100 in the new reading makes the
# pool out through the window itself, so the cooldown is not needed to say so; it used to
# stay, whichever window it had been set for, until EVERY window of the login was under 100.
is "a reading with a window at its limit still clears it: the window says out by itself" "$(py '
cd = {"until": NOW - 100}
r = rec(read_at=NOW - 50, used=100)
print(pace.cooldown_cleared(cd, r), pace.evaluate(r, POL, NOW)["state"])')" "True out"
is "...and an unrelated full window does not keep a cooldown set for one model's share" "$(py '
cd = {"until": NOW - 100}
r = rec(read_at=NOW - 50, fam={"fable": 10, "opus": 100})
print(pace.cooldown_cleared(cd, r))')" "True"
is "a reading with no windows clears nothing" "$(py '
r = rec(read_at=NOW - 50); r["windows"] = {}
print(pace.cooldown_cleared({"until": NOW - 100}, r))')" "False"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
