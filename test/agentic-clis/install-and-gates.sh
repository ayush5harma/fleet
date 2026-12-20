#!/usr/bin/env bash
# The install step, the session helper and the `pending` items, all offline.
#
# Nothing here runs tools-update.sh whole (it installs gcloud, the AWS CLI and
# two menubar apps). The agy block is exercised by LIFTING IT OUT of the real
# script -- the same technique the resilience and messages suites use for an
# activation block -- so the assertions are about the code that actually ships
# rather than about a copy of it. Every network call is a stub on PATH.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# ── 1. The agy block, lifted out of tools-update.sh ──────────────────────────
# Everything between the section banner and the line that starts the toolbox
# (since #207 the parallel group's banner).
awk '/^# ── Antigravity CLI \(agy\), on the hosts that declare it/,/^# ── Google Cloud Toolbox, gcloud, AWS CLI: one/' \
  "$W/scripts/tools-update.sh" | sed '$d' > "$T/agy-block.sh"
if [ ! -s "$T/agy-block.sh" ]; then
  bad "could not lift the agy block out of tools-update.sh"
  printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1
fi
ok "lifted the agy block out of the real tools-update.sh ($(wc -l <"$T/agy-block.sh" | tr -d ' ') lines)"

# The blocks call download_parallel, which lives in lib/installers.sh and which
# tools-update.sh sources; lifting a block alone left it undefined ("command
# not found" on every install, 13 failures on 2026-10-07). Lift the REAL
# function too. It is offline here: it only reaches aria2c when one is on PATH,
# so each harness shadows aria2c with a function that fails, which sends the
# real function down its curl_retry path -- the stub each harness defines.
awk '/^download_parallel\(\) \{/,/^}/' "$W/scripts/lib/installers.sh" > "$T/download-parallel.sh"
if [ ! -s "$T/download-parallel.sh" ]; then
  bad "could not lift download_parallel out of lib/installers.sh"
  printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1
fi
ok "lifted download_parallel out of the real lib/installers.sh"

# The blocks name a failure through tu_fail (2026-12-11); lift the real one.
sed -n '/^fail_steps=""/,/^# Track a side-project app/p' "$W/scripts/tools-update.sh" > "$T/tufail.sh"

# A harness that supplies exactly what the block needs from its parent script.
# curl_retry, jq, shasum, tar, file and install are all real except curl_retry,
# which serves a local manifest and a local tarball.
mkbin() { mkdir -p "$T/bin"; printf '%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

# A real gzip tarball whose single member is named `antigravity` and is a
# genuine Mach-O -- /bin/echo, so the file(1) check has something true to say.
mkdir -p "$T/payload"
cp /bin/echo "$T/payload/antigravity"
tar -czf "$T/agy.tar.gz" -C "$T/payload" antigravity
SHA="$(shasum -a 512 "$T/agy.tar.gz" | cut -d' ' -f1)"

run_block() {  # run_block <declared> <manifest-json> [existing agy version]
  local declared="$1" manifest="$2" have="${3:-}"
  local h="$T/home"; rm -rf "$h"; mkdir -p "$h/.local/bin"
  if [ -n "$have" ]; then
    printf '#!/bin/sh\necho %s\n' "$have" > "$h/.local/bin/agy"; chmod +x "$h/.local/bin/agy"
  fi
  printf '%s' "$manifest" > "$T/manifest.json"
  cat > "$T/harness.sh" <<HARNESS
set -u
fail=0 fail_steps=""
. "$T/tufail.sh"
HOME="$h"
export PATH="$T/bin:\$PATH"
aria2c() { return 1; }
. "$T/download-parallel.sh"
curl_retry() {
  # \$1 is the max-time; \$2 the url; the rest are curl args.
  local url="\$2"; shift 2
  local flag="\${1:-}" dest="\${2:-}"
  case "\$url" in
    *manifests*) if [ "\$flag" = "-o" ]; then cat "$T/manifest.json" > "\$dest"; else cat "$T/manifest.json"; fi ;;
    *tar.gz*)    if [ "\$flag" = "-o" ]; then cat "$T/agy.tar.gz"   > "\$dest"; else cat "$T/agy.tar.gz";   fi ;;
    *) return 1 ;;
  esac
}
SC_ANTIGRAVITY_CLI=$declared
. "$T/agy-block.sh"
echo "HARNESS_FAIL=\$fail"
HARNESS
  bash "$T/harness.sh" 2>&1
}

GOOD_MANIFEST="{\"version\":\"9.9.9\",\"url\":\"https://x/cli_mac_arm64.tar.gz\",\"sha512\":\"$SHA\"}"

out="$(run_block 1 "$GOOD_MANIFEST")"
printf '%s' "$out" | grep -q 'agy 9.9.9 installed' \
  && ok "declared host: a checksum-matching build installs" \
  || bad "declared host: install did not happen -- $out"
