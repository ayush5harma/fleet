#!/usr/bin/env bash
# What tools-update leaves as it is reaches nix-switch's summary (2026-12-22),
# and in few enough lines to be read. Until then an offline or rate-limited
# run exited 0 and said "skipping" in lines the summary never showed. One
# warning per tool is no better: the summary shows eight lines, and with no
# network nearly every tool is left behind at once, which pushed the
# failed-steps line out. So what could not be asked for is collected into ONE
# "not updated (offline?): ..." line; anything else (no source, no Xcode, an
# unread paths.env) is a line of its own; a toggle that is off is none.
#
# The REAL tools-update.sh, whole, in a scratch HOME, offline: the network
# tools are exported shell functions or the MCP scripts' seams, the other child
# scripts are recorders in a scratch copy of scripts/, and every "installed"
# tool is a small script.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
has()   { if grep -qF -- "$2" "$T/$1.log"; then ok "$1: says $2"; else bad "$1: no '$2' in the log"; fi; }
hasnt() { if grep -qF -- "$2" "$T/$1.log"; then bad "$1: says $2"; else ok "$1: does not say $2"; fi; }
# counted <log>: the lines nix-switch's renderer keeps for its summary (the
# patterns of render_line in scripts/nix-switch.sh).
counted() {
  local l
  while IFS= read -r l; do
    case "$l" in
      *"error:"*|*ERROR*|*FAILED*|*WARNING*|*"NOTE:"*|"warning: "*) printf '%s\n' "$l" ;;
    esac
  done <"$T/$1.log"
}
warns() {   # warns <log> <tool> <reason>: one line names both
  if counted "$1" | awk -v t="$2" -v r="$3" 'index($0, "WARNING") && index($0, t) && index($0, r) { f = 1 } END { exit !f }'
  then ok "$1: warns about $2 ($3)"
  else bad "$1: no WARNING naming '$2' with '$3' -- $(counted "$1" | tr '\n' '|')"; fi
}
quiet() { if [ -z "$(counted "$1")" ]; then ok "$1: $2"; else bad "$1: $2 -- $(counted "$1" | head -4 | tr '\n' '|')"; fi; }

command -v jq >/dev/null 2>&1 || { echo "  SKIP  jq is not on PATH"; exit 77; }

cp -R "$W/scripts" "$T/scripts"
cp "$W/mcp-package-floors.json" "$T/"
[ -n "${TU_SCRIPT:-}" ] && cp "$TU_SCRIPT" "$T/scripts/tools-update.sh"
for s in google-photos-mcp-install signing-import agentic-screens-install \
         wblock-source-install usage-meter-retire retire-removed-tools claude-tcc; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$T/scripts/$s.sh"
done
printf '#!/bin/sh\nexit 113\n' >"$T/launchctl-none"; chmod +x "$T/launchctl-none"
# The MCP scripts run for real: their generator, npm and curl are these.
printf 'MCP_REMOTE="mcp-remote@1.0.0"\n' >"$T/generator"
printf '#!/bin/sh\n[ "$TU_ONLINE" = 1 ] || exit 1\necho 999.0.0\n' >"$T/npm"
printf '#!/bin/sh\n[ "$TU_ONLINE" = 1 ] || exit 6\necho %s\n' "'{\"info\":{\"version\":\"999.0.0\"}}'" >"$T/pypi"
chmod +x "$T/npm" "$T/pypi"
# The side projects: a source each, whose build records that it ran.
for s in meter awake; do mkdir -p "$T/src/$s"; printf 'echo "%s built"\n' "$s" >"$T/src/$s/build.sh"; done
mkdir -p "$T/src/safari"; printf 'echo "safari built"\n' >"$T/src/safari/build-app.sh"

