#!/usr/bin/env bash
# bootstrap.sh's download verification, Rosetta step, MDM lines, activation
# stamp, SSH seeding and first switch (issue #202, review F13, Linus L5/L9/L11),
# offline. Nothing real is installed: the functions are lifted out of the
# script verbatim and run against stubs for spctl, sysctl, pgrep, arch, sudo,
# softwareupdate and readlink that sit first on PATH, and the real script is
# driven only through --rosetta and --status with a scratch HOME. The one real
# call is spctl on a package this Mac already cached, so the fixture cannot
# drift from what macOS prints.
#
#   bash test/bootstrap/downloads-rosetta.sh
#
# What has to hold, because each is a quiet failure: a downloaded installer that
# does not match its pin must NEVER run (fail closed, and say why); a package
# not signed by the pinned Team ID must never reach `installer`; Rosetta is
# installed only when neither the daemon nor an x86_64 binary says it is there;
# `curl | sh` must not come back; a stale activation stamp is not "managed";
# an interrupted SSH seed never leaves a loose key; and the first switch is
# nix-switch --no-update, like every later one.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BS="$W/scripts/bootstrap.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; SKIP=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
skip(){ SKIP=$((SKIP+1)); printf '  SKIP  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
lacks(){ case "$2" in *"$3"*) bad "$1 (found '$3' in: $2)" ;; *) ok "$1" ;; esac; }

echo "== static: the unverified paths are gone =="
if grep -nE 'curl[^|]*\|[[:space:]]*(ba)?sh' "$BS" | grep -v '^[0-9]*:[[:space:]]*#' >/dev/null; then bad "no curl | sh remains"; else ok "no curl | sh remains"; fi
nix_l=$(grep -n '^step_nix$' "$BS" | cut -d: -f1); ros_l=$(grep -n '^if \[ -n "${BOOTSTRAP_ROSETTA:-}" \]; then step_rosetta; fi$' "$BS" | cut -d: -f1)
clt_l=$(grep -n '^step_clt$' "$BS" | cut -d: -f1)
if [ -n "$ros_l" ] && [ "$clt_l" -lt "$ros_l" ] && [ "$ros_l" -lt "$nix_l" ]; then ok "Rosetta only when asked for, after the CLT and before Nix"; else bad "Rosetta only when asked for, after the CLT and before Nix"; fi
if grep -q '^step_rosetta$' "$BS"; then bad "nothing installs Rosetta unasked"; else ok "nothing installs Rosetta unasked"; fi
v_l=$(grep -n 'verify_pkg_signature "\$pkg"' "$BS" | cut -d: -f1); i_l=$(grep -n 'sudo installer -pkg' "$BS" | cut -d: -f1)
if [ -n "$v_l" ] && [ "$v_l" -lt "$i_l" ]; then ok "the Drive pkg is verified before installer runs"; else bad "the Drive pkg is verified before installer runs"; fi
if grep -q 'BOOTSTRAP_NIX_INSTALLER' "$BS"; then bad "the environment cannot replace the Nix pin or its hash"; else ok "the environment cannot replace the Nix pin or its hash"; fi
if grep -nE 'uname -m' "$BS" | grep -v '^[0-9]*:[[:space:]]*#' >/dev/null; then bad "no uname -m arch test (wrong under Rosetta)"; else ok "no uname -m arch test (wrong under Rosetta)"; fi
if grep -q 'darwin-rebuild" -- switch' "$BS"; then bad "no separate darwin-rebuild first switch"; else ok "no separate darwin-rebuild first switch"; fi
mdm_bs=$(sed -n 's/^MDM_PROFILE_NAME="\(.*\)"$/\1/p' "$BS")
mdm_fl=$(sed -n 's|^ *mdmProfile *= *"\${icloud}/\${cloud.bootstrap}/\(.*\)";$|\1|p' "$W/flake.nix")
is "bootstrap's MDM file name is flake.nix paths.mdmProfile's" "$mdm_bs" "$mdm_fl"

