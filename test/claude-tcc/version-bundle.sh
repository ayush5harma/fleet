#!/usr/bin/env bash
# What a launch execs where the owner opted in: a per-version bundle that
# claude-tcc builds once and never modifies, whose executable is a file with
# exactly ONE name. Off otherwise (the header of scripts/claude-tcc.sh has the
# measurements, 2026-12-22 and 23).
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
unset XDG_CACHE_HOME XDG_CONFIG_HOME CLAUDE_TCC_INHERIT CLAUDE_TCC_PROBE_TIMEOUT_MS SC_CLAUDE_BIN_TIMEOUT TMUX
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
ON="$HOME/.config/system-config/claude-bundles"
OFF="$HOME/.config/system-config/no-claude-bundles"

echo "================ off unless the owner opts in ================"
mkversion 0.10.0; use 0.10.0
out="$(refresh_path)"
is "with no marker a launch execs Anthropic's bundle" "$out" "$APP_EXE"
is "relinked to the current version"                 "$(ino "$APP_EXE")" "$(ino "$T/root/versions/0.10.0")"
is "with nothing on stderr"                          "$(cat "$T/err")" ""
is "the bare form answers the same"                  "$(tcc path 2>/dev/null)" "$APP_EXE"
tcc refresh >/dev/null 2>&1
absent "neither a launch nor refresh builds anything" "$BUNDLES"
is "no version ran from a plain path"                "$(ran 0.10.0 plain)" "0"
has "status says it is off and how to opt in"        "$(tcc status 2>/dev/null)" "per-version bundles: off (opt in with: touch '$ON')"
is "pending is told nothing"                         "$(tcc fallback)" ""
mkdir -p "$BUNDLES"; printf 'codesign gave no answer\n' > "$BUNDLES/0.10.0.fallback"
is "not even with a note left from when it was on"   "$(tcc fallback)" ""
rm -rf "$BUNDLES"
# Every section after this one opts in, with Anthropic's bundle as it was.
mkdir -p "${ON%/*}"; : > "$ON"
rm -f "$APP_EXE"; ln "$T/root/versions/0.9.0" "$APP_EXE"; OLD_APP_INO="$(ino "$APP_EXE")"
: > "$PROBES"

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
echo "================ an answer is remembered, and nothing is deleted ================"
mark()   { sed -n 1p "$BUNDLES/$1.refused" 2>/dev/null; }
unmarked() { absent "$1: no mark is left" "$BUNDLES/$2.refused"; }
runs()   { grep -c "^$1 " "$PROBES"; }
# refused <v> <why>: what every refusal leaves behind.
refused() {
  exists "$1: marked"                        "$BUNDLES/$1.refused"
  is     "$1: one warning line about it"     "$(grep -c "per-version bundle for $1 " "$T/err")" "1"
  has    "$1: which names why"               "$(cat "$T/err")" "$2"
}
mkversion 3.0.0 "[ -e '$T/kill' ] && kill -9 \$\$"; use 3.0.0; : > "$T/kill"
out="$(refresh_path)"
refused 3.0.0 "137"
exists "a refused bundle is marked, not deleted"    "$(exe_of 3.0.0)"
has "the mark holds until the OS build changes"     "$(mark 3.0.0)" "os "
is "the launch falls back to Anthropic's bundle"    "$out" "$APP_EXE"
is "whose hardlink IS moved on this path"           "$(ino "$APP_EXE")" "$(ino "$T/root/versions/3.0.0")"
n="$(runs 3.0.0)"
out="$(refresh_path)"
is "the next call falls back too"                   "$out" "$APP_EXE"
is "without trying the version again"               "$(runs 3.0.0)" "$n"
is "and without a second warning"                   "$(cat "$T/err")" ""
/usr/bin/touch -t 202001010000 "$BUNDLES/3.0.0.refused"
is "however old the mark is"                        "$(refresh_path)" "$APP_EXE"
rm -f "$T/kill"
printf 'os 00X000\n%s\n' "from inside the bundle: 137" > "$BUNDLES/3.0.0.refused"
is "after an OS update it is tried again, and recovers" "$(refresh_path)" "$(exe_of 3.0.0)"
unmarked 3.0.0 3.0.0
# The control: the same stub with nothing to kill it.
mkversion 3.0.1; use 3.0.1
is "the same stub without the kill gets a bundle"   "$(refresh_path)" "$(exe_of 3.0.1)"

