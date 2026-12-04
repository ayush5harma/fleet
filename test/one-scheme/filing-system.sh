#!/usr/bin/env bash
# filing-system on scratch roots: the per-root numbering (personal and work),
# [90] System left completely alone, the generated README per kind, and the
# violation report's three counts against a tree with known violations.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FS="$W/scripts/filing-system.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { if [ -e "$1" ]; then ok "$2"; else bad "$2 -- missing $1"; fi; }
hasnt(){ if [ -e "$1" ]; then bad "$2 -- $1 exists"; else ok "$2"; fi; }

run() {  # run <root> <kind> <args...>
  local root="$1" kind="$2"; shift 2
  HOME="$T/home" FILING_ROOT_KIND="$kind" FILING_TEST_ANY_ROOT=1 FILING_STATE_DIR="$T/state" \
    FILING_ROOT_MEDIUM="$( [ "$kind" = work ] && echo drive || echo icloud )" \
    SC_PATHS_ENV=/nonexistent bash "$FS" --root "$root" "$@" 2>&1 | sed "s#$T#<T>#g"
}
mkdir -p "$T/home"

echo "================ 1. work root renumbers to its own [01] ================"
WR="$T/work"; mkdir -p "$WR/[02] Work/[08] Trackers" "$WR/[03] Reference Docs" \
  "$WR/[04] QuickShare" "$WR/[05] Backups" "$WR/[99] Archive"
run "$WR" work --apply --quiet | sed -n '1,12p'
has "$WR/[01] Work/[08] Trackers" "[02] Work renamed to [01] Work"
has "$WR/[02] Reference Docs" "[03] Reference Docs -> [02]"
has "$WR/[03] QuickShare"     "[04] QuickShare -> [03]"
has "$WR/[04] Backups"        "[05] Backups -> [04]"
hasnt "$WR/[01] Personal"     "no [01] Personal is ever created on a work root"
grep -q '`\[01\] Work`' "$WR/_Filing System README.md" && ok "the work README numbers from [01] Work" \
  || bad "the work README's numbering"
grep -q '\[02\] Reference Docs' "$WR/_Filing System README.md" && ok "the work README numbers Reference Docs [02]" \
  || bad "the work README's Reference Docs number"
echo "-- second run is silent (a healthy switch prints nothing) --"
is "second --apply --quiet prints nothing" "$(run "$WR" work --apply --quiet)" ""

echo
echo "================ 2. personal root keeps [01] Personal .. [05] ================"
PR="$T/personal"; mkdir -p "$PR"
run "$PR" personal --apply --quiet | sed -n '1,12p'
for d in '[01] Personal' '[02] Work' '[03] Reference Docs' '[04] QuickShare' '[05] Backups' '[99] Archive'; do
  has "$PR/$d" "created $d"
done
grep -q '\[05\] Backups' "$PR/_Filing System README.md" && ok "the personal README numbers Backups [05]" \
  || bad "the personal README's Backups number"
grep -q '\[90\] System' "$PR/_Filing System README.md" && ok "the personal README names [90] System as the machine's area" \
  || bad "the personal README does not name [90] System"

echo "-- an older name of [01] Personal is renamed; any other [01] is left alone --"
AR="$T/aliases"; mkdir -p "$AR/[01] Me/notes" "$AR/[01] Somebody Else"
printf 'x\n' > "$AR/[01] Me/notes/a.txt"
run "$AR" personal --apply --quiet >/dev/null
has   "$AR/[01] Personal/notes/a.txt" "[01] Me becomes [01] Personal, contents and all"
hasnt "$AR/[01] Me"                   "... and [01] Me is gone"
has   "$AR/[01] Somebody Else"        "a [01] folder that is no alias is not renamed"
hasnt "$AR/[01] Personal/[01] Somebody Else" "... nor moved into [01] Personal"

