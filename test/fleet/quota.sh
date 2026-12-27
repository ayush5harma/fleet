#!/usr/bin/env bash
#
# fleet quota and fleet report, against a scratch world: fixture login files, a
# stub agy on PATH that records every call, a stub for the keychain probe and a
# pinned clock. Offline; nothing under the owner's home, no real agy, no real
# keychain.
#
#   bash test/fleet/quota.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR=""
NOW=1796040000
export FLEET_NOW="$NOW"
export FLEET_SECURITY_BIN="$W/bin/security"
# agy is started only through agy-profile, for an automatic account that passes `check`.
export FLEET_AGY_PROFILE_BIN="$W/bin/agy-profile"
# The collector asks each Claude login for a fresh reading through `claude -p
# "/usage"`. This stub stands in for it and is the only claude any case can reach.
export FLEET_CLAUDE_BIN="$W/bin/claude-usage"
export PATH="$W/bin:$PATH"
mkdir -p "$HOME" "$W/bin" "$W/config"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
fleet() { python3 "$FLEET" "$@"; }
py()  { PYTHONPATH="$REPO/scripts/lib" python3 -c "$1"; }
# Evaluate an expression over the stored reading (d) or over `quota show --json` (v, keyed tool/account).
q() { python3 -c "import json; d = {a['tool'] + '/' + a['account']: a for a in json.load(open('$W/cache/quota.json'))['accounts']}; $1"; }
v() { fleet quota show --json | python3 -c "import json, sys; v = {a['tool'] + '/' + a['account']: a for a in json.load(sys.stdin)['accounts']}; $1"; }
touchm() { python3 -c "import os, sys; os.utime(sys.argv[1], (float(sys.argv[2]), float(sys.argv[2])))" "$1" "$2"; }

# --- the world -----------------------------------------------------------
cat > "$W/config/accounts.json" <<'EOF'
{"claude": [{"name": "personal", "config_dir": "~/.claude-personal", "alias": "claude-personal", "automatic": true},
            {"name": "extended", "config_dir": "~/.claude", "alias": "claude-extended", "automatic": true}],
 "agy":    [{"name": "primary", "home": null, "alias": "agy-primary", "automatic": false},
            {"name": "secondary", "home": "~/.agy-profiles/secondary", "alias": "agy-secondary", "automatic": true}],
 "codex":  [{"name": "default", "automatic": true}]}
EOF

# The personal login: fresh cache, ISO times with microseconds and an offset,
# a Fable share, extra usage off. A real file is megabytes; the junk stands in.
fix_personal() {
  python3 - "$1" <<'EOF'
import datetime, json, os, sys
now = 1796040000
iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.566382+00:00")
os.makedirs(os.path.expanduser("~/.claude-personal/sessions"), exist_ok=True)
json.dump({"projects": {"/x": {"history": ["a" * 1000] * 20}}, "oauthAccount": {"emailAddress": "nobody@example.test"},
           "cachedUsageUtilization": {"fetchedAtMs": int(sys.argv[1]) * 1000, "utilization": {
    "five_hour": {"utilization": 24, "resets_at": iso(now + 5400)},
    "seven_day": {"utilization": 24, "resets_at": iso(now + 90 * 3600)},
    "extra_usage": {"is_enabled": False},
    "limits": [{"kind": "session", "percent": 24, "scope": None},
               {"kind": "weekly_all", "percent": 24, "scope": None},
               {"kind": "weekly_scoped", "percent": 13, "resets_at": iso(now + 90 * 3600),
                "scope": {"model": {"id": None, "display_name": "Fable"}, "surface": None}}]}}},
          open(os.path.expanduser("~/.claude-personal/.claude.json"), "w"))
EOF
}
fix_personal $((NOW - 600))

# The extended login keeps its file at ~/.claude.json (CLAUDE_CONFIG_DIR unset),
# 5 hours old, epoch numbers instead of ISO text, five-hour window already past
# its reset, extra usage on. ~/.claude/.claude.json is the empty leftover.
python3 - <<'EOF'
import json, os
now = 1796040000
os.makedirs(os.path.expanduser("~/.claude/sessions"), exist_ok=True)
json.dump({"numStartups": 3}, open(os.path.expanduser("~/.claude/.claude.json"), "w"))
json.dump({"cachedUsageUtilization": {"fetchedAtMs": (now - 5 * 3600) * 1000, "utilization": {
    "five_hour": {"utilization": 100, "resets_at": now - 4 * 3600},
    "seven_day": {"utilization": 62, "resets_at": (now + 60 * 3600) * 1000},
    "extra_usage": {"is_enabled": True}, "limits": []}}}, open(os.path.expanduser("~/.claude.json"), "w"))
EOF
touchm "$HOME/.claude/sessions" $((NOW - 6 * 3600))

mkdir -p "$HOME/.cache/usage-meter"
python3 - <<'EOF'
import json, os
now = 1796040000
json.dump({"v": 3, "fetched_at": now - 120.5, "data": {"plan": "free", "usage": {"ordinaryUsageAllowed": True, "rateLimits": {
    "primary": {"usedPercent": 10, "windowDurationMins": 43200, "resetsAt": now + 360 * 3600}, "secondary": None}}}},
    open(os.path.expanduser("~/.cache/usage-meter/codex-usage.json"), "w"))
EOF

