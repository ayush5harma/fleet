#!/usr/bin/env bash
# The installer trust boundary (security review r3, H1 and H2, 2026-12-05):
# scripts/lib/installer-trust.sh and the record handling in
# scripts/install-apps.sh.
#
#   bash test/installer-trust/run-all.sh
#
# H2, authenticity: a vendor installer whose entry declares neither a team nor
# a sha256 is refused, so is a malformed one and a "run" entry with no team;
# a pin that does not match is refused; a pkg must be a Developer ID Installer
# of the declared team and pass Gatekeeper; an app must pass the
# Apple-anchored requirement naming the team, Gatekeeper, and report that
# TeamIdentifier; an embedded pkg on an image the user mounted is never
# trusted on the image's pin alone.
# H1, root-owned bytes and records: what is verified is a staged copy the
# cache cannot change afterwards; a record's app names must be plain bundle
# paths under APPS_ROOT with no symlink on the way; a root run imports a
# user record only for an entry the manifest still lists, takes its app
# names from "produces" and its uninstall argv from the manifest alone; a
# user-shell run never runs a recorded vendor uninstaller; a mas marker must
# name the manifest's id.
# "trust": "github-digest": only a github entry may use it; root reads the
# asset's digest from the releases API itself (curl -q, empty environment,
# https only) and refuses on a mismatch, a missing digest, no matching asset
# or no answer; a manifest sha256 wins.
#
# Everything is scratch: codesign, spctl and pkgutil are stubs driven by
# files under the scratch root, the "root" prefix is a stub that runs the
# command as the caller and accepts chown, and HOME, APPS_ROOT, the cache
# and the staging parent are under mktemp -d. No sudo, no /Applications.
# shellcheck disable=SC2034  # the globals set here are read by the sourced functions
set -u
if [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  for b in /run/current-system/sw/bin/bash /opt/homebrew/bin/bash; do
    [ -x "$b" ] && exec "$b" "$0" "$@"
  done
  echo "SKIP: needs bash 4+ (install-apps re-execs under one)"; exit 77
fi
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IA="$W/scripts/install-apps.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

mkdir -p "$T/bin" "$T/ctl" "$T/stage" "$T/cache/common" "$T/apps" "$T/home"
TEAM=ABCDE12345; OTHER=ZYXWV98765

# ── stubs ─────────────────────────────────────────────────────────────────
# codesign: --verify exits ctl/verify_rc; -dv prints ctl/team as the team.
# A verify with --strict=symlinks (everything but the sideband check) exits
# ctl/verify_lax_rc when that file exists.
cat >"$T/bin/codesign" <<EOF
#!/bin/sh
echo "codesign \$*" >>"$T/calls"
case "\$1" in
  --verify)
    case " \$* " in *" --strict=symlinks "*) [ -f "$T/ctl/verify_lax_rc" ] && exit "\$(cat "$T/ctl/verify_lax_rc")" ;; esac
    exit "\$(cat "$T/ctl/verify_rc" 2>/dev/null || echo 0)" ;;
  -dv) echo "Identifier=test.app"; echo "TeamIdentifier=\$(cat "$T/ctl/team")" ;;
esac
exit 0
EOF
cat >"$T/bin/spctl" <<EOF
#!/bin/sh
echo "spctl \$*" >>"$T/calls"
rc=\$(cat "$T/ctl/spctl_rc" 2>/dev/null || echo 0)
[ "\$rc" -eq 0 ] && echo "\${3}: accepted" || echo "\${3}: rejected"
exit "\$rc"
EOF
# pkgutil: prints ctl/pkg_out; exit ctl/pkg_rc.
cat >"$T/bin/pkgutil" <<EOF
#!/bin/sh
echo "pkgutil \$*" >>"$T/calls"
cat "$T/ctl/pkg_out" 2>/dev/null
exit "\$(cat "$T/ctl/pkg_rc" 2>/dev/null || echo 0)"
EOF
# The privilege prefix: runs the command as the caller; chown to root is the
# one step a scratch run cannot do, and the staging logic must not depend on
# its effect, only on its being asked for.
cat >"$T/bin/asroot" <<EOF
#!/bin/sh
if [ "\$1" = /usr/sbin/chown ]; then echo "chown \$2" >>"$T/calls"; exit 0; fi
exec "\$@"
EOF
# curl: the GitHub releases API. trust_github_digest runs it under env -i, so
# everything it needs is baked in: it records argv, answers ctl/gh_json and
# exits ctl/curl_rc.
cat >"$T/bin/curl" <<EOF
#!/bin/sh
echo "curl \$*" >>"$T/calls"
echo "env=\$(env | grep -cv '^PATH=\|^PWD=\|^SHLVL=\|^_=')" >>"$T/calls"
rc=\$(cat "$T/ctl/curl_rc" 2>/dev/null || echo 0)
[ "\$rc" -eq 0 ] && cat "$T/ctl/gh_json"
exit "\$rc"
EOF
cat >"$T/bin/xattr" <<EOF
#!/bin/sh
echo "xattr \$*" >>"$T/calls"
EOF
chmod +x "$T/bin/"*
export IT_CODESIGN="$T/bin/codesign" IT_SPCTL="$T/bin/spctl" IT_PKGUTIL="$T/bin/pkgutil" IT_STAGE_PARENT="$T/stage" IT_CURL="$T/bin/curl" IT_XATTR="$T/bin/xattr"