echo
echo "================ 3. [90] System is never touched or reported ================"
mkdir -p "$PR/[90] System/SSH"
printf 'k\n' > "$PR/[90] System/age-key.txt"
printf 'k\n' > "$PR/[90] System/SSH/id_ed25519"
mkdir -p "$PR/[90] System/Apps/Installers/deep/deeper"
printf 'x\n' > "$PR/[90] System/Apps/Installers/deep/deeper/thing.dmg"
snap="$(find "$PR/[90] System" | sort)"
out="$(run "$PR" personal --apply --quiet)"
is "[90] System untouched" "$(find "$PR/[90] System" | sort)" "$snap"
case "$out" in *'[90] System'*) bad "the run mentions [90] System" ;; *) ok "the run says nothing about [90] System" ;; esac
rep="$(run "$PR" personal --report | sed -n '/^Violations in /,$p')"
case "$rep" in *'[90] System'*) bad "the report mentions [90] System" ;; *) ok "the report says nothing about [90] System" ;; esac

echo
echo "================ 4. the violation report's three counts ================"
VR="$T/viol"; mkdir -p "$VR"
run "$VR" personal --apply --quiet >/dev/null
# deep: two files past [NN] Area/[NN] Topic/file; one at the legal depth
mkdir -p "$VR/[02] Work/[01] Project/sub/deeper"
: > "$VR/[02] Work/[01] Project/ok.md"                 # legal (depth 3)
: > "$VR/[02] Work/[01] Project/sub/too-deep.md"       # depth 4
: > "$VR/[02] Work/[01] Project/sub/deeper/worse.md"   # depth 5
# containers: three, each pruned so its insides are not counted as deep
mkdir -p "$VR/[02] Work/[01] Project/node_modules/a/b/c" \
         "$VR/[01] Personal/Thing.app/Contents/MacOS" \
         "$VR/[01] Personal/proj/.venv/lib/python/site"
: > "$VR/[02] Work/[01] Project/node_modules/a/b/c/x.js"
: > "$VR/[01] Personal/Thing.app/Contents/MacOS/bin"
: > "$VR/[01] Personal/proj/.venv/lib/python/site/y.py"
# excluded: the Backups area and the hive are four deep by design
mkdir -p "$VR/[05] Backups/testhost/2026-09-14_031500" "$VR/[02] Work/[06] Claude Hive/memory/proj"
: > "$VR/[05] Backups/testhost/2026-09-14_031500/system-config.bundle"
: > "$VR/[02] Work/[06] Claude Hive/memory/proj/MEMORY.md"
# ages: Downloads and QuickShare, one old and one fresh in each
mkdir -p "$VR/Downloads"
: > "$VR/Downloads/old.dmg";      touch -t 202601010000 "$VR/Downloads/old.dmg"
: > "$VR/Downloads/today.dmg"
: > "$VR/[04] QuickShare/old.pdf"; touch -t 202606010000 "$VR/[04] QuickShare/old.pdf"
: > "$VR/[04] QuickShare/new.pdf"

rep="$(run "$VR" personal --report)"
# Only the violations section, so the reconcile listing above it (which names
# every area) cannot satisfy an exclusion check by accident.
vio="$(printf '%s\n' "$rep" | sed -n '/^Violations in /,$p')"
printf '%s\n' "$vio"
# Since 2026-10-21 (issue #201) nothing is pruned but the machine-owned table,
# so a container's insides count as deep files and folders; the container
# itself is still listed once under "should not hold".
is "deep count"      "$(printf '%s' "$vio" | sed -n 's/.*Topic\/file (\([0-9]*\)).*/\1/p')" "5"
is "deep folder count" "$(printf '%s' "$vio" | sed -n 's/.*Area\/\[NN\] Topic (\([0-9]*\))\..*/\1/p;s/.*Topic (\([0-9]*\)):.*/\1/p' | head -1)" "12"
is "container count" "$(printf '%s' "$vio" | sed -n 's/.*should not hold (\([0-9]*\)).*/\1/p')" "3"
is "aged count"      "$(printf '%s' "$vio" | sed -n 's/.*QuickShare 30d (\([0-9]*\)).*/\1/p')" "2"
case "$vio" in *Backups*) bad "the Backups area was reported" ;; *) ok "the Backups area is excluded" ;; esac
case "$vio" in *"Claude Hive"*) bad "the hive was reported" ;; *) ok "the hive is excluded" ;; esac
is "a container is listed once" "$(printf '%s' "$vio" | grep -c '^    \[02\] Work/\[01\] Project/node_modules$' )" "2"

