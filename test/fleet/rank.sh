#!/usr/bin/env bash
#
# `fleet inventory` and `fleet rank`: what each tool offers, and how the dated
# seed and the run records order it. Every tool is a stub; the run records are
# a fixture file (FLEET_FAKE_RUN_LIST).
#
#   bash test/fleet/rank.sh
set -u
# shellcheck source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

inv() { jq -r "$1" "$W/cache/inventory.json"; }
rank() { python3 "$FLEET" rank show --json "$@"; }
rk()  { rank | jq -r "$1"; }

# -- inventory ---------------------------------------------------------------
[ -s "$W/cache/inventory.json" ] && ok "collect writes cache/inventory.json" || bad "collect wrote no inventory"
is "claude: the four aliases" "$(inv '[.tools.claude.models[].id] | join(",")')" "fable,opus,sonnet,haiku"
is "claude: available with its version" "$(inv '.tools.claude.available | tostring') $(inv '.tools.claude.version')" "true 2.1.999 (Claude Code)"
is "agy: every model line is read, the progress line is not" "$(inv '.tools.agy.models | length')" "19"
is "agy: the id splits into family and effort" "$(inv '.tools.agy.models[0] | .id + " " + .family + " " + .effort')" "gemini-4-neon-high gemini-4-neon high"
is "agy: the label is kept" "$(inv '.tools.agy.models[0].label')" "Gemini 4 Neon (High)"
is "agy: a dot in the id becomes a hyphen in the family" "$(inv '[.tools.agy.models[] | select(.id == "gemini-3.8-flash-low")][0].family')" "gemini-3-8-flash"
is "agy: another vendor's model through agy keeps that vendor's family" "$(inv '[.tools.agy.models[] | select(.id == "claude-opus-5-5-high")][0].family')" "opus-5-5"
is "agy: an id with no effort suffix has none" "$(inv '[.tools.agy.models[] | select(.id == "gemini-pro-orchestrator-neon")][0].effort')" "null"
is "agy: the version" "$(inv '.tools.agy.version')" "agy 1.2.99"
is "codex: only models the catalog lists, and not past their retirement" "$(inv '[.tools.codex.models[].id] | join(",")')" "gpt-6-luna,gpt-5.6-terra"
is "codex: the efforts the model supports" "$(inv '.tools.codex.models[1].efforts | join(",")')" "medium,high"
is "codex: the default effort" "$(inv '.tools.codex.models[0].default_effort')" "medium"
is "fm: available when its binary is there" "$(inv '.tools.fm.available | tostring')" "true"
is "fm: one on-device model" "$(inv '.tools.fm.models[0].id')" "system"
is "tier: the top Claude model is frontier" "$(inv '[.tools.claude.models[] | select(.id == "fable")][0].tier')" "frontier"
is "tier: a mid-scored model is medium" "$(inv '[.tools.claude.models[] | select(.id == "haiku")][0].tier')" "medium"
is "tier: a model nobody scored is unranked" "$(inv '[.tools.agy.models[] | select(.id == "gemini-pro-orchestrator-neon")][0].tier')" "unranked"
is "show --json is the cache" "$(python3 "$FLEET" inventory show --json | jq -r '.tools.agy.models | length')" "19"
case "$(python3 "$FLEET" inventory show)" in *"gemini-4-neon-high"*"effort high"*) ok "show prints each model with its effort" ;; *) bad "show lists no agy model" ;; esac