export TU_ONLINE=0
# shellcheck disable=SC2317  # called indirectly, through the child bash
curl() {
  local a
  if [ "$TU_ONLINE" = 1 ]; then
    for a in "$@"; do
      case "$a" in
        */claude-code-releases/latest) printf '1.0.0'; return 0 ;;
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
  echo 'curl: (6) Could not resolve host: example.invalid' >&2
  return 6
}
# curl_retry's two-second pauses only; every other sleep is real.
# shellcheck disable=SC2317
sleep() { [ "${FUNCNAME[1]:-}" = curl_retry ] || command sleep "$@"; }
# uv's offline failure, in the shape it prints: the cause lines are on stderr.
# shellcheck disable=SC2317
uv() {
  case "$1 ${2:-} ${3:-}" in
    "tool list ") printf 'caliper-eval v1.0.0\n- caliper\npymobiledevice3 v1.0.0\n- pymobiledevice3\n' ;;
    "tool upgrade "*|"tool install "*|"python install -U")
      [ "$TU_ONLINE" = 1 ] || {
        printf 'error: Request failed after 3 retries\n  Caused by: error sending request\n  Caused by: dns error: failed to lookup\n' >&2
        return 2; } ;;
    "python find 3.13") printf '/bin/sh\n' ;;
  esac
  return 0
}
# shellcheck disable=SC2317
aria2c() { return 1; }
# shellcheck disable=SC2317
claude() { echo '1.0.0'; }
# The Safari build's gates, never the real Xcode tools or keychain.
# shellcheck disable=SC2317
xcrun() { return 0; }
# shellcheck disable=SC2317
codesign() { return 0; }
# shellcheck disable=SC2317
security() { return 0; }
export -f curl sleep uv aria2c claude xcrun codesign security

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
  # shellcheck disable=SC2016
  printf '#!/bin/sh\ncase "$2" in marketplace) [ "%s" = 1 ] || { echo "fetch failed"; exit 1; } ;; update) echo '\''{"updateOutcome":"up_to_date"}'\'' ;; esac\n' "$online" >"$h/plugin-claude"
  chmod +x "$h/plugin-claude"
  : >"$pe"
  if [ "$known" = known ]; then
    printf "SC_CODEX_CLI='1'\nSC_ANTIGRAVITY_CLI='1'\nSC_MESSAGES_BACKUP='1'\n" >"$pe"
    printf "SC_SRC_USAGE_METER='%s'\nSC_SRC_STAY_AWAKE='%s'\nSC_SRC_CLAUDE_SAFARI='%s'\n" \
      "$T/src/meter" "$T/src/awake" "$T/src/safari" >>"$pe"
  fi
  printf "SC_FEATURES_OFF='%s'\n" "$off" >>"$pe"
  TU_ONLINE="$online" HOME="$h" SC_PATHS_ENV="$pe" SC_LAUNCHCTL="$T/launchctl-none" SC_CLAUDE_BIN="$h/plugin-claude" \
    MR_NPM="$T/npm" MP_NPM="$T/npm" MP_CURL="$T/pypi" MR_GENERATOR="$T/generator" MP_GENERATOR="$T/generator" \
    env -u SC_LABEL_PREFIX -u SC_CODEX_CLI -u SC_ANTIGRAVITY_CLI -u SC_MESSAGES_BACKUP -u SC_FEATURES_OFF \
        -u SC_SRC_CLAUDE_SAFARI -u SC_SRC_USAGE_METER -u SC_SRC_STAY_AWAKE -u SC_SAFARI_EXTENSIONS_DIR \
        -u CLAUDE_RELEASES -u TU_BEHIND_FILE \
    bash "$T/scripts/tools-update.sh" testhost >"$T/$name.log" 2>&1
  RC=$?
}
# summary <warning lines...>: the real print_summary over those warnings.
summary() {
  local d l; d="$(mktemp -d "$T/sum.XXXXXX")"
  (
    # shellcheck disable=SC2034  # read by print_summary, sourced below
    FANCY=0 B="" D="" R="" Y="" G="" RD="" C="" OKM=ok FAILM=FAILED VERBOSE=0
    LOG="$T/log" HOST=testhost old_gen=4 new_gen=5 old_sys="" T0=$SECONDS MOVED_FILE="$d/moved" SUM_DIR="$d"
    rule_line() { printf '\n== %s ==\n' "$1"; }
    . "$W/scripts/lib/switch-ui.sh"
    for l in "$@"; do warn_note "$l"; done
    print_summary
  )
}

echo "== 1. no network: one line for what is behind, the failed steps still seen =="
run offline 0 known ""
[ "$RC" -ne 0 ] && ok "offline: the two tools whose step failed fail the run" || bad "offline: exit 0"
line="$(counted offline | grep -F 'not updated (offline?):' || true)"
[ "$(printf '%s\n' "$line" | grep -c .)" = 1 ] && ok "offline: exactly one not-updated line" \
  || bad "offline: not one not-updated line -- $(counted offline | tr '\n' '|')"
# The summary shows 110 characters of a warning, so the line fits there and
# counts what it left out; every name is still in the log, on its own line.
[ "${#line}" -le 110 ] && ok "offline: the line fits the summary's 110 characters" \
  || bad "offline: the line is ${#line} characters -- $line"
case "$line" in *" not updated (offline?): codex, "*" more (see the log)") ok "offline: it counts all, names the first and says where the rest are" ;;
  *) bad "offline: count, first name or the pointer to the log is missing -- $line" ;; esac
for n in codex agy toolbox gcloud aws-cli vault kubectl-argo-rollouts xcodes imessage-exporter caliper plugins mcp-remote "mcp pins"; do
  grep -v -F 'not updated (offline?):' "$T/offline.log" | grep -q -F -- "$n" && ok "offline: the log names $n" \
    || bad "offline: the log does not name $n"
done
# Claude Code's endpoint, pymobiledevice3 and the one cause line uv left that
# reads as an error, the not-updated line, the failed steps.
n="$(counted offline | grep -c .)"
[ "$n" -le 5 ] && ok "offline: $n summary lines from the whole run" \
  || bad "offline: $n summary lines, want at most 5 -- $(counted offline | tr '\n' '|')"
