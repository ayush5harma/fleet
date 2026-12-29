#!/usr/bin/env bash
# `bootstrap.sh --status` lists a sign-in only for what this Mac's last switch
# declared (a review of the public tree, 2026-12-12: gcloud, two Claude logins,
# NetBird, Drive and an Xcode sign-in were listed on every Mac, the `minimal`
# one included). Runs the REAL bootstrap.sh --status, which changes nothing,
# with a scratch HOME whose ~/.local/bin holds failing stand-ins for gh,
# gcloud and netbird (bootstrap puts that directory first on PATH), a scratch
# paths.env through BOOTSTRAP_PATHS_ENV and a scratch NetBird.app path through
# BOOTSTRAP_NETBIRD_APP. Each line is matched in either state ([done] or
# [    ]): what is asserted is whether the line is there at all.
#
#   bash test/bootstrap/status-gates.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BS="$W/scripts/bootstrap.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

H="$T/home"; BIN="$H/.local/bin"; mkdir -p "$BIN"
for t in gh gcloud netbird; do printf '#!/bin/sh\nexit 1\n' > "$BIN/$t"; chmod +x "$BIN/$t"; done
mkdir -p "$T/NetBird.app"

# st <paths.env text, or "-" for no file> [netbird app there: 1|0]
OUT=""
st() {
  local env="$T/absent.env"
  if [ "$1" != "-" ]; then env="$T/paths.env"; printf '%s\n' "SC_HOST='testhost'" "$1" > "$env"; fi
  OUT=$(HOME="$H" BOOTSTRAP_UNATTENDED=1 BOOTSTRAP_PATHS_ENV="$env" \
    BOOTSTRAP_NETBIRD_APP="$([ "${2:-0}" = 1 ] && echo "$T/NetBird.app" || echo "$T/absent.app")" \
    bash "$BS" --status </dev/null 2>&1)
}
# The lines, each as a pattern that matches its done and its to-do spelling.
L_drive='Google Drive (mounted|sign-in)'
L_gh='(GitHub CLI auth|gh auth login)'
L_claude_p='(Claude personal identity|claude login \(personal\))'
L_claude_w='(Claude work identity|claude-extended login \(work\))'
L_gcloud='(gcloud account|gcloud-setup)'
L_netbird='(NetBird connected|netbird up)'
L_xcode='(xcodes Apple ID session|xcode-signin)'
L_store='App Store'
shown()  { if grep -Eq -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 -- not listed"; fi; }
hidden() { if grep -Eq -- "$2" <<<"$OUT"; then bad "$1 -- listed: $(grep -E -- "$2" <<<"$OUT" | head -1)"; else ok "$1"; fi; }

echo "1. before a first switch (no paths.env): everything is listed"
st -
grep -q 'Bootstrap status' <<<"$OUT" && ok "--status ran" || { bad "--status did not run: $(head -3 <<<"$OUT")"; echo "$PASS passed, $FAIL failed"; exit 1; }
for l in drive gh claude_p claude_w gcloud netbird xcode store; do v="L_$l"; shown "$l" "${!v}"; done

echo "2. a switch that turned nothing off: everything is listed"
st "SC_MESSAGES_BACKUP='1'"
for l in drive gh claude_p claude_w gcloud netbird xcode store; do v="L_$l"; shown "$l" "${!v}"; done

echo "3. one toggle off hides its own line and nobody else's"
st "SC_FEATURES_OFF='cloudClis'"
hidden "cloudClis off: gcloud" "$L_gcloud"
shown  "cloudClis off: the Claude logins stay" "$L_claude_p"
shown  "cloudClis off: gh stays" "$L_gh"
st "SC_FEATURES_OFF='claudeRouter'"
hidden "claudeRouter off: the personal login" "$L_claude_p"
hidden "claudeRouter off: the work login" "$L_claude_w"
shown  "claudeRouter off: gcloud stays" "$L_gcloud"
st "SC_FEATURES_OFF='nixGc claudeCode'"
hidden "claudeCode off: the personal login" "$L_claude_p"
hidden "claudeCode off: the work login" "$L_claude_w"
st "SC_FEATURES_OFF='claudeCodeExtras'"
shown  "a toggle whose name only starts the same hides nothing" "$L_claude_p"

echo "4. vendor apps"
st "SC_FEATURES_OFF='appInstallers'"
hidden "appInstallers off: NetBird" "$L_netbird"
hidden "appInstallers off: the Xcode sign-in" "$L_xcode"
hidden "appInstallers off: the App Store" "$L_store"
st "SC_FEATURES_OFF='appInstallers'" 1
shown  "appInstallers off but NetBird.app is there: NetBird" "$L_netbird"
st "SC_APPS_SKIP='NetBird Zoom'"
hidden "sc.apps.skip names NetBird: NetBird" "$L_netbird"
shown  "and the Xcode sign-in stays" "$L_xcode"
mkdir -p "$T/NetBird.app/Wrapper"
st "SC_APPS_SKIP='NetBird'" 1
hidden "skipped, and NetBird.app is the App Store's iPhone app: NetBird" "$L_netbird"
rmdir "$T/NetBird.app/Wrapper"
st "SC_APPS_SKIP='NetBird'" 1
shown  "skipped, but the client itself is installed: NetBird" "$L_netbird"
st "SC_APPS_SKIP='common/NetBird.pkg'"
hidden "skipped by its full key: NetBird" "$L_netbird"
st "SC_APPS_SKIP='common/Xcode_27_beta.xip'"
hidden "sc.apps.skip names Xcode: the Xcode sign-in" "$L_xcode"
shown  "and the App Store stays" "$L_store"
shown  "and NetBird stays" "$L_netbird"

echo "5. Drive is asked for only where something writes to it"
st "SC_FEATURES_OFF='claudeHive filing downloadsSweep'"
hidden "nothing that writes to Drive: Drive" "$L_drive"
shown  "gh, which every Mac has, stays" "$L_gh"
st "SC_FEATURES_OFF='claudeHive filing'"
shown  "downloadsSweep on: Drive" "$L_drive"
st "SC_FEATURES_OFF='claudeHive filing downloadsSweep'
SC_RESILIENCE_DEST='drive'"
shown  "backups go to Drive: Drive" "$L_drive"
st "SC_FEATURES_OFF='claudeHive filing downloadsSweep'
SC_DOCUMENTS_TARGET='/somewhere/Documents'"
shown  "a Finder tree is declared: Drive" "$L_drive"

echo "6. the minimal Mac"
st "SC_FEATURES_OFF='appInstallers claudeCode claudeHive claudeRouter cloudClis downloadsSweep filing'"
for l in drive claude_p claude_w gcloud netbird xcode store; do v="L_$l"; hidden "$l" "${!v}"; done
shown "gh" "$L_gh"
shown "Full Disk Access, which every Mac needs" 'Full Disk Access'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
