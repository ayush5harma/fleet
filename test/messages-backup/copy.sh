#!/usr/bin/env bash
# messages-backup against a scratch Messages folder and a scratch destination:
# the copy, the extension split, the change stamp, the prune, the atomic
# publish, the TCC refusal, the feature gate, and the export's incremental
# window. No cloud is touched, nothing needs root, the network or Full Disk
# Access: every path comes from the script's own documented overrides
# (SC_PATHS_ENV, MESSAGES_BACKUP_DIR, MESSAGES_SOURCE_DIR, HOME), and the
# exporter is a stub on PATH that records its arguments.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MB="$W/scripts/messages-backup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
# A SKIP IS NOT A PASS (PR #49 delta review). Counting the cases that could not
# run as green overstates what was proved -- and this suite's skips are exactly
# the ones that matter, the checks against the real exporter.
skip() { SKIP=$((SKIP+1)); printf '  SKIP  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has()  { if [ -e "$1" ]; then ok "$2"; else bad "$2 -- missing $1"; fi; }
hasnt(){ if [ -e "$1" ]; then bad "$2 -- $1 exists"; else ok "$2"; fi; }

SRC="$T/Messages"
ROOT="$T/drive/[01] Personal/[05] Media & Chats/Messages Backup"
mkdir -p "$SRC/Attachments/ab/00" "$SRC/Attachments/cd/11" "$ROOT" "$T/home" "$T/bin"

# A REAL sqlite database with the one table the script verifies, so the
# `.backup` path and its quick_check are exercised rather than mocked.
#
# `date` is Apple's: nanoseconds since 2001-01-01. FIRST_MSG below is the day
# the earliest row falls on, which is where the first export window starts.
FIRST_EPOCH=1780272000          # 2026-06-01 00:00:00 UTC
FIRST_MSG="$(date -r "$FIRST_EPOCH" '+%Y-%m-%d')"
#
# WAL MODE, because the real chat.db is in WAL mode and that is what broke the
# first real run: `.backup` writes the source's journal mode into the copy
# without its sidecars, and a read-only open of such a file fails with
# "unable to open database file (14)". A scratch database in the CLI's default
# rollback mode would never have reproduced it.
seed_db() {   # seed_db <rows>
  rm -f "$SRC/chat.db" "$SRC/chat.db-wal" "$SRC/chat.db-shm"
  /usr/bin/sqlite3 "$SRC/chat.db" \
    "pragma journal_mode=wal;
     create table message (ROWID integer primary key, text text, date integer);
     insert into message (text, date) select 'x', ($FIRST_EPOCH - 978307200) * 1000000000 from (with recursive c(i) as (select 1 union all select i+1 from c where i < $1) select i from c);" >/dev/null
}
seed_db 12

# The split: five media files the photo pipeline owns, four the backup takes.
printf 'heic\n'  > "$SRC/Attachments/ab/00/IMG_0001.HEIC"     # upper case on purpose
printf 'mov\n'   > "$SRC/Attachments/ab/00/IMG_0002.mov"
printf 'jpeg\n'  > "$SRC/Attachments/cd/11/IMG_0003.jpeg"
printf 'png\n'   > "$SRC/Attachments/cd/11/shot.PNG"
printf 'mp4\n'   > "$SRC/Attachments/cd/11/clip.mp4"
printf 'pdf\n'   > "$SRC/Attachments/ab/00/statement.pdf"
printf 'caf\n'   > "$SRC/Attachments/ab/00/audio.caf"
printf 'plugin\n'> "$SRC/Attachments/cd/11/link.pluginPayloadAttachment"
printf 'noext\n' > "$SRC/Attachments/cd/11/2F9A1C4E"          # no extension at all
# The twenty that fell through BOTH sides until the PR #49 review: denied here
# as "the photo pipeline's" while its MSG_EXTS never took them. Three
# representatives, one per kind.
printf 'tiff\n'  > "$SRC/Attachments/ab/00/scan.TIFF"
printf '3gp\n'   > "$SRC/Attachments/cd/11/mms.3gp"
printf 'dng\n'   > "$SRC/Attachments/cd/11/raw.dng"

cat > "$T/paths.env" <<EOF
SC_HOST='ScratchHost'
SC_ROLE='personal'
SC_MESSAGES_BACKUP='1'
EOF

# The exporter stub: records its argv, then writes a file so the export folder
# grows the way a real run makes it grow.
cat > "$T/bin/imessage-exporter" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$IME_ARGS"
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && mkdir -p "$out" && printf 'transcript\n' > "$out/run-$$.html"
exit "${IME_RC:-0}"
STUB
chmod +x "$T/bin/imessage-exporter"
export IME_ARGS="$T/ime-args"; : > "$IME_ARGS"
# By path, not by PATH: the script seeds the Nix profiles AHEAD of the
# caller's PATH, so on a Mac whose profile carries the real imessage-exporter
# the stub was never reached and eighteen checks here failed against the real
# binary (measured on the personal Mac, 2026-09-26).
export MESSAGES_EXPORTER="$T/bin/imessage-exporter"

run() {   # run [args...] -- stdout+stderr with the temp root masked
  HOME="$T/home" SC_PATHS_ENV="$T/paths.env" \
    MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$ROOT" \
    PATH="$T/bin:$PATH" \
    bash "$MB" "$@" 2>&1 | sed "s#$T#<T>#g"
}
rc_of() { HOME="$T/home" SC_PATHS_ENV="$T/paths.env" \
            MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$ROOT" \
            PATH="$T/bin:$PATH" bash "$MB" "$@" >/dev/null 2>&1; echo $?; }
TODAY="$(date '+%Y-%m-%d')"
D="$ROOT/$TODAY"
logline() { /usr/bin/tail -1 "$T/home/.cache/system-config/messages-backup.log"; }
natt() { /usr/bin/find "$D/Attachments" -type f 2>/dev/null | /usr/bin/grep -c . ; }

echo "================ 1. the first copy ======================================"
out="$(run)"
has "$D/chat.db"                        "the database is there"
is  "it is a real database"             "$(/usr/bin/sqlite3 -readonly "$D/chat.db" 'select count(*) from message;' 2>/dev/null)" "12"
# THE ARCHIVE OPENS READ-ONLY, which is the whole point of an archive and is
# what the first real run failed: the copy inherits journal_mode=wal from the
# source and a read-only open of a WAL database with no -shm beside it answers
# "unable to open database file (14)".
is  "the copy is in rollback mode, so anything can open it read-only" \
    "$(/usr/bin/sqlite3 -readonly "$D/chat.db" 'pragma journal_mode;' 2>/dev/null)" "delete"
is  "and the source is still WAL -- the conversion touched the COPY only" \
    "$(/usr/bin/sqlite3 "$SRC/chat.db" 'pragma journal_mode;' 2>/dev/null)" "wal"
is  "no foreign -wal is published beside a .backup" "$( [ -e "$D/chat.db-wal" ] && echo yes || echo no )" "no"
case "$out" in *"copied chat.db"*) ok "it says what it did" ;; *) bad "it says what it did (got: $out)" ;; esac

