#!/usr/bin/env bash
# Xcode archive types (2026-12-11): install_xip picks its expander by the
# file's first bytes (xip vs Apple Encrypted Archive), a bundle that came out
# of either must be staged in a directory of root's own and pass a signature
# check before it is installed (the .xip branch joined the .aea one on
# 2026-12-12), and the fetch accepts either archive from xcodes. Stub expanders, a stub codesign and a
# stub xcodes only: nothing is downloaded, signed in or opened, and no real
# Xcode is expanded.
#
#   bash test/xcode-archive/run-all.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
is() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL: %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi; }

. "$ROOT/scripts/lib/installers.sh"
# Pull the functions out of the scripts without running them.
fn() { awk -v n="$2" '$0 == n "() {" { p = 1 } p { print } p && $0 == "}" { exit }' "$1"; }
eval "$(fn "$ROOT/scripts/install-apps.sh" install_xip)"
eval "$(fn "$ROOT/scripts/install-apps.sh" xip_stage)"
eval "$(fn "$ROOT/scripts/lib/installer-trust.sh" trust_read_as_user)"
eval "$(grep '^XIP_CP=' "$ROOT/scripts/install-apps.sh")"
eval "$(fn "$ROOT/scripts/install-apps.sh" xcode_gate_bundle)"
eval "$(fn "$ROOT/scripts/install-apps.sh" human_kb)"
eval "$(fn "$ROOT/scripts/install-apps.sh" swap_into_place)"
eval "$(fn "$ROOT/scripts/install-apps.sh" bounded_capture)"
eval "$(grep '^XCODE_REQUIREMENT=' "$ROOT/scripts/install-apps.sh")"

# Stub expanders: each leaves a minimal complete bundle and records its name.
for e in xip archiveutil; do
  cat > "$T/$e" <<EOS
#!/bin/sh
echo "$e \$*" >> "$T/calls"
pwd -P >> "$T/cwds"
# What the expander was handed: its mode and first bytes, read now. A hook
# (\$T/during) runs first, so a test can change the cache file while it runs.
[ -f "$T/during" ] && . "$T/during"
echo "\$(stat -f %Lp "\$2") \$(head -c 4 "\$2")" >> "$T/handed"
mkdir -p Xcode.app/Contents
: > Xcode.app/Contents/Info.plist
: > Xcode.app/Contents/version.plist
printf '#!/bin/sh\n' > Xcode.app/Contents/tool
/bin/chmod 6777 Xcode.app/Contents/tool
/bin/chmod +a "everyone allow write" Xcode.app/Contents/tool 2>/dev/null && : > "$T/acl-set"
:
EOS
  chmod +x "$T/$e"
done
# shellcheck disable=SC2034  # both read by the eval-ed install_xip
XIP_BIN="$T/xip"
# shellcheck disable=SC2034
AEA_BIN="$T/archiveutil"
# The stub codesign records its arguments and answers what $T/sig-rc holds.
cat > "$T/codesign" <<EOS
#!/bin/sh
echo "\$*" >> "$T/sig-calls"
echo "stub codesign says so"
exit "\$(cat "$T/sig-rc")"
EOS
chmod +x "$T/codesign"
# shellcheck disable=SC2034
XCODE_CODESIGN="$T/codesign"
# shellcheck disable=SC2034
XCODE_VERIFY_SECS=20
# shellcheck disable=SC2034  # read by the eval-ed install_xip
XCODE_AEA_STAGE_ROOT="$T/stage"; STATE_DIR="$T/state"
mkdir -p "$XCODE_AEA_STAGE_ROOT" "$STATE_DIR"
echo 0 > "$T/sig-rc"

run() {  # run <magic> -> prints install_xip output; calls recorded in $T/calls
  rm -rf "$T/apps"; mkdir -p "$T/apps/Xcode.app/Contents"; : > "$T/calls"; : > "$T/sig-calls"
  echo old > "$T/apps/Xcode.app/Contents/Info.plist"
  printf '%s rest' "$1" > "$T/Xcode_27_beta.xip"
  ix
}
# Through a file, not a pipe: install_xip's progress watcher leaves a 20 s
# sleep behind that would hold a command substitution open that long.
ix() {
  APPS_ROOT="$T/apps" install_xip "$T/Xcode_27_beta.xip" > "$T/run.out" 2>&1 || echo "rc=$?" >> "$T/run.out"
  cat "$T/run.out"
}

