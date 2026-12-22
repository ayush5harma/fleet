#!/usr/bin/env bash
# What claude-launch actually EXECS, and what claude-tcc hands it, on the
# DEFAULT path: Anthropic's ClaudeCode.app, hardlinked to the current
# version, which is what a launch gets unless per-version bundles are opted in,
# and then too where none can be made (a volume that cannot clone, a version
# that was refused). A regular file stands where the bundles/ directory would
# be, so none can. The per-version bundles have their own suite,
# version-bundle.sh.
#
# The whole point of the change this suite guards is that no process this
# fleet starts has a Claude Code version number in its path, because macOS
# TCC keys a bare executable by that path and writes a privacy row named
# after it ("2.1.261" in the Full Disk Access pane). Proving that offline
# means proving the exec target, so `claude` is a stub that prints its own
# $0 and its arguments and exits -- the launcher's `exec` lands on it and
# the assertion reads the line.
#
# Nothing here touches the real ~/.local/share/claude, the real TCC database
# or the real Claude Code: CLAUDE_TCC_ROOT is a scratch tree, `codesign` is
# stubbed (the fixture is a shell script, so no real signature exists to
# read), and HOME points into mktemp.
#
#   bash test/claude-tcc/launch-exec.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAUNCH="$W/scripts/claude-launch.sh"
TCC="$W/scripts/claude-tcc.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }

mkdir -p "$T/bin" "$T/home" "$T/root/versions" "$T/proj"
: > "$T/root/bundles"
export HOME="$T/home"
# shellcheck source=guard.sh
. "$(dirname "${BASH_SOURCE[0]}")/guard.sh"
guard_claude_root "$T/root" "$HOME/.local/share/claude"
# claude-tcc keeps its launch verdicts under $XDG_CACHE_HOME when it is set;
# that would be the real cache, not this scratch HOME.
unset XDG_CACHE_HOME
CACHE="$T/home/.cache/system-config/claude-tcc"
export CLAUDE_CONFIG_DIR="$T/home/.claude"
mkdir -p "$CLAUDE_CONFIG_DIR"
# The fixture bundle is a shell script, and on a Mac that has switched the
# launcher would start it through the installed disclaim-exec. This suite is
# about WHICH executable is reached; disclaim.sh holds the helper, so it is
# kept out here.
export SC_DISCLAIM_EXEC=""
unset CLAUDE_TCC_INHERIT

# Each "version" prints which version it is AND the path it was started from,
# which is the pair the assertions need: the launcher must reach the newest
# version THROUGH the bundle path.
mkversion() {   # mkversion <x.y.z>
  cat > "$T/root/versions/$1" <<EOF
#!/bin/sh
[ "\$1" = "agents" ] && { printf '[]\n'; exit 0; }
printf 'RAN v$1 FROM %s ARGS %s\n' "\$0" "\$*"
EOF
  chmod 755 "$T/root/versions/$1"
}
mkversion 1.0.0
mkversion 2.0.0
ln -sf "$T/root/versions/1.0.0" "$T/bin/claude"

# codesign is stubbed because the fixture bundle holds a shell script, which
# has no signature at all. The stub prints a requirement naming Anthropic's
# team only while $T/genuine exists, so the "unverifiable bundle" case is one
# rm away.
cat > "$T/bin/codesign" <<EOF
#!/bin/sh
[ -f "$T/genuine" ] || { echo "code object is not signed at all" >&2; exit 1; }
printf 'designated => identifier "com.anthropic.claude-code" and anchor apple generic and certificate leaf[subject.OU] = Q6L2SF6YDW\n'
EOF
chmod 755 "$T/bin/codesign"
: > "$T/genuine"

cat > "$T/bin/claude-tcc" <<EOF
#!/bin/sh
exec env CLAUDE_TCC_ROOT="$T/root" bash "$TCC" "\$@"
EOF
chmod 755 "$T/bin/claude-tcc"

export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"
BUNDLE="$T/root/ClaudeCode.app/Contents/MacOS/claude"
cd "$T/proj" || exit 1

launch() { bash "$LAUNCH" "$@" 2>"$T/err"; }
# The naming and colour paths are gated on `[ -t 0 ]`, so they need a real
# tty to run at all -- and they are the paths that were writing the
# version-named TCC rows, so they are exactly the ones worth proving.
tlaunch() { /usr/bin/python3 "$W/test/claude-tcc/ptyrun.py" bash "$LAUNCH" "$@"; }