[ -x "$T/home/.local/bin/agy" ] \
  && ok "declared host: the binary landed executable in ~/.local/bin" \
  || bad "declared host: no binary in ~/.local/bin"
printf '%s' "$out" | grep -q 'HARNESS_FAIL=0' \
  && ok "declared host: a clean install does not set fail" \
  || bad "declared host: fail was set on a clean install"

# The blind `curl | bash` this deliberately replaces would have run the
# vendor's `agy install`, which writes into the shell profile. Assert the
# block never invokes the binary it just installed, and never pipes anything
# into a shell. Comments are stripped first: the block NAMES both of these in
# prose, saying why it does neither, and that prose is worth keeping.
grep -vE '^[[:space:]]*#' "$T/agy-block.sh" | grep -qE '\$AGY_BIN" +install|agy +install' \
  && bad "the block runs 'agy install', which writes the shell profile" \
  || ok "the block never runs 'agy install' (the shell profile is Nix-rendered)"
grep -vE '^[[:space:]]*#' "$T/agy-block.sh" | grep -qE '\| *(ba)?sh( |$)' \
  && bad "the block pipes a downloaded script into a shell" \
  || ok "the block pipes nothing into a shell"

out="$(run_block 1 "$GOOD_MANIFEST" 9.9.9)"
printf '%s' "$out" | grep -q 'agy 9.9.9 is current' \
  && ok "an up-to-date binary is left alone" \
  || bad "an up-to-date binary was reinstalled -- $out"

BAD_SUM="{\"version\":\"9.9.9\",\"url\":\"https://x/cli_mac_arm64.tar.gz\",\"sha512\":\"deadbeef\"}"
out="$(run_block 1 "$BAD_SUM")"
printf '%s' "$out" | grep -q 'failed its sha512 check' \
  && ok "a checksum mismatch refuses to install" \
  || bad "a checksum mismatch did not stop the install -- $out"
[ -e "$T/home/.local/bin/agy" ] \
  && bad "a checksum mismatch still wrote the binary" \
  || ok "a checksum mismatch wrote no binary"
printf '%s' "$out" | grep -q 'HARNESS_FAIL=1' \
  && ok "a checksum mismatch sets fail, so the 24h stamp is not taken" \
  || bad "a checksum mismatch left fail unset"

# Offline is an EXPECTED state and must be a clean skip, never a failure:
# activation only stamps the 24h cache on exit 0, so failing here would re-run
# the whole external-tools pass on every switch.
out="$(run_block 1 '')"
printf '%s' "$out" | grep -q 'Could not read the agy release manifest' \
  && ok "an unreadable manifest is a clean skip" \
  || bad "an unreadable manifest did not skip cleanly -- $out"
printf '%s' "$out" | grep -q 'HARNESS_FAIL=0' \
  && ok "and it does not set fail" \
  || bad "an unreadable manifest set fail"

# A host that stopped declaring it has the binary removed: nothing updates it
# any more and it holds a Google OAuth credential.
h="$T/home"; rm -rf "$h"; mkdir -p "$h/.local/bin"; : > "$h/.local/bin/agy"
out="$(run_block 0 "$GOOD_MANIFEST")"
[ -e "$T/home/.local/bin/agy" ] \
  && bad "an undeclared host kept the agy binary" \
  || ok "an undeclared host has the agy binary removed"

# ── 2. tools-update no longer treats codex as a dropped tool ─────────────────
# Rewritten 2026-09-21 with the channel move. The assertion here used to be
# that the removal message named the UNMANAGED npm copy ("this fleet's codex
# comes from nixpkgs"), which was right for the one day codex was a store
# package. It is now installed by this very script, so what matters is that
# exactly one source exists: the script installs it, and packages.nix does not.
grep -q 'codex-package-\$CX_TARGET.tar.gz' "$W/scripts/tools-update.sh" \
  && ok "tools-update: codex is installed from the upstream release package" \
  || bad "tools-update: nothing installs codex any more"
grep -qE '^\s+codex$' "$W/hosts/common/packages.nix" \
  && bad "packages.nix declares codex again -- a store copy would sit behind the managed one on systemPath" \
  || ok "packages.nix: no store codex, so ~/.local/bin/codex is the only one"
grep -q 'codex-package_SHA256SUMS' "$W/scripts/tools-update.sh" \
  && ok "tools-update: the download is checked against the vendor's published sums" \
  || bad "tools-update: codex is downloaded without a checksum"
grep -vE '^[[:space:]]*#' "$W/scripts/tools-update.sh" | grep -qE 'curl[^|]*\|\s*(ba)?sh' \
  && bad "tools-update: codex is installed by piping a script into a shell" \
  || ok "tools-update: never curl | sh, the same rule as agy"