out=$(run 'xar!')
# The expander gets the root-owned staged copy, never the cache file (2026-12-13).
staged() { sed "s#$T/stage/xcode-expand\.[A-Za-z0-9]*/#<staged>/#" "$T/calls"; }
is "xip: expander is xip --expand, on the staged copy" "$(staged)" "xip --expand <staged>/Xcode_27_beta.xip"
is "xip: bundle installed" "$(test -f "$T/apps/Xcode.app/Contents/version.plist" && echo yes)" "yes"

out=$(run 'AEA1')
is "aea: expander is archiveutil extractXcodeAEA, on the staged copy" "$(staged)" "archiveutil extractXcodeAEA <staged>/Xcode_27_beta.xip"
is "aea: bundle installed" "$(test -f "$T/apps/Xcode.app/Contents/version.plist" && echo yes)" "yes"
# An archive carries a mode per file and the signature seals none of them.
is "aea: a setuid, world-writable file in the archive is installed as neither" "$(stat -f '%Lp' "$T/apps/Xcode.app/Contents/tool")" "755"
acl="$(ls -le "$T/apps/Xcode.app/Contents/tool")"
case "$acl" in *allow*) r="$acl" ;; *) r=none ;; esac
[ -e "$T/acl-set" ] || r="the stub could not set an ACL on this volume, so the check proves nothing"
is "aea: and carries no access-control entry from the archive" "$r" "none"
case "$(cat "$T/sig-calls")" in
  "--verify --deep --strict -R=$XCODE_REQUIREMENT $T/stage/xcode-expand."??????"/Xcode.app") r=checked ;;
  *) r="$(cat "$T/sig-calls")" ;;
esac
is "aea: the bundle is checked against Xcode's own requirement, in the staging root and not under the apps folder" "$r" "checked"
is "aea: the staging root is empty afterwards" "$(find "$T/stage" -mindepth 1 | wc -l | tr -d ' ')" "0"

# The switch runs this with the Nix profile first on PATH, where chmod is
# GNU's and knows no -N: on 2026-12-20 a real switch stopped here with
# "chmod: invalid option -- 'N'" and installed no Xcode. A chmod that refuses
# -N the same way, and does everything else, comes first on PATH for one run;
# the gate must not depend on it.
mkdir -p "$T/gnu"
cat > "$T/gnu/chmod" <<'EOS'
#!/bin/sh
for a in "$@"; do
  case "$a" in -N|-*N*) echo "chmod: invalid option -- 'N'" >&2; exit 1 ;; esac
done
exec /bin/chmod "$@"
EOS
/bin/chmod +x "$T/gnu/chmod"
out=$(PATH="$T/gnu:$PATH" run 'AEA1')
is "aea: installs with another chmod first on PATH (the system's own is used)" "$(test -f "$T/apps/Xcode.app/Contents/version.plist" && echo yes; printf '%s' "$out" | grep -c 'invalid option\|could not take ownership')" "yes
0"
is "aea: ... and the modes are still narrowed" "$(stat -f '%Lp' "$T/apps/Xcode.app/Contents/tool")" "755"

# A bundle the check refuses never reaches the apps folder.
echo 1 > "$T/sig-rc"
out=$(run 'AEA1')
case "$out" in *"not signed as Apple's Xcode"*"stub codesign says so"*"rc=1"*) r=refused ;; *) r="$out" ;; esac
is "aea: an unsigned bundle is refused, with codesign's words" "$r" "refused"
is "aea: the installed Xcode is untouched" "$(cat "$T/apps/Xcode.app/Contents/Info.plist")" "old"
is "aea: no staging directory is left" "$(find "$T/apps" "$T/stage" -mindepth 1 -maxdepth 1 -name '*xcode-expand.*' | wc -l | tr -d ' ')" "0"