cp "$W/cache/inventory.json" "$W/inventory.good"
STUB_AGY_FAIL=1 python3 "$FLEET" inventory collect >/dev/null 2>&1
is "a failed agy read keeps the last good model list" "$(inv '.tools.agy.models | length')" "19"
is "...and marks it stale" "$(inv '.tools.agy.stale | tostring')" "true"
python3 "$FLEET" inventory collect >/dev/null 2>&1
is "the next good read clears it" "$(inv '.tools.agy.stale | tostring')" "null"
FLEET_FM_BIN="$W/bin/none" python3 "$FLEET" inventory collect >/dev/null 2>&1
is "fm: absent when its binary is" "$(inv '.tools.fm.available | tostring')" "false"
FLEET_AGY_BIN="$W/bin/none" python3 "$FLEET" inventory collect >/dev/null 2>&1
is "agy: absent when its binary is, with no models" "$(inv '(.tools.agy.available | tostring) + " " + (.tools.agy.models | length | tostring)')" "false 0"
python3 "$FLEET" inventory collect >/dev/null 2>&1
rm -f "$W/cache/inventory.json"
is "with no cache, show reads the local files only: Claude aliases" "$(python3 "$FLEET" inventory show --json | jq -r '.tools.claude.models | length')" "4"
is "...and never runs agy models" "$(python3 "$FLEET" inventory show --json | jq -r '.tools.agy.models | length')" "0"
[ ! -e "$W/cache/inventory.json" ] && ok "...and does not write the cache" || bad "show wrote the cache"
python3 "$FLEET" inventory bogus >/dev/null 2>&1; is "inventory: an unknown action is a usage error" "$?" "2"
python3 "$FLEET" inventory collect >/dev/null 2>&1

