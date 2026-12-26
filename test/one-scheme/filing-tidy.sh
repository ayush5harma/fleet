#!/usr/bin/env bash
# filing-system --tidy (issue #201) on scratch roots: the report counts what the
# old one skipped, the exemption table is honoured, a small flat folder is
# flattened and anything else zipped and verified, a failed verification keeps
# the folder, dated names are normalised, exact duplicates keep the right copy,
# a dry run changes nothing and a second apply is a no-op.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FS="$W/scripts/filing-system.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { if [ -e "$1" ]; then ok "$2"; else bad "$2 -- missing $1"; fi; }
hasnt(){ if [ -e "$1" ]; then bad "$2 -- $1 exists"; else ok "$2"; fi; }
mkdir -p "$T/home"

run() {  # run <root> <kind> <args...>   (MEDIUM and other knobs come from the environment)
  local root="$1" kind="$2"; shift 2
  # A personal root is iCloud unless MEDIUM says otherwise: the personal
  # Drive's areas are icloud-drive-mirror's copy and exempt (section 1).
  local medium="${MEDIUM:-icloud}"; [ "$kind" = work ] && medium="${MEDIUM:-drive}"
  HOME="$T/home" FILING_ROOT_KIND="$kind" FILING_TEST_ANY_ROOT=1 FILING_ROOT_MEDIUM="$medium" FILING_STATE_DIR="${STATE:-$T/state}" \
    FILING_TIDY_SETTLE_MIN="${FILING_TIDY_SETTLE_MIN:-0}" \
    SC_PATHS_ENV=/nonexistent bash "$FS" --root "$root" "$@" 2>&1
}
fresh() {  # fresh <name> <kind>: a scaffolded root
  local r="$T/$1"; mkdir -p "$r"; run "$r" "$2" --apply --quiet >/dev/null; printf '%s' "$r"
}
count() { printf '%s' "$1" | sed -n "s/.*$2 (\([0-9]*\))[.:].*/\1/p" | head -1; }
tree() { (cd "$1" && find . | sort); }
notmanifest() { grep -v _filing-manifest; }

echo "================ 1. the report counts [99] Archive and honours the table ================"
R="$(fresh rep personal)"
P="$R/[01] Personal"
mkdir -p "$P/[01] Finance/old/sub" "$R/[99] Archive/[02] Duplicates/dump/a" \
         "$P/[10] Claude Hive/x/y/z" "$P/[08] Claude Conversations/x/y" "$P/[09] Artifacts & Reports/x/y" \
         "$R/[90] System/Apps/a/b/c" "$R/[05] Backups/testhost/2026-10-01_030000/deep" "$R/[05] Backups/icloud-photos/a/b/c" \
         "$P/[05] Media & Chats/Messages Backup/2026/09/x"
: > "$P/[01] Finance/ok.pdf"
: > "$P/[01] Finance/old/sub/deep.pdf"                       # depth 5
: > "$R/[99] Archive/[02] Duplicates/dump/a/in-archive.txt"  # depth 5, Archive
for f in "$P/[10] Claude Hive/x/y/z/h" "$P/[08] Claude Conversations/x/y/t" "$P/[09] Artifacts & Reports/x/y/r" \
         "$R/[90] System/Apps/a/b/c/s" "$R/[05] Backups/testhost/2026-10-01_030000/deep/b" "$R/[05] Backups/icloud-photos/a/b/c/p" \
         "$P/[05] Media & Chats/Messages Backup/2026/09/x/m"; do : > "$f"; done
rep="$(run "$R" personal --report | sed -n '/^Violations in /,$p')"
is "files deeper than 3: the Finance one and the Archive one only" "$(count "$rep" 'Topic\/file')" "2"
is "folders deeper than 2: old, old/sub, dump, dump/a" "$(count "$rep" 'Topic')" "4"
case "$rep" in *in-archive.txt*) ok "an [99] Archive file is listed" ;; *) bad "[99] Archive was skipped" ;; esac
for ex in 'Claude Hive' 'Claude Conversations' 'Artifacts & Reports' '[90] System' 'Backups' 'Messages Backup'; do
  case "$rep" in *"$ex"*) bad "the report lists exempt $ex" ;; *) ok "exempt: $ex" ;; esac
done
echo "-- work Drive: the work role's own Claude folders --"
WR="$(fresh workrep work)"
mkdir -p "$WR/[01] Work/[03] Claude Conversations/a/b" "$WR/[01] Work/[04] Artifacts & Reports/a/b" "$WR/[01] Work/[06] Claude Hive/a/b"
: > "$WR/[01] Work/[03] Claude Conversations/a/b/f"; : > "$WR/[01] Work/[04] Artifacts & Reports/a/b/f"; : > "$WR/[01] Work/[06] Claude Hive/a/b/f"
mkdir -p "$WR/[04] Backups/[01] Git WIP/old/x" "$WR/Google Meet/a/b/c" "$WR/[03] QuickShare/handover/a"
: > "$WR/[04] Backups/[01] Git WIP/old/x/20261020_repo_branches.bundle"; : > "$WR/Google Meet/a/b/c/g"; : > "$WR/[03] QuickShare/handover/a/f"
is "work Drive exemptions (Claude folders, Git WIP, Google Meet, QuickShare) leave nothing to report" "$(count "$(run "$WR" work --report | sed -n '/^Violations in /,$p')" 'Topic\/file')" "0"
echo "-- iCloud: Backups/<host> only when it holds snapshots --"
IR="$T/icloud"; mkdir -p "$IR"; MEDIUM=icloud run "$IR" personal --apply --quiet >/dev/null
mkdir -p "$IR/[05] Backups/Mac/2026-10-01_030000/x/y" "$IR/[05] Backups/Stray/a/b/c" "$IR/Custom Apps/a/b/c" \
         "$IR/[01] Personal/[05] Media & Chats/Messages Backup/2026-10-01/x"
