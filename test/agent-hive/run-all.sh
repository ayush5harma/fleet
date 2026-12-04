#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
# chmod first: the read-only skill pack case below leaves 0555 directories.
trap 'chmod -R u+w "$scratch" 2>/dev/null; rm -rf "$scratch"' EXIT
test_home="$scratch/home"
mkdir -p "$test_home/.codex" "$test_home/.gemini/config" "$scratch/source/pack skills" "$scratch/hive"
printf 'instructions\n' > "$scratch/source/AGENTS.md"
printf 'skill\n' > "$scratch/source/pack skills/SKILL.md"
printf 'reference\n' > "$scratch/source/reference.md"
ln -s "$scratch/source/AGENTS.md" "$test_home/.codex/AGENTS.md"
mkdir -p "$test_home/.codex/skills" "$test_home/.codex/agents" "$test_home/.codex/references" "$scratch/source/references"
ln -s "$scratch/source/pack skills" "$test_home/.codex/skills/example"
mkdir -p "$scratch/source/debugging-and-error-recovery"
printf 'recovery skill\n' > "$scratch/source/debugging-and-error-recovery/SKILL.md"
ln -s "$scratch/source/debugging-and-error-recovery" "$test_home/.codex/skills/debugging-and-error-recovery"
mv "$scratch/source/reference.md" "$scratch/source/references/reference.md"
ln -s "$scratch/source/references/reference.md" "$test_home/.codex/references/reference.md"
printf 'agent\n' > "$test_home/.codex/agents/review.md"
printf 'secret\n' > "$test_home/.codex/auth.json"
printf 'private\n' > "$test_home/.codex/config.toml"
printf 'session\n' > "$test_home/.codex/history.jsonl"
printf 'index\n' > "$test_home/.codex/session_index.jsonl"
mkdir -p "$test_home/.codex/sessions" "$test_home/.codex/archived_sessions"
printf 'conversation\n' > "$test_home/.codex/sessions/one.jsonl"
printf 'old conversation\n' > "$test_home/.codex/archived_sessions/old.jsonl"
mkdir -p "$test_home/.gemini/config/rules" "$scratch/source/agy pack/skills/example" "$scratch/source/agy pack/references"
printf 'rule\n' > "$test_home/.gemini/config/rules/rule.md"
printf 'agy skill\n' > "$scratch/source/agy pack/skills/example/SKILL.md"
printf 'agy reference\n' > "$scratch/source/agy pack/references/ref.md"
mkdir -p "$test_home/.gemini/antigravity-cli/brain/task one"
printf 'task artifact\n' > "$test_home/.gemini/antigravity-cli/brain/task one/artifact.md"
mkdir -p "$test_home/.gemini/antigravity-cli/conversations"
python3 - "$test_home/.gemini/antigravity-cli/conversations/example.db" <<'PY'
import sqlite3
import sys
with sqlite3.connect(sys.argv[1]) as database:
    database.execute("PRAGMA journal_mode=WAL")
    database.execute("CREATE TABLE messages (body TEXT)")
    database.execute("INSERT INTO messages VALUES ('conversation')")
PY
jq -n --arg p "$scratch/source/agy pack/skills" '{entries:[{path:$p},{path:"relative/unsupported"}]}' > "$test_home/.gemini/config/skills.json"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
git init -q --bare -b main "$scratch/plans.git"
# The plans history is personal: its remote is on the personal owner, as the real one is.
git --git-dir="$scratch/plans.git" remote add origin https://github.com/me/plans.git
git init -q -b main "$scratch/plans-work"
( cd "$scratch/plans-work" && echo one > plan.md && git add plan.md && git commit -qm one && git push -q "$scratch/plans.git" main )
ROLE=personal
paths_env() { printf 'SC_CODEX_CLI=%s\nSC_ANTIGRAVITY_CLI=%s\nSC_PLANS_GIT_DIR=%s\nSC_ROLE=%s\nSC_GIT_OWNERS="personal:me|work:acme"\n' "$1" "$2" "$scratch/plans.git" "$ROLE" > "$scratch/paths.env"; }
paths_env 1 1