echo "================ 2. THE EXTENSION SPLIT ================================"
is  "seven non-media attachments copied"  "$(natt)" "7"
# THE SPLIT IS COMPLEMENTARY WITH THE PIPELINE'S OWN MSG_EXTS, not a superset
# of it (PR #49 review): anything the pipeline does not take must fall to the
# backup, or it is in neither copy.
has "$D/Attachments/ab/00/scan.TIFF"     "a TIFF scan is kept -- MSG_EXTS does not take it"
has "$D/Attachments/cd/11/mms.3gp"       "a 3gp MMS video is kept, for the same reason"
has "$D/Attachments/cd/11/raw.dng"       "and a raw DNG"
has "$D/Attachments/ab/00/statement.pdf" "a pdf is kept"
has "$D/Attachments/ab/00/audio.caf"     "audio is kept"
has "$D/Attachments/cd/11/link.pluginPayloadAttachment" "a plugin payload is kept"
has "$D/Attachments/cd/11/2F9A1C4E"      "a file with NO extension is kept (the deny list's safe direction)"
hasnt "$D/Attachments/ab/00/IMG_0001.HEIC" "HEIC is the photo pipeline's, case-folded"
hasnt "$D/Attachments/ab/00/IMG_0002.mov"  "MOV is the photo pipeline's"
hasnt "$D/Attachments/cd/11/IMG_0003.jpeg" "JPEG is the photo pipeline's"
hasnt "$D/Attachments/cd/11/shot.PNG"      "PNG is the photo pipeline's, case-folded"
hasnt "$D/Attachments/cd/11/clip.mp4"      "MP4 is the photo pipeline's"
ok "the tree under Attachments is preserved"

