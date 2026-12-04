#!/usr/bin/env bash
# `archive-conversation --backfill` against a scratch HOME: the ledger, every
# skip rule, and the one property the whole design rests on -- that a session
# archived by the backfill lands in exactly the layout the SessionEnd hook
# produces for the same transcript.
#
# Each case here is a way the backfill could quietly do the wrong thing:
#   ledger        re-archiving 107 sessions on every switch, or never
#                 re-archiving one that grew
#   still open    archiving a transcript the session is mid-write on, on
#                 every run, for as long as the session lasts
#   this session  the same, for the session that typed the command
#   titler        archiving the nested `claude -p` titler's own session file,
#                 which creates one more per run -- measured, and the reason
#                 the titler has a directory of its own
#   dedupe        ~/.claude-personal/projects is a symlink to the same store
#   missing       an artifact whose recorded file_path is gone must be
#                 COUNTED and RECORDED, never silently dropped
#   layout        the backfill's output vs the hook worker's, same fixture
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AC="$W/scripts/archive-conversation.sh"
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$(mktemp -d /private/tmp/archive-backfill-test.XXXXXX)"; trap 'rm -rf "$T"' EXIT
ab_setup "$T"

mds()  { /usr/bin/find "$ARCH" -maxdepth 1 -name '*.md' -type f | wc -l | tr -d ' '; }
jsls() { /usr/bin/find "$ARCH" -maxdepth 1 -name '*.jsonl' -type f | wc -l | tr -d ' '; }
arts() { /usr/bin/find "$ARTS" -maxdepth 1 -name '*.html' -type f | wc -l | tr -d ' '; }

echo "== a session the hook never saw is archived, with its artifact =="
ab_html "$T/pages/report.html" "Fixture Report"
S1="$(ab_session proj-one 11111111-1111-1111-1111-111111111111 "$T/work/repo" "$T/pages/report.html" "$T/gone/vanished.html")"
ab_age "$S1" 30
ab_run "$AC" --backfill > "$T/out1" 2>&1
is "one markdown archive written"        "$(mds)"  "1"
is "the raw transcript beside it"        "$(jsls)" "1"
is "one artifact exported"               "$(arts)" "1"
if [ -f "$ARTS/Fixture Report ($(/usr/bin/stat -f %Sm -t %Y-%m-%d "$T/pages/report.html")).html" ]; then
  ok "the artifact carries its own <title> and the file's date"
else bad "the artifact carries its own <title> and the file's date"; fi

echo
echo "== an artifact whose recorded file is gone is counted and recorded =="
if grep -q '1 missing' "$T/out1"; then ok "the run line counts it"; else bad "the run line counts it (got: $(cat "$T/out1"))"; fi
if grep -q 'Vanished Report' "$STATE/missing-artifacts.tsv" 2>/dev/null; then
  ok "its title is recorded in the state file for a human to re-download"
else bad "its title is recorded in the state file"; fi
if grep -q 'Vanished Report' "$T/out1"; then
  bad "the title is NOT printed (it is transcript content)"
else ok "the title is NOT printed (it is transcript content)"; fi

echo
echo "== the state directory is 0700 =="
# It holds missing-artifacts.tsv (the Artifact calls' own titles, which are
# transcript content) and timed-out.tsv (session ids). PR #51 review, finding 6.
is "mode 700" "$(/usr/bin/stat -f '%Lp' "$STATE")" "700"

echo
echo "== LEDGER: an unchanged session is not archived a second time =="
ab_run "$AC" --backfill > "$T/out2" 2>&1
is "still one markdown archive" "$(mds)" "1"
is "nothing to do"              "$(ab_run "$AC" --backfill --count)" "0"
if [ -s "$T/out2" ]; then bad "the second run is silent"; else ok "the second run is silent"; fi

echo
echo "== LEDGER: a session that GREW is archived again =="
printf '{"type":"user","cwd":%s,"message":{"role":"user","content":"one more turn"}}\n' "$(ab_json "$T/work/repo")" >> "$S1"
ab_age "$S1" 30
is "it is pending again" "$(ab_run "$AC" --backfill --count)" "1"
ab_run "$AC" --backfill > "$T/out3" 2>&1
is "a second archive was written" "$(mds)" "2"