# agy: the rows are the ones a real `agy -p "/usage"` printed on 2026-11-30.
cat > "$W/bin/agy" <<EOF
#!/bin/bash
printf 'HOME=%s ARGS=%s\n' "\$HOME" "\$*" >> "$W/agy.calls"
if [ -f "$W/agy-garbage" ]; then echo "Opening browser to sign in..."; exit 0; fi
[ -f "$W/agy-slow" ] && exit 124
printf 'Gemini Models\tWeekly Limit Remaining\t100%%\t2026-12-06T23:12:48Z\n'
printf 'Gemini Models\tFive Hour Limit Remaining\t100%%\t2026-11-30T16:17:40Z\n'
printf 'Claude and GPT models\tWeekly Limit Remaining\t100%%\t1970-01-01T00:00:00Z\n'
printf 'Claude and GPT models\tFive Hour Limit Remaining\t100%%\t1970-01-01T00:00:00Z\n'
EOF
cat > "$W/bin/security" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$W/security.calls"
[ -f "$W/security-slow" ] && exit 124
[ -f "$W/signed-in" ]
EOF
# claude-usage records how it was called and, like the real command (measured
# 2026-11-30: num_turns 0, total_cost_usd 0, no model), rewrites
# cachedUsageUtilization in the login's own global config file: with
# CLAUDE_CONFIG_DIR set that is <dir>/.claude.json, unset it is ~/.claude.json.
# $W/refresh.fail makes it exit 1; $W/refresh.hang makes it outlast any bound.
cat > "$W/bin/claude-usage" <<EOF
#!/bin/bash
printf 'ARGV=%s CFG=%s SKIP=%s\n' "\$*" "\${CLAUDE_CONFIG_DIR-UNSET}" "\${CLAUDE_ARCHIVE_SKIP-UNSET}" >> "$W/refresh.calls"
[ -e "$W/refresh.hang" ] && exec sleep 30
[ -e "$W/refresh.fail" ] && exit 1
file="\${CLAUDE_CONFIG_DIR:-\$HOME}/.claude.json"
python3 - "\$file" <<'PY'
import json, os, sys
now = int(os.environ["FLEET_NOW"])
try:
    doc = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    doc = {}
doc["cachedUsageUtilization"] = {"fetchedAtMs": now * 1000, "utilization": {
    "five_hour": {"utilization": 10, "resets_at": now + 3 * 3600},
    "seven_day": {"utilization": 30, "resets_at": now + 90 * 3600},
    "extra_usage": {"is_enabled": False}, "limits": []}}
os.makedirs(os.path.dirname(sys.argv[1]), exist_ok=True)
json.dump(doc, open(sys.argv[1], "w"))
PY
echo '{"type":"result","num_turns":0,"total_cost_usd":0}'
EOF
# The stub agy-profile: `check NAME --json` answers ok unless $W/check-refuse.NAME holds
# a reason (after a colon, the account it is shared with); `run NAME -- ARGS` starts the
# stub agy with HOME set to the account's declared home, as the real one does. Both are
# recorded in $W/profile.calls.
cat > "$W/bin/agy-profile" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$W/profile.calls"
case "\$1" in
  check)
    [ -e "$W/check-hang" ] && exec sleep 30
    # What agy-profile says when one of its own bounds ran out.
    if [ -e "$W/check-slow.\$2" ]; then printf '{"name":"%s","ok":false,"reason":"timed-out","shared_with":null}\n' "\$2"; exit 124; fi
    r=""; [ -s "$W/check-refuse.\$2" ] && r=\$(head -1 "$W/check-refuse.\$2")
    if [ -z "\$r" ]; then printf '{"name":"%s","ok":true,"reason":null,"shared_with":null}\n' "\$2"; exit 0; fi
    case "\$r" in *:*) o="\"\${r#*:}\""; r="\${r%%:*}" ;; *) o=null ;; esac
    printf '{"name":"%s","ok":false,"reason":"%s","shared_with":%s}\n' "\$2" "\$r" "\$o"; exit 1 ;;
  run)
    n="\$2"; shift 2; [ "\${1:-}" = "--" ] && shift
    [ -e "$W/run-slow" ] && exit 75
    h=\$(jq -r --arg n "\$n" '[.agy[]? | select(.name == \$n)][0].home // empty' "\$FLEET_CONFIG_DIR/accounts.json")
    case "\$h" in "~/"*) h="\$HOME/\${h#\~/}" ;; esac
    [ -n "\$h" ] && HOME="\$h"; export HOME
    exec "$W/bin/agy" "\$@" ;;
esac
EOF
chmod +x "$W/bin/agy" "$W/bin/security" "$W/bin/claude-usage" "$W/bin/agy-profile"
: > "$W/refresh.fail"   # refreshing fails unless a case removes this: the readings below are the fixtures'

# --- collect: signed out everywhere, agy must not be called ---------------
fleet quota collect > "$W/collect.out"; is "collect succeeds" "$?" "0"
[ ! -s "$W/agy.calls" ] && ok "a signed-out profile and a by-hand primary do not invoke agy" || bad "a signed-out profile and a by-hand primary do not invoke agy"
[ ! -s "$W/profile.calls" ] && ok "agy-profile is not started for a signed-out profile (the cheap test comes first), nor for the by-hand primary" || bad "agy-profile was started: $(cat "$W/profile.calls")"
is "only the login whose reading is older than 30 minutes is refreshed, with CLAUDE_CONFIG_DIR unset for the extended one" "$(sed -n 's/.* \(CFG=.*\)$/\1/p' "$W/refresh.calls")" "CFG=UNSET SKIP=1"
is "exactly one login was refreshed, the extended one" "$(wc -l < "$W/refresh.calls" | tr -d ' ')" '1'
is "...with its whole argument list" "$(sed -n 's/^ARGV=\(.*\) CFG=.*/\1/p' "$W/refresh.calls")" '-p /usage --output-format json --strict-mcp-config --mcp-config {"mcpServers":{}} --no-session-persistence'
case "$(grep '^claude/extended' "$W/collect.out")" in *"refresh failed (exit 1)"*) ok "a failed refresh is said on the collect line and the old reading kept" ;; *) bad "refresh failure not reported ($(grep '^claude/extended' "$W/collect.out"))" ;; esac
is "the by-hand primary's keychain item is not even asked about (nothing may start it)" "$(cat "$W/security.calls" 2>/dev/null)" ""
is "five accounts are recorded" "$(q 'print(len(d))')" "5"
is "the by-hand primary has no reading and says why" "$(q 'print(d["agy/primary"]["read_at"], d["agy/primary"]["error"], d["agy/primary"]["windows"])')" "None by hand only; agy is never started for this account automatically {}"
is "its collect line reads sensibly: no reading, and the reason" "$(grep '^agy/primary' "$W/collect.out")" "agy/primary: no reading (by hand only; agy is never started for this account automatically)"
is "a signed-out profile (no token file) is not called either" "$(q 'print(d["agy/secondary"]["error"])')" "signed out; agy was not called"