mkversion 3.1.0 'exit 1' '' 'exit 1'; use 3.1.0
out="$(refresh_path)"
refused 3.1.0 "1"
is "with no bundle that starts, the resolved binary is the answer" "$out" "$T/root/versions/3.1.0"

mkversion 3.3.0 'echo something else; exit 0'; use 3.3.0
out="$(refresh_path)"
refused 3.3.0 "wrong output"
is "wrong output falls back"                        "$out" "$APP_EXE"

mkversion 3.4.0 '' 'exit 9'; use 3.4.0
out="$(refresh_path)"
refused 3.4.0 "at a plain path: 9"
is "a plain-path failure falls back"                "$out" "$APP_EXE"
is "and the file never entered a bundle"            "$(ran 3.4.0 bundle)" "0"
absent "so there is no bundle"                      "$BUNDLES/3.4.0"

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
echo "================ what is not an answer is not remembered ================"
# A hang: marked for an hour, then tried again.
mkversion 3.2.0 "[ -e '$T/hang' ] && exec /bin/sleep 30"; use 3.2.0; : > "$T/hang"
# A slow `sleep` on PATH: a bound counted in polls then overruns many times.
printf '#!/bin/sh\n[ "$1" = 0.01 ] && exec /bin/sleep 0.2\nexec /bin/sleep "$@"\n' > "$T/bin/sleep"
chmod 755 "$T/bin/sleep"
start=$(/bin/date +%s)
out="$(CLAUDE_TCC_PROBE_TIMEOUT_MS=1000 refresh_path)"
took=$(( $(/bin/date +%s) - start ))
rm -f "$T/bin/sleep"
refused 3.2.0 "timeout"
has "a timeout's mark is for an hour"               "$(mark 3.2.0)" "hour"
is "a hang falls back"                              "$out" "$APP_EXE"
if [ "$took" -le 6 ]; then ok "the bound is wall-clock time (${took}s)"; else bad "the bound is wall-clock time (took ${took}s)"; fi
rm -f "$T/hang"
is "within the hour it is not tried"                "$(refresh_path)" "$APP_EXE"
/usr/bin/touch -t 202001010000 "$BUNDLES/3.2.0.refused"
is "after the hour it recovers"                     "$(refresh_path)" "$(exe_of 3.2.0)"
unmarked "3.2.0" 3.2.0

# A first run slower than the old 3 s bound, under the default one: measured at
# 3.4 s for a real clone.
mkversion 3.8.0 '' '/bin/sleep 4'; use 3.8.0
is "a first run of 4 s is waited for"               "$(refresh_path)" "$(exe_of 3.8.0)"

# transient <v> <what> <why> [<what the launch gets>]: after a launch that could
# not ask.
transient() {
  is     "$2: the launch falls back"            "$out" "${4:-$APP_EXE}"
  unmarked "$2" "$1"
  has    "$2: the reason is noted for pending"  "$(cat "$BUNDLES/$1.fallback" 2>/dev/null)" "$3"
}
recovered() {
  is     "$2: the next launch recovers"         "$(refresh_path)" "$(exe_of "$1")"
  absent "$2: and the note is gone"             "$BUNDLES/$1.fallback"
}
mkversion 3.10.0; use 3.10.0
rm -f "$T/requirement"          # codesign says nothing and exits non-zero
out="$(refresh_path)"
printf '%s\n' "$GOOD" > "$T/requirement"
transient 3.10.0 "a silent codesign" "codesign gave no answer" "$T/root/versions/3.10.0"
has "status says the last launch fell back" "$(tcc status 2>/dev/null)" "codesign gave no answer"
recovered 3.10.0 "a silent codesign"