: > "$IR/Custom Apps/a/b/c/f"; : > "$IR/[01] Personal/[05] Media & Chats/Messages Backup/2026-10-01/x/chat.db"
: > "$IR/[05] Backups/Mac/2026-10-01_030000/x/y/f"; : > "$IR/[05] Backups/Stray/a/b/c/f"
rep="$(MEDIUM=icloud run "$IR" personal --report | sed -n '/^Violations in /,$p')"
case "$rep" in *"Mac/2026"*) bad "a snapshot host dir was reported" ;; *) ok "the snapshot host dir is exempt" ;; esac
case "$rep" in *"Custom Apps"*) bad "Custom Apps was reported" ;; *) ok "iCloud's Custom Apps is exempt" ;; esac
case "$rep" in *Stray*) ok "a Backups folder that holds no snapshots is reported" ;; *) bad "Stray was exempted" ;; esac
case "$rep" in *"Messages Backup"*) bad "iCloud's Messages Backup was reported" ;; *) ok "Messages Backup is exempt in iCloud too (personal kind, any medium)" ;; esac
echo "-- a Mac's own exempt folders (sc.filing.exempt) --"
# Installers kept under another name than Custom Apps, and one numbered topic.
mkdir -p "$IR/Installers/a/b/c" "$IR/[03] Reference Docs/[07] Scans/2026/x/y" "$IR/[03] Reference Docs/[08] Other/2026/x/y"
: > "$IR/Installers/a/b/c/f"; : > "$IR/[03] Reference Docs/[07] Scans/2026/x/y/f"; : > "$IR/[03] Reference Docs/[08] Other/2026/x/y/f"
rep="$(MEDIUM=icloud run "$IR" personal --report | sed -n '/^Violations in /,$p')"
case "$rep" in *Installers*) ok "undeclared, a folder of one's own is reported" ;; *) bad "Installers was not reported without the setting" ;; esac
rep="$(SC_FILING_EXEMPT='Installers:Reference Docs/Scans:No Such Folder' MEDIUM=icloud run "$IR" personal --report | sed -n '/^Violations in /,$p')"
case "$rep" in *Installers*) bad "a declared folder was reported" ;; *) ok "declared, it is left alone" ;; esac
case "$rep" in *Scans*) bad "a declared topic was reported" ;; *) ok "a topic is named without its number" ;; esac
case "$rep" in *"[08] Other"*) ok "its neighbour still counts" ;; *) bad "the neighbour was exempted too" ;; esac
echo "-- the machine's own folders, wherever the owner keeps them (owner.nix cloud) --"
# Under other names than the table's "[90] System" and "Custom Apps": spared
# by declaration, since an unfiled folder is one filing would renumber.
mkdir -p "$IR/Machine/SSH/a/b" "$IR/Kit/a/b/c"; : > "$IR/Machine/SSH/a/b/k"; : > "$IR/Kit/a/b/c/f"
rep="$(MEDIUM=icloud run "$IR" personal --report | sed -n '/^Violations in /,$p')"
case "$rep" in *Machine/SSH*) ok "undeclared, such a folder counts like any other" ;; *) bad "Machine was not reported without the declaration" ;; esac
rep="$(SC_ICLOUD_SYSTEM="$IR/Machine" SC_CUSTOM_APPS_DIR="$IR/Kit" MEDIUM=icloud run "$IR" personal --report | sed -n '/^Violations in /,$p')"
case "$rep" in *Machine*) bad "the declared machine area was reported" ;; *) ok "the declared machine area is left alone" ;; esac
case "$rep" in *Kit/*) bad "the declared installers folder was reported" ;; *) ok "and so is the declared installers folder" ;; esac
rep="$(SC_ICLOUD_SYSTEM="$T/elsewhere/System" SC_CUSTOM_APPS_DIR="$T/elsewhere/Apps" MEDIUM=icloud run "$IR" personal --report | sed -n '/^Violations in /,$p')"
case "$rep" in *Machine/SSH*) ok "an area outside this root spares nothing in it" ;; *) bad "a folder was spared for an area that is elsewhere" ;; esac
echo "-- a document package is one file --"
R="$(fresh pkgrep personal)"; P="$R/[01] Personal/[01] Finance"
mkdir -p "$P/Deck.key/Data/x" "$P/talks/Old.key/Data"
: > "$P/Deck.key/Data/x/slide.pdf"; : > "$P/talks/Old.key/Data/slide.pdf"
rep="$(run "$R" personal --report | sed -n '/^Violations in /,$p')"
is "a level-4 .key counts once, as a file, and its insides not at all" "$(count "$rep" 'Topic\/file')" "1"
is "a level-3 .key is a file at Area/Topic/file: no deep folder but talks" "$(count "$rep" 'Topic')" "1"
case "$rep" in *"talks/Old.key"*) ok "the deep package is listed by its own name" ;; *) bad "talks/Old.key not listed" ;; esac

echo
echo "================ 2. flatten / zip boundary ================"
R="$(fresh depth personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P"
mkdir -p "$P/flat20" "$P/flat21" "$P/withsub/inner" "$P/clash"
for i in $(seq 1 20); do printf 'a%s\n' "$i" > "$P/flat20/f$i.txt"; done
for i in $(seq 1 21); do printf 'b%s\n' "$i" > "$P/flat21/g$i.txt"; done
printf 'x\n' > "$P/withsub/top.txt"; printf 'y\n' > "$P/withsub/inner/in.txt"
printf 'topic copy\n' > "$P/same.txt"; printf 'other\n' > "$P/clash/same.txt"
before="$(tree "$R")"
out="$(run "$R" personal --fix-depth)"
is "dry run changes nothing" "$(tree "$R")" "$before"
case "$out" in *"Tidy (planned): flatten 1, zip 3"*) ok "dry run reports flatten 1, zip 3 (20 flat, 21 files, a subfolder, a name clash)" ;; *) bad "dry-run counts: $(printf '%s' "$out" | grep Tidy)" ;; esac
out="$(run "$R" personal --fix-depth --apply)"
hasnt "$P/flat20" "the 20-file folder is gone"
has "$P/f1.txt" "its files sit in the topic"; has "$P/f20.txt" "all twenty"
hasnt "$P/flat21" "the 21-file folder was zipped away"
is "flat21 became one dated zip" "$(cd "$P" && ls ./*_flat21.zip 2>/dev/null | wc -l | tr -d ' ')" "1"
case "$(cd "$P" && ls)" in *_withsub.zip*) ok "a folder with a subfolder is zipped" ;; *) bad "withsub not zipped" ;; esac
case "$(cd "$P" && ls)" in *_clash.zip*) ok "a flatten that would overwrite falls back to a zip" ;; *) bad "clash not zipped" ;; esac
is "the topic's own file was never overwritten" "$(cat "$P/same.txt")" "topic copy"
z="$(cd "$P" && ls ./*_flat21.zip | sed 's#^\./##')"; is "the zip holds all 21 entries" "$(unzip -l "$P/$z" | grep -v __MACOSX | grep -c 'g[0-9]*\.txt')" "21"
man="$(ls "$R/[99] Archive"/_filing-manifest-*.tsv | tail -1)"
# Each zip is preceded by its "aside" line, written before the folder moves (M1).
is "the manifest logs 20 flattens, the emptied folder, 3 set-asides and 3 zips" "$(cut -f2 "$man" | sort | uniq -c | tr -s ' ' | tr '\n' ';')" " 3 aside; 20 flatten; 1 rmdir; 3 zip;"
snap="$(tree "$R" | notmanifest)"; out="$(run "$R" personal --fix-depth --apply)"
is "a second apply is a no-op" "$(tree "$R" | notmanifest)" "$snap"
case "$out" in *"flatten 0, zip 0"*) ok "and says so" ;; *) bad "second apply: $(printf '%s' "$out" | grep Tidy)" ;; esac

echo
echo "================ 3. a zip that does not verify never deletes the folder ================"
R="$(fresh badzip personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/big"
for i in $(seq 1 25); do printf 'row%s\n' "$i" > "$P/big/r$i.txt"; done
cat > "$T/short-ditto" <<'EOF'
#!/bin/bash
# A ditto that loses one file: the archive is valid but incomplete.
src="${@: -2:1}"; dst="${@: -1}"; tmp="$(dirname "$dst")/.fake.$$"
mkdir -p "$tmp"; cp -R "$src" "$tmp/"
mv "$tmp/$(basename "$src")/r7.txt" "$tmp/lost-r7.txt"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$tmp/$(basename "$src")" "$dst"
EOF
chmod +x "$T/short-ditto"
out="$(FILING_DITTO="$T/short-ditto" run "$R" personal --fix-depth --apply)"
has "$P/big/r7.txt" "the folder and its file are still there"
is "no zip and no partial left behind" "$(find "$P" \( -name '*.zip' -o -name '*.partial' \) | wc -l | tr -d ' ')" "0"
case "$out" in *"did not verify"*) ok "reported as unverified" ;; *) bad "no unverified note: $out" ;; esac
mv "$P/.fake."* "$T/" 2>/dev/null
run "$R" personal --fix-depth --apply >/dev/null
hasnt "$P/big" "with the real ditto the same folder zips"
echo "-- the size cap --"
R="$(fresh cap personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/huge/sub"
head -c 2000 /dev/zero > "$P/huge/sub/blob"
out="$(FILING_ZIP_CAP_BYTES=1000 run "$R" personal --fix-depth --apply)"
has "$P/huge/sub/blob" "a folder over the cap is left"
case "$out" in *"zip cap"*) ok "and reported" ;; *) bad "no cap note" ;; esac

echo
echo "================ 4. renames ================"
R="$(fresh names personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P"
nb=$'\xe2\x80\xaf'
for n in "Screenshot 2026-10-21 at 3.18.50${nb}PM.png" "Screenshot 2026-10-21 at 09.05.01.png" "Screen Recording 2026-10-02 at 11.00.00.mov" \
         "PHOTO-2024-05-03-14-22-10.jpg" "IMG_1234.HEIC" "2026-09-30 - Board notes.pdf" "2026-08-18 FY27 Tracker.xlsx" \
         "Report (1).pdf" "Copy of Budget.xlsx" "Ordinary name.txt" "Notes (2024).txt" "20260101_Done.txt" \
         "2025-04-01 to 2026-03-31 - Tax Report.xlsx"; do : > "$P/$n"; done
touch -t 202503140900 "$P/IMG_1234.HEIC"
before="$(tree "$R")"; run "$R" personal --names >/dev/null
is "dry run renames nothing" "$(tree "$R")" "$before"
run "$R" personal --names --apply >/dev/null
for n in 20261021_Screenshot_151850.png 20261021_Screenshot_090501.png "20261002_Screen Recording_110000.mov" 20240503_Photo_142210.jpg \
         20250314_IMG_1234.HEIC "20260930_Board notes.pdf" "20260818_FY27 Tracker.xlsx" "Ordinary name.txt" "Notes (2024).txt" 20260101_Done.txt; do
  has "$P/$n" "-> $n"
done
# Not dated, so not renamed: a name alone does not prove a copy (dedupe does).
has "$P/2025-04-01 to 2026-03-31 - Tax Report.xlsx" "a date RANGE is a period, not a date: left alone (seen on the real iCloud root)"
has "$P/Report (1).pdf" "' (1)' is left alone"; has "$P/Copy of Budget.xlsx" "'Copy of' is left alone"
snap="$(tree "$R" | notmanifest)"; run "$R" personal --names --apply >/dev/null
is "a second rename pass is a no-op" "$(tree "$R" | notmanifest)" "$snap"
echo "-- a taken target is a skip, never an overwrite --"
: > "$P/20260102_Taken.txt"; printf 'mine\n' > "$P/2026-01-02 - Taken.txt"
out="$(run "$R" personal --names --apply)"
is "both survive" "$(cat "$P/2026-01-02 - Taken.txt")" "mine"; has "$P/20260102_Taken.txt" "the existing name is kept"
case "$out" in *"never overwritten"*) ok "reported" ;; *) bad "no skip note" ;; esac

echo
echo "================ 5. dedupe keeps the non-Archive, shortest path ================"
R="$(fresh dup personal)"; P="$R/[01] Personal"; mkdir -p "$P/[01] Finance" "$P/[02] Career" "$R/[99] Archive/[02] Duplicates"
printf 'same bytes\n' > "$P/[01] Finance/a-long-file-name.txt"
printf 'same bytes\n' > "$P/[02] Career/b.txt"
printf 'same bytes\n' > "$R/[99] Archive/[02] Duplicates/c.txt"
printf 'different\n'  > "$P/[02] Career/d.txt"
printf 'same size!\n' > "$P/[02] Career/e.txt"            # same size as "same bytes\n", other bytes
before="$(tree "$R")"; run "$R" personal --dedupe >/dev/null
is "dry run removes nothing" "$(tree "$R")" "$before"
run "$R" personal --dedupe --apply >/dev/null
has "$P/[02] Career/b.txt" "the shortest non-Archive path is kept"
hasnt "$P/[01] Finance/a-long-file-name.txt" "the longer copy is removed"
hasnt "$R/[99] Archive/[02] Duplicates/c.txt" "the Archive copy is removed"
has "$P/[02] Career/d.txt" "a different file is untouched"; has "$P/[02] Career/e.txt" "same size, other bytes: untouched"
man="$(ls "$R/[99] Archive"/_filing-manifest-*.tsv | tail -1)"
is "the manifest names the keeper" "$(grep -c 'dedupe.*b.txt$' "$man")" "2"
snap="$(tree "$R" | notmanifest)"; run "$R" personal --dedupe --apply >/dev/null
is "a second dedupe is a no-op" "$(tree "$R" | notmanifest)" "$snap"

echo
echo "================ 6. --tidy together, and exempt trees stay untouched ================"
R="$(fresh all personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/proj" "$R/[01] Personal/[10] Claude Hive/x/y/z"
printf 'k\n' > "$P/proj/Copy of k.txt"; printf 'k\n' > "$P/k.txt"
printf 'hive\n' > "$R/[01] Personal/[10] Claude Hive/x/y/z/2026-10-01 - h.txt"
run "$R" personal --tidy --apply >/dev/null
hasnt "$P/proj" "the project folder was flattened"
is "the copy was deduplicated to the topic's own file" "$(ls "$P")" "k.txt"
has "$R/[01] Personal/[10] Claude Hive/x/y/z/2026-10-01 - h.txt" "the hive is not renamed"
snap="$(tree "$R" | notmanifest)"; run "$R" personal --tidy --apply >/dev/null
is "a second --tidy --apply is a no-op" "$(tree "$R" | notmanifest)" "$snap"
case "$(run "$R" personal --apply --quiet)" in *Tidy*) bad "the switch's own run tidies" ;; *) ok "a plain --apply --quiet never tidies" ;; esac

echo
echo "================ 7. the review's guards: packages, Google files, captures ================"
R="$(fresh guards personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/Letter.rtfd" "$P/gdocs" "$P/finder" "$R/[01] Personal/[05] Media & Chats/Screenshots" \
  "$P/.claude/state" "$P/talks/Old.key/Data"
printf 'r\n' > "$P/Letter.rtfd/TXT.rtf"
printf '{}\n' > "$P/gdocs/Plan.gsheet"; printf 'x\n' > "$P/gdocs/notes.txt"; mkdir -p "$P/gdocs/sub"; printf 'y\n' > "$P/gdocs/sub/z.txt"
printf 'f\n' > "$P/finder/only.txt"; printf 'ds\n' > "$P/finder/.DS_Store"
for i in $(seq 1 25); do : > "$R/[01] Personal/[05] Media & Chats/Screenshots/s$i.png"; done
mkdir -p "$P/Deck.key/Data"; printf "d\n" > "$P/Deck.key/Data/Screenshot 2026-10-21 at 09.05.01.png"
printf 's\n' > "$P/.claude/state/s.json"; printf 'k\n' > "$P/talks/Old.key/Data/k.bin"; printf 'n\n' > "$P/talks/notes.txt"
# The capture folder is exempt because SC_CAPTURES_DIR (paths.env) names it.
out="$(SC_CAPTURES_DIR="$R/[01] Personal/[05] Media & Chats/Screenshots" run "$R" personal --tidy --apply)"
hasnt "$P/TXT.rtf" "a .rtfd package is never flattened into its topic"
has "$P/Letter.rtfd/TXT.rtf" "a package at Area/Topic is a file: left exactly where it is"
is "and is not zipped" "$(find "$P" -maxdepth 1 -name '*Letter.rtfd.zip' | wc -l | tr -d ' ')" "0"
has "$P/.claude/state/s.json" "a hidden folder in a Topic is left (a tool's state)"
case "$out" in *"hidden folder"*) ok "and reported" ;; *) bad "no hidden-folder note" ;; esac
z="$(find "$P" -maxdepth 1 -name '*_talks.zip' | head -n 1)"
is "a folder holding a package is zipped with the package inside" "$(unzip -l "$z" 2>/dev/null | grep -c 'talks/Old.key/Data/k.bin')" "1"
has "$P/gdocs/Plan.gsheet" "a folder with a Google Sheets pointer is not zipped away"
hasnt "$P/finder" "a folder holding only a file and Finder's .DS_Store is flattened"
has "$P/only.txt" "and its file sits in the topic"
is "the capture folder is untouched" "$(ls "$R/[01] Personal/[05] Media & Chats/Screenshots" | wc -l | tr -d ' ')" "25"
has "$P/Deck.key/Data/Screenshot 2026-10-21 at 09.05.01.png" "nothing inside a .key package is moved or renamed"
echo "-- the filing system's own records are never deduplicated or renamed --"
R="$(fresh records personal)"
cp "$R/_Filing System README.md" "$R/[99] Archive/_Filing System README (replaced 2026-10-01).md"
run "$R" personal --tidy --apply >/dev/null
has "$R/[99] Archive/_Filing System README (replaced 2026-10-01).md" "a replaced README identical to the current one is kept"

echo
echo "================ 8. the 2026-10-22 review: nothing is lost ================"
echo "-- a same-size rewrite during the zip keeps the folder --"
R="$(fresh rewrite personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/live/sub"
printf 'OLD-CONTENT\n' > "$P/live/sub/doc.txt"; printf 'other\n' > "$P/live/keep.txt"
cat > "$T/rewrite-ditto" <<'EOS'
#!/bin/bash
# Zips, then the owner saves the same number of bytes: only mtime/ctime differ.
/usr/bin/ditto "$@"; rc=$?
src="${@: -2:1}"; sleep 1; printf 'NEW-CONTENT\n' > "$src/sub/doc.txt"
exit $rc
EOS
chmod +x "$T/rewrite-ditto"
out="$(FILING_DITTO="$T/rewrite-ditto" run "$R" personal --fix-depth --apply)"
is "the folder keeps the new bytes" "$(cat "$P/live/sub/doc.txt")" "NEW-CONTENT"
is "and no zip of the old ones is left" "$(find "$P" -maxdepth 1 -name '*.zip' | wc -l | tr -d ' ')" "0"
case "$out" in *"folder kept"*) ok "reported" ;; *) bad "no keep note: $out" ;; esac
echo "-- a folder changed within the settle window is left --"
R="$(fresh busy personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/today/sub"; : > "$P/today/sub/a.txt"
out="$(FILING_TIDY_SETTLE_MIN=1440 run "$R" personal --fix-depth --apply)"
has "$P/today/sub/a.txt" "a folder written today is not zipped"
case "$out" in *"in use"*) ok "and reported as in use" ;; *) bad "no in-use note" ;; esac
echo "-- the filed copy is kept over a loose one --"
R="$(fresh rank personal)"; mkdir -p "$R/[01] Personal/[02] Career" "$R/[04] QuickShare"
printf 'cv bytes\n' > "$R/[01] Personal/[02] Career/cv-final.pdf"; printf 'cv bytes\n' > "$R/cv.pdf"
printf 'cv bytes\n' > "$R/[04] QuickShare/cv.pdf"
run "$R" personal --dedupe --apply >/dev/null
has "$R/[01] Personal/[02] Career/cv-final.pdf" "the copy filed in a Topic is kept"
hasnt "$R/cv.pdf" "the loose root copy goes, although its path is shorter"
has "$R/[04] QuickShare/cv.pdf" "a QuickShare copy is never touched (an inbox, exempt)"
echo "-- packages, git trees and anything below filing depth --"
R="$(fresh units personal)"; P="$R/[01] Personal/[01] Finance"; G="$R/[02] Work/[01] repo"
mkdir -p "$P/Notes.textbundle" "$P/Song.logicx/Audio" "$G/.git" "$G/src" "$P/held/sub"
printf 'n\n' > "$P/Notes.textbundle/text.md"; printf 'kick\n' > "$P/Song.logicx/Audio/kick.wav"; printf 'kick\n' > "$P/kick.wav"
printf 'mit\n' > "$G/LICENSE.txt"; printf 'mit\n' > "$P/LICENSE.txt"; : > "$G/2026-01-02 - notes.txt"
printf 'blob\n' > "$P/held/sub/blob.txt"; printf 'blob\n' > "$P/blob.txt"
FILING_ZIP_CAP_BYTES=1 run "$R" personal --tidy --apply >/dev/null
has "$P/Notes.textbundle/text.md" "a .textbundle is a package: never flattened"
has "$P/Song.logicx/Audio/kick.wav" "a file inside a Logic project is never deduplicated"
has "$G/LICENSE.txt" "a file in a git working tree is never deduplicated"
has "$P/LICENSE.txt" "nor counted as the twin that makes another copy go"
has "$G/2026-01-02 - notes.txt" "or renamed"
has "$P/held/sub/blob.txt" "a file below filing depth (in a folder the zip cap left) is never deduplicated"
echo "-- an unreadable subfolder never verifies --"
R="$(fresh perms personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/locked/a" "$P/locked/b"
printf '1\n' > "$P/locked/a/1.txt"; printf '2\n' > "$P/locked/b/2.txt"; chmod 000 "$P/locked/b"
out="$(run "$R" personal --fix-depth --apply)"; chmod 755 "$P/locked/b"
has "$P/locked/b/2.txt" "the folder is kept whole"
is "and nothing was zipped" "$(find "$P" -maxdepth 1 -name '*.zip' | wc -l | tr -d ' ')" "0"
echo "-- the personal Drive's mirrored areas are left to the mirror --"
R="$T/pdrive"; mkdir -p "$R"; MEDIUM=drive run "$R" personal --apply --quiet >/dev/null
mkdir -p "$R/[01] Personal/[01] Finance/old/sub"; : > "$R/[01] Personal/[01] Finance/old/sub/x.txt"
MEDIUM=drive run "$R" personal --tidy --apply >/dev/null
has "$R/[01] Personal/[01] Finance/old/sub/x.txt" "icloud-drive-mirror's copy is not tidied (the iCloud source is)"
echo "-- short of disk space, nothing is fetched or zipped --"
R="$(fresh space personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/big/sub"; : > "$P/big/sub/a.txt"
out="$(FILING_FREE_MARGIN_BYTES=$((1 << 60)) run "$R" personal --fix-depth --apply)"
has "$P/big/sub/a.txt" "the folder is left"
case "$out" in *"needs "*" MiB free"*) ok "and the shortfall reported" ;; *) bad "no space note" ;; esac
echo "-- a tool's cache is zipped as a unit, never flattened into a Topic --"
R="$(fresh pycache personal)"; P="$R/[01] Personal/[11] Resume"; mkdir -p "$P/__pycache__"; : > "$P/__pycache__/cv.cpython-312.pyc"
case "$(run "$R" personal --fix-depth)" in *"flatten 0, zip 1"*) ok "__pycache__ (seen in the real iCloud Resume topic) plans a zip" ;; *) bad "__pycache__ would be flattened" ;; esac
echo "-- the dry run plans what the apply will do --"
R="$(fresh claims personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/one" "$P/two"
printf '1\n' > "$P/one/same.txt"; printf '2\n' > "$P/two/same.txt"
case "$(run "$R" personal --fix-depth)" in *"flatten 1, zip 1"*) ok "two folders holding one name plan one flatten and one zip" ;; *) bad "the plan double-claimed a name" ;; esac
case "$(run "$R" personal --fix-depth --apply)" in *"flatten 1, zip 1"*) ok "which is what the apply does" ;; *) bad "apply differs from the plan" ;; esac

echo
echo "================ 9. two applying runs at once (PR #217 review, H1) ================"
# mkrace <root>: four folders that zip (1500 files over two subfolders plus a
# 2 MB blob, so each ditto runs long enough to overlap) and two that flatten.
mkrace() {
  local P="$1/[01] Personal/[01] Finance" n i
  for n in alpha beta gamma delta; do
    mkdir -p "$P/$n/sub1" "$P/$n/sub2"
    i=0; while [ "$i" -lt 1500 ]; do printf '%s %s\n' "$n" "$i" > "$P/$n/sub$((i % 2 + 1))/f$i.txt"; i=$((i + 1)); done
    head -c 2000000 /dev/urandom > "$P/$n/blob.bin"
  done
  for n in small1 small2; do mkdir -p "$P/$n"; printf '%s\n' "$n" > "$P/$n/$n.txt"; done
}
# check_race <root> <label>: no folder lost -- each big one is whole, or a zip
# that passes unzip -t and holds all 1501 files replaced it -- and no
# temporary or set-aside folder is left behind.
check_race() {
  local P="$1/[01] Personal/[01] Finance" n z
  for n in alpha beta gamma delta; do
    if [ -d "$P/$n" ]; then
      is "$2: $n kept whole" "$(find "$P/$n" -type f | wc -l | tr -d ' ')" "1501"
      continue
    fi
    z="$(find "$P" -maxdepth 1 -name "*_$n.zip" | head -n 1)"
    if [ -n "$z" ] && unzip -tqq "$z" >/dev/null 2>&1; then ok "$2: $n was replaced by a zip that passes unzip -t"
    else bad "$2: $n is gone and no zip that tests clean replaced it"; fi
    is "$2: $n's zip holds every file" "$(unzip -Z1 "$z" 2>/dev/null | grep -v '^__MACOSX/' | grep -vc '/$')" "1501"
  done
  for n in small1 small2; do
    if [ -f "$P/$n/$n.txt" ] || [ -f "$P/$n.txt" ]; then ok "$2: $n's file is still there"; else bad "$2: $n's file was lost"; fi
  done
  is "$2: no temporary or set-aside folder is left" "$(find "$P" -maxdepth 1 -name '.*filing-*' | wc -l | tr -d ' ')" "0"
}
echo "-- the lock: the second run says so and changes nothing --"
R="$(fresh race personal)"; mkrace "$R"
run "$R" personal --tidy --apply > "$T/race-a1" 2>&1 & p1=$!
run "$R" personal --tidy --apply > "$T/race-a2" 2>&1 & p2=$!
wait "$p1" "$p2"
is "exactly one run applied" "$(cat "$T/race-a1" "$T/race-a2" | grep -c 'Tidy (done)')" "1"
is "and the other skipped, naming the lock holder" "$(cat "$T/race-a1" "$T/race-a2" | grep -c 'another run (pid [0-9]*) is applying to')" "1"
check_race "$R" "locked"
is "the lock is released at the end" "$(find "$T/state" -name '*.lock' | wc -l | tr -d ' ')" "0"
echo "-- no lock at all (two state dirs): unique temporary paths still lose nothing --"
R="$(fresh race2 personal)"; mkrace "$R"
STATE="$T/state-b1" run "$R" personal --tidy --apply > "$T/race-b1" 2>&1 & p1=$!
STATE="$T/state-b2" run "$R" personal --tidy --apply > "$T/race-b2" 2>&1 & p2=$!
wait "$p1" "$p2"
check_race "$R" "unlocked"
echo "-- a held lock whose owner is alive is respected; a dead owner's is reclaimed --"
R="$(fresh heldlock personal)"
slug="$(cd "$R" && pwd -P | tr -c 'A-Za-z0-9' '-' | sed 's/--*/-/g; s/^-//; s/-$//')"
sleep 30 & live=$!
ln -s "$live" "$T/state/$slug.lock"
case "$(run "$R" personal --apply --quiet)" in *"another run (pid $live)"*) ok "a live owner's lock makes the run skip" ;; *) bad "the live lock was ignored" ;; esac
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
out="$(run "$R" personal --apply)"
case "$out" in *"reclaiming a stale lock"*) ok "a dead owner's lock is reclaimed" ;; *) bad "the stale lock was not reclaimed: $out" ;; esac
hasnt "$T/state/$slug.lock" "and released"

