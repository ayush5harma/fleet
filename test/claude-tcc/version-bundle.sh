#!/usr/bin/env bash
# What every launch execs: a per-version bundle that claude-tcc builds once
# and never modifies, whose executable is a file with exactly ONE name (the
# header of scripts/claude-tcc.sh has the measurements, 2026-12-22).
#
# Held here: what a build leaves (an APFS clone, link count 1, its own inode),
# the order it is built in (run at a plain path BEFORE it enters a bundle),
# that an update leaves an older bundle's file alone and does not move
# Anthropic's hardlink, every refusal with the fallback behind it, two builds
# at once, pruning against a live process started from a bundle, what `status`
# and `grant` say, and that on a volume that cannot clone nothing is copied.
#
# Nothing here touches the real ~/.local/share/claude or the real Claude Code:
# HOME and CLAUDE_TCC_ROOT are inside mktemp, `codesign` is a stub, and every
# "version" is a stub script or a few lines of C compiled here.
#
#   bash test/claude-tcc/version-bundle.sh
#
# TMPDIR on a volume that cannot clone runs the other half of the suite: the
# fallback only.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TCC="${TCC_UNDER_TEST:-$W/scripts/claude-tcc.sh}"
# The template form honours TMPDIR, which a bare `mktemp -d` does not on
# macOS; the physical path is what lsof and proc_pidpath answer with.
T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/version-bundle.XXXXXX")" && /bin/pwd -P)"
LIVE=""; HFS=""
cleanup() {
  [ -n "$LIVE" ] && kill "$LIVE" 2>/dev/null
  [ -n "$HFS" ] && /usr/bin/hdiutil detach "$HFS" -quiet -force 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }
exists() { if [ -e "$2" ]; then ok "$1"; else bad "$1 (missing: $2)"; fi; }
absent() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1 (still there: $2)"; fi; }

mkdir -p "$T/bin" "$T/home" "$T/root/versions"
export HOME="$T/home" CLAUDE_TCC_ROOT="$T/root" CLAUDE_TCC_DB="$T/no-tcc.db" CLAUDE_TCC_NO_OPEN=1
unset XDG_CACHE_HOME CLAUDE_TCC_INHERIT CLAUDE_TCC_PROBE_TIMEOUT_MS SC_CLAUDE_BIN_TIMEOUT TMUX
export SC_DISCLAIM_EXEC=""
# shellcheck source=guard.sh
. "$W/test/claude-tcc/guard.sh"
guard_claude_root "$CLAUDE_TCC_ROOT" "$HOME/.local/share/claude"

# The stub answers with whatever requirement $T/requirement holds; no file is
# an unsigned binary. It is what the script reads for Anthropic's bundle and
# for a version's clone alike.
GOOD='designated => identifier "com.anthropic.claude-code" and anchor apple generic and certificate leaf[subject.OU] = Q6L2SF6YDW'
printf '%s\n' "$GOOD" > "$T/requirement"
cat > "$T/bin/codesign" <<EOF
#!/bin/sh
[ -f "$T/requirement" ] || { echo "code object is not signed at all" >&2; exit 1; }
cat "$T/requirement"
EOF
chmod 755 "$T/bin/codesign"
export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"