echo "================ 3. unchanged: free, and nothing rewritten =============="
before="$(/sbin/md5 -q "$D/chat.db")"
mt_before="$(/usr/bin/stat -f%m "$D/chat.db")"
out="$(run --switch)"
is  "the switch pass prints nothing"    "$out" ""
is  "exit 0"                            "$(rc_of --switch)" "0"
is  "the database is not re-copied"     "$(/usr/bin/stat -f%m "$D/chat.db")" "$mt_before"
# The LOG, not its last line: the export step writes after the copy step, so a
# `tail -1` here would have been asserting the wrong line (caught by this
# suite's own first run).
if /usr/bin/grep -q 'nothing has changed' "$T/home/.cache/system-config/messages-backup.log"; then
  ok "the log says why"
else
  bad "the log says why (got: $(logline))"
fi

echo "================ 4. a RENAME is not mistaken for 'unchanged' ============"
# Same count, same bytes, same mtimes -- only the name moves. The hive
# fingerprint had exactly this hole (PR #40).
/bin/mv "$SRC/Attachments/ab/00/statement.pdf" "$SRC/Attachments/ab/00/renamed.pdf"
run --switch >/dev/null
has "$D/Attachments/ab/00/renamed.pdf"  "the rename is captured"
hasnt "$D/Attachments/ab/00/statement.pdf" "and the old name is gone from the copy"

echo "================ 5. a changed database is re-copied ====================="
seed_db 40
run >/dev/null
is  "the new row count is in the copy"  "$(/usr/bin/sqlite3 -readonly "$D/chat.db" 'select count(*) from message;')" "40"
if [ "$(/sbin/md5 -q "$D/chat.db")" != "$before" ]; then ok "the file really changed"; else bad "the file really changed"; fi
is  "still one dated copy"              "$(/bin/ls -1d "$ROOT"/[0-9]*/ | /usr/bin/grep -c .)" "1"

echo "================ 6. PRUNE to the newest N =============================="
for d in 2026-01-01 2026-02-02 2026-03-03 2026-04-04 2026-05-05; do
  mkdir -p "$ROOT/$d"; printf 'old\n' > "$ROOT/$d/chat.db"
done
is  "six dated copies before"           "$(/bin/ls -1d "$ROOT"/[0-9]*/ | /usr/bin/grep -c .)" "6"
seed_db 41
MESSAGES_BACKUP_KEEP=3 HOME="$T/home" SC_PATHS_ENV="$T/paths.env" \
  MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$ROOT" PATH="$T/bin:$PATH" \
  bash "$MB" >/dev/null 2>&1
is  "three kept"                        "$(/bin/ls -1d "$ROOT"/[0-9]*/ | /usr/bin/grep -c .)" "3"
has "$D"                                "today's copy survives"
has "$ROOT/2026-05-05"                  "the next newest by NAME survives"
hasnt "$ROOT/2026-01-01"                "the oldest is gone"