# -- agy is asked for its models only through agy-profile, for an automatic account ---
# A signed-out agy opens a browser sign-in and waits, and `fleet inventory collect`
# runs at every switch and every login, so agy is called only for an account that is
# signed in (the cheap probe: a profile's token file by existence, the real home's
# keychain item by attributes only) and that `agy-profile check` passes. The owner's
# rule is "all except the primary account, keep that manual": the by-hand primary is
# never started, whatever its keychain says. HOME is the scratch one from world.sh,
# so the owner's own agy profiles are not candidates.
col() { python3 "$FLEET" inventory collect >/dev/null 2>&1; }
TOKEN="$W/home/.agy-profiles/secondary/.gemini/antigravity-cli/antigravity-oauth-token"
rm -f "$W/agy.calls" "$W/security.calls" "$W/agy-profile.calls"
rm -f "$TOKEN"
col
is "the by-hand primary is signed in (keychain) but the profile is signed out: agy models is never run" "$(cat "$W/agy.calls" 2>/dev/null)" ""
is "...agy-profile was not started either, and the keychain was not even asked about the primary" "$(cat "$W/agy-profile.calls" 2>/dev/null)$(cat "$W/security.calls" 2>/dev/null)" ""
is "...the last good model list is kept, marked stale" "$(inv '.tools.agy.models | length') $(inv '.tools.agy.stale')" "19 true"
is "...and says why" "$(inv '.tools.agy.error')" "no automatic agy account passed agy-profile check (secondary: signed out); agy was not called"
is "...agy is still available, so a route can use the kept list" "$(inv '.tools.agy.available | tostring')" "true"
is "...and the version, which asks nothing of an account, is still read" "$(inv '.tools.agy.version')" "agy 1.2.99"
: > "$TOKEN"
col
is "a signed-in automatic profile is checked, then agy models runs through agy-profile as that profile's HOME" "$(cat "$W/agy-profile.calls")" "check secondary --json
run secondary -- models"
is "...agy ran under the profile's HOME and nowhere else" "$(cat "$W/agy.calls")" "models HOME=$W/home/.agy-profiles/secondary"
is "...and the list is fresh again" "$(inv '.tools.agy.models | length') $(inv '.tools.agy.stale')" "19 null"
rm -f "$W/agy.calls" "$W/agy-profile.calls"
echo "identity-shared:primary" > "$W/check-refuse.secondary"
col
is "a profile that agy-profile check refuses (shared with the primary) is not started" "$(cat "$W/agy.calls" 2>/dev/null)" ""
is "...only the check was asked" "$(cat "$W/agy-profile.calls")" "check secondary --json"
is "...the last good list stands, stale" "$(inv '.tools.agy.models | length') $(inv '.tools.agy.stale')" "19 true"
is "...and the error names the reason and the other account" "$(inv '.tools.agy.error')" "no automatic agy account passed agy-profile check (secondary: agy-profile check refused (identity-shared with primary)); agy was not called"
rm -f "$W/check-refuse.secondary" "$W/agy.calls" "$W/agy-profile.calls"
# The first automatic account that passes is the one used, in declaration order.
jq '.agy += [{"name": "tertiary", "home": "~/.agy-profiles/tertiary", "automatic": true}]' "$W/config/accounts.json" > "$W/accounts.two"
cp "$W/config/accounts.json" "$W/accounts.keep"; cp "$W/accounts.two" "$W/config/accounts.json"
mkdir -p "$W/home/.agy-profiles/tertiary/.gemini/antigravity-cli"; : > "$W/home/.agy-profiles/tertiary/.gemini/antigravity-cli/antigravity-oauth-token"
echo "identity-mismatch" > "$W/check-refuse.secondary"
col
is "the first automatic account is refused: the next one that passes is used" "$(cat "$W/agy.calls")" "models HOME=$W/home/.agy-profiles/tertiary"
is "...and the by-hand primary stays out of it" "$(grep -c 'primary' "$W/agy-profile.calls")" "0"
rm -f "$W/check-refuse.secondary" "$W/agy.calls" "$W/agy-profile.calls"
# Only by-hand accounts declared: nothing may start.
jq '.agy |= map(.automatic = false)' "$W/accounts.keep" > "$W/config/accounts.json"
col
is "with every declared agy account by hand, agy is never started" "$(cat "$W/agy.calls" 2>/dev/null)$(cat "$W/agy-profile.calls" 2>/dev/null)" ""
is "...and the error says no automatic account passed" "$(inv '.tools.agy.error')" "no automatic agy account passed agy-profile check; agy was not called"
cp "$W/accounts.keep" "$W/config/accounts.json"
# agy-profile cannot be found: agy is not started without it.
FLEET_AGY_PROFILE_BIN="$W/bin/none" python3 "$FLEET" inventory collect >/dev/null 2>&1
is "without an agy-profile, agy is not started" "$(cat "$W/agy.calls" 2>/dev/null)" ""
is "...and the error says so" "$(inv '.tools.agy.error')" "no automatic agy account passed agy-profile check (secondary: agy-profile not found); agy was not called"
# No agy account declared at all (the work Mac, a fresh Mac): the real home is the one login there is,
# tested with the keychain probe and started directly, exactly as before.
jq '.agy = []' "$W/accounts.keep" > "$W/config/accounts.json"
rm -f "$W/agy.calls" "$W/agy-profile.calls" "$W/security.calls"
: > "$W/signed-out"
col
is "no agy account declared, signed out: agy models is never run" "$(cat "$W/agy.calls" 2>/dev/null)" ""
is "...the keychain was asked about the item, by attributes only" "$(cat "$W/security.calls")" "find-generic-password -s gemini -a antigravity"
is "...and the old error stands" "$(inv '.tools.agy.error')" "signed out; agy was not called"
rm -f "$W/signed-out" "$W/agy.calls"
col
is "no agy account declared, signed in on the real home: agy models runs there, directly" "$(cat "$W/agy.calls")" "models HOME=$W/home"
is "...not through agy-profile" "$(cat "$W/agy-profile.calls" 2>/dev/null)" ""
is "...and the list is fresh" "$(inv '.tools.agy.models | length') $(inv '.tools.agy.stale')" "19 null"
cp "$W/accounts.keep" "$W/config/accounts.json"
rm -f "$W/agy.calls" "$W/agy-profile.calls" "$W/security.calls"
col

