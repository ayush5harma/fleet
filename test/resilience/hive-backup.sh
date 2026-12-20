#!/usr/bin/env bash
# resilience-backup against a scratch hive and a scratch snapshot root: the
# seven states --hive-only can land in, plus the four regressions the PR #40
# review found. No cloud is touched, nothing needs root, the network or a
# Google account: every path comes from the script's own documented overrides
# (SC_PATHS_ENV, RESILIENCE_DIR, HOME).
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RB="$W/scripts/resilience-backup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()  { if [ -e "$1" ]; then ok "$2"; else bad "$2 -- missing $1"; fi; }
hasnt(){ if [ -e "$1" ]; then bad "$2 -- $1 exists"; else ok "$2"; fi; }

H="$T/drive/[02] Work/[06] Claude Hive"
DEST_ROOT="$T/icloud/[05] Backups"
mkdir -p "$H/memory" "$H/rules" "$DEST_ROOT" "$T/home"
printf 'global\n'  > "$H/CLAUDE.md"
printf 'one\n'     > "$H/memory/f1.md"
printf 'two\n'     > "$H/memory/f2.md"
printf 'a rule\n'  > "$H/rules/global-memory.md"

cat > "$T/paths.env" <<EOF
SC_HOST='ScratchHost'
SC_HIVE_DIR='$H'
SC_SYSTEM_REPO='$T/no-repo'
SC_PLANS_GIT_DIR='$T/no.git'
SC_CREDENTIALS_DIR='$T/icloud/[90] System/Credentials'
SC_ROLE='work'
EOF
# The credential table a switch renders (issue #359), as a scratch file.
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/test/lib/cred-table.sh"
cred_table_fixture "$T/cred-table" 1
export SC_CRED_TABLE="$T/cred-table"

run() {   # run [args...] -- prints stdout+stderr with the temp root masked
  HOME="$T/home" SC_PATHS_ENV="$T/paths.env" RESILIENCE_DIR="$DEST_ROOT" \
    bash "$RB" "$@" 2>&1 | sed "s#$T#<T>#g"
}
rc_of() { HOME="$T/home" SC_PATHS_ENV="$T/paths.env" RESILIENCE_DIR="$DEST_ROOT" \
            bash "$RB" "$@" >/dev/null 2>&1; echo $?; }
newest() { /bin/ls -1dt "$DEST_ROOT/ScratchHost"/*/ 2>/dev/null | head -1 | sed 's#/$##'; }
snapcount() { /bin/ls -1d "$DEST_ROOT/ScratchHost"/*/ 2>/dev/null | wc -l | tr -d ' '; }
files_in() { /usr/bin/tar -tzf "$1" 2>/dev/null | /usr/bin/grep -c '[^/]$'; }
logline() { /usr/bin/tail -1 "$T/home/.cache/system-config/resilience-backup.log"; }

echo "================ 1. no snapshot yet: --hive-only starts one ================"
out="$(run --hive-only)"
D="$(newest)"
is  "one snapshot created"            "$(snapcount)" "1"
has "$D/claude-hive.tgz"              "the hive tar is there"
is  "it holds the hive's files"       "$(files_in "$D/claude-hive.tgz")" "4"
case "$out" in *"packed the hive"*) ok "it says what it did" ;; *) bad "it says what it did (got: $out)" ;; esac

echo "================ 2. unchanged hive: silent, free, nothing rewritten ======="
before="$(/sbin/md5 -q "$D/claude-hive.tgz")"
mt_before="$(/usr/bin/stat -f%m "$D/claude-hive.tgz")"
out="$(run --hive-only)"
is  "prints nothing"                  "$out" ""
is  "exit 0"                          "$(rc_of --hive-only)" "0"
is  "the tar is not rewritten"        "$(/usr/bin/stat -f%m "$D/claude-hive.tgz")" "$mt_before"
case "$(logline)" in *"hive unchanged"*) ok "the log says why" ;; *) bad "the log says why (got: $(logline))" ;; esac

echo "================ 3. changed hive: repacks into the SAME snapshot ========="
printf 'three\n' > "$H/memory/f3.md"
run --hive-only >/dev/null
is  "still one snapshot"              "$(snapcount)" "1"
is  "same snapshot directory"         "$(newest)" "$D"
is  "the new file is in the tar"      "$(files_in "$D/claude-hive.tgz")" "5"
if [ "$(/sbin/md5 -q "$D/claude-hive.tgz")" != "$before" ]; then ok "the tar really changed"; else bad "the tar really changed"; fi

echo "================ 4. a RENAME is not mistaken for 'unchanged' ============="
# Same count, same bytes, same file mtimes -- the PR #40 review's low.
/bin/mv "$H/memory/f3.md" "$H/memory/renamed.md"
run --hive-only >/dev/null
if /usr/bin/tar -tzf "$D/claude-hive.tgz" | /usr/bin/grep -q 'renamed.md'; then ok "the rename is captured"; else bad "the rename is captured"; fi

echo "================ 5. an INTERRUPTED run keeps the previous good copy ======"
# The PR #40 review's high: --hive-only writes into a snapshot whose hive tar
# is the only good copy off the Mac, so a kill mid-tar must not touch it.
# shellcheck source=/dev/null
. "$W/scripts/lib/proc.sh"
cp "$D/claude-hive.tgz" "$T/pre-kill.tgz"
/bin/dd if=/dev/urandom of="$H/memory/big.bin" bs=1048576 count=400 2>/dev/null
krc=0
HOME="$T/home" SC_PATHS_ENV="$T/paths.env" RESILIENCE_DIR="$DEST_ROOT" \
  run_bounded 2 bash "$RB" --hive-only || krc=$?
