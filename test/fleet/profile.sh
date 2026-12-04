#!/usr/bin/env bash
#
# `fleet profile`: which MCP servers, skills, rules and memory lines a task
# needs. Offline: the registry is a fixture the test writes (plus, for the last
# group, the committed one with the test layer folded in), the memory index is a fixture behind
# FLEET_FAKE_MEMORY_INDEX, and git runs only against repos built under mktemp.
#
#   bash test/fleet/profile.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="" FLEET_HOST="testhost"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
# Point the memory call at a fixture unless a case says otherwise: without it the
# command would run the real `fleet memory index` of whichever package is built.
export FLEET_FAKE_MEMORY_INDEX="$W/none.json"
mkdir -p "$W/config" "$W/cache"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
prof() { python3 "$FLEET" profile "$@" --json 2>"$W/stderr"; }
# jqv <json> <filter>: one value out of the answer.
jqv() { printf '%s' "$1" | jq -c "$2"; }

cat > "$W/config/mcp-registry.json" <<'JSON'
{
  "policy": {"approval": "approve"},
  "servers": [
    {"id": "docs", "kind": "stdio", "command": "x", "purpose": "docs",
     "signals": {"keywords": ["wiki", "pull request"], "patterns": ["\\bDOC-\\d+\\b"], "repos": []}},
    {"id": "logs", "kind": "stdio", "command": "x", "purpose": "logs",
     "signals": {"keywords": [], "patterns": [], "repos": ["(?:^|[/:._-])observability(?:[/._-]|$)"]}},
    {"id": "broken", "kind": "stdio", "command": "x", "purpose": "a bad pattern must not stop the rest",
     "signals": {"keywords": ["zebra"], "patterns": ["(unclosed"], "repos": ["[bad"]}},
    {"id": "money", "kind": "stdio", "command": "x", "host": "testhost", "purpose": "one named Mac only",
     "signals": {"keywords": ["portfolio"], "patterns": [], "repos": []}},
    {"id": "ledger", "kind": "stdio", "command": "x", "role": "personal", "purpose": "personal Macs only",
     "signals": {"keywords": ["ledger"], "patterns": [], "repos": []}},
    {"id": "typo", "kind": "stdio", "command": "x", "role": null, "purpose": "a role that is not one",
     "signals": {"keywords": ["quokka"], "patterns": [], "repos": []}},
    {"id": "typo2", "kind": "stdio", "command": "x", "host": "", "purpose": "a host that is not one",
     "signals": {"keywords": ["quokka"], "patterns": [], "repos": []}},
    {"id": "nosignals", "kind": "stdio", "command": "x", "purpose": "no signals key at all"},
    "not-a-server"
  ]
}
JSON

task() { printf '%s\n' "$1" > "$W/task.txt"; }

# A repo whose git remote names the repo, one whose path does, and one that matches nothing.
mkdir -p "$W/repo-remote" "$W/observability-x" "$W/plain"
git -C "$W/repo-remote" init -q 2>/dev/null
git -C "$W/repo-remote" remote add origin https://github.com/acme/observability-stack.git

# ── keywords ──────────────────────────────────────────────────────────────────
task "Update the wiki page for onboarding"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "a keyword in the task selects its server" "$(jqv "$out" .mcp)" '["docs"]'
is "matched names the signal that chose the server" "$(jqv "$out" .matched)" '[{"server":"docs","signal":"keyword:wiki"}]'
task "WIKI"; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "a keyword matches in either case" "$(jqv "$out" .mcp)" '["docs"]'
task "Read about wikipedia and the wikis"; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "a keyword is a whole word: wikipedia and wikis do not match" "$(jqv "$out" .mcp)" '[]'
printf 'open the pull\n  request again\n' > "$W/task.txt"; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "a two-word keyword matches across a line break" "$(jqv "$out" .mcp)" '["docs"]'

# ── patterns ──────────────────────────────────────────────────────────────────
task "Please look at DOC-123 today"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "a pattern in the task selects its server" "$(jqv "$out" .mcp)" '["docs"]'
is "matched carries the pattern text" "$(jqv "$out" '.matched[0].signal')" '"pattern:\\bDOC-\\d+\\b"'
task "the doc-123 file and DOC-x"; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "a pattern is case-sensitive unless it says (?i)" "$(jqv "$out" .mcp)" '[]'

