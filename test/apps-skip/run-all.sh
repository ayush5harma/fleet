#!/usr/bin/env bash
# sc.apps.skip: the apps of the manifest a Mac does not take (issue #301,
# round 3). Nix renders the list into paths.env as SC_APPS_SKIP; every
# installer script reads the manifest through merge_manifest_layers
# (scripts/lib/installers.sh), which drops a skipped entry there, so the
# fetch, the install and the weekly pre-fetch all agree without each one
# learning the option.
#
# What must hold, and why:
#   - a skipped entry is gone from .apps (nothing fetched, nothing installed)
#     whether it is named by its file stem ("Gemini"), its file ("Gemini.dmg")
#     or its full key ("common/Gemini.dmg"), in the root or a host's file;
#   - its bundles join the leave list, and its key is listed in .skipped,
#     which install-apps' phase 2 counts as expected: skipping an app means
#     the flake stops managing it, never that it trashes a copy already on
#     the Mac (a removed entry is uninstalled; a skipped one is left alone);
#   - SC_APPS_SKIP in the environment wins over paths.env, and an empty list
#     leaves the manifest exactly as it was;
#   - xcode-signin offers no sign-in for a skipped Xcode.
#   - an installer a skipped app left in the cache is removed, not refused.
# Scratch roots only: no installer runs. install-apps runs with --dry-run and
# a scratch HOME, and once for real with --no-uninstall on a cache that holds
# only a skipped app's file, so there is nothing for it to install.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | head -3))" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }

command -v jq >/dev/null 2>&1 || { echo "  SKIP  no jq on PATH"; exit 77; }

D="$T/repo"; mkdir -p "$D/hosts/testhost"
cat > "$D/app-sources.json" <<'EOF'
{
  "_comment": ["kept"],
  "apps": {
    "common/Gemini.dmg":  { "url": "https://example.com/g.dmg", "produces": ["Gemini.app"] },
    "common/Zoom.pkg":    { "url": "https://example.com/z.pkg", "produces": ["zoom.us.app"] },
    "common/Xcode_27_beta.xip": { "resolver": "xcodes", "channel": "prerelease", "produces": ["Xcode.app"] },
    "common/Keep.dmg":    { "url": "https://example.com/k.dmg", "produces": ["Keep.app"] }
  },
  "unmanaged": { "common": { "leave": ["Other.app"] }, "testhost": { "mode": "uninstall", "leave": [] } }
}
EOF
cat > "$D/hosts/testhost/app-sources.json" <<'EOF'
{ "apps": { "Local.dmg": { "url": "https://example.com/l.dmg", "produces": ["Local.app"] } } }
EOF
: > "$T/paths.env"
export SC_PATHS_ENV="$T/paths.env"

# merge: what fetch-installers and install-apps do first. Prints the merged
# manifest's path ("-" when it was left alone).
merge() {
  ( # shellcheck disable=SC1091
    . "$W/scripts/lib/installers.sh"
    MANIFEST="$D/app-sources.json"; MERGED_MANIFEST=""
    merge_manifest_layers 2>"$T/err" || exit 1
    cp "$MANIFEST" "$T/merged.json"; [ -z "$MERGED_MANIFEST" ] || rm -f "$MERGED_MANIFEST"
    echo ok )
}
q() { jq -r "$1" "$T/merged.json"; }

echo "== no skip list: the merge is what it was"
unset SC_APPS_SKIP
merge >/dev/null
is "every app kept" "$(q '.apps | keys | join(",")')" "common/Gemini.dmg,common/Keep.dmg,common/Xcode_27_beta.xip,common/Zoom.pkg,testhost/Local.dmg"
is "no .skipped key" "$(q 'has("skipped")')" "false"

echo "== skipped through paths.env, by stem, file and full key"
printf 'SC_APPS_SKIP="Gemini Zoom.pkg testhost/Local.dmg"\n' > "$T/paths.env"
merge >/dev/null
is "skipped entries gone" "$(q '.apps | keys | join(",")')" "common/Keep.dmg,common/Xcode_27_beta.xip"
is "listed as skipped" "$(q '.skipped | sort | join(",")')" "common/Gemini.dmg,common/Zoom.pkg,testhost/Local.dmg"
is "their bundles are left alone" "$(q '.unmanaged.common.leave | sort | join(",")')" "Gemini.app,Local.app,Other.app,zoom.us.app"
is "the rest of the file is kept" "$(q '._comment[0]')" "kept"

echo "== the environment wins over paths.env"
SC_APPS_SKIP="Keep" merge >/dev/null
is "only Keep skipped" "$(q '.skipped | join(",")')" "common/Keep.dmg"
SC_APPS_SKIP="" merge >/dev/null
is "an empty list skips nothing" "$(q 'has("skipped")')" "false"

echo "== a name that matches nothing is reported, not fatal"
SC_APPS_SKIP="NoSuchApp" merge >/dev/null; rc=$?
is "merge still succeeds" "$rc" "0"
has "the unknown name is named" "$(cat "$T/err")" "NoSuchApp"