is  "the bound fired"                 "$krc" "124"
if /usr/bin/cmp -s "$D/claude-hive.tgz" "$T/pre-kill.tgz"; then ok "the previous good copy is byte-identical"; else bad "the previous good copy is byte-identical"; fi
if /usr/bin/tar -tzf "$D/claude-hive.tgz" >/dev/null 2>&1; then ok "and still readable"; else bad "and still readable"; fi
is  "no half-written archive is published (the tar and its manifest only)" "$(/bin/ls "$D" | wc -l | tr -d ' ')" "2"
/bin/rm -f "$H/memory/big.bin"
/usr/bin/find "$D" -name '.claude-hive.*' -delete 2>/dev/null   # the killed run's temp

echo "================ 6. an UNREADABLE hive: loud, exit 1, no stub =========="
cp "$D/claude-hive.tgz" "$T/pre-eperm.tgz"
chmod 000 "$H"
out="$(run --hive-only)"; krc="$(rc_of --hive-only)"
chmod 755 "$H"
is  "exit 1"                          "$krc" "1"
case "$out" in *"unreadable from here (TCC)"*) ok "it names the cause" ;; *) bad "it names the cause (got: $out)" ;; esac
if /usr/bin/cmp -s "$D/claude-hive.tgz" "$T/pre-eperm.tgz"; then ok "the existing tar is untouched"; else bad "the existing tar is untouched"; fi
is  "no extra snapshot"               "$(snapcount)" "1"

echo "================ 7. a directory-only archive is a FAILURE =============="
# The real broken snapshots held exactly ONE entry: the hive's top directory,
# stat'ed before the listing was refused. Reproduce that shape through the
# claude-settings tar, which has no readability pre-check of its own.
mkdir -p "$T/home/.claude/skills/inner"; printf 'x\n' > "$T/home/.claude/skills/inner/a"
chmod 000 "$T/home/.claude/skills"
out="$(run)"
chmod -R 755 "$T/home/.claude/skills"
case "$out" in *"0 file(s) in 1 entries"*) ok "0 files in 1 entry is reported as FAILED" ;; *) bad "0 files in 1 entry is reported as FAILED (got: $out)" ;; esac
case "$out" in *"resilience-backup: FAILED"*) ok "the run's verdict is FAILED" ;; *) bad "the run's verdict is FAILED" ;; esac
hasnt "$(newest)/claude-settings.tgz"  "no stub archive is published"

echo "================ 7b. THE VERDICT CONTRACT, emitted not typed ==========="
# The weekly run whose ONLY casualty is the hive -- this fleet's every Sunday.
# pending-setup.sh matches that verdict byte for byte to decide NOT to report,
# so the string has to be pinned to what the writer really produces: asserted
# against a literal on both sides, a later rewording would leave both suites
# green while pending fired on every switch of both Macs for ever (the final
# review's medium, and the defect this whole commit exists to remove).
chmod 000 "$H"
out="$(run)"
chmod 755 "$H"
case "$out" in
  *"resilience-backup: FAILED (claude-hive)"*) ok "a hive-only weekly failure emits the exact verdict pending skips" ;;
  *) bad "a hive-only weekly failure emits the exact verdict pending skips (got: $out)" ;;
esac
# ...and the OTHER form carries the parts in brackets, which pending prints.
mkdir -p "$T/home/.claude/skills/inner"; printf 'y\n' > "$T/home/.claude/skills/inner/b"
chmod 000 "$H"; chmod 000 "$T/home/.claude/skills"
out="$(run)"
chmod 755 "$H"; chmod -R 755 "$T/home/.claude/skills"
case "$out" in
  *"resilience-backup: FAILED [claude-hive claude-settings]"*) ok "a mixed failure lists every part, in order" ;;
  *) bad "a mixed failure lists every part (got: $(printf '%s' "$out" | /usr/bin/grep 'resilience-backup: FAILED'))" ;;
esac

echo "================ 8. a live lock makes the second run skip =============="
/usr/bin/perl -e 'symlink($ARGV[0], $ARGV[1]) or die' "$$" "$T/home/.cache/system-config/resilience-backup.lock"
printf 'four\n' > "$H/memory/f4.md"
out="$(run --hive-only)"
is  "the switch's pass is quiet about it" "$out" ""
case "$(logline)" in *"another run (pid $$) is in progress"*) ok "the log names the holder" ;; *) bad "the log names the holder (got: $(logline))" ;; esac
out="$(run)"
case "$out" in *"another run (pid $$) is in progress"*) ok "the weekly run says it out loud" ;; *) bad "the weekly run says it out loud" ;; esac
/bin/rm -f "$T/home/.cache/system-config/resilience-backup.lock"

echo "================ 9. a snapshot older than a week is not repaired ========"
# Judged by the NAME, not the mtime: a repair writes into the directory, so
# mtime is "now" the moment it has been repaired once.
OLD="$DEST_ROOT/ScratchHost/2026-01-02_030405"
rm -rf "$DEST_ROOT/ScratchHost"; mkdir -p "$OLD"
printf 'old bundle\n' > "$OLD/system-config.bundle"
printf 'five\n' > "$H/memory/f5.md"
run --hive-only >/dev/null
is  "a new snapshot is started"       "$(snapcount)" "2"
hasnt "$OLD/claude-hive.tgz"          "the week-old one is left alone"
is  "its bundle is untouched"         "$(cat "$OLD/system-config.bundle")" "old bundle"
case "$(/usr/bin/grep -c 'starting a new one rather than mixing vintages' "$T/home/.cache/system-config/resilience-backup.log")" in 0) bad "the log says why" ;; *) ok "the log says why" ;; esac
# ...and a snapshot from today is still repaired in place.
rm -rf "$DEST_ROOT/ScratchHost"; TODAY="$DEST_ROOT/ScratchHost/$(date '+%Y-%m-%d')_000001"
mkdir -p "$TODAY"; printf 'today bundle\n' > "$TODAY/system-config.bundle"
printf 'six\n' > "$H/memory/f6.md"
run --hive-only >/dev/null
is  "today's snapshot is repaired in place" "$(snapcount)" "1"
has "$TODAY/claude-hive.tgz"          "the hive tar landed in it"
D="$TODAY"