echo "================ 4b. the structural trees the flake itself writes ================"
# None of these is drift: their shape is the flake's, and a line nobody can
# drive to zero would print after every switch for ever (PR #26 review).
mkdir -p "$VR/[01] Personal/[06] Plans/.claude" "$VR/[01] Personal/[06] Plans/sub/deep" \
         "$VR/[02] Work/[03] Claude Conversations/x/y" \
         "$VR/[02] Work/[04] Artifacts & Reports/morning-brief/briefs"
printf 'gitdir: /Users/x/Github/plans.git\n' > "$VR/[01] Personal/[06] Plans/.git"
: > "$VR/[01] Personal/[06] Plans/.claude/settings.json"
: > "$VR/[01] Personal/[06] Plans/sub/deep/note.md"
: > "$VR/[02] Work/[03] Claude Conversations/x/y/t.md"
: > "$VR/[02] Work/[04] Artifacts & Reports/morning-brief/briefs/2026-09-18.html"
vio3="$(run "$VR" personal --report | sed -n '/^Violations in /,$p')"
is "the structural trees add nothing to the deep count" \
   "$(printf '%s' "$vio3" | sed -n 's/.*Topic\/file (\([0-9]*\)).*/\1/p')" "5"
case "$vio3" in *Plans*)   bad "the Plans working tree was reported" ;; *) ok "the Plans working tree is excluded" ;; esac
case "$vio3" in *Conversations*) bad "the transcripts folder was reported" ;; *) ok "the transcripts folder is excluded" ;; esac
case "$vio3" in *"morning-brief"*) bad "the artifacts folder was reported" ;; *) ok "the artifacts folder is excluded" ;; esac
# But a real container is still found, including a hidden one.
mkdir -p "$VR/[01] Personal/proj2/.git"
vio4="$(run "$VR" personal --report | sed -n '/^Violations in /,$p')"
case "$vio4" in *".git"*) ok "a hidden container is still reported" ;; *) bad ".git was swallowed" ;; esac

echo "================ 4c. pending names a root only when a count changed ================"
cf="$(find "$T/state" -name '*viol.counts' | head -1)"
grep -E '^(DEEP|PREV_DEEP|FIRST)=' "$cf" | sed 's/^/  after a changing run: /'
run "$VR" personal --report >/dev/null            # same tree, same counts
grep -E '^(DEEP|PREV_DEEP|FIRST)=' "$cf" | sed 's/^/  after an unchanged run: /'
# shellcheck disable=SC1090
quiet_ok="$( . "$cf"; [ "${DEEP:-}" = "${PREV_DEEP:-}" ] && echo yes || echo no )"
is "an unchanged run leaves DEEP == PREV_DEEP, so pending stays silent" "$quiet_ok" "yes"

echo "================ 5. a root whose own path holds brackets ================"
# find -path is fnmatch, so an unescaped "[" in the root would open a
# character class and the depth test would silently find nothing (the same
# trap that made fresh-mac-vm's mode pass widen the age key, PR #26 review).
BR="$T/[42] Bracketed Root"; mkdir -p "$BR"
run "$BR" personal --apply --quiet >/dev/null
mkdir -p "$BR/[02] Work/[01] Project/sub"
: > "$BR/[02] Work/[01] Project/ok.md"
: > "$BR/[02] Work/[01] Project/sub/too-deep.md"
vio2="$(run "$BR" personal --report | sed -n '/^Violations in /,$p')"
is "the depth test still works under a bracketed root" \
   "$(printf '%s' "$vio2" | sed -n 's/.*Topic\/file (\([0-9]*\)).*/\1/p')" "1"

echo "-- the counts file pending reads --"
cat "$T/state/"*"viol.counts" | sed "s#$T#<T>#g"

