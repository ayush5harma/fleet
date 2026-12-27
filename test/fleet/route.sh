#!/usr/bin/env bash
#
# `fleet route`: a role in, a tool, login, model and effort out. Every tool is a
# stub, the quota and profile commands are fixture files (FLEET_FAKE_QUOTA_ORDER,
# FLEET_FAKE_QUOTA_SHOW, FLEET_FAKE_PROFILE), nothing touches the owner's state.
#
#   bash test/fleet/route.sh
set -u
# shellcheck source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

# -- every role, on pace ----------------------------------------------------
quota on-pace on-pace
rt --role think;     is "think: the cheapest model within the margin of the best" "$(f '.tool + " " + .model + " " + .effort')" "claude fable high"
rt --role implement; is "implement: sonnet, the cheapest within 5 points of 65.8" "$(f '.tool + " " + .model + " " + .effort')" "claude sonnet high"
rt --role ui;        is "ui: opus, the cheapest within the margin of the LMArena best" "$(f '.model')" "opus"
rt --role explore;   is "explore: the cheapest model above the floor, at low effort" "$(f '.model + " " + .effort')" "sonnet low"
rt --role review;    is "review: the strongest family when none is excluded" "$(f '.model')" "fable"
rt --role trivial;   is "trivial: the on-device model first" "$(f '.tool + " " + .model')" "fm system"
is "trivial: no account is spent on it" "$(f '.account')" "null"
is "trivial: the next best, Haiku, is the first fallback on a login" "$(f '[.fallbacks[] | select(.tool == "claude")][0].model')" "haiku"
rt --role think;     is "status 0 on a route" "$RC" "0"
is "the answer names the login and its folder" "$(f '.account + " " + (.config_dir | endswith("/.claude-personal") | tostring)')" "personal true"
is "the state is the login's" "$(f '.state')" "on-pace"
case "$(f '.reason')" in *"Artificial Analysis"*) ok "the reason names the source of the score" ;; *) bad "the reason names no source ($(f '.reason'))" ;; esac

# -- no model id in the answer is a literal of the repo ---------------------
grep -rEl '"(claude-[a-z]+-[0-9]|gemini-[0-9]|gpt-[0-9])' "$REPO/fleet-roles.json" "$REPO/fleet-ranking.seed.json" "$REPO/model-brain.json" >/dev/null 2>&1 \
  && bad "a model id is spelled in a config file" || ok "no model id is spelled in fleet-roles, the seed or model-brain.json"

# -- interactive: Claude only, the best thinker ------------------------------
cat > "$W/quota-order.json" <<'JSON'
{"accounts": [
 {"tool": "agy", "account": "secondary", "automatic": true, "state": "catch-up", "windows": {}, "families": {}},
 {"tool": "codex", "account": "default", "automatic": true, "state": "catch-up", "windows": {}, "families": {}},
 {"tool": "claude", "account": "extended", "automatic": true, "state": "on-pace", "windows": {}, "families": {}}]}
JSON
rt --role implement --interactive
is "interactive: only Claude, though agy and Codex are further behind" "$(f '.tool + " " + .account')" "claude extended"
is "interactive: the best think model, whatever the role" "$(f '.model')" "fable"
is "interactive: every fallback is Claude too" "$(f '[.fallbacks[].tool] | unique | join(",")')" "claude"
rt --role think
is "delegated: the first login in the quota order, whatever its tool" "$(f '.tool')" "agy"
quota on-pace on-pace

# -- efficiency against quality ---------------------------------------------
quota drain on-pace
rt --role implement
is "drain: the strongest model, ties broken by the general score" "$(f '.model + " " + .state')" "fable drain"
case "$(f '.reason')" in *drain*) ok "drain: the reason says why" ;; *) bad "drain: the reason does not say so ($(f '.reason'))" ;; esac
quota on-pace drain
rt --role implement --prefer-tool agy
is "drain on agy: the strongest agy model by the implement score" "$(f '.model')" "gemini-4-carbon-high"
quota on-pace on-pace
rt --role implement --prefer-tool agy
# Cost is read from the general score: Carbon (60) is the weaker model overall
# than Neon (62), so of the two within 5 points of 65.8 it is the cheaper.
is "on pace on agy: the cheapest agy model within the margin" "$(f '.model')" "gemini-4-carbon-high"
is "--prefer-tool puts that tool first" "$(f '.tool')" "agy"
rt --role think --prefer-tool codex
is "--prefer-tool does not override the quality margin" "$(f '.tool')" "claude"
quota ahead on-pace
rt --role explore --account extended
is "--account forces the login" "$(f '.account')" "extended"
rt --role think --account nobody; is "--account naming no login is an error" "$RC" "1"

