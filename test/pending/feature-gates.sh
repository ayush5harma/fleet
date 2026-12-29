#!/usr/bin/env bash
# `pending` must not tell a Mac to set up what that Mac never turned on. A
# review of the public page (2026-12-12) found the report was the owner's own
# checklist: on the `minimal` preset the end of every switch asked for a gcloud
# login, two Claude logins, the menubar apps and more, none of which that Mac
# had. Each item that only a toggle brings now asks for it first
# (scripts/pending-setup.sh, `feat_on`); this suite arranges the condition that
# raises each item on a scratch Mac, then turns its toggle off and expects the
# item to be gone, and expects it back with the toggle on.
#
# Runs the REAL pending-setup.sh (PENDING_SCRIPT points it at a copy, which is
# how the mutation check below was made) with a scratch HOME, a scratch
# paths.env (SC_PATHS_ENV) and the PENDING_* seams that point the checks that
# ask this Mac something (the privacy database, /Applications, the keychain)
# at files that do not exist. Stub tools sit in the scratch ~/.local/bin, which
# the script puts ahead of anything on the incoming PATH.
#
#   bash test/pending/feature-gates.sh
#   FG_DUMP=<dir> [PENDING_SCRIPT=<copy>] bash test/pending/feature-gates.sh
#       writes the all-on output of each world into <dir> and stops: how the
#       output of two versions of the script is compared.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PS="${PENDING_SCRIPT:-$W/scripts/pending-setup.sh}"
if [ -n "${FG_DUMP:-}" ]; then T="$FG_DUMP.scratch"; rm -rf "$T"; mkdir -p "$T"   # a fixed path, so two dumps diff
else T="$(mktemp -d)"; fi
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

H="$T/home"; ENVF="$T/paths.env"
mkdir -p "$H/.local/bin" "$H/.config/system-config" "$T/apps/Xcode.app" "$T/bin" \
  "$T/art" "$T/dl" "$T/sshsrc" "$T/cs/extension" "$T/repo/scripts" "$T/norepo" "$T/hive"

# ── Stub tools and state files, one per condition the items above test ──────
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$1"; chmod +x "$1"; }
# claude-tcc: one missing grant, in the shape `claude-tcc status --porcelain` prints.
stub "$H/.local/bin/claude-tcc" 'printf "missing\tScreen Recording\tClaude Code\tPrivacy_ScreenCapture\tScreen Recording\n"'
stub "$H/.local/bin/archive-conversation" 'echo 3'
stub "$H/.local/bin/artifact-url" 'exit 1'
stub "$H/.local/bin/defaults" 'echo 1'
stub "$T/bin/security" 'exit 0'
printf 'MCP_REMOTE="mcp-remote@0.1.37"\n' > "$H/.local/bin/generate-mcp-config"
printf '%s\n' '{"servers":[{"id":"atlassian","single_sign_in":true,"url":"https://mcp.example.com/sse"},{"id":"google-photos"}]}' \
  > "$H/.config/system-config/mcp-registry.json"
mkdir -p "$H/.local/state/system-config" "$H/.local/state/system-config/filing" \
  "$H/.local/state/downloads-to-drive" "$H/.local/state/filing-sweep" \
  "$H/.local/state/system-config/wblock-source" "$H/.cache/system-config" \
  "$H/.claude/plugins" "$H/Downloads.local" "$T/docs"
printf 'claude\tatlassian\n' > "$H/.local/state/system-config/mcp-needs-auth"
printf 'ROOT\t%s\nDEEP\t3\n' "$T/drive-root" > "$H/.local/state/system-config/filing/root.counts"
printf 'credential\t%s\tpassword.txt\tx\n' "$T/dl" > "$H/.local/state/downloads-to-drive/left-in-place.tsv"
printf 'credential\t%s\tkey.txt\tx\n' "$T/dl" > "$H/.local/state/filing-sweep/left-in-place.tsv"
printf '1700000000 2 v1.0 abc x\n' > "$H/.local/state/system-config/wblock-source/last-result"
printf 'x\n' > "$H/.cache/system-config/mail-quick-actions.accessibility-denied"
printf '%s\n' '{"plugins":{"demo@market":[{"scope":"user"}]}}' > "$H/.claude/plugins/installed_plugins.json"
printf '%s\n' '{"resumeReturnDismissed":true}' > "$H/.claude.json"
printf 'x\n' > "$H/Downloads.local/cracked.dmg"
printf 'x\n' > "$T/sshsrc/id_ed25519"
printf '%s\n' '{"version":"9.9.9"}' > "$T/cs/extension/manifest.json"
printf '#!/bin/sh\nexit 1\n' > "$T/repo/scripts/xcode-signin.sh"
printf '{}\n' > "$T/repo/app-sources.json"

