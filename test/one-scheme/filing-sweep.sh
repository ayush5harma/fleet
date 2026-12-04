#!/usr/bin/env bash
# filing-sweep against a scratch inbox: an old file, an old folder (zipped and
# verified before the source goes), a credential-looking name, an old dotfile,
# a recent file, and a second pass that finds nothing. No cloud is touched.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SW="$W/scripts/filing-sweep.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# The weekly tidy pass (filing-system --tidy) has its own section at the end;
# every other run here is about the inboxes alone.
export FILING_SWEEP_TIDY=0
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { if [ -e "$1" ]; then ok "$2"; else bad "$2 -- missing $1"; fi; }
hasnt(){ if [ -e "$1" ]; then bad "$2 -- $1 exists"; else ok "$2"; fi; }

R="$T/drive"
mkdir -p "$R/Downloads" "$R/[04] QuickShare" "$R/[99] Archive" "$T/home"
DUMP="$R/[99] Archive/[04] Download Dumps"

old() { local t="$1"; shift; touch -t "$t" "$@"; }   # old <stamp> <path>...
# Downloads (60 days): two old items, one fresh, one credential, one dotfile.
: > "$R/Downloads/installer.dmg";    old 202601150000 "$R/Downloads/installer.dmg"
: > "$R/Downloads/fresh.dmg"
: > "$R/Downloads/apple_id.txt";     old 202601150000 "$R/Downloads/apple_id.txt"
: > "$R/Downloads/.DS_Store";        old 202601150000 "$R/Downloads/.DS_Store"
mkdir -p "$R/Downloads/Project/src"
printf 'hello\n' > "$R/Downloads/Project/src/main.c"
printf 'readme\n' > "$R/Downloads/Project/README.md"
old 202602200000 "$R/Downloads/Project/src/main.c" "$R/Downloads/Project/README.md" \
                 "$R/Downloads/Project/src" "$R/Downloads/Project"
mkdir -p "$R/Downloads/Signed/keys"
printf 'k\n' > "$R/Downloads/Signed/keys/dev.p12"
old 202601150000 "$R/Downloads/Signed/keys/dev.p12" "$R/Downloads/Signed/keys" "$R/Downloads/Signed"
# QuickShare (30 days): one old, one fresh.
: > "$R/[04] QuickShare/handover.pdf"; old 202607010000 "$R/[04] QuickShare/handover.pdf"
: > "$R/[04] QuickShare/today.pdf"

run() {
  HOME="$T/home" FILING_SWEEP_ROOTS="$R" FILING_SWEEP_STATE="$T/state" \
  FILING_SWEEP_LOG="$T/sweep.log" FILING_SWEEP_LOCK="$T/sweep.lock" \
  DRIVE_OFFLOAD_STATE="$T/offload" \
  SC_PATHS_ENV=/nonexistent SC_FILING_SWEEP_APPLY=0 \
    bash "$SW" "$@" 2>&1 | sed "s#$T#<T>#g"
}
mkdir -p "$T/offload"

echo "================ dry run ================"
before="$(find "$R" | sort)"
run --dry-run
is "the dry run changed nothing" "$(find "$R" | sort)" "$before"

echo
echo "================ apply ================"
run --apply
has "$DUMP/20260115_installer.dmg"   "an old file is archived as yyyymmdd_<name>"
has "$DUMP/20260220_Project.zip"     "an old folder becomes one verified zip"
has "$DUMP/20260701_handover.pdf"    "QuickShare uses its own 30-day age"
hasnt "$R/Downloads/Project"         "the zipped folder's source is removed (the one exception)"
has "$R/Downloads/fresh.dmg"         "a fresh download is left alone"
has "$R/[04] QuickShare/today.pdf"   "a fresh QuickShare item is left alone"
has "$R/Downloads/apple_id.txt"      "a credential-looking name is left where it is"
has "$R/Downloads/Signed/keys/dev.p12" "a folder holding a key file is left where it is"
has "$R/Downloads/.DS_Store"         "a dotfile is not an inbox item"

echo "-- the zip really holds the folder, and verifies --"
/usr/bin/unzip -l "$DUMP/20260220_Project.zip" | sed -n '3,8p'
/usr/bin/unzip -tqq "$DUMP/20260220_Project.zip" >/dev/null 2>&1 \
  && ok "unzip -t passes on the archived zip" || bad "the archived zip does not verify"