echo
echo "================ the counts file is DATA, never code ================"
# Every real root's path holds a space (My Drive, Mobile Documents), and the
# first shape of this file was KEY=VALUE read with `.`: ROOT=/.../My Drive
# parsed as an env-prefixed COMMAND, so ROOT was never set, and a value of
# $(...) was EXECUTED. Both reproduced by the PR #26 delta review.
CT="$(mktemp -d)/counts"
printf 'ROOT\t%s\n' "/tmp/a root/My Drive" >  "$CT"
printf 'KIND\tpersonal\n'                   >> "$CT"
printf 'DEEP\t$(touch %s/PWNED)\n' "$(dirname "$CT")" >> "$CT"
printf 'CONTAINERS\t4\n'                    >> "$CT"
printf 'AGED\t7\n'                          >> "$CT"
printf 'FIRST\t1\n'                         >> "$CT"
# shellcheck source=/dev/null
. "$W/scripts/lib/filing.sh"
if counts_read "$CT"; then ok "counts_read accepts the file"; else bad "counts_read refused it"; fi
is "a root holding a space is read whole" "$CNT_ROOT" "/tmp/a root/My Drive"
is "a non-integer count is refused, the default stands" "$CNT_DEEP" "0"
is "the counts after it still parse" "$CNT_CONTAINERS" "4"
is "and the last one too" "$CNT_AGED" "7"
hasnt "$(dirname "$CT")/PWNED" "nothing in the file was executed"

echo
echo "================ Claude's three folders: only where paths.env puts them ================"
# 2026-09-20: the three are canonical in the ONE root paths.env places them
# in, and filing-system derives them from SC_ARCHIVE_DIR / SC_ARTIFACTS_DIR /
# SC_HIVE_DIR rather than from a number of its own.
runp() {  # runp <root> <kind> <paths.env> <args...>
  local root="$1" kind="$2" env="$3"; shift 3
  HOME="$T/home" FILING_ROOT_KIND="$kind" FILING_TEST_ANY_ROOT=1 FILING_STATE_DIR="$T/state" \
    FILING_ROOT_MEDIUM="$( [ "$kind" = work ] && echo drive || echo icloud )" \
    SC_PATHS_ENV="$env" bash "$FS" --root "$root" "$@" 2>&1 | sed "s#$T#<T>#g"
}
CP="$T/claude-personal"; CI="$T/claude-icloud"; CW="$T/claude-work"
mkdir -p "$CP" "$CI" "$CW"
cat > "$T/claude-personal.env" <<EOF
SC_ROLE='personal'
SC_MY_DRIVE='$CP'
SC_ARCHIVE_DIR='$CP/[01] Personal/[08] Claude Conversations'
SC_ARTIFACTS_DIR='$CP/[01] Personal/[09] Artifacts & Reports'
SC_HIVE_DIR='$CP/[01] Personal/[10] Claude Hive'
EOF
cat > "$T/claude-work.env" <<EOF
SC_ROLE='work'
SC_MY_DRIVE='$CW'
SC_ARCHIVE_DIR='$CW/[01] Work/[03] Claude Conversations'
SC_ARTIFACTS_DIR='$CW/[01] Work/[04] Artifacts & Reports'
SC_HIVE_DIR='$CW/[01] Work/[06] Claude Hive'
EOF
runp "$CP" personal "$T/claude-personal.env" --apply --quiet >/dev/null
has "$CP/[01] Personal/[08] Claude Conversations" "the personal Drive gets [01] Personal/[08]"
has "$CP/[01] Personal/[09] Artifacts & Reports"  "the personal Drive gets [01] Personal/[09]"
has "$CP/[01] Personal/[10] Claude Hive"          "the personal Drive gets [01] Personal/[10]"
hasnt "$CP/[02] Work/[06] Claude Hive"            "nothing is created under the old [02] Work"
grep -qF '`[10] Claude Hive`' "$CP/_Filing System README.md" \
  && ok "the personal README names the hive by its own number" || bad "the personal README's hive number"
grep -qF '`[09] Artifacts & Reports`' "$CP/_Filing System README.md" \
  && ok "the README kept the '&' in Artifacts & Reports" || bad "the '&' was eaten by the sed"