# The refused archive is remembered: the next run does not expand it again,
# even though the check would now pass. A replaced file is a new archive.
echo 0 > "$T/sig-rc"
rm -rf "$T/apps"; mkdir -p "$T/apps"; : > "$T/calls"
out=$(ix)
case "$out" in *"already failed the signature check"*"rc=1"*) r=held ;; *) r="$out" ;; esac
is "aea: a refused archive is not expanded again" "$r $(wc -l < "$T/calls" | tr -d ' ')" "held 0"
printf 'AEA1 a new download' > "$T/Xcode_27_beta.xip"
out=$(ix)
is "aea: a replaced archive is tried, and a pass clears the record" \
   "$(test -f "$T/apps/Xcode.app/Contents/version.plist" && echo installed) $(test -e "$T/state/xcode-aea.refused" && echo kept || echo cleared)" "installed cleared"

# A directory a killed run left in the staging root is swept; another
# name there is not.
mkdir -p "$T/stage/xcode-expand.dead01/Xcode.app" "$T/stage/someone-elses"
out=$(run 'AEA1')
is "aea: a killed run's staging directory is swept, nothing else" "$(ls "$T/stage" | tr '\n' ' ')" "someone-elses "
rmdir "$T/stage/someone-elses"

# An archive whose Xcode.app is a link to a bundle elsewhere: codesign would
# follow it, so it must be refused before the check and never moved in.
mkdir -p "$T/elsewhere/Xcode.app/Contents"
: > "$T/elsewhere/Xcode.app/Contents/Info.plist"; : > "$T/elsewhere/Xcode.app/Contents/version.plist"
cat > "$T/archiveutil" <<EOS
#!/bin/sh
ln -s "$T/elsewhere/Xcode.app" Xcode.app
EOS
out=$(run 'AEA1')
case "$out" in *"not a directory of its own"*"rc=1"*) r=refused ;; *) r="$out" ;; esac
is "aea: a bundle that is a symlink is refused before any signature check" "$r $(wc -l < "$T/sig-calls" | tr -d ' ')" "refused 0"
is "aea: and the installed Xcode is still the old directory" "$(test ! -L "$T/apps/Xcode.app" && cat "$T/apps/Xcode.app/Contents/Info.plist")" "old"

# A failing expander names the file and the command.
printf '#!/bin/sh\nexit 3\n' > "$T/archiveutil"
out=$(run 'AEA1')
case "$out" in *"failed to expand $T/Xcode_27_beta.xip with $T/archiveutil extractXcodeAEA"*) r=named ;; *) r="$out" ;; esac
is "aea failure names file and command" "$r" "named"

# The .xip branch (2026-12-12, audit 13): it expanded under the apps folder,
# which an administrator can write to while root expands, and it installed
# what came out with no check of its own. It now stages and gates exactly as
# the .aea branch does, through the same code.
rm -f "$T/state/xcode-aea.refused"; echo 0 > "$T/sig-rc"
: > "$T/cwds"
out=$(run 'xar!')
is "xip: expander is still xip --expand, on the staged copy" "$(staged)" "xip --expand <staged>/Xcode_27_beta.xip"
case "$(cat "$T/cwds")" in
  "$(cd "$T/stage" && pwd -P)/xcode-expand."??????) r=staged ;;
  *) r="$(cat "$T/cwds")" ;;
esac
is "xip: it expands in a root-owned staging directory, not under the apps folder" "$r" "staged"
is "xip: bundle installed" "$(test -f "$T/apps/Xcode.app/Contents/version.plist" && echo yes)" "yes"
is "xip: a setuid, world-writable file in the archive is installed as neither" "$(stat -f '%Lp' "$T/apps/Xcode.app/Contents/tool")" "755"
acl="$(ls -le "$T/apps/Xcode.app/Contents/tool")"
case "$acl" in *allow*) r="$acl" ;; *) r=none ;; esac
[ -e "$T/acl-set" ] || r="the stub could not set an ACL on this volume, so the check proves nothing"
is "xip: and carries no access-control entry from the archive" "$r" "none"
case "$(cat "$T/sig-calls")" in
  "--verify --deep --strict -R=$XCODE_REQUIREMENT $T/stage/xcode-expand."??????"/Xcode.app") r=checked ;;
  *) r="$(cat "$T/sig-calls")" ;;