echo
echo "================ 10. a run killed mid-zip (PR #217 review, M1) ================"
mkbig() {   # mkbig <topic> <name> <files>: a folder with a subfolder, so it zips
  local d="$1/$2" i=0
  mkdir -p "$d/a" "$d/b"
  while [ "$i" -lt "$3" ]; do printf '%s\n' "$i" > "$d/$([ $((i % 2)) -eq 0 ] && echo a || echo b)/f$i.txt"; i=$((i + 1)); done
}
digest() { (cd "$1" && find . -type f -exec cksum {} + | sort | cksum); }
alive() { kill -0 "$1" 2>/dev/null; }
waitfor() { local i=0; while [ ! -s "$1" ] && [ "$i" -lt 400 ]; do sleep 0.05; i=$((i + 1)); done; [ -s "$1" ]; }
gone_within() { local i=0; while alive "$1" && [ "$i" -lt 40 ]; do sleep 0.05; i=$((i + 1)); done; ! alive "$1"; }
deadpid() { sleep 0 & local p=$!; wait "$p"; printf '%s' "$p"; }
# mkmarker <folder> <zip>: the marker a run writes into a set-aside folder --
# the zip's name and inode, then the folder's pre-zip fingerprint.
mkmarker() {
  bash -c '. "$1/lib/proc.sh"; . "$1/lib/fs.sh"; . "$1/lib/filing.sh"; APPLY=0; . "$1/lib/filing-tidy.sh"
    _tidy_folder_stats "$2"; { printf "%s\t%s\n" "${3##*/}" "$(/usr/bin/stat -f %i "$3")"; cat "$FS_SIG_FILE"; } > "$2/.filing-zipped-as"; tidy_cleanup' _ "$W/scripts" "$1" "$2"
}
# killon <topic> <folder> <signal>: signal the run whose set-aside folder
# appears (its pid is in the name), polling every 5 ms; prints that pid.
killon() {
  /usr/bin/perl -e 'my ($dir, $name, $sig) = @ARGV;
    for (1 .. 6000) { opendir(my $d, $dir) or exit 1;
      my @a = grep { /^\Q.$name.filing-zipped-\E\d+$/ } readdir($d); closedir $d;
      if (@a) { my ($pid) = $a[0] =~ /(\d+)$/; kill $sig, $pid; print "$pid\n"; exit 0 }
      select(undef, undef, undef, 0.005) } exit 1' "$1" "$2" "$3"
}
# A ditto that records itself, its tether and the filing run, writes a real
# archive and then stalls, so the signal lands while the run is "zipping".
cat > "$T/stall-ditto" <<'EOS'
#!/bin/bash
echo "$$ $PPID $(ps -o ppid= -p "$PPID" | tr -d ' ')" > "$STALL_PIDS"
/usr/bin/ditto "$@"
sleep 60
EOS
chmod +x "$T/stall-ditto"
echo "-- SIGTERM while ditto runs: ditto dies with the run, the folder is untouched --"
R="$(fresh killterm personal)"; P="$R/[01] Personal/[01] Finance"; mkbig "$P" proj 300; before="$(digest "$P/proj")"
STALL_PIDS="$T/pids-term" FILING_DITTO="$T/stall-ditto" run "$R" personal --fix-depth --apply > "$T/out-term" 2>&1 & job=$!
if waitfor "$T/pids-term"; then
  read -r dpid _ rpid < "$T/pids-term"; kill -TERM "$rpid"; wait "$job"
  if gone_within "$dpid"; then ok "ditto ended with the run"; else bad "ditto $dpid outlived the run"; kill -9 "$dpid" 2>/dev/null; fi