good_pkg() {   # good_pkg <team>: pkgutil's answer for a Developer ID Installer pkg
  printf 'Package "x.pkg":\n   Status: signed by a developer certificate issued by Apple for distribution\n   Notarization: trusted by the Apple notary service\n   Certificate Chain:\n    1. Developer ID Installer: Vendor Inc (%s)\n       Expires: 2030-01-01\n    2. Developer ID Certification Authority\n    3. Apple Root CA\n' "$1" >"$T/ctl/pkg_out"
  echo 0 >"$T/ctl/pkg_rc"
}
reset_ctl() { echo 0 >"$T/ctl/verify_rc"; rm -f "$T/ctl/verify_lax_rc"; echo 0 >"$T/ctl/spctl_rc"; echo "$TEAM" >"$T/ctl/team"; good_pkg "$TEAM"; : >"$T/calls"; }
stages() { find "$T/stage" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' '; }

# ── the functions under test ──────────────────────────────────────────────
# shellcheck disable=SC1090  # the file is written on the same line
fn() { awk -v f="$1" '$0 ~ "^"f"\\(\\) \\{" {p=1} p{print} /^\}/{if(p)exit}' "$IA" >"$T/fn.$1.sh"; . "$T/fn.$1.sh"; }
# shellcheck source=scripts/lib/installers.sh
. "$W/scripts/lib/installers.sh"
# shellcheck source=scripts/lib/installer-trust.sh
. "$W/scripts/lib/installer-trust.sh"
for f in manifest_field record_installed rec_apps import_user_records manifest_dests install_mas uninstall_app; do fn "$f"; done
ensure_sudo() { return 0; }
switch_host_app_clear() { :; }
# A root run drops to the user for every touch of the user's state; a
# scratch run cannot drop, so the stub records the call and runs it as is.
user_run() { printf '%s\n' "$*" >>"$T/user_run.calls"; "$@"; }
INSTALLER_PREFIX=("$T/bin/asroot")
APPS_ROOT="$T/apps"; HOST=ScratchHost; DRY_RUN=1
MANIFEST="$T/manifest.json"; CURRENT_DEST=common/Pinned.zip

printf 'zip bytes\n' >"$T/cache/common/Pinned.zip"
printf 'pkg bytes\n' >"$T/cache/common/Vendor.pkg"
printf 'dmg bytes\n' >"$T/cache/common/Vendor.dmg"
ZSHA=$(shasum -a 256 "$T/cache/common/Pinned.zip" | awk '{print $1}')
PSHA=$(shasum -a 256 "$T/cache/common/Vendor.pkg" | awk '{print $1}')
cat >"$MANIFEST" <<J
{ "apps": {
  "common/None.dmg":      { "produces": ["None.app"] },
  "common/BadTeam.dmg":   { "team_id": "abc" },
  "common/BadSha.zip":    { "sha256": "1234" },
  "common/RunPinned.dmg": { "sha256": "$ZSHA", "run": "Install.app" },
  "common/Teamed.dmg":    { "team_id": "$TEAM" },
  "common/RoleOnly.dmg":  { "pkg_team_id": "$TEAM" },
  "common/Xcode.xip":     { },
  "common/Pinned.zip":    { "sha256": "$ZSHA" },
  "common/WrongPin.zip":  { "sha256": "$PSHA" },
  "common/Vendor.pkg":    { "team_id": "$TEAM" },
  "common/PinnedPkg.pkg": { "sha256": "$PSHA" },
  "common/Vendor.dmg":    { "team_id": "$TEAM", "produces": ["Vendor.app"],
                            "uninstall": ["/usr/bin/true", "--from-manifest"] },
  "common/Pick.dmg":      { "team_id": "$TEAM" },
  "common/Tool.mas":      { "mas_id": "123456" },
  "ScratchHost/Loose.zip":{ "sha256": "$ZSHA" },
  "common/Gh.dmg":        { "resolver": "github", "repo": "owner/app", "asset": "^App-[0-9.]+-arm64\\\\.dmg$",
                            "trust": "github-digest", "produces": ["App.app"] },
  "common/GhPinned.dmg":  { "resolver": "github", "repo": "owner/app", "asset": "^App-[0-9.]+-arm64\\\\.dmg$",
                            "trust": "github-digest", "sha256": "$ZSHA" },
  "common/GhDirect.dmg":  { "resolver": "direct", "url": "https://example.com/App.dmg", "trust": "github-digest",
                            "repo": "owner/app", "asset": "^App-[0-9.]+-arm64\\\\.dmg$" },
  "common/GhBadRepo.dmg": { "resolver": "github", "repo": "owner/app/../x", "asset": "x", "trust": "github-digest" },
  "common/GhRun.dmg":     { "resolver": "github", "repo": "owner/app", "asset": "x", "trust": "github-digest", "run": "Install.app" },
  "common/OddTrust.dmg":  { "trust": "whatever" }
} }
J

