#!/usr/bin/env bash
# A tool tools-update leaves as it is, for any cause but a toggle that is off,
# is a warning in nix-switch's summary, naming the tool and the reason
# (2026-12-22). Until then an offline or rate-limited run exited 0 and said
# "skipping" in lines the summary never showed, and a failed caliper upgrade
# was discarded to /dev/null. The summary keeps any line carrying WARNING and
# cuts it at 110 characters, so each line must name its tool before that.
#
# The REAL tools-update.sh, whole, in a scratch HOME, offline: curl, uv, aria2c
# and claude are exported shell functions, the child scripts are recorders in a
# scratch copy of scripts/, and every "installed" tool is a small script. Three
# runs: nothing answers; everything answers "current" with toggles off (the
# twin that must warn about nothing); and a paths.env that was not read.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
# warns <log> <tool> <reason>: a WARNING line whose first 110 characters name
# the tool, and which gives the reason.
warns() {
  if grep -F 'WARNING' "$T/$1.log" | sed 's/^[[:space:]]*//' | awk -v t="$2" -v r="$3" 'index(substr($0, 1, 110), t) && index($0, r) { f = 1 } END { exit !f }'
  then ok "$1: warns about $2 ($3)"
  else bad "$1: no WARNING naming '$2' with '$3' -- $(grep -F "$2" "$T/$1.log" | head -3 | tr '\n' '|')"; fi
}
has()   { if grep -qF -- "$2" "$T/$1.log"; then ok "$1: says $2"; else bad "$1: no '$2' in the log"; fi; }
quiet() { if grep -qF 'WARNING' "$T/$1.log"; then bad "$1: $2 -- $(grep -F WARNING "$T/$1.log" | head -3 | tr '\n' '|')"; else ok "$1: $2"; fi; }

command -v jq >/dev/null 2>&1 || { echo "  SKIP  jq is not on PATH"; exit 77; }

cp -R "$W/scripts" "$T/scripts"
[ -n "${TU_SCRIPT:-}" ] && cp "$TU_SCRIPT" "$T/scripts/tools-update.sh"
for s in mcp-remote-latest mcp-pins-latest google-photos-mcp-install signing-import agentic-screens-install \
         wblock-source-install usage-meter-retire retire-removed-tools claude-tcc; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$T/scripts/$s.sh"
done
printf '#!/bin/sh\nexit 113\n' >"$T/launchctl-none"; chmod +x "$T/launchctl-none"

export TU_ONLINE=0
# shellcheck disable=SC2317  # called indirectly, through the child bash
curl() {
  local a
  if [ "$TU_ONLINE" = 1 ]; then
    for a in "$@"; do
      case "$a" in
        https://github.com/openai/codex/releases/latest) printf 'https://github.com/openai/codex/releases/tag/rust-v1.0.0'; return 0 ;;
        https://github.com/*/releases/latest) printf 'https://github.com/o/r/releases/tag/v1.0.0'; return 0 ;;
        */manifests/*) printf '{"version":"1.0.0","url":"https://example.invalid/a","sha512":"00"}'; return 0 ;;
        https://api.github.com/repos/googleapis/*) printf '{"tag_name":"v1.0.0"}'; return 0 ;;
        */components-2.json) printf '{"version":"1.0.0"}'; return 0 ;;
        */CHANGELOG.rst) printf '1.0.0\n'; return 0 ;;
        */releases/vault/latest) printf '{"is_prerelease":false,"version":"1.0.0"}'; return 0 ;;
      esac
    done
  fi
  echo 'curl: (22) The requested URL returned error: 404' >&2
  return 22
}
# shellcheck disable=SC2317
uv() {
  case "$1 ${2:-} ${3:-}" in
    "tool list ") printf 'caliper-eval v1.0.0\n- caliper\npymobiledevice3 v1.0.0\n- pymobiledevice3\n' ;;
    "tool upgrade caliper-eval")
      [ "$TU_ONLINE" = 1 ] || { echo 'error: Failed to fetch: https://pypi.org/simple/caliper-eval/' >&2; return 2; } ;;
    "python find 3.13") printf '/bin/sh\n' ;;
  esac
  return 0
}
# shellcheck disable=SC2317
aria2c() { return 1; }
# shellcheck disable=SC2317
claude() { echo '1.0.0'; }
export -f curl uv aria2c claude

