#!/usr/bin/env bash
#
# fleet doctor against a scratch world: one check per durable thing, each kind of
# gap reported from a fixture, a warning that does not fail the run, a check this
# process cannot make that does not fail it either, and a credential folder under
# a fake Drive path failing it. Offline; HOME, the clouds and every state
# directory are under mktemp -d.
#
#   bash test/fleet/doctor.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
H="$W/home"; DRIVE="$W/drive/My Drive"; IC="$W/icloud"; HIVE="$DRIVE/[01] Personal/[10] Claude Hive"
HSTATE="$W/hivestate"
mkdir -p "$H/.local/bin" "$H/.codex/sessions/2026/11" "$HIVE/fleet" "$HIVE/claude" "$HIVE/plans-history" "$HIVE/codex/sessions/2026/11" "$IC" "$HSTATE" "$W/state" "$W/cache" "$W/config"
export HOME="$H" FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="" AGENT_HIVE_STATE="$HSTATE" CODEX_HOME="$H/.codex"
# The clock is the real one: the fixtures touch real mtimes, and a stamp newer
# than a pinned clock would read as an age below zero.
NOW="$(date +%s)"; THIS_MONTH="$(date -u +%Y-%m)"
export FLEET_NOW="$NOW" FLEET_ARCHIVE_BIN="$W/archive-stub"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

write_paths() {   # write_paths [extra lines]
  cat > "$W/paths.env" <<EOF
SC_MY_DRIVE='$DRIVE'
SC_ICLOUD='$IC'
SC_HIVE_DIR='$HIVE'
SC_CODEX_CLI='1'
SC_ANTIGRAVITY_CLI='1'
SC_PLANS_GIT_DIR='$W/plans.git'
SC_ROLE='personal'
SC_HOST='scratch'
SC_GIT_OWNERS='personal:me|work:acme'
SC_ICLOUD_BACKUPS='$IC/Documents/[05] Backups'
${1:-}
EOF
}
write_paths
printf '#!/bin/bash\ncat "%s/archive-count" 2>/dev/null || echo 0\n' "$W" > "$W/archive-stub"
echo 0 > "$W/archive-count"

# A healthy world: a Codex session exported after it was written, a fresh
# export, a plans repository bundled at its current refs.
echo '{}' > "$H/.codex/sessions/2026/11/rollout-1.jsonl"; echo '{}' > "$HIVE/codex/sessions/2026/11/rollout-1.jsonl"
touch -t 202611280000 "$H/.codex/sessions/2026/11/rollout-1.jsonl"; touch "$HSTATE/codex.exported"
echo "{\"at\": $NOW}" > "$HIVE/fleet/quota-history-$THIS_MONTH.jsonl"
echo "{\"at\": $NOW}" > "$W/state/export.json"
git init -q --bare -b main "$W/plans.git"; git init -q -b main "$W/plans-work"
git --git-dir="$W/plans.git" remote add origin https://github.com/me/plans.git
( cd "$W/plans-work" && echo one > plan.md && git add plan.md && git commit -qm one && git push -q "$W/plans.git" main )
git --git-dir="$W/plans.git" bundle create "$HIVE/plans-history/plans.bundle" --all >/dev/null 2>&1
plans_stamp() { git --git-dir="$W/plans.git" for-each-ref --format='%(refname) %(objectname)' | shasum -a 256 | cut -d' ' -f1 > "$HSTATE/plans.bundled"; }
plans_stamp

doctor() { python3 "$FLEET" doctor --json > "$W/out" 2> "$W/err"; RC=$?; }
field() {   # field <check id> <key>
  python3 - "$W/out" "$1" "$2" <<'EOF'
import json, sys
rows = {row["id"]: row for row in json.load(open(sys.argv[1]))["checks"]}
print(rows[sys.argv[2]].get(sys.argv[3]))
EOF
}
status() { field "$1" status; }
expect() { is "$1" "$(status "$2")" "$3"; }

echo "---- a healthy world ----"
doctor
is "exit 0" "$RC" "0"
python3 - "$W/out" <<'EOF' && ok "one check per durable thing" || bad "one check per durable thing"
import json, sys
value = json.load(open(sys.argv[1]))
ids = [row["id"] for row in value["checks"]]
want = ["hive", "hive-files", "hive-memory", "claude-transcripts", "agent-hive-codex", "agent-hive-agy", "agent-hive-claude",
        "fleet-export", "plans-bundle", "resilience-unpublished", "hive-no-sqlite-lock", "agy-profiles", "mcp-auth"]