echo "================ 10. an empty snapshot this run did not make survives ==="
E="$DEST_ROOT/ScratchHost/2026-12-31_000000"
mkdir -p "$E"
chmod 000 "$H"; run --hive-only >/dev/null; chmod 755 "$H"
has "$E" "a pre-existing empty snapshot is not removed by a failed run"

echo "================ 11. the full run still writes every artefact ==========="
rm -rf "$DEST_ROOT/ScratchHost"
mkdir -p "$T/home/.mcp-auth"; printf 'tok\n' > "$T/home/.mcp-auth/t.json"
printf '{}\n' > "$T/home/.claude/settings.json"
out="$(run)"
D2="$(newest)"
has "$D2/claude-hive.tgz"     "the hive tar"
hasnt "$D2/mcp-auth.tgz"      "the .mcp-auth sign-ins are not tarred (2026-11-30)"
is  "and no archive of the snapshot names them" "$(for f in "$D2"/*.tgz; do /usr/bin/tar -tzf "$f"; done | /usr/bin/grep -c 'mcp-auth')" "0"
has "$D2/claude-settings.tgz" "the claude-settings tar"
case "$out" in *"resilience-backup: OK"*) ok "the verdict is OK" ;; *) bad "the verdict is OK (got: $out)" ;; esac
is  "and the next --hive-only is free" "$(run --hive-only)" ""

echo "================ 12. the full run checks the credentials, and writes none of them ==="
# Until 2026-10-26 this run captured live credentials into the iCloud folder
# as plain files. Their copy is the CRED_*_B64 secret now, a git-tracked file
# no unattended run may rewrite, so the weekly run only CHECKS and logs the
# drift (pending names it). A scratch age identity and secrets.env.age, so
# the check decrypts nothing real.
mkdir -p "$T/icloud/[90] System"
printf 'live-boto\n' > "$T/home/.boto"
command -v age >/dev/null 2>&1 || export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"
if command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1; then
  age-keygen -o "$T/age-key.txt" 2>/dev/null
  printf 'GH_TOKEN=dummy\n' | age -r "$(age-keygen -y "$T/age-key.txt")" -o "$T/secrets.env.age"
  export AGE_KEY_FILE="$T/age-key.txt" SECRETS_ENC="$T/secrets.env.age"
  enc_before="$(/sbin/sha256 -q < "$T/secrets.env.age")"
  out="$(run)"
  case "$out" in *"credentials:  uncaptured boto"*) ok "the run logs the uncaptured credential" ;; *) bad "the run logs the uncaptured credential (got: $out)" ;; esac
  is  "nothing is written into iCloud" "$(find "$T/icloud" -type f -path '*Credentials*' | wc -l | tr -d ' ')" "0"
  is  "secrets.env.age is not rewritten" "$(/sbin/sha256 -q < "$T/secrets.env.age")" "$enc_before"
  case "$out" in *live-boto*) bad "the run never prints a content" ;; *) ok "the run never prints a content" ;; esac
  # No credential table (a generation older than the script): the log says
  # that, not "a missing credential", and the run goes on.
  out="$(SC_CRED_TABLE="$T/no-such-table" run)"
  case "$out" in *"credentials:  undeclared"*) ok "with no credential table the run logs why" ;; *) bad "with no credential table the run logs why (got: $out)" ;; esac
  case "$out" in *"names a missing credential"*) bad "... and does not call it a missing credential" ;; *) ok "... and does not call it a missing credential" ;; esac
  # As launchd runs it: ~/.local/bin/resilience-backup is a COPY (the script is
  # not executable in git), with no sibling, and sync-credentials is the
  # deployed command linked into the store.
  mkdir -p "$T/copy" "$T/home/.local/bin" "$T/home/Github"
  cp "$RB" "$T/copy/resilience-backup"
  ln -sfn "$(cd "$(dirname "$RB")/.." && pwd)" "$T/home/clone"
  ln -sfn "$(dirname "$RB")/sync-credentials.sh" "$T/home/.local/bin/sync-credentials"
  # The copy has no lib beside it; the declared checkout (SC_SYSTEM_REPO, as
  # paths.env carries it on a real Mac) is where it finds scripts/lib. A clone
  # at a fixed place under HOME is no longer guessed.
  out="$(HOME="$T/home" SC_SYSTEM_REPO="$T/home/clone" SC_PATHS_ENV="$T/paths.env" RESILIENCE_DIR="$DEST_ROOT" bash "$T/copy/resilience-backup" 2>&1)"
  case "$out" in *"credentials:  uncaptured boto"*) ok "the deployed copy still checks, through ~/.local/bin/sync-credentials" ;; *) bad "the deployed copy still checks, through ~/.local/bin/sync-credentials (got: $out)" ;; esac
  unset AGE_KEY_FILE SECRETS_ENC enc_before
else
  echo "  SKIP  age / age-keygen not on PATH: the credentials check is not exercised"
fi

echo "================ 13. what the archive leaves out: the flake's copies, nothing else ==="
# 2026-12-01: agy/packs and the store-linked entries of skills-export are copies
# the flake rewrites at every switch, and were 8,300 of the hive's 18,567
# entries when Drive had evicted them and the tar fetched each one. A real
# directory in ~/.claude/skills (hand-made, or Claude Code's own `synced/`) is not
# rebuilt by the flake and stays.
reset_hive() { /bin/rm -rf "$DEST_ROOT/ScratchHost" "$T/home/.local/state/system-config/resilience-backup"; }
reset_hive
mkdir -p "$H/agy/packs/pack-a/skills/s1" "$H/agy/brain" "$H/skills-export/ecc" "$H/skills-export/synced" "$H/skills-export/handmade" \
         "$T/home/.claude/skills/handmade" "$T/home/.claude/skills/synced"