mkversion 3.11.0; use 3.11.0
printf '#!/bin/sh\n[ -e "%s/nomktemp" ] && exit 1\nexec /usr/bin/mktemp "$@"\n' "$T" > "$T/bin/mktemp"
chmod 755 "$T/bin/mktemp"; : > "$T/nomktemp"
out="$(refresh_path)"
rm -f "$T/nomktemp"
transient 3.11.0 "a failed mktemp" "temporary file"
recovered 3.11.0 "a failed mktemp"

# A full disk, as the probe meets it: the program fails and nothing can be
# written afterwards.
mkdir -p "$T/tmp"
mkversion 3.12.0 '' "[ -e '$T/full' ] && { /bin/chmod 500 '$T/tmp'; exit 1; }"; use 3.12.0; : > "$T/full"
out="$(TMPDIR="$T/tmp" refresh_path)"
chmod 700 "$T/tmp"; rm -f "$T/full"
transient 3.12.0 "a full disk" "nothing can be written"
recovered 3.12.0 "a full disk"

echo
echo "================ a bundle that was good before is built again, not refused ================"
# good <v>: a bundle built and checked, with its stub obeying $T/slow-once and
# $T/bad inside the bundle, then aged to an earlier boot.
reboot() { echo "an-earlier-boot" > "$BUNDLES/$1/verified"; }
good() {
  mkversion "$1" "[ -e '$T/slow-once' ] && { rm -f '$T/slow-once'; exec /bin/sleep 30; }; [ -e '$T/bad' ] && exit 7"
  use "$1"; refresh_path >/dev/null; reboot "$1"
}
good 3.20.0; V="$(exe_of 3.20.0)"; was="$(ino "$V")"; : > "$T/slow-once"
out="$(CLAUDE_TCC_PROBE_TIMEOUT_MS=1000 refresh_path)"
is "one slow check after a reboot: still the bundle"     "$out" "$V"
is "built again: clone, plain run, move"                 "$(ran 3.20.0 plain)" "2"
if [ "$(ino "$V")" != "$was" ]; then ok "a fresh file"; else bad "a fresh file"; fi
is "with one name"                                       "$(links "$V")" "1"
unmarked "a slow check" 3.20.0

good 3.21.0; V="$(exe_of 3.21.0)"; : > "$T/bad"
out="$(refresh_path)"
is "the rebuild fails too: fallback"                     "$out" "$APP_EXE"
has "for this boot only"                                 "$(mark 3.21.0)" "boot "
exists "and the bundle is still there"                   "$V"
n="$(runs 3.21.0)"
is "not tried again this boot"                           "$(refresh_path)" "$APP_EXE"
is "nothing more ran"                                    "$(runs 3.21.0)" "$n"
printf 'boot another-boot\nfrom inside the bundle: 7\n' > "$BUNDLES/3.21.0.refused"
out="$(refresh_path)"
has "still bad on the next boot: again for that boot only" "$(mark 3.21.0)" "boot "
rm -f "$T/bad"
printf 'boot another-boot\nfrom inside the bundle: 7\n' > "$BUNDLES/3.21.0.refused"
is "and on a later boot it recovers"                     "$(refresh_path)" "$V"

good 3.22.0; V="$(exe_of 3.22.0)"; was="$(ino "$V")"; : > "$T/nomktemp"
out="$(refresh_path)"
rm -f "$T/nomktemp"
is "a check that could not run: fallback"                "$out" "$APP_EXE"
unmarked "a check that could not run" 3.22.0
is "no rebuild for it"                                   "$(ran 3.22.0 plain) $(ino "$V")" "1 $was"
is "and the next launch recovers"                        "$(refresh_path)" "$V"