stamps="$scratch/hive-state"
# claude-hive now exits non-zero when an export fails or wrote nothing (2026-11-30);
# run_hive records that in HIVE_RC and returns 0 so `set -e` does not end the
# suite at a run that is MEANT to fail. Cases that care assert HIVE_RC.
HIVE_RC=0
run_hive() {
  HIVE_RC=0
  HOME="$test_home" USER="${USER:-test}" SC_PATHS_ENV="$scratch/paths.env" \
    CLAUDE_HIVE_DIR="$scratch/hive" CODEX_HOME="$test_home/.codex" AGENT_HIVE_STATE="$stamps" \
    bash "$repo/scripts/claude-hive.sh" "$@" || HIVE_RC=$?
  return 0
}
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
assert_file() { [ -f "$1" ] || fail "missing $1"; }
assert_absent() { [ ! -e "$1" ] || fail "unexpected $1"; }
# Each run keeps its own marker while it exports (<cli>.exporting.<pid>), so two
# runs at once cannot move or remove each other's.
assert_no_markers() { [ -z "$(find "$1" -name '*.exporting*' 2>/dev/null)" ] || fail "an export marker was left in $1"; }

run_hive --dry-run > "$scratch/dry.log"
assert_absent "$scratch/hive/codex"
assert_absent "$scratch/hive/agy"
assert_absent "$stamps"
rg -q '\[dry\] export' "$scratch/dry.log" || fail 'no dry export logged'
HOME="$test_home" USER="${USER:-test}" SC_PATHS_ENV="$scratch/paths.env" \
  CLAUDE_HIVE_DIR="$scratch/not-yet-created/Hive" CODEX_HOME="$test_home/.codex" \
  bash "$repo/scripts/claude-hive.sh" --dry-run > "$scratch/fresh-dry.log"
rg -q '\[dry\] export' "$scratch/fresh-dry.log" || fail 'fresh hive dry run omitted exports'
assert_absent "$scratch/not-yet-created"

touch -t 202601010000 "$test_home/.codex/sessions/one.jsonl"
run_hive > "$scratch/run.log"
[ "$HIVE_RC" = 0 ] || fail "a healthy export exits 0 (got $HIVE_RC)"
assert_file "$scratch/hive/plans-history/plans.bundle"
git bundle verify "$scratch/hive/plans-history/plans.bundle" >/dev/null 2>&1 || fail 'plans bundle does not verify'
assert_file "$stamps/plans.bundled"
# The complete-export stamps erase-readiness reads (issue #210): one per CLI,
# no marker left behind, and newer than every session file it covered.
assert_file "$stamps/codex.exported"
assert_file "$stamps/agy.exported"
assert_no_markers "$stamps"
[ -z "$(find "$test_home/.codex/sessions" -type f -newer "$stamps/codex.exported")" ] || fail 'codex stamp older than an exported session'
assert_file "$scratch/hive/codex/AGENTS.md"
assert_file "$scratch/hive/codex/agents/review.md"
assert_file "$scratch/hive/codex/skills/example/SKILL.md"
assert_file "$scratch/hive/codex/skills/debugging-and-error-recovery/SKILL.md"
assert_file "$scratch/hive/codex/references/reference.md"
assert_file "$scratch/hive/codex/sessions/one.jsonl"
assert_file "$scratch/hive/codex/archived_sessions/old.jsonl"
assert_file "$scratch/hive/codex/history.jsonl"
assert_file "$scratch/hive/codex/session_index.jsonl"
assert_file "$scratch/hive/agy/config/rules/rule.md"
assert_file "$scratch/hive/agy/config/skills.json"
agy_pack="$(rg --files "$scratch/hive/agy/packs" -g SKILL.md | head -1 | sed 's#/skills/.*##')"
assert_file "$agy_pack/skills/example/SKILL.md"
assert_file "$agy_pack/references/ref.md"
assert_file "$scratch/hive/agy/brain/task one/artifact.md"
assert_file "$scratch/hive/agy/conversations/example.db"
[ "$(python3 - "$scratch/hive/agy/conversations/example.db" <<'PY'
import sqlite3
import sys
with sqlite3.connect(sys.argv[1]) as database:
    print(database.execute('SELECT body FROM messages').fetchone()[0])
PY
)" = conversation ] || fail 'SQLite archive content differs'
[ ! -L "$scratch/hive/codex/skills/example" ] || fail 'codex skill remains symlink'
[ ! -L "$agy_pack/skills/example" ] || fail 'agy skill remains symlink'
assert_file "$scratch/source/pack skills/SKILL.md"
[ -L "$test_home/.codex/skills/example" ] || fail 'source ownership changed'
assert_absent "$scratch/hive/codex/auth.json"
assert_absent "$scratch/hive/codex/config.toml"
rg -q 'relative skill path unsupported' "$scratch/run.log" || fail 'relative entry not reported'
rg -q 'skipping Claude links' "$scratch/run.log" || fail 'no-Claude case unreported'