echo "== install-apps keeps a skipped app it installed earlier"
mkdir -p "$T/home/.local/state/nix-app-installer/installed" "$T/cache/common"
# The installed copy lives in a scratch Applications folder: phase 2 says
# "(already gone)" instead of "would trash" when the bundle is missing, so
# reading the runner's own /Applications made the control depend on the Mac.
mkdir -p "$T/Applications/Gemini.app"
cat > "$T/home/.local/state/nix-app-installer/installed/common__Gemini.dmg" <<'EOF'
sha=abc
fingerprint=x
app=Gemini.app
EOF
out=$(SC_APPS_SKIP="Gemini" HOME="$T/home" APPS_ROOT="$T/Applications" bash "$W/scripts/install-apps.sh" --dry-run \
  --manifest "$D/app-sources.json" --host testhost "$T/cache" 2>&1)
hasnt "a skipped app is not trashed" "$out" "would trash: Gemini.app"
# The control: the same record with the entry REMOVED is an orphan, and
# phase 2 trashes it. Without it the assertion above could pass vacuously.
jq 'del(.apps["common/Gemini.dmg"])' "$D/app-sources.json" > "$T/removed.json"
out=$(SC_APPS_SKIP="" HOME="$T/home" APPS_ROOT="$T/Applications" bash "$W/scripts/install-apps.sh" --dry-run \
  --manifest "$T/removed.json" --host testhost "$T/cache" 2>&1)
has "a removed entry still is (control)" "$out" "would trash: Gemini.app"

echo "== an installer already in the cache when its app is skipped"
# Measured 2026-12-31: an App Store app was skipped while its queued marker
# sat in the cache. The entry was gone from the manifest, so the install was
# refused ("the manifest none"), the step failed, and bootstrap ran the
# switch again, for good. A skipped app's installer is not this run's: it is
# said once and removed, and a skipped app is still not a failure.
mkdir -p "$T/cache2/common" "$T/cache2/.stamps" "$T/home2" "$T/Applications2"
printf 'mas_id=4242\n' > "$T/cache2/common/Store.mas"
: > "$T/cache2/.stamps/common__Store.mas"
jq '.apps["common/Store.mas"] = { "resolver": "mas", "mas_id": "4242", "produces": ["Store.app"] }' "$D/app-sources.json" > "$T/store.json"
mkdir -p "$T/repo2"; cp "$T/store.json" "$T/repo2/app-sources.json"
out=$(SC_APPS_SKIP="Store" HOME="$T/home2" APPS_ROOT="$T/Applications2" bash "$W/scripts/install-apps.sh" --dry-run \
  --no-uninstall --manifest "$T/repo2/app-sources.json" --host testhost "$T/cache2" 2>&1); rc=$?
is  "dry run: no failure" "$rc" "0"
has "  it says what it would do" "$out" "Store.mas: its app is skipped (sc.apps.skip); would be removed from the cache"
has "  and counts no failure" "$out" " 0 failed"
[ -f "$T/cache2/common/Store.mas" ] && ok "  a dry run removes nothing" || bad "  a dry run removes nothing"
out=$(SC_APPS_SKIP="Store" HOME="$T/home2" APPS_ROOT="$T/Applications2" bash "$W/scripts/install-apps.sh" \
  --no-uninstall --manifest "$T/repo2/app-sources.json" --host testhost "$T/cache2" 2>&1); rc=$?
is  "a real run: no failure" "$rc" "0"
has "  it says so" "$out" "Store.mas: its app is skipped (sc.apps.skip); removed from the cache"
hasnt "  nothing is refused" "$out" "not installed"
[ -e "$T/cache2/common/Store.mas" ] || [ -e "$T/cache2/.stamps/common__Store.mas" ] && bad "  the installer and its stamp are gone" || ok "  the installer and its stamp are gone"
# --keep and --adopt delete nothing: the file stays, and is still not installed.
for flag in --keep --adopt; do
  printf 'mas_id=4242\n' > "$T/cache2/common/Store.mas"
  out=$(SC_APPS_SKIP="Store" HOME="$T/home2" APPS_ROOT="$T/Applications2" bash "$W/scripts/install-apps.sh" "$flag" \
    --no-uninstall --manifest "$T/repo2/app-sources.json" --host testhost "$T/cache2" 2>&1); rc=$?
  is  "$flag: no failure" "$rc" "0"
  [ -f "$T/cache2/common/Store.mas" ] && ok "  the file stays" || bad "  the file stays"
  has   "  it says the file is left" "$out" "Store.mas: its app is skipped (sc.apps.skip); left in the cache"
  hasnt "  and is not refused" "$out" "ERROR"
done
# The control: the same file with the app NOT skipped is this run's installer.
printf 'mas_id=4242\n' > "$T/cache2/common/Store.mas"
out=$(SC_APPS_SKIP="" HOME="$T/home2" APPS_ROOT="$T/Applications2" bash "$W/scripts/install-apps.sh" --dry-run \
  --no-uninstall --manifest "$T/repo2/app-sources.json" --host testhost "$T/cache2" 2>&1)
hasnt "not skipped: the installer stays this run's (control)" "$out" "its app is skipped"
[ -f "$T/cache2/common/Store.mas" ] && ok "  and stays in the cache" || bad "  and stays in the cache"

echo "== xcode-signin offers nothing for a skipped Xcode"
out=$(SC_APPS_SKIP="Xcode_27_beta" bash "$W/scripts/xcode-signin.sh" --check "$D/app-sources.json" "$T/cache" 2>&1); rc=$?
is "check passes with no Xcode entry" "$rc" "0"
hasnt "no Xcode offered" "$out" "Xcode_27_beta"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