else bad "the stalled ditto never started"; wait "$job"; fi
is "the folder is untouched" "$(digest "$P/proj")" "$before"
is "no partial zip or set-aside folder is left" "$(find "$P" -maxdepth 1 -name '.*filing-*' | wc -l | tr -d ' ')" "0"
case "$(cat "$T/out-term")" in *interrupted*) ok "the run says it was interrupted" ;; *) bad "no interrupted note: $(cat "$T/out-term")" ;; esac
is "its lock is released" "$(find "$T/state" -name '*.lock' | wc -l | tr -d ' ')" "0"
echo "-- SIGKILL while ditto runs: the tether still ends ditto, the next run clears the partial --"
R="$(fresh killnine personal)"; P="$R/[01] Personal/[01] Finance"; mkbig "$P" proj 300; before="$(digest "$P/proj")"
STALL_PIDS="$T/pids-kill" FILING_DITTO="$T/stall-ditto" run "$R" personal --fix-depth --apply > /dev/null 2>&1 & job=$!
if waitfor "$T/pids-kill"; then
  read -r dpid _ rpid < "$T/pids-kill"; kill -KILL "$rpid"; wait "$job" 2>/dev/null
  if gone_within "$dpid"; then ok "ditto ended within two seconds of the run's SIGKILL"; else bad "ditto $dpid outlived a SIGKILLed run"; kill -9 "$dpid" 2>/dev/null; fi
