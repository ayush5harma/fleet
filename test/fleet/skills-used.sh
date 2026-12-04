#!/usr/bin/env bash
#
# fleet skills-used against a scratch set of transcripts. Offline: nothing under
# the owner's home is read or written.
#
#   bash test/fleet/skills-used.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="" FLEET_NOW=1790000000
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
jqs() { jq -r "$1" "$2"; }

P="$W/projects"
mkdir -p "$P/-proj-a" "$P/-proj-b" "$P/-proj-old"

# tool_use line: id, tool, input json
use()  { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"CANARY-TEXT-9917"},{"type":"tool_use","id":"%s","name":"%s","input":%s}]}}\n' "$1" "$2" "$3"; }
slash() { printf '{"type":"user","message":{"role":"user","content":"<command-message>%s</command-message>\\n<command-name>/%s</command-name>"}}\n' "$1" "$1"; }

{
  use t1 Skill '{"skill":"ecc:python-patterns"}'
  use t2 Skill '{"skill":"ecc:python-patterns"}'
  use t3 Skill '{"skill":"swiftui-liquid-glass"}'
  use t4 Agent '{"subagent_type":"reviewer","description":"CANARY-DESC-4411","prompt":"CANARY-PROMPT-2208"}'
  use t5 Task  '{"subagent_type":"Explore","prompt":"x"}'
  use t6 Agent '{"description":"no type given"}'
  use t7 Skill '{"skill":"bad name with spaces CANARY-NAME-5530"}'
  slash dev-task
  slash ecc:plan
  # A tool DEFINITION listing carries the name but is no invocation.
  printf '{"type":"system","tools":[{"name":"Skill","description":"Invoke a skill"},{"name":"Agent","description":"x"}]}\n'
  # The same invocation replayed by a resumed session (same id) counts once.
  use t1 Skill '{"skill":"ecc:python-patterns"}'
  # Text that merely quotes the marker is not a typed command.
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"see <command-name>/not-a-command</command-name>"}]}}\n'
  printf 'this line is not json "name":"Skill"\n'
} > "$P/-proj-a/s1.jsonl"
{
  use u1 Skill '{"skill":"ecc:python-patterns"}'
  use u2 Agent '{"subagent_type":"ecc:code-reviewer"}'
} > "$P/-proj-b/s2.jsonl"
# Older than the window: must not count at 30 days, must at 90.
use o1 Skill '{"skill":"old-skill"}' > "$P/-proj-old/s3.jsonl"
python3 - "$P" "$FLEET_NOW" <<'EOF'
import os, sys
root, now = sys.argv[1], int(sys.argv[2])
os.utime(os.path.join(root, "-proj-a/s1.jsonl"), (now - 86400, now - 86400))
os.utime(os.path.join(root, "-proj-b/s2.jsonl"), (now - 5 * 86400, now - 5 * 86400))
os.utime(os.path.join(root, "-proj-old/s3.jsonl"), (now - 60 * 86400, now - 60 * 86400))
EOF
# A second root that is a link to the first, as ~/.claude-personal/projects is.
ln -s "$P" "$W/projects-link"

run() { python3 "$FLEET" skills-used --projects-dir "$P" --projects-dir "$W/projects-link" "$@"; }