printf 'p\n' > "$H/agy/packs/pack-a/skills/s1/SKILL.md"
printf 'b\n' > "$H/agy/brain/session.pb"
printf 'e\n' > "$H/skills-export/ecc/SKILL.md"
printf 's\n' > "$H/skills-export/synced/SKILL.md"
printf 'h\n' > "$H/skills-export/handmade/SKILL.md"
ln -s /nix/store/zzzz-fake-pack "$T/home/.claude/skills/ecc"
run --hive-only >/dev/null
D="$(newest)"
listing="$(/usr/bin/tar -tzf "$D/claude-hive.tgz")"
has_member()  { case "$listing" in *"$1"*) ok "archive holds $1" ;; *) bad "archive holds $1" ;; esac; }
lacks_member(){ case "$listing" in *"$1"*) bad "archive leaves out $1" ;; *) ok "archive leaves out $1" ;; esac; }
has_member  "[06] Claude Hive/agy/brain/session.pb"
has_member  "[06] Claude Hive/memory/f1.md"
has_member  "[06] Claude Hive/skills-export/synced/SKILL.md"
has_member  "[06] Claude Hive/skills-export/handmade/SKILL.md"
lacks_member "agy/packs"
lacks_member "skills-export/ecc"
has "$D/claude-hive.manifest.txt" "a manifest sits beside the tar"
man="$(cat "$D/claude-hive.manifest.txt")"
case "$man" in *"agy/packs"*"skills-export/ecc"*) ok "the manifest names what was left out" ;; *) bad "the manifest names what was left out (got: $man)" ;; esac
# A pack the switch rewrites is not a change of the hive: nothing repacked.
printf 'rewritten\n' > "$H/agy/packs/pack-a/skills/s1/SKILL.md"
out="$(run --hive-only)"
is  "a rewritten pack is not a change (silent)" "$out" ""
printf 'edited\n' > "$H/skills-export/handmade/SKILL.md"
out="$(run --hive-only)"
case "$out" in *"packed the hive"*) ok "a hand-made skill that changed is repacked" ;; *) bad "a hand-made skill that changed is repacked (got: $out)" ;; esac
# No readable ~/.claude/skills: nothing of skills-export is excluded.
/bin/rm -rf "$T/home/.claude/skills"; reset_hive
run --hive-only >/dev/null; D="$(newest)"
case "$(/usr/bin/tar -tzf "$D/claude-hive.tgz")" in *"skills-export/ecc/SKILL.md"*) ok "without ~/.claude/skills all of skills-export is kept" ;; *) bad "without ~/.claude/skills all of skills-export is kept" ;; esac
case "$(/usr/bin/tar -tzf "$D/claude-hive.tgz")" in *"agy/packs"*) bad "agy/packs is left out whatever ~/.claude/skills holds" ;; *) ok "agy/packs is left out whatever ~/.claude/skills holds" ;; esac

echo "================ 14. cloud-only files: never read by tar, requested, deferred ==="
# A scratch file cannot be made dataless, so the flag the scan looks for is
# overridden to `hidden` (chflags) and the file is made unreadable (000): a tar
# that opened it would fail, so a clean exit proves it was never read. The stub
# stands in for the one-byte read that asks Drive for a file.
# Real shape, 2026-12-01: 12,084 files evicted, 3 h 54 min through tar; the
# 600 s switch jobs were killed.
reset_hive
printf '#!/bin/bash\necho "$3" >> "%s/asked"\n' "$T" > "$T/ask-only"; chmod +x "$T/ask-only"
: > "$T/asked"
printf 'cloud\n' > "$H/memory/cloudy.md"; /usr/bin/chflags hidden "$H/memory/cloudy.md"; chmod 000 "$H/memory/cloudy.md"
export RESILIENCE_CLOUD_FLAG=hidden RESILIENCE_PROBE_HEAD="$T/ask-only"
out="$(run --hive-only)"; D="$(newest)"
case "$out" in *FAILED*|*WARNING*) bad "a deferral is neither FAILED nor WARNING (got: $out)" ;; *) ok "a deferral is neither FAILED nor WARNING" ;; esac
case "$out" in *"1 of "*" file(s) were cloud-only and are deferred to the next run"*) ok "it says how many files wait for the next run" ;; *) bad "it says how many files wait for the next run (got: $out)" ;; esac
has "$D/claude-hive.tgz" "the tar is published without it"
case "$(/usr/bin/tar -tzf "$D/claude-hive.tgz")" in *cloudy.md*) bad "the cloud-only file is not in the archive" ;; *) ok "the cloud-only file is not in the archive" ;; esac
case "$(/usr/bin/tar -tzf "$D/claude-hive.tgz")" in *"memory/f1.md"*) ok "the local files are" ;; *) bad "the local files are" ;; esac
case "$(cat "$T/asked")" in *"memory/cloudy.md"*) ok "Drive was asked for the file" ;; *) bad "Drive was asked for the file" ;; esac
case "$(cat "$D/claude-hive.manifest.txt")" in *"memory/cloudy.md"*) ok "the manifest lists the deferred file" ;; *) bad "the manifest lists the deferred file" ;; esac
is  "the exit status is 0" "$(rc_of --hive-only)" "0"
# Deferred files mean the stamp was not written, so the next run looks again.
out="$(run --hive-only)"
case "$out" in *"deferred"*) ok "the next run looks again (no 'unchanged' stamp)" ;; *) bad "the next run looks again (got: $out)" ;; esac
led="$T/home/.local/state/system-config/resilience-backup/hive-deferred.tsv"
case "$(cat "$led")" in *"memory/cloudy.md"*) ok "the deferral is in the ledger" ;; *) bad "the deferral is in the ledger" ;; esac
first_a="$(/usr/bin/cut -f1 "$led")"; sleep 1; run --hive-only >/dev/null
is  "a file keeps the day it was first seen" "$(/usr/bin/cut -f1 "$led")" "$first_a"