else bad "the stalled ditto never started"; wait "$job"; fi
is "the folder is untouched" "$(digest "$P/proj")" "$before"
is "the killed run's partial zip is left (nothing could clean up)" "$(find "$P" -maxdepth 1 -name '.filing-zip-*' | wc -l | tr -d ' ')" "1"
out="$(run "$R" personal --apply --quiet)"
case "$out" in *"partial zip"*) ok "the next applying run removes it and says so" ;; *) bad "no partial-zip line: $out" ;; esac
is "and nothing hidden is left" "$(find "$P" -maxdepth 1 -name '.*filing-*' | wc -l | tr -d ' ')" "0"
echo "-- SIGKILL after the folder was set aside: hidden until the next run puts it back --"
R="$(fresh killaside personal)"; P="$R/[01] Personal/[01] Finance"; mkbig "$P" proj 6000; before="$(digest "$P/proj")"
run "$R" personal --fix-depth --apply > /dev/null 2>&1 & job=$!
killed="$(killon "$P" proj KILL)"; wait "$job" 2>/dev/null
if [ -n "$killed" ]; then
  hasnt "$P/proj" "killed after the set-aside, the folder is not under its name"
  out="$(run "$R" personal --apply --quiet)"
  case "$out" in *"restore "*"filing-zipped-$killed"*) ok "the next run restores it, naming the dead pid" ;; *) bad "no restore line: $out" ;; esac
  is "the folder is back intact" "$(digest "$P/proj")" "$before"
  is "nothing hidden is left" "$(find "$P" -maxdepth 1 -name '.*filing-*' | wc -l | tr -d ' ')" "0"
  m="$(ls "$R/[99] Archive"/_filing-manifest-*-interrupted.tsv 2>/dev/null | head -n 1)"
  if [ -n "$m" ] && grep -q "	aside	" "$m"; then ok "the killed run's manifest, with its set-aside line written BEFORE the rename, is published"
  else bad "no interrupted manifest with an aside line"; fi
else bad "the set-aside folder never appeared (the watcher missed it)"; fi
echo "-- SIGTERM after the folder was set aside: the trap puts it back at once --"
R="$(fresh termaside personal)"; P="$R/[01] Personal/[01] Finance"; mkbig "$P" proj 6000; before="$(digest "$P/proj")"
run "$R" personal --fix-depth --apply > "$T/out-termaside" 2>&1 & job=$!
killed="$(killon "$P" proj TERM)"; wait "$job" 2>/dev/null
if [ -n "$killed" ]; then
  is "the folder is back under its name, intact" "$(digest "$P/proj" 2>/dev/null)" "$before"
  is "no zip, partial or set-aside folder is left" "$(find "$P" -maxdepth 1 \( -name '.*filing-*' -o -name '*.zip' \) | wc -l | tr -d ' ')" "0"
  m="$(ls "$R/[99] Archive"/_filing-manifest-*.tsv 2>/dev/null | tail -n 1)"
  if [ -n "$m" ] && grep -q "	restore	" "$m"; then ok "the manifest records the set-aside and the restore"; else bad "no restore line in the manifest"; fi