# penv <features off>: the declared lines of a Mac that has them all, plus
# SC_FEATURES_OFF. DRIVE=1 mounts the Drive, FT=0 declares no Finder tree,
# BRIDGE=0 no iOS export, SKIP names a skipped app, REPO the checkout.
DRIVE=0; FT=1; BRIDGE=1; SKIP=""; IOS=""; REPO="$T/repo"
penv() {
  {
    [ -n "$1" ] && printf "SC_FEATURES_OFF='%s'\n" "$1"
    printf "SC_HOST='testhost'\n"
    if [ "$DRIVE" = 1 ]; then mkdir -p "$T/drive"; printf "SC_MY_DRIVE='%s'\n" "$T/drive"
    else printf "SC_MY_DRIVE='%s'\n" "$T/nodrive"; fi
    printf "SC_DRIVE_ACCOUNT='owner@example.com'\nSC_WORK_ACCOUNT='staff@corp.example'\n"
    printf "SC_WORK_MY_DRIVE='%s'\nSC_HIVE_DIR='%s'\n" "$T/noworkdrive" "$T/hive"
    printf "SC_ARTIFACTS_DIR='%s'\nSC_SSH_DIR='%s'\n" "$T/art" "$T/sshsrc"
    printf "SC_DOWNLOADS_DIR='%s'\nSC_LABEL_PREFIX='org.example'\n" "$T/dl"
    printf "SC_SRC_CLAUDE_SAFARI='%s'\nSC_SIGNING_CERTIFICATES_DIR='%s'\n" "$T/cs" "$T/certs"
    printf "SC_SYSTEM_REPO='%s'\n" "$REPO"
    if [ "$FT" = 1 ]; then
      printf "SC_DOCUMENTS_TARGET='%s'\nSC_DESKTOP_TARGET='%s'\nSC_FINDER_GATE='%s'\n" "$T/docs" "$T/docs" "$T/nogate"
    fi
    [ "$BRIDGE" = 1 ] && printf "SC_SAFARI_EXTENSIONS_DIR='%s'\n" "$T/ext"
    [ -n "$SKIP" ] && printf "SC_APPS_SKIP='%s'\n" "$SKIP"
    [ -n "$IOS" ] && printf "SC_APPS_IOS_STORE='%s'\n" "$IOS"
    return 0
  } > "$ENVF"
}
# pend <features off>: the report as text. The seams in PENDING_* point the
# machine-reading checks at files that are not there.
APPS="$T/apps"
[ -n "${FG_DUMP:-}" ] && APPS=""   # a dump compares versions that have no such seam
BASH_BIN="$(command -v bash)"
# run_ps: the script under the seams; the minimal PATH is what a launchd job
# starts with, so only the stubs and the script's own seeding are reachable.
run_ps() {
  env HOME="$H" SC_PATHS_ENV="$ENVF" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    ${APPS:+PENDING_APPS_ROOT="$APPS"} PENDING_SECURITY_BIN="$T/bin/security" \
    PENDING_AGENTIC_SCREENS_APP="$T/absent.app" PENDING_TCC_DB="$T/absent.db" \
    PENDING_AGENT_SCREEN_VERDICT="$T/absent.tsv" PENDING_AGENTIC_SCREENS_RESULT="$T/absent.result" \
    PENDING_TAILSCALED_PLIST="$T/absent.plist" "$BASH_BIN" "$PS" 2>&1
}
pend() { penv "$1"; run_ps; }
has() { grep -qF -- "$2" <<<"$1"; }

if [ -n "${FG_DUMP:-}" ]; then
  mkdir -p "$FG_DUMP"
  pend "" > "$FG_DUMP/all-on-no-drive.txt"
  DRIVE=1; pend "" > "$FG_DUMP/all-on-drive.txt"
  DRIVE=0; FT=0; BRIDGE=0; pend "" > "$FG_DUMP/all-on-no-tree.txt"
  echo "dumped to $FG_DUMP"; exit 0
