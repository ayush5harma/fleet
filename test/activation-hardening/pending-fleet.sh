#!/usr/bin/env bash
# What `pending` says about the fleet routing feature and the Atlassian single
# sign-in (2026-11-30): the agy accounts still to sign in, which Google account
# is which, `fleet doctor`'s last report (a hive not kept downloaded, an export
# older than a day, every other gap), the skills keep-list, and the one browser
# consent Atlassian needs. The REAL pending-setup.sh runs against a scratch
# HOME, a scratch paths.env and stub `fleet` / `agy-profile` commands, so
# nothing is read from the real Mac and nothing is run on it. `pending` must
# stay fast, network-free and silent when there is nothing to say, so every
# group below also asserts the silent case.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

H="$T/home"; CACHE="$H/.cache/system-config/fleet"; mkdir -p "$CACHE" "$H/.local/bin" "$T/bin"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/date-fail"
# A fleet and an agy-profile that exist (pending asks `command -v`), the second
# answering `list --json` from a fixture.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/fleet"
printf '#!/bin/sh\n[ "$1 $2" = "list --json" ] && cat "%s/agy.json"\n' "$T" > "$T/bin/agy-profile"
chmod +x "$T/bin/fleet" "$T/bin/agy-profile"
PATHS="$T/paths.env"
# SC_SYSTEM_REPO names the scratch clone section 4 builds: the report reads the
# declared checkout, never a guessed path under HOME.
paths() { printf "SC_FLEET='%s'\nSC_ANTIGRAVITY_CLI='%s'\nSC_HOST='TestMac'\nSC_ROLE='work'\nSC_SYSTEM_REPO='%s'\n" "$1" "${2:-1}" "$H/Github/system-config" > "$PATHS"; }
pend() { HOME="$H" SC_PATHS_ENV="$PATHS" PATH="$T/bin:$PATH" bash "$W/scripts/pending-setup.sh" 2>&1; }
now() { /bin/date +%s; }
doctor() {  # doctor <at> <checks json>
  printf '{"ok":false,"at":%s,"gaps":0,"warnings":0,"unknown":0,"checks":%s}\n' "$1" "$2" > "$CACHE/doctor.json"
}
agy() {
  printf '{"agy":[{"name":"primary","alias":"agy-primary","home":null,"automatic":false,"signed_in":%s,"expect_declared":%s,"pinned_identity":null},{"name":"secondary","alias":"agy-secondary","home":"/h/s","automatic":true,"signed_in":%s,"expect_declared":%s,"pinned_identity":null}]}\n' "$1" "$2" "$3" "$4" > "$T/agy.json"
}

echo "================ 1. the feature off: nothing about the fleet ================"
paths 0; agy false false false false; rm -f "$CACHE/doctor.json"
out="$(pend)"
saysnt "no agy item"                        "$out" "agy account"
saysnt "no doctor item"                     "$out" "fleet doctor"
saysnt "no keep-list item"                  "$out" "keep-list"
saysnt "no agy-profile doctor item"         "$out" "agy-profile doctor"

echo "================ 2. agy accounts ============================================="
paths 1
agy false false false false
out="$(pend)"
says  "a signed-out profile is named with its alias"  "$out" "agy account 'secondary' is not signed in"
says  "... and its command is the alias"              "$out" "agy-secondary    # sign in with the right Google account"
says  "... with the one Keychain dialog to cancel"    "$out" "Keychain Not Found"
saysnt "the primary (the real home) is not asked for here" "$out" "account 'primary'"
saysnt "no account is signed in, so no doctor item yet" "$out" "agy-profile doctor"
agy true true null true
saysnt "a probe that never answered is not a sign-in to ask for" "$(pend)" "is not signed in, so the fleet"
agy true false true false
out="$(pend)"
saysnt "signed in: no sign-in item"         "$out" "is not signed in, so the fleet"
says  "undeclared identities: confirm which is which" "$out" "confirm which Google account is the primary"
says  "... with the doctor command and where expect goes" "$out" "agy-profile doctor    # names each account (masked)"
says  "... naming this Mac's file"          "$out" "hosts/TestMac/default.nix"
agy true true true true
out="$(pend)"
saysnt "every expect declared: silent"      "$out" "agy-profile doctor"
saysnt "... and no sign-in item"            "$out" "is not signed in, so the fleet"
paths 1 0; agy false false false false
out="$(pend)"
saysnt "a host without agy is not asked to sign one in" "$out" "agy account"
paths 1