else bad "the set-aside folder never appeared (the watcher missed it)"; fi
echo "-- leftovers: a live owner's are left alone; a finished zip lets the removal complete --"
R="$(fresh leftovers personal)"; P="$R/[01] Personal/[01] Finance"
sleep 30 & live=$!
mkdir -p "$P/.live.filing-zipped-$live"; : > "$P/.live.filing-zipped-$live/x.txt"
dp="$(deadpid)"
mkdir -p "$T/src/done/sub"; printf 'd\n' > "$T/src/done/sub/d.txt"; cp -R "$T/src/done" "$P/.done.filing-removing-$dp"; sleep 1
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$T/src/done" "$P/20250101_done.zip"
mkmarker "$P/.done.filing-removing-$dp" "$P/20250101_done.zip"
mkdir -p "$P/.lost.filing-removing-$dp"; printf '20250101_lost.zip\n' > "$P/.lost.filing-removing-$dp/.filing-zipped-as"
out="$(run "$R" personal --tidy)"
has "$P/.done.filing-removing-$dp" "a dry run finishes nothing"
case "$out" in *"[dry] finish"*) ok "but says what it would finish" ;; *) bad "no dry finish line" ;; esac
out="$(run "$R" personal --apply --quiet)"
has "$P/.live.filing-zipped-$live/x.txt" "a set-aside folder whose run is alive is never touched"
hasnt "$P/.done.filing-removing-$dp" "an interrupted removal whose zip tests clean is finished"
has "$P/20250101_done.zip" "and the zip stays"
has "$P/.lost.filing-removing-$dp" "one whose zip is missing is left"
case "$out" in *"is missing; left for a human"*) ok "and reported for a human" ;; *) bad "no missing-zip warning" ;; esac
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
echo "-- the undo reads the state from the disk, whatever a variable says (a signal between a step and its bookkeeping) --"
# undo_at <state>: lay out the files of one state by hand, with the
# bookkeeping a step BEHIND, call tidy_abort as the signal trap would, and
# print what is left: folder (whole or not), zip, set-aside, removing.
undo_at() {
  local U="$T/undo-$1" t; rm -rf "$U"; mkdir -p "$U/topic"; t="$U/topic"
  mkdir -p "$T/usrc/proj/sub"; printf 'u\n' > "$T/usrc/proj/sub/u.txt"
  /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$T/usrc/proj" "$t/20250101_proj.zip"
  case "$1" in
    aside)    cp -R "$T/usrc/proj" "$t/.proj.filing-zipped-777" ;;
    removing) cp -R "$T/usrc/proj" "$t/.proj.filing-removing-777" ;;
    removed)  ;;
    aside-srcdir) cp -R "$T/usrc/proj" "$t/.proj.filing-zipped-777"; mkdir -p "$t/proj" ;;
  esac
  ROOT="$U" bash -c '. "$1/lib/proc.sh"; . "$1/lib/fs.sh"; . "$1/lib/filing.sh"; APPLY=1; . "$1/lib/filing-tidy.sh"
    act() { :; }; record() { :; }; t="$2/topic"
    TIDY_REL="topic/proj"; TIDY_SRC="$t/proj"; TIDY_TARGET="$t/20250101_proj.zip"
    TIDY_ASIDE="$t/.proj.filing-zipped-777"; TIDY_REMOVING="$t/.proj.filing-removing-777"
    TIDY_INO="$(/usr/bin/stat -f %i "$TIDY_TARGET")"; TIDY_PARTDIR=""
    tidy_abort' _ "$W/scripts" "$U"
  printf 'folder=%s zip=%s aside=%s removing=%s' \
    "$([ -f "$t/proj/sub/u.txt" ] && echo whole || echo none)" "$([ -f "$t/20250101_proj.zip" ] && echo yes || echo no)" \
    "$([ -e "$t/.proj.filing-zipped-777" ] && echo yes || echo no)" "$([ -e "$t/.proj.filing-removing-777" ] && echo yes || echo no)"
}
is "set aside with this run's zip placed: the zip goes, the folder comes back" "$(undo_at aside)" "folder=whole zip=no aside=no removing=no"
is "renamed for removal: the verified zip and the folder are both kept for the next run" "$(undo_at removing)" "folder=none zip=yes aside=no removing=yes"
is "removed after its zip was verified: the zip, now the one copy, is kept" "$(undo_at removed)" "folder=none zip=yes aside=no removing=no"
is "an empty folder recreated at its name: the set-aside folder is NOT moved inside it (L4)" "$(undo_at aside-srcdir)" "folder=none zip=no aside=yes removing=no"

echo
echo "================ 11. packages move as one unit or not at all (PR #217 review, M2) ================"
R="$(fresh pkgs personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P"
# The review's four, plus one only the system knows (.scptd), one known only by
# its Contents/Info.plist, an upper-case extension, and a plain dotted folder.
mkdir -p "$P/Diagram.graffle" "$P/Map.mindnode" "$P/Model.mlpackage/Data" "$P/big.iso.download" \
         "$P/Tool.scptd/Resources" "$P/Thing.custom/Contents" "$P/Shout.GRAFFLE" "$P/notes.v2"
printf 'p\n' > "$P/Diagram.graffle/data.plist"; printf 'i\n' > "$P/Diagram.graffle/image1.png"; printf 'j\n' > "$P/Diagram.graffle/preview.jpeg"
printf 'c\n' > "$P/Map.mindnode/contents.xml"; printf 'm\n' > "$P/Model.mlpackage/Manifest.json"; printf 'w\n' > "$P/Model.mlpackage/Data/w.bin"
printf 'iso\n' > "$P/big.iso.download/big.iso"; printf 'pl\n' > "$P/big.iso.download/Info.plist"
printf 's\n' > "$P/Tool.scptd/Resources/main.scpt"; printf 'x\n' > "$P/Thing.custom/Contents/Info.plist"
printf 'g\n' > "$P/Shout.GRAFFLE/data.plist"; printf 'n1\n' > "$P/notes.v2/one.txt"; printf 'n2\n' > "$P/notes.v2/two.txt"
# A Topic that IS a package: its level-3 folder is the package's insides.
B="$R/[01] Personal/Board.graffle"; mkdir -p "$B/sub/deeper"; printf 'b\n' > "$B/sub/deeper/b.txt"
printf 'dup\n' > "$B/2026-01-01 - inside.txt"; printf 'dup\n' > "$P/dup.txt"
before="$(tree "$R")"; out="$(run "$R" personal --tidy)"
is "the dry run changes nothing" "$(tree "$R")" "$before"
run "$R" personal --tidy --apply >/dev/null
for k in Diagram.graffle/data.plist Map.mindnode/contents.xml Model.mlpackage/Data/w.bin big.iso.download/big.iso \
         Tool.scptd/Resources/main.scpt Thing.custom/Contents/Info.plist Shout.GRAFFLE/data.plist; do
  has "$P/$k" "a package stays whole at Area/Topic: $k"
done
for k in data.plist contents.xml Manifest.json Info.plist big.iso main.scpt; do hasnt "$P/$k" "nothing was flattened out of a package: $k"; done
is "no package was zipped" "$(find "$P" -maxdepth 1 -name '*.zip' ! -name '*notes.v2.zip' | wc -l | tr -d ' ')" "0"
hasnt "$P/notes.v2" "a dotted folder the system calls a plain folder is not left as it is"
is "but zipped whole, never flattened" "$(find "$P" -maxdepth 1 -name '*_notes.v2.zip' | wc -l | tr -d ' ')$(find "$P" -maxdepth 1 -name one.txt | wc -l | tr -d " ")" "10"
has "$B/sub/deeper/b.txt" "nothing is flattened or zipped INTO a package that is a Topic"
is "and no zip appeared inside it" "$(find "$B" -name '*.zip' | wc -l | tr -d ' ')" "0"
has "$B/2026-01-01 - inside.txt" "a file inside a package is never renamed or taken as a duplicate"
has "$P/dup.txt" "and does not make its twin outside go"