echo "================ 7. an UNREADABLE source: loud, exit 1, nothing lost ===="
cp "$D/chat.db" "$T/pre-eperm.db"
chmod 000 "$SRC/chat.db"
out="$(run)"; krc="$(rc_of)"
chmod 644 "$SRC/chat.db"
is  "exit 1"                            "$krc" "1"
case "$out" in *"unreadable from here (TCC)"*) ok "it names the cause" ;; *) bad "it names the cause (got: $out)" ;; esac
if /usr/bin/cmp -s "$D/chat.db" "$T/pre-eperm.db"; then ok "the existing copy is untouched"; else bad "the existing copy is untouched"; fi

echo "================ 8. a CORRUPT source publishes nothing =================="
# The copy is judged by what is IN it, not by sqlite3's exit code -- the rule
# the hive tar's "at least one entry that is not a directory" check set.
cp "$SRC/chat.db" "$T/good.db"
/bin/dd if=/dev/urandom of="$SRC/chat.db" bs=4096 count=8 2>/dev/null
out="$(run)"; krc=$?
if /usr/bin/cmp -s "$D/chat.db" "$T/pre-eperm.db"; then ok "today's copy is left exactly as it was"; else bad "today's copy is left exactly as it was"; fi
case "$out" in *FAILED*) ok "it reports a failure" ;; *) bad "it reports a failure (got: $out)" ;; esac
is  "no staging directory is left behind" "$(/usr/bin/find "$ROOT" -maxdepth 1 -name '.incoming.*' | /usr/bin/grep -c .)" "0"
cp "$T/good.db" "$SRC/chat.db"

echo "================ 9. THE EXPORT WINDOW ==================================="
# The window is CHUNKED, and without that a first export could never finish:
# the switch bounds the whole script at 600 s and a whole-history `-c full`
# export of the real Mac's 3.0 GB does not fit, so the bound would kill the
# same impossible job on every switch for ever.
CHUNK1="$(date -j -v+7d -f '%Y-%m-%d' "$FIRST_MSG" '+%Y-%m-%d')"
CHUNK2="$(date -j -v+7d -f '%Y-%m-%d' "$CHUNK1" '+%Y-%m-%d')"
STAMP_F="$T/home/.local/state/system-config/messages-backup/export.stamp"
: > "$IME_ARGS"
rm -rf "$ROOT/export" "$T/home/.local/state/system-config/messages-backup/export.stamp"
seed_db 42
run >/dev/null
a1="$(/usr/bin/head -1 "$IME_ARGS")"
case "$a1" in *"-f html"*) ok "an empty export folder gets html" ;; *) bad "an empty export folder gets html (got: $a1)" ;; esac
case "$a1" in *"-c full"*) ok "and full attachment copying" ;; *) bad "and full attachment copying (got: $a1)" ;; esac
case "$a1" in *"-s $FIRST_MSG"*) ok "the FIRST window starts at the earliest message in the database, not an arbitrary date" ;; *) bad "the first window starts at the earliest message (want -s $FIRST_MSG, got: $a1)" ;; esac
case "$a1" in *"-e $CHUNK1"*) ok "and runs seven days, the default chunk" ;; *) bad "and runs seven days (want -e $CHUNK1, got: $a1)" ;; esac
case "$a1" in *"$D/chat.db"*) ok "it reads the COPY, never the live database" ;; *) bad "it reads the copy (got: $a1)" ;; esac
case "$a1" in *"$SRC"*) ok "and is pointed at the real attachment root" ;; *) bad "and is pointed at the real attachment root" ;; esac