PROBES="$T/probes.log"; : > "$PROBES"
# mkversion <v> [<in a per-version bundle> [<at a plain path> [<in Anthropic's>]]]:
# the optional arguments are shell run before --version answers in that place.
# Each --version records where it ran from, the file's inode and whether a
# bundle already stood beside it: the build order is read from that.
mkversion() {
  cat > "$T/root/versions/$1" <<EOF
#!/bin/sh
case "\$1" in
  agents) printf '[]\n'; exit 0 ;;
  --version)
    case "\$0" in
      */bundles/*/ClaudeCode.app/*) where=bundle ;;
      */ClaudeCode.app/*) where=anthropic ;;
      *) where=plain ;;
    esac
    beside=no; [ -e "\$(dirname "\$0")/ClaudeCode.app" ] && beside=yes
    printf '$1 %s %s %s %s\n' "\$where" "\$(/usr/bin/stat -f %i "\$0")" "\$beside" "\$0" >> "$PROBES"
    [ "\$where" = bundle ] && { ${2:-:}; }
    [ "\$where" = plain ] && { ${3:-:}; }
    [ "\$where" = anthropic ] && { ${4:-:}; }
    printf '$1 (Claude Code)\n'; exit 0 ;;
esac
printf 'RAN v$1 FROM %s ARGS %s\n' "\$0" "\$*"
EOF
  chmod 755 "$T/root/versions/$1"
}
use() { ln -sf "$T/root/versions/$1" "$T/bin/claude"; }
tcc() { bash "$TCC" "$@"; }
refresh_path() { tcc path --refresh 2>"$T/err"; }
ino()   { /usr/bin/stat -f %i "$1" 2>/dev/null; }
links() { /usr/bin/stat -f %l "$1" 2>/dev/null; }
exe_of() { printf '%s/root/bundles/%s/ClaudeCode.app/Contents/MacOS/claude\n' "$T" "$1"; }
ran() { grep -c "^$1 $2 " "$PROBES"; }   # ran <v> <where>: how many --version runs
APP_EXE="$T/root/ClaudeCode.app/Contents/MacOS/claude"
BUNDLES="$T/root/bundles"

# Anthropic's bundle as a Mac has it before this change: hardlinked to an
# older version, with its own Info.plist.
mkversion 0.9.0
mkdir -p "$T/root/ClaudeCode.app/Contents/MacOS"
ln "$T/root/versions/0.9.0" "$APP_EXE"
printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.anthropic.claude-code</string></dict></plist>\n' \
  > "$T/root/ClaudeCode.app/Contents/Info.plist"
cp "$T/root/ClaudeCode.app/Contents/Info.plist" "$T/anthropic.plist"
OLD_APP_INO="$(ino "$APP_EXE")"

if ! /bin/df -T apfs "$T" >/dev/null 2>&1; then
  echo "================ this temp directory cannot clone (not APFS): the fallback only ================"
  mkversion 1.0.0; use 1.0.0
  out="$(refresh_path)"
  is     "Anthropic's bundle is what a launch execs"   "$out" "$APP_EXE"
  is     "relinked to the current version"             "$(ino "$APP_EXE")" "$(ino "$T/root/versions/1.0.0")"
  absent "no per-version bundle is made"               "$BUNDLES/1.0.0"
  absent "and the version is not refused for it"       "$BUNDLES/1.0.0.refused"
  is     "with nothing on stderr"                      "$(cat "$T/err")" ""
  printf '%d passed, %d failed\n' "$PASS" "$FAIL"
  [ "$FAIL" -eq 0 ]; exit
fi

echo "================ a build: a clone with one name, run at a plain path first ================"
mkversion 1.0.0; use 1.0.0
V1="$(exe_of 1.0.0)"
out="$(refresh_path)"
is "path --refresh prints the per-version executable and nothing else" "$out" "$V1"
is "with nothing on stderr"                        "$(cat "$T/err")" ""
is "the executable has exactly one name"           "$(links "$V1")" "1"
is "and so does the version file"                  "$(links "$T/root/versions/1.0.0")" "1"
if [ -n "$(ino "$V1")" ] && [ "$(ino "$V1")" != "$(ino "$T/root/versions/1.0.0")" ]; then
  ok "it is a clone, not a second name for the version file"
else bad "it is a clone, not a second name for the version file"; fi
if cmp -s "$V1" "$T/root/versions/1.0.0"; then ok "with the version's own bytes"; else bad "with the version's own bytes"; fi
exists "the bundle has an Info.plist"              "$BUNDLES/1.0.0/ClaudeCode.app/Contents/Info.plist"
first="$(sed -n 1p "$PROBES")"; second="$(sed -n 2p "$PROBES")"
has "first it ran at a plain path, with no bundle beside it" "$first" "1.0.0 plain $(ino "$V1") no $BUNDLES/.building."
is  "then, the same file, from inside the bundle"            "$second" "1.0.0 bundle $(ino "$V1") no $V1"
is  "two runs in all"                                        "$(wc -l < "$PROBES" | tr -d ' ')" "2"
is  "no temporary directory is left" "$(find "$BUNDLES" -maxdepth 1 -name '.building.*' | wc -l | tr -d ' ')" "0"
is  "Anthropic's hardlink was not moved"              "$(ino "$APP_EXE")" "$OLD_APP_INO"
if cmp -s "$T/anthropic.plist" "$T/root/ClaudeCode.app/Contents/Info.plist"; then
  ok "nor its Info.plist rewritten"; else bad "nor its Info.plist rewritten"; fi

out="$(refresh_path)"
is "a second call answers the same"        "$out" "$V1"
is "without building or running it again"  "$(wc -l < "$PROBES" | tr -d ' ')" "2"
echo "an-earlier-boot" > "$BUNDLES/1.0.0/verified"
before="$(ino "$V1")"
out="$(refresh_path)"
is "after a reboot it is run once more"    "$(ran 1.0.0 bundle)" "2"
is "and not rebuilt"                       "$(ino "$V1") $(ran 1.0.0 plain)" "$before 1"
is "bare path answers it too"              "$(tcc path 2>/dev/null)" "$V1"
has "claude-launch execs it" "$(cd "$T/home" && bash "$W/scripts/claude-launch.sh" -p hello 2>/dev/null)" "RAN v1.0.0 FROM $V1 ARGS -p hello"

echo
echo "================ an update: the old bundle is left alone ================"
cp "$V1" "$T/v1.copy"; v1_ino="$(ino "$V1")"
mkversion 2.0.0; use 2.0.0
out="$(refresh_path)"
is "the new version gets its own bundle"              "$out" "$(exe_of 2.0.0)"
is "the old executable is the same file"              "$(ino "$V1")" "$v1_ino"
if cmp -s "$T/v1.copy" "$V1"; then ok "with the same content"; else bad "with the same content"; fi
is "still with one name"                              "$(links "$V1")" "1"
is "Anthropic's hardlink was not moved by the update" "$(ino "$APP_EXE")" "$OLD_APP_INO"
has "bare refresh says which bundle launches use" "$(tcc refresh 2>&1)" "$BUNDLES/2.0.0/ClaudeCode.app"

echo
echo "================ a bundle that does not start: removed, not retried, fallback ================"
# refused <v> <why>: what every refusal leaves behind.
refused() {
  absent "$1: the bundle is removed"         "$BUNDLES/$1"
  exists "$1: and marked"                    "$BUNDLES/$1.refused"
  is     "$1: one warning line about it"     "$(grep -c "per-version bundle for $1 " "$T/err")" "1"
  has    "$1: which names why"               "$(cat "$T/err")" "$2"
}
mkversion 3.0.0 'kill -9 $$'; use 3.0.0
out="$(refresh_path)"
refused 3.0.0 "137"
is "the launch falls back to Anthropic's bundle"    "$out" "$APP_EXE"
is "whose hardlink IS moved on this path"           "$(ino "$APP_EXE")" "$(ino "$T/root/versions/3.0.0")"
n="$(grep -c '^3.0.0 ' "$PROBES")"
out="$(refresh_path)"
is "the next call falls back too"                   "$out" "$APP_EXE"
is "without trying the version again"               "$(ran 3.0.0 plain) $(ran 3.0.0 bundle)" "1 1"
is "and without a second warning"                   "$(cat "$T/err")" ""
is "so nothing more ran"                            "$(grep -c '^3.0.0 ' "$PROBES")" "$n"
# The control: the same version without the kill.
mkversion 3.0.1; use 3.0.1
is "the same stub without the kill gets a bundle"   "$(refresh_path)" "$(exe_of 3.0.1)"

mkversion 3.1.0 'exit 1' '' 'exit 1'; use 3.1.0
out="$(refresh_path)"
refused 3.1.0 "1"
is "with no bundle that starts, the resolved binary is the answer" "$out" "$T/root/versions/3.1.0"

mkversion 3.2.0 'exec sleep 30'; use 3.2.0
start=$(/bin/date +%s)
out="$(CLAUDE_TCC_PROBE_TIMEOUT_MS=300 refresh_path)"
took=$(( $(/bin/date +%s) - start ))
refused 3.2.0 "timeout"
is "a hang falls back"                              "$out" "$APP_EXE"
if [ "$took" -le 5 ]; then ok "within the probe's bound (${took}s)"; else bad "within the probe's bound (took ${took}s)"; fi

mkversion 3.3.0 'echo something else; exit 0'; use 3.3.0
out="$(refresh_path)"
refused 3.3.0 "wrong output"
is "wrong output falls back"                        "$out" "$APP_EXE"

mkversion 3.4.0 '' 'exit 9'; use 3.4.0
out="$(refresh_path)"
refused 3.4.0 "at a plain path: 9"
is "a plain-path failure falls back"                "$out" "$APP_EXE"
is "and the file never entered a bundle"            "$(ran 3.4.0 bundle)" "0"

# The signature: the team alone is not enough, the identifier must match too.
mkversion 3.5.0; use 3.5.0
printf '%s\n' "${GOOD/com.anthropic.claude-code/com.example.other}" > "$T/requirement"
out="$(refresh_path)"
refused 3.5.0 "signature"
is "a wrong identifier is never run"                "$(ran 3.5.0 plain)" "0"
printf '%s\n' "${GOOD/Q6L2SF6YDW/ZZZZZZZZZZ}" > "$T/requirement"
mkversion 3.6.0; use 3.6.0
out="$(refresh_path)"
refused 3.6.0 "signature"
printf '%s\n' "$GOOD" > "$T/requirement"
mkversion 3.7.0; use 3.7.0
is "the right requirement, same stub: a bundle"     "$(refresh_path)" "$(exe_of 3.7.0)"

echo
echo "================ two launches building at once ================"
mkversion 4.0.0 '' 'sleep 1'; use 4.0.0
tcc path --refresh >"$T/a.out" 2>"$T/a.err" & a=$!
tcc path --refresh >"$T/b.out" 2>"$T/b.err" & b=$!
wait "$a"; wait "$b"
is "both really built (the race happened)"  "$(ran 4.0.0 plain)" "2"
is "the first answers the bundle"           "$(cat "$T/a.out")" "$(exe_of 4.0.0)"
is "so does the second"                     "$(cat "$T/b.out")" "$(exe_of 4.0.0)"
is "neither complains"                      "$(cat "$T/a.err" "$T/b.err")" ""
is "one name, still"                        "$(links "$(exe_of 4.0.0)")" "1"
is "the loser's directory is not inside the winner's" \
   "$(find "$BUNDLES/4.0.0" -name '.building.*' | wc -l | tr -d ' ')" "0"
is "and none is left beside it" "$(find "$BUNDLES" -maxdepth 1 -name '.building.*' | wc -l | tr -d ' ')" "0"

echo
echo "================ pruning ================"
CC=""
for c in /usr/bin/cc /usr/bin/clang; do
  [ -x "$c" ] && "$c" --version >/dev/null 2>&1 && { CC="$c"; break; }
done
cat > "$T/version.c" <<'EOF'
#include <stdio.h>
#include <string.h>
#include <unistd.h>
int main(int argc, char **argv) {
  if (argc > 1 && strcmp(argv[1], "--version") == 0) { puts(VER " (Claude Code)"); return 0; }
  sleep(120);
  return 0;
}
EOF
# A live process has to be a real Mach-O: a script's executable is its shell.
mkbinary() { "$CC" -DVER="\"$1\"" -o "$T/root/versions/$1" "$T/version.c" 2>"$T/cc.err"; }
age() { /usr/bin/touch -t 202001010000 "$1"; }
if [ -z "$CC" ] || ! mkbinary 5.0.0; then
  printf '  SKIP  no working system compiler: the live-process cases did not run (%s)\n' "$(head -1 "$T/cc.err" 2>/dev/null)"
else
  mkbinary 5.1.0; mkbinary 5.2.0; mkbinary 6.0.0
  for v in 5.0.0 5.1.0 5.2.0 6.0.0; do use "$v"; refresh_path >/dev/null; done
  V5="$(exe_of 5.0.0)"
  # argv[0] is rewritten, as a program that sets its process title does: ps
  # then shows the title, so only the kernel's executable path finds it.
  (exec -a "renamed-title" "$V5") & LIVE=$!
  /bin/sleep 0.3
  if kill -0 "$LIVE" 2>/dev/null; then ok "a process runs from 5.0.0's bundle"; else bad "a process runs from 5.0.0's bundle"; fi

  # The point of the whole design: nothing done to the version file changes
  # what macOS calls that process.
  if [ -x /usr/bin/python3 ]; then
    seen="$(/usr/bin/python3 "$W/test/claude-tcc/vnode-name.py" "$LIVE" "$T/root/versions/5.0.0" -- \
      /bin/sh -c '/usr/bin/stat "$1" "$2"; /bin/ls -l "$1"; "$1" --version' _ "$T/root/versions/5.0.0" "$APP_EXE")"
    is "after lookups and runs of the version file it is still named by its bundle" "$seen" "$V5"
  fi

  use 6.0.0
  # 5.0.0 and 5.1.0 are old, 5.2.0 was handed to a launch today, 6.0.0 is
  # current. refused: one old, one new. builders: one dead, one alive.
  age "$BUNDLES/5.0.0/verified"; age "$BUNDLES/5.1.0/verified"; age "$BUNDLES/6.0.0/verified"
  age "$BUNDLES/3.0.0.refused"
  ( : ) & dead=$!; wait "$dead"
  mkdir -p "$BUNDLES/.building.$dead" "$BUNDLES/.building.$$"
  has "status lists the live one as in use" "$(tcc status 2>/dev/null | grep -E '^ +5\.0\.0 ')" "a process runs from it"
  has "and an unused one as not"            "$(tcc status 2>/dev/null | grep -E '^ +5\.1\.0 ')" "no process runs from it"
  rm -f "$BUNDLES/.pruned"
  out="$(refresh_path)"
  is     "pruning does not disturb the answer"         "$out" "$(exe_of 6.0.0)"
  absent "an old bundle with no process is removed"    "$BUNDLES/5.1.0"
  exists "one with a live process is kept"             "$V5"
  exists "one handed out in the last day is kept"      "$(exe_of 5.2.0)"
  exists "the current one is kept"                     "$(exe_of 6.0.0)"
  absent "an old refusal mark goes"                    "$BUNDLES/3.0.0.refused"
  exists "a recent one stays"                          "$BUNDLES/3.2.0.refused"
  absent "a dead builder's directory is swept"         "$BUNDLES/.building.$dead"
  exists "a live builder's is not"                     "$BUNDLES/.building.$$"
  rmdir "$BUNDLES/.building.$$"
  kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null; LIVE=""
  rm -f "$BUNDLES/.pruned"
  refresh_path >/dev/null
  absent "once its process has exited it goes too"     "$BUNDLES/5.0.0"
fi

echo
echo "================ status and grant ================"
mkversion 7.0.0; use 7.0.0
out="$(tcc status 2>/dev/null)"
has    "status before the first launch of a version" "$out" "per-version     : not yet"
absent "and status builds nothing"                   "$BUNDLES/7.0.0"
refresh_path >/dev/null
out="$(tcc status 2>/dev/null)"
has "status says launches use the bundle" "$out" "per-version     : yes"
has "names it"                            "$out" "$BUNDLES/7.0.0/ClaudeCode.app"
has "and calls its identity verified"     "$out" "com.anthropic.claude-code (per-version bundle"
has "and lists it as current"             "$(printf '%s\n' "$out" | grep -E '^ +7\.0\.0 ')" "current"
use 3.2.0
out="$(tcc status 2>/dev/null)"
has "a refused version is reported"       "$out" "per-version     : no"
has "with its mark, to retry by hand"     "$out" "$BUNDLES/3.2.0.refused"
use 7.0.0
out="$(tcc grant </dev/null 2>/dev/null)"
has "grant names the bundle launches use" "$out" "$BUNDLES/7.0.0/ClaudeCode.app"

echo
echo "================ a volume that cannot clone: nothing is copied ================"
mkdir -p "$T/hfs"
if /usr/bin/hdiutil create -size 8m -fs HFS+ -volname fleet-test -quiet "$T/hfs.dmg" 2>/dev/null \
   && /usr/bin/hdiutil attach "$T/hfs.dmg" -mountpoint "$T/hfs" -nobrowse -quiet 2>/dev/null; then
  HFS="$T/hfs"
  mkdir -p "$T/hfs/root/versions"
  mkversion 8.0.0
  cp -p "$T/root/versions/8.0.0" "$T/hfs/root/versions/8.0.0"
  ln -sf "$T/hfs/root/versions/8.0.0" "$T/bin/claude"
  out="$(CLAUDE_TCC_ROOT="$T/hfs/root" refresh_path)"
  is     "the fallback answers"                  "$out" "$T/hfs/root/ClaudeCode.app/Contents/MacOS/claude"
  is     "by hardlink, not a copy"               "$(links "$T/hfs/root/versions/8.0.0")" "2"
  absent "no per-version bundle"                 "$T/hfs/root/bundles/8.0.0"
  absent "and no refusal for it"                 "$T/hfs/root/bundles/8.0.0.refused"
  is     "quietly"                               "$(cat "$T/err")" ""
  has    "status says why"                       "$(CLAUDE_TCC_ROOT="$T/hfs/root" tcc status 2>/dev/null)" "cannot clone"
else
  echo "  NOTE  could not attach an HFS+ image: the non-APFS case did not run"
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