fi

# What each item says, and the toggle(s) it waits for. `A+B` is an item two
# features share: it goes only when both are off.
ROWS=(
  'cloudClis|gcloud: no configuration'
  'claudeRouter|PERSONAL identity is not logged in'
  'claudeCode|PERSONAL identity is not logged in'
  'claudeRouter|WORK identity is not logged in'
  'claudeCode|WORK identity is not logged in'
  'claudeRouter|No snapshot of this Mac'
  'claudeCode|No snapshot of this Mac'
  'claudeCode|lacks a privacy grant'
  'claudeCode|session transcript(s) are still only on this Mac'
  'backups|weekly resilience backup refuses to run'
  'backups|Nothing has checked what an erase'
  'filing|Filing (first report)'
  'filing|the weekly filing sweep'
  'downloadsSweep+filing|the cloud sweep'
  'downloadsSweep+filing|Held-back downloads'
  'downloadsSweep|downloads-sweep agent is not loaded'
  'toolsUpdate|have never been installed on this Mac'
  'wblock|source build failed or was stopped'
  'sshKeySync|SSH: ~/.ssh is missing files'
  'mcpConfigs|is not authenticated for the'
  'mcpConfigs|Atlassian: sign in once'
  'mcpConfigs|Google Photos MCP server stays off'
  'claudeCode|Drive HTML Viewer not deployed'
  'claudeHive+filing+downloadsSweep|Google Drive for Desktop is not mounted'
  'mailRules|Mail filing keys'
  'safariBridge|but the pinned input carries 9.9.9'
  'safariBridge|have not been built on this Mac yet'
  'skillPacks|marketplace plugin installed outside the flake'
  'claudeCode|dismissed for good in'
  'menubarApps|Usage Meter'
  'toolsUpdate|Usage Meter'
  'toolsUpdate|no Apple signing identity'
  'wblock+safariBridge|no Apple signing identity'
)
# The toggles the rows name, once each.
TOGGLES=$(for r in "${ROWS[@]}"; do t="${r%%|*}"; printf '%s\n' "${t//+/$'\n'}"; done | sort -u)

echo "1. every gated item is there with everything on (the conditions are real)"
all=$(pend "")
for r in "${ROWS[@]}"; do
  check "on: ${r#*|}" 'has "$all" "${r#*|}"'
done
check "the account, GitHub and Rosetta-style items stay (the run is not empty)" 'has "$all" "GitHub CLI is not logged in"'

echo "2. one toggle off: its items are gone, everyone else's stay"
MARKERS=$(for r in "${ROWS[@]}"; do printf '%s\n' "${r#*|}"; done | sort -u)
for t in $TOGGLES; do
  out=$(pend "$t")
  stay_missing=""; still_there=""; n_gone=0
  while IFS= read -r m; do
    gone=0
    for r in "${ROWS[@]}"; do
      [ "${r#*|}" = "$m" ] && [ "${r%%|*}" = "$t" ] && gone=1
    done
    if [ "$gone" = 1 ]; then
      n_gone=$((n_gone+1))
      has "$out" "$m" && still_there="$still_there [$m]"
    else
      has "$out" "$m" || stay_missing="$stay_missing [$m]"
    fi
  done <<<"$MARKERS"
  if [ "$n_gone" -gt 0 ]; then
    check "$t off: its $n_gone item(s) are gone${still_there:+ (still there:$still_there)}" '[ -z "$still_there" ]'
  fi
  check "$t off: no other item went with it${stay_missing:+ (missing:$stay_missing)}" '[ -z "$stay_missing" ]'
done

echo "3. items two features share go only when both are off"
out=$(pend "downloadsSweep filing")
for m in "the cloud sweep" "Held-back downloads" "the weekly filing sweep" "downloads-sweep agent is not loaded"; do
  check "downloadsSweep and filing off: no \"$m\"" '! has "$out" "$m"'
done
out=$(pend "wblock safariBridge")
check "wblock and safariBridge off: no signing identity item" '! has "$out" "no Apple signing identity"'