out="$(run --days 30 --json)"; is "the run succeeds" "$?" "0"
printf '%s\n' "$out" > "$W/out.json"
is "a skill is counted once per invocation id" "$(jqs '.skills["ecc:python-patterns"]' "$W/out.json")" "3"
is "a plain skill is counted" "$(jqs '.skills["swiftui-liquid-glass"]' "$W/out.json")" "1"
is "a replayed id is not counted twice" "$(jqs '.skills["ecc:python-patterns"]' "$W/out.json")" "3"
is "a name that is not an identifier becomes (other)" "$(jqs '.skills["(other)"]' "$W/out.json")" "1"
is "agent types come from Agent and Task" "$(jqs '[.agents.reviewer, .agents.Explore] | join(",")' "$W/out.json")" "1,1"
is "a prefixed agent type keeps its prefix" "$(jqs '.agents["ecc:code-reviewer"]' "$W/out.json")" "1"
is "an Agent call with no subagent_type is not guessed" "$(jqs '.agents | length' "$W/out.json")" "3"
is "typed commands are counted" "$(jqs '[.slash["dev-task"], .slash["ecc:plan"]] | join(",")' "$W/out.json")" "1,1"
is "quoted marker text is not a command" "$(jqs '.slash | has("not-a-command")' "$W/out.json")" "false"
is "a tool definition is not an invocation" "$(jqs '.skills | has("Skill")' "$W/out.json")" "false"
is "a file older than the window is not read" "$(jqs '.skills | has("old-skill")' "$W/out.json")" "false"
is "the linked root is not scanned twice" "$(jqs '.files_scanned' "$W/out.json")" "2"
is "a run inside the bound is not partial" "$(jqs '.partial' "$W/out.json")" "false"
is "90 days reaches the older file" "$(run --days 90 --json | jq -r '.skills["old-skill"]')" "1"

for canary in CANARY-TEXT-9917 CANARY-DESC-4411 CANARY-PROMPT-2208 CANARY-NAME-5530; do
  if run --days 30 | grep -q "$canary" || grep -rq "$canary" "$W/cache" "$W/out.json"; then
    bad "transcript content never reaches the output or the cache ($canary)"
  else ok "transcript content never reaches the output or the cache ($canary)"; fi
done
text="$(run --days 30)"
case "$text" in *"ecc:python-patterns"*) ok "the text form names a skill and its count" ;; *) bad "the text form names a skill and its count" ;; esac
[ -f "$W/cache/skills-used.json" ] && ok "cache/skills-used.json is written" || bad "cache/skills-used.json is written"
is "and holds the same numbers" "$(jqs '.skills["ecc:python-patterns"]' "$W/cache/skills-used.json")" "3"

run --days 30 --max-seconds 0 --json > "$W/partial.json"
is "a zero time bound stops at once and says so" "$(jqs '[.partial, .files_scanned] | join(",")' "$W/partial.json")" "true,0"

run --days 0 >/dev/null 2>&1; is "--days 0 is a usage error" "$?" "2"
run --bogus >/dev/null 2>&1; is "an unknown option is a usage error" "$?" "2"
python3 "$FLEET" skills-used --projects-dir "$W/no-such-dir" --json | jq -e '.files_scanned == 0' >/dev/null
is "a missing transcript folder is an empty result, not an error" "$?" "0"