ln -s ../auth.json "$test_home/.codex/agents/harmless.md"
ln -s "$test_home/.codex/auth.json" "$scratch/source/pack skills/harmless.md"
run_hive > "$scratch/alias.log"
rg -q 'credential or broken symlink' "$scratch/alias.log" || fail 'auth alias not rejected'
assert_absent "$scratch/hive/codex/agents/harmless.md"
assert_absent "$scratch/hive/codex/skills/example/harmless.md"
rg -q 'secret' "$scratch/hive/codex/agents" "$scratch/hive/codex/skills" && fail 'auth contents exported'
rm "$test_home/.codex/agents/harmless.md" "$scratch/source/pack skills/harmless.md"

printf 'synthetic private note\n' > "$scratch/source/references/token.txt"
ln -s "$scratch/source/references/token.txt" "$test_home/.codex/references/token.txt"
run_hive > "$scratch/word-alias.log"
rg -q 'credential or broken symlink' "$scratch/word-alias.log" || fail 'credential word file accepted'
assert_absent "$scratch/hive/codex/references/token.txt"
rm "$test_home/.codex/references/token.txt" "$scratch/source/references/token.txt"

mkdir -p "$test_home/.claude/projects/example/memory" "$test_home/.claude/rules"
printf 'project memory\n' > "$test_home/.claude/projects/example/memory/MEMORY.md"
printf 'Claude rule\n' > "$test_home/.claude/rules/rule.md"
run_hive > /dev/null
[ -L "$test_home/.claude/projects/example/memory" ] || fail 'Claude memory not linked'
[ -L "$test_home/.claude/rules" ] || fail 'Claude rules not linked'
assert_file "$scratch/hive/memory/example/MEMORY.md"
assert_file "$scratch/hive/rules/rule.md"
[ "$(cat "$scratch/hive/memory/example/MEMORY.md")" = 'project memory' ] || fail 'Claude memory changed'
[ "$(cat "$scratch/hive/rules/rule.md")" = 'Claude rule' ] || fail 'Claude rule changed'
run_hive > /dev/null
[ -L "$test_home/.claude/projects/example/memory" ] || fail 'Claude memory link lost on repeat'
assert_file "$scratch/hive/rules/rule.md"

# Claude's own prompt history and task lists (2026-11-30), and the lock file
# a task list carries, which never goes to a synced folder.
printf '{"display":"a prompt"}\n' > "$test_home/.claude/history.jsonl"
mkdir -p "$test_home/.claude/tasks/list-a" "$test_home/.claude-personal/tasks/list-b"
printf '{"id":"1"}\n' > "$test_home/.claude/tasks/list-a/1.json"; : > "$test_home/.claude/tasks/list-a/.lock"
printf '1\n' > "$test_home/.claude/tasks/list-a/.highwatermark"
printf '{"id":"7"}\n' > "$test_home/.claude-personal/tasks/list-b/7.json"
run_hive > "$scratch/claude.log"
[ "$HIVE_RC" = 0 ] || fail "claude export exits 0 (got $HIVE_RC)"
assert_file "$scratch/hive/claude/history.jsonl"
assert_file "$scratch/hive/claude/tasks/list-a/1.json"
assert_file "$scratch/hive/claude/tasks/list-a/.highwatermark"
assert_file "$scratch/hive/claude/tasks-personal/list-b/7.json"
assert_absent "$scratch/hive/claude/tasks/list-a/.lock"
assert_file "$stamps/claude.exported"
[ -z "$(find "$scratch/hive/claude" -name '.lock' -o -name '*.db' -o -name '*-wal')" ] || fail 'a lock or sqlite file reached the hive claude folder'

# The plans bundle is rewritten only when a ref moved since the last one.
bundle_mt="$(stat -f %m "$scratch/hive/plans-history/plans.bundle")"
sleep 1
run_hive > "$scratch/plans-same.log"
[ "$(stat -f %m "$scratch/hive/plans-history/plans.bundle")" = "$bundle_mt" ] || fail 'an unchanged plans repository was bundled again'
rg -q 'plans bundle current' "$scratch/plans-same.log" || fail 'unchanged plans bundle not reported as current'
( cd "$scratch/plans-work" && echo two >> plan.md && git commit -qam two && git push -q "$scratch/plans.git" main )
run_hive > "$scratch/plans-new.log"
rg -q 'bundled plans' "$scratch/plans-new.log" || fail 'a new plans commit was not bundled'
git clone -q "$scratch/hive/plans-history/plans.bundle" "$scratch/plans-restored" 2>/dev/null || fail 'plans bundle is not clonable'
[ "$(git -C "$scratch/plans-restored" rev-list --count HEAD)" = 2 ] || fail 'bundle does not hold the new commit'
rm -rf "$scratch/plans-restored"
[ -z "$(find "$scratch/hive/plans-history" -name '*.lock' -o -name '.plans.bundle.*')" ] || fail 'a lock or temp file was left in plans-history'