echo "================ 9b. the cutoff carries forward ========================="
# A Mac that is behind catches up one chunk per run; one that has reached
# today has nothing to add; a chunk never runs past today.
is  "the cutoff advanced to the chunk's end" "$(/usr/bin/sed -n 's/^LAST_END\t//p' "$STAMP_F")" "$CHUNK1"
: > "$IME_ARGS"
seed_db 43
run >/dev/null
a2="$(/usr/bin/head -1 "$IME_ARGS")"
case "$a2" in *"-s $CHUNK1"*) ok "the next run starts exactly where the last one stopped" ;; *) bad "the next run continues (want -s $CHUNK1, got: $a2)" ;; esac
case "$a2" in *"-e $CHUNK2"*) ok "and carries another seven days" ;; *) bad "and carries another seven days (want -e $CHUNK2, got: $a2)" ;; esac
: > "$IME_ARGS"
printf 'LAST_END\t%s\n' "$TODAY" > "$STAMP_F"
seed_db 44
run >/dev/null
is  "caught up to today: nothing is exported" "$(/usr/bin/grep -c . "$IME_ARGS")" "0"
: > "$IME_ARGS"
printf 'LAST_END\t%s\n' "$(date -v-2d '+%Y-%m-%d')" > "$STAMP_F"
seed_db 45
run >/dev/null
a2b="$(/usr/bin/head -1 "$IME_ARGS")"
case "$a2b" in *"-e $TODAY"*) ok "a chunk is clamped at today, never the future" ;; *) bad "a chunk is clamped at today (got: $a2b)" ;; esac

echo "================ 9c. past the cap it goes text-only ====================="
: > "$IME_ARGS"
printf "LAST_END\t2026-09-01\n" > "$STAMP_F"
seed_db 45
MESSAGES_EXPORT_CAP_GB=0 HOME="$T/home" SC_PATHS_ENV="$T/paths.env" \
  MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$ROOT" PATH="$T/bin:$PATH" \
  bash "$MB" >/dev/null 2>&1
a3="$(/usr/bin/head -1 "$IME_ARGS")"
case "$a3" in *"-f txt"*)      ok "over the cap the format is txt" ;; *) bad "over the cap the format is txt (got: $a3)" ;; esac
case "$a3" in *"-c disabled"*) ok "and attachments stop being copied, which is where the bytes were" ;; *) bad "and attachments stop being copied (got: $a3)" ;; esac

echo "================ 9d. EACH CHUNK ITS OWN DIRECTORY ======================="
# The real exporter REFUSES an -o directory that already holds a file of the
# format being written ("contains existing \"html\" export data!", exit 1), so
# a shared folder means only chunk 1 ever lands and every later window is
# retried for ever (PR #49 review). The stub cannot show that -- section 9e
# does, with the real binary -- but the argument this repo controls is
# asserted here.
: > "$IME_ARGS"
rm -rf "$ROOT/export" "$STAMP_F"
seed_db 46
run >/dev/null
a4="$(/usr/bin/head -1 "$IME_ARGS")"
case "$a4" in *"-o $ROOT/export/${FIRST_MSG}_${CHUNK1}"*) ok "chunk 1 exports into its own <start>_<end> directory" ;; *) bad "chunk 1 has its own directory (got: $a4)" ;; esac
: > "$IME_ARGS"
seed_db 47
run >/dev/null
a5="$(/usr/bin/head -1 "$IME_ARGS")"
case "$a5" in *"-o $ROOT/export/${CHUNK1}_${CHUNK2}"*) ok "chunk 2 gets a DIFFERENT one, so the exporter never meets its own output" ;; *) bad "chunk 2 gets its own directory (got: $a5)" ;; esac
is  "both chunk directories are there" \
    "$(/bin/ls -1d "$ROOT/export"/*_* 2>/dev/null | /usr/bin/grep -c .)" "2"