echo "================ the launcher execs the BUNDLE, not versions/<x.y.z> ================"
out="$(launch -p hello)"
printf '  %s\n' "$out"
has "it ran from the bundle's executable"     "$out" "FROM $BUNDLE"
case "$out" in *"/versions/"*) bad "no version number reaches the exec path" ;;
  *) ok "no version number reaches the exec path" ;; esac
has "and it is the version claude resolves to" "$out" "RAN v1.0.0"
has "the session's own arguments are untouched" "$out" "ARGS -p hello"
is  "the bundle is a HARDLINK, not a copy (one inode, ~199 MB in reality)" \
    "$(/usr/bin/stat -f %i "$BUNDLE")" "$(/usr/bin/stat -f %i "$T/root/versions/1.0.0")"

echo
echo "================ an update moves the symlink; the next launch follows it ================"
# This is the failure the launcher would have introduced if it pinned itself
# to the bundle without refreshing first: the bundle would still be hardlinked
# to 1.0.0 and every session would silently run the previous build for ever.
ln -sf "$T/root/versions/2.0.0" "$T/bin/claude"
out="$(launch -p hello)"
printf '  %s\n' "$out"
has "the launch runs the NEW version"   "$out" "RAN v2.0.0"
has "still through the bundle path"     "$out" "FROM $BUNDLE"
is  "the hardlink was repointed"        "$(/usr/bin/stat -f %i "$BUNDLE")" \
    "$(/usr/bin/stat -f %i "$T/root/versions/2.0.0")"
is  "and no longer names the old build" \
    "$( [ "$(/usr/bin/stat -f %i "$BUNDLE")" = "$(/usr/bin/stat -f %i "$T/root/versions/1.0.0")" ] && echo same || echo different)" \
    "different"

echo
echo "================ the naming path execs the bundle too ================"
# `claude -n <name>` is the interactive shape, and it is the one that was
# writing the version-named TCC rows. Given a prompt, no /color is appended.
out="$(tlaunch 'fix the dock pins')"
printf '  %s\n' "$out"
has "the named launch runs the bundle"  "$out" "FROM $BUNDLE"
has "and keeps the -n name"             "$out" "ARGS -n fix-the-dock-pins fix the dock pins"

echo
echo "================ a bare launch keeps its /color initial message ================"
out="$(tlaunch)"
printf '  %s\n' "$out"
has "the colour launch runs the bundle" "$out" "FROM $BUNDLE"
case "$out" in *"/color "*) ok "the /color message survives the change" ;;
  *) bad "the /color message survives the change (got: $out)" ;; esac

# A valid designated requirement does not guarantee that macOS will accept a
# reconstructed bundle. The real 2.1.318 binary was killed at this point on
# 2026-11-05 when its Info.plist was mismatched; model that launch rejection
# without touching the real client, then prove the raw versions/ path remains
# usable.
cat > "$T/root/versions/3.0.0" <<'EOF'
#!/bin/sh
[ "$1" = "agents" ] && { printf '[]\n'; exit 0; }
[ "$1" = "--version" ] && exit 137
printf 'RAN v3.0.0 FROM %s ARGS %s\n' "$0" "$*"
EOF
chmod 755 "$T/root/versions/3.0.0"
ln -sf "$T/root/versions/3.0.0" "$T/bin/claude"
out="$(launch -p hello)"
has "an unlaunchable bundle falls back to the resolved binary" "$out" "FROM $T/root/versions/3.0.0"
ln -sf "$T/root/versions/2.0.0" "$T/bin/claude"