echo
echo "================ what pending is told ================"
# `fallback` is one line, "<version>\t<since>\t<why>", or nothing.
mkversion 3.30.0; use 3.30.0
is "nothing before a launch"              "$(tcc fallback)" ""
: > "$T/nomktemp"; refresh_path >/dev/null; rm -f "$T/nomktemp"
line="$(tcc fallback)"
is "a launch that fell back: its version" "$(printf '%s' "$line" | cut -f1)" "3.30.0"
if printf '%s' "$line" | cut -f2 | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$'; then ok "since when"; else bad "since when (got: $line)"; fi
has "and why"                             "$(printf '%s' "$line" | cut -f3)" "temporary file"
/usr/bin/touch -t 202001010000 "$BUNDLES/3.30.0.fallback"
: > "$T/nomktemp"; refresh_path >/dev/null; rm -f "$T/nomktemp"
is "the same reason keeps its first date" "$(tcc fallback | cut -f2)" "2020-01-01 00:00"
mkdir -p "${OFF%/*}"; : > "$OFF"
is "nothing while switched off"           "$(tcc fallback)" ""
rm -f "$OFF" "$ON"
is "nothing while not opted in"           "$(tcc fallback)" ""
: > "$ON"
is "asking builds nothing"                "$(ran 3.30.0 bundle)" "0"
refresh_path >/dev/null
is "nothing once a launch gets the bundle" "$(tcc fallback)" ""

echo
echo "================ two launches at once ================"
mkversion 4.0.0 '' '/bin/sleep 2'; use 4.0.0
tcc path --refresh >"$T/a.out" 2>"$T/a.err" & a=$!
tcc path --refresh >"$T/b.out" 2>"$T/b.err" & b=$!
wait "$a"; wait "$b"
is "one builds, the other waits"            "$(ran 4.0.0 plain) $(ran 4.0.0 bundle)" "1 1"
is "the first answers the bundle"           "$(cat "$T/a.out")" "$(exe_of 4.0.0)"
is "so does the second"                     "$(cat "$T/b.out")" "$(exe_of 4.0.0)"
is "neither complains"                      "$(cat "$T/a.err" "$T/b.err")" ""
is "one name, still"                        "$(links "$(exe_of 4.0.0)")" "1"
is "and no temporary directory is left" "$(find "$BUNDLES" -name '.building.*' | wc -l | tr -d ' ')" "0"
# A builder that is killed lets go of its lock with its life.
mkversion 4.1.0 '' "[ -e '$T/hang' ] && exec /bin/sleep 3"; use 4.1.0; : > "$T/hang"
# Not through tcc(): the pid killed has to be claude-tcc's own.
bash "$TCC" path --refresh >/dev/null 2>&1 & a=$!
/bin/sleep 1; kill -9 "$a" 2>/dev/null; wait "$a" 2>/dev/null; rm -f "$T/hang"
start=$(/bin/date +%s)
is "after a killed builder the next launch builds" "$(refresh_path)" "$(exe_of 4.1.0)"
took=$(( $(/bin/date +%s) - start ))
if [ "$took" -le 8 ]; then ok "without waiting out the lock (${took}s)"; else bad "without waiting out the lock (took ${took}s)"; fi
# The two ways not to get the lock are not the same news.
mkversion 4.2.0; use 4.2.0; mkdir -p "$BUNDLES/.lock.4.2.0"
is "a lock that cannot be opened: the launch falls back" "$(refresh_path)" "$APP_EXE"
has "and says so"                          "$(tcc fallback | cut -f3)" "lock could not be taken"
hasnt "not that another launch holds it"   "$(cat "$T/err")" "still building"
rmdir "$BUNDLES/.lock.4.2.0"
is "the next launch builds"                "$(refresh_path)" "$(exe_of 4.2.0)"
mkversion 4.3.0; use 4.3.0
/usr/bin/perl -e 'open(my $l, ">", $ARGV[0]) or die; flock($l, 2) or die; sleep 30' "$BUNDLES/.lock.4.3.0" & HOLDER=$!
/bin/sleep 0.5
is "a lock another launch keeps: the launch falls back" "$(SC_CLAUDE_BIN_TIMEOUT=2 refresh_path)" "$APP_EXE"
has "and says that"                        "$(tcc fallback | cut -f3)" "another launch was still building it"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null

