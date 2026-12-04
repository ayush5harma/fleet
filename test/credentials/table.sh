#!/usr/bin/env bash
# The credential table as a declaration (issue #359): the reader in
# scripts/lib/credential-files.sh, and what scripts/sync-credentials.sh does
# with a table that is absent, damaged, empty, or made of rows of somebody
# else's choosing. Until 2026-12-03 the rows were typed in the library, each
# scoped to the name of a role, so none of this could be asked.
#
#   bash test/credentials/table.sh
#
# Scratch HOME, scratch age identity, scratch secrets.env.age, scratch
# tables; nothing real is read. The names here are invented.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SYNC="$W/scripts/sync-credentials.sh"
LIBF="$W/scripts/lib/credential-files.sh"
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
lacks(){ case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }
mode() { /usr/bin/stat -f '%Lp' "$1" 2>/dev/null; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
unset SC_ROLE SC_CREDENTIALS_DIR SC_AGE_KEY SECRETS_AGE_KEY_FETCH_TIMEOUT CRED_SYNC_WAIT SC_CRED_TABLE

# load <table>: what the reader makes of it, one line, under the system bash
# (3.2, the one launchd agents and activation run it with).
load() {
  SC_CRED_TABLE="$1" /bin/bash -c '. "$1"
    printf "%s files=%s dirs=%s tp=%s" "$CRED_TABLE_STATE" \
      "$(IFS=,; printf "%s" "${CRED_FILES[*]-}")" "$(IFS=,; printf "%s" "${CRED_DIRS[*]-}")" "$CRED_TABLEPRO"' _ "$LIBF"
}
tab() { printf '%b' "$1" > "$T/t"; load "$T/t"; }

echo "== the reader =="
is "every kind of line, in the table's order" \
   "$(tab '# rendered\n\nfile|lab-key|.lab/key|600|1\nfile|notes-token|.notes token|640|0\ndir|.lab|700\ntablepro|1\n')" \
   "ok files=lab-key|.lab/key|600|1,notes-token|.notes token|640|0 dirs=.lab|700 tp=1"
is "an empty table is a table: nothing declared" "$(tab '# rendered\n')" "ok files= dirs= tp=0"
is "a last line with no newline is read" "$(tab 'file|a|.a|600|1')" "ok files=a|.a|600|1 dirs= tp=0"
is "no table is absent, not empty" "$(load "$T/none")" "absent files= dirs= tp=0"
mkdir -p "$T/adir"
is "a directory in its place is absent too" "$(load "$T/adir")" "absent files= dirs= tp=0"
printf 'file|a|.a|600|1\n' > "$T/locked"; chmod 000 "$T/locked"
is "a table this user cannot read is absent, never an empty one" "$(load "$T/locked" 2>/dev/null)" "absent files= dirs= tp=0"
chmod 600 "$T/locked"
# With no SC_CRED_TABLE the table is the one beside paths.env, so a suite
# that points SC_PATHS_ENV at a scratch rendering never reads the Mac's own.
mkdir -p "$T/etc"; printf 'file|beside|.beside|600|1\n' > "$T/etc/credential-table"
is "unset, the table beside SC_PATHS_ENV is the one read" \
   "$(SC_PATHS_ENV="$T/etc/paths.env" /bin/bash -c 'unset SC_CRED_TABLE; . "$1"; printf "%s %s" "$CRED_TABLE_STATE" "${CRED_FILES[*]-}"' _ "$LIBF")" "ok beside|.beside|600|1"
says "... and a scratch rendering with none is absent there, never the Mac's own" \
   "$(SC_PATHS_ENV="$T/nowhere/paths.env" /bin/bash -c 'unset SC_CRED_TABLE; . "$1"; printf "%s %s" "$CRED_TABLE_STATE" "$CRED_TABLE_WHY"' _ "$LIBF")" "absent no credential table at $T/nowhere/credential-table"
refused() { is "refused: $1" "$(tab "file|good|.good|600|1\n$2\n")" "bad files= dirs= tp=0"; }
refused "a kind nobody renders"             'folder|x|.x'
refused "a name with a capital"             'file|Key|.k|600|1'
refused "a name with a space"               'file|a b|.k|600|1'
refused "a name starting with a dot"        'file|.k|.k|600|1'
refused "an empty name"                     'file||.k|600|1'
refused "an absolute path"                  'file|k|/etc/k|600|1'
refused "a path climbing out"               'file|k|../k|600|1'
refused "a path climbing out in the middle" 'file|k|a/../../k|600|1'
refused "a path ending in a slash"          'file|k|.k/|600|1'
refused "an empty path"                     'file|k||600|1'
refused "a path with a . component"         'file|k|./k|600|1'
refused "a path with a . component midway"  'file|k|a/./k|600|1'
refused "a path with an empty component"    'file|k|a//k|600|1'
# A path is pasted into the git snapshot's deny patterns (an extglob and an
# ERE, scripts/lib/git-wip.sh), so it holds none of their metacharacters:
# an unbalanced one emptied the whole list without a word.
refused "a path holding )"                  'file|k|.k)|600|1'
refused "a path holding ("                  'file|k|.a(b|600|1'
refused "a path holding ["                  'file|k|[x|600|1'
refused "a path holding +"                  'file|k|.a+b/k|600|1'
refused "a path holding *"                  'file|k|.k*|600|1'
refused "a path holding ?"                  'file|k|.k?|600|1'
refused "a path holding @"                  'file|k|.k@x|600|1'
refused "a directory holding ("             'dir|.x(|700'
is "a path of letters, digits, dots, hyphens, underscores, spaces and slashes is read" \
   "$(tab 'file|k|Library/App Support_2/My-Tool.d/key.1|600|1\n')" "ok files=k|Library/App Support_2/My-Tool.d/key.1|600|1 dirs= tp=0"
refused "a mode that is not three octal digits" 'file|k|.k|6000|1'
refused "a mode with an 8"                  'file|k|.k|680|1'
refused "held that is a word"               'file|k|.k|600|yes'
refused "held left out"                     'file|k|.k|600'
refused "a field too many"                  'file|k|.k|600|1|x'
refused "a directory with no mode"          'dir|.k'
refused "a directory outside the home"      'dir|/tmp/k|700'
refused "a directory with a field too many" 'dir|.k|700|x'
refused "tablepro that is a word"           'tablepro|on'
refused "tablepro with a field too many"    'tablepro|1|x'
refused "text that is not a comment"        'see the docs'
refused "a path ending in .."               'file|k|.k/..|600|1'
refused "a line with fields and no kind"    '|stray'
says "a refused table says which line" \
  "$(printf 'file|a|.a|600|1\nfile|B|.b|600|1\n' > "$T/t"; SC_CRED_TABLE="$T/t" /bin/bash -c '. "$1"; printf "%s" "$CRED_TABLE_WHY"' _ "$LIBF")" "(line 2)"
says "... the first one refused, not the last line read" \
  "$(printf 'file|a|.a|600|1\nfile|B|.b|600|1\nfile|c|.c|600|1\nfile|d|.d|600|1\n' > "$T/t"; SC_CRED_TABLE="$T/t" /bin/bash -c '. "$1"; printf "%s" "$CRED_TABLE_WHY"' _ "$LIBF")" "(line 2)"
is "held is the row's last field, nothing else" \
   "$(printf 'file|a1|.a1|600|1\nfile|b|.b1|601|0\n' > "$T/t"; SC_CRED_TABLE="$T/t" /bin/bash -c '. "$1"; for r in "${CRED_FILES[@]}"; do cred_held "$r" && printf "%s " "${r%%|*}"; done' _ "$LIBF")" "a1 "

command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || {
  echo "  SKIP  age / age-keygen not on PATH: sync-credentials is not exercised"
  printf '\ntable.sh: %d passed, %d failed\n' "$PASS" "$FAIL"; [ "$FAIL" -eq 0 ]; exit; }

K="$T/age-key.txt"; age-keygen -o "$K" 2>/dev/null; chmod 600 "$K"
ENC="$T/repo/secrets.env.age"; mkdir -p "$T/repo" "$T/icloud"
export AGE_KEY_FILE="$K" SECRETS_ENC="$ENC" ICLOUD_ROOT="$T/icloud-root" SC_PATHS_ENV="$T/paths.env"
: > "$T/paths.env"
b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
printf 'GH_TOKEN=dummy\nCRED_LAB_KEY_B64=%s\nCRED_NOTES_TOKEN_B64=%s\nCRED_BOTO_B64=%s\n' \
  "$(b64 lab-secret)" "$(b64 notes-secret)" "$(b64 boto-secret)" | age -r "$(age-keygen -y "$K")" -o "$ENC"
enc_sha() { /sbin/sha256 -q < "$ENC"; }
sync() { HOME="$H" bash "$SYNC" "$@" "$T/icloud" >"$T/out" 2>"$T/err"; RC=$?; OUT="$(cat "$T/out")"; ERR="$(cat "$T/err")"; }
files() { (cd "$H" && find . -type f ! -path './.local/*' | LC_ALL=C sort | tr '\n' ' '); }

echo "== rows of somebody else's choosing =="
printf 'file|lab-key|.lab/key|640|1\nfile|notes-token|.notes-token|600|0\ndir|.lab|700\ntablepro|0\n' > "$T/lab.table"
export SC_CRED_TABLE="$T/lab.table"
H="$T/h1"; mkdir -p "$H"; sync
is "restore exits 0" "$RC" "0"
is "the held row is restored, the other is not" "$(files)" "./.lab/key "
is "... with its bytes" "$(cat "$H/.lab/key" 2>/dev/null)" "lab-secret"
is "... at its declared mode" "$(mode "$H/.lab/key")" "640"
is "... and its declared directory at its mode" "$(mode "$H/.lab")" "700"
sync --check
says "--check finds the held row in place" "$OUT" "every local-only credential is in place"
lacks "--check says nothing of a row this Mac does not hold" "$OUT" "notes-token"
lacks "... nor of TablePro when it is off" "$OUT$ERR" "tablepro"
lacks "... nor of a name no table holds (the rows are not built in)" "$OUT" "boto"
printf 'changed\n' > "$H/.notes-token"; before="$(enc_sha)"
sync --capture
is "a live file of a row not held is never captured" "$(enc_sha)" "$before"
sync --force notes-token
is "--force of a row not held is refused: exit 2" "$RC" "2"
says "... and says why" "$ERR" "is not a credential this Mac holds"
sync --force tablepro
is "--force of TablePro where it is off: exit 2" "$RC" "2"
sync --force boto
is "--force of a name the table lacks: exit 2" "$RC" "2"
says "... as no such credential" "$ERR" "no credential named 'boto'"
H="$T/h2"; mkdir -p "$H"
SC_ROLE=personal sync
is "the role's name decides nothing: the held row is restored under any" "$(files)" "./.lab/key "

echo "== an empty table: nothing declared =="
printf '# rendered\ntablepro|0\n' > "$T/empty.table"; export SC_CRED_TABLE="$T/empty.table"
H="$T/h3"; mkdir -p "$H"; sync
is "restore: exit 0, silent, nothing written" "$RC|$OUT$ERR|$(files)" "0||"
sync --check
is "--check exits 0" "$RC" "0"
says "... and says this Mac holds none" "$OUT" "this Mac holds no local-only credentials"

echo "== no table, and a damaged one: never 'nothing declared' =="
printf 'file|lab-key|.lab/key|640|1\nfile|Bad Name|.x|600|1\n' > "$T/bad.table"
for kind in none bad; do
  export SC_CRED_TABLE="$T/$kind.table"
  H="$T/h-$kind"; mkdir -p "$H"; sync
  is "$kind: restore exits 1" "$RC" "1"
  is "$kind: restores nothing, not even the good row" "$(files)" ""
  says "$kind: says the table is the reason" "$ERR" "credential table"
  says "$kind: names the switch" "$ERR" "nix-switch"
  is "$kind: a restore prints no state line, which is --check's own" "$OUT" ""
  sync --check
  is "$kind: --check exits 1" "$RC" "1"
  says "$kind: --check prints a state of its own" "$OUT" "  undeclared  "
  lacks "$kind: --check never says nothing is declared" "$OUT" "no local-only credentials"
  lacks "$kind: ... nor that everything is in place" "$OUT" "every local-only credential is in place"
  printf 'live\n' > "$H/.boto"; before="$(enc_sha)"; sync --capture
  is "$kind: --capture exits 1 and stores nothing" "$RC|$(enc_sha)" "1|$before"
  sync --force lab-key
  is "$kind: --force exits 1 and restores nothing" "$RC|$(files)" "1|./.boto "
  sync --purge-icloud
  is "$kind: --purge-icloud exits 1" "$RC" "1"
done

printf '\ntable.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
