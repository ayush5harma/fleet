#!/usr/bin/env bash
# downloads-to-drive's PLAN, over a scratch tree that lands an item in every
# section of it: to Drive, held back, waiting, later, left in place and
# dropped. The six sections used to be six copies of the same grep-and-print
# block, where the count and the listing could drift apart; this pins the
# exact wording and the exact membership of each one. No cloud is touched --
# every source is env-overridden, and the run is a dry run.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DL="$W/scripts/downloads-to-drive.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
grep_ok() {   # grep_ok <what> <extended regex>
  if grep -qE "$2" "$T/plan.shown"; then ok "$1"; else bad "$1 -- no line matching /$2/"; fi
}

mkdir -p "$T/inbox" "$T/desktop" "$T/icloud" "$T/drive/Downloads" "$T/home"
# move: a settled plain file in the inbox, and one in iCloud Downloads
: > "$T/inbox/report.pdf"
: > "$T/icloud/phone.pdf"
# hold: a crack-scene name, a folder holding one, and a resolving symlink
: > "$T/inbox/Sketch [MacKed].dmg"
mkdir -p "$T/inbox/bundle"; : > "$T/inbox/bundle/keygen.txt"
ln -s "$T/inbox/report.pdf" "$T/inbox/alias"
# keep: a credential-looking loose file, and a folder holding a key file
: > "$T/inbox/apple_id.txt"
mkdir -p "$T/inbox/keys"; : > "$T/inbox/keys/id_ecdsa"
# drop: a dangling symlink
ln -s "$T/nowhere" "$T/inbox/dangling"
# wait: an in-progress download, and a file written just now
: > "$T/inbox/big.crdownload"
# later: a Desktop item inside the hour
: > "$T/desktop/draft.pages"
touch -t 202601010000 "$T/inbox/report.pdf" "$T/inbox/Sketch [MacKed].dmg" \
  "$T/inbox/apple_id.txt" "$T/inbox/bundle/keygen.txt" "$T/inbox/bundle" \
  "$T/inbox/keys/id_ecdsa" "$T/inbox/keys" "$T/icloud/phone.pdf"
# The settle test reads ctime too (touch -t cannot backdate it), so the
# "settled" items above need a short window and a real wait before the one
# file that must still look fresh is written.
sleep 3
: > "$T/inbox/fresh.txt"

DOWNLOADS_SETTLE=2 HOME="$T/home" DOWNLOADS_INBOX="$T/inbox" DOWNLOADS_DESKTOP_DIR="$T/desktop" \
DOWNLOADS_ICLOUD_DIR="$T/icloud" SC_ROLE=lab DOWNLOADS_ICLOUD_FILING=1 \
DOWNLOADS_DRIVE_DIR="$T/drive/Downloads" SC_PATHS_ENV=/nonexistent \
  bash "$DL" > "$T/plan.out" 2>&1
sed "s#$T#<T>#g" "$T/plan.out" > "$T/plan.shown"; cat "$T/plan.shown"
echo

echo "================ the six sections, with their counts ================"
grep_ok "To Drive counts both moving items"            '^To Drive \(2\):$'
grep_ok "Held back counts the two names and the link"  '^Held back in ~/Downloads\.local \(3\):$'
grep_ok "the next pass counts the two unsettled items" '^Left for the next pass \(2\):$'
grep_ok "a later pass counts the young Desktop item"   '^Left for a later pass: the next change or the 15-minute tick \(1\):$'
grep_ok "left in place counts both credential holds"   '^Left where it is, named by pending \(2\):$'
grep_ok "Dropped counts the dangling link"             '^Dropped \(1\):$'

echo
echo "================ each line, in its own section's shape ================"
grep_ok "a moved item names the source it came from"   '  report\.pdf   \(from Downloads\)$'
grep_ok "iCloud Downloads is a source with iCloud filing on, whatever the label" '  phone\.pdf   \(from iCloud Downloads\)$'
grep_ok "and the plan's first line names it" '^downloads-to-drive: ~/Downloads \(inbox\), ~/Desktop, iCloud Downloads -> '
# The same world with the toggle off and the label "personal": iCloud is not a source.
DOWNLOADS_SETTLE=2 HOME="$T/home" DOWNLOADS_INBOX="$T/inbox" DOWNLOADS_DESKTOP_DIR="$T/desktop" \
DOWNLOADS_ICLOUD_DIR="$T/icloud" SC_ROLE=personal DOWNLOADS_ICLOUD_FILING=0 \
DOWNLOADS_DRIVE_DIR="$T/drive/Downloads" SC_PATHS_ENV=/nonexistent \
  bash "$DL" > "$T/plan-off.out" 2>&1