echo
echo "================ the opt-out wins over the opt-in ================"
mkversion 9.0.0; use 9.0.0; : > "$OFF"
exists "both markers are there"                  "$ON"
is "switched off: Anthropic's bundle, as before" "$(refresh_path)" "$APP_EXE"
is "relinked to the current version"           "$(ino "$APP_EXE")" "$(ino "$T/root/versions/9.0.0")"
absent "and nothing is built"                  "$BUNDLES/9.0.0"
is "nothing ran from a plain path"             "$(ran 9.0.0 plain)" "0"
is "the bare form says the same"               "$(tcc path 2>/dev/null)" "$APP_EXE"
has "status says so"                           "$(tcc status 2>/dev/null)" "switched off by $OFF"
rm -f "$OFF"
is "switched on again: a bundle"               "$(refresh_path)" "$(exe_of 9.0.0)"
: > "$OFF"
is "a bundle already built is not used either" "$(refresh_path)" "$APP_EXE"
mkdir -p "$T/xdg/system-config"
is "both markers are read under XDG_CONFIG_HOME: not opted in there" \
   "$(XDG_CONFIG_HOME="$T/xdg" refresh_path)" "$APP_EXE"
rm -f "$OFF"; : > "$T/xdg/system-config/claude-bundles"; rm -f "$ON"
is "and opted in there"                        "$(XDG_CONFIG_HOME="$T/xdg" refresh_path)" "$(exe_of 9.0.0)"
is "but not at the default place"              "$(refresh_path)" "$APP_EXE"
: > "$ON"

echo
echo "================ pruning ================"
# /usr/bin/cc on a Mac without the developer tools is a stub that raises their
# install dialog; xcode-select answers without one.
CC=""
if /usr/bin/xcode-select -p >/dev/null 2>&1; then
  for c in /usr/bin/cc /usr/bin/clang; do
    [ -x "$c" ] && "$c" --version >/dev/null 2>&1 && { CC="$c"; break; }
  done
fi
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
  age "$BUNDLES/3.4.0.refused"
  ( : ) & dead=$!; wait "$dead"
  mkdir -p "$BUNDLES/.building.$dead" "$BUNDLES/.building.$$"
  has "status lists the live one as in use" "$(tcc status 2>/dev/null | grep -E '^ +5\.0\.0 ')" "a process runs from it"
  has "and an unused one as not"            "$(tcc status 2>/dev/null | grep -E '^ +5\.1\.0 ')" "no process runs from it"
  out="$(refresh_path)"
  is     "a launch answers"                            "$out" "$(exe_of 6.0.0)"
  exists "a launch that builds nothing prunes nothing" "$BUNDLES/5.1.0"
  tcc refresh >/dev/null 2>&1
  absent "an old bundle with no process is removed"    "$BUNDLES/5.1.0"
  exists "one with a live process is kept"             "$V5"
  exists "one handed out in the last day is kept"      "$(exe_of 5.2.0)"
  exists "the current one is kept"                     "$(exe_of 6.0.0)"
  absent "an old refusal mark goes"                    "$BUNDLES/3.4.0.refused"
  exists "a recent one stays"                          "$BUNDLES/3.5.0.refused"
  absent "a dead builder's directory is swept"         "$BUNDLES/.building.$dead"
  exists "a live builder's is not"                     "$BUNDLES/.building.$$"
  rmdir "$BUNDLES/.building.$$"
  kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null; LIVE=""
  tcc prune </dev/null >/dev/null 2>&1
  absent "once its process has exited, prune removes it" "$BUNDLES/5.0.0"