# A repository of the OTHER side is never written into this host's Drive: the
# plans history is personal, so on a work host it is not bundled here at all
# (resilience-backup keeps it in the legacy backup root), nor is a repository
# whose side cannot be told. Only a repository of this host's own side is.
run_side() {   # run_side <hive> <state> <args...>: claude-hive under the current paths.env
  local h="$1" st="$2"; shift 2
  HIVE_RC=0
  HOME="$test_home" USER="${USER:-test}" SC_PATHS_ENV="$scratch/paths.env" \
    CLAUDE_HIVE_DIR="$h" CODEX_HOME="$test_home/.codex" AGENT_HIVE_STATE="$st" \
    bash "$repo/scripts/claude-hive.sh" "$@" || HIVE_RC=$?
  return 0
}
ROLE=work; paths_env 1 1
mkdir -p "$scratch/hive-side"
run_side "$scratch/hive-side" "$scratch/state-side" --sessions-only > "$scratch/side-work.log" 2>&1
[ "$HIVE_RC" = 0 ] || fail "a work host skipping the personal plans history still exits 0 (got $HIVE_RC)"
assert_absent "$scratch/hive-side/plans-history"
assert_absent "$scratch/state-side/plans.bundled"
rg -q 'not bundled into this Drive' "$scratch/side-work.log" || { cat "$scratch/side-work.log"; fail 'the skip was not said'; }
assert_file "$scratch/state-side/claude.exported"
git --git-dir="$scratch/plans.git" remote set-url origin https://github.com/acme/plans.git
run_side "$scratch/hive-side" "$scratch/state-side" --sessions-only > "$scratch/side-own.log" 2>&1
assert_file "$scratch/hive-side/plans-history/plans.bundle"
rm -rf "$scratch/hive-side/plans-history" "$scratch/state-side"
git --git-dir="$scratch/plans.git" remote remove origin
run_side "$scratch/hive-side" "$scratch/state-side" --sessions-only > "$scratch/side-unknown.log" 2>&1
assert_absent "$scratch/hive-side/plans-history"
git --git-dir="$scratch/plans.git" remote add origin https://github.com/me/plans.git
ROLE=personal; paths_env 1 1
run_side "$scratch/hive-side" "$scratch/state-side" --sessions-only > "$scratch/side-personal.log" 2>&1
assert_file "$scratch/hive-side/plans-history/plans.bundle"
rm -rf "$scratch/hive-side" "$scratch/state-side"

printf 'updated\n' > "$scratch/source/pack skills/SKILL.md"
rm "$test_home/.codex/sessions/one.jsonl"
run_hive > /dev/null
[ "$(cat "$scratch/hive/codex/skills/example/SKILL.md")" = updated ] || fail 'repeat run did not update export'
assert_file "$scratch/hive/codex/sessions/one.jsonl"

# A skill pack from the Nix store is read-only (files 0444, directories 0555)
# and rsync -a carried those modes into the hive, so a skill the pack later
# dropped could not be pruned there: on the personal Mac, 2026-12-01, the first export
# after the skill keep-list shrank the pack failed with 1,008 "unlinkat:
# Permission denied" lines and "export failed: ~/.codex/skills".
mkdir -p "$scratch/source/ro pack/gone" "$scratch/source/ro pack/kept/reference"
printf 'gone\n' > "$scratch/source/ro pack/gone/SKILL.md"
printf 'kept\n' > "$scratch/source/ro pack/kept/SKILL.md"
printf 'old\n' > "$scratch/source/ro pack/kept/reference/old.md"
chmod -R a-w "$scratch/source/ro pack"
ln -s "$scratch/source/ro pack/gone" "$test_home/.codex/skills/ro-gone"
ln -s "$scratch/source/ro pack/kept" "$test_home/.codex/skills/ro-kept"
run_hive > "$scratch/ro-first.log" 2>&1
assert_file "$scratch/hive/codex/skills/ro-gone/SKILL.md"
assert_file "$scratch/hive/codex/skills/ro-kept/reference/old.md"
rm "$test_home/.codex/skills/ro-gone"
chmod u+w "$scratch/source/ro pack/kept/reference"; rm "$scratch/source/ro pack/kept/reference/old.md"; chmod a-w "$scratch/source/ro pack/kept/reference"
run_hive > "$scratch/ro-second.log" 2>&1
rg -q 'export failed' "$scratch/ro-second.log" && fail "a read-only pack could not be pruned in the hive: $(rg -m3 'unlinkat|export failed|denied' "$scratch/ro-second.log")"
assert_absent "$scratch/hive/codex/skills/ro-gone"
assert_absent "$scratch/hive/codex/skills/ro-kept/reference/old.md"
assert_file "$scratch/hive/codex/skills/ro-kept/SKILL.md"
[ -z "$(find "$scratch/hive/codex/skills" ! -perm -200 2>/dev/null | head -1)" ] || fail 'the hive copy of a read-only pack was left read-only'
rm "$test_home/.codex/skills/ro-kept"; run_hive > /dev/null 2>&1
assert_absent "$scratch/hive/codex/skills/ro-kept"