echo
echo "================ Info.plist is the binary's own sealed section ================"
# The fixtures are shell scripts, so a stub otool describes the section the
# way the real one does for 2.1.318, and the section's bytes sit after an
# `exit 0` where sh never reads them. Until now the bundle has carried the
# frozen copy, which is exactly the mismatch codesign called "invalid
# Info.plist" on 2026-11-05.
mkdir -p "$T/sections"
cat > "$T/bin/otool" <<EOF
#!/bin/sh
echo "\$2" >> "$T/otool.calls"
f="$T/sections/\$(basename "\$2")"
[ -r "\$f" ] && cat "\$f"
exit 0
EOF
chmod 755 "$T/bin/otool"
mksection() {   # mksection <x.y.z> <file whose bytes are the section>
  local v="$T/root/versions/$1" off
  mkversion "$1"
  printf 'exit 0\n' >> "$v"
  off="$(/usr/bin/stat -f %z "$v")"
  cat "$2" >> "$v"
  printf '  sectname __info_plist\n   segname __TEXT\n      addr 0x0000000100002940\n      size 0x%016x\n    offset %d\n     align 2^0 (1)\n    reloff 0\n' \
    "$(/usr/bin/stat -f %z "$2")" "$off" > "$T/sections/$1"
}
printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">\n<dict>\n\t<key>CFBundleIdentifier</key>\n\t<string>com.anthropic.claude-code</string>\n\t<key>CFBundleExecutable</key>\n\t<string>claude</string>\n</dict>\n</plist>\n' > "$T/embedded.plist"
mksection 4.0.0 "$T/embedded.plist"
ln -sf "$T/root/versions/4.0.0" "$T/bin/claude"
out="$(launch -p hello)"
has "the new version runs through the bundle" "$out" "RAN v4.0.0 FROM $BUNDLE"
if cmp -s "$T/embedded.plist" "$T/root/ClaudeCode.app/Contents/Info.plist"; then
  ok "the frozen plist is replaced by the embedded one, byte for byte"
else bad "the frozen plist is replaced by the embedded one, byte for byte"; fi
calls="$(wc -l < "$T/otool.calls" | tr -d ' ')"
launch -p hello >/dev/null
is  "a settled plist is not re-read at the next launch" \
    "$(wc -l < "$T/otool.calls" | tr -d ' ')" "$calls"
# Claude Code's own `claude --bg` rewrites Info.plist in its own format; the
# next launch puts the sealed one back.
printf '<?xml version="1.0"?><plist version="1.0"><dict/></plist>\n' \
  > "$T/root/ClaudeCode.app/Contents/Info.plist"
launch -p hello >/dev/null
if cmp -s "$T/embedded.plist" "$T/root/ClaudeCode.app/Contents/Info.plist"; then
  ok "a rewritten plist is restored at the next launch"
else bad "a rewritten plist is restored at the next launch"; fi

printf 'not a plist' > "$T/garbage"
mksection 5.0.0 "$T/garbage"
ln -sf "$T/root/versions/5.0.0" "$T/bin/claude"
out="$(launch -p hello)"
has "a section that is not a plist does not stop the launch" "$out" "RAN v5.0.0"
if cmp -s "$T/embedded.plist" "$T/root/ClaudeCode.app/Contents/Info.plist"; then
  ok "and it replaces nothing"
else bad "and it replaces nothing"; fi
is  "no temporary plist is left in the bundle" \
    "$(find "$T/root/ClaudeCode.app/Contents" -maxdepth 1 -name 'Info.plist.tmp.*' | wc -l | tr -d ' ')" "0"
# From here on otool knows no section, so no later case depends on whether
# this Mac has Xcode selected.
rm -f "$T/sections/"*
ln -sf "$T/root/versions/2.0.0" "$T/bin/claude"

echo
echo "================ the launch probe: kills, hangs, and how long a verdict lasts ================"
# Each fixture counts its own --version calls, so "probed again" is a number.
mkprobe() {   # mkprobe <x.y.z> <what --version does>
  cat > "$T/root/versions/$1" <<EOF
#!/bin/sh
[ "\$1" = "agents" ] && { printf '[]\n'; exit 0; }
[ "\$1" = "--version" ] && { echo x >> "$T/probes.$1"; $2; }
printf 'RAN v$1 FROM %s ARGS %s\n' "\$0" "\$*"
EOF
  chmod 755 "$T/root/versions/$1"
}
probes() { if [ -f "$T/probes.$1" ]; then wc -l < "$T/probes.$1" | tr -d ' '; else echo 0; fi; }
verdict_file() { ls "$CACHE"/bundle-launchable."$(/usr/bin/stat -f %i "$T/root/versions/$1")".* 2>/dev/null | head -1; }