# --- the Claude reading ---------------------------------------------------
is "personal: five-hour used and ISO reset with microseconds" "$(q 'w = d["claude/personal"]["windows"]; print(w["five_hour"]["used"], int(w["five_hour"]["resets_at"]) - '"$NOW"')')" "24.0 5400"
is "personal: week used and reset" "$(q 'w = d["claude/personal"]["windows"]; print(w["week"]["used"], int(w["week"]["resets_at"]) - '"$NOW"')')" "24.0 324000"
is "personal: the Fable share is its own window" "$(q 'print(d["claude/personal"]["windows"]["week:fable"]["used"])')" "13.0"
is "personal: read_at is the cache's fetchedAtMs" "$(q 'print(int(d["claude/personal"]["read_at"]) - '"$NOW"')')" "-600"
is "personal: extra usage off" "$(q 'print(d["claude/personal"]["extra_usage"])')" "False"
is "extended: read from ~/.claude.json, not the ~/.claude leftover" "$(q 'print(d["claude/extended"]["windows"]["week"]["used"])')" "62.0"
is "extended: epoch seconds and epoch milliseconds both parse" "$(q 'w = d["claude/extended"]["windows"]; print(int(w["five_hour"]["resets_at"]) - '"$NOW"', int(w["week"]["resets_at"]) - '"$NOW"')')" "-14400 216000"
is "extended: extra usage on" "$(q 'print(d["claude/extended"]["extra_usage"])')" "True"
is "the other keys of the login file are not copied" "$(grep -c 'nobody@example.test\|history' "$W/cache/quota.json")" "0"
is "quota.json carries each login's state and hours to the reset, which the status line reads" "$(q 'print(d["claude/personal"]["state"], round(d["claude/personal"]["hours_left"], 1))')" "catch-up 90.0"
is "...judged at the collect, from the reading it just took (the extended login's full 5-hour window has reset since, so it is not out)" "$(q 'print(d["claude/extended"]["state"], d["agy/primary"]["state"])')" "on-pace blind"
is "the cache file is private" "$(stat -f '%Lp' "$W/cache/quota.json" 2>/dev/null || stat -c '%a' "$W/cache/quota.json")" "600"

# --- the Codex reading ----------------------------------------------------
is "codex: the 30-day window is month, with its length" "$(q 'w = d["codex/default"]["windows"]; print(list(w), w["month"]["used"], w["month"]["hours"])')" "['month'] 10.0 720.0"
is "codex: read_at is the meter's fetched_at" "$(q 'print(d["codex/default"]["read_at"] - '"$NOW"')')" "-120.5"
is "codex with no reading file is recorded with none" "$(mv "$HOME/.cache/usage-meter/codex-usage.json" "$W/codex.keep"; fleet quota collect >/dev/null; q 'print(d["codex/default"]["read_at"], d["codex/default"]["windows"])'; mv "$W/codex.keep" "$HOME/.cache/usage-meter/codex-usage.json")" "None {}"

# --- history ---------------------------------------------------------------
is "one history line per account per collect" "$(wc -l < "$W/state/quota-history.jsonl" | tr -d ' ')" "10"
is "a history line carries the reading and the time" "$(python3 -c "
import json
l = [json.loads(x) for x in open('$W/state/quota-history.jsonl')][0]
print(int(l['at']), l['tool'], l['account'], sorted(l['windows']))")" "$NOW claude personal ['five_hour', 'week', 'week:fable']"

# --- agy: only through agy-profile, never for a by-hand account -------------
# The owner's rule is "all except the primary account, keep that manual". The first real
# switch (2026-11-30) showed the collector reading the primary because it asked only
# whether the account was signed in.
touch "$W/signed-in"
fleet quota collect >/dev/null
[ ! -s "$W/agy.calls" ] && ok "a signed-in by-hand primary (its keychain item is there) is not called" || bad "agy was called: $(cat "$W/agy.calls")"
[ ! -s "$W/profile.calls" ] && ok "... and agy-profile is not started for it either" || bad "agy-profile was started: $(cat "$W/profile.calls")"
is "... it carries no reading, and says it is by hand only" "$(q 'a = d["agy/primary"]; print(a["read_at"], a["windows"], a["error"])')" "None {} by hand only; agy is never started for this account automatically"
is "... and its state is blind" "$(q 'print(d["agy/primary"]["state"])')" "blind"
is "show: its line says no reading and the refusal" "$(fleet quota show | grep '^agy  *primary')" "agy    primary    blind     used -    line -    left -        read -  [not-automatic]"
mkdir -p "$HOME/.agy-profiles/secondary/.gemini/antigravity-cli"
: > "$HOME/.agy-profiles/secondary/.gemini/antigravity-cli/antigravity-oauth-token"
fleet quota collect >/dev/null
is "a signed-in automatic profile is checked, then read through agy-profile run" "$(cat "$W/profile.calls")" "check secondary --json
run secondary -- -p /usage --print-timeout 60s"
is "... agy ran once, in print mode, with HOME set to the profile" "$(cat "$W/agy.calls")" "HOME=$HOME/.agy-profiles/secondary ARGS=-p /usage --print-timeout 60s"
is "the real home was never started" "$(grep -c "^HOME=$HOME ARGS" "$W/agy.calls")" "0"
is "the profile's windows are the four groups" "$(q 'print(sorted(d["agy/secondary"]["windows"]))')" "['five_hour:gemini', 'five_hour:third-party', 'week:gemini', 'week:third-party']"
is "used is 100 minus remaining" "$(q 'print(d["agy/secondary"]["windows"]["week:gemini"]["used"])')" "0.0"
is "the weekly reset is read as UTC" "$(q 'print(d["agy/secondary"]["windows"]["week:gemini"]["resets_at"])')" "$(python3 -c 'import datetime; print(datetime.datetime(2026,12,6,23,12,48,tzinfo=datetime.timezone.utc).timestamp())')"
is "a 1970 time means no window yet: reset unknown" "$(q 'w = d["agy/secondary"]["windows"]; print(w["week:third-party"]["resets_at"], w["five_hour:third-party"]["resets_at"], w["week:third-party"]["used"])')" "None None 0.0"
is "the token file is only tested, never opened" "$(python3 -c "
import re
src = open('$REPO/scripts/lib/fleetlib/cmd_quota.py').read()
print('antigravity-oauth-token' in src and not re.search(r'open\([^)]*oauth', src))")" "True"
is "unreadable agy output keeps the last reading and says so" "$(
  touch "$W/agy-garbage"; fleet quota collect >/dev/null; rm -f "$W/agy-garbage"
  q 'a = d["agy/secondary"]; print(sorted(a["windows"]) == ["five_hour:gemini", "five_hour:third-party", "week:gemini", "week:third-party"], "unreadable" in a["error"])')" "True True"
