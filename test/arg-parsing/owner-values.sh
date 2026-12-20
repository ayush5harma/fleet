#!/usr/bin/env bash
# Values that were the maintainer's, written into public scripts, and are now
# read from where the owner declares them (review, 2026-12-13): the repository
# agentic-screens-install builds from, the address fresh-mac-vm clones, the
# flake fleet-init points a new flake at, and the bundle id of the iOS Claude
# for Safari export. The functions are cut out of the scripts and run; the
# installer runs whole, with a stub git. Every value here is invented, and
# nothing is fetched, built or signed.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
fn()  { awk -v n="$2" '$0 ~ "^" n "\\(\\) \\{" { p = 1 } p { print } p && /^}/ { exit }' "$1"; }

echo "================ 1. agentic-screens-install: the repository is the declared owner's"
R="$T/repo"; mkdir -p "$R/scripts" "$R/hosts" "$T/bin" "$T/home"
cp "$W/scripts/agentic-screens-install.sh" "$W/scripts/agentic-screens.pin" "$R/scripts/"; cp -R "$W/scripts/lib" "$R/scripts/lib"
printf '#!/bin/sh\necho "git $*" >> "$REC"\nexit 0\n' > "$T/bin/git"; chmod +x "$T/bin/git"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/xcrun"; chmod +x "$T/bin/xcrun"
as() {   # as [VAR=value ...]: the installer, no repository named, nothing real reachable
  : > "$T/rec"
  out="$(env -i HOME="$T/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" REC="$T/rec" TMPDIR="$T" SC_PATHS_ENV="$T/none.env" \
    AS_APP_ROOT="$T/apps" AS_BIN_DIR="$T/home/bin" AS_STATE_DIR="$T/state" AS_GIT="$T/bin/git" AS_XCRUN="$T/bin/xcrun" \
    AS_PGREP=/usr/bin/true LCS_DEFER_FILE="$T/home/defer" "$@" bash "$R/scripts/agentic-screens-install.sh" 2>&1)"; rc=$?
}
printf '{\n  repoUrl = "git@github.com:testowner/fleet.git";\n}\n' > "$R/hosts/owner.nix"
as
is   "with an owner file the installer asks for <owner>/agentic-screens" "$(grep -c 'testowner/agentic-screens' "$T/rec")" "1"
printf '{\n  repoUrl = "https://github.com/otherowner/fleet/";\n}\n' > "$R/hosts/owner.nix"
as
is   "an https address with a trailing slash gives its owner too" "$(grep -c 'otherowner/agentic-screens' "$T/rec")" "1"
as AS_REPO=chosen/thing
is   "AS_REPO wins" "$(grep -c 'chosen/thing' "$T/rec")" "1"
rm "$R/hosts/owner.nix"
as
is   "no owner file and no AS_REPO: skipped (75), not guessed" "$rc" "75"
says "and it says what to set"  "$out" "set AS_REPO, or declare repoUrl"
is   "nothing was fetched"      "$(wc -c < "$T/rec" | tr -d ' ')" "0"

echo "================ 2. fresh-mac-vm: the address the guest clones"
eval "$(fn "$W/scripts/fresh-mac-vm.sh" clone_url)"
# shellcheck disable=SC2034  # read by the clone_url cut out above
REPO="$T/repo"
printf '{ repoUrl = "git@github.com:testowner/fleet.git"; }\n' > "$R/hosts/owner.nix"
is   "FRESH_MAC_VM_CLONE_URL wins" "$(FRESH_MAC_VM_CLONE_URL=ssh://h/x.git clone_url)" "ssh://h/x.git"
if command -v nix >/dev/null 2>&1; then
  is "else the checkout's own repoUrl" "$(FRESH_MAC_VM_CLONE_URL="" clone_url)" "git@github.com:testowner/fleet.git"
  printf '{ }\n' > "$R/hosts/owner.nix"
  msg="$(FRESH_MAC_VM_CLONE_URL="" clone_url 2>&1 >/dev/null)"; rc=$?
  is   "with neither it fails" "$rc" "1"
  says "and says what to set"  "$msg" "FRESH_MAC_VM_CLONE_URL"
else
  echo "  SKIP  no nix to read the owner file with"; SKIPPED=1
fi

echo "================ 3. fleet-init: a new flake takes fleet from the template"
eval "$(fn "$W/scripts/fleet-init.sh" template_fleet_ref)"
TEMPLATE="$T/tpl"; mkdir -p "$TEMPLATE"
printf '{\n  inputs.fleet.url = "github:testowner/fleet";\n  outputs = _: {};\n}\n' > "$TEMPLATE/flake.nix"
is   "the reference is the template's"  "$(template_fleet_ref)" "github:testowner/fleet"
rm "$TEMPLATE/flake.nix"
is   "no template, no reference"        "$(template_fleet_ref)" ""
is   "no flake address is written in the script" "$(grep -c 'github:' "$W/scripts/fleet-init.sh")" "0"

echo "================ 4. claude-safari-ios-export: the bundle id of the profile"
chk() {   # chk <label-prefix> <bundle override> <profile appid>: prints refuse|accept
  # shellcheck disable=SC2034  # all four are read by the code cut out below
  ( SC_LABEL_PREFIX="$1" SAFARI_IOS_BUNDLE_ID="$2" profile_team=TEAM1234 profile_appid="$3"
    unset SAFARI_IOS_BUNDLE_ID; [ -z "$2" ] || SAFARI_IOS_BUNDLE_ID="$2"; [ -n "$1" ] || unset SC_LABEL_PREFIX
    eval "$(awk '/^bundle_id=/ { p = 1 } p { print } p && /^fi$/ { exit }' "$W/scripts/claude-safari-ios-export.sh" | sed 's/exit 1/echo refuse; exit 0/')"
    echo accept ) 2>/dev/null
}
is   "the declared label prefix names the bundle"   "$(chk org.testowner '' TEAM1234.org.testowner.claude-safari)" "accept"
is   "another bundle id is refused"                 "$(chk org.testowner '' TEAM1234.org.other.claude-safari)" "refuse"
is   "SAFARI_IOS_BUNDLE_ID wins over the prefix"    "$(chk org.testowner com.chosen.app TEAM1234.com.chosen.app)" "accept"
is   "a wildcard profile is always accepted"       "$(chk '' '' 'TEAM1234.*')" "accept"
is   "with no prefix and no override only a wildcard is"  "$(chk '' '' TEAM1234.org.testowner.claude-safari)" "refuse"
is   "no bundle id is written in the script"       "$(grep -c 'com\.[a-z]*\.claude-safari' "$W/scripts/claude-safari-ios-export.sh")" "0"

echo
echo "owner-values: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
[ -z "${SKIPPED:-}" ] || exit 77
