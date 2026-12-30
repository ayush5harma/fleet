#!/usr/bin/env bash
# bootstrap's App Store step asks which `mas` apps this Mac still lacks. A
# Mac's own apps live in hosts/<host>/app-sources.json since 2026-12-03, so
# the question has to read that file beside the shared manifest: an App Store
# app declared for one Mac alone would otherwise never be asked for, and the
# step would report "done" with the app missing.
#
# The function is cut out of the real bootstrap.sh and run against a scratch
# checkout; `scutil` is a stub that names the Mac.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
command -v jq >/dev/null 2>&1 || { echo "  SKIP  no jq on PATH"; exit 77; }

# The function and the helpers it reads the manifests through; a one-line one
# ends on its own line.
for f in jq_c own_flake manifest_host shared_manifest user_layer manifest_part manifest_merged mas_apps_missing; do
  awk -v f="$f() {" 'index($0, f) == 1 { p = 1; print; if ($0 !~ /\{[[:space:]]*(#.*)?$/) exit; next }
                     p { print } p && /^}/ { exit }' "$W/scripts/bootstrap.sh"
done > "$T/fn.sh"
# The two one-line helpers the skip list is read through.
grep -E '^(declared|app_skipped)\(\)' "$W/scripts/bootstrap.sh" >> "$T/fn.sh"
grep -q '^mas_apps_missing() {' "$T/fn.sh" || { bad "mas_apps_missing is no longer a function of bootstrap.sh"; exit 1; }
mkdir -p "$T/bin" "$T/repo/hosts/alpha" "$T/repo/hosts/beta"
printf '#!/bin/sh\necho "${STUB_HOST:-alpha}"\n' > "$T/bin/scutil"; chmod +x "$T/bin/scutil"
# Bundle names nothing installs, so "missing" is true on any Mac.
cat > "$T/repo/app-sources.json" <<'JSON'
{ "apps": {
    "common/Shared.mas": { "resolver": "mas", "produces": ["Zz Shared Fixture.app"] },
    "common/Plain.dmg":  { "url": "https://example.com/p.dmg", "produces": ["Zz Plain Fixture.app"] } } }
JSON
cat > "$T/repo/hosts/alpha/app-sources.json" <<'JSON'
{ "apps": {
    "Own.mas":  { "resolver": "mas", "produces": ["Zz Own Fixture.app"] },
    "Own.dmg":  { "url": "https://example.com/o.dmg", "produces": ["Zz OwnDmg Fixture.app"] } } }
JSON
cat > "$T/repo/hosts/beta/app-sources.json" <<'JSON'
{ "apps": { "Other.mas": { "resolver": "mas", "produces": ["Zz Other Fixture.app"] } } }
JSON
: > "$T/paths.env"
missing() { PATH="$T/bin:$PATH" REPO="$T/repo" STUB_HOST="$1" STATUS_PATHS_ENV="$T/paths.env" bash -c '. "$0"; mas_apps_missing | LC_ALL=C sort | tr "\n" "|"' "$T/fn.sh"; }

is "the shared App Store app and this Mac's own" "$(missing alpha)" "Zz Own Fixture.app|Zz Shared Fixture.app|"
is "another Mac gets its own, not this one's" "$(missing beta)" "Zz Other Fixture.app|Zz Shared Fixture.app|"
is "a Mac with no file of its own: the shared one" "$(missing gamma)" "Zz Shared Fixture.app|"
# An entry the Mac skips (sc.apps.skip, as paths.env records it) is not asked
# for: no switch installs it, so the step could never be done.
printf "SC_APPS_SKIP='Shared'\n" > "$T/paths.env"
is "a skipped App Store app is not asked for (by stem)" "$(missing alpha)" "Zz Own Fixture.app|"
printf "SC_APPS_SKIP='Other Own.mas'\n" > "$T/paths.env"
is "  nor one skipped by its file name" "$(missing alpha)" "Zz Shared Fixture.app|"
: > "$T/paths.env"
is "  and with nothing skipped both are asked for again" "$(missing alpha)" "Zz Own Fixture.app|Zz Shared Fixture.app|"
jq '.apps["gamma/Legacy.mas"] = { "resolver": "mas", "produces": ["Zz Legacy Fixture.app"] }' "$T/repo/app-sources.json" > "$T/x" && mv "$T/x" "$T/repo/app-sources.json"
is "an entry the root still lists for a host is read too" "$(missing gamma)" "Zz Legacy Fixture.app|Zz Shared Fixture.app|"
printf '{ "apps": ' > "$T/repo/hosts/alpha/app-sources.json"
is "a host file that does not parse does not hide the shared app" "$(missing alpha)" "Zz Shared Fixture.app|"

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