# Lift the functions out of the script, not a copy of them.
lift() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$BS"; }
{
  echo 'say() { printf "%s\n" "$*"; }; hdr() { printf "== %s ==\n" "$*"; }'
  echo 'ok() { printf "  [done] %s\n" "$*"; }; todo() { printf "  [    ] %s\n" "$*"; }'
  echo 'REPO=/scratch/repo'
  echo 'DRIVE_PKG_TEAM_ID=EQHXZ8M8AV; NIX_INSTALLER_VERSION=v0.0.0'
  echo "ACTIVATION_STAMP='$T/stamp'"
  for f in verify_sha256 verify_pkg_signature apple_silicon install_nix rosetta_ok step_rosetta managed ic_pick step_ssh; do lift "$f"; done
} > "$T/lib.sh"
for f in verify_sha256 verify_pkg_signature apple_silicon install_nix rosetta_ok step_rosetta managed ic_pick step_ssh; do
  grep -q "^$f() {" "$T/lib.sh" && ok "lifted $f" || bad "lifted $f"
done

STUBS="$T/stubs"; mkdir -p "$STUBS"; CALLS="$T/calls"; : > "$CALLS"
w() { printf '%s\n' "$2" > "$STUBS/$1"; chmod +x "$STUBS/$1"; }
w sysctl '[ "$*" = "-n hw.optional.arm64" ] && [ "${STUB_ARM64:-1}" = 1 ] && { echo 1; exit 0; }; exit 1'
w readlink '[ "$1" = /run/current-system ] && { printf "%s\n" "${STUB_CURRENT:-}"; exit 0; }; exec /usr/bin/readlink "$@"'
w pgrep 'echo "pgrep $*" >> "$CALLS"; exit "${STUB_PGREP:-1}"'
w arch  'echo "arch $*" >> "$CALLS"; exit "${STUB_ARCH:-1}"'
w sudo  'echo "sudo $*" >> "$CALLS"; "$@"'
w softwareupdate 'echo "softwareupdate $*" >> "$CALLS"; exit "${STUB_SWU_RC:-0}"'
w spctl 'printf "%s\n" "$STUB_SPCTL_OUT"; exit "${STUB_SPCTL:-0}"'
export CALLS

run() { env PATH="$STUBS:$PATH" HOME="$T/home" TMPDIR="$T/tmp" "$@"; }
mkdir -p "$T/home" "$T/tmp"
inlib() { run bash -c ". '$T/lib.sh'; $*" 2>&1; }

echo "== verify_sha256: exact match or refuse =="
printf 'payload\n' > "$T/blob"
good="$(/usr/bin/shasum -a 256 "$T/blob" | awk '{print $1}')"
out="$(inlib "verify_sha256 '$T/blob' '$good' 'a thing'; echo rc=\$?")"; says "a match passes" "$out" "rc=0"
out="$(inlib "verify_sha256 '$T/blob' '$(printf 0%.0s $(seq 64))' 'a thing'; echo rc=\$?")"
says "a mismatch is refused" "$out" "rc=1"; says "and names the label" "$out" "REFUSING to run a thing"
says "and shows both hashes" "$out" "$good"
out="$(inlib "verify_sha256 '$T/missing' '$good' 'a thing'; echo rc=\$?")"; says "a missing file is refused" "$out" "rc=1"

echo "== install_nix: download, verify the pin, only then run =="
printf '#!/bin/sh\necho "ran $*" >> "%s/ran"\n' "$T" > "$T/fake-installer"
fake="$(/usr/bin/shasum -a 256 "$T/fake-installer" | awk '{print $1}')"
rm -f "$T/ran"
out="$(inlib "NIX_INSTALLER_URL='file://$T/fake-installer'; NIX_INSTALLER_SHA256='$fake'; install_nix; echo rc=\$?")"
says "a matching installer runs" "$out" "rc=0"
is "with install --no-confirm" "$(cat "$T/ran" 2>/dev/null)" "ran install --no-confirm"
rm -f "$T/ran"
out="$(inlib "NIX_INSTALLER_URL='file://$T/fake-installer'; NIX_INSTALLER_SHA256='$(printf 1%.0s $(seq 64))'; install_nix; echo rc=\$?")"
says "a tampered installer is refused" "$out" "REFUSING to run the Nix installer v0.0.0"
says "install_nix returns non-zero" "$out" "rc=1"
if [ ! -e "$T/ran" ]; then ok "and it never ran"; else bad "and it never ran"; fi
is "no temp directory is left behind" "$(find "$T/tmp" -mindepth 1 | wc -l | tr -d ' ')" "0"
out="$(inlib "NIX_INSTALLER_URL='file://$T/nope'; NIX_INSTALLER_SHA256='$fake'; install_nix; echo rc=\$?")"
says "a failed download is reported" "$out" "Could not download"; says "and returns non-zero" "$out" "rc=1"
out="$(STUB_ARM64=0 inlib "NIX_INSTALLER_URL='file://$T/fake-installer'; NIX_INSTALLER_SHA256='$fake'; install_nix; echo rc=\$?")"
says "Intel is refused up front" "$out" "Apple Silicon"
pin="$(sed -n 's/^NIX_INSTALLER_SHA256="\(.*\)"$/\1/p' "$BS")"
is "the shipped pin is a 64-hex SHA-256" "$(printf '%s' "$pin" | grep -cE '^[0-9a-f]{64}$')" "1"