echo "================ 15. Drive serves the request: the file is in the next archive, nothing deferred ==="
printf '#!/bin/bash\n/usr/bin/chflags nohidden "$3"; chmod 644 "$3"\n' > "$T/serve"; chmod +x "$T/serve"
out="$(RESILIENCE_PROBE_HEAD="$T/serve" run --hive-only)"; D="$(newest)"
case "$out" in *deferred*) bad "nothing is deferred once Drive serves it (got: $out)" ;; *) ok "nothing is deferred once Drive serves it" ;; esac
case "$(/usr/bin/tar -tzf "$D/claude-hive.tgz")" in *"memory/cloudy.md"*) ok "the file is in the archive" ;; *) bad "the file is in the archive" ;; esac
is  "the ledger is empty again" "$(wc -c < "$led" | tr -d ' ')" "0"
is  "and the hive reads as unchanged next time" "$(run --hive-only)" ""

echo "================ 16. a Drive that does not answer is bounded, not waited on ==="
/usr/bin/chflags hidden "$H/memory/cloudy.md"; chmod 000 "$H/memory/cloudy.md"; printf 'newer\n' > "$H/memory/f1.md"
printf '#!/bin/bash\nsleep 30\n' > "$T/slow-head"; chmod +x "$T/slow-head"
t0="$(date +%s)"
out="$(RESILIENCE_PROBE_HEAD="$T/slow-head" RESILIENCE_PREFETCH_SECS=2 run --hive-only)"
t1="$(date +%s)"
if [ $((t1 - t0)) -lt 20 ]; then ok "the run took $((t1 - t0)) s, not the readers' 30 s"; else bad "the run took $((t1 - t0)) s"; fi
case "$out" in *FAILED*) bad "a stalled Drive is a deferral, not FAILED (got: $out)" ;; *) ok "a stalled Drive is a deferral, not FAILED" ;; esac
case "$out" in *deferred*) ok "the file is deferred" ;; *) bad "the file is deferred (got: $out)" ;; esac
if /usr/bin/pgrep -f "$T/slow-head" >/dev/null 2>&1; then bad "no reader outlives the bound"; else ok "no reader outlives the bound"; fi

echo "================ 17. most of the hive cloud-only: the previous archive is kept ==="
# 2026-10-25: 2,229 of 2,276 files evicted. A tar of the rest would have held 2%
# and replaced a good copy with it while reporting success.
D="$(newest)"; cp "$D/claude-hive.tgz" "$T/pre-mostly.tgz"
for f in CLAUDE.md memory/f2.md rules/global-memory.md; do /usr/bin/chflags hidden "$H/$f"; chmod 000 "$H/$f"; done
out="$(RESILIENCE_PROBE_HEAD="$T/ask-only" run --hive-only)"
if /usr/bin/cmp -s "$D/claude-hive.tgz" "$T/pre-mostly.tgz"; then ok "the previous archive is byte-identical"; else bad "the previous archive is byte-identical"; fi
case "$out" in *"kept the previous claude-hive.tgz"*) ok "it says it kept the previous archive" ;; *) bad "it says it kept the previous archive (got: $out)" ;; esac
case "$out" in *FAILED*) bad "and that is not FAILED yet (got: $out)" ;; *) ok "and that is not FAILED yet" ;; esac
# With no previous archive there is nothing to protect: the local part is better than none.
reset_hive
out="$(RESILIENCE_PROBE_HEAD="$T/ask-only" run --hive-only)"; D="$(newest)"
has "$D/claude-hive.tgz" "with no earlier archive the local part is published"

echo "================ 18. deferred for days is a FAILURE ==="
# A Drive that never serves a file must not stay 'deferred' for ever.
led="$T/home/.local/state/system-config/resilience-backup/hive-deferred.tsv"
old="$(/bin/date -v-5d +%s)"
# Overdue needs the days AND the attempts: this row has had six runs of prefetch
# aimed at it (a seventh happens now), so five days is enough.
printf '%s\t%s\t%s\n' "$old" 6 "[06] Claude Hive/memory/cloudy.md" > "$led"
out="$(RESILIENCE_PROBE_HEAD="$T/ask-only" run --hive-only)"; krc="$(RESILIENCE_PROBE_HEAD="$T/ask-only" rc_of --hive-only)"
is  "exit 1" "$krc" "1"
case "$out" in *"FAILED: claude-hive -- 1 cloud-only file(s) ("*" in total) with no copy in any earlier archive have stayed deferred for 5 day(s) and 7 prefetch attempt(s) (limits 3 days and 6 attempts)"*) ok "it names the files, the days and the attempts, and that the files have no copy anywhere" ;; *) bad "it names the files, the days and the attempts, and that the files have no copy anywhere (got: $out)" ;; esac
case "$out" in *"Available offline"*) ok "it gives the remedy" ;; *) bad "it gives the remedy" ;; esac

hide()   { /usr/bin/chflags hidden "$1"; chmod 000 "$1"; }
unhide_all() { /usr/bin/chflags -R nohidden "$H" 2>/dev/null; chmod -R u+rw "$H" 2>/dev/null; }
hide_all_but_claude_md() { while IFS= read -r f; do hide "$f"; done < <(/usr/bin/find "$H" -type f ! -name CLAUDE.md); }