echo
echo "== SKIP: a session file written in the last two minutes is left alone =="
ab_session proj-two 22222222-2222-2222-2222-222222222222 "$T/work/live" > /dev/null
is "not counted as pending" "$(ab_run "$AC" --backfill --count)" "0"
ab_age "$PROJ/proj-two/22222222-2222-2222-2222-222222222222.jsonl" 30
is "counted once it has settled" "$(ab_run "$AC" --backfill --count)" "1"

echo
echo "== SKIP: the session the command is running INSIDE =="
is "skipped when its id is the running session" \
   "$(ARCHIVE_SKIP_SESSION=22222222-2222-2222-2222-222222222222 ab_run "$AC" --backfill --count)" "0"

echo
echo "== SKIP: the nested titler's own sessions =="
# Measured 2026-09-20: every `claude -p` call writes a session file. Without
# this rule each backfill would create one more session for the next backfill
# to archive and title, one for one, for ever.
ab_session titler-proj 33333333-3333-3333-3333-333333333333 "$H/.cache/titler" > /dev/null
ab_age "$PROJ/titler-proj/33333333-3333-3333-3333-333333333333.jsonl" 30
mkdir -p "$H/.cache/titler"
is "the titler session is not pending (only the live one is)" \
   "$(ab_run "$AC" --backfill --count)" "1"
# PR #51 review, finding 2: the rule was gated on the directory EXISTING, so
# it switched itself off after a `rm -rf ~/.cache`, on a fresh Mac, and in the
# window before the first titler call creates it -- exactly the runs with the
# most arrears to get through. Measured then: present 0, absent 1.
rm -rf "$H/.cache/titler"
is "and still not pending when the titler directory does not exist" \
   "$(ab_run "$AC" --backfill --count)" "1"

echo
echo "== SKIP: an empty session file =="
mkdir -p "$PROJ/empty-proj"; : > "$PROJ/empty-proj/44444444-4444-4444-4444-444444444444.jsonl"
ab_age "$PROJ/empty-proj/44444444-4444-4444-4444-444444444444.jsonl" 30
is "a 0-byte file is not pending" "$(ab_run "$AC" --backfill --count)" "1"

echo
echo "== DEDUPE: the personal identity's symlinked projects dir =="
# claude.nix links ~/.claude-personal/projects -> ~/.claude/projects, so a
# naive walk finds and archives every session twice.
mkdir -p "$H/.claude-personal"
ln -sfn "$H/.claude/projects" "$H/.claude-personal/projects"
is "each session is still counted once" "$(ab_run "$AC" --backfill --count)" "1"

echo
echo "== LAYOUT EQUALITY: the backfill's output vs the hook worker's =="
# The whole design rests on this: the backfill runs the SAME worker, so its
# archive must be the hook's archive for the same transcript. Two runs of the
# same fixture into two destinations, compared name and body.
HOOKARCH="$T/hook/conversations"; HOOKARTS="$T/hook/artifacts"
mkdir -p "$HOOKARCH" "$HOOKARTS"
ab_html "$T/pages/report2.html" "Second Fixture Report"
# A cwd of its own: the project slug in the archive name comes from the
# session's recorded cwd (its last two components), not from the project
# directory's name, so this fixture needs a cwd nothing else here uses.
S9="$(ab_session proj-eq 99999999-9999-9999-9999-999999999999 "$T/work/eqrepo" "$T/pages/report2.html")"
ab_age "$S9" 45
MT="$(/usr/bin/stat -f %m "$S9")"
# The hook's path: the worker, straight, with no ARCHIVE_TIMESTAMP.
env -u CLAUDE_CONFIG_DIR HOME="$H" SC_PATHS_ENV="$T/paths.env" \
    ARCHIVE_DRIVE_DIR="$HOOKARCH" ARCHIVE_ARTIFACTS_DIR="$HOOKARTS" \
    ARCHIVE_TITLER_DIR="$H/.cache/titler" \
    "${AB_BASH:-bash}" "$AC" --worker "$S9" 99999999-9999-9999-9999-999999999999 "" >/dev/null 2>&1
ab_run "$AC" --backfill >/dev/null 2>&1

