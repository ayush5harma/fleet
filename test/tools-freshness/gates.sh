#!/usr/bin/env bash
# The sections of tools-update.sh that only one toggle owns follow that toggle,
# and the one script that deletes runs only on proof (review, 2026-12-13). The
# REAL tools-update.sh, whole, in a scratch HOME, offline (the same stubs as
# toggles.sh: exported shell functions for curl, uv and aria2c; recorders in a
# scratch COPY of scripts/ for the child scripts whose question is only
# "did it start").
#
#   signing identity (imports every .p12 from the Certificates folder and
#                fetches Apple's WWDR certificate)   safariBridge or wblock
#   caliper (uv tool install of an unpinned PyPI package)   skillPacks
#   xcodes (a release binary from GitHub)               appInstallers
#   claude-tcc refresh                                  claudeCode
#   retire-removed-tools.sh (deletes)                   migrations, and a
#                paths.env that was actually read: a missing one is not "on"
#
# TU_SCRIPT=<file> runs another copy of tools-update.sh (the pre-fix script,
# to see these cases fail).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
has()   { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 -- no '$3' in $2: $(tr '\n' '|' <"$2" | cut -c1-300)"; fi; }
hasnt() { if grep -qF -- "$3" "$2"; then bad "$1 -- '$3' is in $2"; else ok "$1"; fi; }

cp -R "$W/scripts" "$T/scripts"
[ -n "${TU_SCRIPT:-}" ] && cp "$TU_SCRIPT" "$T/scripts/tools-update.sh"
for s in mcp-remote-latest mcp-pins-latest google-photos-mcp-install signing-import agentic-screens-install \
         wblock-source-install usage-meter-retire retire-removed-tools; do
  printf '#!/usr/bin/env bash\necho "RAN %s" >>"$TU_CALLS"\n' "$s" >"$T/scripts/$s.sh"
done
printf '#!/bin/sh\nexit 113\n' >"$T/launchctl-none"; chmod +x "$T/launchctl-none"

export TU_CALLS="$T/calls" TU_UV="$T/uv-calls"
# shellcheck disable=SC2317  # called indirectly, through the child bash
curl() { echo "curl $*" >>"$TU_CALLS"; echo 'curl: (22) The requested URL returned error: 404' >&2; return 22; }
# shellcheck disable=SC2317
uv() {
  echo "uv $*" >>"$TU_UV"
  case "$1 $2 ${3:-}" in
    "tool list ") printf 'caliper-eval v1.0.0\n- caliper\n' ;;
  esac
  return 0
}
# shellcheck disable=SC2317
aria2c() { return 1; }
export -f curl uv aria2c

# run <name> <off toggles> <known|unknown>
# known: paths.env carries the SC_CODEX_CLI / SC_ANTIGRAVITY_CLI lines a real
# rendering always has. unknown: it does not (what an unread paths.env looks
# like to the script); the off list is the only thing kept, so the Xcode,
# keychain and menubar builds stay out of the run.
run() {
  local name="$1" off="$2" known="$3" h="$T/$1.home" pe="$T/$1.paths.env"
  rm -rf "$h"; mkdir -p "$h/.local/bin"
  printf '#!/bin/sh\necho 1\n' >"$h/.local/bin/pymobiledevice3"; chmod +x "$h/.local/bin/pymobiledevice3"
  cp "$h/.local/bin/pymobiledevice3" "$h/.local/bin/caliper"
  # A claude-tcc that records: tools-update looks for it in ~/.local/bin first.
  printf '#!/bin/sh\necho "RAN claude-tcc $*" >>"$TU_CALLS"\n' >"$h/.local/bin/claude-tcc"; chmod +x "$h/.local/bin/claude-tcc"
  if [ "$known" = known ]; then
    printf "SC_CODEX_CLI='0'\nSC_ANTIGRAVITY_CLI='0'\nSC_FEATURES_OFF='%s'\n" "$off" >"$pe"
  else
    printf "SC_FEATURES_OFF='%s'\n" "$off" >"$pe"
  fi
  : >"$TU_CALLS"; : >"$TU_UV"
  HOME="$h" SC_PATHS_ENV="$pe" SC_LAUNCHCTL="$T/launchctl-none" \
    env -u SC_LABEL_PREFIX -u SC_CODEX_CLI -u SC_ANTIGRAVITY_CLI -u SC_FEATURES_OFF -u SC_SRC_CLAUDE_SAFARI \
    bash "$T/scripts/tools-update.sh" testhost >"$T/$name.log" 2>&1
  cp "$TU_CALLS" "$T/$name.calls"; cp "$TU_UV" "$T/$name.uv"
}