# -- the seed ----------------------------------------------------------------
SEED="$REPO/fleet-ranking.seed.json"
is "the seed is dated 2026-11-30" "$(jq -r '.date' "$SEED")" "2026-11-30"
is "every source carries its name and date" "$(jq -r '[.sources[] | .name and .date] | all | tostring' "$SEED")" "true"
is "Artificial Analysis: ten models" "$(jq -r '.sources.aa_index.entries | length' "$SEED")" "10"
is "Terminal-Bench: eleven tool and model pairs, each naming a tool" "$(jq -r '[.sources.terminal_bench.entries[] | .tool] | map(select(. != null)) | length' "$SEED")" "11"
is "LMArena WebDev: six models" "$(jq -r '.sources.lmarena_webdev.entries | length' "$SEED")" "6"
is "seed: Fable 5.2 scores 65 on the Intelligence Index" "$(jq -r '.sources.aa_index.entries[] | select(.model == "Fable 5.2") | .score' "$SEED")" "65"
is "seed: agy with Gemini 4 Carbon scores 64.5 on Terminal-Bench" "$(jq -r '.sources.terminal_bench.entries[] | select(.tool == "agy" and .model == "Gemini 4 Carbon") | .score' "$SEED")" "64.5"
is "seed: Opus 5.5 scores 1820 on LMArena WebDev" "$(jq -r '.sources.lmarena_webdev.entries[] | select(.model == "Opus 5.5") | .score' "$SEED")" "1820"

# -- the ranking ---------------------------------------------------------------
is "think: the Intelligence Index decides, Fable first" "$(rk '.roles.think.candidates[0] | .model + " " + (.score | tostring)')" "fable 65"
is "think: the source and its date are on the candidate" "$(rk '.roles.think.candidates[0] | .source + ", " + .date')" "Artificial Analysis Intelligence Index, 2026-11-30"
is "implement: Terminal-Bench decides, a tool and a model" "$(rk '.roles.implement.candidates[2] | .tool + " " + .model + " " + (.score | tostring)')" "agy gemini-4-carbon-high 64.5"
is "implement: the same model scores differently per tool (Opus under Claude Code)" "$(rk '[.roles.implement.candidates[] | select(.tool == "claude" and .model == "opus")][0].score')" "65.8"
is "implement: ...and under agy it has no Terminal-Bench entry, so the Index stands in" "$(rk '[.roles.implement.candidates[] | select(.tool == "agy" and .model == "claude-opus-5-5-high")][0] | (.score | tostring) + " " + .source')" "59 Artificial Analysis Intelligence Index"
is "ui: LMArena decides, read on its declared scale" "$(rk '.roles.ui.candidates[0] | .model + " " + (.score | tostring)')" "fable 80.5"
is "explore: weakest first among those above the floor" "$(rk '[.roles.explore.candidates[] | select(.eligible and .ranked)][0] | .tool + " " + .model')" "agy gemini-4-argon-low"
is "explore: low effort picks the low id of an agy family" "$(rk '[.roles.explore.candidates[] | select(.model == "gemini-4-neon-low")] | length')" "1"
is "think: high effort picks the high id" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-4-neon")][0].model')" "gemini-4-neon-high"
is "an effort the model lacks falls back to the nearest below" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-4-hydrogen")][0] | .model + " " + .effort')" "gemini-4-hydrogen-high high"
is "codex: an effort the model lacks falls back to its default" "$(rk '[.roles.think.candidates[] | select(.model == "gpt-5.6-terra")][0].effort')" "high"
is "agy: the candidate carries every effort's id" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-4-neon")][0].ids | keys | join(",")')" "high,low,medium,xhigh"
is "below the floor: listed, flagged, after the eligible ones" "$(rk '[.roles.think.candidates[] | select(.eligible | not)][0].model')" "haiku"
is "trivial: the on-device model first, whatever the scores" "$(rk '.roles.trivial.candidates[0] | .tool + " " + (.pinned | tostring)')" "fm true"
is "--role narrows the answer" "$(rank --role review | jq -r '.roles | keys | join(",")')" "review"
is "--tool narrows the candidates" "$(rank --role think --tool codex | jq -r '[.roles.think.candidates[].tool] | unique | join(",")')" "codex"
case "$(python3 "$FLEET" rank show)" in *"seed dated 2026-11-30"*"think"*) ok "show prints the seed date and each role" ;; *) bad "show text is missing the seed date or a role" ;; esac