warns offline "failed step(s)" "Claude Code, pymobiledevice3"
has offline "could not read the latest release from releases.hashicorp.com"
has offline "Could not resolve the latest codex release"
has offline "caliper: upgrade failed"
# What nix-switch itself says offline, ahead of tools-update's lines.
early=(
  "checkout: WARNING: could not fetch origin"
  "nix flake update failed (offline?) — building from the committed flake.lock"
  "WARNING: determinate-nixd upgrade failed — continuing; the switch still runs"
  "NOTE: no network — app installers not fetched this switch"
)
lines=()
while IFS= read -r l; do lines+=("$l"); done < <(counted offline)
out="$(summary "${early[@]}" "${lines[@]}" "tools-update reported a failure — see the log")"
case "$out" in *"failed step(s): Claude Code"*) ok "the summary of an offline switch shows the failed steps" ;; *) bad "failed steps pushed out -- $out" ;; esac
case "$out" in *"not updated (offline?)"*) ok "and what is behind" ;; *) bad "not-updated line pushed out -- $out" ;; esac
out="$(summary 1 2 3 4 5 6 7 8 9 10 "WARNING: tools-update: failed step(s): vault")"
case "$out" in *"failed step(s): vault"*) ok "the failed steps are shown however many lines came first" ;; *) bad "failed steps pushed out by ten earlier lines -- $out" ;; esac
case "$out" in *"and 3 more"*) ok "and the rest are still counted" ;; *) bad "the count of hidden lines is wrong -- $out" ;; esac

echo "== 2. everything on and current: no warning at all =="
run current 1 known ""
[ "$RC" -eq 0 ] && ok "current: exit 0" || bad "current: exit $RC -- $(grep -F 'failed step' "$T/current.log")"
quiet current "a healthy run with every toggle on warns about nothing"
# Proof the toggled sections ran, or the silence means nothing.
for s in "meter built" "awake built" "safari built" "==> wBlock" "==> Agentic Screens" "Claude Code 1.0.0"; do
  if grep -qiF -- "$s" "$T/current.log"; then ok "current: ran $s"; else bad "current: no '$s' in the log"; fi
done

echo "== 3. off by toggle: no warning =="
run off 1 known "claudeCode menubarApps safariBridge wblock"
quiet off "toggles that are off warn about nothing"
has off "off (sc.features.menubarApps)"
has off "off (sc.features.safariBridge)"
has off "off (sc.features.wblock)"

echo "== 4. a paths.env that does not say: not the same as off =="
run unknown 1 unknown "claudeCode menubarApps"
for t in "signing identity" "Claude for Safari" wBlock "Agentic Screens" caliper xcodes; do
  warns unknown "$t" "not known to be on"
done

echo "== 5. a source or Xcode that is missing is its own line =="
printf "SC_CODEX_CLI='0'\nSC_ANTIGRAVITY_CLI='0'\n" >"$T/nosrc.paths.env"
mkdir -p "$T/nosrc.home"
HOME="$T/nosrc.home" TU_ONLINE=1 SC_PATHS_ENV="$T/nosrc.paths.env" SC_LAUNCHCTL="$T/launchctl-none" \
  MR_NPM="$T/npm" MP_NPM="$T/npm" MP_CURL="$T/pypi" MR_GENERATOR="$T/generator" MP_GENERATOR="$T/generator" \
  env -u SC_LABEL_PREFIX -u SC_SRC_CLAUDE_SAFARI -u SC_SRC_USAGE_METER -u SC_SRC_STAY_AWAKE -u SC_FEATURES_OFF -u TU_BEHIND_FILE \
    SC_FEATURES_OFF="claudeCode cloudClis codexCli antigravityCli skillPacks devToolchains mcpConfigs appInstallers wblock" \
  bash "$T/scripts/tools-update.sh" testhost >"$T/nosrc.log" 2>&1
for t in "Claude for Safari" "Usage Meter" "Stay Awake"; do warns nosrc "$t" "source not found"; done
# A fresh Mac's first switch: bootstrap put the signing builds off, and that is
# said before anything about Xcode, which is not installed yet either.
mkdir -p "$T/nosrc.home/.local/state/system-config"; : >"$T/nosrc.home/.local/state/system-config/signing-deferred"
printf "SC_SRC_CLAUDE_SAFARI='%s'\n" "$T/src/safari" >>"$T/nosrc.paths.env"
xcrun() { return 1; }; export -f xcrun
HOME="$T/nosrc.home" TU_ONLINE=1 SC_PATHS_ENV="$T/nosrc.paths.env" SC_LAUNCHCTL="$T/launchctl-none" \
  env -u SC_LABEL_PREFIX -u SC_SRC_CLAUDE_SAFARI -u SC_SRC_USAGE_METER -u SC_SRC_STAY_AWAKE -u TU_BEHIND_FILE \
    SC_FEATURES_OFF="claudeCode cloudClis codexCli antigravityCli skillPacks devToolchains mcpConfigs appInstallers wblock menubarApps" \
  bash "$T/scripts/tools-update.sh" testhost >"$T/deferred.log" 2>&1
has deferred "deferred: bootstrap builds it in its second switch"
quiet deferred "a signing build bootstrap deferred is not a warning, Xcode or not"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