assert ids == want, ids
assert value["ok"] is True and value["gaps"] == 0, value
for row in value["checks"]:
    assert set(row) >= {"id", "what", "where", "in_drive", "status", "detail"}, row
EOF
for id in hive hive-files hive-memory claude-transcripts agent-hive-codex agent-hive-agy agent-hive-claude fleet-export plans-bundle resilience-unpublished hive-no-sqlite-lock agy-profiles mcp-auth; do
  expect "$id is ok" "$id" ok
done
is "the hive is reported as being in Drive" "$(field hive in_drive)" "True"
is "and where it is" "$(field hive where)" "$HIVE"
case "$(cat "$W/cache/durable-age")" in *"doctor=$NOW"*"gaps=0"*|*"gaps=0"*"doctor=$NOW"*) ok "the status line's age file holds the doctor time and gap count" ;; *) bad "the age file (got: $(cat "$W/cache/durable-age"))" ;; esac
python3 - "$W/cache/doctor.json" "$NOW" <<'EOF' && ok "the report is left in the cache for pending to read" || bad "the report is left in the cache for pending to read"
import json, sys
value = json.load(open(sys.argv[1]))
assert value["ok"] is True and value["at"] == int(sys.argv[2]) and len(value["checks"]) == 13, value
EOF
python3 "$FLEET" doctor > "$W/out" 2>&1; is "the plain form exits 0 too" "$?" "0"
grep -q "0 gap(s)" "$W/out" && ok "and summarises" || bad "and summarises"
python3 "$FLEET" doctor --bogus >/dev/null 2>&1; is "an unknown flag is a usage error" "$?" "2"

echo "---- the hive ----"
FLEET_HIVE_DIR="" ; write_paths "SC_HIVE_DIR=''"
doctor; is "no hive declared: exit 1" "$RC" "1"; expect "and it is a gap" hive gap
write_paths
outside="$W/elsewhere/Hive"; mkdir -p "$outside"; write_paths "SC_HIVE_DIR='$outside'"
doctor; is "a declared hive outside any Drive folder: exit 1" "$RC" "1"; expect "and it is a gap" hive gap
is "and it is reported as not in Drive" "$(field hive in_drive)" "False"
write_paths "SC_HIVE_DIR='$DRIVE/[01] Personal/[11] Gone'"
doctor; is "a hive that is not mounted: exit 1" "$RC" "1"; expect "and it is a gap" hive gap
write_paths
if [ "$(id -u)" != 0 ]; then
  # Every folder of a Drive refuses a listing to a launchd job, not just the root.
  chmod 111 "$HIVE" "$HIVE/fleet" "$HIVE/claude" "$HIVE/plans-history"
  doctor; chmod 755 "$HIVE" "$HIVE/fleet" "$HIVE/claude" "$HIVE/plans-history"
  expect "a hive this process cannot list is unknown, not a gap" hive unknown
  expect "and the sqlite/lock check says it could not look" hive-no-sqlite-lock unknown
  is "and the run still exits 0" "$RC" "0"
fi

echo "---- files not kept downloaded ----"
# Size above zero with no blocks allocated: has_local_bytes' own stub shape.
python3 -c "f = open('$HIVE/claude/history.jsonl', 'wb'); f.truncate(1 << 20)"
doctor
expect "a sampled file with no local bytes is a warning" hive-files warn
is "naming how many" "$(field hive-files online_only)" "1"
is "and it does not fail the run" "$RC" "0"
rm -f "$HIVE/claude/history.jsonl"
doctor; expect "downloaded files are ok again" hive-files ok