paths_env 0 0
printf 'do not copy\n' > "$test_home/.codex/agents/disabled.md"
run_hive > /dev/null
assert_absent "$scratch/hive/codex/agents/disabled.md"

paths_env 1 1
rm -rf "$test_home/.gemini/config"
printf 'later artifact\n' > "$test_home/.gemini/antigravity-cli/brain/task one/later.md"
run_hive > /dev/null
assert_file "$scratch/hive/agy/brain/task one/later.md"

# Every extra agy account keeps its own brain and conversations under its own
# home, and those accounts take the automatic work: they are exported into a
# folder per account, and nothing else of theirs is (never the token file).
prof_home="$test_home/.agy-profiles/secondary"
prof="$prof_home/.gemini/antigravity-cli"
mkdir -p "$prof/brain/task two" "$prof/conversations" "$test_home/.config/system-config/fleet"
printf 'profile artifact\n' > "$prof/brain/task two/artifact.md"
printf 'profile token\n' > "$prof/antigravity-oauth-token"
python3 - "$prof/conversations/profile.db" <<'PY'
import sqlite3
import sys
with sqlite3.connect(sys.argv[1]) as database:
    database.execute("PRAGMA journal_mode=WAL")
    database.execute("CREATE TABLE messages (body TEXT)")
    database.execute("INSERT INTO messages VALUES ('profile conversation')")
PY
jq -n --arg h "$prof_home" '{agy: [{name: "primary", home: null}, {name: "secondary", home: $h}, {name: "../escape", home: $h}, {name: "ghost", home: "/nonexistent/ghost"}]}' \
  > "$test_home/.config/system-config/fleet/accounts.json"
run_hive > "$scratch/profiles.log"
[ "$HIVE_RC" = 0 ] || { cat "$scratch/profiles.log"; fail "the profile export exits 0 (got $HIVE_RC)"; }
assert_file "$scratch/hive/agy/profiles/secondary/brain/task two/artifact.md"
assert_file "$scratch/hive/agy/profiles/secondary/conversations/profile.db"
[ "$(python3 - "$scratch/hive/agy/profiles/secondary/conversations/profile.db" <<'PY'
import sqlite3
import sys
with sqlite3.connect(sys.argv[1]) as database:
    print(database.execute('SELECT body FROM messages').fetchone()[0])
PY
)" = 'profile conversation' ] || fail 'the profile conversation snapshot differs'
[ -z "$(find "$scratch/hive" -name '*oauth*' -o -name '*token*')" ] || fail 'a token file reached the hive'
[ "$(find "$scratch/hive/agy/profiles" -type f | wc -l | tr -d ' ')" = 2 ] || fail 'something other than brain and conversations was exported for the profile'
assert_absent "$scratch/hive/agy/escape"
rg -q 'agy account name not exportable' "$scratch/profiles.log" || fail 'the unusable account name was not said'
assert_file "$stamps/agy.exported"