esac
is "xip: the bundle is checked against Xcode's own requirement before it is moved in" "$r" "checked"
is "xip: the staging root is empty afterwards" "$(find "$T/stage" -mindepth 1 | wc -l | tr -d ' ')" "0"
is "xip: nothing was ever staged under the apps folder" "$(grep -c "^$T/apps" "$T/cwds" | tr -d ' ')" "0"

# A bundle the check refuses never reaches the apps folder, and the refusal is
# remembered exactly as for an .aea.
echo 1 > "$T/sig-rc"
out=$(run 'xar!')
case "$out" in *"not signed as Apple's Xcode"*"stub codesign says so"*"rc=1"*) r=refused ;; *) r="$out" ;; esac
is "xip: a bundle that fails the signature check is refused, with codesign's words" "$r" "refused"
is "xip: the installed Xcode is untouched" "$(cat "$T/apps/Xcode.app/Contents/Info.plist")" "old"
is "xip: no staging directory is left" "$(find "$T/apps" "$T/stage" -mindepth 1 -maxdepth 1 -name '*xcode-expand.*' | wc -l | tr -d ' ')" "0"
echo 0 > "$T/sig-rc"
rm -rf "$T/apps"; mkdir -p "$T/apps"; : > "$T/calls"
out=$(ix)
case "$out" in *"already failed the signature check"*"rc=1"*) r=held ;; *) r="$out" ;; esac
is "xip: a refused archive is not expanded again" "$r $(wc -l < "$T/calls" | tr -d ' ')" "held 0"
printf 'xar! a new download' > "$T/Xcode_27_beta.xip"
out=$(ix)
is "xip: a replaced archive is tried, and a pass clears the record" \
   "$(test -f "$T/apps/Xcode.app/Contents/version.plist" && echo installed) $(test -e "$T/state/xcode-aea.refused" && echo kept || echo cleared)" "installed cleared"

# A killed run's directory in the staging root is swept; the old location's
# leftover under the apps folder (an earlier version staged there) too.
mkdir -p "$T/stage/xcode-expand.dead02/Xcode.app" "$T/stage/someone-elses"
out=$(run 'xar!')
mkdir -p "$T/apps/.xcode-expand.4242"
out=$(ix)
is "xip: a killed run's staging directories are swept, nothing else" "$(ls "$T/stage" | tr '\n' ' ') $(ls -A "$T/apps" | tr '\n' ' ')" "someone-elses  Xcode.app "
rmdir "$T/stage/someone-elses"

# An archive whose Xcode.app is a link to a bundle elsewhere is refused before
# any signature check, the same as for an .aea.
cat > "$T/xip" <<EOS
#!/bin/sh
ln -s "$T/elsewhere/Xcode.app" Xcode.app
EOS
out=$(run 'xar!')
case "$out" in *"not a directory of its own"*"rc=1"*) r=refused ;; *) r="$out" ;; esac
is "xip: a bundle that is a symlink is refused before any signature check" "$r $(wc -l < "$T/sig-calls" | tr -d ' ')" "refused 0"
is "xip: and the installed Xcode is still the old directory" "$(test ! -L "$T/apps/Xcode.app" && cat "$T/apps/Xcode.app/Contents/Info.plist")" "old"

# A timeout of the check is a refusal that is not remembered (the archive may
# be genuine and the Mac slow).
cat > "$T/xip" <<EOS
#!/bin/sh
mkdir -p Xcode.app/Contents
: > Xcode.app/Contents/Info.plist
: > Xcode.app/Contents/version.plist
EOS
printf '#!/bin/sh\nsleep 30\n' > "$T/codesign-slow"; chmod +x "$T/codesign-slow"
XCODE_CODESIGN="$T/codesign-slow"; XCODE_VERIFY_SECS=1
out=$(run 'xar!')
case "$out" in *"did not finish in 1s"*"rc=1"*) r=timeout ;; *) r="$out" ;; esac
is "xip: a signature check that does not finish refuses the install" "$r" "timeout"
is "xip: and is not remembered as a bad archive" "$(test -e "$T/state/xcode-aea.refused" && echo kept || echo none)" "none"
# shellcheck disable=SC2034  # read by the eval-ed xcode_gate_bundle
XCODE_CODESIGN="$T/codesign"
# shellcheck disable=SC2034
XCODE_VERIFY_SECS=20