hb="$(/usr/bin/find "$HOOKARCH" -maxdepth 1 -name '*.md' -exec basename {} \; | head -1)"
bb="$(/usr/bin/find "$ARCH" -maxdepth 1 -name '*__work-eqrepo__*.md' -exec basename {} \; | head -1)"
is "the hook wrote one archive"     "$( [ -n "$hb" ] && echo yes || echo no )" "yes"
is "the backfill wrote one archive" "$( [ -n "$bb" ] && echo yes || echo no )" "yes"
is "same <topic>__<project>__ prefix" "${bb%%__2*}" "${hb%%__2*}"
if [ "${bb##*__}" = "${hb##*__}" ]; then
  bad "the timestamps differ (backfill uses the transcript's own mtime)"
else ok "the timestamps differ (backfill uses the transcript's own mtime)"; fi
is "the backfill's timestamp IS the transcript's mtime" \
   "${bb##*__}" "$(/bin/date -r "$MT" '+%Y-%m-%d_%H-%M-%S').md"
# Bodies: identical but for the Date line each stamps.
if diff <(grep -v '^- Date:' "$HOOKARCH/$hb") <(grep -v '^- Date:' "$ARCH/$bb") >/dev/null; then
  ok "the rendered bodies are identical"
else bad "the rendered bodies are identical"; fi
is "the raw transcript is beside both" \
   "$( [ -f "${HOOKARCH}/${hb%.md}.jsonl" ] && [ -f "${ARCH}/${bb%.md}.jsonl" ] && echo yes || echo no )" "yes"
is "both exported the artifact under the same flat name" \
   "$(/usr/bin/find "$HOOKARTS" -maxdepth 1 -name 'Second Fixture Report*' -exec basename {} \; | head -1)" \
   "$(/usr/bin/find "$ARTS"     -maxdepth 1 -name 'Second Fixture Report*' -exec basename {} \; | head -1)"

echo
echo "== a session that EXCEEDS its bound is ledgered, not retried for ever =="
# PR #51 review, finding 3. Oldest-first means an unfinishable transcript sits
# at the HEAD of the queue: left unrecorded it would burn the whole 300 s
# switch budget on every switch and nothing behind it would ever be reached.
# ARCHIVE_SESSION_BOUND=1 against a worker slowed by a stub `claude` that
# sleeps is how the 124 path is reached without waiting minutes.
ab_session proj-slow 66666666-6666-6666-6666-666666666666 "$T/work/slow" > /dev/null
ab_age "$PROJ/proj-slow/66666666-6666-6666-6666-666666666666.jsonl" 30
cat > "$H/.local/bin/claude" <<'SLOW'
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
sleep 20
printf 'Fixture Topic Title\n'
SLOW
chmod +x "$H/.local/bin/claude"
before="$(mds)"
ARCHIVE_SESSION_BOUND=1 ab_run "$AC" --backfill > "$T/slow" 2>&1
is "nothing was archived for it" "$(mds)" "$before"
if grep -q 'TIMED OUT' "$T/slow"; then ok "the run says it timed out"; else bad "the run says it timed out"; fi
if grep -q '66666666' "$STATE/timed-out.tsv" 2>/dev/null; then
  ok "it is recorded in timed-out.tsv for a human to re-run with a raised bound"
else bad "it is recorded in timed-out.tsv"; fi
is "and it is NOT pending again (no per-switch retry loop)" \
   "$(ARCHIVE_SESSION_BOUND=1 ab_run "$AC" --backfill --count)" "0"
if LC_ALL=C grep -q "^66666666-6666-6666-6666-666666666666	[0-9]*	1	[^	]*	[0-9][0-9]*\$" "$STATE/timed-out.tsv"; then
  ok "its timed-out row carries the worker revision"
else bad "its timed-out row carries the worker revision (rows: $(LC_ALL=C grep '^66666666' "$STATE/timed-out.tsv" | tr '\t' ' '))"; fi
ARCHIVE_SESSION_BOUND=1 ab_run "$AC" --backfill > "$T/slow2" 2>&1
is "a second run under the same bound does not try it again" "$(LC_ALL=C grep -c '^66666666' "$STATE/timed-out.tsv")" "1"
# The remedy the timeout line prints. Until 2026-12-02 it archived nothing:
# the timeout was ledgered as done and the survey never looked at the bound.
is "a run with the bound RAISED sees it as pending" \
   "$(ARCHIVE_SESSION_BOUND=2 ab_run "$AC" --backfill --count)" "1"