echo "================ 1. rule 1's precondition: no team and no pin is refused"
out=$(trust_policy common/None.dmg x.dmg); rc=$?
is   "neither key: refused"                  "$rc" 1
says "  and it says what to add"             "$out" 'declares neither "team_id" nor "sha256"'
out=$(trust_policy common/BadTeam.dmg x.dmg); rc=$?
is   "a malformed team_id: refused"          "$rc" 1
says "  and it names the key"                "$out" '"team_id" is not a ten-character Apple Developer Team ID'
out=$(trust_policy common/BadSha.zip x.zip); rc=$?
is   "a malformed sha256: refused"           "$rc" 1
out=$(trust_policy common/RunPinned.dmg x.dmg); rc=$?
is   "a run entry pinned but with no team: refused" "$rc" 1
says "  and it says why"                     "$out" 'runs a vendor installer app ("run") but declares no team'
trust_policy common/Teamed.dmg x.dmg >/dev/null; is "a team alone passes" "$?" 0
trust_policy common/Pinned.zip x.zip >/dev/null; is "a pin alone passes" "$?" 0
trust_policy common/RoleOnly.dmg x.dmg >/dev/null; is "a per-role team key passes" "$?" 0
trust_policy common/Xcode.xip x.xip >/dev/null; is "an xip is outside the rule" "$?" 0

echo "================ 2. a pin: the bytes must match, nothing else is asked"
reset_ctl
trust_prepare common/Pinned.zip "$T/cache/common/Pinned.zip" >/dev/null; rc=$?
is   "a matching zip passes"                 "$rc" 0
is   "  and is pinned"                       "$CURRENT_PINNED" 1
is   "  a user-shell zip is not staged"      "$TRUST_FILE" "$T/cache/common/Pinned.zip"
is   "  no signature tool ran"               "$(wc -l <"$T/calls" | tr -d ' ')" 0
trust_app_gate "$T/apps/Any.app" >/dev/null; is "  the app gate passes pinned bytes" "$?" 0
cp "$T/cache/common/Pinned.zip" "$T/cache/common/WrongPin.zip"
out=$(trust_prepare common/WrongPin.zip "$T/cache/common/WrongPin.zip"); rc=$?
is   "a mismatching pin: refused"            "$rc" 1
says "  and it says so"                      "$out" "does not match its pinned sha256"

echo "================ 3. a pkg: staged, then checked as a Developer ID Installer of the team"
reset_ctl
trust_prepare common/Vendor.pkg "$T/cache/common/Vendor.pkg" >"$T/out" ; rc=$?
is   "a signed pkg of the team passes"       "$rc" 0
case "$TRUST_FILE" in "$T/stage"/install-apps-src.*/Vendor.pkg) ok "  the installer is handed the staged copy" ;; *) bad "  the installer is handed the staged copy (got $TRUST_FILE)" ;; esac
says "  pkgutil checked the staged copy"     "$(cat "$T/calls")" "pkgutil --check-signature $TRUST_FILE"
says "  and Gatekeeper assessed it"          "$(cat "$T/calls")" "spctl --assess --type install -vv $TRUST_FILE"
says "  the stage and the copy were given to root" "$(cat "$T/calls")" "chown root:wheel"
printf 'swapped after the check\n' >"$T/cache/common/Vendor.pkg"
is   "  a later write to the cache does not reach the staged copy" "$(cat "$TRUST_FILE")" "pkg bytes"
printf 'pkg bytes\n' >"$T/cache/common/Vendor.pkg"
trust_unstage
is   "  unstaging removes the stage"         "$(stages)" 0
good_pkg "$OTHER"
out=$(trust_prepare common/Vendor.pkg "$T/cache/common/Vendor.pkg"); rc=$?
is   "another team's pkg: refused"           "$rc" 1
says "  and it names the team wanted"        "$out" "not signed by a Developer ID Installer certificate of team $TEAM"
is   "  and leaves no stage"                 "$(stages)" 0
printf '   Status: signed by a certificate trusted by Mac OS X\n    1. Developer ID Installer: Vendor Inc (%s)\n' "$TEAM" >"$T/ctl/pkg_out"
trust_prepare common/Vendor.pkg "$T/cache/common/Vendor.pkg" >/dev/null; rc=$?
is   "a self-signed look-alike naming the team: refused" "$rc" 1
good_pkg "$TEAM"; echo 3 >"$T/ctl/spctl_rc"
out=$(trust_prepare common/Vendor.pkg "$T/cache/common/Vendor.pkg"); rc=$?
is   "Gatekeeper rejects it: refused"        "$rc" 1
says "  and it says so"                      "$out" "not accepted by Gatekeeper for install"
reset_ctl
trust_prepare common/PinnedPkg.pkg "$T/cache/common/Vendor.pkg" >/dev/null; rc=$?
is   "a pinned pkg passes on its bytes"      "$rc" 0
saysnt "  and pkgutil is not asked"          "$(cat "$T/calls")" "pkgutil"
trust_unstage
# A cache name that is a link: root following it would copy a file only root
# may read into the world-readable stage (fresh-context review, 2026-12-05).
printf 'root only\n' >"$T/secret"
mkdir -p "$T/cache/linked"; ln -s "$T/secret" "$T/cache/linked/Vendor.pkg"
out=$(trust_prepare common/Vendor.pkg "$T/cache/linked/Vendor.pkg" 2>&1); rc=$?
is   "a symlink in the cache: refused"       "$rc" 1
says "  and it says why"                     "$out" "is not a regular file; not staged"
is   "  and leaves no stage"                 "$(stages)" 0