# A login whose check keeps timing out: the collector marks it in quota.json.
slow() { printf '{"accounts":[{"tool":"agy","account":"secondary","check_timeout":{"count":%s,"may_need_sign_in":%s}}]}\n' "$1" "$2" > "$CACHE/quota.json"; }
paths 1; agy true true true true
slow 2 false
saysnt "two timeouts in a row: nothing to do yet" "$(pend)" "may need sign-in"
slow 3 true
out="$(pend)"
says  "three in a row: the login is named"      "$out" "agy account 'secondary' has not answered 3 checks in a row: it may need sign-in"
says  "... with the command to check it"        "$out" "agy-profile run secondary"
paths 0
saysnt "... and nothing with the feature off"   "$(pend)" "may need sign-in"
paths 1; rm -f "$CACHE/quota.json"

echo "================ 3. fleet doctor's last report ================================"
agy true true true true
rm -f "$CACHE/doctor.json"
out="$(pend)"
says  "no report: one item, run the doctor"  "$out" "fleet doctor has not run in two days"
doctor "$(( $(now) - 200000 ))" '[]'
out="$(pend)"
says  "a report older than two days is the same item" "$out" "fleet doctor has not run in two days"
doctor "$(now)" '[{"id":"hive-files","status":"ok","detail":"fine"},{"id":"fleet-export","status":"ok","detail":"fine"}]'
out="$(pend)"
saysnt "a clean fresh report is silent"      "$out" "fleet doctor"
saysnt "... and says nothing about an erase" "$out" "Erase would lose"
doctor "$(now)" '[{"id":"hive-files","status":"warn","detail":"13 of 18 sampled hive files are online-only","where":"/Drive/Claude Hive"}]'
out="$(pend)"
says  "a hive not kept downloaded: the doctor's detail" "$out" "13 of 18 sampled hive files are online-only"
says  "... and the folder to mark Available offline"     "$out" 'open -R "/Drive/Claude Hive"'
doctor "$(now)" '[{"id":"fleet-export","status":"warn","detail":"the last fleet export is 3 days old"}]'
out="$(pend)"
says  "an export older than a day: the detail"  "$out" "the last fleet export is 3 days old"
says  "... and the command"                     "$out" "\$ fleet export"
saysnt "... not as an erase gap"                "$out" "Erase would lose: the last fleet export"
doctor "$(now)" '[{"id":"fleet-export","status":"gap","detail":"findings exist and no export has ever run"}]'
out="$(pend)"
says  "an export never run, with something to export, is an erase gap" "$out" "Erase would lose: findings exist and no export has ever run"
doctor "$(now)" '[{"id":"agy-homes","status":"gap","detail":"~/.agy-profiles/secondary is inside iCloud"},{"id":"x","status":"unknown","detail":"cannot list the hive from here"}]'
out="$(pend)"
says  "any other gap is an erase gap, with its detail" "$out" "Erase would lose: ~/.agy-profiles/secondary is inside iCloud"
saysnt "an unknown check is not a gap"                 "$out" "cannot list the hive from here"
# A launchd-free, network-free check: the doctor is read, never run.
printf '#!/bin/sh\ntouch "%s/fleet-was-run"\n' "$T" > "$T/bin/fleet"
pend >/dev/null
[ ! -e "$T/fleet-was-run" ] && ok "pending never runs fleet" || bad "pending ran fleet"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/fleet"