# A model the seed has no entry for is unranked, beside its family.
is "unranked: an orchestrator model is placed beside the Gemini it is nearest to" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-pro-orchestrator-neon")][0] | (.ranked | tostring) + " " + .placed_beside')" "false agy gemini-4-neon"
is "unranked: ...directly after it in the list" "$(rk '[.roles.think.candidates[].family] | index("gemini-pro-orchestrator-neon") - index("gemini-4-neon")')" "1"
jq '.tools.agy.models += [{"id":"gemini-4-quartz-high","family":"gemini-4-quartz","effort":"high","tier":"unranked"}]' "$W/inventory.good" > "$W/cache/inventory.json"
is "a new model nobody scored is listed as unranked" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-4-quartz")][0] | .ranked | tostring')" "false"
is "...beside the weakest of its nearest family, so it never outranks a known model" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-4-quartz")][0].placed_beside')" "agy gemini-4-argon"
is "...in the block of unranked models that follows that model" "$(rk '[.roles.think.candidates[].family] as $f | .roles.think.candidates[($f | index("gemini-4-argon")) + 1 : ($f | index("gemini-4-quartz")) + 1] | map(.ranked | not) | all | tostring')" "true"
jq '.tools.agy.models += [{"id":"mystery-1-high","family":"mystery-1","effort":"high","tier":"unranked"}]' "$W/inventory.good" > "$W/cache/inventory.json"
is "a model with no family in the seed has no score and no place" "$(rk '[.roles.think.candidates[] | select(.family == "mystery-1")][0] | (.score | tostring) + " " + (.eligible | tostring)')" "null false"
is "...and is last" "$(rk '.roles.think.candidates[-1].family')" "mystery-1"
cp "$W/inventory.good" "$W/cache/inventory.json"

# A rename on the vendor's side costs the match and nothing else.
jq '.tools.agy.models |= map(.id |= sub("gemini-4-carbon"; "gemini-5-carbon") | .family |= sub("gemini-4-carbon"; "gemini-5-carbon"))' "$W/inventory.good" > "$W/cache/inventory.json"
is "a renamed model: still listed" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-5-carbon")] | length')" "1"
is "...unranked now" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-5-carbon")][0].ranked | tostring')" "false"
is "...and the other models' scores are untouched" "$(rk '[.roles.think.candidates[] | select(.family == "gemini-4-neon")][0].score')" "62"
cp "$W/inventory.good" "$W/cache/inventory.json"

# -- the cache and refresh --------------------------------------------------------
python3 "$FLEET" rank refresh >/dev/null; is "rank refresh succeeds with no run records at all" "$?" "0"
[ -s "$W/cache/ranking.json" ] && ok "refresh writes cache/ranking.json" || bad "refresh wrote no ranking"
is "...with no demotions" "$(jq -r '.demotions | length' "$W/cache/ranking.json")" "0"
jq '.roles.think.candidates[0].score = 1' "$W/cache/ranking.json" > "$W/r.json" && mv "$W/r.json" "$W/cache/ranking.json"
is "a cached ranking is used while its inputs are the current ones" "$(rk '.roles.think.candidates[0].score')" "1"
jq '.tools.agy.models += [{"id":"gemini-4-quartz-high","family":"gemini-4-quartz","effort":"high","tier":"unranked"}]' "$W/inventory.good" > "$W/cache/inventory.json"
is "...and rebuilt when the inventory moved" "$(rk '.roles.think.candidates[0].score')" "65"
cp "$W/inventory.good" "$W/cache/inventory.json"