echo
echo "================ 12. nothing is read or downloaded but what --apply proves (PR #217 review, M3) ================"
# A sparse file (a size, no allocated blocks) is what has_local_bytes calls a
# stub: the scratch stand-in for an online-only cloud file.
R="$(fresh nofetch personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/cloudy/sub" "$P/local/sub"
dd if=/dev/zero of="$P/cloudy/sub/online-only.bin" bs=1 count=0 seek=1000000 2>/dev/null
printf 'here\n' > "$P/cloudy/here.txt"; printf 'l\n' > "$P/local/sub/l.txt"
printf 'AAAA\n' > "$P/same-size-1.txt"; printf 'BBBB\n' > "$P/same-size-2.txt"
dd if=/dev/zero of="$P/stub-a.bin" bs=1 count=0 seek=4096 2>/dev/null; dd if=/dev/zero of="$P/stub-b.bin" bs=1 count=0 seek=4096 2>/dev/null
cat > "$T/policy-ditto" <<'EOS'
#!/bin/bash
# Records whether the run re-executed itself without materialisation, and the
# policy this process actually runs under (iopolicysys GET: 1 = off).
/usr/bin/perl -e 'my $b = pack("iii", 0, 3, 0); syscall(322, 1, $b); print "env=$ENV{_FILING_NO_MATERIALIZE} policy=", (unpack("iii", $b))[2], "\n"' > "$POLICY_OUT"
exec /usr/bin/ditto "$@"
EOS
chmod +x "$T/policy-ditto"
before="$(tree "$R")"; out="$(run "$R" personal --tidy)"
is "the dry run changes nothing" "$(tree "$R")" "$before"
case "$out" in *"dedupe?  [01] Personal/[01] Finance/same-size-"*"same size as"*) ok "it plans same-size files as candidates without hashing them (their bytes differ)" ;; *) bad "no unhashed candidate line: $out" ;; esac
case "$out" in *"cloudy  ("*"online-only; never downloaded"*) ok "a folder with an online-only file is planned as a skip, not a zip" ;; *) bad "the online-only folder was planned as a zip: $out" ;; esac
case "$out" in *"not hashed: 2 online-only"*) ok "and two online-only files are never candidates for hashing" ;; *) bad "stub count: $(printf '%s' "$out" | grep 'not hashed')" ;; esac
out="$(POLICY_OUT="$T/policy" FILING_DITTO="$T/policy-ditto" run "$R" personal --tidy --apply)"
has "$P/cloudy/sub/online-only.bin" "the apply leaves the online-only folder whole"
is "and makes no zip of it" "$(find "$P" -maxdepth 1 -name '*_cloudy.zip' | wc -l | tr -d ' ')" "0"
has "$P/same-size-1.txt" "same size, different bytes: kept after the sha256 check"; has "$P/same-size-2.txt" "both of them"
has "$P/stub-a.bin" "an online-only file is never deduplicated"; has "$P/stub-b.bin" "nor its same-size twin"
is "the run and its ditto have dataless materialisation off" "$(cat "$T/policy" 2>/dev/null)" "env=1 policy=1"

echo
echo "================ 13. the review's LOWs ================"
echo "-- the work host's live capture folder is exempt, through the same setting --"
R="$(fresh workcap work)"; C="$R/[01] Work/[02] Screenshots & Recordings"; mkdir -p "$C/burst/sub"
: > "$C/Screenshot 2026-10-21 at 09.05.01.png"; printf 'b\n' > "$C/burst/sub/b.png"
out="$(SC_CAPTURES_DIR="$C" run "$R" work --tidy --apply)"
has "$C/Screenshot 2026-10-21 at 09.05.01.png" "a capture keeps its name in the folder SC_CAPTURES_DIR names"
has "$C/burst/sub/b.png" "and nothing in it is zipped"
out="$(run "$R" work --tidy)"
case "$out" in *"rename   [01] Work/[02] Screenshots & Recordings/Screenshot"*) ok "the same folder is ordinary filing when it is not the capture target" ;; *) bad "the exemption was not derived from the setting: $out" ;; esac
echo "-- names: the settle window holds there too --"
R="$(fresh settle personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P"; : > "$P/2026-09-30 - fresh.pdf"
case "$(FILING_TIDY_SETTLE_MIN=1440 run "$R" personal --names)" in *"rename   [01]"*) bad "a file written just now is planned for a rename" ;; *) ok "a file written within the settle window keeps its name" ;; esac
case "$(run "$R" personal --names)" in *"rename   [01] Personal/[01] Finance/2026-09-30 - fresh.pdf"*) ok "and is renamed once the window is zero" ;; *) bad "no rename at settle 0" ;; esac
echo "-- dedupe: a read-only copy is never removed, and a writable keeper is preferred --"
R="$(fresh readonly personal)"; P="$R/[01] Personal"; mkdir -p "$P/[01] Finance" "$P/[02] Career"
printf 'same\n' > "$P/[01] Finance/shared.txt"; chmod 400 "$P/[01] Finance/shared.txt"
printf 'same\n' > "$P/[02] Career/mine-long-name.txt"; printf 'same\n' > "$R/loose.txt"
out="$(run "$R" personal --dedupe --apply)"; chmod 600 "$P/[01] Finance/shared.txt"
has "$P/[01] Finance/shared.txt" "the read-only (view-only) copy stays, though it ranks best"
has "$P/[02] Career/mine-long-name.txt" "the best-ranked WRITABLE copy is the keeper"
hasnt "$R/loose.txt" "the other writable copy goes"
case "$out" in *"read-only"*) ok "and the read-only copy is reported" ;; *) bad "no read-only note" ;; esac
echo "-- flatten: claims are case-insensitive, and a folder with a dotfile is zipped whole --"
R="$(fresh casefold personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/one" "$P/two" "$P/proj"
printf '1\n' > "$P/one/Notes.txt"; printf '2\n' > "$P/two/notes.txt"; printf 'x\n' > "$P/proj/a.txt"; printf 'K=1\n' > "$P/proj/.env"
case "$(run "$R" personal --fix-depth)" in *"flatten 1, zip 2"*) ok "Notes.txt and notes.txt are one name to the plan, as to APFS" ;; *) bad "the plan claims case-sensitively" ;; esac
case "$(run "$R" personal --fix-depth --apply)" in *"flatten 1, zip 2"*) ok "which is what the apply does" ;; *) bad "apply differs from the plan" ;; esac
hasnt "$P/.env" "a dotfile is never flattened loose into a Topic"
is "its folder became one zip" "$(find "$P" -maxdepth 1 -name '*_proj.zip' | wc -l | tr -d ' ')" "1"
echo "-- a manifest never replaces another of the same second --"
R="$(fresh manifests personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/flat"; printf 'f\n' > "$P/flat/f.txt"
now="$(date +%s)"; for d in 0 1 2 3 4 5 6 7 8 9; do printf 'older\n' > "$R/[99] Archive/_filing-manifest-$(date -r $((now + d)) +%Y%m%d-%H%M%S).tsv"; done
run "$R" personal --fix-depth --apply >/dev/null
is "every earlier manifest is untouched" "$(cat "$R/[99] Archive"/_filing-manifest-*.tsv | grep -c '^older$')" "10"
is "and this run's landed under a name of its own" "$(find "$R/[99] Archive" -name '_filing-manifest-*-*-[0-9]*.tsv' | wc -l | tr -d ' ')" "1"
echo "-- a zip is checked entry by entry, not by totals --"
R="$(fresh perentry personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/pair/sub"
printf 'AAAA\n' > "$P/pair/sub/one.txt"; printf 'BBBB\n' > "$P/pair/two.txt"
cat > "$T/rename-ditto" <<'EOF'
#!/bin/bash
# Same count, same bytes, one name wrong: what totals alone call verified.
src="${@: -2:1}"; dst="${@: -1}"; tmp="$(dirname "$dst")/.fake.$$"
mkdir -p "$tmp"; cp -R "$src" "$tmp/"; mv "$tmp/$(basename "$src")/two.txt" "$tmp/$(basename "$src")/TWO-renamed.txt"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$tmp/$(basename "$src")" "$dst"
EOF
chmod +x "$T/rename-ditto"
out="$(FILING_DITTO="$T/rename-ditto" run "$R" personal --fix-depth --apply)"
has "$P/pair/two.txt" "a zip with the right totals and a wrong name never replaces the folder"
case "$out" in *"entries are not the folder's"*) ok "reported as such" ;; *) bad "no per-entry note: $out" ;; esac
is "and no zip is left" "$(find "$P" -maxdepth 1 -name '*.zip' | wc -l | tr -d ' ')" "0"

echo
echo "================ 14. review round 2 ================"
echo "-- a write that lands after the last folder check is never deleted (M1) --"
R="$(fresh latewrite personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/proj/a"
printf 'early\n' > "$P/proj/a/f1.txt"; head -c 40000000 /dev/urandom > "$P/proj/blob.bin"
# Holds the file open from before the run (as Drive or an app would) and
# writes through that fd the moment the zip appears at its target.
/usr/bin/perl -e 'my ($f, $dir) = @ARGV; open(my $fh, ">>", $f) or exit 1;
  for (1 .. 30000) { opendir(my $d, $dir) or exit 1; my @z = grep { /_proj\.zip$/ } readdir($d); closedir $d;
    if (@z) { print $fh "LATE\n"; close $fh; exit 0 } select(undef, undef, undef, 0.002) } exit 1' "$P/proj/a/f1.txt" "$P" & wpid=$!