echo "================ 4. the skills keep-list ====================================="
doctor "$(now)" '[]'
mkdir -p "$H/Github/system-config/hosts/Other" "$H/Github/system-config/hosts/TestMac"
printf '{"always":{"skills":["a"]}}\n' > "$H/Github/system-config/claude-skills-keep.json"
printf '{"skills":{"x":1}}\n' > "$H/Github/system-config/hosts/Other/claude-skills-keep.json"
out="$(pend)"
says  "no file for this Mac (another Mac's does not count): the command from the checkout" "$out" "fleet skills-used --days 30 --write-keep-list hosts/TestMac/claude-skills-keep.json"
printf '{"skills":{"x":1}}\n' > "$H/Github/system-config/hosts/TestMac/claude-skills-keep.json"
out="$(pend)"
saysnt "a file for this Mac, outside Git (a copied tree): silent" "$out" "keep-list"
# A flake copies tracked files only: a file just written is not in the copy
# the switch builds, so the whole pack is still deployed until `git add`.
git -C "$H/Github/system-config" init -q
out="$(pend)"
says  "a file for this Mac that Git does not track: it says so" "$out" "keep-list for TestMac is not in Git"
says  "and prints the git add"               "$out" "git add hosts/TestMac/claude-skills-keep.json"
saysnt "and does not offer to write it again" "$out" "--write-keep-list"
git -C "$H/Github/system-config" add hosts/TestMac/claude-skills-keep.json
out="$(pend)"
saysnt "once added (not yet committed): silent" "$out" "keep-list"
rm -f "$H/Github/system-config/hosts/TestMac/claude-skills-keep.json"
out="$(pend)"
says  "tracked but deleted from the tree: the command again" "$out" "fleet skills-used --days 30 --write-keep-list hosts/TestMac/claude-skills-keep.json"
says  "the command ends in the git add"      "$out" "&& git add hosts/TestMac/claude-skills-keep.json"
rm -rf "$H/Github/system-config/.git"
rm -f "$H/Github/system-config/claude-skills-keep.json"
out="$(pend)"
saysnt "no shared keep-list at all: silent"   "$out" "keep-list"