echo "-- what pending reads --"
cat "$T/state/left-in-place.tsv" | sed "s#$T#<T>#g"
grep -q 'credential' "$T/state/left-in-place.tsv" && ok "the held credentials are recorded for pending" \
  || bad "nothing recorded for pending"

echo "-- the root's own manifest --"
cat "$R/[99] Archive/"_filing-manifest-*-sweep.tsv | sed "s#$T#<T>#g"

echo
echo "================ second pass finds nothing new ================"
snap="$(find "$R" | sort)"
out="$(run --apply)"
is "second pass changes nothing" "$(find "$R" | sort)" "$snap"
printf '%s\n' "$out" | grep -E '^filing-sweep: 0 archived'
printf '%s\n' "$out" | grep -q '0 archived' && ok "second pass archives nothing" || bad "second pass archived something"

echo
echo "================ a name already taken gets \" (2)\" ================"
: > "$R/Downloads/installer.dmg"; old 202601150000 "$R/Downloads/installer.dmg"
run --apply | grep -E 'moved|WARNING'
has "$DUMP/20260115_installer (2).dmg" "a second copy of the same name is not overwritten"

echo
echo "================ sc.filing.sweepApply = 0 means dry ================"
: > "$R/Downloads/another.dmg"; old 202601150000 "$R/Downloads/another.dmg"
HOME="$T/home" FILING_SWEEP_ROOTS="$R" FILING_SWEEP_STATE="$T/state" \
  FILING_SWEEP_LOG="$T/sweep.log" FILING_SWEEP_LOCK="$T/sweep.lock" \
  SC_PATHS_ENV=/nonexistent SC_FILING_SWEEP_APPLY=0 bash "$SW" 2>&1 | grep -E '\[dry\]'
has "$R/Downloads/another.dmg" "with sweepApply off the agent's own run moves nothing"

echo
echo "================ an offloaded file is never archived ================"
# drive-offload parks a large file in this very Downloads folder and leaves a
# SYMLINK behind; archiving it would dangle that link with nothing reporting
# it (PR #26 review).
: > "$R/Downloads/big.dmg"; old 202601150000 "$R/Downloads/big.dmg"
mkdir -p "$T/origin"
ln -s "$R/Downloads/big.dmg" "$T/origin/big.dmg"
printf '4.1G\t%s\t%s\n' "$T/origin/big.dmg" "$R/Downloads/big.dmg" > "$T/offload/manifest-20260101-000000.tsv"
out="$(run --apply)"
printf '%s\n' "$out" | grep -E 'skipped.*big' | head -1
has "$R/Downloads/big.dmg" "an offloaded file stays where drive-offload put it"
[ -e "$T/origin/big.dmg" ] && ok "the symlink still resolves" || bad "the symlink dangles"
# It is a correct PERMANENT state, so it is logged and never held: a held item
# puts a line in `pending` that no human can ever clear (PR #26 delta review).
case "$out" in
  *skipped*big.dmg*drive-offload*) ok "the run says why it skipped it" ;;
  *) bad "the skip is not logged" ;;
esac
grep -q 'offloaded' "$T/state/left-in-place.tsv" 2>/dev/null \
  && bad "an offloaded file is still held for a human" \
  || ok "an offloaded file is never held for a human"

echo
echo "================ a source that cannot be removed is an ERROR ================"
# The zip verified, but the folder could not go: the run must NOT claim
# "verified, source removed" and must not count it archived.
mkdir -p "$R/Downloads/Stuck/inner"
printf 'x\n' > "$R/Downloads/Stuck/inner/f.txt"
old 202601150000 "$R/Downloads/Stuck/inner/f.txt" "$R/Downloads/Stuck/inner" "$R/Downloads/Stuck"
# Make the removal fail the way a real one does: an inner directory is not
# writable, so rm -rf cannot unlink what is under it and the folder survives
# with its old file still in it.
chmod a-w "$R/Downloads/Stuck/inner"
out="$(run --apply)"
printf '%s\n' "$out" | grep -E 'ERROR|WARNING' | head -2
case "$out" in
  *"could not fully remove the source"*) ok "a partial removal is reported as an ERROR" ;;
  *"could not create"*|*"could not zip"*)  ok "the zip itself could not be written, and that is reported too" ;;
  *) bad "an unremovable source was not reported" ;;
esac
case "$out" in
  *"verified, source removed"*) bad "it claimed the source was removed" ;;
  *) ok "it never claimed the source was removed" ;;