echo "== verify_pkg_signature: one spctl assessment, notarised, of that Team ID =="
# The shape macOS 27 prints for a notarised Developer ID Installer package,
# copied from `spctl -a -vv -t install NetBird.pkg` on 2026-10-21 with Google's
# identity in place of NetBird's.
GOOD_OUT='/tmp/G.pkg: accepted
source=Notarized Developer ID
origin=Developer ID Installer: Google LLC (EQHXZ8M8AV)'
vps() { STUB_SPCTL_OUT="$1" STUB_SPCTL="${2:-0}" inlib "verify_pkg_signature x.pkg EQHXZ8M8AV Drive; echo rc=\$?"; }
out="$(vps "$GOOD_OUT")"; says "Google's notarised package passes" "$out" "rc=0"
out="$(vps "${GOOD_OUT//EQHXZ8M8AV/ABCDE12345}")"
says "another Team ID is refused" "$out" "REFUSING to install Drive"; says "rc 1" "$out" "rc=1"
out="$(vps "${GOOD_OUT//Notarized Developer ID/Unnotarized Developer ID}" 3)"; says "an un-notarised package is refused" "$out" "rc=1"
out="$(vps "${GOOD_OUT//Installer:/Application:}")"; says "a Developer ID Application identity is refused" "$out" "rc=1"
out="$(vps '/tmp/x.pkg: rejected
source=no usable signature' 3)"; says "an unsigned package is refused" "$out" "rc=1"
out="$(vps "$GOOD_OUT" 3)"; says "a Gatekeeper rejection is refused whatever it prints" "$out" "rc=1"
# The real spctl, not the stub: a fixture that drifts from macOS fails here.
# The first cached package Gatekeeper calls a notarised Developer ID Installer
# one (the .stamps/ files are the cache's bookkeeping, not packages).
real_pkg="" real_team=""
while IFS= read -r p; do
  real_team="$(spctl -a -vv -t install "$p" 2>&1 | sed -n 's/^origin=Developer ID Installer: .*(\([A-Z0-9]*\))$/\1/p')"
  [ -n "$real_team" ] && { real_pkg=$p; break; }
done < <(find "$HOME/.cache/system-config/installers" -maxdepth 3 -name '*.pkg' -not -path '*/.stamps/*' 2>/dev/null | head -10)
if [ -n "$real_pkg" ]; then
  out="$(bash -c ". '$T/lib.sh'; verify_pkg_signature '$real_pkg' '$real_team' real; echo rc=\$?" 2>&1)"
  says "a real notarised package on this Mac passes ($(basename "$real_pkg"), $real_team)" "$out" "rc=0"
  out="$(bash -c ". '$T/lib.sh'; verify_pkg_signature '$real_pkg' ZZZZZZZZZZ real; echo rc=\$?" 2>&1)"
  says "and the same package under another Team ID is refused" "$out" "rc=1"
else
  skip "real-package check: no notarised installer package cached under ~/.cache/system-config/installers"
fi

echo "== Rosetta: installed only when neither probe says it is there =="
: > "$CALLS"; out="$(STUB_PGREP=0 inlib "step_rosetta")"
says "oahd running: already installed" "$out" "installed"; lacks "softwareupdate is not called" "$(cat "$CALLS")" "softwareupdate"
: > "$CALLS"; out="$(STUB_PGREP=1 STUB_ARCH=0 inlib "step_rosetta")"
says "x86_64 true works: already installed" "$out" "installed"; lacks "softwareupdate is not called either" "$(cat "$CALLS")" "softwareupdate"
: > "$CALLS"; rm -f "$T/home/.rosetta-in"
out="$(STUB_PGREP=1 STUB_ARCH=1 inlib "step_rosetta")"
says "neither: it installs" "$(cat "$CALLS")" "sudo softwareupdate --install-rosetta --agree-to-license"
: > "$CALLS"; out="$(STUB_PGREP=1 STUB_ARCH=1 STUB_SWU_RC=1 inlib "step_rosetta; echo rc=\$?")"
says "a failed install is a todo, not a crash" "$out" "Rosetta did not install"; says "and the step returns 0" "$out" "rc=0"
out="$(STUB_ARM64=0 inlib "step_rosetta")"; says "Intel: not needed" "$out" "not needed"

echo "== managed: the stamp must name the CURRENT generation =="
mg() { STUB_CURRENT="$1" inlib "managed; echo rc=\$?"; }
rm -f "$T/stamp"; out="$(mg /nix/store/aaa-darwin-system)"; says "no stamp: not managed" "$out" "rc=1"
printf '/nix/store/aaa-darwin-system\n' > "$T/stamp"
out="$(mg /nix/store/aaa-darwin-system)"; says "a stamp naming the current generation: managed" "$out" "rc=0"
out="$(mg /nix/store/bbb-darwin-system)"; says "a stamp from an older generation: not managed" "$out" "rc=1"
out="$(mg '')"; says "no /run/current-system: not managed" "$out" "rc=1"
printf '/nix/store/aaa-darwin-system\nwarnings=0\n' > "$T/stamp"
out="$(mg /nix/store/aaa-darwin-system)"; says "a two-line stamp (#211's shape) still reads line 1" "$out" "rc=0"
: > "$T/stamp"; out="$(mg '')"; says "an empty stamp never matches an empty link" "$out" "rc=1"

echo "== step_ssh: atomic install, refreshed when iCloud's copy changes =="
IC="$T/ic-ssh"; SD="$IC/Documents/[90] System/SSH"; mkdir -p "$SD" "$T/sh"
printf 'priv-1\n' > "$SD/id_ed25519"; printf 'pub-1\n' > "$SD/id_ed25519.pub"; printf 'x\n' > "$SD/config"
ssh_run() { env PATH="$STUBS:$PATH" HOME="$T/sh" bash -c "ICLOUD='$IC'; ICLOUD_SYSTEM='$IC/Documents/[90] System'; . '$T/lib.sh'; step_ssh" 2>&1; }
out="$(ssh_run)"
is "the private key is copied" "$(cat "$T/sh/.ssh/id_ed25519" 2>/dev/null)" "priv-1"
is "at 0600" "$(/usr/bin/stat -f %Lp "$T/sh/.ssh/id_ed25519")" "600"
is "the public key at 0644" "$(/usr/bin/stat -f %Lp "$T/sh/.ssh/id_ed25519.pub")" "644"
if [ ! -e "$T/sh/.ssh/config" ]; then ok "config is the flake's, never copied"; else bad "config is the flake's, never copied"; fi
out="$(ssh_run)"; says "a second run: identical, nothing copied" "$out" "already present and identical"
printf 'priv-2\n' > "$SD/id_ed25519"
out="$(ssh_run)"
is "a changed iCloud key replaces the local one" "$(cat "$T/sh/.ssh/id_ed25519")" "priv-2"
is "still 0600" "$(/usr/bin/stat -f %Lp "$T/sh/.ssh/id_ed25519")" "600"
# Review r3, M6: the local key it replaced is kept beside it, still private.
bk="$(find "$T/sh/.ssh" -maxdepth 1 -name 'id_ed25519.pre-fleet.*' | head -1)"
is "the replaced local key is kept as id_ed25519.pre-fleet.<time>" "$(cat "$bk" 2>/dev/null)" "priv-1"
is "  at 0600" "$(/usr/bin/stat -f %Lp "$bk" 2>/dev/null)" "600"
says "  and the run says so" "$out" "kept this Mac's own ~/.ssh/id_ed25519"
rm -f "$T/sh/.ssh/"*.pre-fleet.*
printf 'touch /tmp/ran\n' > "$SD/rc"; printf 'PATH=/tmp\n' > "$SD/environment"
out="$(ssh_run)"
if [ ! -e "$T/sh/.ssh/rc" ] && [ ! -e "$T/sh/.ssh/environment" ]; then ok "sshd's rc and environment are never seeded"; else bad "sshd's rc and environment are never seeded"; fi
rm -f "$SD/rc" "$SD/environment"
printf 'loose\n' > "$T/sh/.ssh/id_ed25519"; chmod 644 "$T/sh/.ssh/id_ed25519"
out="$(ssh_run)"
is "a truncated or loose leftover is repaired, not skipped" "$(/usr/bin/stat -f %Lp "$T/sh/.ssh/id_ed25519") $(cat "$T/sh/.ssh/id_ed25519")" "600 priv-2"
is "no temp file left in ~/.ssh" "$(find "$T/sh/.ssh" -name '.*.tmp' | wc -l | tr -d ' ')" "0"
rm -f "$T/sh/.ssh/id_ed25519.pub"; ln -s "$T/elsewhere" "$T/sh/.ssh/id_ed25519.pub"
out="$(ssh_run)"
if [ -L "$T/sh/.ssh/id_ed25519.pub" ] && [ ! -e "$T/elsewhere" ]; then ok "a symlinked key is left alone"; else bad "a symlinked key is left alone"; fi

echo "== do_switch: the first switch is nix-switch --no-update, with the picked host =="
FR="$T/fake-repo"; mkdir -p "$FR/scripts"
printf '#!/bin/bash\necho "args=$* host=$SC_HOST pwd=$PWD" > "%s/switch-called"\n' "$T" > "$FR/scripts/nix-switch.sh"
lift_sub() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\(" {p=1} p {print} p && /^\)/ {exit}' "$BS"; }
{ lift pick_host; grep '^fleet_has() ' "$BS"; lift find_fleet; lift need_fleet; lift_sub do_switch; } > "$T/sw.sh"
grep -q '^do_switch() (' "$T/sw.sh" && ok "lifted do_switch" || bad "lifted do_switch"
rm -f "$T/switch-called"
# have_nix is stubbed true: this case is a Mac with Nix, and the real probe
# would read the Mac the suite runs on (own-flake.sh has the case without).
env PATH="$STUBS:$PATH" bash -c "say() { :; }; have_nix() { :; }; REPO='$FR'; HOST=workhost; . '$T/sw.sh'; do_switch" >/dev/null 2>&1
is "do_switch runs nix-switch --no-update in the checkout for the picked host" "$(cat "$T/switch-called" 2>/dev/null)" "args=--no-update host=workhost pwd=$FR"

echo "== the real script: --rosetta, --status =="
H="$T/rh"; mkdir -p "$H/.local/bin"
for f in sysctl pgrep arch sudo softwareupdate spctl; do cp "$STUBS/$f" "$H/.local/bin/$f"; done
: > "$CALLS"
out="$(env HOME="$H" STUB_PGREP=1 STUB_ARCH=1 bash "$BS" --rosetta 2>&1)"
says "--rosetta runs the step" "$out" "== Rosetta 2 =="
says "and calls softwareupdate" "$(cat "$CALLS")" "softwareupdate --install-rosetta --agree-to-license"
out="$(env HOME="$H" STUB_PGREP=0 bash "$BS" --status 2>&1)"; says "--status reports Rosetta done" "$out" "[done] Rosetta 2"
out="$(env HOME="$H" STUB_PGREP=1 STUB_ARCH=1 bash "$BS" --status 2>&1)"; says "--status names the command that installs it" "$out" "--rosetta"; lacks "and a Mac without it has nothing left to do for it" "$out" "[todo] Rosetta"

w profiles 'echo "MDM enrollment: ${STUB_MDM:-No}"'
cp "$STUBS/profiles" "$H/.local/bin/profiles"
IC="$T/icloud"; mkdir -p "$IC/Documents/[03] Reference Docs"
# status <steps> [enrolled]: --status on a Mac that declares those hand-over
# steps (the seam BOOTSTRAP_HOST_STEPS; the role's name is not asked).
status() { env HOME="$H" ICLOUD="$IC" BOOTSTRAP_HOST_STEPS="$1" STUB_PGREP=0 STUB_MDM="${2:-No}" bash "$BS" --status 2>&1; }
out="$(status "")"; lacks "a Mac that declares no enrolment has no MDM line" "$out" "MDM"
out="$(status chrome-apps)"; lacks "... nor one that only builds Chrome apps" "$out" "MDM"
out="$(status mdm)"; says "enrolment declared, file absent: says it is not in iCloud" "$out" "MDM enrollment profile not found"
printf 'x\n' > "$IC/Documents/[03] Reference Docs/MDM Profile - enrollmentProfile.mobileconfig"
out="$(status mdm)"; says "declared, not enrolled: names the file to open" "$out" "MDM Profile - enrollmentProfile.mobileconfig"
out="$(status mdm,chrome-apps Yes)"; says "declared, enrolled: done" "$out" "[done] MDM enrollment profile"

printf '\ndownloads-rosetta.sh: %d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ]