# -- the review family rule --------------------------------------------------
quota on-pace on-pace
rt --role review --implementer-family claude
is "review: a Claude implementer is reviewed by another family" "$(f '.tool + " " + .model')" "agy gemini-4-carbon-high"
rt --role review --implementer-family opus
is "review: a model name stands for its family" "$(f '.tool')" "agy"
rt --role review --implementer-family gemini
is "review: a Gemini implementer is reviewed by Claude" "$(f '.tool + " " + .model')" "claude fable"
rt --role review --implementer-family gpt
is "review: a Codex implementer leaves Claude and Gemini both open" "$(f '.model')" "fable"
# Only Claude is available: the rule relaxes and the answer says so.
cat > "$W/quota-order.json" <<'JSON'
{"accounts": [{"tool": "claude", "account": "personal", "automatic": true, "state": "on-pace", "windows": {}, "families": {}}]}
JSON
rt --role review --implementer-family claude
is "review: with no other family the rule relaxes" "$(f '.tool')" "claude"
case "$(f '.reason')" in *"not independent"*) ok "review: ...and says the review is not independent" ;; *) bad "review: relaxed silently ($(f '.reason'))" ;; esac
rt --role think --implementer-family claude
is "the family rule belongs to review alone" "$(f '.model')" "fable"
quota on-pace on-pace

# -- the agy minimum task size ------------------------------------------------
cat > "$W/quota-order.json" <<'JSON'
{"accounts": [
 {"tool": "agy", "account": "secondary", "automatic": true, "state": "catch-up", "windows": {}, "families": {}},
 {"tool": "claude", "account": "personal", "automatic": true, "state": "on-pace", "windows": {}, "families": {}}]}
JSON
printf 'fix the typo in the readme\n' > "$W/small.txt"
head -c 20000 /dev/zero | tr '\0' 'x' > "$W/large.txt"
rt --role explore --task-file "$W/small.txt"
is "a small task never goes to agy" "$(f '.tool')" "claude"
rt --role explore --task-file "$W/large.txt"
is "a task over the threshold may go to agy" "$(f '.tool')" "agy"
rt --role explore
is "with no task file the size is unknown, so agy is allowed" "$(f '.tool')" "agy"
rt --role explore --task-file "$W/small.txt" --prefer-tool agy
is "even a preference does not send a small task to agy" "$(f '.tool')" "claude"
quota on-pace on-pace
head -c 30000 /dev/zero | tr '\0' 'x' > "$W/too-big-for-fm.txt"
rt --role trivial --task-file "$W/too-big-for-fm.txt"
is "trivial: a task over the on-device model's context goes to a login" "$(f '.tool')" "claude"
rt --role trivial --task-file "$W/small.txt"
is "trivial: a small task still goes on-device" "$(f '.tool')" "fm"

# -- hold --------------------------------------------------------------------
echo '{"accounts": []}' > "$W/quota-order.json"
cat > "$W/quota-show.json" <<JSON
{"accounts": [
 {"tool": "claude", "account": "personal", "state": "hold", "drain_starts_at": 1800003600, "windows": {"week": {"used": 85, "resets_at": 1800090000}}},
 {"tool": "agy", "account": "secondary", "state": "hold", "drain_starts_at": 1800007200, "windows": {}},
 {"tool": "claude", "account": "extended", "state": "out", "windows": {"five_hour": {"used": 100, "resets_at": 1800001000}, "week": {"used": 50, "resets_at": 1800090000}}}]}