if grep -q 'iCloud Downloads' "$T/plan-off.out"; then bad "with iCloud filing off a personal host still sweeps iCloud Downloads"
else ok "with iCloud filing off, iCloud Downloads is not a source, whatever the label"; fi
if grep -q 'report\.pdf' "$T/plan-off.out"; then ok "... and the rest of the plan is still made"; else bad "the plan with iCloud filing off lost ~/Downloads too"; fi
# The seam above stands in for the variable a Mac really has: SC_ICLOUD_FILING
# in paths.env. Without the seam the script must take it from there.
printf "SC_ICLOUD_FILING='1'\n" > "$T/paths-on.env"
DOWNLOADS_SETTLE=2 HOME="$T/home" DOWNLOADS_INBOX="$T/inbox" DOWNLOADS_DESKTOP_DIR="$T/desktop" \
DOWNLOADS_ICLOUD_DIR="$T/icloud" SC_ROLE=lab \
DOWNLOADS_DRIVE_DIR="$T/drive/Downloads" SC_PATHS_ENV="$T/paths-on.env" \
  bash "$DL" > "$T/plan-env.out" 2>&1
if grep -q '  phone\.pdf   (from iCloud Downloads)$' "$T/plan-env.out"; then ok "paths.env's SC_ICLOUD_FILING=1 makes iCloud Downloads a source"
else bad "SC_ICLOUD_FILING=1 in paths.env did not make iCloud Downloads a source"; fi
printf "SC_ICLOUD_FILING='0'\n" > "$T/paths-off.env"
DOWNLOADS_SETTLE=2 HOME="$T/home" DOWNLOADS_INBOX="$T/inbox" DOWNLOADS_DESKTOP_DIR="$T/desktop" \
DOWNLOADS_ICLOUD_DIR="$T/icloud" SC_ROLE=personal \
DOWNLOADS_DRIVE_DIR="$T/drive/Downloads" SC_PATHS_ENV="$T/paths-off.env" \
  bash "$DL" > "$T/plan-env0.out" 2>&1
if grep -q 'iCloud Downloads' "$T/plan-env0.out" || ! grep -q 'report\.pdf' "$T/plan-env0.out"; then bad "SC_ICLOUD_FILING=0 in paths.env: iCloud Downloads is still a source, or the plan was not made"
else ok "... and SC_ICLOUD_FILING=0 leaves it out"; fi
grep_ok "a crack-scene name is held by the pattern"    'Sketch \[MacKed\]\.dmg   \(matches the hold-back pattern\)$'
grep_ok "a folder is held for what is inside it"       '  bundle   \(contains keygen\.txt\)$'
grep_ok "a resolving symlink is held, not moved"       '  alias   \(symlink \(Drive cannot sync a link\)\)$'
grep_ok "an in-progress download waits"                '^ +big\.crdownload   \(in-progress download\)$'
grep_ok "a just-written file waits"                    '^ +fresh\.txt   \(still being written\)$'
grep_ok "a young Desktop item names its window"        'draft\.pages   \(changed [0-9]+s ago, at or under it; moves once untouched for 3600s \(Desktop\)\)$'
# The in-place section is the only one that names the folder the item stays
# in, because `pending` reads that column to tell the owner where to look.
grep_ok "a credential file is left in place, with its folder" \
  'apple_id\.txt   \(its name looks like a credential; in <T>/inbox\)$'
grep_ok "a folder holding a key names the file"        'keys   \(it holds id_ecdsa, whose name looks like a credential; in <T>/inbox\)$'
grep_ok "a dangling symlink is dropped, naming its target" \
  'dangling   \(dangling symlink -> <T>/nowhere\)$'

echo
echo "================ a dry run changes nothing ================"
is "nothing moved into the Drive folder" \
  "$(find "$T/drive/Downloads" -mindepth 1 | wc -l | tr -d ' ')" "0"
is "every scratch item is still where it was" \
  "$(find "$T/inbox" "$T/desktop" "$T/icloud" -mindepth 1 | wc -l | tr -d ' ')" "13"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