echo "================ 5. Atlassian: one sign-in for every client ==================="
mkdir -p "$H/.config/system-config/fleet" "$H/.local/bin"
URL="https://mcp.example.test/v2/mcp"
printf '{"servers":[{"id":"atlassian","kind":"remote","url":"%s","single_sign_in":true},{"id":"other","kind":"remote","url":"https://x"}]}\n' "$URL" > "$H/.config/system-config/fleet/mcp-registry.json"
printf '#!/bin/bash\nMCP_REMOTE="mcp-remote@9.8.7"\n' > "$H/.local/bin/generate-mcp-config"
out="$(pend)"
says  "no token file: the item"              "$out" "Atlassian: sign in once; every client shares ~/.mcp-auth"
says  "... with the pinned proxy and the registry's URL" "$out" "npx -y mcp-remote@9.8.7 $URL"
# The registry is the one the generator renders from when it is handed none:
# the host's folded file, linked into the home whatever sc.fleet.enable says.
# Fleet's copy is only there with the switch on.
mv "$H/.config/system-config/fleet/mcp-registry.json" "$H/.config/system-config/mcp-registry.json"
out="$(pend)"
says  "the registry linked into the home is read when fleet's copy is absent" "$out" "npx -y mcp-remote@9.8.7 $URL"
printf '{"servers":[{"id":"atlassian","kind":"remote","url":"https://stale.example.test/mcp","single_sign_in":true}]}\n' > "$H/.config/system-config/fleet/mcp-registry.json"
out="$(pend)"
says  "and it wins over fleet's copy (it is what the generator reads)" "$out" "npx -y mcp-remote@9.8.7 $URL"
saysnt "... whose URL is not offered"        "$out" "stale.example.test"
rm -f "$H/.config/system-config/mcp-registry.json"
printf '{"servers":[{"id":"atlassian","kind":"remote","url":"%s","single_sign_in":true},{"id":"other","kind":"remote","url":"https://x"}]}\n' "$URL" > "$H/.config/system-config/fleet/mcp-registry.json"
HASH="$(printf '%s' "$URL" | /sbin/md5 -q)"
mkdir -p "$H/.mcp-auth/mcp-remote-v1"; : > "$H/.mcp-auth/mcp-remote-v1/${HASH}_tokens.json"
out="$(pend)"
says  "an EMPTY token file still asks (a stat for content, never a read)" "$out" "Atlassian: sign in once"
printf '{}' > "$H/.mcp-auth/mcp-remote-v1/${HASH}_tokens.json"
out="$(pend)"
saysnt "a token file in the shared sign-in folder: silent" "$out" "Atlassian"
rm -rf "$H/.mcp-auth"; mkdir -p "$H/.mcp-auth/mcp-remote-0.1.37"; printf '{}' > "$H/.mcp-auth/mcp-remote-0.1.37/${HASH}_tokens.json"
out="$(pend)"
says  "a token in a 0.1.x per-version folder does not count" "$out" "Atlassian: sign in once"
mkdir -p "$H/.cache/system-config"; echo "9.9.0" > "$H/.cache/system-config/mcp-remote-version"
out="$(pend)"
says  "the newest release the switch cached is the one the command names" "$out" "npx -y mcp-remote@9.9.0 $URL"
echo "9.8.6" > "$H/.cache/system-config/mcp-remote-version"
out="$(pend)"
says  "a cached version below the floor is not used" "$out" "npx -y mcp-remote@9.8.7 $URL"
echo "latest" > "$H/.cache/system-config/mcp-remote-version"
out="$(pend)"
says  "nor one that is not a version" "$out" "npx -y mcp-remote@9.8.7 $URL"
rm -f "$H/.cache/system-config/mcp-remote-version"
printf '{"servers":[{"id":"atlassian","kind":"remote","url":"%s"}]}\n' "$URL" > "$H/.config/system-config/fleet/mcp-registry.json"
out="$(pend)"
saysnt "a server that is not single sign-in is not asked for" "$out" "Atlassian: sign in once"
printf '{"servers":[{"id":"atlassian","url":"%s","single_sign_in":true,"host":"SomeOtherMac"}]}\n' "$URL" > "$H/.config/system-config/fleet/mcp-registry.json"
out="$(pend)"
saysnt "a server gated to another host is not asked for" "$out" "Atlassian: sign in once"
printf '{"servers":[{"id":"atlassian","url":"%s","single_sign_in":true,"role":"personal"}]}\n' "$URL" > "$H/.config/system-config/fleet/mcp-registry.json"
out="$(pend)"
saysnt "nor one declared for the other role (this fixture is a work Mac)" "$out" "Atlassian: sign in once"
printf '{"servers":[{"id":"atlassian","url":"%s","single_sign_in":true,"role":"work"}]}\n' "$URL" > "$H/.config/system-config/fleet/mcp-registry.json"
out="$(pend)"
says "one declared for this Mac's role is asked for" "$out" "Atlassian: sign in once"
printf '{"servers":[{"id":"atlassian","url":"%s","single_sign_in":true,"role":null}]}\n' "$URL" > "$H/.config/system-config/fleet/mcp-registry.json"
out="$(pend)"
saysnt "a role that is present but null closes the server" "$out" "Atlassian: sign in once"
paths 0
printf '{"servers":[{"id":"atlassian","url":"%s","single_sign_in":true}]}\n' "$URL" > "$H/.config/system-config/fleet/mcp-registry.json"
out="$(pend)"
says  "the Atlassian item does not depend on the fleet switch" "$out" "Atlassian: sign in once"

echo "================ 6. what was removed ========================================="
paths 1; mkdir -p "$H/.cache/system-config"; : > "$H/.cache/system-config/mcp-config.secrets-missing"
out="$(pend)"
saysnt "a stale placeholder marker is no longer an item" "$out" "PLACEHOLDER"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