fleet quota collect >/dev/null

# A refused check: agy is not called and the old reading is not carried over, because
# a reading taken on another account's sign-in is not this account's.
: > "$W/agy.calls"; : > "$W/profile.calls"
echo "identity-shared:primary" > "$W/check-refuse.secondary"
fleet quota collect > "$W/collect.out"
is "an automatic profile whose check is refused is not called" "$(cat "$W/agy.calls")" ""
is "... only the check was asked" "$(cat "$W/profile.calls")" "check secondary --json"
is "... it carries no old reading" "$(q 'a = d["agy/secondary"]; print(a["read_at"], a["windows"])')" "None {}"
is "... and the error names the reason and the other account" "$(q 'print(d["agy/secondary"]["error"])')" "agy-profile check refused (identity-shared with primary); agy was not called"
is "... which the collect line carries" "$(grep '^agy/secondary' "$W/collect.out")" "agy/secondary: no reading (agy-profile check refused (identity-shared with primary); agy was not called)"
is "... and it is blind, so no automatic work goes to it" "$(fleet quota order --role implement --delegated | python3 -c "import json, sys; print('agy/secondary' in ['%s/%s' % (a['tool'], a['account']) for a in json.load(sys.stdin)['accounts']])")" "False"
echo "identity-mismatch" > "$W/check-refuse.secondary"
fleet quota collect >/dev/null
is "a reason without another account reads on its own" "$(q 'print(d["agy/secondary"]["error"])')" "agy-profile check refused (identity-mismatch); agy was not called"
rm -f "$W/check-refuse.secondary"
: > "$W/agy.calls"; : > "$W/profile.calls"
fleet quota collect >/dev/null
is "once the check passes again the account is read" "$(q 'print(len(d["agy/secondary"]["windows"]), d["agy/secondary"].get("error"))')" "4 None"
# A check that gives no answer at all (a crash, garbage) is a refusal too.
printf '#!/bin/bash\necho garbage\nexit 3\n' > "$W/bin/agy-profile.garbage"; chmod +x "$W/bin/agy-profile.garbage"
: > "$W/agy.calls"
FLEET_AGY_PROFILE_BIN="$W/bin/agy-profile.garbage" fleet quota collect >/dev/null
is "an agy-profile that answers nothing readable is a refusal, and agy is not called" "$(cat "$W/agy.calls")|$(q 'print(d["agy/secondary"]["error"])')" "|agy-profile check refused (no answer, exit 3); agy was not called"
# No agy-profile to be found: agy is not started without it.
FLEET_AGY_PROFILE_BIN="$W/bin/none" fleet quota collect >/dev/null
is "with no agy-profile to be found, agy is not called" "$(cat "$W/agy.calls")|$(q 'print(d["agy/secondary"]["error"], d["agy/secondary"]["read_at"])')" "|agy-profile not found; agy was not called None"
rm -f "$W/bin/agy-profile.garbage"
fleet quota collect >/dev/null

# The finder, in the order the task states: the seam, PATH, ~/.local/bin, the script beside the package.
fnd() { env "$@" PYTHONPATH="$REPO/scripts/lib" python3 -c 'from fleetlib import cmd_quota as c; print(c.agy_profile_argv())'; }
mkdir -p "$W/emptybin" "$HOME/.local/bin"
is "finder: FLEET_AGY_PROFILE_BIN first" "$(fnd FLEET_AGY_PROFILE_BIN="$W/bin/agy-profile")" "['$W/bin/agy-profile']"
is "finder: a seam that is not executable finds nothing (it is never guessed past)" "$(fnd FLEET_AGY_PROFILE_BIN="$W/bin/none")" "None"
is "finder: else agy-profile on PATH" "$(fnd -u FLEET_AGY_PROFILE_BIN PATH="$W/bin:/usr/bin:/bin")" "['$W/bin/agy-profile']"
printf '#!/bin/sh\nexit 0\n' > "$HOME/.local/bin/agy-profile"; chmod +x "$HOME/.local/bin/agy-profile"
is "finder: else ~/.local/bin/agy-profile (a launchd job may not have it on PATH)" "$(fnd -u FLEET_AGY_PROFILE_BIN PATH="$W/emptybin:/usr/bin:/bin")" "['$HOME/.local/bin/agy-profile']"
rm -f "$HOME/.local/bin/agy-profile"
is "finder: else scripts/agy-profile.sh beside the package, run with bash" "$(fnd -u FLEET_AGY_PROFILE_BIN PATH="$W/emptybin:/usr/bin:/bin")" "['/bin/bash', '$REPO/scripts/agy-profile.sh']"

# An automatic account on the real home (home null): the keychain item is asked about by
# attributes only, the signed-out case costs no process, and agy runs under the real HOME
# through agy-profile like any other account.
cp "$W/config/accounts.json" "$W/accounts.keep"
jq '.agy = [{"name": "homey", "home": null, "alias": "agy-homey", "automatic": true}]' "$W/accounts.keep" > "$W/config/accounts.json"
rm -f "$W/signed-in" "$W/security.calls"; : > "$W/agy.calls"; : > "$W/profile.calls"
fleet quota collect >/dev/null
is "an automatic real-home account that is signed out is not started" "$(cat "$W/agy.calls")$(cat "$W/profile.calls")" ""
is "the keychain probe is asked about attributes only" "$(grep -c -- ' -w' "$W/security.calls" 2>/dev/null)" "0"
is "the probe names the service and account" "$(head -1 "$W/security.calls")" "find-generic-password -s gemini -a antigravity"
touch "$W/signed-in"
fleet quota collect >/dev/null
is "signed in, it is checked and read through agy-profile with the real HOME" "$(tr '\n' ';' < "$W/profile.calls")|$(cat "$W/agy.calls")" "check homey --json;run homey -- -p /usage --print-timeout 60s;|HOME=$HOME ARGS=-p /usage --print-timeout 60s"
cp "$W/accounts.keep" "$W/config/accounts.json"
touch "$W/signed-in"; fleet quota collect >/dev/null