# ── 3. codex-session.sh, with and without the binary ─────────────────────────
mkbin tmux 'echo "tmux $*"'
sess() {  # sess <declared> <binary present>
  local declared="$1" have="$2" h="$T/sess"
  rm -rf "$h"; mkdir -p "$h/bin"
  [ "$have" = "1" ] && { printf '#!/bin/sh\nexit 0\n' > "$h/bin/codex"; chmod +x "$h/bin/codex"; }
  env -u SC_CODEX_CLI HOME="$h" SC_PATHS_ENV="$T/no-such-paths.env" \
    SC_CODEX_CLI="$declared" PATH="$h/bin:$T/bin:/usr/bin:/bin" \
    bash "$W/scripts/codex-session.sh" "$T" 2>&1
  printf 'RC=%s' "$?"
}

out="$(sess 0 1)"
printf '%s' "$out" | grep -q 'does not declare the Codex CLI' \
  && ok "codex-session: refuses on a host that did not declare it, even with the binary present" \
  || bad "codex-session: ran on an undeclared host -- $out"

out="$(sess 1 0)"
printf '%s' "$out" | grep -q 'declared for this Mac but not on PATH' \
  && ok "codex-session: names the switch, not an install, when the binary is absent" \
  || bad "codex-session: wrong message for a missing binary -- $out"
printf '%s' "$out" | grep -qi 'install it yourself' \
  && bad "codex-session: still tells the user to install codex by hand" \
  || ok "codex-session: no longer tells the user to install codex by hand"

out="$(sess 1 1)"
printf '%s' "$out" | grep -q 'tmux new-session -A -s codex' \
  && ok "codex-session: declared and present, it starts the tmux session" \
  || bad "codex-session: did not reach tmux -- $out"

# --remote must still answer without the binary, since it only prints advice.
out="$(env -u SC_CODEX_CLI HOME="$T/sess" PATH="$T/bin:/usr/bin:/bin" \
        SC_PATHS_ENV="$T/no-such-paths.env" bash "$W/scripts/codex-session.sh" --remote 2>&1)"
printf '%s' "$out" | grep -qi 'ssh\|mosh' \
  && ok "codex-session --remote still answers with the phone route" \
  || bad "codex-session --remote regressed -- $out"

# ── 4. `pending` names each sign-in only while its probe says missing ────────
mkbin security 'exit 44'   # no keychain item, non-prompting, the real exit code
# pend builds a scratch HOME shaped like the REAL post-login tree measured on
# 2026-09-21, because the previous version of this helper built the tree the
# CODE expected rather than the one agy writes -- it created
# ~/.gemini/antigravity and asserted the probe found it, so the suite agreed
# with the bug and `pending` told a signed-in Mac it was not signed in.
#
# `security` is stubbed through $HOME/.local/bin: sc_seed_path puts that
# directory in the PATH it builds, ahead of the caller's own, so a stub there
# wins over /usr/bin/security without needing the real keychain.
#
# pend <codex declared> <agy declared> <codex signed in> <agy state>
#   agy state: none      -- nothing under ~/.gemini (never run)
#              ran       -- what a FAILED login leaves (measured: brain/,
#                           conversations/, jetski_state.pbtxt, settings.json,
#                           installation_id -- and no onboarding.json)
#              signedin  -- adds cache/onboarding.json, mcp/, bin/, implicit/
#              keychain  -- not signed in by file, but the keychain item exists
#   $5 (optional): extra server names to create under mcp/
pend() {
  local h="$T/pend" state="$4" extra="${5:-}"
  rm -rf "$h"; mkdir -p "$h/bin" "$h/.local/bin" "$h/.codex" "$h/.gemini"
  printf '#!/bin/sh\nexit 0\n' > "$h/bin/codex"; chmod +x "$h/bin/codex"
  printf '#!/bin/sh\nexit 0\n' > "$h/bin/agy";   chmod +x "$h/bin/agy"
  # Default: the item is absent, which is exit 44 from the real tool.
  printf '#!/bin/sh\nexit 44\n' > "$h/.local/bin/security"; chmod +x "$h/.local/bin/security"
  [ "$3" = "1" ] && printf '{"x":1}\n' > "$h/.codex/auth.json"

  local st="$h/.gemini/antigravity-cli"
  case "$state" in
    none) ;;
    ran|signedin|keychain)
      mkdir -p "$st/brain" "$st/conversations" "$st/log" "$h/.gemini/config"
      printf 'x\n' > "$st/installation_id"
      printf '{}\n' > "$st/settings.json"
      : > "$st/jetski_state.pbtxt"; chmod 600 "$st/jetski_state.pbtxt"
      ;;
  esac
  if [ "$state" = "signedin" ]; then
    mkdir -p "$st/cache" "$st/bin" "$st/implicit" "$st/mcp/GitHub" "$st/mcp/grafana"
    printf '{"onboardingComplete":true}\n' > "$st/cache/onboarding.json"
    local srv
    for srv in $extra; do mkdir -p "$st/mcp/$srv"; done
  fi
  if [ "$state" = "keychain" ]; then
    printf '#!/bin/sh\nexit 0\n' > "$h/.local/bin/security"
    chmod +x "$h/.local/bin/security"
  fi

  HOME="$h" SC_PATHS_ENV="$T/no-such-paths.env" \
    SC_CODEX_CLI="$1" SC_ANTIGRAVITY_CLI="$2" \
    PATH="$h/bin:$T/bin:/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "$W/scripts/pending-setup.sh" 2>&1
}