echo "---- a memory folder that was never adopted into the hive (finding 5) ----"
# claude-hive links ~/.claude/projects/<p>/memory into the hive. A folder that is
# still a real local directory, or a link that goes anywhere else, holds notes
# that exist only on this Mac; the doctor used to name its MEMORY.md as a file
# to sample and count it as fine.
doctor; expect "no project memory at all is ok" hive-memory ok
base_sampled="$(field hive-files sampled)"
mkdir -p "$H/.claude/projects/-p-app/memory" "$H/.claude/projects/-p-site/memory" "$HIVE/memory/-p-site"
echo note > "$H/.claude/projects/-p-app/memory/MEMORY.md"
rm -rf "$H/.claude/projects/-p-site/memory"; ln -s "$HIVE/memory/-p-site" "$H/.claude/projects/-p-site/memory"
echo note > "$HIVE/memory/-p-site/MEMORY.md"
doctor; is "a real local memory folder: exit 1" "$RC" "1"
expect "a gap" hive-memory gap
is "and not in Drive" "$(field hive-memory in_drive)" "False"
grep -q -- "-p-app" <<<"$(field hive-memory detail)" && ok "naming the project" || bad "naming the project"
grep -q -- "-p-site" <<<"$(field hive-memory detail)" && bad "the adopted project is not named" || ok "the adopted project is not named"
expect "its MEMORY.md is not sampled as a hive file" hive-files ok
is "only the adopted one is sampled" "$(field hive-files sampled)" "$((base_sampled + 1))"
rm -rf "$H/.claude/projects/-p-app/memory"; mkdir -p "$W/elsewhere/memory"; ln -s "$W/elsewhere/memory" "$H/.claude/projects/-p-app/memory"
doctor; expect "a link that goes somewhere else is a gap too" hive-memory gap
rm -f "$H/.claude/projects/-p-app/memory"; ln -s "$HIVE/memory/-p-app" "$H/.claude/projects/-p-app/memory"; mkdir -p "$HIVE/memory/-p-app"; echo note > "$HIVE/memory/-p-app/MEMORY.md"
doctor; expect "every memory folder linked into the hive is ok" hive-memory ok
is "exit 0 again" "$RC" "0"
rm -rf "$H/.claude/projects" "$HIVE/memory"

echo "---- Claude conversations not yet archived ----"
echo 4 > "$W/archive-count"
doctor; is "unarchived sessions: exit 1" "$RC" "1"
expect "a gap" claude-transcripts gap
is "with the count" "$(field claude-transcripts unarchived)" "4"
echo 0 > "$W/archive-count"
printf '#!/bin/bash\nexit 7\n' > "$W/archive-stub"
doctor; expect "a count that fails is unknown" claude-transcripts unknown
printf '#!/bin/bash\ncat "%s/archive-count" 2>/dev/null || echo 0\n' "$W" > "$W/archive-stub"

echo "---- the agent-hive stamps ----"
sleep 1; echo '{}' >> "$H/.codex/sessions/2026/11/rollout-1.jsonl"
doctor; is "a session newer than the stamp: exit 1" "$RC" "1"; expect "a gap" agent-hive-codex gap
is "counting the newer files" "$(field agent-hive-codex newer)" "1"
touch "$HSTATE/codex.exported"; doctor; expect "ok once the stamp is newer" agent-hive-codex ok
rm -f "$HSTATE/codex.exported"; doctor; expect "no stamp at all is a gap" agent-hive-codex gap
touch "$HSTATE/codex.exported"
write_paths "SC_CODEX_CLI='0'"
doctor; expect "sessions on a host whose export is off are a gap" agent-hive-codex gap
write_paths
mkdir -p "$H/.gemini/antigravity-cli/conversations"; : > "$H/.gemini/antigravity-cli/conversations/c1.db"; echo x > "$H/.gemini/antigravity-cli/conversations/c1.db-wal"
doctor; is "agy: the wal companion is not counted as a session" "$(field agent-hive-agy sessions)" "1"
expect "agy: a database with no stamp is a gap" agent-hive-agy gap
touch "$HSTATE/agy.exported"; doctor; expect "agy: ok after its stamp" agent-hive-agy ok
mkdir -p "$H/.claude/tasks/list-a"; echo '{}' > "$H/.claude/tasks/list-a/1.json"; : > "$H/.claude/tasks/list-a/.lock"
doctor; expect "claude: task lists never exported are a gap" agent-hive-claude gap
touch "$HSTATE/claude.exported"; doctor; expect "claude: ok after its stamp" agent-hive-claude ok
is "the stamp's age is reported" "$(field agent-hive-claude stamp_age | grep -c '^[0-9]')" "1"

echo "---- agy profile sessions (finding 2) ----"
# Each extra agy account keeps its own brain and conversations under its own
# home; those accounts take the automatic work, so their sessions count.
PROF="$H/.agy-profiles/secondary/.gemini/antigravity-cli"
mkdir -p "$PROF/conversations" "$PROF/brain/t1"
printf '{"agy": [{"name": "secondary", "home": "%s/.agy-profiles/secondary"}]}\n' "$H" > "$W/config/accounts.json"
sleep 1; : > "$PROF/conversations/p.db"; echo art > "$PROF/brain/t1/a.md"; echo tok > "$PROF/antigravity-oauth-token"
doctor; expect "a profile session newer than the stamp is a gap" agent-hive-agy gap
grep -q "newer than the last complete export" <<<"$(field agent-hive-agy detail)" && ok "and says it is newer than the export" || bad "and says it is newer than the export"
is "two profile files counted beside the primary's one (the token file is not a session)" "$(field agent-hive-agy sessions)" "3"
touch "$HSTATE/agy.exported"; doctor; expect "ok once the stamp is newer" agent-hive-agy ok
mkdir -p "$HIVE/agy/profiles/secondary/brain/t1"; echo art > "$HIVE/agy/profiles/secondary/brain/t1/a.md"
doctor; expect "the profile's hive copy is sampled and downloaded" hive-files ok
rm -rf "$H/.agy-profiles" "$HIVE/agy/profiles" "$W/config/accounts.json"