esac
# Three more passes with the source still stuck. The first version re-zipped
# it every week -- "… (2).zip", "(3)", "(4)" -- which for a multi-gigabyte
# folder is a full extra copy uploaded to the cloud archive every Sunday, and
# "(2)" is the symptom this whole script exists to end (PR #26 delta review).
out2="$(run --apply)"; run --apply >/dev/null; out4="$(run --apply)"
n_zip="$(find "$DUMP" -name '*Stuck*.zip' | wc -l | tr -d ' ')"
is "four passes over a stuck folder leave ONE zip" "$n_zip" "1"
[ -z "$(find "$DUMP" -name '*Stuck* (2).zip')" ] && ok "no (2) copy was ever made" \
  || bad "a (2) copy was made"
case "$out2" in
  *"already archived and verified on a previous pass"*) ok "the second pass says it is already archived" ;;
  *) bad "the second pass did not name the earlier archive" ;;
esac
case "$out4" in
  *"VERIFIED it, but could not fully remove"*) bad "the fourth pass zipped it again" ;;
  *) ok "the fourth pass did not zip it again" ;;
esac
grep -q 'partial-removal' "$T/state/left-in-place.tsv" \
  && ok "it stays held for a human until the leftovers are gone" \
  || bad "the partial removal is not held"
chmod u+w "$R/Downloads/Stuck/inner"; rm -rf "$R/Downloads/Stuck"
# And once the human has cleared it, the marker goes with it.
run --apply >/dev/null
[ -z "$(find "$T/state/partial-removal" -type f 2>/dev/null)" ] \
  && ok "the marker is pruned once the folder is gone" || bad "a stale marker survives"

echo
echo "================ the settle test runs ACROSS the zip ================"
# A folder written to while ditto ran must keep BOTH the zip and itself.
mkdir -p "$R/Downloads/Slow"
printf 'a\n' > "$R/Downloads/Slow/a.txt"
old 202601150000 "$R/Downloads/Slow/a.txt" "$R/Downloads/Slow"
# A ditto that takes long enough for something to land: the script names
# /usr/bin/ditto absolutely, so a PATH shim cannot stand in for it -- the
# script is copied beside a lib/ of its own and that one string is rewritten.
mkdir -p "$T/bin" "$T/fake/lib"
cat > "$T/bin/ditto" <<'DITTO'
#!/usr/bin/env bash
/usr/bin/ditto "$@"
rc=$?
# Stand in for "someone saved into the folder while the zip ran".
for a in "$@"; do [ -d "$a" ] && touch "$a/late.txt"; done
exit $rc
DITTO
chmod +x "$T/bin/ditto"
for l in paths log fs proc credentials filing; do cp "$W/scripts/lib/$l.sh" "$T/fake/lib/$l.sh"; done
sed "s#/usr/bin/ditto#$T/bin/ditto#" "$SW" > "$T/fake/filing-sweep.sh"
out="$(HOME="$T/home" FILING_SWEEP_ROOTS="$R" FILING_SWEEP_STATE="$T/state" \
  FILING_SWEEP_LOG="$T/sweep.log" FILING_SWEEP_LOCK="$T/sweep.lock" \
  DRIVE_OFFLOAD_STATE="$T/offload" SC_PATHS_ENV=/nonexistent SC_FILING_SWEEP_APPLY=0 \
  bash "$T/fake/filing-sweep.sh" --apply 2>&1 | sed "s#$T#<T>#g")"
printf '%s\n' "$out" | grep -E 'changed while it was being zipped|zipped ' | head -2
case "$out" in
  *"changed while it was being zipped"*) ok "a folder written to during the zip is kept" ;;
  *) bad "the settle test did not run across the zip" ;;
esac
has "$R/Downloads/Slow" "the folder is still there"
# The SOURCE is intact, so the zip holds nothing the inbox does not: it is
# removed rather than left for the next pass to duplicate as "… (2).zip".
[ -z "$(find "$DUMP" -name '*Slow*.zip' 2>/dev/null)" ] \
  && ok "the incomplete zip is discarded, not left to be duplicated" \
  || bad "the incomplete zip was kept"