# ── The 2026-11-30 failures: a context that cannot list the hive, and exports
# that report success while writing nothing (or something empty). ────────────
if [ "$(id -u)" != 0 ]; then
  # Execute-only is the failing launchd shape: a path inside can be stat'ed and
  # opened by name, but the folder cannot be listed.
  printf 'session two\n' > "$test_home/.codex/sessions/two.jsonl"
  mkdir -p "$test_home/.claude/skills/demo"; printf 'demo\n' > "$test_home/.claude/skills/demo/SKILL.md"
  files_before="$(find "$scratch/hive" -type f | wc -l | tr -d ' ')"
  stamp_before="$(stat -f %m "$stamps/codex.exported")"
  sleep 1
  chmod 111 "$scratch/hive"
  run_hive > "$scratch/nolist.log"; rc_nolist=$HIVE_RC
  run_hive --links-only > "$scratch/nolist-links.log"; rc_links=$HIVE_RC
  chmod 755 "$scratch/hive"
  [ "$rc_nolist" = 3 ] || fail "a context that cannot list the hive exits 3 (got $rc_nolist)"
  rg -q 'agent export NOT run' "$scratch/nolist.log" || fail 'the refusal was not said'
  [ "$(find "$scratch/hive" -type f | wc -l | tr -d ' ')" = "$files_before" ] || fail 'a context that cannot list the hive still wrote into it'
  assert_absent "$scratch/hive/codex/sessions/two.jsonl"
  [ "$(stat -f %m "$stamps/codex.exported")" = "$stamp_before" ] || fail 'the refused run moved the stamp'
  [ "$rc_links" = 0 ] || fail "--links-only needs no export, so it exits 0 even there (got $rc_links)"
  rg -q 'skills export NOT run' "$scratch/nolist-links.log" || fail 'the skipped skills export was not said'
  run_hive > /dev/null
  [ "$HIVE_RC" = 0 ] || fail "the next run from a context that can list exits 0 (got $HIVE_RC)"
  assert_file "$scratch/hive/codex/sessions/two.jsonl"
fi

void_env="$scratch/paths-void.env"
printf 'SC_CODEX_CLI=1\nSC_ANTIGRAVITY_CLI=0\nSC_PLANS_GIT_DIR=%s\n' "$scratch/none.git" > "$void_env"
run_with() {   # run_with <hive> <state> <args...>: claude-hive against another hive and state
  local h="$1" st="$2"; shift 2
  HIVE_RC=0
  HOME="$test_home" USER="${USER:-test}" SC_PATHS_ENV="$void_env" \
    CLAUDE_HIVE_DIR="$h" CODEX_HOME="$test_home/.codex" AGENT_HIVE_STATE="$st" \
    bash "$repo/scripts/claude-hive.sh" "$@" || HIVE_RC=$?
  return 0
}
# A destination that accepts every write and keeps nothing: an rsync that exits 0.
mkdir -p "$scratch/hive-void"
HIVE_RC=0
( rsync() { return 0; }; export -f rsync; run_with "$scratch/hive-void" "$scratch/state-void" --export-only; exit "$HIVE_RC" ) > "$scratch/void.log" 2>&1 || HIVE_RC=$?
[ "$HIVE_RC" = 1 ] || { cat "$scratch/void.log"; fail "an export that wrote nothing exits 1 (got $HIVE_RC)"; }
rg -q 'wrote NOTHING' "$scratch/void.log" || fail 'a run that wrote nothing did not say so'
assert_absent "$scratch/state-void/codex.exported"
assert_absent "$scratch/state-void/claude.exported"
# An export that leaves empty files is no export either, and gets no stamp.
mkdir -p "$scratch/hive-empty"
HIVE_RC=0
export EMPTY_HIVE="$scratch/hive-empty"   # read by the exported function below
( rsync() { command rsync "$@"; local rc=$?; /usr/bin/find "$EMPTY_HIVE/codex" -type f -exec /bin/sh -c ': > "$0"' {} \; ; return $rc; }
  export -f rsync; run_with "$scratch/hive-empty" "$scratch/state-empty" --export-only; exit "$HIVE_RC" ) > "$scratch/empty.log" 2>&1 || HIVE_RC=$?
[ "$HIVE_RC" = 1 ] || fail "an export that left empty files exits 1 (got $HIVE_RC)"
rg -q "export not in the hive" "$scratch/empty.log" || { cat "$scratch/empty.log"; fail "empty destination files were not reported"; }
assert_absent "$scratch/state-empty/codex.exported"
assert_no_markers "$scratch/state-empty"