# ── repos ─────────────────────────────────────────────────────────────────────
out="$(prof --repo "$W/repo-remote")"; is "a repo pattern matches the git remote, with no task at all" "$(jqv "$out" .mcp)" '["logs"]'
is "and matched says repo" "$(jqv "$out" '.matched[0].signal | startswith("repo:")')" "true"
out="$(prof --repo "$W/observability-x")"; is "a repo pattern matches the path" "$(jqv "$out" .mcp)" '["logs"]'
out="$(prof --repo "$W/plain")"; is "no task and no repo match is an empty list" "$(jqv "$out" .mcp)" '[]'
is "and an empty matched list" "$(jqv "$out" .matched)" '[]'
task ""; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "an empty task file is the same" "$(jqv "$out" .mcp)" '[]'
out="$(prof --repo "$W/plain" --task-file "$W/absent.txt")"
is "an unreadable task file answers from the repo alone" "$(jqv "$out" .mcp)" '[]'
case "$(cat "$W/stderr")" in *"cannot read the task file"*) ok "and says so on stderr" ;; *) bad "and says so on stderr" ;; esac
task "the wiki"; out="$(prof --repo "$W/repo-remote" --task-file "$W/task.txt")"
is "task and repo signals add up, in registry order" "$(jqv "$out" .mcp)" '["docs","logs"]'
out="$(printf 'DOC-9\n' | prof --repo "$W/plain" --task-file -)"; is "the task can arrive on stdin" "$(jqv "$out" .mcp)" '["docs"]'

# ── a bad pattern, a host gate, a server with no signals ─────────────────────
task "a zebra named DOC-1"; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "a pattern that does not compile is skipped, the other signals still count" "$(jqv "$out" .mcp)" '["docs","broken"]'
case "$(cat "$W/stderr")" in *"does not compile"*) ok "and names it on stderr" ;; *) bad "and names it on stderr" ;; esac
task "my portfolio"; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "a server with a host gate is offered on that host" "$(jqv "$out" .mcp)" '["money"]'
out="$(FLEET_HOST=workhost prof --repo "$W/plain" --task-file "$W/task.txt")"; is "and not on another" "$(jqv "$out" .mcp)" '[]'
task "my ledger"
out="$(FLEET_ROLE=personal prof --repo "$W/plain" --task-file "$W/task.txt")"; is "a server with a role gate is offered on a Mac of that role" "$(jqv "$out" .mcp)" '["ledger"]'
out="$(FLEET_ROLE=work prof --repo "$W/plain" --task-file "$W/task.txt")"; is "and not on a Mac of the other role" "$(jqv "$out" .mcp)" '[]'
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "nor on a Mac that declares no role" "$(jqv "$out" .mcp)" '[]'
task "feed the quokka"
for r in personal work ""; do
  out="$(FLEET_ROLE="$r" prof --repo "$W/plain" --task-file "$W/task.txt")"; is "a gate that is present but empty closes the server (role '$r')" "$(jqv "$out" .mcp)" '[]'
done

# ── the answer's shape ────────────────────────────────────────────────────────
is "the answer has exactly the contract's keys" "$(jqv "$out" 'keys')" '["matched","mcp","memory","rules","skills"]'
is "rules is an empty list for now" "$(jqv "$out" .rules)" '[]'

# ── skills ────────────────────────────────────────────────────────────────────
is "no skills-used.json means no skills" "$(jqv "$out" .skills)" '[]'
printf '{"skills": ["review", "plan-refresh", "review"], "agents": ["Explore"]}\n' > "$W/cache/skills-used.json"
out="$(prof --repo "$W/plain")"; is "skills are the names in skills-used.json, once each" "$(jqv "$out" .skills)" '["review","plan-refresh"]'
printf '[{"name": "dev-task", "count": 3}, {"name": "handoff"}]\n' > "$W/cache/skills-used.json"
out="$(prof --repo "$W/plain")"; is "a list of objects with a name works too" "$(jqv "$out" .skills)" '["dev-task","handoff"]'
printf '{"review": 4, "dev-task": 1}\n' > "$W/cache/skills-used.json"
out="$(prof --repo "$W/plain")"; is "so does a map of name to count" "$(jqv "$out" .skills)" '["review","dev-task"]'
printf 'not json\n' > "$W/cache/skills-used.json"
out="$(prof --repo "$W/plain")"; is "an unreadable file means no skills, not an error" "$(jqv "$out" .skills)" '[]'
rm -f "$W/cache/skills-used.json"