echo "================ 19. the previous archive is looked for in EVERY snapshot ==="
# Review finding 1: the guard only looked inside the snapshot being written, so
# a NEW snapshot (the weekly run, a snapshot older than a week, a full run)
# published a 90%-deferred archive with nothing said, and later runs kept THAT.
reset_hive; unhide_all
run --hive-only >/dev/null; S1="$(newest)"
OLDN="$DEST_ROOT/ScratchHost/2026-01-02_030405"; mv "$S1" "$OLDN"
cp "$OLDN/claude-hive.tgz" "$T/pre-s1.tgz"
hide_all_but_claude_md
out="$(run --hive-only)"
is  "no second snapshot is left holding a thin archive" "$(snapcount)" "1"
if /usr/bin/cmp -s "$OLDN/claude-hive.tgz" "$T/pre-s1.tgz"; then ok "the complete archive in the older snapshot is untouched"; else bad "the complete archive in the older snapshot is untouched"; fi
case "$out" in *"kept the previous claude-hive.tgz"*) ok "it says it kept the previous archive" ;; *) bad "it says it kept the previous archive (got: $out)" ;; esac
case "$out" in *FAILED*) bad "and that is not FAILED yet (got: $out)" ;; *) ok "and that is not FAILED yet" ;; esac
is  "the exit status is 0" "$(rc_of --hive-only)" "0"
# A thin archive can never be what 'keep the previous' keeps: with no complete
# archive anywhere, the local part is published, and the next run does not
# call it the previous archive.
reset_hive; hide_all_but_claude_md
out="$(run --hive-only)"; Sa="$(newest)"
has "$Sa/claude-hive.tgz" "with no earlier archive the local part is published"
out="$(run --hive-only)"
case "$out" in *"kept the previous"*) bad "a thin archive is not kept as 'the previous' (got: $out)" ;; *) ok "a thin archive is not kept as 'the previous'" ;; esac
unhide_all
mv "$Sa" "$DEST_ROOT/ScratchHost/2026-01-03_030405"
run --hive-only >/dev/null; Sb="$(newest)"
case "$(/usr/bin/tar -tzf "$Sb/claude-hive.tgz")" in *"memory/f1.md"*) ok "once Drive serves the files the new snapshot holds a full archive" ;; *) bad "once Drive serves the files the new snapshot holds a full archive" ;; esac

echo "================ 20. a deferred file is carried over from the previous archive ==="
# Review finding 2: below the threshold the new archive replaced a complete one
# and the deferred file then had a copy nowhere in the newest archive.
reset_hive; unhide_all
printf 'original\n' > "$H/memory/carry.md"
run --hive-only >/dev/null; D="$(newest)"
hide "$H/memory/carry.md"; printf 'changed\n' > "$H/memory/f1.md"
out="$(run --hive-only)"
/bin/rm -rf "$T/x"; mkdir -p "$T/x"; /usr/bin/tar -xzf "$D/claude-hive.tgz" -C "$T/x"
is  "the evicted file is still in the new archive, with its old content" "$(cat "$T/x/[06] Claude Hive/memory/carry.md" 2>/dev/null)" "original"
is  "and the changed local file is the new one" "$(cat "$T/x/[06] Claude Hive/memory/f1.md")" "changed"
case "$out" in *FAILED*) bad "a carried file is not a failure (got: $out)" ;; *) ok "a carried file is not a failure" ;; esac
man="$(cat "$D/claude-hive.manifest.txt")"
case "$man" in *"Carried over"*"memory/carry.md"*) ok "the manifest says it was carried over" ;; *) bad "the manifest says it was carried over (got: $man)" ;; esac
led="$T/home/.local/state/system-config/resilience-backup/hive-deferred.tsv"
is  "a carried file does not count toward the failure" "$(wc -c < "$led" | tr -d ' ')" "0"
# A file with no copy in ANY archive is what counts, and the log says so.
printf 'never archived\n' > "$H/memory/nocopy.md"; hide "$H/memory/nocopy.md"
out="$(run --hive-only)"
case "$(cat "$D/claude-hive.manifest.txt")" in *"No copy in any earlier archive"*"memory/nocopy.md"*) ok "the manifest names the file with no copy anywhere" ;; *) bad "the manifest names the file with no copy anywhere" ;; esac
case "$(cat "$led")" in *"memory/nocopy.md"*) ok "it is in the ledger" ;; *) bad "it is in the ledger" ;; esac
case "$(cat "$led")" in *"memory/carry.md"*) bad "the carried file is not" ;; *) ok "the carried file is not" ;; esac
printf '%s\t%s\t%s\n' "$(/bin/date -v-5d +%s)" 6 "[06] Claude Hive/memory/nocopy.md" > "$led"
krc="$(rc_of --hive-only)"
is  "five days and six attempts without any copy fails the run" "$krc" "1"
# No previous archive at all: the manifest line is the true one.
reset_hive
hide "$H/memory/carry.md"
run --hive-only >/dev/null; D="$(newest)"
case "$(cat "$D/claude-hive.manifest.txt")" in *"there is no earlier archive"*) ok "with no earlier archive the manifest says so" ;; *) bad "with no earlier archive the manifest says so" ;; esac
case "$(cat "$D/claude-hive.manifest.txt")" in *"older snapshot holds them"*) bad "and does not claim an older snapshot holds them" ;; *) ok "and does not claim an older snapshot holds them" ;; esac
# A previous archive that cannot be read whole (second review, 2026-12-01: a
# cut-off extraction left a half-written file that was then packed as "carried
# over"). The archive is cut inside the big member, so tar writes part of it and
# fails; nothing may be carried from it.
reset_hive; unhide_all
/usr/bin/head -c 400000 /dev/urandom > "$H/memory/big.bin"
run --hive-only >/dev/null; D="$(newest)"
hide "$H/memory/big.bin"; printf 'changed again\n' > "$H/memory/f1.md"
sz="$(/usr/bin/stat -f %z "$D/claude-hive.tgz")"
/usr/bin/head -c $((sz / 2)) "$D/claude-hive.tgz" > "$T/cut.tgz" && /bin/cp "$T/cut.tgz" "$D/claude-hive.tgz"
out="$(run --hive-only)"
/bin/rm -rf "$T/x"; mkdir -p "$T/x"; /usr/bin/tar -xzf "$D/claude-hive.tgz" -C "$T/x" 2>/dev/null
[ ! -e "$T/x/[06] Claude Hive/memory/big.bin" ] && ok "a cut-off copy from an unreadable archive is not packed" \
  || bad "a cut-off copy was packed ($(/usr/bin/stat -f %z "$T/x/[06] Claude Hive/memory/big.bin") of 400000 bytes)"