echo "4. what a declaration, not a toggle, decides"
DRIVE=0; FT=0
out=$(pend "claudeHive filing downloadsSweep")
check "nothing that writes to Drive is on: no Drive item" '! has "$out" "Google Drive for Desktop is not mounted"'
out=$(pend "claudeHive filing")
check "one that does (downloadsSweep) is on: the Drive item stays" 'has "$out" "Google Drive for Desktop is not mounted"'
FT=1
out=$(pend "claudeHive filing downloadsSweep")
check "a Finder tree is declared: it wants the Drive too" 'has "$out" "Google Drive for Desktop is not mounted"'
DRIVE=1
out=$(pend "")
check "Drive mounted, claudeHive on: the unlinked hive is named" 'has "$out" "the Claude hive is not linked"'
out=$(pend "claudeHive")
check "claudeHive off: no hive item" '! has "$out" "the Claude hive is not linked"'
DRIVE=0
out=$(pend "")
check "iCloud syncing Desktop and Documents, a tree declared: named" 'has "$out" "iCloud is syncing your"'
FT=0
out=$(pend "")
check "no Finder tree declared: not named" '! has "$out" "iCloud is syncing your"'
FT=1; BRIDGE=1
out=$(pend "")
check "iOS export declared, Xcode there: no provisioning profiles is named" 'has "$out" "Xcode has no provisioning profiles"'
BRIDGE=0
out=$(pend "")
check "no iOS export declared: not named" '! has "$out" "Xcode has no provisioning profiles"'
BRIDGE=1
out=$(pend "")
check "the Xcode installer entry is in the manifest: its sign-in is named" 'has "$out" "Xcode installer needs an Apple sign-in"'
SKIP="Xcode_27_beta"
out=$(pend "")
check "sc.apps.skip names it: not named" '! has "$out" "Xcode installer needs an Apple sign-in"'
SKIP="common/Xcode_27_beta.xip"
out=$(pend "")
check "sc.apps.skip names it by its full key: not named" '! has "$out" "Xcode installer needs an Apple sign-in"'
SKIP="Xcode_27_beta_notes"
out=$(pend "")
check "another entry whose name starts the same is no skip: named" 'has "$out" "Xcode installer needs an Apple sign-in"'
SKIP=""
out=$(pend "appInstallers")
check "appInstallers off: no vendor app is installed, so not named" '! has "$out" "Xcode installer needs an Apple sign-in"'

# iPhone apps the App Store alone can install, known by id and not by name.
IOS="111=First Store App|222=Second App"
mkdir -p "$APPS/Renamed 2.app/Wrapper"
printf '<?xml version="1.0"?><plist version="1.0"><dict><key>itemId</key><integer>111</integer></dict></plist>' > "$APPS/Renamed 2.app/Wrapper/iTunesMetadata.plist"
out=$(pend "")
check "an iPhone app that is missing is named, with its page" 'has "$out" "Second App is not installed" && has "$out" "apps.apple.com/app/id222"'
check "one that is there under another name is not" '! has "$out" "First Store App is not installed"'
IOS=""; rm -rf "$APPS/Renamed 2.app"
out=$(pend "")
check "none declared: none named" '! has "$out" "which only the App Store itself can install"'

echo "5. the minimal Mac"
# Every toggle the rows name is off by default (hosts/common/sc.nix); a Mac on
# the `minimal` preset has them all off and declares nothing of the owner's.
for n in $TOGGLES; do
  check "$n is a real toggle that defaults to off" 'grep -Eq "^      $n = toggle false" "$W/hosts/common/sc.nix"'
done
REPO="$T/norepo"; FT=0; BRIDGE=0; DRIVE=0
out=$(pend "$(printf '%s ' $TOGGLES)")
leaked=""
for r in "${ROWS[@]}"; do has "$out" "${r#*|}" && leaked="$leaked [${r#*|}]"; done
check "none of the gated items is printed${leaked:+ (leaked:$leaked)}" '[ -z "$leaked" ]'
check "the Drive item is not printed" '! has "$out" "Google Drive for Desktop is not mounted"'
check "an item that belongs to every Mac still is" 'has "$out" "GitHub CLI is not logged in"'
penv "$(printf '%s ' $TOGGLES)"
run_ps >/dev/null; rc=$?
check "it still exits 0" '[ "$rc" = 0 ]'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