# ── memory ────────────────────────────────────────────────────────────────────
cat > "$W/index.json" <<'JSON'
{"entries": [
  "- [proj42x-5206-backfill-prod-runbook](a.md) - How the PROJ42X-5206 a11y_score backfill was run on prod",
  {"name": "grafana-token", "description": "shared Grafana service account token rotation"},
  {"name": "utility-bill", "description": "Utility bill payment and cashback"},
  {"line": "- [photos-backup](p.md) - Apple Photos backup selection", "name": "photos-backup", "description": "Apple Photos backup selection"},
  "- [observability-images](o.md) - observability images are mirror builds"
]}
JSON
export FLEET_FAKE_MEMORY_INDEX="$W/index.json"
task "Run the a11y_score backfill for PROJ42X-5206 on prod"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "memory: lines that share words with the task are chosen" "$(jqv "$out" '.memory | length')" "1"
case "$(jqv "$out" '.memory[0]')" in *PROJ42X-5206*) ok "memory: the matching index line is returned whole" ;; *) bad "memory: the matching index line is returned whole" ;; esac
task "Rotate the shared grafana token"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "memory: an object entry is shown as name: description" "$(jqv "$out" .memory)" '["grafana-token: shared Grafana service account token rotation"]'
task "Pay the water bill"; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "memory: one shared word is not enough" "$(jqv "$out" .memory)" '[]'
task "Tidy the observability images"; out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "memory: two shared words are" "$(jqv "$out" '.memory | length')" "1"
task "something unrelated"; out="$(prof --repo "$W/observability-x" --task-file "$W/task.txt")"
is "memory: the repo name alone, one word, is not enough" "$(jqv "$out" .memory)" '[]'
task "Tidy images"; out="$(prof --repo "$W/observability-x" --task-file "$W/task.txt")"
is "memory: the repo name adds half a point to the task's word" "$(jqv "$out" '.memory | length')" "1"
printf 'not json\n' > "$W/index.json"; task "Run the a11y_score backfill for PROJ42X-5206 on prod"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "memory: an unreadable index means no memory, not an error" "$(jqv "$out" .memory)" '[]'
python3 - "$W/index.json" <<'PY'
import json, sys
json.dump(["- [n%d](n.md) - backfill prod runbook step %d" % (i, i) for i in range(12)], open(sys.argv[1], "w"))
PY
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "memory: at most five lines" "$(jqv "$out" '.memory | length')" "5"
export FLEET_FAKE_MEMORY_INDEX="$W/none.json"

# ── the registry: where it is read from, and what a bad one does ─────────────
rm -f "$W/config/mcp-registry.json"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "no rendered copy falls back to the registry beside the scripts" "$?" "0"
printf '{"servers": 3}\n' > "$W/config/mcp-registry.json"
prof --repo "$W/plain" >/dev/null; is "a rendered copy that is not a registry is status 1, so a launcher falls back" "$?" "1"
case "$(cat "$W/stderr")" in *"not a registry"*) ok "and says why on stderr" ;; *) bad "and says why on stderr" ;; esac
prof --repo "$W/plain" --bogus >/dev/null 2>&1; is "an unknown option is a usage error" "$?" "2"
rm -f "$W/config/mcp-registry.json"