case "$(cat "$D/claude-hive.manifest.txt")" in *"No copy in any earlier archive"*"memory/big.bin"*) ok "and the file is named as having no copy" ;; *) bad "and the file is named as having no copy" ;; esac

echo "================ 21. a file name holding a newline is left out, named, and the run stays green ==="
# Review finding 3: the stat output is split on newlines, so such a name either
# vanished from the list silently or broke tar on every later run.
reset_hive; unhide_all
printf 'weird\n' > "$H/memory/$(printf 'bad\nname.md')"
out="$(run --hive-only)"; krc="$(rc_of --hive-only)"; D="$(newest)"
is  "exit 0" "$krc" "0"
case "$out" in *FAILED*) bad "not a failure (got: $out)" ;; *) ok "not a failure" ;; esac
case "$out" in *"holding a newline"*"memory/bad?name.md"*) ok "the log names it, the newline shown as ?" ;; *) bad "the log names it (got: $out)" ;; esac
case "$(cat "$D/claude-hive.manifest.txt")" in *"holding a newline"*"memory/bad?name.md"*) ok "the manifest names it" ;; *) bad "the manifest names it" ;; esac
case "$(/usr/bin/tar -tzf "$D/claude-hive.tgz")" in *"memory/f1.md"*) ok "the rest of the hive is archived" ;; *) bad "the rest of the hive is archived" ;; esac
printf 'more\n' > "$H/memory/f1.md"
is  "a later run is green too" "$(rc_of --hive-only)" "0"
/bin/rm -f "$H/memory/$(printf 'bad\nname.md')"

echo "================ 22. the prefetch is robust: ledger first, retried, and a failure needs days AND attempts ==="
# 2026-12-11, the work Mac's log: four runs left 1218, 1484, 1480 and 262 files
# cloud-only after one pass, one took 5 s because every read failed at once, and
# the day limit alone fired after about four tries. RESILIENCE_PREFETCH_GAP=0
# drops the wait between passes.
export RESILIENCE_PREFETCH_GAP=0
led="$T/home/.local/state/system-config/resilience-backup/hive-deferred.tsv"
mem="[06] Claude Hive/memory"
fresh22() { reset_hive; unhide_all; /bin/rm -f "$H"/memory/[abc].md "$H"/memory/big22.md "$H"/memory/slow.md; }
printf '#!/bin/bash\nbasename "$3" >> "%s/order"\n' "$T" > "$T/log-ask"; chmod +x "$T/log-ask"
printf '#!/bin/bash\nbasename "$3" >> "%s/calls"\nexit 1\n' "$T" > "$T/fail-fast"; chmod +x "$T/fail-fast"
mkdir -p "$T/seen"
printf '#!/bin/bash\nbasename "$3" >> "%s/calls"\nif [ -e "%s/seen/$(basename "$3")" ]; then /usr/bin/chflags nohidden "$3"; chmod 644 "$3"; exit 0; fi\n: > "%s/seen/$(basename "$3")"; exit 1\n' "$T" "$T" "$T" > "$T/flaky"; chmod +x "$T/flaky"

# 22a. files already in the ledger are asked for first, oldest first; an old
# two-column row still reads, and the run rewrites it with its attempts.
fresh22; : > "$T/order"
for f in a b c; do printf 'x\n' > "$H/memory/$f.md"; hide "$H/memory/$f.md"; done
t_c="$(/bin/date -v-4d +%s)"; t_a="$(/bin/date -v-1d +%s)"
mkdir -p "$(dirname "$led")"
printf '%s\t%s\n' "$t_c" "$mem/c.md" > "$led"                  # the old two-column shape
printf '%s\t%s\t%s\n' "$t_a" 2 "$mem/a.md" >> "$led"
RESILIENCE_PROBE_HEAD="$T/log-ask" RESILIENCE_PREFETCH_PARALLEL=1 run --hive-only >/dev/null
is  "ledger files first (oldest first), then the rest" "$(tr '\n' ' ' < "$T/order")" "c.md a.md b.md "
is  "an old two-column row keeps its first-seen day" "$(/usr/bin/awk -F'\t' -v m="$mem/c.md" '$3 == m { print $1 }' "$led")" "$t_c"
is  "and reads as no attempts, then one" "$(/usr/bin/awk -F'\t' -v m="$mem/c.md" '$3 == m { print $2 }' "$led")" "1"
is  "a three-column row counts one more" "$(/usr/bin/awk -F'\t' -v m="$mem/a.md" '$3 == m { print $2 }' "$led")" "3"
is  "a file new to the ledger starts at one" "$(/usr/bin/awk -F'\t' -v m="$mem/b.md" '$3 == m { print $2 }' "$led")" "1"