ARCHIVE_SESSION_BOUND=2 ab_run "$AC" --backfill > "$T/slow3" 2>&1
is "that run timed out as well, and is recorded" "$(LC_ALL=C grep -c '^66666666' "$STATE/timed-out.tsv")" "2"
is "after it, a run under the smaller bound is held back again" \
   "$(ARCHIVE_SESSION_BOUND=1 ab_run "$AC" --backfill --count)" "0"
is "nothing was archived for it by any of these" "$(mds)" "$before"
# Restore the fast stub for the sections below.
cat > "$H/.local/bin/claude" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf 'Fixture Topic Title\n'
STUB
chmod +x "$H/.local/bin/claude"
ARCHIVE_SESSION_BOUND=60 ab_run "$AC" --backfill > "$T/slow4" 2>&1
is "with a worker that finishes, the raised bound archives it" "$(mds)" "$((before + 1))"
is "and it is done under any bound" "$(ARCHIVE_SESSION_BOUND=3600 ab_run "$AC" --backfill --count)" "0"

echo
echo "== a LARGE render is archived inside its bound =="
# 2026-12-02, the personal Mac: every session whose render passed about 0.5 MB timed
# out at 600 s, 35 times in ten weeks, because the worker tested the render
# for emptiness with ${convo_md//[[:space:]]/}, which bash runs in quadratic
# time (190 s on a 0.64 MB render under bash 5.3, over 300 s under 3.2; the
# four jq passes over the 118 MB transcript took 5 s each). 1.2 MB of text
# here, bound 30 s: red before the fix under either bash, about 2 s after.
BIG_ID=77777777-7777-7777-7777-777777777777
S_BIG="$(ab_session proj-big "$BIG_ID" "$T/work/big")"
python3 - "$S_BIG" "$T/work/big" <<'PY'
import json, sys
path, cwd = sys.argv[1], sys.argv[2]
para = ("A paragraph of ordinary prose with spaces, tabs\tand newlines.\n" * 60)
with open(path, "a") as f:
    for i in range(320):
        f.write(json.dumps({"type": "assistant", "cwd": cwd, "message": {
            "role": "assistant", "model": "claude-fixture",
            "content": [{"type": "text", "text": "turn %d\n%s" % (i, para)}]}}) + "\n")
PY
ab_age "$S_BIG" 30
before="$(mds)"
ARCHIVE_SESSION_BOUND=30 ab_run "$AC" --backfill > "$T/big" 2>&1
is "it was archived" "$(mds)" "$((before + 1))"
if grep -q 'TIMED OUT' "$T/big"; then bad "it did not time out"; else ok "it did not time out"; fi
big_md="$(/usr/bin/find "$ARCH" -maxdepth 1 -name '*__work-big__*.md' -type f | head -1)"
if [ -n "$big_md" ] && [ "$(/usr/bin/stat -f %z "$big_md")" -gt 1000000 ]; then
  ok "the archive holds the whole render (over 1 MB)"
else bad "the archive holds the whole render (got $( [ -n "$big_md" ] && /usr/bin/stat -f %z "$big_md" || echo none ) bytes)"; fi
if grep -q 'turn 319' "$big_md" 2>/dev/null; then ok "down to the last turn"; else bad "down to the last turn"; fi

echo
echo "== a session with no turns is still an empty render =="
# The test the fix replaced is the one that decides this, so it is held here:
# a transcript with no user or assistant record renders to nothing.
BL_ID=78787878-7878-7878-7878-787878787878
mkdir -p "$PROJ/proj-blank"
S_BL="$PROJ/proj-blank/$BL_ID.jsonl"
printf '{"type":"summary","cwd":%s,"summary":"no turns here"}\n' "$(ab_json "$T/work/blank")" > "$S_BL"
ab_age "$S_BL" 30
before="$(mds)"
ab_run "$AC" --backfill > "$T/blank" 2>&1
is "nothing was written for it" "$(mds)" "$before"
if grep -q 'empty render' "$T/blank"; then ok "the run calls it an empty render"; else bad "the run calls it an empty render (got: $(cat "$T/blank"))"; fi