# iCloud's Documents is a personal root too, and holds none of the three: the
# paths.env it is reconciled with places them in the DRIVE, not under it.
runp "$CI" personal "$T/claude-personal.env" --apply --quiet >/dev/null
hasnt "$CI/[01] Personal/[08] Claude Conversations" "iCloud gets no Claude Conversations"
hasnt "$CI/[01] Personal/[09] Artifacts & Reports"  "iCloud gets no Artifacts & Reports"
hasnt "$CI/[01] Personal/[10] Claude Hive"          "iCloud gets no Claude Hive"

# The work root keeps its own three, under its own area.
runp "$CW" work "$T/claude-work.env" --apply --quiet >/dev/null
has "$CW/[01] Work/[03] Claude Conversations" "the work Drive keeps [01] Work/[03]"
has "$CW/[01] Work/[04] Artifacts & Reports"  "the work Drive keeps [01] Work/[04]"
has "$CW/[01] Work/[06] Claude Hive"          "the work Drive keeps [01] Work/[06]"
hasnt "$CW/[01] Personal"                     "and still no [01] Personal there"
grep -qF '`[06] Claude Hive`' "$CW/_Filing System README.md" \
  && ok "the work README names its own hive number" || bad "the work README's hive number"


echo "-- and are NOT created while the old location still holds them --"
# the owner's layout migration runs first in the switch, but it can be skipped (an
# unmounted Drive, its 600 s bound, claude-hive holding the lock). Creating
# the destination behind it would cost that move its one clean rename and send
# the next run down the entry-by-entry merge path (the PR #54 review).
CM="$T/claude-midmigration"
mkdir -p "$CM/[02] Work/[03] Claude Conversations" \
         "$CM/[02] Work/[04] Artifacts & Reports" \
         "$CM/[02] Work/[06] Claude Hive/memory"
: > "$CM/[02] Work/[06] Claude Hive/memory/MEMORY.md"
cat > "$T/claude-mid.env" <<EOF
SC_ROLE='personal'
SC_MY_DRIVE='$CM'
SC_ARCHIVE_DIR='$CM/[01] Personal/[08] Claude Conversations'
SC_ARTIFACTS_DIR='$CM/[01] Personal/[09] Artifacts & Reports'
SC_HIVE_DIR='$CM/[01] Personal/[10] Claude Hive'
EOF
out="$(runp "$CM" personal "$T/claude-mid.env" --apply)"
printf '%s\n' "$out" | grep -E '^  wait ' | sed 's/^/  /'
hasnt "$CM/[01] Personal/[10] Claude Hive"          "the hive's destination is not created ahead of the move"
hasnt "$CM/[01] Personal/[08] Claude Conversations" "nor the transcripts'"
hasnt "$CM/[01] Personal/[09] Artifacts & Reports"  "nor the artifacts'"
has  "$CM/[02] Work/[06] Claude Hive/memory/MEMORY.md" "and the old location is untouched"
case "$out" in
  *"the owner's layout migration moves it"*) ok "it says WHY it is waiting" ;;
  *) bad "no reason given for waiting" ;;
esac
echo "-- once the move has happened, they are canonical again --"
mkdir -p "$CM/[01] Personal/[10] Claude Hive"
rm -rf "$CM/[02] Work/[06] Claude Hive"
runp "$CM" personal "$T/claude-mid.env" --apply --quiet >/dev/null
has "$CM/[01] Personal/[10] Claude Hive" "the moved hive is recognised where it now is"
hasnt "$CM/[01] Personal/[08] Claude Conversations" "the two still in [02] Work keep waiting"
echo "-- the three stay pruned from the violation report under [01] Personal --"
mkdir -p "$CP/[01] Personal/[10] Claude Hive/memory/proj/deeper" \
         "$CP/[01] Personal/[09] Artifacts & Reports/morning-brief/briefs"
: > "$CP/[01] Personal/[10] Claude Hive/memory/proj/deeper/MEMORY.md"
: > "$CP/[01] Personal/[09] Artifacts & Reports/morning-brief/briefs/2026-09-18.html"
rep="$(runp "$CP" personal "$T/claude-personal.env" --report | sed -n '/Deeper than/,/Containers/p')"
case "$rep" in
  *'Claude Hive'*|*'Artifacts & Reports'*) bad "the report counts the Claude folders as too deep" ;;
  *) ok "the Claude folders are pruned from the depth count under [01] Personal" ;;
esac

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