fi

echo
echo "================ where pruning runs ================"
age() { /usr/bin/touch -t 202001010000 "$1"; }
printf '#!/bin/sh\necho "$*" >> "%s/lsof.log"\nexec /usr/sbin/lsof "$@"\n' "$T" > "$T/lsof"; chmod 755 "$T/lsof"
export CLAUDE_TCC_LSOF="$T/lsof"
for v in 11.0.0 11.1.0; do mkversion "$v"; use "$v"; refresh_path >/dev/null; done
age "$BUNDLES/11.0.0/verified"; : > "$T/lsof.log"
refresh_path >/dev/null
is     "a launch that builds nothing does not ask lsof" "$(cat "$T/lsof.log")" ""
mkversion 11.2.0; use 11.2.0; refresh_path >/dev/null
absent "a launch that built a bundle prunes"            "$BUNDLES/11.0.0"
absent "its lock with it"                               "$BUNDLES/.lock.11.0.0"
( : ) & dead=$!; wait "$dead"; mkdir -p "$BUNDLES/.replaced.$dead"
age "$BUNDLES/11.1.0/verified"
CLAUDE_TCC_LSOF=/usr/bin/false tcc refresh >/dev/null 2>&1
exists "when lsof does not answer, every bundle is kept" "$BUNDLES/11.1.0"
absent "a dead builder's replaced copy is swept"        "$BUNDLES/.replaced.$dead"
# An npm or Nix install took over: no bundle is current any more.
mkdir -p "$T/elsewhere"; printf '#!/bin/sh\nexit 0\n' > "$T/elsewhere/claude"; chmod 755 "$T/elsewhere/claude"
ln -sfn "$T/elsewhere/claude" "$T/bin/claude"
age "$BUNDLES/11.2.0/verified"
tcc refresh >/dev/null 2>&1
absent "claude no longer native: old bundles still go"  "$BUNDLES/11.1.0"
absent "the last native one too"                        "$BUNDLES/11.2.0"
mkversion 11.3.0; use 11.3.0; refresh_path >/dev/null; age "$BUNDLES/11.3.0/verified"
: > "$OFF"; tcc refresh >/dev/null 2>&1; rm -f "$OFF"
absent "switched off: the unused current one goes"      "$BUNDLES/11.3.0"
mkversion 11.4.0; use 11.4.0; refresh_path >/dev/null; age "$BUNDLES/11.4.0/verified"
rm -f "$ON"; tcc refresh >/dev/null 2>&1; : > "$ON"
absent "no longer opted in: it goes too"                "$BUNDLES/11.4.0"
unset CLAUDE_TCC_LSOF

echo
echo "================ status and grant ================"
mkversion 7.0.0; use 7.0.0
out="$(tcc status 2>/dev/null)"
has    "status before the first launch of a version" "$out" "per-version bundles: not yet"
absent "and status builds nothing"                   "$BUNDLES/7.0.0"
refresh_path >/dev/null
out="$(tcc status 2>/dev/null)"
has "status says launches use the bundle" "$out" "per-version bundles: yes"
has "names it"                            "$out" "$BUNDLES/7.0.0/ClaudeCode.app"
has "and calls its identity verified"     "$out" "com.anthropic.claude-code (per-version bundle"
has "and lists it as current"             "$(printf '%s\n' "$out" | grep -E '^ +7\.0\.0 ')" "current"
use 3.5.0
out="$(tcc status 2>/dev/null)"
has "a refused version is reported"       "$out" "per-version bundles: no"
has "with its mark, to retry by hand"     "$out" "rm '$BUNDLES/3.5.0.refused'"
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