# ── the committed registry ────────────────────────────────────────────────────
# The personal-side servers are the personal role's layer, so this group runs
# as a personal Mac on what one folds: the committed registry, that layer, and
# the test layer, whose `warehouse` and `dashboards` stand for a host's own
# servers (sc.mcp.registryLayers) with signals of their own. No entry names a
# host or a role.
export FLEET_ROLE=personal
# shellcheck source=test/lib/mcp-registry.sh
. "$REPO/test/lib/mcp-registry.sh"
role_registry "$W/config/mcp-registry.json" personal
task "Investigate PROJ42X-5206 and fix the flaky snapshot upload"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "a task that names a ticket key selects only Atlassian" "$(jqv "$out" .mcp)" '["atlassian"]'
task "See https://dash.example.com/d/abc for the error rate"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "a dashboard address selects the layer's dashboards server" "$(jqv "$out" .mcp)" '["dashboards"]'
task "Convert the file from UTF-8 and check ARM-64 and AVX-512 support"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "names that look like ticket keys but are not select nothing" "$(jqv "$out" .mcp)" '[]'
task "Rebalance my groww portfolio"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "the personal finance server is offered on the personal Mac" "$(jqv "$out" .mcp)" '["growwmcp"]'
# A work Mac folds no such layer: its own registry does not hold the server.
role_registry "$W/config/mcp-registry.json" work
out="$(FLEET_ROLE=work prof --repo "$W/plain" --task-file "$W/task.txt")"; is "and not on the work Mac" "$(jqv "$out" .mcp)" '[]'
role_registry "$W/config/mcp-registry.json" personal
out="$(prof --repo "$W/observability-x")"; is "an observability repo selects the metrics and logs servers" "$(jqv "$out" .mcp)" '["prometheus","dashboards"]'
task "Add a retry to the upload helper"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"; is "an ordinary coding task selects no server at all" "$(jqv "$out" .mcp)" '[]'

# Every id in the committed registry has what the Nix check also demands, and
# every pattern compiles under Python's re, which the Nix check cannot see.
is "every committed pattern compiles" "$(python3 - "$REPO/mcp-registry.json" <<'PY'
import json, re, sys
bad = []
for server in json.load(open(sys.argv[1]))["servers"]:
    signals = server["signals"]
    for kind in ("patterns", "repos"):
        for pattern in signals[kind]:
            try:
                re.compile(pattern)
            except re.error as error:
                bad.append("%s %s %s" % (server["id"], pattern, error))
    if not server.get("purpose"):
        bad.append(server["id"] + " has no purpose")
print("; ".join(bad) or "ok")
PY
)" "ok"

# ── a delegated run: the task's words must not attach a credentialed server ──
# Nobody is present to approve a browser sign-in or to notice the owner's token
# being attached, so --delegated returns only servers marked `headless`, and a
# server that signs in through mcp-remote only once its grant file exists. HOME
# is a scratch folder: the grant folder is the real home's otherwise.
export HOME="$W/home"; mkdir -p "$HOME"
unset MCP_REMOTE_CONFIG_DIR
profd() { prof "$@" --delegated; }
task "Investigate PROJ42X-5206 and fix the flaky snapshot upload"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: a ticket key with no Atlassian grant attaches nothing" "$(jqv "$out" .mcp)" '[]'
is "delegated: and Atlassian is withheld, with a reason" "$(jqv "$out" '[.withheld[] | select(.server == "atlassian") | .reason | test("sign-in")] | all')" "true"
is "delegated: matched lists only what was returned" "$(jqv "$out" .matched)" '[]'
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "a person present: the same task still selects Atlassian" "$(jqv "$out" .mcp)" '["atlassian"]'
is "a person present: and the answer has no withheld key" "$(jqv "$out" 'has("withheld")')" "false"

# The grant file is named as pending-setup.sh names it: the md5 of the URL in
# mcp-remote-v1, the one folder every version since 0.2 keeps sign-ins in. Only its existence is tested, so a stub body will do.
url="$(jq -r '.servers[] | select(.id == "atlassian") | .url' "$REPO/mcp-registry.json")"
hash="$(printf '%s' "$url" | python3 -c 'import hashlib,sys; print(hashlib.md5(sys.stdin.buffer.read()).hexdigest())')"
grant="$HOME/.mcp-auth/mcp-remote-v1/${hash}_tokens.json"
mkdir -p "$(dirname "$grant")"; : > "$grant"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: an empty grant file is not a grant" "$(jqv "$out" .mcp)" '[]'
printf '{}' > "$grant"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: with the grant file present Atlassian is attached" "$(jqv "$out" .mcp)" '["atlassian"]'
is "delegated: and nothing is withheld" "$(jqv "$out" .withheld)" '[]'
chmod 000 "$grant"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: the grant file is stat-ed, never opened (mode 000 still counts)" "$(jqv "$out" .mcp)" '["atlassian"]'
chmod 600 "$grant"; rm -f "$grant"