out="$(run "$R" personal --fix-depth --apply)"; wait "$wpid"; wrc=$?
is "the writer saw the zip appear and wrote through its open fd" "$wrc" "0"
is "the folder is back under its name, late write included" "$(tail -n 1 "$P/proj/a/f1.txt" 2>/dev/null)" "LATE"
is "and this run's zip is gone" "$(find "$P" -maxdepth 1 -name '*.zip' | wc -l | tr -d ' ')" "0"
case "$out" in *"changed during tidy; folder kept"*) ok "reported as changed during tidy, kept" ;; *) bad "no changed-during-tidy note: $out" ;; esac
is "nothing hidden is left" "$(find "$P" -maxdepth 1 -name '.*filing-*' | wc -l | tr -d ' ')" "0"
echo "-- an apply on anything but a declared root is refused; a dry run of it still reports (M2) --"
D="$T/m2/GoogleDrive-test@corp.example/My Drive"; mkdir -p "$D/[01] Work/[06] Claude Hive/skills-export/myskill"
: > "$D/[01] Work/[06] Claude Hive/skills-export/myskill/SKILL.md"
printf "SC_ROLE='work'\nSC_MY_DRIVE='%s'\nSC_WORK_MY_DRIVE='%s'\nSC_WORK_ACCOUNT='test@corp.example'\n" "$D" "$D" > "$T/m2.env"
m2() { HOME="$T/home" FILING_STATE_DIR="$T/m2state" FILING_TIDY_SETTLE_MIN=0 SC_PATHS_ENV="$T/m2.env" bash "$FS" "$@" 2>&1; }
before="$(tree "$D")"
out="$(m2 --root "$D/[01] Work" --tidy --apply)"; rc=$?
is "a sub-root's --tidy --apply exits 2" "$rc" "2"
case "$out" in *"declared roots only"*) ok "and says why" ;; *) bad "no refusal line: $out" ;; esac
is "and changes nothing (the hive inside it included)" "$(tree "$D")" "$before"
echo "-- the declared roots follow the iCloud filing toggle, not the role's name --"
roots() {   # roots <role> [SC_ICLOUD_FILING=<v>]
  local role="$1"; shift
  /usr/bin/env -i PATH="$PATH" SC_ROLE="$role" SC_ICLOUD_DOCS=/i/Documents SC_MY_DRIVE=/d "$@" \
    bash -c '. "$1"; filing_declared_roots | tr "\n" ";"' _ "$W/scripts/lib/filing.sh"
}
is "with the toggle on: iCloud Documents, then the Drive, whatever the label" "$(roots lab SC_ICLOUD_FILING=1)" "/i/Documents;/d;"
is "with it off, a host labelled personal has its Drive alone" "$(roots personal SC_ICLOUD_FILING=0)" "/d;"
is "a paths.env that does not say counts as off" "$(roots personal)" "/d;"
# A root in a Drive mount whose address is not a declared account is not
# guessed at from its domain: even a dry run answers "cannot tell".
U="$T/m3/GoogleDrive-other@corp.example/My Drive"; mkdir -p "$U/[01] Work/loose"
u_before="$(tree "$U")"
out="$(m2 --root "$U")"; rc=$?
is "a root in an undeclared account's mount exits 2" "$rc" "2"
case "$out" in *"cannot tell"*) ok "and says it cannot tell work from personal" ;; *) bad "no cannot-tell line: $out" ;; esac
is "and changes nothing" "$(tree "$U")" "$u_before"
out="$(FILING_ROOT_KIND=work m2 --root "$D/[01] Work" --tidy --apply)"; rc=$?
is "FILING_ROOT_KIND does not lift the guard for an apply (round 3, L1)" "$rc" "2"
case "$out" in *FILING_ROOT_KIND*) bad "the refusal suggests FILING_ROOT_KIND: $out" ;; *) ok "and the refusal does not suggest it" ;; esac
is "and the tree is unchanged" "$(tree "$D")" "$before"
out="$(m2 --root "$D/[01] Work" --tidy)"; rc=$?
is "a sub-root's dry run still runs (exit 0)" "$rc" "0"
is "and changes nothing either" "$(tree "$D")" "$before"
m2 --root "$D" --apply --quiet >/dev/null; rc=$?
is "the declared root itself applies (exit 0)" "$rc" "0"
has "$D/[99] Archive" "and is reconciled"
echo "-- after a kill with the zip in place, the next run finishes only an UNCHANGED folder (round 2 L1, round 3) --"
R="$(fresh l1 personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P"; dp="$(deadpid)"
# The state a SIGKILL in the "placed" window leaves, laid out the way the run
# would: the folder set aside (or renamed for removal), the marker with the
# zip's inode and the folder's pre-zip fingerprint, that run's zip made after.
for n in keep edit grew; do mkdir -p "$T/l1src/$n/sub"; printf 'file 1 1\n' > "$T/l1src/$n/sub/f1.txt"; printf 'two\n' > "$T/l1src/$n/sub/f2.txt"; done
for n in rkeep redit; do mkdir -p "$T/l1src/$n/sub"; printf 'file 1 1\n' > "$T/l1src/$n/sub/f1.txt"; printf 'two\n' > "$T/l1src/$n/sub/f2.txt"; done
for n in keep edit grew; do cp -R "$T/l1src/$n" "$P/.$n.filing-zipped-$dp"; done
for n in rkeep redit; do cp -R "$T/l1src/$n" "$P/.$n.filing-removing-$dp"; done
sleep 1
for n in keep edit grew rkeep redit; do /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$T/l1src/$n" "$P/20250101_$n.zip"; done
for n in keep edit grew; do mkmarker "$P/.$n.filing-zipped-$dp" "$P/20250101_$n.zip"; done
for n in rkeep redit; do mkmarker "$P/.$n.filing-removing-$dp" "$P/20250101_$n.zip"; done
sleep 1
printf 'EDIT 1 1\n' > "$P/.edit.filing-zipped-$dp/sub/f1.txt"        # a same-size edit while it sat hidden
printf 'later\n' > "$P/.grew.filing-zipped-$dp/sub/f3.txt"          # a file added
rm -f "$P/.rkeep.filing-removing-$dp/sub/f2.txt"                     # the removal had begun
printf 'EDIT 1 1\n' > "$P/.redit.filing-removing-$dp/sub/f1.txt"     # a same-size edit in one being removed
out="$(run "$R" personal --apply --quiet)"
hasnt "$P/.keep.filing-zipped-$dp" "an untouched set-aside folder whose zip holds it exactly is finished"
hasnt "$P/keep" "and not restored beside its zip"; has "$P/20250101_keep.zip" "the zip stays"
case "$out" in *"finish   "*"keep.filing-zipped"*) ok "and says so" ;; *) bad "no finish line: $out" ;; esac
is "a same-size edit made while it sat hidden is kept: the folder is restored with it" "$(cat "$P/edit/sub/f1.txt" 2>/dev/null)" "EDIT 1 1"
has "$P/20250101_edit (interrupted tidy).zip" "and that run's zip is kept beside it as a conflict copy"
hasnt "$P/20250101_edit.zip" "under a name that does not block the next zip"
case "$out" in *"interrupted tidy).zip"*"older one"*) ok "the conflict copy is reported" ;; *) bad "no conflict note: $out" ;; esac
has "$P/grew/sub/f3.txt" "a file added after the zip: the folder is restored"; has "$P/20250101_grew (interrupted tidy).zip" "its zip kept as a conflict copy"
hasnt "$P/grew/.filing-zipped-as" "without the marker"
hasnt "$P/.rkeep.filing-removing-$dp" "a removal that had begun, the rest unchanged, is finished"
is "a same-size edit in a folder being removed is kept" "$(cat "$P/redit/sub/f1.txt" 2>/dev/null)" "EDIT 1 1"
has "$P/20250101_redit (interrupted tidy).zip" "with its zip as a conflict copy"
case "$out" in *"redit (interrupted tidy).zip: the folder is only PART"*) ok "and the note says the zip is the only copy of what the removal had deleted" ;; *) bad "no partial note: $out" ;; esac
echo "-- flatten never moves a symlink up a level (L7) --"
R="$(fresh l7 personal)"; P="$R/[01] Personal/[01] Finance"; mkdir -p "$P/links"; printf 't\n' > "$P/links/target.txt"; ln -s target.txt "$P/links/rel-link"
run "$R" personal --fix-depth --apply >/dev/null
hasnt "$P/rel-link" "a folder holding a relative symlink is not flattened"
is "it is zipped whole" "$(find "$P" -maxdepth 1 -name '*_links.zip' | wc -l | tr -d ' ')" "1"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