JSON
export FLEET_FAKE_QUOTA_SHOW="$W/quota-show.json"
rt --role implement
is "every candidate on hold: status 3" "$RC" "3"
is "...with no tool" "$(f '.tool')" "null"
is "...and the time the first one comes back" "$(f '.hold_until')" "1800001000"
case "$(f '.reason')" in *hold*) ok "...and a reason" ;; *) bad "status 3 has no reason ($(f '.reason'))" ;; esac
rt --role implement --over
is "--over passes a hold" "$RC" "0"
is "--over: the answer still says the login is on hold" "$(f '.state')" "hold"
case "$(f '.reason')" in *"--over"*) ok "--over: ...and that the hold was passed" ;; *) bad "--over: not recorded in the reason" ;; esac
rt --role trivial
is "trivial needs no quota, so a hold does not stop it" "$RC" "0"
is "...it goes on-device" "$(f '.tool')" "fm"
# A model's own weekly share on hold does not stop the login's other models.
cat > "$W/quota-order.json" <<'JSON'
{"accounts": [{"tool": "claude", "account": "personal", "automatic": true, "state": "on-pace", "windows": {},
               "families": {"fable": {"state": "hold"}, "opus": {"state": "out"}}}]}
JSON
rt --role implement
is "a family share on hold or out is passed over, the next model is chosen" "$(f '.model')" "sonnet"
rt --role think
is "...for think too: the held and the exhausted shares both give way" "$(f '.model')" "sonnet"
unset FLEET_FAKE_QUOTA_SHOW
quota on-pace on-pace

# -- MCP servers --------------------------------------------------------------
printf '{"mcp": ["atlassian", "github"], "skills": [], "rules": [], "memory": [], "matched": []}\n' > "$W/profile.json"
export FLEET_FAKE_PROFILE="$W/profile.json"
rt --role think --repo /some/repo --task-file "$W/small.txt"
is "mcp comes from fleet profile" "$(f '.mcp | join(",")')" "atlassian,github"
rt --role think
is "with no repo and no task there is nothing to profile" "$(f '.mcp | length')" "0"
printf 'not json\n' > "$W/profile.json"
rt --role think --repo /some/repo
is "a profile that does not parse gives no servers, not a failure" "$(f '.mcp | length') $RC" "0 0"
export FLEET_FAKE_PROFILE="$W/absent.json"
rt --role think --repo /some/repo
is "a profile that is absent gives no servers" "$(f '.mcp | length') $RC" "0 0"
unset FLEET_FAKE_PROFILE

# -- delegated work asks for the servers that work unattended ---------------------
# `fleet profile --delegated` (the security fixer's flag) returns only servers the
# registry marks headless, and an mcp-remote one only once its grant file exists;
# what it dropped comes back under `withheld`. Every route that is not
# --interactive asks that way and carries the list into the answer.
is "profile_mcp passes --delegated for delegated work and not otherwise, and reads withheld" "$(PYTHONPATH="$REPO/scripts/lib" python3 - <<'PY'
from fleetlib import router
seen = []
def fake(env, argv, timeout, inproc=None):
    seen.append(argv)
    return {"mcp": ["github"], "withheld": [{"server": "atlassian", "reason": "no grant"}, {"nope": 1}, "x"]}
router._json_from = fake
print(router.profile_mcp("/r", "/t", delegated=True), "--delegated" in seen[0])
print(router.profile_mcp("/r", "/t"), "--delegated" in seen[1])
print(router.profile_mcp(None, None, delegated=True), len(seen))
PY
)" "(['github'], [{'server': 'atlassian', 'reason': 'no grant'}]) True
(['github'], []) False
([], []) 2"
# A resume has no prompt: the transcript it will load is passed on as the task
# (issue #378), and with nothing else to read it is still worth a profile.
is "profile_mcp passes a resume's transcript on, and profiles on it alone" "$(PYTHONPATH="$REPO/scripts/lib" python3 - <<'PY'
from fleetlib import router
seen = []
def fake(env, argv, timeout, inproc=None):
    seen.append(argv)
    return {"mcp": ["safari"]}