echo "================ 9e. WHY, from the REAL exporter ========================"
# The upstream behaviour the per-chunk directory exists for, asserted against
# the real binary rather than described. A full end-to-end export is NOT what
# is checked here: imessage-exporter needs the whole chat.db schema (chat,
# handle, the join tables), and a fixture that reproduced it would be coupled
# to whatever columns the pinned version reads and would break on a bump for
# no useful reason. The contract this repo actually depends on is narrower and
# stable -- an export path is refused when it already holds output of that
# format, and validation happens BEFORE the database is touched -- so that is
# what is pinned. Skipped when the binary is not built.
if command -v imessage-exporter >/dev/null 2>&1; then
  mkdir -p "$T/probe"
  /usr/bin/sqlite3 "$T/probe/chat.db" "create table message (ROWID integer primary key);" >/dev/null 2>&1
  mkdir -p "$T/probe/used"; printf '<html></html>\n' > "$T/probe/used/existing.html"
  pout="$(imessage-exporter -f html -c disabled -p "$T/probe/chat.db" -o "$T/probe/used" --no-progress 2>&1)"; prc=$?
  is  "a directory that already holds .html output is REFUSED" "$prc" "1"
  case "$pout" in *"contains existing"*) ok "and says so in those words" ;; *) bad "and says so (got: $pout)" ;; esac
  # A FRESH directory gets past that validation -- it fails later, on this
  # fixture's missing schema, which is precisely the point: the path check is
  # no longer what stops it.
  fout="$(imessage-exporter -f html -c disabled -p "$T/probe/chat.db" -o "$T/probe/fresh" --no-progress 2>&1)"
  case "$fout" in
    *"contains existing"*) bad "a fresh directory gets past the path check" ;;
    *) ok "a fresh directory gets past the path check, which is what the per-chunk dir buys" ;;
  esac
else
  skip "the real exporter's path check (imessage-exporter not on PATH; tools-update installs it)"
  skip "the refusal wording, for the same reason"
  skip "a fresh directory getting past the check, for the same reason"
fi

echo "================ 9e2. A FINISHED CHUNK IS NEVER DELETED ================="
# A lost export.stamp (a fresh Mac, a cleared ~/.local/state, a restore) makes
# `start` regress to the earliest message, so the run recomputes a window it
# has already exported. The first version called any existing chunk a failed
# partial and `rm -rf`'d it -- real transcripts and converted media on Drive,
# destroyed to satisfy a validation check (PR #49 delta review).
: > "$IME_ARGS"
rm -rf "$ROOT/export" "$STAMP_F"
seed_db 52
run >/dev/null                                   # chunk 1 exists now
C1="$ROOT/export/${FIRST_MSG}_${CHUNK1}"
has "$C1" "chunk 1 is on disk"
printf 'keepme\n' > "$C1/witness.html"           # stands in for a real transcript
witness_before="$(/sbin/md5 -q "$C1/witness.html")"
rm -f "$STAMP_F"                                 # the stamp is lost; start regresses
: > "$IME_ARGS"
seed_db 53
out="$(run)"
has "$C1/witness.html" "the finished chunk SURVIVES a regressed start"
is  "byte for byte"  "$(/sbin/md5 -q "$C1/witness.html" 2>/dev/null)" "$witness_before"
is  "and the exporter was not re-run for it" "$(/usr/bin/grep -c . "$IME_ARGS")" "0"
is  "the cutoff is advanced past it instead, so the loss self-heals" \
    "$(/usr/bin/sed -n 's/^LAST_END\t//p' "$STAMP_F")" "$CHUNK1"
case "$out" in *"already in"*) ok "it says the chunk was skipped" ;; *) bad "it says the chunk was skipped (got: $out)" ;; esac
# ...while a chunk directory holding no transcript is still cleared and reused.
C2="$ROOT/export/${CHUNK1}_${CHUNK2}"
mkdir -p "$C2"; printf 'junk\n' > "$C2/leftover.bin"
: > "$IME_ARGS"
seed_db 54
run >/dev/null
hasnt "$C2/leftover.bin" "a chunk with no transcript in it is still cleared"
is  "and the exporter really ran for it" "$(/usr/bin/grep -c . "$IME_ARGS")" "1"

echo "================ 9f. a FAILED export: cutoff held, pending told ========="
printf 'LAST_END\t2026-09-02\n' > "$STAMP_F"
seed_db 50
IME_RC=3 HOME="$T/home" SC_PATHS_ENV="$T/paths.env" \
  MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$ROOT" PATH="$T/bin:$PATH" \
  bash "$MB" >/dev/null 2>&1
is  "the cutoff is unchanged, so the window is retried" \
    "$(/usr/bin/sed -n 's/^LAST_END\t//p' "$STAMP_F")" "2026-09-02"
