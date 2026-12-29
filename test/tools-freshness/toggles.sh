#!/usr/bin/env bash
# tools-update must not install or delete what the owner's toggles say it
# should not (review, 2026-12-12). Two findings, one suite, both run against
# the REAL tools-update.sh, whole, in a scratch HOME:
#
#   A. Removals. A host that turns codexCli / antigravityCli off must not lose
#      a Codex, agy or Copilot CLI it installed itself unless
#      sc.features.migrations is on; a missing paths.env deletes nothing; what
#      the flake demonstrably installed (the codex symlink into
#      ~/.local/share/codex and that tree) still goes when its toggle is off.
#   B. Installs. vault and kubectl-argo-rollouts follow cloudClis, the MCP
#      package steps follow mcpConfigs, pymobiledevice3 follows devToolchains,
#      and `uv tool upgrade --all` is never run: a uv tool the owner installed
#      is not upgraded.
#
# Offline and side-effect-free, by two mechanisms the install-and-gates suite
# already settled on. `curl`, `uv`, `aria2c` and `launchctl` are exported shell
# FUNCTIONS (a function beats PATH, and sc_seed_path prepends the Nix profile
# so a PATH stub would lose); the curl stub answers 404 on stderr so
# curl_retry gives up at once instead of sleeping through four attempts. The
# three MCP helper scripts are replaced by recorders in a scratch COPY of
# scripts/, because they run as child scripts and the question is only
# whether tools-update starts them. HOME, the paths.env and every state dir
# are scratch.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
has()   { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 -- no '$3' in $2: $(tr '\n' '|' <"$2" | cut -c1-300)"; fi; }
hasnt() { if grep -qF -- "$3" "$2"; then bad "$1 -- '$3' is in $2"; else ok "$1"; fi; }

cp -R "$W/scripts" "$T/scripts"
# TU_SCRIPT: run another copy of tools-update.sh (the pre-fix script, to see
# these cases fail; a hand-broken one, to see them catch it).
[ -n "${TU_SCRIPT:-}" ] && cp "$TU_SCRIPT" "$T/scripts/tools-update.sh"
for s in mcp-remote-latest mcp-pins-latest google-photos-mcp-install signing-import; do
  printf '#!/usr/bin/env bash\necho "RAN %s" >>"$TU_CALLS"\n' "$s" >"$T/scripts/$s.sh"
done
printf '#!/bin/sh\nexit 113\n' >"$T/launchctl-none"; chmod +x "$T/launchctl-none"

export TU_CALLS="$T/calls" TU_UV="$T/uv-calls"
# shellcheck disable=SC2317  # called indirectly, through the child bash
curl() {
  echo "curl $*" >>"$TU_CALLS"
  local a
  for a in "$@"; do
    case "$a" in
      *api.releases.hashicorp.com/*)
        printf '{"is_prerelease":false,"version":"9.9.9"}'; return 0 ;;
      https://github.com/argoproj/argo-rollouts/releases/latest)
        printf 'https://github.com/argoproj/argo-rollouts/releases/tag/v9.9.9'; return 0 ;;
    esac
  done
  echo 'curl: (22) The requested URL returned error: 404' >&2
  return 22
}
# shellcheck disable=SC2317
uv() {
  echo "uv $*" >>"$TU_UV"
  case "$1 $2 ${3:-}" in
    "tool upgrade --all")
      # What the real one does: every tool uv knows, the owner's included.
      printf 'UPGRADED %s\n' pymobiledevice3 caliper-eval mytool >>"$TU_UV" ;;
    # The tool is the last word: an upgrade may carry a --python before it.
    "tool upgrade "*) printf 'UPGRADED %s\n' "${@: -1}" >>"$TU_UV" ;;
    "tool list ") printf 'pymobiledevice3 v1.0.0\n- pymobiledevice3\ncaliper-eval v1.0.0\n- caliper\nmytool v2.0.0\n- mytool\n' ;;
  esac
  return 0
}
# shellcheck disable=SC2317
aria2c() { return 1; }
export -f curl uv aria2c

# run <name> <SC_FEATURES_OFF extras> <migrations on|off|nopaths> [setup-fn]
# Builds a fresh scratch HOME (with a hand-installed pymobiledevice3 shim so
# its upgrade path is taken), runs the whole script, leaves $T/<name>.log,
# $T/<name>.calls, $T/<name>.uv and the home at $T/<name>.home.
run() {
  local name="$1" off="$2" mig="$3" setup="${4:-}" h="$T/$1.home" pe="$T/$1.paths.env"
  rm -rf "$h"; mkdir -p "$h/.local/bin"
  printf '#!/bin/sh\necho 1\n' >"$h/.local/bin/pymobiledevice3"; chmod +x "$h/.local/bin/pymobiledevice3"
  cp "$h/.local/bin/pymobiledevice3" "$h/.local/bin/caliper"
  # Always off here: the Xcode, keychain and menubar builds, which need the
  # real machine. migrations joins the list when the case says it is off.
  local fo="wblock safariBridge claudeCode menubarApps${off:+ $off}"
  [ "$mig" = off ] && fo="$fo migrations"
  if [ "$mig" = nopaths ]; then
    # No SC_CODEX_CLI / SC_ANTIGRAVITY_CLI line: what a missing paths.env
    # looks like to the script (nothing is read, so both stay unset). Only the
    # list that keeps the Xcode and keychain builds out of this run is kept.
    printf "SC_FEATURES_OFF='%s'\n" "$fo" >"$pe"
  else
    printf "SC_CODEX_CLI='0'\nSC_ANTIGRAVITY_CLI='0'\nSC_FEATURES_OFF='%s'\n" "$fo" >"$pe"
  fi
  [ -n "$setup" ] && "$setup" "$h"
  : >"$TU_CALLS"; : >"$TU_UV"
  HOME="$h" SC_PATHS_ENV="$pe" SC_LAUNCHCTL="$T/launchctl-none" \
    env -u SC_LABEL_PREFIX -u SC_CODEX_CLI -u SC_ANTIGRAVITY_CLI -u SC_FEATURES_OFF \
    bash "$T/scripts/tools-update.sh" testhost >"$T/$name.log" 2>&1
  cp "$TU_CALLS" "$T/$name.calls"; cp "$TU_UV" "$T/$name.uv"
}

# ── A. removals ──────────────────────────────────────────────────────────────
# The user's own CLIs: a plain agy file, a plain codex file (not a link into
# the flake's tree), a copilot binary and an npm codex tree.
own_tools() {
  local h="$1"
  printf '#!/bin/sh\necho own\n' >"$h/.local/bin/agy"; chmod +x "$h/.local/bin/agy"
  printf '#!/bin/sh\necho own\n' >"$h/.local/bin/codex"; chmod +x "$h/.local/bin/codex"
  printf '#!/bin/sh\necho own\n' >"$h/.local/bin/copilot"; chmod +x "$h/.local/bin/copilot"
  mkdir -p "$h/.local/lib/node_modules/@openai/codex"; : >"$h/.local/lib/node_modules/@openai/codex/package.json"
  mkdir -p "$h/.local/share/codex/mine"; : >"$h/.local/share/codex/mine/keep"
  # What the retired claude-rs left behind: the same rule holds for its
  # clean-up. (retire-removed-tools.sh has its own: it removes nothing without
  # the SC_LABEL_PREFIX a paths.env carries; test/retire-removed covers it.)
  mkdir -p "$h/.local/share/claude-rs/0.1"; : >"$h/.local/share/claude-rs/0.1/keep"
}
# What the flake's own install block leaves: a tree and a symlink into it.
flake_codex() {
  local h="$1"
  mkdir -p "$h/.local/share/codex/0.0.0/bin"
  printf '#!/bin/sh\necho 0\n' >"$h/.local/share/codex/0.0.0/bin/codex"; chmod +x "$h/.local/share/codex/0.0.0/bin/codex"
  ln -sfn "$h/.local/share/codex/0.0.0/bin/codex" "$h/.local/bin/codex"
}

echo "== A1. migrations off: the owner's own CLIs survive and are named =="
run a1 "" off own_tools
H="$T/a1.home"
[ -e "$H/.local/bin/agy" ]       && ok "agy survives"      || bad "agy was deleted with migrations off"
[ -e "$H/.local/bin/codex" ]     && ok "a hand-made codex survives" || bad "codex was deleted with migrations off"
[ -e "$H/.local/bin/copilot" ]   && ok "copilot survives"  || bad "copilot was deleted with migrations off"
[ -d "$H/.local/lib/node_modules/@openai/codex" ] && ok "the npm codex tree survives" || bad "the npm codex tree was deleted with migrations off"
[ -e "$H/.local/share/codex/mine/keep" ] && ok "a codex directory no flake link points into survives" || bad "the codex directory was deleted with migrations off"
has "agy: one line says what stays and which toggle removes it" "$T/a1.log" "left in place: $H/.local/bin/agy"
has "copilot: the same" "$T/a1.log" "left in place: $H/.local/bin/copilot"
has "codex: the same" "$T/a1.log" "left in place: $H/.local/bin/codex"
has "the line names the toggle" "$T/a1.log" "sc.features.migrations"
hasnt "nothing is reported removed" "$T/a1.log" "removed "

echo "== A2. migrations on: removed as before =="
run a2 "" on own_tools
H="$T/a2.home"
[ -e "$H/.local/bin/agy" ] && bad "agy kept with migrations on" || ok "agy removed"
[ -e "$H/.local/bin/codex" ] && bad "codex kept with migrations on" || ok "codex removed"
[ -e "$H/.local/bin/copilot" ] && bad "copilot kept with migrations on" || ok "copilot removed"
[ -d "$H/.local/lib/node_modules/@openai/codex" ] && bad "npm codex kept with migrations on" || ok "npm codex removed"
[ -d "$H/.local/share/codex" ] && bad "codex tree kept with migrations on" || ok "codex tree removed"
has "and it says so" "$T/a2.log" "removed Antigravity CLI binary"

echo "== A3. no codex/agy declaration (a missing paths.env): nothing is deleted, whatever migrations says =="
run a3 "" nopaths own_tools
H="$T/a3.home"
n=0; for f in bin/agy bin/codex bin/copilot lib/node_modules/@openai/codex share/codex/mine/keep; do [ -e "$H/.local/$f" ] && n=$((n+1)); done
[ "$n" = 5 ] && ok "all five of the owner's paths survive an absent paths.env" || bad "only $n of 5 paths survive an absent paths.env"
[ -e "$H/.local/share/claude-rs/0.1/keep" ] && ok "so does what claude-rs left" || bad "the claude-rs clean-up deleted on an absent paths.env"
[ -e "$T/a1.home/.local/share/claude-rs/0.1/keep" ] && ok "migrations off keeps it too" || bad "migrations off still ran the claude-rs clean-up"
[ ! -e "$T/a2.home/.local/share/claude-rs" ] && ok "migrations on removes it, as before" || bad "migrations on no longer removes what claude-rs left"

echo "== A4. the flake's own codex install goes when codexCli is off, even with migrations off =="
run a4 "" off flake_codex
H="$T/a4.home"
[ -e "$H/.local/bin/codex" ] || [ -L "$H/.local/bin/codex" ] && bad "the flake's codex link stayed" || ok "the flake's codex link was removed"
[ -d "$H/.local/share/codex" ] && bad "the flake's codex tree stayed" || ok "the flake's codex tree was removed"
has "and it says so" "$T/a4.log" "removed the Codex CLI install tree"

# ── B. installs ──────────────────────────────────────────────────────────────
echo "== B1. every toggle on: the downloads are attempted =="
run b1 "" on
has "vault's zip is requested" "$T/b1.calls" "releases.hashicorp.com/vault/9.9.9/vault_9.9.9_darwin_"
has "argo-rollouts' digest is requested" "$T/b1.calls" "api.github.com/repos/argoproj/argo-rollouts/releases/tags/v9.9.9"
has "mcp-remote's helper starts" "$T/b1.calls" "RAN mcp-remote-latest"
has "the MCP package helper starts" "$T/b1.calls" "RAN mcp-pins-latest"
has "the Google Photos installer starts" "$T/b1.calls" "RAN google-photos-mcp-install"
has "pymobiledevice3 is upgraded by name" "$T/b1.uv" "uv tool upgrade --managed-python --python 3.15 pymobiledevice3"

echo "== B2. cloudClis, mcpConfigs and devToolchains off: none of them =="
run b2 "cloudClis mcpConfigs devToolchains" on
hasnt "no vault request" "$T/b2.calls" "hashicorp.com"
hasnt "no argo-rollouts request" "$T/b2.calls" "argo-rollouts"
hasnt "mcp-remote's helper does not start" "$T/b2.calls" "RAN mcp-remote-latest"
hasnt "the MCP package helper does not start" "$T/b2.calls" "RAN mcp-pins-latest"
hasnt "the Google Photos installer does not start" "$T/b2.calls" "RAN google-photos-mcp-install"
hasnt "pymobiledevice3 is not touched" "$T/b2.uv" "pymobiledevice3 "
has "vault says why" "$T/b2.log" "off (sc.features.cloudClis)"
has "argo-rollouts says why" "$T/b2.log" "kubectl-argo-rollouts: off (sc.features.cloudClis)"
has "the MCP steps say why" "$T/b2.log" "off (sc.features.mcpConfigs)"
has "pymobiledevice3 says why" "$T/b2.log" "off (sc.features.devToolchains)"
has "the other tools still run (xcodes is asked)" "$T/b2.calls" "XcodesOrg/xcodes"

echo "== B3. the owner's own uv tool is never upgraded =="
for n in b1 b2; do
  hasnt "$n: no 'uv tool upgrade --all'" "$T/$n.uv" "--all"
  hasnt "$n: the owner's mytool is never upgraded" "$T/$n.uv" "UPGRADED mytool"
done
has "caliper-eval is still upgraded, by name (b1)" "$T/b1.uv" "UPGRADED caliper-eval"
has "pymobiledevice3 is still upgraded, by name (b1)" "$T/b1.uv" "UPGRADED pymobiledevice3"
has "caliper-eval is still upgraded with devToolchains off (b2): no toggle covers it" "$T/b2.uv" "UPGRADED caliper-eval"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