# A failing xip expander names the file and the command.
printf '#!/bin/sh\nexit 3\n' > "$T/xip"
out=$(run 'xar!')
case "$out" in *"failed to expand $T/Xcode_27_beta.xip with $T/xip --expand"*) r=named ;; *) r="$out" ;; esac
is "xip failure names file and command" "$r" "named"

# The archive is staged before it is looked at (security review M2,
# 2026-12-13): the four-byte look and the expander see a root-owned copy only,
# so bytes the user changes afterwards reach neither. Root-owned itself cannot
# be shown here (this runs as a user): what is proved is that nothing but the
# copy is read, that the copy is private, and the three ways staging can fail.
cat > "$T/xip" <<EOS
#!/bin/sh
echo "xip \$*" >> "$T/calls"
[ -f "$T/during" ] && . "$T/during"
echo "\$(stat -f %Lp "\$2") \$(head -c 4 "\$2")" >> "$T/handed"
mkdir -p Xcode.app/Contents; : > Xcode.app/Contents/Info.plist; : > Xcode.app/Contents/version.plist
EOS
chmod +x "$T/xip"
echo 0 > "$T/sig-rc"; rm -f "$T/state/xcode-aea.refused"
: > "$T/handed"
# The cache file is replaced while the expander runs, as a user could.
printf 'printf EVIL > "%s/Xcode_27_beta.xip"\n' "$T" > "$T/during"
out=$(run 'xar!')
is "stage: an edit of the cache file during the expansion does not reach the expander" "$(cat "$T/handed")" "600 xar!"
rm -f "$T/during"
# A link planted in the cache is refused, not followed, and nothing runs.
rm -f "$T/Xcode_27_beta.xip"; : > "$T/calls"
printf 'xar! secret' > "$T/secret"; ln -s "$T/secret" "$T/Xcode_27_beta.xip"
rm -rf "$T/apps"; mkdir -p "$T/apps/Xcode.app/Contents"
out=$(ix)
case "$out" in *"not a regular file; not staged"*"rc=1"*) r=refused ;; *) r="$out" ;; esac
is "stage: a symlink in the cache is refused" "$r $(wc -l < "$T/calls" | tr -d ' ')" "refused 0"
is "stage: and no staging directory is left" "$(find "$T/stage" -mindepth 1 | wc -l | tr -d ' ')" "0"
rm -f "$T/Xcode_27_beta.xip"
# No clone possible (another volume): the plain copy path stages the same bytes.
XIP_CP=/usr/bin/false; : > "$T/handed"
out=$(run 'xar!')
is "stage: with no clone available a plain copy is staged and used" "$(cat "$T/handed")" "600 xar!"
# ...and when that copy will not fit, it says so and expands nothing.
mkdir -p "$T/fakebin"
# df answers 1 KB free for the staging directory only (0 would mean "unknown").
cat > "$T/fakebin/df" <<'EOS'
#!/bin/sh
case "$*" in
  *xcode-expand*) printf 'Filesystem 1K-blocks Used Available Capacity Mounted\nx 100 99 1 99%% /\n' ;;
  *) /bin/df "$@" ;;