router._json_from = fake
print(router.profile_mcp(None, None, transcript="/s.jsonl"), seen[0][-3:])
print(router.profile_mcp("/r", "/t"), "--transcript" in seen[1])
PY
)" "(['safari'], []) ['--transcript', '/s.jsonl', '--json']
(['safari'], []) False"
# The profile's `open` (a list that must not be enforced as the whole list)
# reaches every entry of the answer as `mcp_open`, and is absent otherwise.
cat > "$W/profile.json" <<'JSON'
{"mcp": ["github"], "open": "the session called servers this registry does not list: connector"}
JSON
export FLEET_FAKE_PROFILE="$W/profile.json"
rt --role think --interactive --repo /some/repo --transcript "$W/small.txt"
is "an open profile marks the answer and every fallback" "$(f '[.mcp_open] + [.fallbacks[].mcp_open] | unique | length') $(f '.mcp_open')" "1 the session called servers this registry does not list: connector"
is "and the list is still carried, for a caller that only adds" "$(f '.mcp | join(",")')" "github"
printf '{"mcp": ["github"], "open": 7}\n' > "$W/profile.json"
rt --role think --interactive --repo /some/repo --transcript "$W/small.txt"
is "an open that is not a reason is not passed on" "$(f 'has("mcp_open")')" "false"
unset FLEET_FAKE_PROFILE
cat > "$W/profile.json" <<'JSON'
{"mcp": ["github"], "withheld": [{"server": "atlassian", "reason": "its sign-in grant file is missing"}], "skills": [], "rules": [], "memory": [], "matched": []}
JSON
export FLEET_FAKE_PROFILE="$W/profile.json"
quota on-pace on-pace
rt --role implement --repo /some/repo --task-file "$W/small.txt"
is "a delegated answer carries what was withheld, and why" "$(f '.mcp | join(",")') $(f '.withheld | map(.server + ": " + .reason) | join(";")')" "github atlassian: its sign-in grant file is missing"
is "...on every fallback too" "$(f '[.fallbacks[].withheld | length] | unique | join(",")')" "1"
rt --role think --interactive --repo /some/repo --task-file "$W/small.txt"
is "an interactive answer withholds nothing: a person can sign in" "$(f '.withheld | length')" "0"
rt --role trivial --repo /some/repo --task-file "$W/small.txt"
is "the on-device answer has the key, empty" "$(f '.withheld | length')" "0"
printf '{"mcp": ["github"]}\n' > "$W/profile.json"
rt --role implement --repo /some/repo --task-file "$W/small.txt"
is "a profile that says nothing of withheld gives an empty list" "$(f '.withheld | length') $RC" "0 0"
unset FLEET_FAKE_PROFILE

# -- fallbacks and failing open -----------------------------------------------
quota on-pace on-pace
rt --role implement
is "fallbacks are always present" "$(f '.fallbacks | type')" "array"
is "a fallback has the answer's shape" "$(f '.fallbacks[0] | has("tool") and has("account") and has("model") and has("effort") and has("mcp") and has("state") and has("reason")')" "true"
cat > "$W/quota-order.json" <<'JSON'
{"accounts": [{"tool": "claude", "account": "personal", "automatic": true, "state": "on-pace", "windows": {}, "families": {}}]}
JSON
rt --role think
is "one login still has a fallback list" "$(f '.fallbacks | type')" "array"
is "...with a second model on the same login" "$(f '.fallbacks[0].model')" "opus"
# The quota command cannot answer at all (a broken install, a call past its
# bound). A person at the keyboard is routed from the declared logins, assumed on
# pace; delegated work needs positive evidence of allowance and is held.
export FLEET_FAKE_QUOTA_ORDER="$W/no-such-answer.json"
rt --role implement --interactive
is "no quota answer, a person at the keyboard: routed from the declared logins" "$RC" "0"
case "$(f '.reason')" in *"no quota answer"*) ok "...and say the quota was not known" ;; *) bad "quota gap not recorded ($(f '.reason'))" ;; esac
is "...on the first declared login" "$(f '.tool + " " + .account')" "claude personal"
rt --role implement
is "no quota answer, delegated work: status 3, no login assumed on pace" "$RC" "3"
is "...with no tool" "$(f '.tool')" "null"
case "$(f '.reason')" in *"could not be read"*"fleet quota collect"*) ok "...and a reason that says the order could not be read and what reads it" ;; *) bad "reason ($(f '.reason'))" ;; esac
is "...and a time to try again" "$(f '.hold_until > 1800000000')" "true"
rt --role trivial
is "trivial work goes on-device with no quota answer: it spends none" "$RC:$(f '.tool')" "0:fm"
rt --role implement --account personal
is "...a named login changes nothing: still a hold, not 'no such account'" "$RC" "3"
# The real `fleet quota order` in a world where the collector has never run: it
# answers, and every login is blind. A person is not stopped by that, delegated
# work is.
unset FLEET_FAKE_QUOTA_ORDER
rt --role implement
is "a quota table with no reading, delegated work: status 3" "$RC" "3"
case "$(f '.reason')" in *"fleet quota collect"*) ok "...and the reason names the command that reads it" ;; *) bad "blind reason does not name the collector ($(f '.reason'))" ;; esac
rt --role implement --interactive
is "a quota table with no reading, a person at the keyboard: routed" "$RC" "0"
is "...on the first declared login" "$(f '.tool + " " + .account')" "claude personal"
is "...whose state says it was not read" "$(f '.state')" "blind"
case "$(f '.reason')" in *"no quota reading exists yet"*) ok "...and the reason says no reading exists yet" ;; *) bad "blind reason ($(f '.reason'))" ;; esac
is "...with the best think model, as any interactive session" "$(f '.model')" "fable"
rt --role think --interactive --account extended
is "...a named login is the one used" "$(f '.account + " " + .state')" "extended blind"
# A held login still asks for --over, but a blind one beside it is a last choice.
echo '{"accounts": []}' > "$W/quota-order.json"; export FLEET_FAKE_QUOTA_ORDER="$W/quota-order.json"
cat > "$W/quota-show.json" <<'JSON'
{"accounts": [
 {"tool": "claude", "account": "personal", "state": "hold", "drain_starts_at": 1800003600, "read_at": 1799999000, "windows": {"week": {"used": 85, "resets_at": 1800090000}}},
 {"tool": "claude", "account": "extended", "state": "blind", "read_at": null, "windows": {}}]}