# --- agy: a check that does not answer in time is not a refusal ------------
# Measured 2026-12-27: under load `agy-profile check` took 71 s against the
# collector's 60 s, the reading was dropped as if the check had refused, and
# `agent-arm agy` found no login with allowance. Every run of the ten-minute
# job then waited for the same check again.
at() { FLEET_NOW=$((NOW + $1)) python3 "$FLEET" quota collect > "$W/collect.out"; }
agyq() { q "a = d['agy/secondary']; $1"; }
asked() { : > "$W/agy.calls"; : > "$W/profile.calls"; : > "$W/security.calls"; at "$1"; }
made() { cat "$W/profile.calls" "$W/agy.calls"; }
at 0
: > "$W/check-slow.secondary"
asked 660
is "a timed-out check keeps the last good reading" "$(agyq 'print(len(a["windows"]), a["read_at"] - '"$NOW"')')" "4 0.0"
is "... marked stale" "$(agyq 'print(a["stale"])')" "True"
is "... and says it timed out, how old the reading is and when it is tried again" "$(agyq 'print(a["error"])')" "agy-profile check timed out (not a refusal); last reading kept, 11 min old; next check after $(py "from fleetlib import cmd_quota as c; print(c._iso($NOW + 660 + 900))")"
is "... never worded as a refusal" "$(grep '^agy/secondary' "$W/collect.out" | grep -c refused)" "0"
is "... agy itself was not started" "$(cat "$W/agy.calls")" ""
is "a reading under an hour old still takes delegated work" "$(FLEET_NOW=$((NOW + 660)) python3 "$FLEET" quota order --role implement --delegated | jq -r '[.accounts[] | select(.tool == "agy") | .account] | join(" ")')" "secondary"
is "show says the last check timed out and the age" "$(FLEET_NOW=$((NOW + 660)) python3 "$FLEET" quota show | grep -c '^agy  *secondary.*check timed out, reading 11 min old')" "1"
asked 1260
is "the next run of the job makes no call at all for a backed-off login" "$(made)$(cat "$W/security.calls")" ""
is "... and keeps the reading, with its age now" "$(agyq 'print(len(a["windows"]), a["error"].split("; ")[1])')" "4 last reading kept, 21 min old"
asked 1561
is "after the wait it is asked again" "$(cat "$W/profile.calls")" "check secondary --json"
is "... and a second timeout waits twice as long" "$(agyq 'print(a["check_timeout"]["minutes"])')" "30"
rm -f "$W/check-slow.secondary"
asked 3362
is "once the check answers, the account is read and the back-off is gone" "$(agyq 'print(a["read_at"] - '"$NOW"', a.get("check_timeout"), a.get("stale"), a.get("error"))')" "3362.0 None None None"
: > "$W/check-slow.secondary"; at 3400; rm -f "$W/check-slow.secondary"
echo "identity-mismatch" > "$W/check-refuse.secondary"
at 4400
is "a refusal after a timeout still drops the reading" "$(agyq 'print(a["read_at"], a["windows"], a.get("check_timeout"))')" "None {} None"
rm -f "$W/check-refuse.secondary"
at 0
: > "$W/agy-slow"; at 660; rm -f "$W/agy-slow"
is "a /usage that does not answer keeps the reading and backs off the same way" "$(agyq 'print(len(a["windows"]), a["error"].split("; ")[0], a["check_timeout"]["minutes"])')" "4 agy /usage timed out (not a refusal) 15"
asked 1260
is "... with no call on the next run" "$(made)" ""
: > "$W/check-hang"
is "a bound that really runs out is a timeout, not a refusal" "$(py '
from fleetlib import cmd_quota as c
c.AGY_PROFILE_CHECK_SECONDS = 1
runner, why = c.agy_gate({"name": "secondary", "home": "~/.agy-profiles/secondary"}, "'"$W/bin/agy"'")
print(runner, isinstance(why, c.CheckTimedOut), why)')" "None True agy-profile check timed out (not a refusal)"
rm -f "$W/check-hang"
# A keychain probe that does not answer says nothing about the sign-in either.
jq '.agy = [{"name": "homey", "home": null, "alias": "agy-homey", "automatic": true}]' "$W/accounts.keep" > "$W/config/accounts.json"
at 0; : > "$W/security-slow"; at 660; rm -f "$W/security-slow"
is "a timed-out keychain probe is not \"signed out\"" "$(q 'a = d["agy/homey"]; print(len(a["windows"]), a["error"].split("; ")[0])')" "4 the keychain probe timed out (not a refusal)"
cp "$W/accounts.keep" "$W/config/accounts.json"
rm -f "$W/cache/quota.json"; at 0

# --- agy: a back-off can be cleared, and a clock that was wrong cannot set one
backoff() { at 0; : > "$W/check-slow.secondary"; at 660; rm -f "$W/check-slow.secondary"; }
backoff
python3 - "$W/cache/quota.json" <<PY
import json, sys
doc = json.load(open(sys.argv[1]))
for a in doc["accounts"]:
    if a["tool"] == "agy" and a.get("check_timeout"):
        a["check_timeout"]["retry_at"] = $NOW + 10000000
json.dump(doc, open(sys.argv[1], "w"))
PY
asked 1260
is "a retry time further off than its own wait is not honoured" "$(cat "$W/profile.calls" | head -1)" "check secondary --json"
backoff
: > "$W/profile.calls"; FLEET_NOW=$((NOW + 720)) python3 "$FLEET" quota collect --now > "$W/collect.out"
is "quota collect --now asks a login that is backed off" "$(head -1 "$W/profile.calls")" "check secondary --json"
is "... and the back-off is gone once it answers" "$(agyq 'print(a.get("check_timeout"), a.get("error"))')" "None None"

# --- agy: a login that keeps timing out may be signed out -----------------
# A revoked login whose `agy models` hangs reads as slow every time, for ever.
rm -f "$W/cache/quota.json"; at 0
hint() { FLEET_NOW=$((NOW + $1)) python3 "$FLEET" quota show | grep '^agy  *secondary' | grep -c 'may need sign-in'; }
: > "$W/check-slow.secondary"
at 660; at 1561
is "two timeouts in a row are not yet a question about the sign-in" "$(hint 1561)" "0"
at 3362
is "after three, show says it may need sign-in" "$(hint 3362)" "1"
is "... and names the command to check it" "$(FLEET_NOW=$((NOW + 3362)) python3 "$FLEET" quota show | grep -c 'may need sign-in: check with `agy-profile run secondary`')" "1"
rm -f "$W/check-slow.secondary"
asked 6963
is "one answer starts the count again" "$(hint 6963)$(agyq 'print(a.get("check_timeout"))')" "0None"