# A real signal death, not `exit 137`: that is what macOS did on 2026-11-05.
mkprobe 6.0.0 'kill -9 $$'
ln -sf "$T/root/versions/6.0.0" "$T/bin/claude"
out="$(launch -p hello)"
has "a bundle killed at start falls back to the raw binary" "$out" "RAN v6.0.0 FROM $T/root/versions/6.0.0"
has "and the verdict is cached as no, with the signal's code" "$(cat "$(verdict_file 6.0.0)" 2>/dev/null)" "no "
has "a direct caller is told why" "$(claude-tcc path --refresh 2>&1 >/dev/null)" "the bundle did not start (probe: 137)"
case "$(claude-tcc path --refresh 2>&1 >/dev/null)" in *Killed*) bad "no 'Killed: 9' noise on stderr" ;;
  *) ok "no 'Killed: 9' noise on stderr" ;; esac
has "status says so too" "$(CLAUDE_TCC_DB="$T/no-tcc.db" claude-tcc status 2>/dev/null | grep 'Claude Code     :')" "DID NOT START"
n="$(probes 6.0.0)"
launch -p hello >/dev/null
is  "a cached no is not probed again within the hour" "$(probes 6.0.0)" "$n"
printf 'no 0 137\n' > "$(verdict_file 6.0.0)"
launch -p hello >/dev/null
is  "an expired no is probed again" "$(probes 6.0.0)" "$((n + 1))"

# A probe that hangs is killed at its own bound, not the launcher's.
mkprobe 7.0.0 'exec sleep 30'
ln -sf "$T/root/versions/7.0.0" "$T/bin/claude"
export CLAUDE_TCC_PROBE_TIMEOUT_MS=300
start=$(/bin/date +%s)
out="$(launch -p hello)"
took=$(( $(/bin/date +%s) - start ))
unset CLAUDE_TCC_PROBE_TIMEOUT_MS
has "a hanging probe falls back to the raw binary" "$out" "RAN v7.0.0 FROM $T/root/versions/7.0.0"
if [ "$took" -le 3 ]; then ok "within the probe's own bound (${took}s)"
else bad "within the probe's own bound (took ${took}s)"; fi
has "and is cached as no, so the next launch does not wait again" "$(cat "$(verdict_file 7.0.0)" 2>/dev/null)" "no "
ln -sf "$T/root/versions/2.0.0" "$T/bin/claude"

echo
echo "================ never fails a launch: the fallbacks ================"
# 1. An unverifiable bundle. The requirement is what TCC evaluates, so a
#    bundle whose requirement does not name the team is not one to run.
rm -f "$T/genuine"
out="$(launch -p hello)"
has "an unverified bundle falls back to the resolved binary" "$out" "FROM $T/root/versions/2.0.0"
: > "$T/genuine"

# 2. No claude-tcc at all (a fresh Mac before the first switch deploys it).
out="$(PATH="$T/nobin:$T/bin2:/usr/bin:/bin" bash -c '
  mkdir -p "$1/bin2"; cp "$2" "$1/bin2/claude"; cd "$3" && bash "$4" -p hello' \
  _ "$T" "$T/root/versions/2.0.0" "$T/proj" "$LAUNCH" 2>/dev/null)"
has "no claude-tcc: the launch still runs, from PATH" "$out" "RAN v2.0.0"

# 3. An install with no versions/ tree at all (npm, Nix). The bundle must not
#    be used even though one exists from the runs above: it would be a
#    DIFFERENT Claude Code than the one on PATH.
cp "$T/root/versions/1.0.0" "$T/bin/claude-npmish"
mv "$T/bin/claude" "$T/bin/claude.native-symlink"
cp "$T/bin/claude-npmish" "$T/bin/claude"
out="$(launch -p hello)"
printf '  %s\n' "$out"
has "a non-versions install runs the binary PATH resolves to" "$out" "FROM $T/bin/claude"
case "$out" in *"FROM $BUNDLE"*) bad "the stale bundle is NOT used" ;; *) ok "the stale bundle is NOT used" ;; esac
mv "$T/bin/claude.native-symlink" "$T/bin/claude"

echo
echo "================ claude-tcc path --refresh is one process, and quiet ================"
out="$(claude-tcc path --refresh 2>"$T/err2")"
is  "stdout is the bundle path and nothing else" "$out" "$BUNDLE"
is  "no progress line on stdout"                 "$(printf '%s' "$out" | wc -l | tr -d ' ')" "0"
is  "and nothing on stderr on the happy path"    "$(cat "$T/err2")" ""
# The bare form still reports for a human, which claude-headless
# relies on.
has "bare refresh still says what it did" "$(claude-tcc refresh 2>&1)" "bundle already links 2.0.0"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