JSON
export FLEET_FAKE_QUOTA_SHOW="$W/quota-show.json"
rt --role think --interactive
is "personal on hold, extended blind: the blind login is the last choice" "$(f '.account + " " + .state')" "extended blind"
rt --role think --interactive --account personal
is "...but a named login on hold is refused" "$RC" "3"
rt --role think --interactive --account personal --over
is "...until --over passes the hold" "$(f '.account + " " + .state')" "personal hold"
jq '.accounts[1].state = "hold"' "$W/quota-show.json" > "$W/quota-show2.json"; export FLEET_FAKE_QUOTA_SHOW="$W/quota-show2.json"
rt --role think --interactive
is "every login on hold, nothing blind: status 3 and --over is asked for" "$RC" "3"
rt --role think --interactive --over
is "--over lets the person through" "$RC" "0"
# A login whose paid extra usage is on is no automatic work, and a person may
# still name it. The order leaves it out; the router reads it from `quota show`.
cat > "$W/quota-show.json" <<'JSON'
{"accounts": [
 {"tool": "claude", "account": "personal", "state": "on-pace", "refusal": "extra-usage", "read_at": 1799999000, "windows": {}},
 {"tool": "claude", "account": "extended", "state": "hold", "read_at": 1799999000, "windows": {"week": {"used": 85, "resets_at": 1800090000}}}]}
JSON
export FLEET_FAKE_QUOTA_SHOW="$W/quota-show.json"
rt --role think --interactive --account personal
is "extra usage on: a person who names the login gets it" "$(f '.account + " " + .state')" "personal on-pace"
rt --role implement
is "...delegated work does not, whatever the other login's state" "$RC" "3"
unset FLEET_FAKE_QUOTA_SHOW
rt --role nonsense; is "an unknown role is a usage error" "$RC" "2"
python3 "$FLEET" route --json >/dev/null 2>&1; is "a missing --role is a usage error" "$?" "2"
rt --role think --interactive --delegated; is "--interactive and --delegated exclude each other" "$RC" "2"
quota on-pace on-pace

# -- the share a model draws on is in the answer ------------------------------
quota on-pace on-pace
rt --role think
is "a Claude answer names the model's family: the share a limit error is reported against" "$(f '.family')" "fable"
rt --role implement --prefer-tool agy
is "an agy answer names its group" "$(f '.model + " " + .family')" "gemini-4-carbon-high gemini"
rt --role trivial
is "the on-device model draws on no share" "$(f '.family')" "null"