echo
echo "== a session that timed out under the OLD worker is tried once more =="
# The old worker's timeouts were ledgered as done, so the sessions it could
# never finish (nine on the personal Mac, up to 118 MB) would stay unarchived for ever
# after the fix. Their rows in timed-out.tsv carry no worker revision; a
# ledger row that is only such a timeout no longer counts as archived.
OLD_ID=79797979-7979-7979-7979-797979797979
S_OLD="$(ab_session proj-old "$OLD_ID" "$T/work/old")"
ab_age "$S_OLD" 30
old_size="$(/usr/bin/stat -f %z "$S_OLD")"; old_mtime="$(/usr/bin/stat -f %m "$S_OLD")"
printf '%s\t%s\t%s\t%s\n' "$OLD_ID" "$old_size" "$old_mtime" "2026-11-30T18:01:57Z" >> "$STATE/ledger.tsv"
printf '%s\t%s\t%s\t%s\n' "$OLD_ID" "$old_size" "600" "2026-11-30T18:01:57Z" >> "$STATE/timed-out.tsv"
is "it is pending again" "$(ab_run "$AC" --backfill --count)" "1"
before="$(mds)"
ab_run "$AC" --backfill > "$T/old" 2>&1
is "it was archived" "$(mds)" "$((before + 1))"
is "and is done now" "$(ab_run "$AC" --backfill --count)" "0"
ab_run "$AC" --backfill > "$T/old2" 2>&1
is "a second run writes nothing more" "$(mds)" "$((before + 1))"
# Review of PR #294, finding 1: the two files out of step must not leave an
# archived session pending for ever. Two old timeout rows, no ledger row at
# all (a ledger someone cleared): one archive settles it.
ORPH_ID=7a7a7a7a-7a7a-7a7a-7a7a-7a7a7a7a7a7a
S_OR="$(ab_session proj-orphan "$ORPH_ID" "$T/work/orphan")"
ab_age "$S_OR" 30
or_size="$(/usr/bin/stat -f %z "$S_OR")"
printf '%s\t%s\t%s\t%s\n' "$ORPH_ID" "$or_size" "600" "2026-11-29T10:00:00Z" >> "$STATE/timed-out.tsv"
printf '%s\t%s\t%s\t%s\n' "$ORPH_ID" "$or_size" "600" "2026-11-30T10:00:00Z" >> "$STATE/timed-out.tsv"
before="$(mds)"
ab_run "$AC" --backfill > "$T/orphan" 2>&1
is "old timeout rows with no ledger row: archived once" "$(mds)" "$((before + 1))"
is "and done after that one archive" "$(ab_run "$AC" --backfill --count)" "0"
# An unmarked ledger row that IS an archive (no timed-out row beside it) still
# counts: the 405 rows written before the column existed.
LEG_ID=7b7b7b7b-7b7b-7b7b-7b7b-7b7b7b7b7b7b
S_LEG="$(ab_session proj-legacy "$LEG_ID" "$T/work/legacy")"
ab_age "$S_LEG" 30
printf '%s\t%s\t%s\t%s\n' "$LEG_ID" "$(/usr/bin/stat -f %z "$S_LEG")" "$(/usr/bin/stat -f %m "$S_LEG")" "2026-10-01T00:00:00Z" >> "$STATE/ledger.tsv"
is "an unmarked archive row from before the column still means done" "$(ab_run "$AC" --backfill --count)" "0"
if LC_ALL=C grep -q "^$OLD_ID	.*	a\$" "$STATE/ledger.tsv"; then ok "an archive's ledger row says it is one"; else bad "an archive's ledger row says it is one"; fi
if LC_ALL=C grep -q "^66666666-6666-6666-6666-666666666666	.*	t[0-9][0-9]*	[0-9][0-9]*\$" "$STATE/ledger.tsv"; then
  ok "a timeout's ledger row says so, with the revision and the bound"
else bad "a timeout's ledger row says so, with the revision and the bound"; fi

echo
echo "== --dry-run changes nothing =="
ab_session proj-dry 55555555-5555-5555-5555-555555555555 "$T/work/dry" > /dev/null
ab_age "$PROJ/proj-dry/55555555-5555-5555-5555-555555555555.jsonl" 30
before="$(mds)"
ab_run "$AC" --backfill --dry-run > "$T/dry" 2>&1
is "no archive was written" "$(mds)" "$before"
# Only this one: the real backfill in the section above archived everything
# else that had settled.
is "it is still pending"    "$(ab_run "$AC" --backfill --count)" "1"
if grep -q 'dry run' "$T/dry"; then ok "it says it is a dry run"; else bad "it says it is a dry run"; fi