echo "================ 4. root stages every vendor kind; a user shell a team-less image"
reset_ctl
trust_prepare common/Vendor.dmg "$T/cache/common/Vendor.dmg" >/dev/null
is   "user shell, a teamed dmg: mounted from the cache" "$TRUST_FILE" "$T/cache/common/Vendor.dmg"
trust_is_root() { return 0; }
trust_prepare common/Vendor.dmg "$T/cache/common/Vendor.dmg" >/dev/null
case "$TRUST_FILE" in "$T/stage"/install-apps-src.*) ok "root, a teamed dmg: staged" ;; *) bad "root, a teamed dmg: staged (got $TRUST_FILE)" ;; esac
trust_unstage
trust_prepare common/Pinned.zip "$T/cache/common/Pinned.zip" >/dev/null
case "$TRUST_FILE" in "$T/stage"/install-apps-src.*) ok "root, a pinned zip: staged, then hashed" ;; *) bad "root, a pinned zip: staged, then hashed (got $TRUST_FILE)" ;; esac
trust_unstage
unset -f trust_is_root
trust_is_root() { [ "${#INSTALLER_PREFIX[@]}" -eq 0 ]; }

echo "================ 5. an app: requirement, Gatekeeper, TeamIdentifier"
reset_ctl; CURRENT_TEAM="$TEAM"; CURRENT_PINNED=0; CURRENT_DEST=common/Vendor.dmg
mkdir -p "$T/src/Vendor.app"
out=$(trust_app_gate "$T/src/Vendor.app"); rc=$?
is   "a notarised app of the team passes"    "$rc" 0
says "  the requirement is Apple-anchored and names the team" "$(cat "$T/calls")" "-R=anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\""
says "  the check is deep and strict"        "$(cat "$T/calls")" "--verify --deep --strict"
echo 1 >"$T/ctl/verify_rc"
out=$(trust_app_gate "$T/src/Vendor.app"); rc=$?
is   "the requirement fails: refused"        "$rc" 1
says "  and it says so"                      "$out" "is not validly signed by Developer ID team $TEAM"
reset_ctl; echo 3 >"$T/ctl/spctl_rc"
out=$(trust_app_gate "$T/src/Vendor.app"); rc=$?
is   "Gatekeeper rejects it: refused"        "$rc" 1
says "  and it says so"                      "$out" "not accepted by Gatekeeper"
reset_ctl; echo "$OTHER" >"$T/ctl/team"
out=$(trust_app_gate "$T/src/Vendor.app"); rc=$?
is   "another TeamIdentifier: refused"       "$rc" 1
says "  and it names both"                   "$out" "signed by team '$OTHER', expected $TEAM"
CURRENT_TEAM=""; CURRENT_PINNED=0
out=$(trust_app_gate "$T/src/Vendor.app"); rc=$?
is   "no team and no pin: refused"           "$rc" 1