# tool <path> <line>: an installed tool that prints <line> for any argument.
tool() { mkdir -p "$(dirname "$1")"; printf '#!/bin/sh\necho "%s"\n' "$2" >"$1"; chmod +x "$1"; }
# run <name> <online 0|1> <known|unknown> <toggles off>
run() {
  local name="$1" online="$2" known="$3" off="$4" h="$T/$1.home" pe="$T/$1.paths.env"
  rm -rf "$h"
  tool "$h/.local/bin/pymobiledevice3" 1.0.0
  tool "$h/.local/bin/caliper" 1.0.0
  tool "$h/.local/bin/toolbox" "toolbox version 1.0.0+binary"
  tool "$h/.local/bin/agy" 1.0.0
  tool "$h/.local/bin/vault" "Vault v1.0.0 (abc)"
  tool "$h/.local/bin/xcodes" 1.0.0
  tool "$h/.local/bin/kubectl-argo-rollouts" "kubectl-argo-rollouts: v1.0.0+abc"
  tool "$h/.local/bin/imessage-exporter" "imessage-exporter 1.0.0"
  tool "$h/.local/share/aws-cli/aws" "aws-cli/1.0.0 Python/3"
  tool "$h/google-cloud-sdk/bin/gcloud" ""
  printf '1.0.0\n' >"$h/google-cloud-sdk/VERSION"
  tool "$h/.local/share/codex/1.0.0/bin/codex" "codex-cli 1.0.0"
  printf '{"version":"1.0.0"}\n' >"$h/.local/share/codex/1.0.0/codex-package.json"
  ln -s "$h/.local/share/codex/1.0.0/bin/codex" "$h/.local/bin/codex"
  mkdir -p "$h/.claude/plugins"
  printf '{"plugins":{"demo@market":[{"scope":"user"}]}}\n' >"$h/.claude/plugins/installed_plugins.json"
  tool "$h/plugin-claude" ""
  # shellcheck disable=SC2016
  printf '#!/bin/sh\ncase "$2" in marketplace) [ "%s" = 1 ] || { echo "fetch failed"; exit 1; } ;; update) echo '\''{"updateOutcome":"up_to_date"}'\'' ;; esac\n' "$online" >"$h/plugin-claude"
  : >"$pe"
  [ "$known" = known ] && printf "SC_CODEX_CLI='1'\nSC_ANTIGRAVITY_CLI='1'\nSC_MESSAGES_BACKUP='1'\n" >"$pe"
  printf "SC_FEATURES_OFF='%s'\n" "$off" >>"$pe"
  TU_ONLINE="$online" HOME="$h" SC_PATHS_ENV="$pe" SC_LAUNCHCTL="$T/launchctl-none" SC_CLAUDE_BIN="$h/plugin-claude" \
    env -u SC_LABEL_PREFIX -u SC_CODEX_CLI -u SC_ANTIGRAVITY_CLI -u SC_MESSAGES_BACKUP -u SC_FEATURES_OFF \
        -u SC_SRC_CLAUDE_SAFARI -u SC_SRC_USAGE_METER -u SC_SRC_STAY_AWAKE -u SC_SAFARI_EXTENSIONS_DIR \
    bash "$T/scripts/tools-update.sh" testhost >"$T/$name.log" 2>&1
  RC=$?
}

# claudeCode off in the offline run: its own unreachable-endpoint warning fails
# the run by design (claude-guard.sh), and this case shows the rest do not.
echo "== 1. nothing answers: every tool left behind is named =="
run offline 0 known "claudeCode"
[ "$RC" -eq 0 ] && ok "offline: at most warnings, the run still exits 0" \
  || bad "offline: exit $RC -- $(grep -F 'failed step' "$T/offline.log")"
warns offline codex "offline?"
warns offline agy "offline?"
warns offline toolbox "offline or rate-limited?"
warns offline gcloud "release channel"
warns offline aws-cli "offline?"
warns offline vault "releases.hashicorp.com"
warns offline kubectl-argo-rollouts "offline?"
warns offline xcodes "offline?"
warns offline imessage-exporter "offline?"
warns offline caliper "Failed to fetch"
warns offline "Claude for Safari" "source not found"
warns offline "Usage Meter" "source not found"
warns offline "Stay Awake" "source not found"

echo "== 2. plugin marketplaces that cannot be refreshed =="
run plugins 0 known "cloudClis devToolchains skillPacks appInstallers menubarApps safariBridge wblock mcpConfigs"
warns plugins plugins "could not refresh the plugin marketplaces"

echo "== 3. everything current, the rest off by toggle: no warning at all =="
run current 1 known "claudeCode menubarApps safariBridge wblock"
quiet current "a current run with toggles off warns about nothing"
has current "off (sc.features.menubarApps)"
has current "off (sc.features.safariBridge)"
has current "off (sc.features.wblock)"

echo "== 4. a paths.env that does not say: not the same as off =="
run unknown 1 unknown "claudeCode menubarApps"
for t in "signing identity" "Claude for Safari" wBlock "Agentic Screens" caliper xcodes; do
  warns unknown "$t" "not known to be on"
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