# The probe inside `agy-profile run` can time out after `check` passed: 75.
at 0; : > "$W/run-slow"; at 660; rm -f "$W/run-slow"
is "a probe that times out inside run is a timeout too" "$(agyq 'print(len(a["windows"]), a["error"].split("; ")[0])')" "4 the sign-in probe timed out (not a refusal)"

# --- the parser, on the two rows the brief names -------------------------
is "parser: the two sample rows" "$(py '
from fleetlib import cmd_quota as c
w = c.parse_agy_usage("Gemini Models\tWeekly Limit Remaining\t100%\t2026-12-06T23:12:48Z\nClaude and GPT models\tFive Hour Limit Remaining\t100%\t1970-01-01T00:00:00Z\n")
print(sorted(w), w["week:gemini"]["used"], int(w["week:gemini"]["resets_at"]), w["five_hour:third-party"])')" "['five_hour:third-party', 'week:gemini'] 0.0 1796598768 {'used': 0.0, 'resets_at': None}"
is "parser: remaining 30 percent is used 70" "$(py '
from fleetlib import cmd_quota as c
print(c.parse_agy_usage("Gemini Models\tWeekly Limit Remaining\t30%\t2026-12-06T23:12:48Z")["week:gemini"]["used"])')" "70.0"
is "parser: prose and short rows are ignored" "$(py '
from fleetlib import cmd_quota as c
print(c.parse_agy_usage("Opening browser to sign in\nGemini Models\tWeekly\n\n"))')" "{}"
is "times: ISO, Z, seconds, milliseconds, 1970, junk" "$(py '
from fleetlib import cmd_quota as c
print(c.to_epoch("2026-11-30T13:30:00.566382+00:00"), c.to_epoch("2026-11-30T13:30:00Z"), c.to_epoch(1796039400),
      c.to_epoch(1796039400000), c.to_epoch("1970-01-01T00:00:00Z"), c.to_epoch("soon"), c.to_epoch(None))')" "1796045400.566382 1796045400.0 1796039400.0 1796039400.0 None None None"

# --- show and order --------------------------------------------------------
is "show --json lists every declared account in order" "$(v 'print(list(v))')" "['claude/personal', 'claude/extended', 'agy/primary', 'agy/secondary', 'codex/default']"
is "show: the contract's fields are all present" "$(v 'print(sorted(set(("tool account automatic read_at source windows state line gap hours_left drain_starts_at".split())) - set(v["claude/personal"])))')" "[]"
is "personal: 24 against a line of 40 is catch-up" "$(v 'a = v["claude/personal"]; print(a["state"], a["line"], a["gap"], a["hours_left"])')" "catch-up 40.0 16.0 90.0"
is "personal: the Fable share has its own state" "$(v 'print(v["claude/personal"]["families"]["fable"]["state"])')" "catch-up"
is "extended: the old reading of an idle login is still usable, its five-hour window reset" "$(v 'a = v["claude/extended"]; print(a["state"], a["refusal"], a["five_hour_used"])')" "on-pace extra-usage 0.0"
is "agy primary: never automatic, and with nothing read for it (agy is not started for a by-hand account) blind" "$(v 'a = v["agy/primary"]; print(a["automatic"], a["refusal"], a["state"])')" "False not-automatic blind"
is "agy secondary: two groups, best one on top" "$(v 'a = v["agy/secondary"]; print(sorted(a["families"]), a["state"], a["pool"])')" "['gemini', 'third-party'] on-pace gemini"
is "codex: month window against its own line" "$(v 'a = v["codex/default"]; print(a["state"], a["line"])')" "catch-up 40.68"
is "show prints a human table without --json" "$(fleet quota show | grep -c 'claude  *personal  *catch-up')" "1"
is "order: only accounts that may take automatic work, best first" "$(fleet quota order --role implement | python3 -c "import json, sys; print(' '.join(a['tool'] + '/' + a['account'] for a in json.load(sys.stdin)['accounts']))")" "codex/default claude/personal agy/secondary"
is "order echoes the role and the delegated flag" "$(fleet quota order --role think --delegated | python3 -c "import json, sys; d = json.load(sys.stdin); print(d['role'], d['delegated'])")" "think True"
fleet quota order >/dev/null 2>&1; is "order without a role is a usage error" "$?" "2"
fleet quota >/dev/null 2>&1; is "no subcommand is a usage error" "$?" "2"
fleet quota nonsense >/dev/null 2>&1; is "an unknown subcommand is a usage error" "$?" "2"

# --- the idle-reading rule through the files ------------------------------
touchm "$HOME/.claude/sessions" $((NOW - 5 * 3600 + 30))
is "a session touched within the slack of the reading is not 'since'" "$(v 'print(v["claude/extended"]["state"])')" "on-pace"
touchm "$HOME/.claude/sessions" $((NOW - 3600))
is "a session since the reading of a stale login makes it blind" "$(v 'print(v["claude/extended"]["state"])')" "blind"
is "blind accounts are not in the order" "$(fleet quota order --role implement | grep -c 'extended')" "0"
touchm "$HOME/.claude/sessions" $((NOW - 6 * 3600))
is "codex is never assumed idle: an old reading goes blind" "$(FLEET_NOW=$((NOW + 7200)) python3 "$FLEET" quota show --json | python3 -c "import json, sys; print([a['state'] for a in json.load(sys.stdin)['accounts'] if a['tool'] == 'codex'][0])")" "blind"