echo "================ 5b. Finder info outside the seal: passed, then removed from the copy"
# Google Chrome's own image, 2026-12-31: every file carries com.apple.FinderInfo,
# which only the sideband half of --strict objects to. No $(...) around the
# gate here: TRUST_SIDEBAND is a global the copy step reads.
reset_ctl; CURRENT_TEAM="$TEAM"; CURRENT_PINNED=0
echo 1 >"$T/ctl/verify_rc"; echo 0 >"$T/ctl/verify_lax_rc"
trust_app_gate "$T/src/Vendor.app" >"$T/out" 2>&1; rc=$?; out=$(cat "$T/out")
is   "strict fails on sideband data alone: passes" "$rc" 0
is   "  and the copy step is told"           "$TRUST_SIDEBAND" 1
says "  it says what it found"               "$out" "carries data outside its signature"
says "  the second check is strict in everything else and names the team" "$(cat "$T/calls")" "--verify --deep --strict=symlinks -R=anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\""
says "  Gatekeeper is still asked"           "$(cat "$T/calls")" "spctl --assess --type execute"
mkdir -p "$T/apps/.Vendor.app.incoming.1"; : >"$T/calls"; echo 0 >"$T/ctl/verify_rc"
out=$(trust_app_strip_sideband "$T/apps/.Vendor.app.incoming.1"); rc=$?
is   "the copy, Finder info removed, passes the full check" "$rc" 0
says "  Finder info is removed from the copy, links not followed" "$(cat "$T/calls")" "xattr -rsd com.apple.FinderInfo $T/apps/.Vendor.app.incoming.1"
says "  and the copy is checked deep and strict against the team" "$(cat "$T/calls")" "--verify --deep --strict -R=anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\" $T/apps/.Vendor.app.incoming.1"
echo 1 >"$T/ctl/verify_rc"
out=$(trust_app_strip_sideband "$T/apps/.Vendor.app.incoming.1"); rc=$?
is   "something else is outside the seal (a resource fork): refused" "$rc" 1
says "  and it says so"                      "$out" "not installed"
reset_ctl
trust_app_gate "$T/src/Vendor.app" >/dev/null 2>&1
is   "a clean app after it clears the flag"  "$TRUST_SIDEBAND" 0
: >"$T/calls"
out=$(trust_app_strip_sideband "$T/apps/.Vendor.app.incoming.1"); rc=$?
is   "  and its copy is left as it is"       "$rc:$(cat "$T/calls")" "0:"
echo 1 >"$T/ctl/verify_rc"; echo 1 >"$T/ctl/verify_lax_rc"
trust_app_gate "$T/src/Vendor.app" >"$T/out" 2>&1; rc=$?
is   "a broken seal fails both checks: refused" "$rc:$TRUST_SIDEBAND" "1:0"
says "  and it says so"                      "$(cat "$T/out")" "is not validly signed by Developer ID team $TEAM"

echo "================ 6. a pkg inside an image"
reset_ctl; CURRENT_DEST=common/Pick.dmg; CURRENT_PINNED=0
mkdir -p "$T/vol"; printf 'inner\n' >"$T/vol/Inner.pkg"
trust_embedded_pkg "$T/vol/Inner.pkg" 0 >/dev/null; rc=$?
is   "user-mounted, teamed: passes"          "$rc" 0
case "$TRUST_EMBEDDED" in "$T/stage"/install-apps-pkg.*/Inner.pkg) ok "  verified and installed from its own stage" ;; *) bad "  verified and installed from its own stage (got $TRUST_EMBEDDED)" ;; esac
trust_unstage_extra
is   "  the stage goes afterwards"           "$(stages)" 0
CURRENT_DEST=common/Pinned.zip; CURRENT_PINNED=1
out=$(trust_embedded_pkg "$T/vol/Inner.pkg" 0); rc=$?
is   "user-mounted, image pinned, no team: refused" "$rc" 1
says "  and it says why"                     "$out" "an embedded pkg needs a team"
trust_unstage_extra
trust_embedded_pkg "$T/vol/Inner.pkg" 1 >/dev/null; rc=$?
is   "root-staged pinned image, no team: passes" "$rc" 0
is   "  and installs it in place"            "$TRUST_EMBEDDED" "$T/vol/Inner.pkg"

echo "================ 7. the app names a record may carry"
for n in 'Foo.app' 'Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app' $'‎WhatsApp.app' 'Two Words.app'; do
  safe_app_rel "$n" && ok "accepted: $n" || bad "accepted: $n"
done
for n in '' '../Evil.app' 'a/../../Evil.app' '/etc/Evil.app' '.Foo.app.old.1' 'Foo.app/' 'a//Foo.app' 'Foo' 'Utilities/.hidden/Foo.app' $'Foo\n.app' $'Foo.app\napp=Bar.app'; do
  safe_app_rel "$n" && bad "refused: $(printf '%q' "$n")" || ok "refused: $(printf '%q' "$n")"
done
mkdir -p "$T/elsewhere/Victim.app" "$T/apps/Real"
ln -s "$T/elsewhere" "$T/apps/Linked"
ln -s "$T/elsewhere/Victim.app" "$T/apps/Victim.app"
app_path_unlinked "Real/Foo.app" && ok "a plain path is unlinked" || bad "a plain path is unlinked"
app_path_unlinked "Linked/Victim.app" && bad "a symlinked folder is refused" || ok "a symlinked folder is refused"
app_path_unlinked "Victim.app" && bad "a symlinked bundle is refused" || ok "a symlinked bundle is refused"
out=$(uninstall_app "Linked/Victim.app"); rc=$?
is   "uninstall_app refuses it"              "$rc" 1
says "  and says why"                        "$out" "not a plain bundle path under $APPS_ROOT"
out=$(uninstall_app "../elsewhere/Victim.app"); rc=$?
is   "uninstall_app refuses a path out of APPS_ROOT" "$rc" 1
[ -d "$T/elsewhere/Victim.app" ] && ok "  the target outside is untouched" || bad "  the target outside is untouched"