has "$T/home/.local/state/system-config/messages-backup/export.failed" \
    "and a failure stamp is left for pending, since a switch discards stdout"
# ...and the next good run clears it by itself.
: > "$IME_ARGS"
seed_db 51
run >/dev/null
hasnt "$T/home/.local/state/system-config/messages-backup/export.failed" \
      "a later good export clears it"

echo "================ 10. a host that does not declare it does nothing ======="
cat > "$T/paths-off.env" <<EOF
SC_HOST='ScratchHost'
SC_ROLE='work'
SC_MESSAGES_BACKUP='0'
EOF
rm -rf "$T/off"; mkdir -p "$T/off"
offout="$(HOME="$T/home" SC_PATHS_ENV="$T/paths-off.env" \
  MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$T/off/root" PATH="$T/bin:$PATH" \
  bash "$MB" 2>&1)"
case "$offout" in *"does not declare"*) ok "it says so" ;; *) bad "it says so (got: $offout)" ;; esac
hasnt "$T/off/root" "and creates no destination at all"
# The label is not the declaration: a paths.env that names the role
# `personal` and does not say whether the job is declared.
printf "SC_HOST='ScratchHost'\nSC_ROLE='personal'\n" > "$T/paths-label.env"
labelout="$(HOME="$T/home" SC_PATHS_ENV="$T/paths-label.env" \
  MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$T/off/root" PATH="$T/bin:$PATH" \
  bash "$MB" 2>&1)"
case "$labelout" in *"does not declare"*) ok "a Mac labelled personal that does not say is not declared" ;; *) bad "the label personal stood in for the declaration (got: $labelout)" ;; esac
hasnt "$T/off/root" "and it creates no destination either"

echo "================ 10b. an UNMOUNTED Drive is refused, not created ========"
# `mkdir -p` SUCCEEDS on an absent FileProvider mount and leaves ordinary local
# directories that Drive then refuses to mount over, so the guard has to be the
# mount root's own "My Drive" -- not the writability of the destination (PR #49
# review). HOME is pointed at a scratch tree so the CloudStorage path under it
# is genuinely absent.
FAKE="$T/fakehome"
rm -rf "$FAKE"; mkdir -p "$FAKE/.cache" "$FAKE/.local"
UNMOUNTED="$FAKE/Library/CloudStorage/GoogleDrive-nobody@example.com/My Drive/[01] Personal/[05] Media & Chats/Messages Backup"
umout="$(HOME="$FAKE" SC_PATHS_ENV="$T/paths.env" \
  MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$UNMOUNTED" PATH="$T/bin:$PATH" \
  bash "$MB" 2>&1)"
case "$umout" in *"not mounted"*) ok "it says the Drive is not mounted" ;; *) bad "it says the Drive is not mounted (got: $umout)" ;; esac
hasnt "$FAKE/Library/CloudStorage" "and creates NOTHING under ~/Library/CloudStorage"
is  "exit 0 -- a skip, never a switch failure" \
    "$(HOME="$FAKE" SC_PATHS_ENV="$T/paths.env" MESSAGES_SOURCE_DIR="$SRC" \
       MESSAGES_BACKUP_DIR="$UNMOUNTED" PATH="$T/bin:$PATH" bash "$MB" >/dev/null 2>&1; echo $?)" "0"
# ...and once the mount is there, the same root is used normally.
mkdir -p "$FAKE/Library/CloudStorage/GoogleDrive-nobody@example.com/My Drive"
HOME="$FAKE" SC_PATHS_ENV="$T/paths.env" MESSAGES_SOURCE_DIR="$SRC" \
  MESSAGES_BACKUP_DIR="$UNMOUNTED" PATH="$T/bin:$PATH" bash "$MB" >/dev/null 2>&1
has "$UNMOUNTED/$TODAY/chat.db" "a mounted Drive is written to as usual"