# The three modes, against a project whose memory is still a real directory.
mkdir -p "$scratch/hive-modes" "$test_home/.claude/projects/fresh/memory"
printf 'note\n' > "$test_home/.claude/projects/fresh/memory/MEMORY.md"
run_with "$scratch/hive-modes" "$scratch/state-modes" --export-only
[ "$HIVE_RC" = 0 ] || fail "--export-only exits 0 (got $HIVE_RC)"
[ ! -L "$test_home/.claude/projects/fresh/memory" ] || fail '--export-only linked memory'
assert_file "$scratch/hive-modes/codex/skills/example/SKILL.md"
rm -rf "$scratch/hive-modes/codex" "$scratch/state-modes"
run_with "$scratch/hive-modes" "$scratch/state-modes" --sessions-only
[ "$HIVE_RC" = 0 ] || fail "--sessions-only exits 0 (got $HIVE_RC)"
assert_file "$scratch/hive-modes/codex/sessions/two.jsonl"
assert_absent "$scratch/hive-modes/codex/skills"
assert_absent "$scratch/hive-modes/codex/AGENTS.md"
assert_file "$scratch/state-modes/codex.exported"
rm -rf "$scratch/hive-modes/codex" "$scratch/state-modes"
run_with "$scratch/hive-modes" "$scratch/state-modes" --links-only
[ "$HIVE_RC" = 0 ] || fail "--links-only exits 0 (got $HIVE_RC)"
[ -L "$test_home/.claude/projects/fresh/memory" ] || fail '--links-only did not link memory'
assert_absent "$scratch/hive-modes/codex"
assert_absent "$scratch/state-modes"
run_with "$scratch/hive-modes" "$scratch/state-modes" --bogus; [ "$HIVE_RC" = 2 ] || fail 'an unknown flag is a usage error'
run_with "$scratch/hive-modes" "$scratch/state-modes" --links-only --export-only; [ "$HIVE_RC" = 2 ] || fail 'contradicting flags are a usage error'

# --sessions-only takes its OWN lock. A session end ran it under the
# single-flight lock of the full run, so a switch whose job started inside those
# seconds found the lock held, printed "skipping this one", and its link pass
# was logged ok without having run. The session-end export makes no links, so
# it must never stand in front of the full run; two session ends still exclude
# each other.
mkdir -p "$scratch/hive-lock"
(
  # Only the first copy is slow: the run holds its lock for those seconds, not for the whole export.
  export LOCK_SLEPT="$scratch/lock-slept"
  rsync() { [ -e "$LOCK_SLEPT" ] || { : > "$LOCK_SLEPT"; sleep 5; }; command rsync "$@"; }
  export -f rsync
  HOME="$test_home" USER="${USER:-test}" SC_PATHS_ENV="$void_env" \
    CLAUDE_HIVE_DIR="$scratch/hive-lock" CODEX_HOME="$test_home/.codex" AGENT_HIVE_STATE="$scratch/state-lock" \
    bash "$repo/scripts/claude-hive.sh" --sessions-only > "$scratch/lock-first.log" 2>&1 &
  echo $! > "$scratch/lock-first.pid"
)
for _ in $(seq 1 50); do
  { [ -L "$test_home/.cache/system-config/claude-hive-sessions.lock" ] || [ -L "$test_home/.cache/system-config/claude-hive.lock" ]; } && break
  sleep 0.2
done
run_with "$scratch/hive-lock" "$scratch/state-lock" --sessions-only > "$scratch/lock-second.log" 2>&1
rg -q 'another run .* is in progress' "$scratch/lock-second.log" || fail 'two session-end exports did not exclude each other'
run_with "$scratch/hive-lock" "$scratch/state-lock" > "$scratch/lock-full.log" 2>&1
[ "$HIVE_RC" = 0 ] || fail "the full run beside a session-end export exits 0 (got $HIVE_RC)"
if rg -q 'in progress' "$scratch/lock-full.log"; then cat "$scratch/lock-full.log"; fail 'a session-end export made the full run skip itself'; fi
rg -q 'claude-hive: done' "$scratch/lock-full.log" || fail 'the full run did not finish'
for _ in $(seq 1 150); do [ -L "$test_home/.cache/system-config/claude-hive-sessions.lock" ] || [ -L "$test_home/.cache/system-config/claude-hive.lock" ] || break; sleep 0.2; done
[ ! -L "$test_home/.cache/system-config/claude-hive-sessions.lock" ] || fail 'the session-end lock was not released'
assert_no_markers "$scratch/state-lock"