out="$(pend 1 1 0 none)"
printf '%s' "$out" | grep -q 'Codex CLI is not signed in' \
  && ok "pending: names the codex sign-in when auth.json is absent" \
  || bad "pending: did not name the codex sign-in"
printf '%s' "$out" | grep -q 'codex mcp login indmoney' \
  && ok "pending: the codex item carries the MCP sign-ins too" \
  || bad "pending: the codex item does not mention the MCP sign-ins"
# Atlassian is single sign-in since 2026-11-30: every client shares ~/.mcp-auth,
# so Codex's own grant is no longer the path and must not be asked for.
printf '%s' "$out" | grep -q 'codex mcp login atlassian' \
  && bad "pending: still asks for a codex login to atlassian, which codex no longer uses" \
  || ok "pending: does not ask for a codex login to atlassian (it shares ~/.mcp-auth)"
# growwmcp cannot be authenticated from codex (Groww's authorization-server
# document declares issuer https://groww.in while being served from
# api.groww.in, which RFC 8414 forbids and codex enforces), so `pending` must
# not send the owner at a login that fails before the browser opens.
printf '%s' "$out" | grep -q 'codex mcp login growwmcp' \
  && bad "pending: still asks for a codex login to growwmcp, which fails server-side" \
  || ok "pending: does not ask for the growwmcp codex login that cannot succeed"
printf '%s' "$out" | grep -q 'Antigravity CLI (agy) is not signed in' \
  && ok "pending: names the agy sign-in when neither local signal is there" \
  || bad "pending: did not name the agy sign-in"

# The live defect of 2026-09-21: a tree that has RUN agy but never completed a
# login must still be reported, and the old probe could not tell the two apart
# because it watched a directory neither state creates.
out="$(pend 1 1 1 ran)"
printf '%s' "$out" | grep -q 'Antigravity CLI (agy) is not signed in' \
  && ok "pending: a failed-login tree still counts as not signed in" \
  || bad "pending: a tree agy merely ran in was mistaken for a sign-in"

out="$(pend 1 1 1 signedin)"
printf '%s' "$out" | grep -q 'Codex CLI is not signed in' \
  && bad "pending: still names the codex sign-in after auth.json exists" \
  || ok "pending: silent about codex once auth.json exists"
printf '%s' "$out" | grep -q 'Antigravity CLI (agy) is not signed in' \
  && bad "pending: STILL tells a signed-in Mac it is not signed in (the 2026-09-21 defect)" \
  || ok "pending: silent about the agy sign-in on a real post-login tree"

# The keychain item alone is the second signal, for a tree whose files were
# cleared but whose login survives.
out="$(pend 1 1 1 keychain)"
printf '%s' "$out" | grep -q 'Antigravity CLI (agy) is not signed in' \
  && bad "pending: ignored the keychain signal" \
  || ok "pending: the keychain item alone counts as signed in"

# All three OAuth remotes now use agy's stdio proxy and the existing
# mcp-remote cache; pending gives an interactive callback path when no tools
# have been listed yet, then falls silent for connected servers.
out="$(pend 1 1 1 signedin)"
for srv in atlassian growwmcp indmoney; do
  printf '%s' "$out" | grep -q "has not listed tools from $srv yet" \
    && ok "pending: names $srv proxy connection" \
    || bad "pending: missing $srv proxy connection"
done
printf '%s' "$out" | grep -q 'mcp-remote cache' \
  && ok "pending: names shared OAuth cache" \
  || bad "pending: does not name shared OAuth cache"
printf '%s' "$out" | grep -q 'right to Authenticate' \
  && bad "pending: still gives native Authenticate action" \
  || ok "pending: no obsolete native Authenticate action"
out="$(pend 1 1 1 signedin "atlassian growwmcp indmoney")"
for srv in atlassian growwmcp indmoney; do
  printf '%s' "$out" | grep -q "has not listed tools from $srv" \
    && bad "pending: still asks for connected $srv" \
    || ok "pending: silent about connected $srv"
done


out="$(pend 0 0 0 signedin)"
printf '%s' "$out" | grep -qE 'Antigravity CLI|telemetry cannot be turned off' \
  && bad "pending: named agy on a host that declares neither" \
  || ok "pending: a host that declares neither is never nagged about agy at all"
printf '%s' "$out" | grep -q 'Codex CLI is not signed in' \
  && bad "pending: asked for a codex sign-in on a host that declares none" \
  || ok "pending: a host that declares neither is never nagged about the codex sign-in"