# -- a share's own 5-hour window stops delegated work at the cap ---------------
# The account's pool can be fine while the share a model draws on is spent: agy
# keeps one 5-hour window per group, and a Claude family inherits the login's.
cat > "$W/quota-order.json" <<'JSON'
{"accounts": [{"tool": "claude", "account": "personal", "automatic": true, "state": "on-pace", "windows": {},
               "families": {"fable": {"state": "on-pace", "five_hour_used": 90}}}]}
JSON
rt --role think
is "delegated: a model whose share is at 90 percent of its 5-hour window (cap 85) is passed over" "$([ "$(f '.model')" != fable ] && echo skipped || echo "$(f '.model')")" "skipped"
rt --role think --interactive
is "...a person at the keyboard is not stopped by the cap" "$(f '.model')" "fable"
sed -i.bak 's/"five_hour_used": 90/"five_hour_used": 85/' "$W/quota-order.json"
rt --role think
is "...at exactly the cap it is passed over" "$([ "$(f '.model')" != fable ] && echo skipped || echo "$(f '.model')")" "skipped"
sed -i.bak 's/"five_hour_used": 85/"five_hour_used": 84/' "$W/quota-order.json"
rt --role think
is "...one point under it is not" "$(f '.model')" "fable"
cat > "$W/quota-order.json" <<'JSON'
{"accounts": [{"tool": "claude", "account": "personal", "automatic": true, "state": "drain", "windows": {},
               "families": {"fable": {"state": "drain", "five_hour_used": 95}}}]}
JSON
rt --role think
is "...in drain the cap does not apply" "$(f '.model')" "fable"
cat > "$W/quota-order.json" <<'JSON'
{"accounts": [{"tool": "agy", "account": "secondary", "automatic": true, "state": "on-pace", "windows": {},
               "families": {"gemini": {"state": "on-pace", "five_hour_used": 90}, "third-party": {"state": "on-pace", "five_hour_used": 10}}}]}
JSON
rt --role implement --prefer-tool agy
is "agy: the Gemini group's 5-hour window is spent, so none of its models is chosen" "$(f '[.model, .fallbacks[].model] | map(select(startswith("gemini"))) | length')" "0"
rt --role implement --prefer-tool agy --account secondary
is "...whether the login was named or not" "$(f '[.model, .fallbacks[].model] | map(select(startswith("gemini"))) | length')" "0"
sed -i.bak 's/"five_hour_used": 90/"five_hour_used": 40/' "$W/quota-order.json"
rt --role implement --prefer-tool agy
is "...and chosen again once it is under the cap" "$(f '.model')" "gemini-4-carbon-high"
quota on-pace on-pace

# -- a stale reading is a login nobody can vouch for, for automatic work -------
# `fleet quota order --delegated` leaves out a login whose reading is older than
# blind_after_minutes; `quota show` still carries it, on pace by the idle rule.
echo '{"accounts": []}' > "$W/quota-order.json"; export FLEET_FAKE_QUOTA_ORDER="$W/quota-order.json"
cat > "$W/quota-show.json" <<'JSON'
{"accounts": [
 {"tool": "claude", "account": "personal", "state": "on-pace", "fresh": false, "read_at": 1799980000, "windows": {}}]}
JSON
export FLEET_FAKE_QUOTA_SHOW="$W/quota-show.json"
rt --role implement
is "delegated work, the only reading stale: status 3, not a login the router has no proof for" "$RC" "3"
case "$(f '.reason')" in *"fleet quota collect"*) ok "...and the reason names the command that reads it again" ;; *) bad "...no collector named ($(f '.reason'))" ;; esac
rt --role think --interactive
is "a person at the keyboard still gets that login, on its line" "$RC:$(f '.account + " " + .state')" "0:personal on-pace"
unset FLEET_FAKE_QUOTA_SHOW FLEET_FAKE_QUOTA_ORDER
quota on-pace on-pace

# -- no candidate though nothing is held --------------------------------------
# An inventory collected before `claude` was installed (a fresh Mac) lists no
# Claude model, so no login has a candidate; the collector has not run either, so
# the order is empty and every login is blind. That is not a hold: status 3 made
# `claude --login auto` refuse to start, with nothing to wait out.
cp "$W/cache/inventory.json" "$W/inventory.good2"
jq '.tools.claude.available = false | .tools.claude.models = []' "$W/inventory.good2" > "$W/cache/inventory.json"
echo '{"accounts": []}' > "$W/quota-order.json"; export FLEET_FAKE_QUOTA_ORDER="$W/quota-order.json"
cat > "$W/quota-show.json" <<'JSON'
{"accounts": [
 {"tool": "claude", "account": "personal", "state": "blind", "read_at": null, "windows": {}},
 {"tool": "claude", "account": "extended", "state": "blind", "read_at": null, "windows": {}}]}