echo
echo "== ARCHIVE_TITLE_FM=1: fm-task titles a session, no nested claude -p call =="
# 2026-09-20: llm_title tries \`fm-task title\` before claude -p ONLY when
# ARCHIVE_TITLE_FM=1 (claude-rules/model-routing.md) -- measured against 10
# real archived sessions, only 4-5 of 10 fm-task titles were keepable and
# the worst case echoed a local attachment file path back as the "title",
# so the durable archived filename does not get it by default. This case
# proves the opt-in path still works: a working fm-task answers AND saves
# the nested \`claude -p\` call entirely -- that call is exactly what the
# titler-skip rule above exists to bound.
CLAUDE_MARKER="$T/claude-was-called"
rm -f "$CLAUDE_MARKER"
cat > "$H/.local/bin/claude" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
touch "$CLAUDE_MARKER"
printf 'Fixture Topic Title\n'
EOF
chmod +x "$H/.local/bin/claude"
cat > "$H/.local/bin/fm-task" <<'FMSTUB'
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf 'Fm Task Title\n'
FMSTUB
chmod +x "$H/.local/bin/fm-task"
S_FM="$(ab_session proj-fm 77777777-7777-7777-7777-777777777777 "$T/work/fmrepo")"
ab_age "$S_FM" 30
ARCHIVE_TITLE_FM=1 ab_run "$AC" --backfill > "$T/fmout" 2>&1
fmb="$(/usr/bin/find "$ARCH" -maxdepth 1 -name 'fm-task-title__*.md' -exec basename {} \; | head -1)"
is "the archive is titled from fm-task" "$( [ -n "$fmb" ] && echo yes || echo no )" "yes"
if [ -f "$CLAUDE_MARKER" ]; then bad "claude -p was NOT called (fm-task answered)"; else ok "claude -p was NOT called (fm-task answered)"; fi

echo
echo "== DEFAULT (ARCHIVE_TITLE_FM unset): claude -p titles it, fm-task is never tried =="
# Same working fm-task stub still on PATH -- it would happily answer -- but
# with the gate off llm_title must not even call it, proving the default is
# really off rather than "off until fm-task happens to fail".
rm -f "$CLAUDE_MARKER"
S_NOFM="$(ab_session proj-nofm 88888888-8888-8888-8888-888888888888 "$T/work/nofmrepo")"
ab_age "$S_NOFM" 30
ab_run "$AC" --backfill > "$T/nofmout" 2>&1
nfb="$(/usr/bin/find "$ARCH" -maxdepth 1 -name 'fixture-topic-title__work-nofmrepo__*.md' -exec basename {} \; | head -1)"
is "the archive is titled from claude -p by default" "$( [ -n "$nfb" ] && echo yes || echo no )" "yes"
if [ -f "$CLAUDE_MARKER" ]; then ok "claude -p WAS called (fm-task was never tried)"; else bad "claude -p WAS called (fm-task was never tried)"; fi
rm -f "$H/.local/bin/fm-task"

echo
echo "== the nested titler names the alias haiku, and keeps every flag it had =="
# 2026-11-30: the repo names roles, never a dated model id (fleet.md rule 1).
cat > "$H/.local/bin/claude" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf '%s\n' "\$*" > "$T/claude-args"
printf 'Alias Probe Title\n'
EOF
chmod +x "$H/.local/bin/claude"
S_AL="$(ab_session proj-alias 99999999-9999-9999-9999-999999999999 "$T/work/aliasrepo")"
ab_age "$S_AL" 30
ab_run "$AC" --backfill > "$T/aliasout" 2>&1
alias_args="$(cat "$T/claude-args" 2>/dev/null)"
case "$alias_args" in *"--model haiku "*) ok "the model is the alias haiku" ;; *) bad "the model is the alias haiku (got: ${alias_args:0:120})" ;; esac
case "$alias_args" in *claude-haiku*) bad "no dated model id reaches claude" ;; *) ok "no dated model id reaches claude" ;; esac
for flag in '-p' '--strict-mcp-config' '--mcp-config' '--system-prompt'; do
  case " $alias_args" in *" $flag "*) ok "the flag $flag is kept" ;; *) bad "the flag $flag is kept" ;; esac
done

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