# The generator's credential guard is a permanent stuck state, so `pending`
# carries it (PR #65 review). The marker is DATA -- one path -- read, never
# sourced.
h="$T/pend"
mkdir -p "$h/.cache/system-config"
printf '%s\n' "$h/.codex/config.toml" > "$h/.cache/system-config/codex-config.not-written"
out="$(HOME="$h" SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=0 \
       PATH="$h/bin:$T/bin:/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
       bash "$W/scripts/pending-setup.sh" 2>&1)"
printf '%s' "$out" | grep -q 'stopped rewriting it' \
  && ok "pending: names the codex config the generator refused to rewrite" \
  || bad "pending: the stuck generator state is invisible -- $out"
rm -f "$h/.cache/system-config/codex-config.not-written"

# A host that turned the feature off keeps auth.json on purpose -- deleting a
# sign-in is worse -- but nothing rotates it any more, so it is named once.
mkdir -p "$h/.codex"; printf '{"x":1}\n' > "$h/.codex/auth.json"
out="$(HOME="$h" SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=0 SC_ANTIGRAVITY_CLI=0 \
       PATH="$h/bin:$T/bin:/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
       bash "$W/scripts/pending-setup.sh" 2>&1)"
printf '%s' "$out" | grep -q 'nothing rotates it now' \
  && ok "pending: names a codex sign-in left behind on an undeclared host" \
  || bad "pending: an unrotated OpenAI token sits there unnamed -- $out"

# The agy install replaces the binary by RENAME, not in place: a 190 MB text
# file being written while an `agy` session runs is ETXTBSY (PR #65 review).
grep -vE '^[[:space:]]*#' "$T/agy-block.sh" | grep -q 'mv -f "\$AGY_BIN.new" "\$AGY_BIN"' \
  && ok "agy: the binary is replaced by an atomic rename, not written in place" \
  || bad "agy: install writes the live binary in place (ETXTBSY while a session runs)"

# ── 5. THE WHOLE SCRIPT'S END STATE, not one block's behaviour ──────────────
# This section exists because of generation 79 (2026-09-21). The install block
# above was correct in isolation and the suite proved it in isolation -- and on
# the real Mac the run printed
#   agy 1.2.7 installed -> $HOME/.local/bin/agy
#   removed Antigravity CLI binary (retired fleet-wide)
# because a 2026-08-30 retirement block a few hundred lines further down
# deleted the binary the install step had just downloaded, in the SAME run.
# 190 MB fetched and thrown away on every switch, with `agy` never on PATH.
#
# Lifting one block out and driving it is what missed that, so this runs the
# REAL tools-update.sh, whole, and asserts the state of the machine
# afterwards. It is the same gap the settings-floor defect had: both suites
# proved the new code's own behaviour and never the end state of a full run.
#
# Offline, and fast, through one mechanism worth recording: `sc_seed_path`
# PREPENDS the Nix profile to PATH, so a stub binary in a scratch directory
# can never shadow a store tool -- the first attempt at this test silently
# used the real curl and downloaded the real 190 MB agy. An exported shell
# FUNCTION wins instead, because bash resolves a function before it consults
# PATH and `export -f` carries it into the child bash. With curl failing
# instantly every download in the script takes its own documented clean-skip
# path, nothing is fetched, and the agy step reports "leaving agy at <ver>".
# BOTH tools in ONE run since 2026-09-21, and that is the point rather than
# tidiness: codex moved to its own upstream release that day, so
# ~/.local/bin/codex stopped being residue to delete and became a managed
# install exactly like agy's -- the same defect, one tool over, and the only
# way to see two blocks fighting is to run them together.
whole_run() {  # whole_run <agy declared> <codex declared> -> "<agy state> <codex state>"
  local agy_d="$1" cx_d="$2" h="$T/whole"
  rm -rf "$h"; mkdir -p "$h/.local/bin" "$h/.local/share/codex/0.0.0/bin"
  printf '#!/bin/sh\necho 1.2.7\n' > "$h/.local/bin/agy"
  chmod +x "$h/.local/bin/agy"
  # codex is installed as a TREE plus a symlink, so the fixture is one too --
  # including the vendor's own codex-package.json, which is what the script
  # reads to decide what is already installed.
  printf '#!/bin/sh\necho "codex-cli 0.0.0"\n' > "$h/.local/share/codex/0.0.0/bin/codex"
  chmod +x "$h/.local/share/codex/0.0.0/bin/codex"
  printf '{"version":"0.0.0","target":"aarch64-apple-darwin","entrypoint":"bin/codex"}\n' \
    > "$h/.local/share/codex/0.0.0/codex-package.json"
  ln -sfn "$h/.local/share/codex/0.0.0/bin/codex" "$h/.local/bin/codex"
  # tools-update also runs the two retire scripts, and usage-meter-retire.sh
  # works on the real /Applications here: with a label prefix in the caller's
  # shell it asked the LIVE launchd and could remove a real app folder (the
  # review of #363). No prefix, and a launchd stand-in under which nothing is
  # loaded, so neither script can retire anything outside the scratch home.
  printf '#!/bin/sh\nexit 113\n' > "$T/launchctl-none"; chmod +x "$T/launchctl-none"
  HOME="$h" SC_PATHS_ENV="$T/no-such-paths.env" SC_LAUNCHCTL="$T/launchctl-none" \
    SC_ANTIGRAVITY_CLI="$agy_d" SC_CODEX_CLI="$cx_d" SC_FEATURES_OFF="${WHOLE_FEATURES_OFF:-}" \
    env -u SC_LABEL_PREFIX bash "$W/scripts/tools-update.sh" testhost >"$T/whole-$agy_d$cx_d${WHOLE_FEATURES_OFF:+-nomig}.log" 2>&1
  { [ -e "$h/.local/bin/agy" ] && printf 'EXISTS' || printf 'GONE'; }
  printf ' '
  { [ -e "$h/.local/bin/codex" ] && [ -d "$h/.local/share/codex/0.0.0" ] \
      && printf 'EXISTS' || printf 'GONE'; }
}

