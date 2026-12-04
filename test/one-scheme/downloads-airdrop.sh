#!/usr/bin/env bash
# downloads-to-drive over what an AirDrop delivery looks like in ~/Downloads:
# a file still being written, a folder that arrives file by file with the
# SENDER's modification times, and the com.apple.quarantine stamp sharingd
# sets. Every source is env-overridden into a scratch tree; no cloud, no real
# ~/Downloads, no sudo. ctime cannot be backdated, so the cases run with a 2 s
# settle window and real sleeps.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DL="$W/scripts/downloads-to-drive.sh"
T="$(mktemp -d)"
WRITER_PID=""
cleanup() { [ -z "$WRITER_PID" ] || kill "$WRITER_PID" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

QUAR='0083;6717a1b2;sharingd;'
INBOX="$T/inbox"; DRIVE="$T/drive/Downloads"
mkdir -p "$INBOX" "$T/desktop" "$T/icloud" "$DRIVE" "$T/home"

# sweep <args...>: one run of the script over the scratch tree; output in
# $T/run.out. DOWNLOADS_SWEEP_WAIT, if exported by the caller, is inherited.
sweep() {
  HOME="$T/home" DOWNLOADS_INBOX="$INBOX" DOWNLOADS_DESKTOP_DIR="$T/desktop" \
  DOWNLOADS_ICLOUD_DIR="$T/icloud" DOWNLOADS_ICLOUD_FILING=0 \
  DOWNLOADS_DRIVE_DIR="$DRIVE" DOWNLOADS_SETTLE=2 SC_PATHS_ENV=/nonexistent \
    bash "$DL" "$@" > "$T/run.out" 2>&1
}
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
tree_sums() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 shasum -a 256); }
quar() { /usr/bin/xattr -p com.apple.quarantine "$1" 2>/dev/null; }
count_files() { find "$1" -type f 2>/dev/null | wc -l | tr -d ' '; }

echo "== 1. a file still being written (descriptor held open) =="
: > "$INBOX/IMG_0001.mov"
( exec 3>>"$INBOX/IMG_0001.mov"
  for i in 1 2 3 4 5 6 7 8 9 10; do printf 'chunk %s of the video\n' "$i" >&3; sleep 0.3; done ) &
WRITER_PID=$!
sleep 1
sweep --apply
if [ -e "$INBOX/IMG_0001.mov" ]; then ok "applied mid-write: the file stays in the inbox"; else bad "applied mid-write: the file was moved"; fi
if grep -qE 'still being written' "$T/run.out"; then ok "the plan says it is still being written"; else bad "no 'still being written' line"; fi
is "nothing reached Drive mid-write" "$(count_files "$DRIVE")" "0"
wait "$WRITER_PID"; WRITER_PID=""
full="$(sha "$INBOX/IMG_0001.mov")"
sleep 2.5
sweep --apply
if [ ! -e "$INBOX/IMG_0001.mov" ]; then ok "after the writer exits and the window passes it moves"; else bad "still in the inbox after the window"; fi
is "the Drive copy is byte-identical to the finished file" "$(sha "$DRIVE/IMG_0001.mov" 2>/dev/null)" "$full"

echo "== 2. a folder arriving file by file with original mtimes =="
SRC="$T/phone-photos"; mkdir -p "$SRC"
for i in 1 2 3 4 5; do printf 'photo %s %s\n' "$i" "$(head -c 200 /dev/urandom | base64)" > "$SRC/IMG_$i.heic"; done
touch -t 202301010000 "$SRC"/*
DIR="$INBOX/Photos from iPhone"
mkdir "$DIR"; touch -t 202301010000 "$DIR"
for f in "$SRC"/*; do cp -p "$f" "$DIR/"; sleep 0.4; done
sweep --apply
if [ -d "$DIR" ]; then ok "applied right after the last copy: the folder stays in the inbox"; else bad "the half-arrived folder was moved"; fi
is "nothing of it reached Drive early" "$(count_files "$DRIVE/Photos from iPhone")" "0"
sleep 2.5
sweep --apply
if [ ! -e "$DIR" ]; then ok "after the window the folder leaves the inbox"; else bad "the folder is still in the inbox after the window"; fi
is "all five files arrived" "$(count_files "$DRIVE/Photos from iPhone")" "5"
is "per-file sha256 equal to the source" "$(tree_sums "$DRIVE/Photos from iPhone" 2>/dev/null)" "$(tree_sums "$SRC")"

echo "== 3. quarantine on a file =="
printf 'dmg bytes\n' > "$INBOX/Tool.dmg"
/usr/bin/xattr -w com.apple.quarantine "$QUAR" "$INBOX/Tool.dmg"
is "the inbox file carries the stamp" "$(quar "$INBOX/Tool.dmg")" "$QUAR"
sleep 2.5   # setting an xattr moves ctime
sweep --apply
if [ ! -e "$INBOX/Tool.dmg" ]; then ok "the dmg moved"; else bad "the dmg is still in the inbox"; fi
is "the Drive copy carries the exact quarantine value" "$(quar "$DRIVE/Tool.dmg")" "$QUAR"

echo "== 4. quarantine on a folder and the files inside it =="
mkdir -p "$INBOX/Pack.app/Contents"
printf 'x\n' > "$INBOX/Pack.app/Contents/Info.txt"; printf 'y\n' > "$INBOX/Pack.app/run"
for p in "$INBOX/Pack.app" "$INBOX/Pack.app/Contents/Info.txt" "$INBOX/Pack.app/run"; do
  /usr/bin/xattr -w com.apple.quarantine "$QUAR" "$p"
done
sleep 2.5
sweep --apply
if [ ! -e "$INBOX/Pack.app" ]; then ok "the folder moved"; else bad "the folder is still in the inbox"; fi
is "the folder keeps its stamp" "$(quar "$DRIVE/Pack.app")" "$QUAR"
is "the file inside keeps its stamp" "$(quar "$DRIVE/Pack.app/Contents/Info.txt")" "$QUAR"
is "the second file inside keeps its stamp" "$(quar "$DRIVE/Pack.app/run")" "$QUAR"

echo "== 5. --sweep moves a file that settles while it waits =="
printf 'late arrival\n' > "$INBOX/late.txt"
start=$(date +%s)
DOWNLOADS_SWEEP_WAIT=8 sweep --sweep
took=$(( $(date +%s) - start ))
if [ ! -e "$INBOX/late.txt" ]; then ok "moved within the one invocation"; else bad "still in the inbox after --sweep"; fi
is "its bytes reached Drive" "$(cat "$DRIVE/late.txt" 2>/dev/null)" "late arrival"
if [ "$took" -lt 12 ]; then ok "the sweep returned in ${took}s, inside its wait"; else bad "the sweep took ${took}s"; fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