cat > "$W/runs.json" <<'JSON'
{"runs": [
 {"role": "implement", "tool": "claude", "account": "personal", "model": "sonnet", "effort": "high", "checks_passed": false},
 {"role": "implement", "tool": "claude", "account": "personal", "model": "sonnet", "effort": "high", "checks_passed": false},
 {"role": "implement", "tool": "claude", "account": "extended", "model": "sonnet", "effort": "high", "checks_passed": true},
 {"role": "implement", "tool": "claude", "account": "extended", "model": "sonnet", "effort": "high", "checks_passed": false},
 {"role": "implement", "tool": "claude", "model": "opus", "checks_passed": true},
 {"role": "implement", "tool": "claude", "model": "opus", "checks_passed": true},
 {"role": "implement", "tool": "claude", "model": "opus", "checks_passed": false},
 {"role": "implement", "tool": "claude", "model": "fable", "checks_passed": false},
 {"role": "implement", "tool": "claude", "model": "fable", "checks_passed": false},
 {"role": "explore", "tool": "claude", "model": "haiku", "checks_passed": null},
 {"role": "explore", "tool": "claude", "model": "haiku", "checks_passed": null},
 {"role": "explore", "tool": "claude", "model": "haiku", "checks_passed": null},
 {"role": "implement", "tool": "agy", "model": "gemini-4-neon-high", "checks_passed": 0},
 {"role": "implement", "tool": "agy", "model": "gemini-4-neon-medium", "checks_passed": 0},
 {"role": "implement", "tool": "agy", "model": "gemini-4-neon-low", "checks_passed": 0}]}
JSON
export FLEET_FAKE_RUN_LIST="$W/runs.json"
python3 "$FLEET" rank refresh >/dev/null
is "refresh: a model whose checks keep failing for a role is demoted (four runs, three failed)" "$(rk '[.roles.implement.candidates[] | select(.tool == "claude" and .model == "sonnet")][0] | (.score | tostring) + " " + (.demoted.failed | tostring)')" "48.9 3"
is "refresh: a model that mostly passes is not" "$(rk '[.roles.implement.candidates[] | select(.tool == "claude" and .model == "opus")][0].demoted | tostring')" "null"
is "refresh: a model with fewer than three checked runs is not" "$(rk '[.roles.implement.candidates[] | select(.tool == "claude" and .model == "fable")][0].demoted | tostring')" "null"
is "refresh: runs that checked nothing count for nothing" "$(rk '[.roles.explore.candidates[] | select(.tool == "claude" and .model == "haiku")][0].demoted | tostring')" "null"
is "refresh: agy runs match by family whatever the effort" "$(rk '[.roles.implement.candidates[] | select(.family == "gemini-4-neon")][0] | (.score | tostring) + " " + (.demoted.runs | tostring)')" "46.2 3"
is "refresh: a demotion is for the role it was earned in" "$(rk '[.roles.think.candidates[] | select(.model == "sonnet")][0].score')" "55"
is "refresh: the demotion shows in show" "$(python3 "$FLEET" rank show --role implement | grep -c 'demoted 15 points')" "2"
is "refresh: the ranking changes the route (Sonnet is no longer within the margin)" "$(
  printf '{"accounts": [{"tool": "claude", "account": "personal", "automatic": true, "state": "on-pace", "windows": {}, "families": {}}]}\n' > "$W/q.json"
  FLEET_FAKE_QUOTA_ORDER="$W/q.json" python3 "$FLEET" route --role implement --json | jq -r '.model')" "opus"
# A new inventory carries the young demotions until the next refresh.
jq '.tools.agy.models += [{"id":"gemini-4-quartz-high","family":"gemini-4-quartz","effort":"high","tier":"unranked"}]' "$W/inventory.good" > "$W/cache/inventory.json"
is "an inventory change keeps the last refresh's demotions" "$(rk '[.roles.implement.candidates[] | select(.tool == "claude" and .model == "sonnet")][0].demoted.penalty')" "15"
cp "$W/inventory.good" "$W/cache/inventory.json"
echo '[]' > "$W/runs.json"
python3 "$FLEET" rank refresh >/dev/null
is "refresh: with no failing runs the demotions go" "$(jq -r '.demotions | length' "$W/cache/ranking.json")" "0"
printf 'not json\n' > "$W/runs.json"
python3 "$FLEET" rank refresh >/dev/null; is "refresh: unreadable run records are no records, not a failure" "$?" "0"
unset FLEET_FAKE_RUN_LIST
python3 "$FLEET" rank bogus >/dev/null 2>&1; is "rank: an unknown action is a usage error" "$?" "2"

# shellcheck disable=SC2154  # pass and fail are counted in fixtures/world.sh
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