echo "================ 8. a mas marker names the manifest's id or nothing runs"
CURRENT_DEST=common/Tool.mas
printf 'mas_id=999\n' >"$T/cache/common/Tool.mas"
MAS_BIN="$T/bin/mas-should-not-run"
out=$(install_mas "$T/cache/common/Tool.mas"); rc=$?
is   "another id: refused"                   "$rc" 1
says "  and it names both ids"               "$out" "names App Store id 999, the manifest 123456"

echo "================ 9. a root run imports the user's records, never their commands"
USER_STATE_DIR="$T/home/.local/state/nix-app-installer"
STATE_DIR="$T/rootstate"; INSTALLED_DIR="$STATE_DIR/installed"; UNMANAGED_DIR="$STATE_DIR/unmanaged"
mkdir -p "$USER_STATE_DIR/installed" "$USER_STATE_DIR/unmanaged/removed" "$USER_STATE_DIR/unmanaged/owned" "$USER_STATE_DIR/unmanaged/seen" \
         "$INSTALLED_DIR" "$UNMANAGED_DIR/removed" "$UNMANAGED_DIR/owned" "$UNMANAGED_DIR/seen"
U="$USER_STATE_DIR/installed"
printf 'sha=%s\nfingerprint=fp1\napp=../../etc/Evil.app\napp=Other.app\nuninstall=["/bin/rm","-rf","/"]\n' "$ZSHA" >"$U/common__Vendor.dmg"
printf 'sha=not-a-sha\nfingerprint=fp2\napp=Loose.app\napp=../Escape.app\nuninstall=["/usr/bin/touch","%s/ran"]\n' "$T" >"$U/ScratchHost__Loose.zip"
printf 'sha=%s\nfingerprint=fp3\napp=Gone.app\nuninstall=["/usr/bin/touch","%s/ran"]\n' "$ZSHA" "$T" >"$U/common__Unlisted.dmg"
printf '2026-12-01\n' >"$USER_STATE_DIR/unmanaged/removed/Back.app"
printf '2026-12-01\n' >"$USER_STATE_DIR/unmanaged/owned/Store.app"
printf '2020-01-01\n' >"$USER_STATE_DIR/unmanaged/seen/Strike.app"
ROOT_STATE=1
: >"$T/user_run.calls"
out=$(import_user_records 2>&1)
R="$INSTALLED_DIR"
says "the user's records are read with the user's rights" "$(cat "$T/user_run.calls")" "/bin/cat -- $U/common__Vendor.dmg"
says "  and so are the markers"               "$(cat "$T/user_run.calls")" "/bin/ls -1 -- $USER_STATE_DIR/unmanaged/removed"
is   "names from a user record are marked as such" "$(grep -c '^apps_from=user$' "$R/ScratchHost__Loose.zip")" 1
is   "  names from produces are not"          "$(grep -c '^apps_from=' "$R/common__Vendor.dmg")" 0
is   "a listed entry is imported with its declared bundles" "$(sed -n 's/^app=//p' "$R/common__Vendor.dmg")" "Vendor.app"
is   "  its uninstall argv is the manifest's"  "$(sed -n 's/^uninstall=//p' "$R/common__Vendor.dmg")" '["/usr/bin/true","--from-manifest"]'
is   "  its sha is kept when it is one"       "$(sed -n 's/^sha=//p' "$R/common__Vendor.dmg")" "$ZSHA"
is   "an entry without produces keeps only the plain names" "$(sed -n 's/^app=//p' "$R/ScratchHost__Loose.zip")" "Loose.app"
is   "  and carries no uninstall argv"        "$(grep -c '^uninstall=' "$R/ScratchHost__Loose.zip")" 0
is   "  a malformed sha is not copied"        "$(sed -n 's/^sha=//p' "$R/ScratchHost__Loose.zip")" "imported"
[ -e "$R/common__Unlisted.dmg" ] && bad "an entry the manifest dropped is not imported" || ok "an entry the manifest dropped is not imported"
[ -f "$UNMANAGED_DIR/removed/Back.app" ] && ok "a removed/ marker comes along" || bad "a removed/ marker comes along"
[ -f "$UNMANAGED_DIR/owned/Store.app" ] && ok "an owned/ marker comes along" || bad "an owned/ marker comes along"
[ -e "$UNMANAGED_DIR/seen/Strike.app" ] && bad "a seen/ stamp does not (its clock restarts)" || ok "a seen/ stamp does not (its clock restarts)"
says "it says what it imported"               "$out" "imported the user-side record of common/Vendor.dmg"
touch -t 203001010000 "$R/common__Vendor.dmg"
printf 'sha=%s\nfingerprint=fp9\napp=Vendor.app\n' "$ZSHA" >"$U/common__Vendor.dmg"
import_user_records >/dev/null 2>&1
is   "a user record older than root's is not imported again" "$(sed -n 's/^fingerprint=//p' "$R/common__Vendor.dmg")" "fp1"
CURRENT_DEST=common/Vendor.dmg
record_installed common/Vendor.dmg "$ZSHA" $'line one\napp=Injected.app\nuninstall=["/bin/sh"]' Vendor.app
is   "a fingerprint cannot add lines to a record" "$(wc -l <"$R/common__Vendor.dmg" | tr -d ' ')" 4
is   "  it keeps only its first line"         "$(sed -n 's/^fingerprint=//p' "$R/common__Vendor.dmg")" "line one"
ROOT_STATE=0