# shellcheck disable=SC2317  # called indirectly, through the child bash
curl() { return 1; }
# shellcheck disable=SC2317
uv()   { return 1; }
export -f curl uv

t0=$(date +%s)
state="$(whole_run 1 1)"
t1=$(date +%s)
[ "${state% *}" = "EXISTS" ] \
  && ok "whole run, both ON: agy is still installed when the script ends ($((t1-t0))s)" \
  || bad "whole run, both ON: the script removed the agy it manages -- $(grep -i 'antigravity\|agy' "$T/whole-11.log" | tr '\n' ' ')"
grep -qi 'retired fleet-wide' "$T/whole-11.log" \
  && bad "whole run, both ON: the 2026-08-30 retirement block still fires on a declaring host" \
  || ok "whole run, both ON: the retirement block does not fire"

# The codex half of the same run. This is the assertion that would have caught
# generation 79 for agy, written before codex could repeat it: the install
# block and the retirement block must not both act on one declaring host.
[ "${state#* }" = "EXISTS" ] \
  && ok "whole run, both ON: codex is still installed when the script ends" \
  || bad "whole run, both ON: the script removed the codex it manages -- $(grep -i 'codex' "$T/whole-11.log" | tr '\n' ' ')"
grep -q 'removed unmanaged binary.*codex' "$T/whole-11.log" \
  && bad "whole run, both ON: the dropped-tool residue loop still deletes the managed codex" \
  || ok "whole run, both ON: codex is not treated as dropped-tool residue"
# Offline (curl fails), so the install must SKIP and say what it left behind,
# reading the version out of the payload's own manifest.
grep -q 'leaving codex at 0.0.0' "$T/whole-11.log" \
  && ok "whole run, both ON: offline leaves the installed codex and names its version" \
  || bad "whole run, both ON: the offline skip did not report the installed version -- $(grep -i 'codex' "$T/whole-11.log" | tr '\n' ' ')"

state="$(whole_run 0 0)"
[ "${state% *}" = "GONE" ] \
  && ok "whole run, both OFF: a leftover 190 MB agy binary is removed" \
  || bad "whole run, both OFF: the undeclared host kept the agy binary"
grep -qi 'not declared on this host' "$T/whole-00.log" \
  && ok "whole run, both OFF: and it says why it removed it" \
  || bad "whole run, both OFF: the removal was silent about its reason"
[ "${state#* }" = "GONE" ] \
  && ok "whole run, both OFF: the leftover codex binary and its 302 MB tree are removed" \
  || bad "whole run, both OFF: the undeclared host kept the codex install"
grep -q 'removed the Codex CLI install tree' "$T/whole-00.log" \
  && ok "whole run, both OFF: the tree is named, not just the symlink" \
  || bad "whole run, both OFF: the install tree was removed silently or not at all"

# The same run with sc.features.migrations off: a host that did not ask for
# clean-ups keeps an agy it may have installed itself (the script has no
# receipt for agy) and says what stayed and which toggle removes it, while
# the codex the script demonstrably installed (a link into its own tree) still
# goes with its toggle (review, 2026-12-12; test/tools-freshness/toggles.sh has
# the rest of the matrix).
WHOLE_FEATURES_OFF=migrations
state="$(whole_run 0 0)"
unset WHOLE_FEATURES_OFF
[ "${state% *}" = "EXISTS" ] \
  && ok "whole run, both OFF, migrations off: the agy binary is left alone" \
  || bad "whole run, both OFF, migrations off: agy was deleted without the migrations toggle"
grep -q 'left in place: .*/\.local/bin/agy .*sc\.features\.migrations' "$T/whole-00-nomig.log" \
  && ok "whole run, both OFF, migrations off: one line says what was left and which toggle removes it" \
  || bad "whole run, both OFF, migrations off: the leftover agy was not named -- $(grep -i 'agy' "$T/whole-00-nomig.log" | tr '\n' ' ')"