JSON
export FLEET_FAKE_QUOTA_SHOW="$W/quota-show.json"
rt --role think --interactive
is "no Claude model in the inventory, every login blind: an internal error, so the launcher fails open" "$RC" "1"
is "...and --json says it is no candidate, which a failure does not say" "$(f '.no_candidate')" "true"
case "$(cat "$W/route.err")" in *"fleet inventory collect"*) ok "...and the line says how to refresh the inventory" ;; *) bad "...no way out named ($(cat "$W/route.err"))" ;; esac
cat > "$W/quota-show.json" <<'JSON'
{"accounts": [
 {"tool": "claude", "account": "personal", "state": "on-pace", "refusal": "extra-usage", "read_at": 1799999000, "windows": {}}]}
JSON
rt --role think --interactive
is "a login refused for extra usage is not a hold either, for a person" "$RC" "1"
cat > "$W/quota-show.json" <<'JSON'
{"accounts": [
 {"tool": "claude", "account": "personal", "state": "hold", "drain_starts_at": 1800003600, "read_at": 1799999000, "windows": {"week": {"used": 85, "resets_at": 1800090000}}},
 {"tool": "claude", "account": "extended", "state": "out", "read_at": 1799999000, "windows": {"five_hour": {"used": 100, "resets_at": 1800001000}}}]}
JSON
rt --role think --interactive
is "logins really on hold or out are still status 3" "$RC" "3"
cat > "$W/quota-show.json" <<'JSON'
{"accounts": [
 {"tool": "claude", "account": "personal", "state": "blind", "read_at": null, "windows": {}}]}
JSON
rt --role implement
is "delegated work with every login blind is still status 3 (positive evidence is required)" "$RC" "3"
unset FLEET_FAKE_QUOTA_SHOW FLEET_FAKE_QUOTA_ORDER
cp "$W/inventory.good2" "$W/cache/inventory.json"
quota on-pace on-pace

# -- a rename or a new model in the inventory --------------------------------
cp "$W/cache/inventory.json" "$W/inventory.good"
jq '.tools.agy.models |= map(if (.family | startswith("gemini-4-carbon")) then .id |= sub("gemini-4-carbon"; "gemini-5-carbon") | .family |= sub("gemini-4-carbon"; "gemini-5-carbon") else . end)' \
  "$W/inventory.good" > "$W/cache/inventory.json"
quota on-pace drain
rt --role implement --prefer-tool agy
is "a renamed model breaks nothing: the route still succeeds" "$RC" "0"
is "...the strongest model it can rank is chosen" "$(f '.model')" "gemini-4-neon-high"
quota on-pace on-pace
rt --role implement --prefer-tool agy
is "...and on pace the renamed model, unranked, is not chosen over a ranked one" "$(f '.model')" "gemini-4-neon-high"
jq '.tools.agy.models += [{"id":"gemini-4-quartz-high","family":"gemini-4-quartz","effort":"high","tier":"unranked"},{"id":"gemini-4-quartz-low","family":"gemini-4-quartz","effort":"low","tier":"unranked"}]' \
  "$W/inventory.good" > "$W/cache/inventory.json"
rt --role think --prefer-tool agy
is "a new model nobody has scored is not chosen on pace" "$(f '.model')" "gemini-4-carbon-high"
quota on-pace drain
rt --role think --prefer-tool agy
is "...nor in drain, where ranked models come first" "$(f '.model')" "gemini-4-neon-high"
cp "$W/inventory.good" "$W/cache/inventory.json"
# With the inventory empty of agy, routes skip it.
jq '.tools.agy.available = false' "$W/inventory.good" > "$W/cache/inventory.json"
quota on-pace on-pace
rt --role explore --prefer-tool agy
is "a tool that is not available is not routed to" "$(f '.tool')" "claude"
cp "$W/inventory.good" "$W/cache/inventory.json"