# claudeCode, menubarApps stay off in every case: they would start the real
# Claude Code install, its plugin update and a Swift build.
BASE="claudeCode menubarApps"

echo "== G1. every owning toggle off: none of the five sections runs =="
run g1 "$BASE safariBridge wblock skillPacks appInstallers migrations" known
hasnt "no signing import" "$T/g1.calls" "RAN signing-import"
has   "it says why" "$T/g1.log" "nothing here signs, so nothing is imported"
hasnt "no caliper install or upgrade" "$T/g1.uv" "caliper-eval"
has   "caliper says why" "$T/g1.log" "off (sc.features.skillPacks)"
hasnt "no xcodes request" "$T/g1.calls" "XcodesOrg/xcodes"
has   "xcodes says why" "$T/g1.log" "off (sc.features.appInstallers) -- skipping xcodes"
hasnt "no claude-tcc" "$T/g1.calls" "RAN claude-tcc"
hasnt "no retire script" "$T/g1.calls" "RAN retire-removed-tools"

echo "== G2. the owners on: each runs (the toggle gates it, nothing else does) =="
run g2 "$BASE wblock" known
has "safariBridge on: the signing import runs" "$T/g2.calls" "RAN signing-import"
has "skillPacks on: caliper is looked after" "$T/g2.uv" "uv tool upgrade caliper-eval"
has "appInstallers on: xcodes is asked" "$T/g2.calls" "XcodesOrg/xcodes"
has "migrations on: the retire script runs" "$T/g2.calls" "RAN retire-removed-tools"
run g2b "$BASE safariBridge" known
has "wblock alone on: the signing import runs" "$T/g2b.calls" "RAN signing-import"
run g2c "$BASE safariBridge wblock" known
hasnt "both off: it does not" "$T/g2c.calls" "RAN signing-import"

echo "== G3. a paths.env that was not read: nothing that installs or deletes starts =="
run g3 "$BASE wblock" unknown
hasnt "no signing import" "$T/g3.calls" "RAN signing-import"
hasnt "no caliper" "$T/g3.uv" "caliper-eval"
hasnt "no xcodes request" "$T/g3.calls" "XcodesOrg/xcodes"
hasnt "no retire script (deletes on a missing paths.env)" "$T/g3.calls" "RAN retire-removed-tools"
# skillPacks and appInstallers are ON in this run; only the proof is missing.
# The line must say that, not call a toggle off that is on (2026-12-20).
hasnt "caliper is not called off" "$T/g3.log" "off (sc.features.skillPacks)"
has   "caliper names the missing proof" "$T/g3.log" "sc.features.skillPacks is not known to be on"
hasnt "xcodes is not called off" "$T/g3.log" "off (sc.features.appInstallers) -- skipping xcodes"
has   "xcodes names the missing proof" "$T/g3.log" "sc.features.appInstallers is not known to be on"

echo "== G4. claudeCode off: claude-tcc is not refreshed =="
hasnt "g1" "$T/g1.calls" "RAN claude-tcc"
hasnt "g2" "$T/g2.calls" "RAN claude-tcc"
has "and the step says it is off" "$T/g2.log" "Claude Code: off (sc.features.claudeCode)"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