echo "---- the last fleet export ----"
echo "{\"at\": $((NOW - 200000))}" > "$W/state/export.json"
doctor; expect "an export over a day old is a warning" fleet-export warn
is "and does not fail the run" "$RC" "0"
rm -f "$W/state/export.json"; : > "$W/state/ledger.db"
doctor; expect "never exported with a ledger is a gap" fleet-export gap
is "exit 1" "$RC" "1"
rm -f "$W/state/ledger.db"
doctor; expect "never exported with nothing to export is ok" fleet-export ok
echo "{\"at\": $NOW}" > "$W/state/export.json"

echo "---- the plans bundle ----"
( cd "$W/plans-work" && echo two >> plan.md && git commit -qam two && git push -q "$W/plans.git" main )
doctor; expect "a plans commit since the last bundle is a gap" plans-bundle gap
plans_stamp; doctor; expect "ok after the bundle is rewritten and stamped" plans-bundle ok
mv "$HIVE/plans-history/plans.bundle" "$W/keep.bundle"
doctor; expect "a missing bundle is a gap" plans-bundle gap
mv "$W/keep.bundle" "$HIVE/plans-history/plans.bundle"
write_paths "SC_PLANS_GIT_DIR='$W/no-plans-here.git'"
doctor; expect "no plans repository on this Mac is ok" plans-bundle ok
write_paths

echo "---- a plans repository of the other side stays out of this Drive (finding 1) ----"
# The plans history is personal. On the work Mac it must not be bundled into the
# work Drive; resilience-backup keeps it in the legacy backup root instead, so
# the check there is fine, and says where the copy is.
( cd "$W/plans-work" && echo three >> plan.md && git commit -qam three && git push -q "$W/plans.git" main )
doctor; expect "personal role, personal repository, not yet bundled: a gap" plans-bundle gap
write_paths "SC_ROLE='work'"
doctor; expect "work role, personal repository: fine, not a gap" plans-bundle ok
is "and the run exits 0" "$RC" "0"
is "in_drive is false: it is not kept in this Drive" "$(field plans-bundle in_drive)" "False"
is "where: the legacy backup root's folder for this host" "$(field plans-bundle where)" "$IC/Documents/[05] Backups/scratch"
grep -q "Backups" <<<"$(field plans-bundle detail)" && ok "and the detail says where it is kept" || bad "and the detail says where it is kept"
mkdir -p "$IC/Documents/[05] Backups/scratch/2026-11-29_043000"
git --git-dir="$W/plans.git" bundle create "$IC/Documents/[05] Backups/scratch/2026-11-29_043000/plans.bundle" --all >/dev/null 2>&1
doctor; grep -q "2026-11-29_043000" <<<"$(field plans-bundle detail)" && ok "a bundle there is named by its snapshot" || bad "a bundle there is named by its snapshot (got: $(field plans-bundle detail))"
write_paths "SC_ROLE='personal'
SC_GIT_OWNERS='personal:other|work:me'"
doctor; expect "personal role, a repository of the work side: fine too" plans-bundle ok
# On the personal Mac the weekly backup IS the iCloud root (its hive is in the
# Drive, so the backup is deliberately in the other provider): that it is not in
# the Drive is by design, never a gap.
is "and it says where: the iCloud backups root, which is the personal Mac's backup destination" "$(field plans-bundle where)" "$IC/Documents/[05] Backups/scratch"
is "not in Drive, and not a gap" "$(field plans-bundle in_drive)/$(status plans-bundle)" "False/ok"
write_paths "SC_ROLE=''"
doctor; expect "no role declared: nothing is guessed, the hive is not written, so fine" plans-bundle ok
write_paths
plans_stamp; doctor; expect "back on its own side: bundled and stamped is ok" plans-bundle ok
rm -rf "$IC/Documents"