[ "${state#* }" = "GONE" ] \
  && ok "whole run, both OFF, migrations off: the codex install this flake made still goes with its toggle" \
  || bad "whole run, both OFF, migrations off: the flake's own codex install was kept"

# Exactly ONE place removes each binary, so an install and a retirement can
# never fight again. Comments stripped: both are discussed in prose above.
[ "$(grep -vE '^[[:space:]]*#' "$W/scripts/tools-update.sh" | grep -c 'rm -f "\$HOME/.local/bin/agy"')" = "1" ] \
  && ok "tools-update: exactly one place removes the agy binary" \
  || bad "tools-update: agy is removed from more than one place again"
[ "$(grep -vE '^[[:space:]]*#' "$W/scripts/tools-update.sh" | grep -c 'rm -f "\$HOME/.local/bin/codex"')" = "1" ] \
  && ok "tools-update: exactly one place removes the codex binary" \
  || bad "tools-update: codex is removed from more than one place again"

# The sign-in is never touched by any of this, on either host. Comments are
# stripped: the script DISCUSSES auth.json at length (saying it deliberately
# leaves it alone), and it is the CODE that must not name it.
grep -vE '^[[:space:]]*#' "$W/scripts/tools-update.sh" | grep -q 'auth\.json' \
  && bad "tools-update's code names auth.json -- it must never read or remove a credential" \
  || ok "tools-update never touches ~/.codex/auth.json"

unset -f curl uv

# ── 6. The codex install block, lifted out and driven ───────────────────────
# Section 5 proves the END STATE of a whole offline run; this proves what the
# install itself does when the network answers, which a run with curl stubbed
# to fail can never reach. Same technique as the agy block in section 1.
#
# The fixture is a REAL gzip tarball in the release's own layout -- bin/codex
# (a genuine Mach-O, /bin/echo, so the file(1) guard has something true to
# say) plus the vendor's codex-package.json -- and a REAL sha256, so the
# checksum path is exercised rather than stubbed past.
awk '/^# ── OpenAI Codex CLI, on the hosts that declare it/,/^# ── Antigravity CLI \(agy\), on the hosts that declare it/' \
  "$W/scripts/tools-update.sh" | sed '$d' > "$T/codex-block.sh"
[ -s "$T/codex-block.sh" ] \
  && ok "lifted the codex block out of the real tools-update.sh ($(wc -l <"$T/codex-block.sh" | tr -d ' ') lines)" \
  || bad "could not lift the codex block out of tools-update.sh"

CX_T="$(uname -m)"
case "$CX_T" in arm64|aarch64) CX_T=aarch64-apple-darwin ;; *) CX_T=x86_64-apple-darwin ;; esac
mkdir -p "$T/cxpay/bin"
cp /bin/echo "$T/cxpay/bin/codex"
printf '{"version":"9.9.9","target":"%s","entrypoint":"bin/codex"}\n' "$CX_T" > "$T/cxpay/codex-package.json"
tar -czf "$T/codex.tar.gz" -C "$T/cxpay" bin codex-package.json
CX_REAL_SHA="$(shasum -a 256 "$T/codex.tar.gz" | cut -d' ' -f1)"

# cxrun <tag-url> <sums body> [installed version]
# <tag-url> "" makes the redirect read fail, which is the offline case.
cxrun() {
  local tagurl="$1" sums="$2" have="${3:-}" h="$T/cxhome"
  rm -rf "$h"; mkdir -p "$h/.local/bin"
  if [ -n "$have" ]; then
    mkdir -p "$h/.local/share/codex/$have/bin"
    printf '{"version":"%s","target":"%s"}\n' "$have" "$CX_T" \
      > "$h/.local/share/codex/$have/codex-package.json"
    : > "$h/.local/share/codex/$have/bin/codex"; chmod +x "$h/.local/share/codex/$have/bin/codex"
    ln -sfn "$h/.local/share/codex/$have/bin/codex" "$h/.local/bin/codex"
  fi
  printf '%s' "$sums" > "$T/cxsums.txt"
  cat > "$T/cxharness.sh" <<HARNESS
set -u
fail=0 fail_steps=""
. "$T/tufail.sh"
HOME="$h"
SC_CODEX_CLI=1
aria2c() { return 1; }
. "$T/download-parallel.sh"
curl_retry() {
  local url="\$2"; shift 2
  case "\$url" in
    */releases/latest) [ -n "$tagurl" ] || return 1; printf '%s' "$tagurl" ;;
    *SHA256SUMS)       cat "$T/cxsums.txt" ;;
    *.tar.gz)          [ "\${1:-}" = "-o" ] && cat "$T/codex.tar.gz" > "\$2" || cat "$T/codex.tar.gz" ;;
    *) return 1 ;;
  esac
}
. "$T/codex-block.sh"
printf 'FAIL=%s\n' "\$fail"
HARNESS
  bash "$T/cxharness.sh" 2>&1
}