task "Review https://github.com/acme/widgets/pull/12 and the warehouse rows, then see https://dash.example.com/d/abc"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: the headless servers whose words matched are attached" "$(jqv "$out" .mcp)" '["warehouse","dashboards"]'
is "delegated: GitHub, which carries the owner's token, is withheld" "$(jqv "$out" '[.withheld[].server]')" '["GitHub"]'
is "delegated: and says it needs a person" "$(jqv "$out" '.withheld[0].reason | test("person")')" "true"
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "a person present: all three are attached, as before" "$(jqv "$out" .mcp)" '["warehouse","GitHub","dashboards"]'
task "Update the groww portfolio and the INDmoney holdings"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: the finance servers are never attached" "$(jqv "$out" '[.mcp, [.withheld[].server]]')" '[[],["growwmcp","indmoney"]]'
out="$(profd --repo "$W/observability-x")"
is "delegated: a repo signal attaches the headless metrics and logs servers" "$(jqv "$out" .mcp)" '["prometheus","dashboards"]'

# A registry of the test's own: what counts is the flag's value and the mcp-remote
# arguments, not a server's name.
cat > "$W/config/mcp-registry.json" <<'JSON'
{"policy": {"approval": "approve"}, "servers": [
  {"id": "unflagged", "kind": "stdio", "command": "x", "purpose": "p", "signals": {"keywords": ["alpha"], "patterns": [], "repos": []}},
  {"id": "stringy", "kind": "stdio", "command": "x", "purpose": "p", "headless": "true", "signals": {"keywords": ["bravo"], "patterns": [], "repos": []}},
  {"id": "flagged", "kind": "stdio", "command": "x", "purpose": "p", "headless": true, "signals": {"keywords": ["charlie"], "patterns": [], "repos": []}},
  {"id": "literal", "kind": "remote", "url": "https://x.example/mcp", "purpose": "p", "headless": true,
   "agy": {"command": "$npx", "args": ["-y", "mcp-remote@9.9.9", "https://x.example/mcp"]}, "signals": {"keywords": ["delta"], "patterns": [], "repos": []}}
]}
JSON
task "alpha bravo charlie"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: only the server with headless true is attached; absent and a string are not" "$(jqv "$out" .mcp)" '["flagged"]'
is "delegated: the other two are withheld" "$(jqv "$out" '[.withheld[].server]')" '["unflagged","stringy"]'
out="$(prof --repo "$W/plain" --task-file "$W/task.txt")"
is "a person present: the flag changes nothing" "$(jqv "$out" .mcp)" '["unflagged","stringy","flagged"]'
task "delta"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: an mcp-remote server with a literal version pin and no grant is withheld" "$(jqv "$out" '[.mcp, [.withheld[].server]]')" '[[],["literal"]]'
lhash="$(printf '%s' "https://x.example/mcp" | python3 -c 'import hashlib,sys; print(hashlib.md5(sys.stdin.buffer.read()).hexdigest())')"
mkdir -p "$HOME/.mcp-auth/mcp-remote-9.9.9"; printf '{}' > "$HOME/.mcp-auth/mcp-remote-9.9.9/${lhash}_tokens.json"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: a grant in a per-version folder does not count for a version past 0.1" "$(jqv "$out" '[.mcp, [.withheld[].server]]')" '[[],["literal"]]'
mkdir -p "$HOME/.mcp-auth/mcp-remote-v1"; printf '{}' > "$HOME/.mcp-auth/mcp-remote-v1/${lhash}_tokens.json"
out="$(profd --repo "$W/plain" --task-file "$W/task.txt")"
is "delegated: and attached once the grant exists in the shared sign-in folder" "$(jqv "$out" .mcp)" '["literal"]'
rm -f "$W/config/mcp-registry.json"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