# --- the collector refreshes a login that is getting old -------------------
rm -f "$W/refresh.calls" "$W/refresh.fail"
fix_personal $((NOW - 3600))      # 60 minutes: past half of blind_after_minutes
fleet quota collect > "$W/collect.out"
is "a personal reading past 30 minutes is refreshed with CLAUDE_CONFIG_DIR set to its folder" "$(grep -c "CFG=$HOME/.claude-personal SKIP=1" "$W/refresh.calls")" "1"
is "...and the reading is re-read from the file the command rewrote" "$(q 'a = d["claude/personal"]; print(int(a["read_at"]) - '"$NOW"', a["windows"]["week"]["used"], a["source"])')" "0 30.0 claude-cache"
is "...and so is the extended login (its own file, ~/.claude.json)" "$(q 'a = d["claude/extended"]; print(int(a["read_at"]) - '"$NOW"', a["windows"]["week"]["used"])')" "0 30.0"
is "...a refreshed reading is fresh, and carries no error" "$(v 'a = v["claude/personal"]; print(a["fresh"], a["state"])')" "True on-pace"
rm -f "$W/refresh.calls"
fleet quota collect >/dev/null
is "a reading newer than 30 minutes is not refreshed again" "$(cat "$W/refresh.calls" 2>/dev/null)" ""
rm -f "$HOME/.claude-personal/.claude.json"
fleet quota collect >/dev/null
is "a login with no reading at all is refreshed" "$(grep -c "CFG=$HOME/.claude-personal" "$W/refresh.calls")" "1"
is "...and has one afterwards" "$(q 'print(d["claude/personal"]["read_at"] is not None)')" "True"
fix_personal $((NOW - 3600)); touchm "$HOME/.claude-personal/sessions" $((NOW - 6 * 3600)); : > "$W/refresh.fail"
fleet quota collect >/dev/null
is "a refresh that fails keeps the old reading" "$(q 'print(int(d["claude/personal"]["read_at"]) - '"$NOW"')')" "-3600"
is "...and records why" "$(q 'print(d["claude/personal"]["error"])')" "refresh failed (exit 1)"
is "a 60 minute reading is still fresh enough (the bound is inclusive)" "$(v 'print(v["claude/personal"]["fresh"])')" "True"
fix_personal $((NOW - 3601)); fleet quota collect >/dev/null
is "one past blind_after_minutes is not fresh" "$(v 'print(v["claude/personal"]["fresh"])')" "False"
is "...but an idle login's old reading still orders a person's launch: on its line" "$(v 'print(v["claude/personal"]["state"])')" "catch-up"
is "...and is in the order for work a person starts" "$(fleet quota order --role implement | grep -c '"account": "personal"')" "1"
is "...but not in the order for delegated work (the login may have been used on the other Mac or the phone)" "$(fleet quota order --role implement --delegated | grep -c '"account": "personal"')" "0"
is "show says the reading is stale" "$(fleet quota show | grep 'personal' | grep -c 'reading stale')" "1"
printf '{"cachedUsageUtilization": null}\n' > "$HOME/.claude-personal/.claude.json"; fix_personal $((NOW - 600)); rm -f "$W/refresh.fail"
fleet quota collect >/dev/null
is "a fresh reading is delegated work's again" "$(fleet quota order --role implement --delegated | grep -c '"account": "personal"')" "1"
is "the refresh gives up at its bound and says so" "$(py '
import os
os.environ["FLEET_CLAUDE_BIN"] = "'"$W"'/bin/claude-usage"
from fleetlib import cmd_quota as c
c.USAGE_BOUND_SECONDS = 1
open("'"$W"'/refresh.hang", "w").close()
print(c.refresh_claude({"name": "personal", "config_dir": "~/.claude-personal"}))')" "refresh timed out after 1s"
rm -f "$W/refresh.hang"
is "no claude to run: the login is not refreshed, and the reading is kept" "$(FLEET_CLAUDE_BIN="$W/bin/not-there" python3 -c "
import sys; sys.path.insert(0, '$REPO/scripts/lib')
from fleetlib import cmd_quota as c
print(c.refresh_claude({'name': 'personal', 'config_dir': '~/.claude-personal'}))")" "claude not found; the login was not refreshed"
: > "$W/refresh.fail"
fix_personal $((NOW - 600)); fleet quota collect >/dev/null   # back to the fixtures the cases below read

# --- the status line ------------------------------------------------------
PAYLOAD="{\"model\": {\"id\": \"x\"}, \"rate_limits\": {\"five_hour\": {\"used_percentage\": 90, \"resets_at\": $((NOW + 3600))}, \"seven_day\": {\"used_percentage\": 30.5, \"resets_at\": $((NOW + 90 * 3600))}}}"
start=$(python3 -c 'import time; print(time.time())')
printf '%s' "$PAYLOAD" | fleet quota ingest-statusline --account personal; is "ingest succeeds" "$?" "0"
is "ingest is fast" "$(python3 -c "import time; print(time.time() - $start < 1.0)")" "True"
is "the status line's reading replaces the older cached one" "$(v 'a = v["claude/personal"]; print(a["source"], a["read_at"] - '"$NOW"', a["windows"]["five_hour"]["used"], a["windows"]["week"]["used"])')" "statusline 0.0 90.0 30.5"
is "the Fable share from the cache is kept beside it" "$(v 'print(v["claude/personal"]["windows"]["week:fable"]["used"])')" "13.0"
is "delegated work now stops at the five-hour cap" "$(fleet quota order --role implement --delegated | grep -c '"account": "personal"')" "0"
is "but undelegated work still goes to that account" "$(fleet quota order --role implement | grep -c '"account": "personal"')" "1"
is "a reading older than the cache's is ignored" "$(FLEET_NOW=$((NOW - 20000)) bash -c "printf '%s' '$PAYLOAD' | python3 '$FLEET' quota ingest-statusline --account extended"; v 'print(v["claude/extended"]["source"])')" "claude-cache"
printf '%s' "$PAYLOAD" | FLEET_NOW=$((NOW + 5)) fleet quota ingest-statusline --account personal
is "a repeat within 20 seconds with the same numbers writes nothing" "$(python3 -c "import json; print(json.load(open('$W/cache/statusline-personal.json'))['at'] - $NOW)")" "0.0"
printf '%s' "$PAYLOAD" | FLEET_NOW=$((NOW + 30)) fleet quota ingest-statusline --account personal
is "and after 20 seconds it does" "$(python3 -c "import json; print(json.load(open('$W/cache/statusline-personal.json'))['at'] - $NOW)")" "30.0"
printf 'not json at all' | fleet quota ingest-statusline --account other; is "a broken payload never fails the caller" "$?" "0"
printf '{"model": {}}' | fleet quota ingest-statusline --account other; is "a payload without rate limits never fails the caller" "$?" "0"
[ ! -e "$W/cache/statusline-other.json" ] && ok "and writes nothing" || bad "and writes nothing"
printf '%s' "$PAYLOAD" | fleet quota ingest-statusline >/dev/null 2>&1; is "no account name is a usage error" "$?" "2"
printf '%s' "$PAYLOAD" | fleet quota ingest-statusline --account '../x' >/dev/null 2>&1; is "an account name that is not a plain word is refused" "$?" "2"
rm -f "$W/cache/statusline-personal.json"