esac
EOS
chmod +x "$T/fakebin/df"
printf 'xar! %s' "$(head -c 4096 /dev/zero | tr '\0' x)" > "$T/Xcode_27_beta.xip"
rm -rf "$T/apps"; mkdir -p "$T/apps/Xcode.app/Contents"; : > "$T/calls"
PATH="$T/fakebin:$PATH" ix > "$T/run2.out"; out=$(cat "$T/run2.out")
case "$out" in *"not enough free space to stage the archive"*"rc=1"*) r=refused ;; *) r="$out" ;; esac
is "stage: an archive that will not fit is refused with a clear line" "$r $(wc -l < "$T/calls" | tr -d ' ')" "refused 0"
is "stage: and no staging directory is left after the refusal" "$(find "$T/stage" -mindepth 1 | wc -l | tr -d ' ')" "0"
# shellcheck disable=SC2034  # read by the eval-ed xip_stage
XIP_CP=/bin/cp

# Fetch side: verify_download takes an AEA as the xip kind and still refuses
# anything else that is not a signed xip.
big() { /usr/bin/python3 -c 'import sys; f = open(sys.argv[1], "r+b"); f.truncate(1000000001); f.close()' "$1"; }
eval "$(fn "$ROOT/scripts/fetch-installers.sh" verify_download)"
printf 'AEA1' > "$T/a.aea"; big "$T/a.aea"
out=$(verify_download "$T/a.aea" xip 2>&1) && r=accepted || r=rejected
is "fetch: an AEA is accepted as xip kind" "$r" "accepted"
printf 'junk' > "$T/b.bin"; big "$T/b.bin"
out=$(verify_download "$T/b.bin" xip 2>&1) && r=accepted || r=rejected
is "fetch: an unsigned non-xar is still rejected" "$r" "rejected"

# The real fetch against a stub xcodes that delivers an .aea: it lands in the
# cache under the entry's own name. Needs the bash 4+ fetch-installers needs.
BASH4=""
for b in /run/current-system/sw/bin/bash "/etc/profiles/per-user/${USER:-$(id -un)}/bin/bash" \
         /nix/var/nix/profiles/default/bin/bash; do
  [ -x "$b" ] && { BASH4="$b"; break; }
done
if [ -n "$BASH4" ] && command -v jq > /dev/null 2>&1; then
  DEST="common/Xcode_27_beta.xip"
  mkdir -p "$T/f/home" "$T/f/cache" "$T/f/bin" "$T/f/apps" "$T/f/manifest"
  jq --arg d "$DEST" '{apps: {($d): .apps[$d]}}' "$ROOT/app-sources.json" > "$T/f/manifest/app-sources.json"
  printf '%s\n' '[{"name": "Xcode", "version": {"number": "99.0", "build": "99Z999", "release": {"beta": 1}}}]' > "$T/f/releases.json"
  cat > "$T/f/bin/xcodes" <<EOS
#!/bin/sh
dir=""
while [ "\$#" -gt 0 ]; do [ "\$1" = --directory ] && dir="\$2"; shift; done
printf 'AEA1' > "\$dir/Xcode_99.0_beta.aea"
/usr/bin/python3 -c 'import sys; f = open(sys.argv[1], "r+b"); f.truncate(1000000001); f.close()' "\$dir/Xcode_99.0_beta.aea"
EOS
  printf '#!/bin/sh\nexit 0\n' > "$T/f/bin/security"
  chmod +x "$T/f/bin/xcodes" "$T/f/bin/security"
  out=$(env HOME="$T/f/home" PATH="$T/f/bin:$PATH" APPS_ROOT="$T/f/apps" XCODES_BIN="$T/f/bin/xcodes" \
          XCODE_RELEASES_FILE="$T/f/releases.json" "$BASH4" "$ROOT/scripts/fetch-installers.sh" --no-manual \
          --host testhost --only "$DEST" "$T/f/manifest/app-sources.json" "$T/f/cache" 2>&1 < /dev/null) || true
  is "fetch: an .aea from xcodes lands in the cache under the entry's name" \
     "$(LC_ALL=C head -c 4 "$T/f/cache/$DEST" 2>/dev/null)" "AEA1"
  case "$out" in *"Apple Encrypted Archive"*) r=said ;; *) r="$out" ;; esac
  is "fetch: and the run says which archive it was" "$r" "said"
else
  echo "SKIP: the fetch run (no bash 4+ or no jq)"; skipped=1
fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
# A skipped section is not a pass.
[ "${skipped:-0}" -eq 0 ] || exit 77