echo "---- weekly backup artefacts that could not be published (finding 9) ----"
U="$H/.local/state/system-config/resilience-backup/unpublished"
doctor; expect "nothing staged is ok" resilience-unpublished ok
mkdir -p "$U/2026-11-30_043000-123"; echo bundle > "$U/2026-11-30_043000-123/system-config.bundle"; echo "$DRIVE/[05] Backups/scratch/2026-11-30_043000" > "$U/2026-11-30_043000-123/DEST"
doctor; is "a staged artefact: exit 1" "$RC" "1"
expect "a gap" resilience-unpublished gap
is "counting it" "$(field resilience-unpublished unpublished)" "1"
is "and not in Drive" "$(field resilience-unpublished in_drive)" "False"
grep -q "system-config.bundle" <<<"$(field resilience-unpublished detail)" && ok "naming the artefact" || bad "naming the artefact"
rm -rf "$U"; doctor; expect "published (gone from the staging folder): ok again" resilience-unpublished ok

echo "---- sqlite and lock files among the paths written here ----"
: > "$HIVE/fleet/ledger.db"
doctor; is "a database in the fleet folder: exit 1" "$RC" "1"; expect "a gap" hive-no-sqlite-lock gap
rm -f "$HIVE/fleet/ledger.db"; : > "$HIVE/claude/.lock"
doctor; expect "a lock file under claude/ is a gap" hive-no-sqlite-lock gap
rm -f "$HIVE/claude/.lock"; : > "$HIVE/plans-history/x.sqlite-wal"
doctor; expect "a sqlite companion is a gap" hive-no-sqlite-lock gap
rm -f "$HIVE/plans-history/x.sqlite-wal"
doctor; expect "clean again" hive-no-sqlite-lock ok

echo "---- sign-ins must not be in any Drive or iCloud path ----"
mkdir -p "$DRIVE/mcp-auth"; echo tok > "$DRIVE/mcp-auth/t.json"
ln -s "$DRIVE/mcp-auth" "$H/.mcp-auth"
doctor
is "the sign-in folder resolving into the Drive: exit 1" "$RC" "1"
expect "a gap" mcp-auth gap
grep -q "Drive\|drive" <<<"$(field mcp-auth detail)" && ok "and names the cloud it resolves into" || bad "and names the cloud it resolves into"
is "and reports it as in Drive" "$(field mcp-auth in_drive)" "True"
rm -f "$H/.mcp-auth"; mkdir -p "$H/.mcp-auth"; echo tok > "$H/.mcp-auth/t.json"
doctor; expect "a real local folder is ok" mcp-auth ok; is "exit 0" "$RC" "0"
mkdir -p "$IC/Documents/agy-secondary"
mkdir -p "$H/.agy-profiles"; ln -s "$IC/Documents/agy-secondary" "$H/.agy-profiles/secondary"
doctor; is "a profile linked into iCloud: exit 1" "$RC" "1"; expect "a gap" agy-profiles gap
rm -f "$H/.agy-profiles/secondary"; mkdir -p "$H/.agy-profiles/secondary"
doctor; expect "a local profile is ok" agy-profiles ok
rm -rf "$H/.agy-profiles"; ln -s "$DRIVE/profiles" "$H/.agy-profiles"; mkdir -p "$DRIVE/profiles"
doctor; expect "the whole profiles folder under the Drive is a gap" agy-profiles gap
rm -f "$H/.agy-profiles"
printf '{"agy": [{"name": "secondary", "home": "%s/declared-profile"}]}\n' "$DRIVE" > "$W/config/accounts.json"
mkdir -p "$DRIVE/declared-profile"
doctor; expect "a declared agy home under the Drive is a gap" agy-profiles gap
rm -f "$W/config/accounts.json"
doctor; is "back to a clean world: exit 0" "$RC" "0"

echo "---- the report carries every gap at once ----"
echo 2 > "$W/archive-count"; : > "$HIVE/fleet/x.db"; ln -s "$DRIVE/mcp-auth" "$H/.mcp-auth.cloud"
rm -rf "$H/.mcp-auth"; ln -s "$DRIVE/mcp-auth" "$H/.mcp-auth"
doctor
python3 - "$W/out" <<'EOF' && ok "three kinds of gap, one run: ok false and gaps 3" || bad "three kinds of gap, one run"
import json, sys
value = json.load(open(sys.argv[1]))
assert value["ok"] is False and value["gaps"] == 3, (value["ok"], value["gaps"], [(r["id"], r["status"]) for r in value["checks"]])
EOF

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