# The sessions go BEFORE the slow skills-export, so a switch that kills the run
# at its bound still leaves fresh stamps (30 Nov: both switch jobs were killed
# inside the skills-export and no stamp was written).
mkdir -p "$test_home/.claude/skills/demo" "$scratch/hive-order"
printf 'demo\n' > "$test_home/.claude/skills/demo/SKILL.md"
printf 'order\n' > "$test_home/.codex/sessions/order.jsonl"
# A stub rsync on PATH, not a shell function: the skills-export copy is bounded
# through run_bounded, which execs a binary and so never sees a function.
mkdir -p "$scratch/slowbin"
printf '#!/bin/bash\ncase "$*" in *skills-export*) sleep 60 ;; esac\nexec /usr/bin/rsync "$@"\n' > "$scratch/slowbin/rsync"
chmod +x "$scratch/slowbin/rsync"
(
  CLAUDE_HIVE_RSYNC="$scratch/slowbin/rsync"
  export CLAUDE_HIVE_RSYNC
  HOME="$test_home" USER="${USER:-test}" SC_PATHS_ENV="$scratch/paths.env" \
    CLAUDE_HIVE_DIR="$scratch/hive-order" CODEX_HOME="$test_home/.codex" AGENT_HIVE_STATE="$scratch/state-order" \
    bash "$repo/scripts/claude-hive.sh" > "$scratch/order.log" 2>&1 &
  run_pid=$!
  for _ in $(seq 1 150); do [ -f "$scratch/state-order/plans.bundled" ] && break; sleep 0.2; done
  pkill -9 -P "$run_pid" 2>/dev/null || true; kill -9 "$run_pid" 2>/dev/null || true; wait "$run_pid" 2>/dev/null || true
) 2>/dev/null || true
assert_file "$scratch/state-order/codex.exported"
assert_file "$scratch/state-order/agy.exported"
assert_file "$scratch/state-order/claude.exported"
assert_file "$scratch/hive-order/codex/sessions/order.jsonl"
assert_absent "$scratch/hive-order/skills-export"
assert_absent "$scratch/hive-order/codex/skills"

# A skills-export that outlasts its bound (Drive fetching evicted files, 30 Nov:
# three kills at 600 s) is deferred, and the rest of the export still runs and
# the run still succeeds. The whole thing must return long before the stub's 60 s.
t0="$(date +%s)"
HOME="$test_home" USER="${USER:-test}" SC_PATHS_ENV="$scratch/paths.env" CLAUDE_HIVE_RSYNC="$scratch/slowbin/rsync" \
  CLAUDE_HIVE_SKILLS_EXPORT_SECS=2 CLAUDE_HIVE_DIR="$scratch/hive-bound" CODEX_HOME="$test_home/.codex" AGENT_HIVE_STATE="$scratch/state-bound" \
  bash "$repo/scripts/claude-hive.sh" > "$scratch/bound.log" 2>&1 && bound_rc=0 || bound_rc=$?
t1="$(date +%s)"
[ $((t1 - t0)) -lt 40 ] || fail "a slow skills-export held the run for $((t1 - t0)) s"
[ "$bound_rc" = 0 ] || { cat "$scratch/bound.log"; fail "a deferred skills-export is not a failure (exit $bound_rc)"; }
rg -q 'skills export is slow .*deferred to the next run' "$scratch/bound.log" || { cat "$scratch/bound.log"; fail 'the deferral was not reported'; }
rg -q 'claude-hive: done' "$scratch/bound.log" || fail 'the run did not finish after the deferral'
assert_file "$scratch/hive-bound/codex/skills/example/SKILL.md"

missing_hive="$test_home/Library/CloudStorage/GoogleDrive-test/My Drive/Hive"
HOME="$test_home" USER="${USER:-test}" SC_PATHS_ENV="$scratch/paths.env" \
  CLAUDE_HIVE_DIR="$missing_hive" CODEX_HOME="$test_home/.codex" \
  bash "$repo/scripts/claude-hive.sh" > "$scratch/missing.log"
rg -q 'not mounted' "$scratch/missing.log" || fail 'missing Drive did not skip'
assert_absent "$missing_hive"

mv "$scratch/hive" "$scratch/old-hive"
mkdir -p "$scratch/hive"
ln -s "$scratch/old-hive/codex" "$scratch/hive/codex"
printf 'do not follow destination link\n' > "$test_home/.codex/agents/unsafe.md"
stamp_before="$(stat -f %m "$stamps/codex.exported")"
sleep 1
run_hive > "$scratch/unsafe.log"
rg -q 'unsafe export path' "$scratch/unsafe.log" || fail 'destination symlink accepted'
assert_absent "$scratch/old-hive/codex/agents/unsafe.md"
# A run whose session archive failed keeps the last good stamp and says so.
[ "$(stat -f %m "$stamps/codex.exported")" = "$stamp_before" ] || fail 'failed export moved the codex stamp'
assert_no_markers "$stamps"
rg -q 'codex sessions not fully exported' "$scratch/unsafe.log" || fail 'failed export not reported'

if [ "$(uname -s)" = Darwin ]; then
  /usr/bin/python3 -B "$repo/test/agent-hive/test_sqlite.py"
else
  python3 -B "$repo/test/agent-hive/test_sqlite.py"
fi
printf 'agent hive tests passed\n'