echo "================ 9b. a vendor uninstaller runs once for each install"
fn vendor_uninstall; fn trash_refused_set; eval "$(grep '^trash_refused() ' "$IA")"
run_uninstaller() { echo "$1" >>"$T/uninstaller.calls"; return "${UN_RC:-0}"; }
: >"$T/uninstaller.calls"; DRY_RUN=0
V="$R/common__Vendor.dmg"
UN_RC=1; vendor_uninstall "$V"; is "one that fails is reported" "$?" 1
UN_RC=0; vendor_uninstall "$V"; vendor_uninstall "$V"; is "after one that worked, not again" "$(wc -l <"$T/uninstaller.calls" | tr -d ' ')" 2
trash_refused_set Vendor.app yes; trash_refused Vendor.app && ok "an app the Trash refused is remembered" || bad "an app the Trash refused is remembered"
record_installed common/Vendor.dmg "$ZSHA" fp Vendor.app
trash_refused Vendor.app && bad "  until it is installed again" || ok "  until it is installed again"
vendor_uninstall "$V"; is "  and then its uninstaller runs again" "$(wc -l <"$T/uninstaller.calls" | tr -d ' ')" 3

echo "================ 10. a user-shell run never runs a recorded vendor uninstaller"
H="$T/run10"; mkdir -p "$H/home/.local/state/nix-app-installer/installed" "$H/apps/Gone.app/Contents" "$H/cache/common"
printf 'sha=%s\nfingerprint=x\napp=Gone.app\nuninstall=["/usr/bin/touch","%s/ran"]\n' "$ZSHA" "$T" \
  >"$H/home/.local/state/nix-app-installer/installed/common__Unlisted.dmg"
printf '{ "apps": { "common/Pinned.zip": { "sha256": "%s" } }, "unmanaged": { "common": { "leave": [] }, "ScratchHost": { "mode": "report", "leave": ["Gone.app"] } } }\n' "$ZSHA" >"$H/manifest.json"
out=$(HOME="$H/home" APPS_ROOT="$H/apps" bash "$IA" --manifest "$H/manifest.json" --host ScratchHost "$H/cache" 2>&1); rc=$?
[ -e "$T/ran" ] && bad "the recorded argv did not run" || ok "the recorded argv did not run"
says "it defers the entry to root"            "$out" "its vendor uninstaller runs as root at the next switch"
[ -f "$H/home/.local/state/nix-app-installer/installed/common__Unlisted.dmg" ] && ok "  the record is kept" || bad "  the record is kept"
[ -d "$H/apps/Gone.app" ] && ok "  and the app is left in place" || bad "  and the app is left in place"

echo "================ 11. a whole run refuses an entry nothing authenticates"
H="$T/run11"; mkdir -p "$H/home" "$H/apps" "$H/cache/common"
cp "$T/cache/common/Pinned.zip" "$H/cache/common/Bare.zip"
printf '{ "apps": { "common/Bare.zip": { "produces": ["Bare.app"] } }, "unmanaged": { "common": { "leave": [] }, "ScratchHost": { "mode": "report", "leave": [] } } }\n' >"$H/manifest.json"
out=$(HOME="$H/home" APPS_ROOT="$H/apps" bash "$IA" --no-uninstall --manifest "$H/manifest.json" --host ScratchHost "$H/cache" 2>&1); rc=$?
is   "exit 1"                                 "$rc" 1
says "it says why"                            "$out" 'common/Bare.zip declares neither "team_id" nor "sha256"'
[ -f "$H/cache/common/Bare.zip" ] && ok "  the installer stays cached" || bad "  the installer stays cached"
[ -e "$H/home/.local/state/nix-app-installer/installed/common__Bare.zip" ] && bad "  and no record is written" || ok "  and no record is written"