TAGURL="https://github.com/openai/codex/releases/tag/rust-v9.9.9"
GOOD_SUMS="$CX_REAL_SHA  codex-package-$CX_T.tar.gz"

out="$(cxrun "$TAGURL" "$GOOD_SUMS")"
printf '%s' "$out" | grep -q 'codex 9.9.9 installed' \
  && ok "codex install: a checksum-matching release is installed" \
  || bad "codex install: the happy path did not install -- $out"
[ -L "$T/cxhome/.local/bin/codex" ] \
  && ok "codex install: ~/.local/bin/codex is a symlink into the versioned tree" \
  || bad "codex install: ~/.local/bin/codex is not a symlink"
[ -x "$T/cxhome/.local/share/codex/9.9.9/bin/codex" ] \
  && ok "codex install: the whole package tree is installed, not just the binary" \
  || bad "codex install: the tree is missing"
printf '%s' "$out" | grep -q 'FAIL=0' \
  && ok "codex install: a successful install does not fail the run" \
  || bad "codex install: the happy path set fail -- $out"

# The 302 MB predecessor must not survive, since the store GC no longer does
# this for us -- the one cost of leaving nixpkgs that had to be paid in code.
out="$(cxrun "$TAGURL" "$GOOD_SUMS" 8.8.8)"
[ -d "$T/cxhome/.local/share/codex/8.8.8" ] \
  && bad "codex install: the previous version's 302 MB tree was left behind" \
  || ok "codex install: the previous version is retired"
printf '%s' "$out" | grep -q 'retired codex 8.8.8' \
  && ok "codex install: and says which version it retired" \
  || bad "codex install: the retirement was silent -- $out"

out="$(cxrun "$TAGURL" "$GOOD_SUMS" 9.9.9)"
printf '%s' "$out" | grep -q 'codex 9.9.9 is current' \
  && ok "codex install: an already-current version is a no-op" \
  || bad "codex install: not idempotent -- $out"

# SELF-HEAL, and it earned its place by effect: on the first real run of this
# on the personal Mac (2026-09-21) the install reported success and the symlink was
# gone moments later, while the tree it points into survived. Three further
# full runs did not reproduce it and the cause was never established -- so
# rather than assume it away, "current" is defined as the right version AND a
# working ~/.local/bin/codex, which makes the next run repair it. That is what
# happened on the real Mac: the following run reinstalled and it has been
# stable since.
rm -f "$T/cxhome/.local/bin/codex"
out="$(cd "$T" && bash "$T/cxharness.sh" 2>&1)"
printf '%s' "$out" | grep -q 'codex 9.9.9 is current' \
  && bad "codex install: a missing symlink still read as current, so nothing would repair it -- $out" \
  || ok "codex install: a tree with no symlink is NOT current, so the next run repairs it"
[ -L "$T/cxhome/.local/bin/codex" ] \
  && ok "codex install: and the repair really put the symlink back" \
  || bad "codex install: the symlink was not restored -- $out"

out="$(cxrun "$TAGURL" "0000000000000000000000000000000000000000000000000000000000000000  codex-package-$CX_T.tar.gz")"
printf '%s' "$out" | grep -q 'failed its sha256 check' \
  && ok "codex install: a checksum mismatch is refused, not installed" \
  || bad "codex install: a mismatched payload was accepted -- $out"
[ -e "$T/cxhome/.local/bin/codex" ] \
  && bad "codex install: a refused payload still reached ~/.local/bin" \
  || ok "codex install: nothing reaches PATH after a refusal"

out="$(cxrun "$TAGURL" "$CX_REAL_SHA  some-other-asset.tar.gz")"
printf '%s' "$out" | grep -q 'No published sha256' \
  && ok "codex install: an asset with no published sum is refused" \
  || bad "codex install: installed an asset the vendor published no sum for -- $out"

# The payload must also describe ITSELF as the release we asked for: a
# checksum proves the bytes arrived intact, not that they are this build.
out="$(cxrun "https://github.com/openai/codex/releases/tag/rust-v7.7.7" \
        "$CX_REAL_SHA  codex-package-$CX_T.tar.gz")"
printf '%s' "$out" | grep -q 'does not describe itself' \
  && ok "codex install: a payload whose own manifest disagrees with the tag is refused" \
  || bad "codex install: the payload's manifest is not checked against the tag -- $out"

out="$(cxrun "" "$GOOD_SUMS" 0.0.0)"
printf '%s' "$out" | grep -q 'leaving codex at 0.0.0' \
  && ok "codex install: offline leaves the installed version alone and says so" \
  || bad "codex install: the offline path is wrong -- $out"
printf '%s' "$out" | grep -q 'FAIL=0' \
  && ok "codex install: offline is a clean skip, so activation still stamps its 24h cache" \
  || bad "codex install: offline failed the run, which would re-run every external tool each switch"
[ -L "$T/cxhome/.local/bin/codex" ] \
  && ok "codex install: offline did not remove the working install" \
  || bad "codex install: offline destroyed the existing install"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