# -- the route answers its sibling questions in this process (2026-12-05) -----
# `fleet route` used to start `fleet quota order`, `fleet quota show` and
# `fleet profile` as three more Python processes: 240 of its 290 ms, measured
# on the personal Mac, on every interactive `claude`. They are now asked in
# process; the answers must be the commands' own, and no `fleet` is started.
unset FLEET_FAKE_QUOTA_ORDER FLEET_FAKE_QUOTA_SHOW FLEET_FAKE_PROFILE
mkdir -p "$W/inproc-repo"
printf 'look at PROJ-123 in jira\n' > "$W/inproc-task.txt"
inproc="$(PYTHONPATH="$REPO/scripts/lib" python3 - "$REPO" "$W/inproc-repo" "$W/inproc-task.txt" <<'PY'
import json, subprocess, sys
from fleetlib import common, router
repo_root, repo, task = sys.argv[1:4]
real_run, started = common.run, []
def spy(argv, *a, **k):
    started.append(argv)
    return real_run(argv, *a, **k)
common.run = spy
def cli(*words):
    out = subprocess.run([sys.executable, repo_root + "/scripts/fleet.py", *words, "--json"],
                         capture_output=True, text=True, check=False).stdout
    return json.loads(out)
order_in = router.quota_rows("think", False, "fable")
order_cli = cli("quota", "order", "--role", "think", "--family", "fable")["accounts"]
show_in = router.quota_show_rows()
show_cli = cli("quota", "show")["accounts"]
prof_in = router.profile_mcp(repo, task, delegated=True)
p = cli("profile", "--repo", repo, "--task-file", task, "--delegated")
prof_cli = (p["mcp"], p["withheld"])
fleet_started = [a for a in started if any("fleet" in str(w) for w in a)]
print(order_in == order_cli, show_in == show_cli, list(prof_in) == [prof_cli[0], prof_cli[1]], len(fleet_started))
PY
)"
is "quota order, quota show and profile answered in process equal the commands' own answers, and no fleet process is started" \
  "$inproc" "True True True 0"
is "a whole route still answers in process" "$(rt --role think --interactive --prefer-tool claude; f '.tool')" "claude"

# -- no generated catalog: the answer is open (the real profile, in process) ----
# A Mac the flake generated no Claude MCP catalog for (`sc.features.mcpConfigs`
# off, or not switched yet) has servers the person added with `claude mcp add`;
# a strict list, even the empty one a prompt that matches nothing gets, would
# hide them all. So the router marks every entry `mcp_open` there and leaves the
# list as the profile made it, and a Mac with a catalog is routed as before.
printf 'rename a variable in this file\n' > "$W/plain-task.txt"
export FLEET_MCP_CATALOG_DIR="$W/no-catalogs"
quota on-pace on-pace
rt --role think --interactive --prefer-tool claude --repo "$W/inproc-repo" --task-file "$W/plain-task.txt"
is "no catalog, a prompt that matches no server: open, and the list is empty" "$(f '[.mcp, (.mcp_open | type)] | tojson')" '[[],"string"]'
is "no catalog: every fallback says so too" "$(f '[.fallbacks[].mcp_open | type] | unique | tojson')" '["string"]'
rt --role think --interactive --prefer-tool claude --repo "$W/inproc-repo" --task-file "$W/inproc-task.txt"
is "no catalog, a prompt that matches a server: open, the list as the profile made it" "$(f '[.mcp, (.mcp_open | type)] | tojson')" '[["atlassian"],"string"]'
mkdir -p "$W/catalog/claude"; printf '{"mcpServers":{}}\n' > "$W/catalog/claude/atlassian.json"
export FLEET_MCP_CATALOG_DIR="$W/catalog"
rt --role think --interactive --prefer-tool claude --repo "$W/inproc-repo" --task-file "$W/plain-task.txt"
is "catalog present, a prompt that matches no server: an empty list that is final" "$(f '[.mcp, has("mcp_open")] | tojson')" '[[],false]'
rt --role think --interactive --prefer-tool claude --repo "$W/inproc-repo" --task-file "$W/inproc-task.txt"
is "catalog present, a prompt that matches a server: the list, not open" "$(f '[.mcp, has("mcp_open")] | tojson')" '[["atlassian"],false]'
unset FLEET_MCP_CATALOG_DIR

# shellcheck disable=SC2154  # pass and fail are counted in fixtures/world.sh
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
