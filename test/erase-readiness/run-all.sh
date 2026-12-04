#!/usr/bin/env bash
# erase-readiness against a scratch home, scratch clouds and scratch repos,
# and pending's reading of its report (scripts/lib/pending-erase.sh). Every
# path comes from the scripts' own overrides (HOME, SC_PATHS_ENV,
# ERASE_READINESS_STATE, GIT_WIP_ROOT, GIT_WIP_STATE_DIR, AGENT_HIVE_STATE,
# CODEX_HOME); archive-conversation is a stub on the PATH the script seeds
# ($HOME/.local/bin), so no real transcript is ever counted.
# The "~/" in expected lines is the report's display text, not a path.
# shellcheck disable=SC2088
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ER="$W/scripts/erase-readiness.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
skip() { SKIP=$((SKIP+1)); printf '  SKIP  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()  { if grep -qE "$2" "$3"; then ok "$1"; else bad "$1 -- no line matching /$2/ in $(basename "$3")"; fi; }
hasnt(){ if grep -qE "$2" "$3"; then bad "$1 -- unexpected /$2/ in $(basename "$3")"; else ok "$1"; fi; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

H="$T/home"; DRIVE="$T/drive/My Drive"; IC="$T/icloud"
SYS="$IC/Documents/System"; CRED="$SYS/Credentials"; SSHD="$SYS/SSH"
STATE="$T/state"; GSTATE="$T/gstate"; HSTATE="$T/hivestate"
mkdir -p "$H/.local/bin" "$H/Github" "$H/Library" "$H/Pictures" "$H/Applications" "$H/Downloads" \
         "$H/.cache/system-config" "$DRIVE/Desktop" "$CRED" "$SSHD" "$GSTATE" "$HSTATE"
ln -s "$DRIVE" "$H/Documents"; ln -s "$DRIVE/Desktop" "$H/Desktop"
mkdir -p "$H/Movies" "$H/Music" "$H/Public/Drop Box"
: > "$H/Movies/.localized"; : > "$H/Public/Drop Box/.localized"
# What the Music app leaves in a Music folder with no media in it (measured on
# the work Mac, 2026-10-22), and tools-update.sh's gcloud install.
mkdir -p "$H/Music/Music/Music Library.musiclibrary" "$H/Music/Music/Media.localized/.localized" "$H/google-cloud-sdk/bin"
: > "$H/Music/Music/Music Library.musiclibrary/Library.musicdb"; : > "$H/Music/Music/Media.localized/.localized/en.strings"
: > "$H/google-cloud-sdk/bin/gcloud"
ln -s "$DRIVE" "$H/QuickShare"   # a cloud anchor: holds nothing local

# The credential table a switch renders (issue #359), as scratch files: the
# rows held, and the same rows on a Mac that only knows their names.
# shellcheck disable=SC1091
. "$W/test/lib/cred-table.sh"
cred_table_fixture "$T/cred-table" 1; cred_table_fixture "$T/cred-table-unheld" 0
export SC_CRED_TABLE="$T/cred-table"

cat > "$T/paths.env" <<EOF
SC_HOST='scratch'
SC_ROLE='work'
SC_MY_DRIVE='$DRIVE'
SC_ICLOUD='$IC'
SC_ICLOUD_SYSTEM='$SYS'
SC_SSH_DIR='$SSHD'
SC_DOCUMENTS_TARGET='$DRIVE'
SC_DESKTOP_TARGET='$DRIVE/Desktop'
SC_CODEX_CLI='1'
SC_ANTIGRAVITY_CLI='0'
SC_MESSAGES_BACKUP='0'
SC_GIT_OWNERS='personal:me|work:acme'
EOF

# The transcript count is the stub's answer.
cat > "$H/.local/bin/archive-conversation" <<'EOF'
#!/bin/bash
[ "$1 $2" = "--backfill --count" ] && { cat "$HOME/.stub-count" 2>/dev/null || echo 0; exit 0; }
exit 3
EOF
chmod +x "$H/.local/bin/archive-conversation"
echo 0 > "$H/.stub-count"

# A clean repo: everything pushed.
git init -q --bare -b main "$T/remote.git"
git clone -q "$T/remote.git" "$H/Github/app" 2>/dev/null
( cd "$H/Github/app" && git checkout -q -b main 2>/dev/null; echo one > a.txt && git add a.txt && git commit -qm one && git push -q origin main 2>/dev/null )
# A work repo by its GitHub owner; the remote-tracking ref from the push stays.
git -C "$H/Github/app" remote set-url origin git@github.com:acme/app.git

# Credentials in secrets.env.age (their copy since 2026-10-26), SSH keys with
# their iCloud copies; a fresh resilience run. The secrets are a scratch age
# identity and ciphertext handed to every run, so sync-credentials --check,
# which the report reads, never reaches this Mac's real key.
command -v age >/dev/null 2>&1 || export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"
command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || {
  echo "  FAIL  age and age-keygen are needed: the credentials check decrypts a scratch secrets.env.age"; exit 1; }
AGEK="$T/age-key.txt"; age-keygen -o "$AGEK" 2>/dev/null; ENC="$T/secrets.env.age"
echo token > "$H/.npmrc"
printf 'GH_TOKEN=dummy\nCRED_NPMRC_B64=%s\n' "$(base64 < "$H/.npmrc" | tr -d '\n')" \
  | age -r "$(age-keygen -y "$AGEK")" -o "$ENC"
cp "$ENC" "$ENC.base"
mkdir -p "$H/.ssh"; echo key > "$H/.ssh/id_ed25519"; echo pub > "$H/.ssh/id_ed25519.pub"; : > "$SSHD/id_ed25519"
printf '%s resilience-backup: FAILED (claude-hive) -> somewhere\n' "$(date '+%Y-%m-%d %H:%M:%S')" \
  > "$H/.cache/system-config/resilience-backup.log"

run_er() {   # run_er [args...]: the script under the scratch world; rc in $RC
  env HOME="$H" SC_PATHS_ENV="$T/paths.env" ERASE_READINESS_STATE="$STATE" \
      AGE_KEY_FILE="${AGEK_RUN:-$AGEK}" SECRETS_ENC="$ENC" ICLOUD_ROOT="$T/icloud-root" \
      GIT_WIP_ROOT="$H/Github" GIT_WIP_STATE_DIR="$GSTATE" AGENT_HIVE_STATE="$HSTATE" \
      CODEX_HOME="$H/.codex" CLAUDE_CODE_SESSION_ID= /bin/bash "$ER" "$@" > "$T/out" 2>&1
  RC=$?
}
rows() { grep -vc '^#' "$STATE/report.tsv" 2>/dev/null || true; }
kinds() { grep -v '^#' "$STATE/report.tsv" | cut -f1 | sort -u | tr '\n' ' '; }
# pending_items: what pending would print from the report, one title per line.
pending_items() {
  ( item() { printf '%s\t%s\n' "$1" "$2"; }
    export HOME="$H" PATH="$H/.local/bin:$PATH"
    # shellcheck disable=SC1091
    . "$W/scripts/lib/pending-erase.sh"
    ERASE_READINESS_REPORT="$STATE/report.tsv" pending_erase_items ) > "$T/items"
}

echo "================ a healthy Mac ================"
repo_before="$(git -C "$H/Github/app" for-each-ref; git -C "$H/Github/app" status --porcelain=v2 --branch)"
run_er --check
is "--check exits 0 when nothing is at risk" "$RC" 0
has "the report says so" 'Nothing found that an erase would lose' "$T/out"
is "the report file holds only its header" "$(rows)" 0
has "the header carries an epoch" '^# erase-readiness [0-9]+ ' "$STATE/report.tsv"
hasnt "an empty Movies, Music and Public are not named" 'Movies|Music|Public' "$T/out"
hasnt "the Music app's own index is not data"           'Music' "$T/out"
hasnt "tools-update's google-cloud-sdk is allowlisted"  'google-cloud-sdk' "$T/out"
hasnt "a cloud anchor symlink is not named" 'QuickShare' "$T/out"
pending_items
is "pending names nothing for a fresh, clean report" "$(wc -l < "$T/items" | tr -d ' ')" 0
is "the repo is untouched by the report" "$(git -C "$H/Github/app" for-each-ref; git -C "$H/Github/app" status --porcelain=v2 --branch)" "$repo_before"

echo
echo "================ everything an erase would lose ================"
echo 3 > "$H/.stub-count"
mkdir -p "$H/.codex/sessions/2026/10"; echo '{}' > "$H/.codex/sessions/2026/10/rollout-1.jsonl"
mkdir -p "$H/.gemini/antigravity-cli/conversations"; : > "$H/.gemini/antigravity-cli/conversations/c1.db"
# SQLite's companions are never exported (the hive copies a consistent .db),
# so they must not count: still ONE agy session file below.
: > "$H/.gemini/antigravity-cli/conversations/c1.db-wal"; : > "$H/.gemini/antigravity-cli/conversations/c1.db-shm"
( cd "$H/Github/app" && git checkout -q -b feature && echo two > b.txt && git add b.txt && git commit -qm two \
  && git checkout -q main && echo scratch > notes.md )
echo stray > "$H/notes.txt"
echo clip > "$H/Movies/clip.mov"
echo cred > "$H/.boto"
echo key > "$H/.ssh/id_rsa"
printf '%s resilience-backup: OK -> somewhere\n' "$(/bin/date -v-20d '+%Y-%m-%d %H:%M:%S')" \
  > "$H/.cache/system-config/resilience-backup.log"
run_er --check
is "--check exits 1 when something is at risk" "$RC" 1
has "unarchived transcripts are counted"       '3 Claude session\(s\) are not archived' "$T/out"
has "Codex sessions with no export are named"   '1 Codex session file\(s\) changed since the last complete hive export' "$T/out"
has "agy sessions on a host without the export" 'agy holds 1 session file\(s\) on this Mac but its hive export is off' "$T/out"
# Every extra agy account keeps its brain and conversations under its own home
# (~/.agy-profiles/<name>), and those accounts are the ones that take automatic
# work: their files are sessions that exist only on this Mac too (finding 2). The
# token file beside them is not a session.
PROFA="$H/.agy-profiles/secondary/.gemini/antigravity-cli"
mkdir -p "$PROFA/conversations" "$PROFA/brain/t1" "$H/.config/system-config/fleet"
: > "$PROFA/conversations/p1.db"; : > "$PROFA/conversations/p1.db-wal"; echo art > "$PROFA/brain/t1/a.md"; echo tok > "$PROFA/antigravity-oauth-token"
printf '{"agy": [{"name": "primary", "home": null}, {"name": "secondary", "home": "%s/.agy-profiles/secondary"}]}\n' "$H" > "$H/.config/system-config/fleet/accounts.json"
run_er --check
has "an agy account's own sessions are counted with the primary's" 'agy holds 3 session file\(s\) on this Mac but its hive export is off' "$T/out"
rm -rf "$H/.agy-profiles" "$H/.config/system-config/fleet/accounts.json"
run_er --check
has "and gone again once the account's home is" 'agy holds 1 session file\(s\) on this Mac but its hive export is off' "$T/out"
has "the repo with unpushed and untracked work"  'app \(branches\+untracked\)' "$T/out"
has "a stray file and a non-empty Movies"       '~/notes.txt.*~/Movies/|~/Movies/.*~/notes.txt' "$T/out"
hasnt "the still-empty Music is not named"       'Music' "$T/out"
has "a credential the secrets do not hold"      '1 local credential\(s\) are not in secrets.env.age, or differ from it: boto' "$T/out"
hasnt "a credential they hold is not named"      'npmrc' "$T/out"
has "an SSH key with no iCloud copy"            'SSH private key\(s\).*id_rsa' "$T/out"
hasnt "an SSH key WITH a copy is not named"      'id_ed25519' "$T/out"
has "a resilience run 20 days old"              'last resilience-backup run was 20 days ago' "$T/out"
is "one report row per finding kind" "$(kinds)" "agent-sessions credentials git home resilience-backup ssh transcripts "
pending_items
is "pending names every row" "$(wc -l < "$T/items" | tr -d ' ')" "$(rows)"
has "pending prefixes what an erase would lose" '^Erase would lose: ' "$T/items"
has "pending carries the remedy command" $'\tgit-wip-backup --apply; erase-readiness$' "$T/items"
echo 2 > "$H/.stub-count"
pending_items
has "pending re-counts the sessions live, not the report's 3" '^Erase would lose: 2 Claude session\(s\) are not archived' "$T/items"
echo 0 > "$H/.stub-count"
pending_items
hasnt "and drops the row once the daily agent has archived them" 'Claude session' "$T/items"
echo 3 > "$H/.stub-count"

echo
echo "================ a verified snapshot clears the git row ================"
(
  export GIT_WIP_ROOT="$H/Github" GIT_WIP_STATE_DIR="$GSTATE"
  # shellcheck disable=SC1091
  . "$W/scripts/lib/credentials.sh"; . "$W/scripts/lib/git-wip.sh"
  for k in branches stashes worktree untracked; do
    git_wip_record app "$k" "$(git_wip_fingerprint repo "$H/Github/app" "$k")" 20261021
  done
)
run_er
hasnt "no git row once every kind matches the recorded snapshot" 'hold git work newer' "$T/out"
echo more >> "$H/Github/app/notes.md"
run_er
has "a change after the snapshot is named with the snapshot's day" 'app \(untracked\)' "$T/out"
(
  export GIT_WIP_ROOT="$H/Github" GIT_WIP_STATE_DIR="$GSTATE" SC_PATHS_ENV="$T/paths.env"
  # shellcheck disable=SC1091
  . "$W/scripts/lib/paths.sh"; sc_load_paths
  # shellcheck disable=SC1091
  . "$W/scripts/lib/credentials.sh"; . "$W/scripts/lib/git-wip.sh"
  git_wip_at_risk
) > "$T/risk"
has "the library says changed since the recorded day" $'app\tuntracked\t.*\tchanged since 20261021' "$T/risk"

echo
echo "================ an artifacts-only host ================"
mkdir -p "$H/.claude"; printf '{"hooks":{"SessionEnd":[{"hooks":[{"command":"archive-conversation --artifacts-only"}]}]}}\n' > "$H/.claude/settings.json"
run_er
has   "unarchived sessions there are lost by design, and said so" 'exist only on this Mac: this host archives artifacts only' "$T/out"
hasnt "no archive command is offered across the privacy boundary" $'^transcripts\t.*archive-conversation' "$STATE/report.tsv"
rm -f "$H/.claude/settings.json"

echo
echo "================ the export stamp ================"
touch "$HSTATE/codex.exported"
run_er
hasnt "Codex is quiet once the export is newer than every session file" 'Codex session file' "$T/out"
has "and says it is exported" 'ok    Codex sessions exported' "$T/out"
sleep 1; echo '{}' >> "$H/.codex/sessions/2026/10/rollout-1.jsonl"
run_er
has "a session file written after the export is named" '1 Codex session file\(s\) changed since' "$T/out"

echo
echo "================ the backup's own state ================"
printf 'RUN_DATE\t20261021\nSTATUS\tfailed\nFAILED\t2\n' > "$GSTATE/last-run.tsv"
# The row shape git-wip-backup's record_skip writes: day name kind path bytes cap.
printf '20261021\tapp\tuntracked\t%s\t734003200\t524288000\n' "$H/Github/app" > "$GSTATE/oversize.tsv"
printf 'app\tsecrets/id_rsa\napp\tstash@{0}: .env\n' > "$GSTATE/held.tsv"
# A secret-looking name in unpushed history the snapshot bundled (review
# round 2, M2): in Drive by design, named so the owner can rewrite it.
printf 'app\tbranches\tconfig/.env\n' > "$GSTATE/history.tsv"
run_er
has "a failed verification is named"            'had 2 failure\(s\): an artefact that failed verification' "$T/out"
has "an artefact over the cap is named"         'over the 500 MB cap.*app untracked \(700 MB\)' "$T/out"
has "a held credential-looking file is named"   'kept off Drive by design.*app/secrets/id_rsa' "$T/out"
has "a stash held back whole is named"          'kept off Drive by design.*stash@\{0\} in app \(holds .env\)' "$T/out"
has "a secret in bundled unpushed history is named" $'^git-history\t1 secret-looking file\\(s\\) are in unpushed history .*app branches: config/.env' "$STATE/report.tsv"
pending_items
has "pending words it as a check, not a loss"   '^Check: 1 secret-looking file\(s\) are in unpushed history' "$T/items"
hasnt "and not as something an erase would lose" '^Erase would lose: 1 secret-looking file\(s\) are in unpushed' "$T/items"
printf 'RUN_DATE\t20261021\nSTATUS\tunmounted\n' > "$GSTATE/last-run.tsv"
run_er
has "a run that found Drive unmounted is named" 'wrote nothing: this host.s Drive was not mounted' "$T/out"
printf 'RUN_DATE\t20261021\nSTATUS\tno-role\n' > "$GSTATE/last-run.tsv"
run_er
has "a run on a Mac with no declared role is named" 'wrote nothing: this host.s role \(SC_ROLE\) is not in paths.env' "$T/out"
# A paths.env older than the owner table (the two lists became one variable,
# 2026-12-03): the run wrote nothing, and the fix is a switch.
printf 'RUN_DATE\t20261021\nSTATUS\tno-owners\n' > "$GSTATE/last-run.tsv"
run_er
has "a run that found no owner table is named" 'wrote nothing: paths.env carries no owner table \(SC_GIT_OWNERS' "$T/out"
has "... as its own finding, fixed by a switch" $'^git-run\tgit-wip-backup wrote nothing: paths.env carries no owner table' "$STATE/report.tsv"
# No credential table (issue #359): the snapshot's deny list would be short
# of the declared names, so the run wrote nothing.
printf 'RUN_DATE\t20261021\nSTATUS\tno-cred-table\n' > "$GSTATE/last-run.tsv"
run_er
has "a run that found no credential table is named" $'^git-run\tgit-wip-backup wrote nothing: this Mac renders no credential table .*\tnix-switch' "$STATE/report.tsv"
rm -f "$GSTATE/last-run.tsv" "$GSTATE/oversize.tsv" "$GSTATE/held.tsv" "$GSTATE/history.tsv"

echo
echo "================ Desktop, Documents and the Drive ================"
rm "$H/Documents"; mkdir "$H/Documents"; echo doc > "$H/Documents/plan.pages"
run_er
has "a real ~/Documents is named" '~/Documents is a real local folder, not the link into' "$T/out"
rm -rf "$H/Documents"; ln -s "$DRIVE" "$H/Documents"
sed -i '' "s#^SC_MY_DRIVE=.*#SC_MY_DRIVE='$T/nodrive/My Drive'#" "$T/paths.env"
run_er
has "an unmounted Drive is named" 'Google Drive is not mounted' "$T/out"
sed -i '' "s#^SC_MY_DRIVE=.*#SC_MY_DRIVE='$DRIVE'#" "$T/paths.env"

echo
echo "================ Messages: reported here, left to pending's own item ================"
sed -i '' "s#^SC_MESSAGES_BACKUP=.*#SC_MESSAGES_BACKUP='1'#" "$T/paths.env"
mkdir -p "$H/Library/Messages"; : > "$H/Library/Messages/chat.db"
printf '%s messages-backup: copied chat.db (1 MB) into 2026-09-01\n' "$(/bin/date -v-30d '+%Y-%m-%d %H:%M:%S')" \
  > "$H/.cache/system-config/messages-backup.log"
run_er
has "an old Messages copy is in the report" $'^messages-backup\t' "$STATE/report.tsv"
pending_items
hasnt "pending does not name it twice" 'messages-backup' "$T/items"

echo
echo "================ pending and the report's own age ================"
mv "$STATE/report.tsv" "$STATE/report.keep"
pending_items
is "a missing report is one item" "$(wc -l < "$T/items" | tr -d ' ')" 1
has "naming the command that makes one" $'\terase-readiness$' "$T/items"
{ printf '# erase-readiness %s old\n' "$(( $(date +%s) - 10 * 86400 ))"; grep -v '^#' "$STATE/report.keep"; } > "$STATE/report.tsv"
pending_items
has "a ten-day-old report says how old it is" 'report is 10 days old' "$T/items"

echo
echo "================ credentials: one table, the rows this Mac holds ================"
# The rows are this Mac's declared table (scripts/lib/credential-files.sh
# reads it), which sync-credentials restores and captures from: a row
# declared there is reported here with no edit.
has "the remedy is the capture that clears it" $'^credentials\t.*\tsync-credentials --capture$' "$STATE/report.tsv"
mkdir -p "$H/Library/Application Support/TablePro"; echo '{}' > "$H/Library/Application Support/TablePro/connections.json"
run_er
has "TablePro connections the secrets do not hold are named" 'local credential\(s\) are not in secrets.env.age.*tablepro' "$T/out"
echo rotated > "$H/.npmrc"
run_er
has "a live file that differs from its secret is named" 'local credential\(s\) are not in secrets.env.age, or differ from it: .*npmrc' "$T/out"
env HOME="$H" SC_PATHS_ENV="$T/paths.env" AGE_KEY_FILE="$AGEK" SECRETS_ENC="$ENC" ICLOUD_ROOT="$T/icloud-root" \
  bash "$W/scripts/sync-credentials.sh" --capture "$CRED" >/dev/null 2>&1
run_er
hasnt "once captured, nothing is named" 'local credential\(s\) are not in secrets' "$T/out"
has "and the report says they are kept" 'credentials are in secrets.env.age' "$T/out"
AGEK_RUN="$T/absent-key.txt" run_er
has "secrets that do not decrypt here are 'cannot verify', not safe" 'Cannot verify the local credentials are in secrets.env.age' "$T/out"
cp "$ENC.base" "$ENC"; echo token > "$H/.npmrc"
# A copy of the script with no sync-credentials beside it or on PATH (the
# real ~/.local/bin taken off PATH too): "cannot verify", never silence.
mkdir -p "$T/er-copy"; cp "$ER" "$T/er-copy/erase-readiness.sh"; ln -s "$W/scripts/lib" "$T/er-copy/lib"
NOSC_PATH="$(printf '%s' "$PATH" | tr ':' '\n' | grep -v '/\.local/bin$' | paste -sd: -)"
env PATH="$NOSC_PATH" HOME="$H" SC_PATHS_ENV="$T/paths.env" ERASE_READINESS_STATE="$STATE" \
    AGE_KEY_FILE="$AGEK" SECRETS_ENC="$ENC" ICLOUD_ROOT="$T/icloud-root" \
    GIT_WIP_ROOT="$H/Github" GIT_WIP_STATE_DIR="$GSTATE" AGENT_HIVE_STATE="$HSTATE" \
    CODEX_HOME="$H/.codex" CLAUDE_CODE_SESSION_ID= /bin/bash "$T/er-copy/erase-readiness.sh" --check > "$T/out" 2>&1
has "no sync-credentials to ask: cannot verify, by name" 'Cannot verify the local credentials are in secrets.env.age: sync-credentials was not found' "$T/out"
export SC_CRED_TABLE="$T/cred-table-unheld"
run_er
hasnt "a credential this Mac does not hold is not reported" 'local credential\(s\) are not in secrets' "$T/out"
hasnt "nor a cannot-verify for it" 'Cannot verify the local credentials' "$T/out"
has "the report says they are kept: nothing is held here" 'credentials are in secrets.env.age' "$T/out"
# The role's name decides nothing (until 2026-12-03 the rows said "work"):
# held rows are reported on a Mac whose role is called personal.
export SC_CRED_TABLE="$T/cred-table"
sed -i '' "s#^SC_ROLE=.*#SC_ROLE='personal'#" "$T/paths.env"
echo rotated-again > "$H/.npmrc"
run_er
has "held rows are reported whatever the role is called" 'local credential\(s\) are not in secrets.env.age, or differ from it: .*npmrc' "$T/out"
echo token > "$H/.npmrc"
sed -i '' "s#^SC_ROLE=.*#SC_ROLE='work'#" "$T/paths.env"
# No table, and a damaged one: "cannot verify", never "kept".
printf 'file|Bad Name|.x|600|1\n' > "$T/bad-table"
for tbl in "$T/absent-table" "$T/bad-table"; do
  export SC_CRED_TABLE="$tbl"
  run_er
  has "${tbl##*/}: cannot verify, by name" 'Cannot verify the local credentials are in secrets.env.age: this Mac renders no credential table' "$T/out"
  hasnt "${tbl##*/}: never 'kept'" 'credentials are in secrets.env.age$' "$T/out"
  has "${tbl##*/}: the fix is a switch" $'^credentials\tCannot verify .* credential table.*\tnix-switch' "$STATE/report.tsv"
done
export SC_CRED_TABLE="$T/cred-table"

echo
echo "================ git work the backup never writes here ================"
# plans.git's shape: bare, history, no remote. per: a personal repo on the
# work host. Both hold work no snapshot on this Mac will ever take.
git init -q --bare -b main "$H/Github/plans.git"
git -C "$H/Github/app" push -q "$H/Github/plans.git" main 2>/dev/null
git init -q -b main "$H/Github/per"
( cd "$H/Github/per" && echo p > p.txt && git add p.txt && git commit -qm p && git remote add origin git@github.com:me/per.git )
# plans.git's real shape on the work Mac (review round 2, M5): a bare clone
# with a personal remote and no remote-tracking ref, so every commit reads as
# unpushed and "git push" can never clear it.
git clone -q --bare "$T/remote.git" "$H/Github/mirror.git" 2>/dev/null
git -C "$H/Github/mirror.git" remote set-url origin git@github.com:me/mirror.git
run_er
has "a bare clone with nothing to compare against is named once, as such" \
    $'^git-noupstream\t1 bare repo\\(s\\) .* no remote-tracking ref, so what is pushed cannot be told \\(no upstream to compare against\\): ~/Github/mirror.git \\(branches\\)' "$STATE/report.tsv"
has "its remedy is a fetch refspec or a declaration, not a push" \
    $'^git-noupstream\t.*\tgit -C <repo> config remote.origin.fetch .*sc.eraseReady.gitSides' "$STATE/report.tsv"
hasnt "it is not among the repos to push" '^git-foreign.*mirror' "$STATE/report.tsv"
has "an unowned repo is not backed up, and said so with its path" \
    $'^git-unknown\t1 item\\(s\\) .* not backed up: owner unknown .*~/Github/plans.git \\(branches\\)' "$STATE/report.tsv"
has "the screen lists the path on its own line" 'not backed up: owner unknown: ~/Github/plans.git \(branches\)' "$T/out"
has "a personal repo on the work host is named apart" \
    $'^git-foreign\t1 personal repo\\(s\\) hold git work this work Mac never snapshots.*per \\(branches\\)' "$STATE/report.tsv"
hasnt "neither is counted as work newer than the snapshot" 'hold git work newer.*(plans|per)' "$T/out"
pending_items
has "pending names the unowned repo" '^Erase would lose: 1 item\(s\) .* not backed up: owner unknown' "$T/items"
printf "SC_GIT_WIP_SIDES='none:plans.git|none:mirror.git'\n" >> "$T/paths.env"
run_er
hasnt "a none declaration silences it" 'owner unknown' "$T/out"
hasnt "and silences a bare clone of a known owner too (the work host's plans.git)" 'mirror' "$T/out"
sed -i '' "s#^SC_ROLE=.*#SC_ROLE='personal'#" "$T/paths.env"
run_er
hasnt "on the personal host the personal repo is its own" '^git-foreign.*per \(' "$STATE/report.tsv"
has   "and the work repo is the one named apart" $'^git-foreign\t1 work repo\\(s\\) hold git work this personal Mac never snapshots.*app \\(' "$STATE/report.tsv"
# A Mac of a label of its own: neither repo is its side's, and the sides are
# named as found (until 2026-12-03 "the other side" was whichever of two
# built-in names the Mac was not, so this read "work").
sed -i '' "s#^SC_ROLE=.*#SC_ROLE='lab7'#" "$T/paths.env"
run_er
has   "on a Mac of another label both repos are named apart, by their sides" $'^git-foreign\t2 (work, personal|personal, work) repo\\(s\\) hold git work this lab7 Mac never snapshots' "$STATE/report.tsv"
sed -i '' "s#^SC_ROLE=.*#SC_ROLE='work'#" "$T/paths.env"

echo
echo "================ a declared home allowlist ================"
run_er
has "the stray home items are named" 'outside the cloud and the allowlist' "$T/out"
has "the remedy names the declared option" $'^home\t.*\tmove them into the cloud filing tree, or declare a deliberate name in sc.eraseReady.homeAllow' "$STATE/report.tsv"
printf "SC_ERASE_HOME_ALLOW='notes.txt|Movies'\n" >> "$T/paths.env"
run_er
hasnt "sc.eraseReady.homeAllow (paths.env) clears them" 'outside the cloud and the allowlist' "$T/out"

echo
echo "================ fleet doctor fails on the same durable gaps ================"
# 2026-11-30: `fleet doctor` (scripts/lib/fleetlib/cmd_doctor.py) answers "what
# durable thing is not in Drive" from the same local evidence as this report, so
# the two must agree on the conditions they share: Claude sessions not archived,
# and Codex sessions newer than the last complete hive export. It adds checks
# this report does not make (the hive itself, plans, sign-in folders in a cloud).
rm -rf "$H/.gemini"      # agy has its own flag here; keep the comparison to the two shared kinds
mkdir -p "$DRIVE/Hive"
{ grep -v '^SC_ANTIGRAVITY_CLI=' "$T/paths.env"; printf "SC_ANTIGRAVITY_CLI='1'\nSC_HIVE_DIR='%s'\nSC_PLANS_GIT_DIR='%s'\n" "$DRIVE/Hive" "$T/no-plans.git"; } > "$T/paths-doctor.env"
fleet_doctor() {   # fleet_doctor: the doctor under the same scratch world; rc in $DRC, JSON in $T/doctor.json
  env HOME="$H" FLEET_PATHS_ENV="$T/paths-doctor.env" FLEET_STATE_DIR="$T/fleet-state" FLEET_CACHE_DIR="$T/fleet-cache" \
      FLEET_CONFIG_DIR="$T/fleet-config" FLEET_HIVE_DIR= AGENT_HIVE_STATE="$HSTATE" CODEX_HOME="$H/.codex" \
      FLEET_ARCHIVE_BIN="$H/.local/bin/archive-conversation" python3 "$W/scripts/fleet.py" doctor --json > "$T/doctor.json" 2> "$T/doctor.err"
  DRC=$?
}
doctor_status() {
  python3 - "$T/doctor.json" "$1" <<'PY'
import json, sys
print({row["id"]: row["status"] for row in json.load(open(sys.argv[1]))["checks"]}[sys.argv[2]])
PY
}
# Both conditions at once.
echo 3 > "$H/.stub-count"
touch "$HSTATE/codex.exported"; sleep 1; echo '{}' >> "$H/.codex/sessions/2026/10/rollout-1.jsonl"
run_er --check
has "erase-readiness names the unarchived sessions" '3 Claude session\(s\) are not archived' "$T/out"
has "erase-readiness names the Codex session newer than the export" '1 Codex session file\(s\) changed since the last complete hive export' "$T/out"
fleet_doctor
is "fleet doctor exits 1 on the same two conditions" "$DRC" 1
is "its transcripts check is a gap" "$(doctor_status claude-transcripts)" gap
is "its Codex export check is a gap" "$(doctor_status agent-hive-codex)" gap
# Each condition alone, then neither.
echo 0 > "$H/.stub-count"
run_er --check; fleet_doctor
hasnt "erase-readiness no longer counts the sessions" 'Claude session\(s\) are not archived' "$T/out"
is "fleet doctor's transcripts check is ok with them" "$(doctor_status claude-transcripts)" ok
is "and still fails on the Codex session" "$DRC" 1
touch "$HSTATE/codex.exported"
run_er --check; fleet_doctor
hasnt "erase-readiness clears the Codex row once the export is newer" 'Codex session file' "$T/out"
is "fleet doctor's Codex check is ok" "$(doctor_status agent-hive-codex)" ok
is "fleet doctor exits 0 when nothing durable is missing" "$DRC" 0
# What only the doctor can see: a sign-in folder inside the Drive.
mkdir -p "$DRIVE/mcp-auth"; ln -s "$DRIVE/mcp-auth" "$H/.mcp-auth"
fleet_doctor
is "a sign-in folder resolving into the Drive fails it" "$DRC" 1
is "through its mcp-auth check" "$(doctor_status mcp-auth)" gap
rm -f "$H/.mcp-auth"

# A weekly backup that refused (a paths.env that does not say where its
# snapshot goes) ran nothing, so it must not be counted as a run. The line is
# the script's own, written by running it against this scratch world, never
# typed here: a reworded refusal that matched the verdict pattern again would
# otherwise keep this green.
rm -f "$H/.cache/system-config/resilience-backup.log"
env HOME="$H" SC_PATHS_ENV="$T/paths.env" bash "$W/scripts/resilience-backup.sh" > "$T/refused.out" 2>&1
has "the scratch weekly backup refused (no destination in paths.env)" 'does not say where this host.s weekly snapshot goes' "$H/.cache/system-config/resilience-backup.log"
run_er
has "a refused weekly backup is not counted as a run" 'No resilience-backup run is recorded on this Mac' "$T/out"
hasnt "... and is never reported as one that ran today" 'resilience-backup ran [0-9?]+ day' "$T/out"

echo
printf 'erase-readiness: %d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ]