echo "================ 11. a live lock makes the second run skip =============="
/usr/bin/perl -e 'symlink($ARGV[0], $ARGV[1]) or die' "$$" "$T/home/.cache/system-config/messages-backup.lock"
out="$(run --switch)"
is  "the switch's pass is quiet about it" "$out" ""
case "$(logline)" in *"another run (pid $$) is in progress"*) ok "the log names the holder" ;; *) bad "the log names the holder (got: $(logline))" ;; esac
out="$(run)"
case "$out" in *"another run (pid $$) is in progress"*) ok "a hand run says it out loud" ;; *) bad "a hand run says it out loud" ;; esac
/bin/rm -f "$T/home/.cache/system-config/messages-backup.lock"

echo "================ 12. the status file (messages-backup.json) ==============="
SJ="$T/home/.local/state/system-config/messages-backup.json"
sj() { jq -r "$1" "$SJ" 2>/dev/null; }
seed_db 14                                    # a change, so this run copies
run >/dev/null
is  "a fresh copy: ok"                        "$(sj .ok)" "true"
is  "... no reason"                           "$(sj .reason)" ""
is  "... items = the non-media attachments copied" "$(sj .items)" "$(natt)"
is  "... dest = today's dated copy"           "$(sj .dest)" "$D"
case "$(sj .at)" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) ok "... at is an ISO UTC time" ;; *) bad "... at is an ISO UTC time (got $(sj .at))" ;; esac
hasnt "$SJ.new" "... written through a .new file that is gone afterwards"
run --switch >/dev/null
is  "unchanged: still ok"                     "$(sj .ok)" "true"
case "$(sj .reason)" in "unchanged since $TODAY"*) ok "... reason says since when" ;; *) bad "... reason says since when (got $(sj .reason))" ;; esac
is  "... items still counted"                 "$(sj .items)" "$(natt)"
/usr/bin/perl -e 'symlink($ARGV[0], $ARGV[1]) or die' "$$" "$T/home/.cache/system-config/messages-backup.lock"
before="$(cat "$SJ")"; sleep 1
run --switch >/dev/null
is  "a run that lost the lock leaves the status alone" "$(cat "$SJ")" "$before"
/bin/rm -f "$T/home/.cache/system-config/messages-backup.lock"
chmod 000 "$SRC/chat.db"
run >/dev/null
chmod 644 "$SRC/chat.db"
is  "unreadable (TCC): not ok"                "$(sj .ok)" "false"
is  "... reason: needs Full Disk Access"      "$(sj .reason)" "needs Full Disk Access"
is  "... items 0"                             "$(sj .items)" "0"
is  "... dest names the backup folder"        "$(sj .dest)" "$ROOT"
FAKE2="$T/fake2"; mkdir -p "$FAKE2"
HOME="$FAKE2" SC_PATHS_ENV="$T/paths.env" MESSAGES_SOURCE_DIR="$SRC" \
  MESSAGES_BACKUP_DIR="$FAKE2/Library/CloudStorage/GoogleDrive-nobody@example.com/My Drive/x" \
  PATH="$T/bin:$PATH" bash "$MB" >/dev/null 2>&1
is  "Drive not mounted: says so"              "$(jq -r .reason "$FAKE2/.local/state/system-config/messages-backup.json" 2>/dev/null)" "Google Drive not mounted"
printf 'LAST_END\t2026-07-01\n' > "$STAMP_F"; seed_db 15   # 07-01 is on no chunk boundary, so no finished chunk short-circuits it
IME_RC=3 HOME="$T/home" SC_PATHS_ENV="$T/paths.env" \
  MESSAGES_SOURCE_DIR="$SRC" MESSAGES_BACKUP_DIR="$ROOT" PATH="$T/bin:$PATH" \
  bash "$MB" >/dev/null 2>&1
case "$(sj .reason)" in *"export failing: exit 3"*) ok "a failing export is appended to an ok copy" ;; *) bad "a failing export is appended to an ok copy (got $(sj .reason))" ;; esac
is  "... which is still ok"                   "$(sj .ok)" "true"
is  "every status parsed as JSON"             "$(jq -e . "$SJ" >/dev/null 2>&1 && echo yes)" "yes"

printf '\n%d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ]