echo "================ 12. \"trust\": \"github-digest\": root checks the bytes against GitHub's own digest"
# The third mode, for a GitHub release with no Developer ID (Photos Backup is
# ad-hoc signed and follows its newest release, 2026-12-05): root asks the
# releases API itself and compares the staged copy's sha256 with the asset's
# digest; no digest, no install.
reset_ctl; echo 0 >"$T/ctl/curl_rc"
# Section 6 runs one refusal in a $(...) subshell, so its extra stage is not
# in this shell's TRUST_EXTRA_STAGES; count this section's stages from zero.
rm -rf "${T:?}/stage/"*
DSHA=$(shasum -a 256 "$T/cache/common/Vendor.dmg" | awk '{print $1}')
cp "$T/cache/common/Vendor.dmg" "$T/cache/common/Gh.dmg"
gh_json() {   # gh_json <digest field or empty>: a release whose arm64 dmg carries it
  local d=""; [ -n "$1" ] && d=",\"digest\":\"$1\""
  printf '{"tag_name":"v1.2.0","assets":[{"name":"App-1.2.0-x86_64.dmg","digest":"sha256:%s"},{"name":"App-1.2.0-arm64.dmg"%s}]}\n' "$PSHA" "$d" >"$T/ctl/gh_json"
}
trust_policy common/Gh.dmg x.dmg >/dev/null; is "a github-digest release entry passes the policy" "$?" 0
out=$(trust_policy common/GhDirect.dmg x.dmg); rc=$?
is   "github-digest on a non-github entry: refused" "$rc" 1
says "  and it says what it needs"           "$out" 'needs a GitHub release entry'
trust_policy common/GhBadRepo.dmg x.dmg >/dev/null; is "github-digest with a malformed repo: refused" "$?" 1
out=$(trust_policy common/GhRun.dmg x.dmg); rc=$?
is   "github-digest does not authenticate an app that is RUN" "$rc" 1
out=$(trust_policy common/OddTrust.dmg x.dmg); rc=$?
is   "an unknown trust mode: refused"        "$rc" 1
says "  and it names the mode"               "$out" '"trust": "whatever" is not a trust mode'

gh_json "sha256:$DSHA"; : >"$T/calls"
trust_prepare common/Gh.dmg "$T/cache/common/Gh.dmg" >"$T/out"; rc=$?
is   "digest match: passes"                  "$rc" 0
is   "  and is pinned"                       "$CURRENT_PINNED" 1
says "  it says what it verified"            "$(cat "$T/out")" "Digest verified: Gh.dmg is the GitHub release asset (sha256 $DSHA)"
case "$TRUST_FILE" in "$T/stage"/install-apps-src.*/Gh.dmg) ok "  the staged copy is what was hashed and is handed on" ;; *) bad "  the staged copy is handed on (got $TRUST_FILE)" ;; esac
says "  root asked the releases API of the entry's repo" "$(cat "$T/calls")" "https://api.github.com/repos/owner/app/releases/latest"
says "  without reading a curlrc"            "$(cat "$T/calls")" "curl -q "
says "  https only, redirects included"      "$(cat "$T/calls")" "--proto =https --proto-redir =https"
says "  with an empty environment"           "$(cat "$T/calls")" "env=0"
trust_app_gate "$T/apps/App.app" >/dev/null; is "  the app gate passes digest-checked bytes" "$?" 0
trust_unstage

gh_json "sha256:$ZSHA"
out=$(trust_prepare common/Gh.dmg "$T/cache/common/Gh.dmg"); rc=$?
is   "digest mismatch: refused"              "$rc" 1
says "  and it says so"                      "$out" "does not match the digest GitHub publishes"
is   "  and leaves no stage"                 "$(stages)" 0
# The x86_64 twin's digest equals the cached bytes here: picking the wrong
# asset would pass, so this pins the asset regex as root's selector.
cp "$T/cache/common/Vendor.pkg" "$T/cache/common/Gh.dmg"; gh_json "sha256:$ZSHA"
trust_prepare common/Gh.dmg "$T/cache/common/Gh.dmg" >/dev/null; rc=$?
is   "  another asset's digest is never the one compared" "$rc" 1
cp "$T/cache/common/Vendor.dmg" "$T/cache/common/Gh.dmg"

gh_json ""
out=$(trust_prepare common/Gh.dmg "$T/cache/common/Gh.dmg"); rc=$?
is   "missing digest: refused"               "$rc" 1
says "  and it says why"                     "$out" "GitHub gave no sha256 digest for the release asset"
is   "  and leaves no stage"                 "$(stages)" 0
gh_json "md5:abc"
trust_prepare common/Gh.dmg "$T/cache/common/Gh.dmg" >/dev/null; is "a digest that is not sha256: refused" "$?" 1
printf '{"assets":[{"name":"Other.dmg","digest":"sha256:%s"}]}\n' "$DSHA" >"$T/ctl/gh_json"
trust_prepare common/Gh.dmg "$T/cache/common/Gh.dmg" >/dev/null; is "no asset matches the regex: refused" "$?" 1
gh_json "sha256:$DSHA"; echo 22 >"$T/ctl/curl_rc"
trust_prepare common/Gh.dmg "$T/cache/common/Gh.dmg" >/dev/null; is "the API unreachable: refused" "$?" 1
echo 0 >"$T/ctl/curl_rc"

cp "$T/cache/common/Pinned.zip" "$T/cache/common/GhPinned.dmg"; : >"$T/calls"
trust_prepare common/GhPinned.dmg "$T/cache/common/GhPinned.dmg" >/dev/null; rc=$?
is   "a manifest sha256 wins over the digest" "$rc" 0
saysnt "  and the API is not asked"          "$(cat "$T/calls")" "curl"
trust_unstage

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