# --- note-limit and the cooldown ------------------------------------------
minutes() { fleet quota note-limit --tool "$1" --account "$2" ${3:+--family "$3"} --json | python3 -c "import json, sys; print(json.load(sys.stdin)['minutes'])"; }
is "the first limit error cools down for 15 minutes" "$(minutes claude personal)" "15"
is "the account is out meanwhile" "$(v 'print(v["claude/personal"]["state"])')" "out"
is "and not in the order" "$(fleet quota order --role implement | grep -c '"account": "personal"')" "0"
is "the cooldown is recorded with its end" "$(python3 -c "import json; print(json.load(open('$W/state/quota-cooldowns.json'))['claude/personal']['until'] - $NOW)")" "900.0"
fleet quota collect >/dev/null
is "a collect before it ends does not clear it (the reading is older)" "$(v 'print(v["claude/personal"]["state"])')" "out"
is "the next limit error doubles it" "$(minutes claude personal)" "30"
is "then 60" "$(minutes claude personal)" "60"
is "then 120" "$(minutes claude personal)" "120"
is "and stops doubling at 2 hours" "$(minutes claude personal)" "120"
# A cooldown that has ended is over: the next limit error starts again at 15, it does not double from it.
is "codex: the first limit error is 15 minutes" "$(minutes codex default)" "15"
is "...a second while it runs doubles to 30" "$(minutes codex default)" "30"
is "...and one after it ended (3 hours later) starts again at 15, not 60" "$(FLEET_NOW=$((NOW + 3 * 3600)) python3 "$FLEET" quota note-limit --tool codex --account default --json | python3 -c "import json, sys; print(json.load(sys.stdin)['minutes'])")" "15"
python3 - "$W/state/quota-cooldowns.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d.pop("codex/default", None); json.dump(d, open(sys.argv[1], "w"))
PY
is "a cooldown on one agy group leaves the other" "$(minutes agy secondary gemini; v 'a = v["agy/secondary"]; print(a["families"]["gemini"]["state"], a["families"]["third-party"]["state"])')" "15
out on-pace"
fleet quota note-limit --tool claude >/dev/null 2>&1; is "note-limit without an account is a usage error" "$?" "2"
fleet quota note-limit --tool claude --account nobody >/dev/null 2>"$W/err"; is "an undeclared account is noted, with a word on stderr" "$? $(grep -c 'not a declared' "$W/err")" "0 1"
# A reading taken after the cooldown ended, with no window at its limit, clears it.
fix_personal $((NOW + 3 * 3600 + 8000))
FLEET_NOW=$((NOW + 3 * 3600 + 9000)) python3 "$FLEET" quota collect >/dev/null
is "a later reading that shows no window at its limit clears the cooldown" "$(python3 -c "import json; print('claude/personal' in json.load(open('$W/state/quota-cooldowns.json')))")" "False"
is "and the next limit error starts again at 15" "$(FLEET_NOW=$((NOW + 3 * 3600 + 9100)) python3 "$FLEET" quota note-limit --tool claude --account personal --json | python3 -c "import json, sys; print(json.load(sys.stdin)['minutes'])")" "15"

# --- the weekly report ----------------------------------------------------
python3 - "$W/state/quota-history.jsonl" <<'EOF'
import json, sys
now = 1796040000
week = 7 * 86400
out = open(sys.argv[1], "w")
def line(read_at, account, resets, used, name="week"):
    out.write(json.dumps({"at": read_at, "tool": "claude", "account": account, "read_at": read_at, "source": "t",
                          "windows": {name: {"used": used, "resets_at": resets}}}) + "\n")
r1, r2, r3 = now - 2 * week + 100000, now - week + 100000, now + 3 * 86400
# week 1: ended at 97 percent (3 unused, within target), the reset time drifting by a second between reads
line(r1 - 90000, "personal", r1 + 0.4, 50); line(r1 - 3600, "personal", r1 - 0.2, 97)
# week 2: ended at 60 percent: 40 expired unused; last reading 5 hours before the reset
line(r2 - 5 * 3600, "personal", r2, 60); line(r2 - 80000, "personal", r2, 20)
# the current week, still running
line(now - 600, "personal", r3, 33)
line(now - 600, "extended", r3, 12, "week:fable")
out.write("not json\n")
EOF
fleet report weekly > "$W/report.md"; is "report weekly succeeds" "$?" "0"
is "it has a section per account" "$(grep -c '^## claude / ' "$W/report.md")" "2"
is "a week that ended at 97 percent expired 3 and is within the target" "$(grep -c '| week | .* | 97% | 3% | .* | within |' "$W/report.md")" "1"
is "a week that ended at 60 percent expired 40, over the target of 5 by 35" "$(grep -c '| 60% | 40% | 5.0 h | over by 35 points |' "$W/report.md")" "1"
is "a week still running is marked and not counted" "$(grep -c '| 33% | - | .* | week in progress |' "$W/report.md")" "1"
is "a Fable share is reported as its own window" "$(grep -c '| week:fable |' "$W/report.md")" "1"
is "the summary line averages the finished weeks" "$(grep -c '2 finished windows, 21.5% expired unused on average, 1 over target' "$W/report.md")" "1"
is "the reset drift inside one week does not split it" "$(grep -c '^| week | ' "$W/report.md")" "3"
fleet report weekly --out "$W/out/r.md" >/dev/null; is "--out writes the file" "$(cmp -s "$W/report.md" "$W/out/r.md" && echo same || echo "$(wc -l < "$W/out/r.md" | tr -d ' ') lines")" "same"
fleet report >/dev/null 2>&1; is "report without a subcommand is a usage error" "$?" "2"
fleet report weekly --bogus >/dev/null 2>&1; is "report weekly with an unknown flag is a usage error" "$?" "2"
rm -f "$W/state/quota-history.jsonl"
is "no history is not an error" "$(fleet report weekly | grep -c 'No readings recorded yet')" "1"

# --- nothing declared ------------------------------------------------------
rm -f "$W/config/accounts.json"
is "with no accounts, collect and show and order still work" "$(fleet quota collect >/dev/null; echo $?; fleet quota show; fleet quota order --role think | python3 -c "import json, sys; print(json.load(sys.stdin)['accounts'])")" "0
no accounts declared
[]"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