echo
echo "================ the weekly tidy: logged plan unless sc.filing.tidyApply ================"
TR="$T/tidyroot"; TF="$TR/[01] Personal/[01] Finance"; mkdir -p "$TF/old"
printf 'x\n' > "$TF/old/a.txt"
trun() {  # trun <SC_FILING_TIDY_APPLY> [sweep args]: the agent's own environment
  local ta="$1"; shift
  HOME="$T/home" FILING_SWEEP_ROOTS="$TR" FILING_SWEEP_STATE="$T/tstate" \
  FILING_SWEEP_LOG="$T/tsweep.log" FILING_SWEEP_LOCK="$T/tsweep.lock" \
  DRIVE_OFFLOAD_STATE="$T/offload" SC_PATHS_ENV=/nonexistent SC_FILING_SWEEP_APPLY="${SC_FILING_SWEEP_APPLY:-1}" \
  SC_FILING_TIDY_APPLY="$ta" FILING_SWEEP_TIDY=1 FILING_ROOT_KIND=personal FILING_TEST_ANY_ROOT=1 FILING_ROOT_MEDIUM=icloud FILING_TIDY_SETTLE_MIN=0 \
  FILING_STATE_DIR="$T/fstate" bash "$SW" "$@" 2>&1 | sed "s#$T#<T>#g"
}
out="$(trun 0)"
has "$TF/old/a.txt" "with tidyApply off the agent's tidy pass changes nothing"
case "$out" in *"Tidy (planned): flatten 1"*) ok "and logs the plan's counts" ;; *) bad "no tidy plan logged: $out" ;; esac
case "$out" in *"[dry] "*) bad "a dry plan's per-item lines reached the log" ;; *) ok "a dry plan's per-item lines stay out of the log" ;; esac
trun 1 --dry-run >/dev/null
has "$TF/old/a.txt" "a --dry-run sweep never tidies, whatever tidyApply says"
SC_FILING_SWEEP_APPLY=0 trun 1 >/dev/null
has "$TF/old/a.txt" "with sweepApply off the agent's tidy never applies either"
out="$(trun 1)"
hasnt "$TF/old" "with tidyApply on, the weekly run flattens a level-3 folder"
has "$TF/a.txt" "into its topic"
case "$out" in *"Tidy (done): flatten 1"*) ok "and logs what it did" ;; *) bad "no tidy result logged: $out" ;; esac
grep -q 'Tidy (done)' "$T/tsweep.log" && ok "the result is in the sweep's own log" || bad "the sweep log has no tidy line"
echo "-- a deployed copy finds filing-system under its deployed name (round 2, M3) --"
DEP="$T/deployed"; mkdir -p "$DEP"
cp "$SW" "$DEP/filing-sweep"; cp "$W/scripts/filing-system.sh" "$DEP/filing-system"; cp -R "$W/scripts/lib" "$DEP/lib"
chmod 644 "$DEP/filing-sweep"   # what home-manager copies, with no filing-system.sh beside it
SW_REPO="$SW"; SW="$DEP/filing-sweep"; out="$(trun 0)"; SW="$SW_REPO"
case "$out" in *"is missing"*) bad "the deployed copy looked for filing-system.sh: $out" ;; *) ok "no 'missing' line from the deployed copy" ;; esac
case "$out" in *"Tidy (planned)"*) ok "and its weekly tidy ran" ;; *) bad "no tidy plan from the deployed copy: $out" ;; esac
echo "-- the tidy pass is bounded (the PR #217 review, M3) --"
cat > "$T/hung-filing-system" <<'EOS'
#!/bin/bash
# A tidy that never ends: what a wedged FileProvider read looks like.
echo "started"; sleep 60; echo "never printed"
EOS
t0="$(date +%s)"
out="$(FILING_SYSTEM_BIN="$T/hung-filing-system" FILING_SWEEP_TIDY_TIMEOUT=2 trun 0)"
took=$(( $(date +%s) - t0 ))
[ "$took" -lt 20 ] && ok "a hung tidy is stopped at its bound (${took}s against a 60 s hang)" || bad "the sweep waited ${took}s for a hung tidy"
case "$out" in *"stopped at its 2s bound"*) ok "and the log says so" ;; *) bad "no bound line: $out" ;; esac
case "$out" in *"started"*) ok "what it printed before the bound is still logged" ;; *) bad "the tidy's output was lost" ;; esac
[ -z "$(pgrep -f "$T/hung-filing-system")" ] && ok "nothing of it is left running" || { bad "the hung tidy outlived its bound"; pkill -f "$T/hung-filing-system"; }

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