# 22b. a read that fails is asked for again in a second pass, and succeeds.
fresh22; : > "$T/calls"; /bin/rm -f "$T"/seen/*
printf 'x\n' > "$H/memory/a.md"; hide "$H/memory/a.md"
out="$(RESILIENCE_PROBE_HEAD="$T/flaky" run --hive-only)"; D="$(newest)"
is  "the file was asked for twice" "$(/usr/bin/grep -c 'a.md' "$T/calls")" "2"
case "$(/usr/bin/tar -tzf "$D/claude-hive.tgz")" in *"memory/a.md"*) ok "the retry hydrated it: it is in the archive" ;; *) bad "the retry hydrated it: it is in the archive" ;; esac
case "$out" in *deferred*|*FAILED*) bad "nothing is deferred (got: $out)" ;; *) ok "nothing is deferred" ;; esac
case "$(logline)$(cat "$T/home/.cache/system-config/resilience-backup.log")" in *"asked Drive for 1 cloud-only file(s) in 2 pass(es)"*) ok "the log says it took two passes" ;; *) bad "the log says it took two passes" ;; esac
is  "and the ledger is empty" "$(wc -c < "$led" | tr -d ' ')" "0"

# 22c. a Drive that fails at once is asked in every pass (bounded), counts as ONE
# attempt, and is told apart from a timeout.
fresh22; : > "$T/calls"
printf 'x\n' > "$H/memory/a.md"; hide "$H/memory/a.md"
RESILIENCE_PROBE_HEAD="$T/fail-fast" run --hive-only >/dev/null
is  "three passes, each asks again" "$(/usr/bin/grep -c 'a.md' "$T/calls")" "3"
is  "that is one attempt for the ledger" "$(/usr/bin/awk -F'\t' '{ print $2 }' "$led")" "1"
case "$(cat "$T/home/.cache/system-config/resilience-backup.log")" in *"Drive failed 3 of 3 reads in 3 pass(es) (0 hit the 20 s per-read alarm"*) ok "the log gives the real counts: 3 of 3 reads failed, none on an alarm" ;; *) bad "the log gives the real counts: 3 of 3 reads failed, none on an alarm" ;; esac

# 22d. overdue needs the days AND the attempts.
fresh22
printf 'x\n' > "$H/memory/a.md"; hide "$H/memory/a.md"
row() { mkdir -p "$(dirname "$led")"; printf '%s\t%s\t%s\n' "$(/bin/date -v-"$1"d +%s)" "$2" "$mem/a.md" > "$led"; }
d5_old2() { mkdir -p "$(dirname "$led")"; printf '%s\t%s\n' "$(/bin/date -v-5d +%s)" "$mem/a.md" > "$led"; }
export RESILIENCE_PROBE_HEAD="$T/fail-fast"
d5_old2
out="$(run --hive-only)"; krc="$(rc_of --hive-only)"
is  "five days but few attempts (an old row): not a failure" "$krc" "0"
case "$out" in *FAILED*) bad "and says nothing FAILED (got: $out)" ;; *) ok "and says nothing FAILED" ;; esac
row 1 40
out="$(run --hive-only)"; krc="$(rc_of --hive-only)"
is  "many attempts but one day: not a failure" "$krc" "0"
row 5 5
out="$(run --hive-only)"
case "$out" in *"FAILED: claude-hive"*"for 5 day(s) and 6 prefetch attempt(s)"*) ok "five days and the sixth attempt: FAILED" ;; *) bad "five days and the sixth attempt: FAILED (got: $out)" ;; esac
row 5 5
is  "and the run exits 1" "$(rc_of --hive-only)" "1"
row 5 1
is  "RESILIENCE_DEFER_ATTEMPTS lowers the minimum" "$(RESILIENCE_DEFER_ATTEMPTS=2 rc_of --hive-only)" "1"
unset RESILIENCE_PROBE_HEAD

# 22e. the FAILED line: how many files, how large (from metadata), fast or timed
# out, the one action.
fresh22
/usr/bin/head -c 2048 /dev/zero > "$H/memory/a.md"; hide "$H/memory/a.md"
row 5 6
out="$(RESILIENCE_PROBE_HEAD="$T/fail-fast" run --hive-only)"
case "$out" in *"1 cloud-only file(s) (2 KB in total)"*) ok "it counts the files and their size" ;; *) bad "it counts the files and their size (got: $out)" ;; esac
case "$out" in *"Drive failed 3 of 3 reads within the step's 150 s bound (0 of them hit the 20 s per-read alarm, the rest errored at once)"*) ok "it gives the real counts and names no alarm" ;; *) bad "it gives the real counts and names no alarm (got: $out)" ;; esac
case "$out" in *"mark the hive folder 'Available offline' in Google Drive"*"run 'resilience-backup --hive-only'"*) ok "it gives the one owner action" ;; *) bad "it gives the one owner action (got: $out)" ;; esac
row 5 6
out="$(RESILIENCE_PROBE_HEAD="$T/slow-head" RESILIENCE_PREFETCH_SECS=2 run --hive-only)"
case "$out" in *"the step's own 2 s bound ran out"*) ok "a stalled Drive is called the step's bound" ;; *) bad "a stalled Drive is called the step's bound (got: $out)" ;; esac

# 22f. a read that hits its OWN alarm (exit 142) is one failed read: it does not
# end passes 2 and 3 for the files that failed fast. slow.md hangs, the others
# fail at once; every file must still be asked in every pass.
printf '#!/bin/bash\nbasename "$3" >> "%s/calls"\n[ "$(basename "$3")" = slow.md ] && exec sleep 30\nexit 1\n' "$T" > "$T/alarm-head"; chmod +x "$T/alarm-head"
fresh22; : > "$T/calls"; /bin/rm -f "$H"/memory/slow.md
for f in a b slow; do printf 'x\n' > "$H/memory/$f.md"; hide "$H/memory/$f.md"; done
row 5 6
out="$(RESILIENCE_PROBE_HEAD="$T/alarm-head" RESILIENCE_PREFETCH_READ_SECS=1 run --hive-only)"
is  "the fast-failing file is asked in all three passes although another read hit its alarm" "$(/usr/bin/grep -c '^a.md$' "$T/calls")" "3"
is  "so is the other one" "$(/usr/bin/grep -c '^b.md$' "$T/calls")" "3"
case "$out" in *"Drive failed 9 of 9 reads within the step's 150 s bound (3 of them hit the 1 s per-read alarm, the rest errored at once)"*) ok "the FAILED text has the real counts and names the per-read alarm, not the step's bound" ;; *) bad "the FAILED text has the real counts and names the per-read alarm (got: $out)" ;; esac
case "$out" in *"the step's own"*) bad "the step's bound is not blamed (got: $out)" ;; *) ok "the step's bound is not blamed" ;; esac
/bin/rm -f "$H"/memory/slow.md
unset RESILIENCE_PREFETCH_GAP

unset RESILIENCE_CLOUD_FLAG RESILIENCE_PROBE_HEAD
unhide_all

printf '\n%s: %d passed, %d failed\n' "$(basename "$0")" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