# The keep-list: FILE is this host's own usage (hosts/<host>/claude-skills-keep.json
# in the checkout) and a rewrite replaces it whole. The shared `always` list
# is another file, hand-edited: since the command replaces FILE whole, it
# refuses one that holds `always` (or `hosts`, the shape before 2026-12-03)
# rather than drop the hand-kept names.
K="$W/hosts/hostA/claude-skills-keep.json"; mkdir -p "$(dirname "$K")"
SHARED="$W/claude-skills-keep.json"
printf '{"always":{"skills":["my-hand-added"],"agents":[],"slash":[]}}\n' > "$SHARED"
run --days 30 --write-keep-list "$K" >/dev/null
is "the keep-list records this host's usage" "$(jqs '.skills["swiftui-liquid-glass"]' "$K")" "1"
is "and when it was scanned, over how many days" "$(jqs '[.days, (.scanned_on | type), (.partial | type)] | join(",")' "$K")" "30,string,boolean"
is "it holds no always list and no other host" "$(jqs '[has("always"), has("hosts")] | join(",")' "$K")" "false,false"
run --days 90 --write-keep-list "$K" >/dev/null
is "a rewrite replaces it" "$(jqs '[.days, (.skills | has("old-skill"))] | join(",")' "$K")" "90,true"
refusal() { # refusal LABEL FILE WORD: FILE as the target is refused, WORD named, FILE left as it was
  local before err rc
  before="$(cat "$2")"
  err="$(run --days 30 --write-keep-list "$2" 2>&1 >/dev/null)"; rc=$?
  is "$1 as FILE is refused" "$([ "$rc" -ne 0 ] && echo refused || echo "rc=$rc")" "refused"
  case "$err" in *"$3"*) ok "and the message names \`$3\`" ;; *) bad "and the message names \`$3\` (got: $err)" ;; esac
  is "and it is left byte for byte" "$(cat "$2")" "$before"
}
refusal "the shared list" "$SHARED" always
OLD_SHAPE="$W/every-host.json"; printf '{"hosts":{"hostA":{"skills":{"x":1}}}}\n' > "$OLD_SHAPE"
refusal "a file that lists hosts" "$OLD_SHAPE" hosts
BOTH="$W/hosts/hostA/mixed.json"; printf '{"always":{"skills":[]},"skills":{"x":1}}\n' > "$BOTH"
refusal "a usage file someone added \`always\` to" "$BOTH" always
# A mistyped host must not become a new host folder with exit 0.
run --days 30 --write-keep-list "$W/hosts/hostTypo/claude-skills-keep.json" >/dev/null 2>"$W/typo.err"; rc=$?
is "a host folder that does not exist is refused" "$([ "$rc" -ne 0 ] && echo refused || echo "rc=$rc")" "refused"
is "and is not created" "$([ -e "$W/hosts/hostTypo" ] && echo made || echo absent)" "absent"
if grep -q "hostTypo" "$W/typo.err"; then ok "and the message names the folder"; else bad "and the message names the folder (got: $(cat "$W/typo.err"))"; fi
# A file that is not JSON is this command's to replace: a half-written usage file must not need a hand.
printf 'not json' > "$W/hosts/hostA/broken.json"
run --days 30 --write-keep-list "$W/hosts/hostA/broken.json" >/dev/null 2>&1
is "a target that does not parse is replaced" "$(jqs '.days' "$W/hosts/hostA/broken.json" 2>/dev/null)" "30"
if grep -q "CANARY" "$K"; then bad "the keep-list holds names and counts only"; else ok "the keep-list holds names and counts only"; fi
is "the keep-list is valid JSON a Nix builtins.fromJSON can read" "$(jq -e 'type == "object"' "$K" >/dev/null 2>&1; echo $?)" "0"

# The committed files have the shape claude-dev.nix reads: one shared list,
# and one file of usage in the folder of each host that has measured itself.
COMMITTED="$REPO/claude-skills-keep.json"
is "the committed shared list parses" "$(jq -e 'type == "object"' "$COMMITTED" >/dev/null 2>&1; echo $?)" "0"
is "it has an always section with skills and agents" "$(jqs '[.always.skills, .always.agents] | map(type) | join(",")' "$COMMITTED")" "array,array"
is "it names no host" "$(jqs 'has("hosts")' "$COMMITTED")" "false"
is "the fleet's own agents are on it by name" "$(jqs '[.always.agents[] | select(. == "reviewer" or . == "worktree-implementer" or . == "verifier" or . == "Explore")] | length' "$COMMITTED")" "4"
n_host=0
for f in "$REPO"/hosts/*/claude-skills-keep.json; do
  [ -f "$f" ] || continue
  n_host=$((n_host + 1))
  is "a host's file holds nothing but names and counts ($n_host)" "$(jqs '[.skills, .agents, .slash | to_entries[] | .value | type] | unique | join(",")' "$f")" "number"
done
# The measurements live in the owner's host folders, which the exported tree
# (no public-tree.json: the export deletes it) does not carry (2026-12-04, #301).
if [ "$n_host" -ge 1 ]; then ok "at least one host has measured itself"
elif [ ! -f "$REPO/public-tree.json" ]; then printf '  SKIP  at least one host has measured itself: the exported tree carries no host folder of the owner\n'
else bad "at least one host has measured itself"; fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
