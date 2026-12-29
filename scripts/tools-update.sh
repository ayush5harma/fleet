#!/usr/bin/env bash
# Installs/updates the CLI tools that live outside Nix: Claude Code, Google
# Cloud Toolbox, Google Cloud SDK (gcloud/gsutil/bq), AWS CLI v2,
# Claude for Safari (wrapper-app build; extension+bridge are
# flake files), wBlock (latest stable source build), and the Usage Meter / Stay Awake
# menubar apps —
# gcloud/aws are outside Nix because nixpkgs' libffi build is broken
# on macOS 26; each call site below has the specific reasoning.
#
# The activation script runs this automatically on every `darwin-rebuild switch`.
# Run it manually after that with: tools-update

set -uo pipefail

# --help first (2026-12-27): it used to be taken for nothing at all and
# the command simply ran. Every argument is read, because the shell alias
# passes this Mac's name first.
for _a in "$@"; do
  case "$_a" in
    -h|--help) cat <<'EOF'
Usage: tools-update

Installs or updates the tools fleet keeps outside Nix, each only where its
toggle is on: Claude Code, Codex, agy, the Google Cloud and AWS command line
tools, the MCP servers' packages, and the apps built from source. A plain
nix-switch runs it too. It takes no option.
EOF
      exit 0 ;;
    -*) echo "tools-update: unknown flag: $_a (try --help)" >&2; exit 2 ;;
  esac
done
unset _a

# $1 is the nix-darwin hostname, passed by activation.nix and the alias and
# read by nothing since the last host-gated tool went on 2026-08-30. A future
# per-host tool resolves it with HostName FIRST (generate-mcp-config.sh has
# the same fallback): nix-darwin pins HostName from networking.hostName, while
# macOS renames LocalHostName on a Bonjour collision ("<name>-2").

# Track partial failures so the caller (activation.nix) only refreshes its 24h
# stamp on a fully-successful run. Without this the script always exits 0 (no
# `set -e`; failures just echo "skipping"), so a transient failure would be
# masked for a day instead of retried on the next nix-switch.
fail=0
# WHICH step failed (2026-12-11). A bare `fail=1` made nix-switch say only
# "tools-update reported a failure", and on the run after wBlock's memo took
# over nothing on the console named the step. Every place that sets `fail`
# calls tu_fail with the step's name instead; tu_failed_line prints the one
# WARNING line the end of the run needs (nix-switch's summary keeps any line
# with WARNING in it). A plain string, not an array: bash 3.2 under `set -u`.
fail_steps=""
tu_fail() {   # tu_fail <step name>
  fail=1
  case ", $fail_steps, " in
    *", $1, "*) ;;
    *) fail_steps="${fail_steps:+$fail_steps, }$1" ;;
  esac
}
tu_failed_line() {
  [ "$fail" -eq 0 ] || echo "WARNING: tools-update: failed step(s): ${fail_steps:-unnamed}"
}
# A tool left as it is for any cause but a toggle that is off reaches
# nix-switch's summary (2026-12-22): the word WARNING is what puts a line there,
# and the offline and unbuildable skips had none. Neither sets `fail`. What
# could not be asked for -- a release that did not resolve, an upgrade that
# could not fetch -- shares ONE line: offline, nearly every tool is left behind
# at once, and a warning each pushed the failed steps out of the eight lines the
# summary shows. The names are a file because the parallel group's steps are
# subshells and the MCP and agentic-screens scripts are processes.
tu_behind() {   # tu_behind <name> <what happened>
  if [ -n "${TU_BEHIND_FILE:-}" ]; then
    # "error:" would put this detail in the summary beside the one line.
    printf '  %s\n' "${2//error:/error -}"
    printf '%s\n' "$1" >>"$TU_BEHIND_FILE"
  else
    printf '  WARNING: %s\n' "$2"
  fi
}
tu_behind_line() {
  [ -s "${TU_BEHIND_FILE:-}" ] || return 0
  # The summary shows a warning's first 110 characters (switch-ui.sh), and with
  # 14 names the list was cut mid-word there (measured 2026-12-23). So the line
  # is made to fit and says how many it left out; each name has its own detail
  # line above in the log.
  awk '!seen[$0]++ { a[n++] = $0 }
       END {
         head = sprintf("WARNING: tools-update: %d not updated (offline?): ", n)
         for (i = 0; i < n; i++) {
           add = (i ? ", " : "") a[i]
           tail = (n - i - 1) ? sprintf(", +%d more (see the log)", n - i - 1) : ""
           if (length(head out add tail) > 110) {
             out = out sprintf("%s+%d more (see the log)", (i ? ", " : ""), n - i); break
           }
           out = out add
         }
         print head out
       }' "$TU_BEHIND_FILE"
}
# Track a side-project app whose build was SKIPPED rather than attempted, which
# is NOT a failure (no Xcode yet, a paths.env that predates the variable) and so
# never sets `fail`. It still has to stop the input stamp advancing: the stamp's
# whole job is "the apps on disk were built from THESE store paths", and a skip
# means one of them was not. Without this, the next switch believes the new rev
# is installed while the app is a rev behind -- and for claude-for-safari that is
# exactly the half-updated hub/extension pair (a new hub, an old appex, `/pull`
# POST-only between them) this mechanism exists to prevent.
skipped=0

# Resolve this script's own directory (for the siblings src-inputs-stamp.sh and
# usage-meter-retire.sh) and scripts/lib/*.sh — same probe order as
# scripts/lib/secrets.sh.
_SCRIPTDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
[ -f "$_SCRIPTDIR/src-inputs-stamp.sh" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _SCRIPTDIR="$_sc_r/scripts"; }
_LIBDIR="$_SCRIPTDIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/installers.sh"
# Writable working copies of the read-only side-project store paths — see the
# menubar section at the bottom of this file, and scripts/lib/src.sh.
# shellcheck disable=SC1091
. "$_LIBDIR/src.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/parallel.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/uv-tools.sh"
unset _LIBDIR

# src_build <label> <script> [args...]: run one side-project build out of the
# writable copy sc_src_workdir just prepared, and stamp the copy's origin ONLY
# on success. An unstamped copy reads as fresh to the next run, so a failed
# build retries with --force instead of being reused as if it were current;
# all four side projects must keep that discipline, so it lives here.
src_build() {
  local label=$1 script=$2
  shift 2
  if bash "$SC_SRC_DIR/$script" "$@"; then
    sc_src_mark_built
  else
    echo "  $label build FAILED"
    tu_fail "$label"
  fi
}

# SC_SRC_* (the side-project store paths) come from /etc/system-config/paths.env;
# every SC_* value is a DEFAULT, so an operator export still wins.
sc_load_paths

# A clean-up that deletes something this flake did not install asks
# tu_migrations_on first. It is true only when paths.env (or an operator's own
# export of its codex/agy lines) was actually read AND sc.features.migrations
# is not off. The second half alone is not enough: sc_feature_off reads a
# missing paths.env as "every toggle on" so the other gates keep working on a
# Mac that predates the toggles, and for a DELETION that default is the unsafe
# one. paths-env.nix always renders SC_CODEX_CLI and SC_ANTIGRAVITY_CLI (0 or
# 1), so an unset pair means no paths.env was read, and nothing is deleted.
tu_paths_known() { [ -n "${SC_CODEX_CLI+x}" ] || [ -n "${SC_ANTIGRAVITY_CLI+x}" ]; }
tu_migrations_on() { tu_paths_known && ! sc_feature_off migrations; }
# tu_feature_on <name>: the same proof for an INSTALL that only one toggle
# owns (2026-12-13). Those sections used to run on any Mac with toolsUpdate on,
# whatever the owning toggle said, and sc_feature_off alone would still run
# them when no paths.env was read; so they start only when paths.env was read
# and the toggle is not off.
tu_feature_on() { tu_paths_known && ! sc_feature_off "$1"; }
# tu_why_off <tool> <toggle text>: the reason a tu_feature_on section did not run.
# "off (sc.features.X)" was printed for both causes, and it is false on a Mac
# whose paths.env was not read or predates the SC_CODEX_CLI lines: the toggle
# may well be on there (review of 2026-12-20).
tu_why_off() {
  if tu_paths_known; then
    echo "off (sc.features.$2)"
  else
    echo "WARNING: $1 not run: /etc/system-config/paths.env was not read or predates this script, so sc.features.$2 is not known to be on (a switch renders it)"
  fi
}
# tu_left <path> <why>: the one line for something a clean-up would have
# deleted and did not.
tu_left() {
  echo "  left in place: $1 ($2; sc.features.migrations on removes it)"
}

# sc.features.toolsUpdate off: nothing is installed outside Nix, from any
# caller (the switch's activation entry and nix-switch alike).
if sc_feature_off toolsUpdate; then
  echo "tools-update: off (sc.features.toolsUpdate) -- nothing installed outside Nix"
  exit 0
fi

# Exported so the parallel steps and the child scripts add to the one list.
TU_BEHIND_FILE="$(mktemp "${TMPDIR:-/tmp}/tools-behind.XXXXXX")" || TU_BEHIND_FILE=""
export TU_BEHIND_FILE

# Home Manager's activation PATH is store-only; seed the Nix profile
# locations (and the system tail, for curl/tar/codesign/pkgutil/xcrun) so the
# tools below all resolve.
sc_seed_path

# curl_retry (scripts/lib/installers.sh) retries any failure at the shell level.
# Activation races with a flaky network (VPN coming up, captive portal), and the
# Claude Code release CDN (downloads.claude.ai, reached via the claude.ai/install.sh
# redirect) intermittently drops the TLS connection mid-transfer: "SSL_read:
# unexpected eof while reading" — curl's own --retry does not reliably re-attempt
# that inside a redirect chain. Every call below passes 900s (this script's own
# transfers are far smaller than an Xcode xip, fetch-installers.sh's 1800s).

# ── Claude Code ──────────────────────────────────────────────────────────────
# claude.ai/install.sh downloads and re-installs the newest build on EVERY
# run -- 30.9 s of a 62.8 s run with nothing to do (the personal Mac, 2026-09-21) -- and a current install gains nothing from it. So
# ask the release endpoint install.sh itself reads, for the channel `claude
# install` follows (autoUpdatesChannel, default "latest"), and install only
# when it names another version than `claude --version` (review finding F10,
# issue #200).
#
# NO DOWNLOADED SCRIPT RUNS (security review r3, M1, 2026-12-05). Until then
# the block fetched claude.ai/install.sh on every update and ran it: whatever
# that URL served ran as the user, checked by nothing. claude_install_verified
# does that script's steps itself and adds the check that authenticates:
# the binary for this platform must match the release manifest's sha256 AND
# satisfy an Apple-anchored code requirement naming Anthropic's Developer ID
# team (Q6L2SF6YDW) and the identifier com.anthropic.claude-code, both read
# off the installed binary that day, before it runs `claude install` (the
# launcher and shell setup that ends install.sh). The manifest comes from the
# same host as the binary, so the hash alone proves only an intact download;
# the signature is what a rewritten host could not forge. Anthropic also
# publishes manifest.json.sig, a GPG signature whose key this fleet does not
# pin, so it is not used. One consequence is deliberate: with the endpoint
# unreachable, or answering something that is not a version, there is nothing
# to verify, so the block warns and installs nothing (it used to run the
# script anyway).
# sc.features.claudeCode off: neither the install nor its TCC identity.
if sc_feature_off claudeCode; then
  echo "Claude Code: off (sc.features.claudeCode) — install and TCC identity skipped"
else
CLAUDE_RELEASES="${CLAUDE_RELEASES:-https://downloads.claude.ai/claude-code-releases}"
CLAUDE_TEAM_ID="Q6L2SF6YDW"
CLAUDE_CODESIGN="${CLAUDE_CODESIGN:-/usr/bin/codesign}"
claude_install_verified() {   # claude_install_verified <version>
  local v="$1" plat d want got rc=0
  case "$(uname -m)" in
    arm64) plat=darwin-arm64 ;;
    x86_64) plat=darwin-x64
            # A Rosetta shell on Apple silicon still gets the native build, as install.sh does.
            [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = 1 ] && plat=darwin-arm64 ;;
    *) echo "  Claude Code: no build for $(uname -m) — skipping"; tu_fail "Claude Code"; return 1 ;;
  esac
  d=$(mktemp -d) || { tu_fail "Claude Code"; return 1; }
  if ! curl_retry 900 "$CLAUDE_RELEASES/$v/manifest.json" -o "$d/manifest.json"; then
    echo "  Claude Code: could not fetch the $v manifest — skipping"; rm -rf "$d"; tu_fail "Claude Code"; return 1
  fi
  want=$(jq -r --arg p "$plat" '.platforms[$p].checksum // empty' "$d/manifest.json" 2>/dev/null)
  if ! [[ "$want" =~ ^[0-9a-f]{64}$ ]]; then
    echo "  Claude Code: the $v manifest names no sha256 for $plat — not installed"; rm -rf "$d"; tu_fail "Claude Code"; return 1
  fi
  if ! curl_retry 900 "$CLAUDE_RELEASES/$v/$plat/claude" -o "$d/claude"; then
    echo "  Claude Code: could not download $v — skipping"; rm -rf "$d"; tu_fail "Claude Code"; return 1
  fi
  got=$(/usr/bin/shasum -a 256 "$d/claude" 2>/dev/null | cut -d' ' -f1)
  if [ "$got" != "$want" ]; then
    echo "  Claude Code $v: the download does not match the manifest's sha256 — not installed"; rm -rf "$d"; tu_fail "Claude Code"; return 1
  fi
  if ! "$CLAUDE_CODESIGN" --verify --strict \
       -R="anchor apple generic and identifier \"com.anthropic.claude-code\" and certificate leaf[subject.OU] = \"$CLAUDE_TEAM_ID\"" \
       "$d/claude" >/dev/null 2>&1; then
    echo "  Claude Code $v: not signed by Anthropic's Developer ID ($CLAUDE_TEAM_ID) — not installed"; rm -rf "$d"; tu_fail "Claude Code"; return 1
  fi
  chmod +x "$d/claude"
  # `claude install` opens /dev/tty for interactive setup, and during a switch
  # the controlling terminal is attached: detach (setsid, when present) and
  # feed it EOF so it runs unattended. Its exit status is the step's, or a
  # half-installed tool would read as done.
  if command -v setsid >/dev/null 2>&1; then
    (cd "$d" && setsid "$d/claude" install </dev/null) || rc=$?
  else
    (cd "$d" && "$d/claude" install </dev/null) || rc=$?
  fi
  rm -rf "$d"
  [ "$rc" -eq 0 ] || { echo "  Claude Code installer exited non-zero"; tu_fail "Claude Code"; return 1; }
  echo "  Claude Code $v installed (sha256 and Developer ID $CLAUDE_TEAM_ID verified)"
}
claude_channel="$(jq -r '.autoUpdatesChannel // "latest"' "$HOME/.claude/settings.json" 2>/dev/null || true)"
case "$claude_channel" in stable|latest) ;; *) claude_channel=latest ;; esac
claude_want="$(curl -fsS --max-time 10 "$CLAUDE_RELEASES/$claude_channel" 2>/dev/null | tr -d '[:space:]')"
# The answer becomes a URL path below: a version and nothing else.
[[ "$claude_want" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?$ ]] || claude_want=""
claude_have="$(claude --version 2>/dev/null | awk 'NR == 1 { print $1 }')"
if [ -n "$claude_want" ] && [ "$claude_have" = "$claude_want" ]; then
  echo "Claude Code $claude_have is the current $claude_channel release — installer skipped"
elif [ -z "$claude_want" ]; then
  echo "  WARNING: the Claude Code release endpoint gave no version — nothing to verify, so nothing installed (${claude_have:-not installed} kept)"
  tu_fail "Claude Code"
else
  echo "Updating Claude Code (${claude_have:-not installed} -> $claude_want)..."
  claude_install_verified "$claude_want"
fi
unset claude_channel claude_want claude_have

# TCC keys a bare executable by path, so the updater's new
# ~/.local/share/claude/versions/<x.y.z> loses every grant made to the old one;
# make the current version's ClaudeCode.app bundle ready here too, so the first
# launch after an update does not have to. Never fatal.
echo "==> Claude Code TCC identity"
_CT=""
for _c in "$HOME/.local/bin/claude-tcc" \
          "$_SCRIPTDIR/claude-tcc.sh"; do
  [ -f "$_c" ] && { _CT="$_c"; break; }
done
if [ -z "$_CT" ]; then
  echo "  WARNING: Claude Code TCC identity: claude-tcc not found — skipping"
else
  bash "$_CT" refresh || true
fi
fi

# ── claude-rs, retired 2026-11-30: one-time removal of what it left ─────────
# The owner went back to stock Claude Code on both Macs (a benchmark against
# 2.1.332 put claude-rs 0.16.3-fork.2 behind on 5 of 6 metrics), and this
# script no longer installs claude-rs. What earlier runs and claude-rs itself
# left behind goes at each Mac's next run: the ~/.local/bin link only while it
# still points into ~/.local/share/claude-rs (anything else by that name is
# not ours), and each directory only while it is a real directory, never a
# symlink to somewhere else. The launchd agent of the retired upstream watch
# needs nothing here: home-manager boots out an agent whose definition is
# gone. Held while a claude-rs process runs, because its bridge still reads
# files under its install root. Silent once nothing is left; drop the block
# once both Macs have run it. A deletion, so tu_migrations_on decides: with no
# paths.env read, nothing is removed.
if ! tu_migrations_on; then
  :
elif pgrep -x claude-rs >/dev/null 2>&1; then
  echo "==> claude-rs retired: a claude-rs session is still running; its files go at the next run"
else
  cr_removed=()
  cr_root="$HOME/.local/share/claude-rs"
  cr_link="$HOME/.local/bin/claude-rs"
  if [ -L "$cr_link" ]; then
    case "$(readlink "$cr_link")" in
      "$cr_root"/*) rm -f -- "$cr_link" && cr_removed+=("$cr_link") ;;
    esac
  fi
  for cr_dir in "$cr_root" \
      "$HOME/.cache/system-config/claude-rs" \
      "$HOME/Library/Application Support/claude-code-rust" \
      "$HOME/.cache/system-config/claude-rs-upstream" \
      "$HOME/.local/state/system-config/claude-rs-upstream"; do
    { [ -d "$cr_dir" ] && [ ! -L "$cr_dir" ]; } || continue
    rm -rf -- "$cr_dir" && cr_removed+=("$cr_dir")
  done
  cr_log="$HOME/.cache/system-config/claude-rs-upstream-watch.launchd.log"
  if [ -f "$cr_log" ] && [ ! -L "$cr_log" ]; then
    rm -f -- "$cr_log" && cr_removed+=("$cr_log")
  fi
  if [ "${#cr_removed[@]}" -gt 0 ]; then
    echo "==> claude-rs retired: removed ${cr_removed[*]}"
  fi
  unset cr_removed cr_root cr_link cr_dir cr_log
fi

# Residue from tools this script STOPPED managing (Copilot CLI, dropped
# 2026-08-22, and codex's old NPM install). Dropping the update step alone
# left credential-holding network CLIs frozen at their last builds on
# systemPath (and a 155 MB copilot binary on a ~90%-full disk) with nothing
# ever updating or removing them. Idempotent: rm -f/-rf on absent paths is a
# no-op.
#
# `~/.local/bin/codex` IS NO LONGER RESIDUE -- it is this fleet's managed
# install since 2026-09-21 (the block below), so it is deliberately NOT in
# this loop any more. The NPM tree still is: nothing here installs codex
# through npm, so a `@openai/codex` module directory can only be the 2026-08
# leftover, and an npm install puts its own shim on PATH.
#
# NOTHING HERE WAS INSTALLED BY A RECEIPT: a copilot binary or an npm codex
# tree in these places may be the owner's own, put there by hand since. So the
# deletion is a migration (sc.features.migrations), not part of keeping the
# tools this flake installs current; off, or with no paths.env to say, they
# stay and one line names them.
if [ -e "$HOME/.local/bin/copilot" ] || [ -L "$HOME/.local/bin/copilot" ]; then
  if tu_migrations_on; then
    rm -f "$HOME/.local/bin/copilot" \
      && echo "  removed unmanaged binary (dropped tool): $HOME/.local/bin/copilot"
  else
    tu_left "$HOME/.local/bin/copilot" "a Copilot CLI this flake stopped managing"
  fi
fi
if [ -d "$HOME/.local/lib/node_modules/@openai/codex" ]; then
  if tu_migrations_on; then
    rm -rf "$HOME/.local/lib/node_modules/@openai/codex" \
      && echo "  removed unmanaged npm install of codex (this fleet installs the release tarball): @openai/codex"
  else
    tu_left "$HOME/.local/lib/node_modules/@openai/codex" "an npm install of codex this flake does not manage"
  fi
fi

# ── OpenAI Codex CLI, on the hosts that declare it ──────────────────────────
# sc.features.codexCli -> SC_CODEX_CLI in paths.env.
#
# CHANNEL HISTORY, so the next reader does not relitigate it. Codex came from
# NIXPKGS for exactly one day -- PR #65 (2026-09-20) put it in packages.nix,
# and it was the right answer to the 2026-08-22 removal, whose objection was
# never the tool but an UNMANAGED npm copy in ~/.local/bin with no updater
# beside a credential file. What nixpkgs cannot do is be current, and the
# owner's standing instruction is that the tools this flake installs are
# always latest. The three numbers that decided it, all measured 2026-09-20:
# upstream published 0.155.1 on 2026-09-18; `nix eval
# nixpkgs-unstable#codex.version` answered 0.154.0; and a full `nix flake
# update` to nixpkgs-unstable HEAD still left `codex --version` at 0.154.0.
# A tool that ships several times a week is permanently a packaging cycle
# behind there, and Claude Code and agy already come from upstream.
#
# WHAT IS GIVEN UP, said plainly: flake.lock no longer pins the version, so
# two Macs can differ until both switch, and the Nix store GC no longer
# retires the old build -- which is why this block retires the previous
# version itself (302 MB extracted, so leaving them to pile up is not an
# option the store used to make for us).
#
# WHAT IS NOT GIVEN UP: the objection that got codex removed in August stays
# answered. This is a MANAGED install -- one updater, one source, a vendor
# checksum, and a version that can only move at a `tools-update` run. Codex's
# own `codex update` stays inert either way and that was measured, not
# assumed: from the Nix store path it exits 1 with "Could not detect the
# Codex installation method", and `codex doctor` says why -- `install method:
# other`, `managed by npm: no - bun: no - pnpm: no` -- so the updater only
# acts on a package-manager install, which a plain extracted tree is not.
# There is no lever if that ever changed: the binary carries no
# CODEX_*_UPDATE variable and no auto_update config key (strings over
# 0.154.0: only CODEX_MANAGED_BY_{NPM,BUN,PNPM,VITE_PLUS} and
# CODEX_MANAGED_PACKAGE_ROOT), so there is no AGY_CLI_DISABLE_AUTO_UPDATE
# equivalent to declare. `codex doctor` reporting "install method: other" is
# the check that it is still inert.
#
# NOT `curl | sh`, the same rule as agy: the release is fetched, its sha256
# checked against the vendor's own published sums, and a mismatch is a refusal
# rather than an install.
#
# THE RELEASE IS A TREE, NOT A BINARY, and that decides the layout. Measured
# on rust-v0.155.1: `codex-package-aarch64-apple-darwin.tar.gz` unpacks to
# `bin/codex`, `bin/codex-code-mode-host`, `codex-path/rg`,
# `codex-resources/voice/...` and a `codex-package.json` naming its own
# `version`, `target`, `entrypoint`, `resourcesDir` and `pathDir` -- 302 MB.
# `bin/codex` answers `--version` on its own, but the siblings are what the
# voice host, the code-mode host and the bundled ripgrep resolve, so the whole
# tree is installed under ~/.local/share/codex/<version> and ~/.local/bin/codex
# is a symlink into it. That is the AWS CLI's shape in this same script, for
# the same reason.
#
# The `-package-` variant is also the ONLY one the vendor publishes a checksum
# for: `codex-package_SHA256SUMS` covers the package tarballs, while the plain
# `codex-aarch64-apple-darwin.tar.gz` has no sums entry and no sigstore bundle
# on the darwin targets. An unchecked download is not an option here, so the
# checksum decides which asset is used.
#
# The tag is resolved through the `/releases/latest` REDIRECT rather than the
# GitHub API: it costs none of the 60 unauthenticated API requests an hour,
# which the toolbox block below already spends one of and whose exhaustion
# would silently stop this working.
if [ "${SC_CODEX_CLI:-0}" = "1" ]; then
  echo "Updating OpenAI Codex CLI..."
  CX_BIN="$HOME/.local/bin/codex"
  CX_ROOT="$HOME/.local/share/codex"
  case "$(uname -m)" in
    arm64|aarch64) CX_TARGET="aarch64-apple-darwin" ;;
    x86_64|amd64)  CX_TARGET="x86_64-apple-darwin" ;;
    *) CX_TARGET="" ;;
  esac
  # What is installed is the payload's OWN manifest, never a stamp we write:
  # a file this script writes can drift from the tree beside it, and the
  # vendor's cannot. An unreadable one reads as "not installed", which is the
  # safe direction -- it reinstalls rather than believing a broken tree.
  CX_HAVE=$(jq -r '.version // empty' \
    "$(readlink "$CX_BIN" 2>/dev/null | sed 's|/bin/codex$||')/codex-package.json" \
    2>/dev/null || true)
  if [ -z "$CX_TARGET" ]; then
    echo "  WARNING: codex: unsupported architecture $(uname -m) — skipping"
  else
    # `%{url_effective}` after curl's own redirect following, because
    # curl_retry passes -L and there is no Location header left to read.
    CX_TAG=$(curl_retry 120 "https://github.com/openai/codex/releases/latest" \
      -o /dev/null -w '%{url_effective}' 2>/dev/null | sed 's|.*/tag/||')
    case "$CX_TAG" in
      rust-v*) CX_WANT="${CX_TAG#rust-v}" ;;
      *) CX_WANT="" ;;
    esac
    CX_URL="https://github.com/openai/codex/releases/download/$CX_TAG"
    CX_ASSET="codex-package-$CX_TARGET.tar.gz"
    if [ -z "$CX_WANT" ]; then
      # Offline or a redirect we cannot parse is an EXPECTED state and a clean
      # skip, never a failure: activation only stamps its 24h cache on exit 0,
      # so failing here would re-run the whole external-tools pass on every
      # switch (the toolbox block below carries the same reasoning at length).
      tu_behind codex "Could not resolve the latest codex release (offline?) — leaving codex at ${CX_HAVE:-not installed}"
    elif [ "$CX_HAVE" = "$CX_WANT" ] && [ -x "$CX_BIN" ]; then
      echo "  codex $CX_HAVE is current"
    else
      CX_TMP=$(mktemp -d)
      CX_SUMS=$(curl_retry 120 "$CX_URL/codex-package_SHA256SUMS" 2>/dev/null || true)
      CX_SHA=$(printf '%s\n' "$CX_SUMS" | awk -v a="$CX_ASSET" '$2 == a { print $1; exit }')
      if [ -z "$CX_SHA" ]; then
        echo "  No published sha256 for $CX_ASSET in $CX_TAG — NOT installed (leaving codex at ${CX_HAVE:-not installed})"
        tu_fail "codex"
      elif ! download_parallel 900 "$CX_URL/$CX_ASSET" "$CX_TMP/codex.tar.gz"; then
        echo "  Failed to download codex $CX_WANT — skipping"; tu_fail "codex"
      elif [ "$(shasum -a 256 "$CX_TMP/codex.tar.gz" | cut -d' ' -f1)" != "$CX_SHA" ]; then
        # agy's "Security Halt", the same rule: a mismatch is a corrupted or
        # substituted payload, never something to install anyway.
        echo "  codex $CX_WANT failed its sha256 check — NOT installed"; tu_fail "codex"
      elif ! tar -xzf "$CX_TMP/codex.tar.gz" -C "$CX_TMP" 2>/dev/null; then
        echo "  codex $CX_WANT archive could not be extracted — skipping"; tu_fail "codex"
      elif [ "$(jq -r '.version // empty' "$CX_TMP/codex-package.json" 2>/dev/null)" != "$CX_WANT" ] \
        || [ "$(jq -r '.target  // empty' "$CX_TMP/codex-package.json" 2>/dev/null)" != "$CX_TARGET" ]; then
        # The payload's own manifest must agree with the release we asked for.
        # A checksum proves the bytes arrived intact, not that they are the
        # build for this tag and this architecture.
        echo "  codex $CX_WANT does not describe itself as $CX_WANT/$CX_TARGET — skipping"; tu_fail "codex"
      elif ! /usr/bin/file -b "$CX_TMP/bin/codex" | grep -q 'Mach-O'; then
        # Same guard as agy and the toolbox: never put something on PATH that
        # is not a binary, whatever the checksum said it was.
        echo "  codex $CX_WANT has no Mach-O bin/codex — skipping"; tu_fail "codex"
      else
        mkdir -p "$CX_ROOT" "$HOME/.local/bin"
        /usr/bin/xattr -dr com.apple.quarantine "$CX_TMP" 2>/dev/null || true
        # Publish the tree by RENAME, so ~/.local/share/codex/<v> is either
        # the whole 302 MB or absent, never a half-extracted tree a symlink
        # already points into. A previous copy of the same version is replaced
        # rather than merged, since a merge would leave files from a rebuilt
        # release behind.
        # ${var:?} on both halves: this is an `rm -rf` of a composed path, and
        # an empty CX_ROOT or CX_WANT would make it `rm -rf /` (SC2115).
        rm -rf "${CX_ROOT:?}/${CX_WANT:?}.new" "${CX_ROOT:?}/${CX_WANT:?}"
        if mv "$CX_TMP" "$CX_ROOT/$CX_WANT.new" && mv "$CX_ROOT/$CX_WANT.new" "$CX_ROOT/$CX_WANT"; then
          CX_TMP=""   # moved, so the cleanup below must not remove it
          # ln -sfn is NOT atomic when the target is an existing symlink (it
          # unlinks first), and this symlink is on PATH for every shell and
          # every `codex-session`. Link to a temp name in the same directory
          # and rename over: the path is never absent, and a running codex
          # keeps the inode it started from -- the agy ETXTBSY lesson applied
          # to a symlink.
          ln -sfn "$CX_ROOT/$CX_WANT/bin/codex" "$CX_BIN.new" \
            && mv -f "$CX_BIN.new" "$CX_BIN" \
            && echo "  codex $CX_WANT installed -> $CX_BIN -> $CX_ROOT/$CX_WANT/bin/codex" \
            || { rm -f "$CX_BIN.new"; echo "  Could not point $CX_BIN at codex $CX_WANT — skipping"; tu_fail "codex"; }
          # Retire every other version. The store GC used to do this; nothing
          # does now, and each tree is 302 MB.
          for _cx_old in "$CX_ROOT"/*; do
            [ -d "$_cx_old" ] || continue
            [ "$(basename "$_cx_old")" = "$CX_WANT" ] && continue
            rm -rf "$_cx_old" && echo "  retired codex $(basename "$_cx_old")"
          done
          unset _cx_old
        else
          echo "  Could not publish codex $CX_WANT into $CX_ROOT — skipping"; tu_fail "codex"
        fi
      fi
      [ -n "$CX_TMP" ] && rm -rf "$CX_TMP"
    fi
  fi
  unset CX_BIN CX_ROOT CX_TARGET CX_HAVE CX_TAG CX_WANT CX_URL CX_ASSET CX_TMP CX_SUMS CX_SHA
fi
# No `else` here on purpose, the same shape as agy since 2026-09-21: removing
# codex on an undeclared host is the retirement block further down. Two
# removal sites for one binary is how the agy install and the agy retirement
# came to fight each other in the same run.

# ── Antigravity CLI (agy), on the hosts that declare it ─────────────────────
# sc.features.antigravityCli -> SC_ANTIGRAVITY_CLI in paths.env. NOT in
# nixpkgs (checked 2026-09-20: `antigravity` there is the IDE,
# meta.mainProgram = "antigravity-ide"; there is no `agy`), so it belongs
# here with gcloud and the AWS CLI rather than in packages.nix.
#
# NOT `curl -fsSL https://antigravity.google/cli/install.sh | bash`, which is
# the vendor's documented path and which this repo refuses for any vendor
# installer that moves. The installer was READ
# first (2026-09-20, sha256 ee1ea43c...) and what it does is worth copying
# rather than piping: it asks a manifest endpoint for {version, url, sha512},
# downloads the tarball, verifies the sha512 and refuses on a mismatch
# ("Security Halt"), extracts one binary and clears its quarantine flag. So
# this block does exactly that, against the same manifest, with the checksum
# verified by us -- which turns an unpinned pipe into a checked download whose
# failure mode is a skip.
#
# Two things the vendor's script does that this deliberately does NOT.
# (1) Its last step is `agy install`, which "configures shell environment" --
#     it writes PATH and alias lines into the user's shell profile. This
#     fleet's shell config is entirely Nix-rendered (home/shell.nix over a
#     store symlink), so that write has nowhere to land and nothing to gain:
#     ~/.local/bin is already on systemPath.
# (2) It exits early when the binary already exists, printing "the Antigravity
#     CLI automatically self-updates in the background during regular runs" --
#     i.e. upstream's answer to updating is the tool updating itself. That is
#     the shape this fleet does not allow (the codex block above is the same
#     lesson from the other side), so AGY_CLI_DISABLE_AUTO_UPDATE=true is a
#     declared session variable (home/shell.nix) and the version this installs
#     is the version that runs until the next switch. Note what that is NOT:
#     the manifest supplies the version AND the sha512, so nothing here is
#     pinned and the checksum is integrity against a corrupt transfer, not
#     against the vendor moving the build (PR #65 review). The property being
#     bought is "it can only move at a switch".
#
# The tarball's member is named `antigravity`, not `agy` (measured).
if [ "${SC_ANTIGRAVITY_CLI:-0}" = "1" ]; then
  echo "Updating Antigravity CLI (agy)..."
  AGY_BIN="$HOME/.local/bin/agy"
  case "$(uname -m)" in
    arm64|aarch64) AGY_PLATFORM="darwin_arm64" ;;
    x86_64|amd64)  AGY_PLATFORM="darwin_amd64" ;;
    *) AGY_PLATFORM="" ;;
  esac
  if [ -z "$AGY_PLATFORM" ]; then
    echo "  WARNING: agy: unsupported architecture $(uname -m) — skipping"
  else
    AGY_MANIFEST=$(curl_retry 900 \
      "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/$AGY_PLATFORM.json" \
      || true)
    AGY_WANT=$(printf '%s' "$AGY_MANIFEST" | jq -r '.version // empty' 2>/dev/null || true)
    AGY_URL=$(printf '%s' "$AGY_MANIFEST"  | jq -r '.url // empty'     2>/dev/null || true)
    AGY_SHA=$(printf '%s' "$AGY_MANIFEST"  | jq -r '.sha512 // empty'  2>/dev/null || true)
    AGY_HAVE=$("$AGY_BIN" --version 2>/dev/null | tr -d '[:space:]' || true)
    if [ -z "$AGY_WANT" ] || [ -z "$AGY_URL" ] || [ -z "$AGY_SHA" ]; then
      # Offline or a manifest we cannot parse is an EXPECTED state and a clean
      # skip, never a failure: activation only stamps the 24h cache on exit 0,
      # so failing here would re-run the whole external-tools pass on every
      # switch (the toolbox block above carries the same reasoning at length).
      tu_behind agy "Could not read the agy release manifest (offline?) — leaving agy at ${AGY_HAVE:-not installed}"
    elif [ "$AGY_HAVE" = "$AGY_WANT" ]; then
      echo "  agy $AGY_HAVE is current"
    else
      AGY_TMP=$(mktemp -d)
      if ! download_parallel 900 "$AGY_URL" "$AGY_TMP/agy.tar.gz"; then
        echo "  Failed to download agy $AGY_WANT — skipping"; tu_fail "agy"
      elif [ "$(shasum -a 512 "$AGY_TMP/agy.tar.gz" | cut -d' ' -f1)" != "$AGY_SHA" ]; then
        # The vendor's own "Security Halt". A mismatch is a corrupted or
        # substituted payload, never something to install anyway.
        echo "  agy $AGY_WANT failed its sha512 check — NOT installed"; tu_fail "agy"
      elif ! tar -xzf "$AGY_TMP/agy.tar.gz" -C "$AGY_TMP" antigravity 2>/dev/null; then
        echo "  agy $AGY_WANT archive has no 'antigravity' member — skipping"; tu_fail "agy"
      elif ! /usr/bin/file -b "$AGY_TMP/antigravity" | grep -q 'Mach-O'; then
        # Same guard as the toolbox: never chmod +x something that is not a
        # binary, whatever the checksum said it was.
        echo "  agy $AGY_WANT is not a Mach-O binary — skipping"; tu_fail "agy"
      else
        mkdir -p "$HOME/.local/bin"
        # Write-then-rename, not install-in-place (2026-09-20, PR #65 review):
        # this is a 190 MB binary and a switch can land while an `agy` session
        # is running, where macOS answers ETXTBSY on a write to a live text
        # file and the whole tools step would fail for it. The rename is
        # atomic within the same directory and leaves a running process on the
        # old inode. The quarantine flag is cleared on the STAGED file, before
        # it is the thing on PATH.
        if install -m 0755 "$AGY_TMP/antigravity" "$AGY_BIN.new"; then
          /usr/bin/xattr -d com.apple.quarantine "$AGY_BIN.new" 2>/dev/null || true
          if mv -f "$AGY_BIN.new" "$AGY_BIN"; then
            echo "  agy $AGY_WANT installed -> $AGY_BIN"
          else
            rm -f "$AGY_BIN.new"
            echo "  Could not replace $AGY_BIN — skipping"; tu_fail "agy"
          fi
        else
          rm -f "$AGY_BIN.new"
          echo "  Could not write $AGY_BIN — skipping"; tu_fail "agy"
        fi
      fi
      rm -rf "$AGY_TMP"
    fi
  fi
fi
# No `else` here on purpose (2026-09-21): removing agy on an undeclared host
# is the retirement block further down, which already existed for it and
# carries the 2026-08-30 reason. Two removal sites for one binary is how the
# install and the retirement came to fight each other in the first place.

# ── uv's managed Python: the newest release, and gcloud's ───────────────────
# 3.15 is the newest stable CPython (2026-12-29) and the one fleet installs:
# pymobiledevice3 and the Google Photos server are built on it, and uvx and
# `uv run` take it where nothing pins another. gcloud alone stays on 3.14:
# gcloud 596.0.2 takes 3.11 to 3.15 and its bq runs on 3.15, but the gsutil
# 5.39 it ships stops with "gsutil requires Python version 3.9-3.14" (run that
# day). An older minor uv installed before is left in place.
# `uv python install X.Y`, what the steps below run, keeps whatever patch is
# there. -U takes the newest, and installs a minor that is missing (uv 0.13.13,
# the one this flake ships); uv-managed environments of that minor move with it.
# Once, before those steps and in this shell, so a TERM reaches the child.
# Bounded, and a failure does not fail the run: they then use what is there.
if command -v uv >/dev/null 2>&1 && { ! sc_feature_off cloudClis || ! sc_feature_off devToolchains; }; then
  echo "==> uv Python"
  _uvp_want=(3.15)
  sc_feature_off cloudClis || _uvp_want+=(3.14)
  command -v bounded_capture >/dev/null 2>&1 || . "$_SCRIPTDIR/lib/proc.sh"
  _uvp_log="$(mktemp "${TMPDIR:-/tmp}/tu-uv-python.XXXXXX")" || _uvp_log=""
  _uvp_stop() { [ -z "${BOUNDED_PID:-}" ] || _bounded_stop "$BOUNDED_PID"; rm -f "$_uvp_log" ${TU_BEHIND_FILE:+"$TU_BEHIND_FILE"}; }
  trap '_uvp_stop; exit 130' INT
  trap '_uvp_stop; exit 131' QUIT
  trap '_uvp_stop; exit 143' TERM HUP
  _uvp_rc=0
  [ -z "$_uvp_log" ] || bounded_capture "${UV_PYTHON_PATCH_TIMEOUT:-180}" 1 "$_uvp_log" uv python install -U "${_uvp_want[@]}" || _uvp_rc=$?
  trap - INT QUIT TERM HUP
  _uvp_said="$(grep -v '^[[:space:]]*$' "${_uvp_log:-/dev/null}" | tail -n 1)"
  case "$_uvp_rc" in
    0)   echo "  uv Python: ${_uvp_said:-not checked}" ;;
    124) tu_behind "uv Python" "uv Python: newest patch not taken (did not finish in ${UV_PYTHON_PATCH_TIMEOUT:-180} s)" ;;
    *)   tu_behind "uv Python" "uv Python: newest patch not taken (exit $_uvp_rc): $_uvp_said" ;;
  esac
  rm -f ${_uvp_log:+"$_uvp_log"}
fi

# ── Google Cloud Toolbox, gcloud, AWS CLI: one parallel group ──────
# Each asks its own vendor and installs into its own directory, so they run
# together (scripts/lib/parallel.sh): 123 s in series on the 22 Oct switch
# that updated them (toolbox 7, gcloud 48, AWS 49, and a 19 s block since
# removed), the slowest of them together. A block's `fail=1` lands on its function's
# `local fail` and is its status.
_tu_toolbox() {
local fail=0
# The genai-toolbox repo was renamed to googleapis/mcp-toolbox; the GitHub API
# still resolves the old path and reports the latest tag. Binaries now live in the
# mcp-toolbox-for-databases GCS bucket (the old genai-toolbox bucket stopped at v1.1.0).
LATEST=$(curl_retry 900 "https://api.github.com/repos/googleapis/genai-toolbox/releases/latest" \
  | jq -r .tag_name)

# What is installed, read from the binary itself with no network:
# `toolbox --version` prints "toolbox version 1.12.0+binary.darwin.arm64.<sha>"
# while the release tag is "v1.12.0", so the comparison below strips the tag's
# leading `v` and this takes the first dotted field up to its `+` build
# metadata. An unparseable version on either side leaves TB_HAVE empty and the
# block installs, i.e. degrades to exactly the behaviour it had before the
# guard existed rather than failing.
TB_BIN="$HOME/.local/bin/toolbox"
TB_HAVE=""
[ -x "$TB_BIN" ] && TB_HAVE=$("$TB_BIN" --version 2>/dev/null \
  | awk 'NR==1 { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\./) { split($i, a, "+"); print a[1]; exit } }')

if [ -z "$LATEST" ] || [ "$LATEST" = "null" ]; then
  # Skip ONLY the toolbox, and do NOT set fail=1. A bare `exit 0` here used to
  # abort the whole script — silently skipping gcloud / AWS CLI
  # below — while still returning success, so activation stamped
  # the 24h cache on a half-run. Failing the run is the opposite mistake:
  # activation.nix only touches the stamp on exit 0, so an offline or merely
  # rate-limited GitHub API (60 req/hr unauthenticated, and every rebuild
  # spends one) would leave the stamp unwritten forever and re-run the whole
  # external-tools pass on EVERY switch. Offline is an expected state here, so
  # it is a clean skip: the toolbox is simply left at its current version.
  tu_behind toolbox "Could not determine latest toolbox version (offline or rate-limited?) — skipping toolbox"
elif [ -n "$TB_HAVE" ] && [ "$TB_HAVE" = "${LATEST#v}" ]; then
  # SKIP-IF-CURRENT (2026-09-21): this block had none, so every run downloaded a 100 MB-odd
  # binary, ad-hoc-signed it and replaced a byte-identical copy. Measured on
  # the personal Mac by profiling a whole `tools-update` run with nothing to do,
  # section by section: 18.0 s of a 62.8 s run, second only to the Claude Code
  # installer's 30.9 s. Since PR #71 the tools step runs on EVERY plain
  # switch rather than once a day, so that was 18 s per switch for no change.
  echo "  toolbox $TB_HAVE already current -> $TB_BIN"
else
  TMP=$(mktemp)
  if download_parallel 900 "https://storage.googleapis.com/mcp-toolbox-for-databases/$LATEST/darwin/arm64/toolbox" "$TMP"; then
    # Validate it's actually a Mach-O before we chmod+x, ad-hoc-sign, and put it
    # on PATH. A captive portal / error page saved as "toolbox" would otherwise
    # be signed and installed as an executable. file(1) is always present on
    # macOS.
    if /usr/bin/file -b "$TMP" | grep -q 'Mach-O'; then
      chmod +x "$TMP"
      codesign --sign - --force "$TMP"
      mv "$TMP" "$HOME/.local/bin/toolbox"
      echo "  toolbox $LATEST installed → $HOME/.local/bin/toolbox"
    else
      rm -f "$TMP"
      echo "  Downloaded toolbox is not a Mach-O binary (bad download?) — skipping"
      fail=1
    fi
  else
    rm -f "$TMP"
    echo "  Failed to download toolbox $LATEST — skipping"
    fail=1
  fi
fi
return "$fail"
}

_tu_gcloud() {
local fail=0
# nixpkgs' google-cloud-sdk can't build on macOS 26 (libffi trampoline abort).
# Installed from Google's tarball into ~/google-cloud-sdk, pointed at a
# uv-managed CPython (home.nix exports it as CLOUDSDK_PYTHON) since the only
# system Python is 3.9 and the nixpkgs one carries the same broken libffi.
GCLOUD_DIR="$HOME/google-cloud-sdk"
GCLOUD_PYLINK="$HOME/.local/share/gcloud-python"
if command -v uv >/dev/null 2>&1; then
  # 3.14, not the newest: gsutil refuses 3.15 (see the block above).
  # --managed-python: a python.org 3.14 on this Mac is not the one meant.
  uv python install 3.14 >/dev/null 2>&1 || fail=1
  GCLOUD_PY=$(uv python find 3.14 --managed-python 2>/dev/null || true)
  if [ -n "$GCLOUD_PY" ] && [ -x "$GCLOUD_PY" ]; then
    mkdir -p "$(dirname "$GCLOUD_PYLINK")"
    ln -sf "$GCLOUD_PY" "$GCLOUD_PYLINK"
  else
    echo "  WARNING: could not resolve a uv Python 3.14 for gcloud"; fail=1
  fi
else
  echo "  WARNING: uv not found — gcloud needs Python 3.11-3.14 via CLOUDSDK_PYTHON"; fail=1
fi
# Use that interpreter for the install/update below (and home.nix exports it for
# interactive shells), so gcloud never falls back to the unsupported system 3.9.
export CLOUDSDK_PYTHON="$GCLOUD_PYLINK"
# The rapid channel's current release, compared with the installed VERSION so
# an unchanged release runs nothing. Not only for speed: gcloud 590.0.1 on
# macOS answers EVERY `components update` with "WARNING: Known issue
# encountered updating Python modules ... Update done!" and exits 0 having
# updated nothing (lib/surface/__init__.py checks a marker its own properties
# package does not export; measured 2026-10-26), so an update that leaves
# VERSION where it was is retried as a fresh tarball install below.
gcloud_latest=$(curl -fsS --max-time 20 https://dl.google.com/dl/cloudsdk/channels/rapid/components-2.json 2>/dev/null \
  | /usr/bin/plutil -extract version raw -o - - 2>/dev/null || true)
gcloud_have=$(cat "$GCLOUD_DIR/VERSION" 2>/dev/null || true)
[ -n "$gcloud_latest" ] || [ ! -x "$GCLOUD_DIR/bin/gcloud" ] \
  || tu_behind gcloud "gcloud: the release channel gave no version (offline?), so ${gcloud_have:-the installed SDK} was not checked against it"
if [ -x "$GCLOUD_DIR/bin/gcloud" ] && [ -n "$gcloud_latest" ] && [ "$gcloud_have" = "$gcloud_latest" ]; then
  echo "  gcloud $gcloud_have is the current release"
elif [ -x "$GCLOUD_DIR/bin/gcloud" ] \
     && { CLOUDSDK_CORE_DISABLE_PROMPTS=1 "$GCLOUD_DIR/bin/gcloud" components update --quiet </dev/null 2>&1 \
            | grep -v 'Known issue encountered updating Python modules\|components update-macos-python\|fixed upon next update'; \
          [ -z "$gcloud_latest" ] || [ "$(cat "$GCLOUD_DIR/VERSION" 2>/dev/null)" = "$gcloud_latest" ]; }; then
  # Already installed and the in-place update moved it to the current release
  # (or the channel could not be read, so there is nothing to compare).
  :
else
  # Security review r3, M1 (2026-12-05): Google publishes no checksum or
  # signature for the bundle tarball (no .sha256 beside it, none in
  # components-2.json, which hashes only the per-component archives that
  # `components update` above already checks), so HTTPS from dl.google.com is
  # the only authentication this install has, and that is stated rather than
  # hidden. What can be made safe is the extraction: the versioned tarball of
  # the release compared above (not the moving unversioned link, so what is
  # installed is what was compared), every member checked to stay under
  # google-cloud-sdk/, unpacked into a scratch directory beside the old tree,
  # and swapped in only once it holds a gcloud -- the old install was deleted
  # first until then, so a bad download left no gcloud at all.
  GURL="https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-darwin-arm.tar.gz"
  [[ "$gcloud_latest" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    && GURL="https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-$gcloud_latest-darwin-arm.tar.gz"
  GTMP=$(mktemp)
  GNEW="$HOME/.google-cloud-sdk.new.$$"
  rm -rf "$GNEW"
  if ! download_parallel 900 "$GURL" "$GTMP"; then
    echo "  Failed to download Google Cloud SDK — skipping"; fail=1
  elif tar -tzf "$GTMP" 2>/dev/null | grep -Ev '^google-cloud-sdk(/|$)' | grep -q . \
       || tar -tzf "$GTMP" 2>/dev/null | grep -Eq '(^|/)\.\.(/|$)'; then
    echo "  Google Cloud SDK tarball has entries outside google-cloud-sdk/ — not installed"; fail=1
  elif mkdir -p "$GNEW" && tar -xzf "$GTMP" -C "$GNEW" && [ -x "$GNEW/google-cloud-sdk/bin/gcloud" ]; then
    GOLD="$GCLOUD_DIR.old.$$"; rm -rf "$GOLD"
    if [ -e "$GCLOUD_DIR" ] && ! mv "$GCLOUD_DIR" "$GOLD"; then
      echo "  could not move the previous Google Cloud SDK aside — kept"; fail=1
    elif ! mv "$GNEW/google-cloud-sdk" "$GCLOUD_DIR"; then
      [ ! -e "$GOLD" ] || mv "$GOLD" "$GCLOUD_DIR"
      echo "  could not move the new Google Cloud SDK into place — previous install kept"; fail=1
    else
      rm -rf "$GOLD"
      CLOUDSDK_CORE_DISABLE_PROMPTS=1 "$GCLOUD_DIR/install.sh" --quiet \
        --usage-reporting=false --path-update=false --command-completion=false </dev/null || fail=1
    fi
  else
    echo "  Google Cloud SDK tarball did not unpack to a gcloud — previous install kept"; fail=1
  fi
  rm -rf "$GTMP" "$GNEW"
fi
# Symlink the CLI entrypoints onto systemPath (~/.local/bin) for non-zsh contexts.
if [ -d "$GCLOUD_DIR/bin" ]; then
  mkdir -p "$HOME/.local/bin"
  for b in gcloud gsutil bq gcloud-crc32c docker-credential-gcloud git-credential-gcloud.sh; do
    [ -e "$GCLOUD_DIR/bin/$b" ] && ln -sf "$GCLOUD_DIR/bin/$b" "$HOME/.local/bin/$b"
  done
  echo "  gcloud ready -> $GCLOUD_DIR (Python via $GCLOUD_PYLINK)"
fi
return "$fail"
}

_tu_aws() {
local fail=0
# nixpkgs' awscli2 crashes at startup on macOS 26 (same libffi bug as gcloud).
# Installed from AWS's official self-contained v2
# bundle via `pkgutil --expand-full` rather than installer(8), which can block
# resolving the console GUI user under this headless `sudo -u` activation context.
AWS_DIR="$HOME/.local/share/aws-cli"
AWS_HAVE=""
[ -x "$AWS_DIR/aws" ] && AWS_HAVE=$("$AWS_DIR/aws" --version 2>/dev/null \
  | sed -n 's#^aws-cli/\([0-9.][0-9.]*\).*#\1#p')
# Latest v2 version from the v2-branch CHANGELOG (tiny file, newest entry first) —
# avoids re-downloading the 57 MB pkg on every 24h-gated run (disk runs tight).
AWS_WANT=$(curl_retry 900 "https://raw.githubusercontent.com/aws/aws-cli/v2/CHANGELOG.rst" 2>/dev/null \
  | grep -Eo '^[0-9]+\.[0-9]+\.[0-9]+' | head -1)
if [ -n "$AWS_HAVE" ] && [ "$AWS_HAVE" = "$AWS_WANT" ]; then
  echo "  aws-cli $AWS_HAVE already current -> $AWS_DIR"
elif [ -z "$AWS_WANT" ] && [ -n "$AWS_HAVE" ]; then
  # Offline / rate-limited but already installed — keep what we have.
  tu_behind aws-cli "Could not determine latest aws-cli (offline?) -- keeping installed $AWS_HAVE"
else
  ATMP=$(mktemp -d)
  # Security review r3, M1 (2026-12-05): the pkg is expanded, not installed,
  # so installer(8) never checked its signature and nothing else did. AWS
  # signs it as a Developer ID Installer of AMZN Mobile LLC (94KV3E626L),
  # notarised (pkgutil and spctl on that day's download), and the bundled aws
  # binary carries the same team: both are required before anything in it is
  # moved onto PATH.
  if ! download_parallel 900 "https://awscli.amazonaws.com/AWSCLIV2.pkg" "$ATMP/AWSCLIV2.pkg"; then
    echo "  Failed to download AWS CLI v2 -- skipping"; fail=1
  elif ! /usr/sbin/pkgutil --check-signature "$ATMP/AWSCLIV2.pkg" 2>/dev/null \
         | grep -Eq '^[[:space:]]*1\. Developer ID Installer: .* \(94KV3E626L\)$' \
       || ! /usr/sbin/spctl --assess --type install "$ATMP/AWSCLIV2.pkg" >/dev/null 2>&1; then
    echo "  AWS CLI v2 pkg is not a notarised Developer ID Installer package of AWS (94KV3E626L) -- not installed"; fail=1
  elif pkgutil --expand-full "$ATMP/AWSCLIV2.pkg" "$ATMP/x" >/dev/null 2>&1; then
    AWS_SRC=$(find "$ATMP/x" -type d -path '*/Payload/aws-cli' 2>/dev/null | head -1)
    if [ -n "$AWS_SRC" ] && [ -x "$AWS_SRC/aws" ] \
       && ! /usr/bin/codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "94KV3E626L"' "$AWS_SRC/aws" >/dev/null 2>&1; then
      echo "  AWS CLI binary in the pkg is not signed by AWS's Developer ID (94KV3E626L) -- not installed"; fail=1
    elif [ -n "$AWS_SRC" ] && [ -x "$AWS_SRC/aws" ]; then
      mkdir -p "$(dirname "$AWS_DIR")" "$HOME/.local/bin"
      rm -rf "$AWS_DIR"
      mv "$AWS_SRC" "$AWS_DIR"
      ln -sf "$AWS_DIR/aws" "$HOME/.local/bin/aws"
      ln -sf "$AWS_DIR/aws_completer" "$HOME/.local/bin/aws_completer"
      echo "  aws-cli ${AWS_WANT:-installed} ready -> $AWS_DIR"
    else
      echo "  AWS CLI payload not found in expanded pkg (bad download?) -- skipping"; fail=1
    fi
  else
    echo "  Failed to expand AWS CLI v2 -- skipping"; fail=1
  fi
  rm -rf "$ATMP"
fi
return "$fail"
}

# No safari-mcp step: the cloned achiya-automation server was retired
# 2026-08-23 for Safari's own `safaridriver --mcp`.
# `rm -rf ~/.local/share/safari-mcp` reclaims the old clone whenever.

# ── Antigravity CLI — retired 2026-08-30, re-adopted per host 2026-09-20 ─────
# Was personal-Mac-only until Antigravity.app itself was removed there too; every
# host then removed the 178 MB binary, the same dropped-tool precedent as
# codex above. generate-mcp-config.sh retires the matching ~/.gemini MCP
# configs (they inline GH_TOKEN and the Prometheus password).
#
# GATED ON THE FEATURE BEING OFF since 2026-09-21, and it had to be: measured
# on generation 79, this block deleted the binary the install step a few
# hundred lines above had just downloaded, in the SAME run --
#   agy 1.2.7 installed -> /Users/<user>/.local/bin/agy
#   removed Antigravity CLI binary (retired fleet-wide)
# -- 190 MB fetched and thrown away on every switch, with `agy` never on PATH.
#
# THE TWO CASES ARE NOW SYMMETRIC (2026-09-21). They were not until this day:
# codex came from nixpkgs for one day, so a `~/.local/bin/codex` was unmanaged
# residue that would SHADOW the store binary (~/.local/bin sits ahead of the
# system profile in systemPath) and was deleted on EVERY host. Codex now comes
# from its own upstream release like agy, so `~/.local/bin/codex` IS the
# managed install and deleting it on a declaring host would be exactly the
# generation-79 defect, one tool over: a 122 MB download thrown away in the
# run that fetched it. Both removals are therefore gated on their feature
# being OFF, where a leftover is still a leftover and still worth reclaiming.
#
# This is also the ONE place each binary is removed: neither install block has
# an `else` branch of its own, so there is one removal with one reason rather
# than two that can drift apart. Idempotent, and reports only when it really
# removes something.
#
# WHAT MAY BE DELETED, since the review that found `:-0` deleting a user's own
# agy, Codex and Copilot on every switch (2026-12-12). Two conditions, both
# required: the host DECLARED the feature off (a literal 0 -- an unset line,
# which is what a missing paths.env looks like, is not a declaration), and
# either this script can show it installed the thing, or sc.features.migrations
# is on (tu_migrations_on). Otherwise it stays and one line says which toggle
# removes it.
#   - codex: ~/.local/bin/codex is OURS when it is a symlink into
#     ~/.local/share/codex/ (the only shape the install block above creates);
#     the tree is ours when that link points into it.
#   - agy: the install block leaves a bare file and no receipt, so an agy
#     binary is only ever removed as a migration.
if [ "${SC_ANTIGRAVITY_CLI:-}" = "0" ] \
   && { [ -e "$HOME/.local/bin/agy" ] || [ -L "$HOME/.local/bin/agy" ]; }; then
  if tu_migrations_on; then
    rm -f "$HOME/.local/bin/agy" \
      && echo "  removed Antigravity CLI binary (not declared on this host)"
  else
    tu_left "$HOME/.local/bin/agy" "an Antigravity CLI binary; this host does not declare it, and nothing proves this flake installed it"
  fi
fi
# Codex leaves its extracted tree behind too (302 MB per version under
# ~/.local/share/codex), so an undeclared host reclaims both. The sign-in at
# ~/.codex/auth.json is deliberately NOT touched -- `pending` names it
# instead, on the same reasoning as agy's: deleting a human's credential is
# worse than leaving one, and nothing here ever reads that file.
if [ "${SC_CODEX_CLI:-}" = "0" ]; then
  _cx_tree="$HOME/.local/share/codex"
  _cx_ours=0
  case "$(readlink "$HOME/.local/bin/codex" 2>/dev/null)" in
    "$_cx_tree"/*) _cx_ours=1 ;;
  esac
  if [ -e "$HOME/.local/bin/codex" ] || [ -L "$HOME/.local/bin/codex" ]; then
    if [ "$_cx_ours" = 1 ] || tu_migrations_on; then
      rm -f "$HOME/.local/bin/codex" \
        && echo "  removed Codex CLI binary (not declared on this host)"
    else
      tu_left "$HOME/.local/bin/codex" "a Codex CLI binary; this host does not declare it, and it does not point into the install this flake makes"
    fi
  fi
  if [ -d "$_cx_tree" ]; then
    if [ "$_cx_ours" = 1 ] || tu_migrations_on; then
      rm -rf "$_cx_tree" \
        && echo "  removed the Codex CLI install tree (not declared on this host)"
    else
      tu_left "$_cx_tree" "a Codex CLI install tree; this host does not declare it, and no link of this flake's points into it"
    fi
  fi
  unset _cx_tree _cx_ours
fi

# What the removed Window Fill, Moshi and twg left on a Mac that already had
# them (the flake only stops installing them). Silent when there is nothing.
# sc.features.migrations off: nothing a removed tool left is deleted.
# tu_migrations_on, not sc_feature_off: a missing paths.env must not read as
# "migrations on" for a script that deletes (2026-12-13).
tu_migrations_on && { bash "$_SCRIPTDIR/retire-removed-tools.sh" || true; }

# Claude Code plugins: refresh every marketplace, then update every user-scope
# plugin (2026-10-26). claude-plugins-ensure (an activation step) only installs
# a declared plugin that is ABSENT, so once installed nothing moved one: that
# day warp@claude-code-warp sat at 2.3.0 with 2.4.0 published. Measured then:
# `plugin marketplace update` took 2 s for claude-plugins-official (a
# cloud-storage snapshot now, not a git clone) and 9 s for claude-code-warp
# (re-cloned whole, 6-9 s), and `plugin update` 0.8 s a plugin, answering
# "already at the latest version" when it is; the whole step took 19.4 s on a
# run with nothing to update. That is why it runs here, in this parallel
# group, rather than in the activation step: it overlaps gcloud and the AWS
# CLI instead of adding to activation. Plugins move only when this script
# runs, like every other external tool (on `--no-update`, only when
# activation's own gate runs it). Every
# user-scope plugin, not only the declared ones, since one installed by hand
# is a tool too. Through sc_claude_bin with CLAUDE_CONFIG_DIR unset, as
# claude-plugins-ensure does: ~/.claude/plugins is one tree both identities
# share. Never -y: a plugin whose update needs a marketplace-declared command
# confirmed fails with its message (bounded_capture's </dev/null) rather than
# have it accepted unread.
_tu_claude_plugins() {
local fail=0 bin log rc p res n_up=0 n_cur=0
local installed="$HOME/.claude/plugins/installed_plugins.json"
local -a plugins=()
command -v bounded_capture >/dev/null 2>&1 || . "$_SCRIPTDIR/lib/proc.sh"
command -v sc_claude_bin >/dev/null 2>&1 || . "$_SCRIPTDIR/lib/claude-bin.sh"
unset CLAUDE_CONFIG_DIR
if [ -r "$installed" ]; then
  while IFS= read -r p; do [ -n "$p" ] && plugins+=("$p"); done < <(jq -r \
    '.plugins // {} | to_entries[] | select(any(.value[]?; .scope == "user")) | .key' \
    "$installed" 2>/dev/null)
fi
if [ "${#plugins[@]}" -eq 0 ]; then
  echo "  no user-scope plugins installed -- nothing to update"; return 0
fi
bin=$(sc_claude_bin)
log=$(mktemp "${TMPDIR:-/tmp}/tu-plugins.XXXXXX") || return 1
rc=0; bounded_capture 300 1 "$log" "$bin" plugin marketplace update || rc=$?
if [ "$rc" -ne 0 ]; then
  # Offline is an expected state and a clean skip (the toolbox's reasoning).
  tu_behind plugins "could not refresh the plugin marketplaces (exit $rc; offline?) -- plugins left as they are"
  tail -2 "$log" | sed 's/error:/error -/g; s/^/    /'; rm -f "$log"; return 0
fi
for p in "${plugins[@]}"; do
  rc=0; bounded_capture 150 1 "$log" "$bin" plugin update "$p" --scope user --json || rc=$?
  res=$(grep '^{' "$log" | tail -1)
  if [ "$rc" -eq 0 ] && [ "$(jq -r '.updateOutcome // empty' <<<"$res" 2>/dev/null)" = up_to_date ]; then
    n_cur=$((n_cur + 1))
  elif [ "$rc" -eq 0 ]; then
    n_up=$((n_up + 1))
    echo "  $p: $(jq -r '.message // "updated"' <<<"$res" 2>/dev/null)"
  else
    fail=1
    echo "  WARNING: $p not updated (exit $rc): $( { jq -r '.message // empty' <<<"$res"; } 2>/dev/null || tail -1 "$log")"
  fi
done
rm -f "$log"
echo "  plugins: $n_up updated, $n_cur already at their latest version"
return "$fail"
}

# par_end replays each step under its own "==> <name>", then a
# "[parallel] <name>: Ns" line with its real duration (nix-switch logs that).
echo "==> Google Cloud Toolbox, gcloud, AWS CLI and Claude Code plugins (in parallel)"
# A Ctrl-C, Ctrl-\, TERM or HUP mid-group takes the four steps down with this
# script (par_abort stops each step's process group and says where each one
# was), and the script then ends as nix-switch's own INT trap does: 130.
# QUIT (131) was the one terminal signal left out until 2026-12-20, and the
# script died of it at once with the steps still running as orphans.
# Ctrl-Z is not handled: each step has a process group of its own (see
# lib/parallel.sh), never the terminal's foreground one, so the stop reaches
# this script alone and the steps run on to their own bounds, their output
# waiting in the scratch files for the `fg` that replays it. By construction,
# not measured under a pty; stopping them too would need a TSTP/CONT pair
# that can strand a step stopped, worse than a step that finishes unwatched.
trap 'par_abort; exit 130' INT
trap 'par_abort; exit 131' QUIT
trap 'par_abort; exit 143' TERM HUP
par_begin 4
# A step whose sc.features toggle is off (cloudClis, claudeCode) is not
# started at all.
if ! sc_feature_off cloudClis; then
  par_step "Google Cloud Toolbox" _tu_toolbox
  par_step "Google Cloud SDK" _tu_gcloud
  par_step "AWS CLI v2" _tu_aws
fi
sc_feature_off claudeCode || par_step "Claude Code plugins" _tu_claude_plugins
par_end || tu_fail "${PAR_FAILED:-toolbox, gcloud, AWS CLI, plugins}"
trap - INT QUIT TERM HUP
echo "  [parallel] toolbox, gcloud, AWS CLI, plugins: ${PAR_WALL}s together, ${PAR_SERIAL}s in series"

# ── Signing identity and profiles, before anything below signs ──────────────
# The .p12 and profiles in SC_SIGNING_CERTIFICATES_DIR into the login keychain
# and Xcode's store (2026-10-26), so a fresh Mac's first switch signs Claude
# for Safari, wBlock and the iOS export with the real identity, not ad hoc.
# Only the builds below use it (Claude for Safari, Agentic Screens, wBlock): a
# Mac with sc.features.safariBridge and wblock both off imports no certificate
# from iCloud and fetches nothing from Apple (2026-12-13).
echo "==> signing identity"
if tu_paths_known && { ! sc_feature_off safariBridge || ! sc_feature_off wblock; }; then
  bash "$_SCRIPTDIR/signing-import.sh" || tu_fail "signing identity"
else
  echo "  $(tu_why_off "signing identity" "safariBridge and sc.features.wblock") -- nothing here signs, so nothing is imported"
fi

# ── Claude for Safari (wrapper app) ─────────────────────────────────────────────
# The extension, this build script and the hub are the `claude-for-safari`
# input since 2026-09-12 (SC_SRC_CLAUDE_SAFARI). Safari only loads extensions
# from a signed app bundle, which needs the login keychain + Xcode (absent from
# the Nix sandbox), so it is still built HERE. First build needs the full Xcode
# opened once, and a personal "Apple Development" cert for a PERMANENT
# extension (else ad-hoc + Safari's per-restart unsigned-extensions toggle).
# Enabling the extension in Safari Settings is a one-time manual consent.
#
# Built from the writable copy, never from the store path: build-app.sh stages
# the converter's whole Xcode project under `app/` INSIDE its own source tree.
#
# On --if-changed, MEASURED at 981b5fa rather than assumed: it is NOT an mtime
# comparison. It reads the manifest version out of the staged extension and out
# of the INSTALLED appex, and when those match it byte-compares every staged
# `.js` against the installed one (the converter copies .js resources
# verbatim). So it already detects an input bump correctly -- the bytes differ
# -- and it could not be fooled by the store's uniform mtime 1. The fresh copy
# still drops the flag and takes the full rebuild, because the extension and
# the hub speak one protocol which changed at this rev: when the input has
# moved, "rebuild" is the answer that cannot be wrong, and it costs one
# xcodebuild on the rare switch that bumps the input.
echo "==> Claude for Safari (wrapper app)"
if ! tu_feature_on safariBridge; then
  echo "  $(tu_why_off "Claude for Safari" safariBridge) — skipping"
elif [ -z "${SC_SRC_CLAUDE_SAFARI:-}" ] || [ ! -d "${SC_SRC_CLAUDE_SAFARI:-}" ]; then
  echo "  WARNING: Claude for Safari: source not found (SC_SRC_CLAUDE_SAFARI absent from /etc/system-config/paths.env) — skipping"
  skipped=1
elif [ -f "$HOME/.local/state/system-config/signing-deferred" ]; then
  # A fresh Mac's first switch (scripts/lib/local-codesign.sh, LCS_DEFER_FILE):
  # the build signs with a keychain identity, so it waits for bootstrap's
  # second switch rather than raising a keychain dialog nobody is watching.
  echo "  deferred: bootstrap builds it in its second switch, after codesign is given the signing keys"
  skipped=1
elif ! xcrun --find safari-web-extension-converter >/dev/null 2>&1; then
  # The remedy is the developer DIRECTORY, not opening the app (2026-09-12):
  # bootstrap installs the Command Line Tools first, so `xcode-select -p` keeps
  # naming them after Xcode is installed and xcrun looks for the converter in
  # the wrong toolchain. install-apps.sh selects Xcode and clears both
  # first-run gates on every switch now; this line names the manual command
  # for a Mac where that has not run yet (and says which state it is in).
  if [ -d /Applications/Xcode.app ]; then
    echo "  WARNING: Claude for Safari: the developer directory is $(xcode-select -p 2>/dev/null || echo unset), not Xcode — skipping"
    echo "    fix: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer && sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch"
  else
    echo "  WARNING: Claude for Safari: needs the full Xcode (not installed yet; nix-switch fetches it, or xcode-signin) — skipping"
  fi
  skipped=1
elif ! sc_src_workdir claude-for-safari "$SC_SRC_CLAUDE_SAFARI"; then
  echo "  could not materialise a writable copy of $SC_SRC_CLAUDE_SAFARI — skipping"
  tu_fail "Claude for Safari"
else
  # The UA cache chrome-ua-update.sh writes weekly. build-app.sh floors it with
  # SAFARI_USER_AGENT (the flake's pin, exported by the activation entry), so a
  # garbled or stale cache can never downgrade the spoofed Chrome major.
  export SAFARI_UA_CACHE="${SAFARI_UA_CACHE:-$HOME/.cache/system-config/chrome-ua}"
  # --if-changed compares the extension's version and scripts, never the
  # signature, so an app built ad hoc before a signing identity reached the
  # keychain stayed ad hoc for good (the personal Mac 2026-09-26: built 09-22 ad hoc,
  # the iPhone Developer identity imported later, every switch "already
  # current"). An ad-hoc install with a usable identity present rebuilds.
  _safari_app="/Applications/Claude for Safari.app"
  _safari_adhoc=0
  if [ -d "$_safari_app" ] \
     && codesign -dv "$_safari_app" 2>&1 | grep -q 'Signature=adhoc' \
     && security find-identity -v -p codesigning 2>/dev/null | grep -v 'CSSMERR_' \
          | grep -qE '"(Developer ID Application|Apple Development|Mac Developer|iPhone Developer):'; then
    _safari_adhoc=1
  fi
  # ANNOUNCED AND BOUNDED (2026-10-07). build-app.sh signs with a
  # login-keychain identity, the kind of call that held a work-Mac switch
  # 30+ minutes on a hidden "codesign wants to sign using key ... in your
  # keychain" dialog that day (a local re-sign of an app bundle; see
  # scripts/lib/local-codesign.sh). One line says what to do before the build, and the
  # build runs under bounded_capture with SAFARI_BUILD_TIMEOUT (1200 s; the
  # same day's full rebuild took 31 s), so an unanswered dialog stops this
  # app for this run and never the switch. The build's output is printed
  # once it ends, as it used to be printed live. Otherwise src_build's
  # contract: stamp the source on success, fail=1 on anything else.
  _safari_build() {
    local rc=0 log
    command -v bounded_capture >/dev/null 2>&1 || . "$_SCRIPTDIR/lib/proc.sh"
    log="$(mktemp "${TMPDIR:-/tmp}/claude-safari-build.XXXXXX")" || { tu_fail "Claude for Safari"; return; }
    echo "  Claude for Safari is signed with a keychain identity -- if macOS asks for keychain access (\"codesign wants to sign using key\"), enter the login password and choose Always Allow"
    bounded_capture "${SAFARI_BUILD_TIMEOUT:-1200}" 2 "$log" bash "$SC_SRC_DIR/build-app.sh" "$@" || rc=$?
    cat "$log"; rm -f "$log"
    case "$rc" in
      0)   sc_src_mark_built ;;
      124) echo "  WARNING: the Claude for Safari build ran past ${SAFARI_BUILD_TIMEOUT:-1200} s, most likely waiting on an unanswered keychain dialog (it may be behind other windows) -- stopped; the next run tries again"
           tu_fail "Claude for Safari" ;;
      *)   echo "  Claude for Safari build FAILED"; tu_fail "Claude for Safari" ;;
    esac
  }
  if [ "${SC_SRC_FRESH:-0}" = 1 ]; then
    echo "  new source rev — full rebuild (the extension and the hub must move together)"
    _safari_build
  elif [ "$_safari_adhoc" = 1 ]; then
    echo "  installed app is ad hoc but a signing identity is available — full rebuild to sign it"
    _safari_build
  else
    _safari_build --if-changed
  fi
  unset -f _safari_build
  if [ -n "${SC_SAFARI_EXTENSIONS_DIR:-}" ]; then
    echo "==> Claude for Safari (iOS/iPadOS export)"
    if ! bash "$_SCRIPTDIR/claude-safari-ios-export.sh" "$SC_SRC_DIR"; then
      tu_fail "Claude for Safari iOS export"
    fi
  fi
fi

# ── wBlock (latest stable tag, built from source) ────────────────────────────
# This is deliberately not an app-sources installer (2026-09-22): the owner
# requires a source build, and upstream's build-dmg.sh needs Xcode plus the login
# keychain's code-signing identity, neither of which exists in a Nix sandbox.
# The helper resolves the newest stable tag, skips an already verified build,
# and refuses an unsigned fallback because Safari would not retain it.
echo "==> wBlock (source build)"
_wb_rc=0
if ! tu_feature_on wblock; then
  echo "  $(tu_why_off wBlock wblock) -- skipping"
elif [ -f "$HOME/.local/state/system-config/signing-deferred" ]; then
  echo "  deferred: bootstrap builds it in its second switch, after codesign is given the signing keys"
  _wb_rc=75
else
  bash "$_SCRIPTDIR/wblock-source-install.sh" || _wb_rc=$?
fi
case "$_wb_rc" in
  0) ;;
  75) skipped=1 ;;   # no signing identity yet: the helper said what to do
  *) tu_fail "wBlock (exit $_wb_rc)" ;;
esac
unset _wb_rc

# ── Agentic Screens (the agent-screen backend, built from its newest commit) ─
# A plain git clone of the public repository at its default branch's newest
# commit (scripts/agentic-screens.pin only until a Mac has had an answer)
# rather than a flake input; the script says why,
# signs with the local identity (stable grants) and is never fatal: a skip
# (no Swift 6 toolchain, no git, signing deferred) exits 75 and `pending`
# reads the reason from its result file. Deliberately not `skipped=1`: that
# flag holds the side-project input stamp back, and this is not an input.
echo "==> Agentic Screens (agent-screen)"
_as_rc=0
if ! tu_feature_on safariBridge; then
  echo "  $(tu_why_off "Agentic Screens" safariBridge) — skipping"
else
  bash "$_SCRIPTDIR/agentic-screens-install.sh" || _as_rc=$?
fi
case "$_as_rc" in
  0|75) ;;
  *) tu_fail "Agentic Screens (exit $_as_rc)" ;;
esac
unset _as_rc

# ── Caliper (edonadei/caliper, PyPI `caliper-eval`): skill A/B on demand ────
# Evaluated 2026-09-21 (~/.cache/system-config/agent-tools/eval-2026-09-21.md):
# a CLI that runs an agent twice -- with and without a named skill -- against
# a YAML task spec and reports pass rate / pass@k / tokens, so "is this skill
# worth its tokens on this repo's own work" has a measured answer instead of
# a reviewer's read-through. It costs real API spend (roughly 2x a single run
# of the task, since it runs the task twice) and is deliberately NOT wired
# into any hook or agent here -- it is a tool the owner reaches for by hand,
# the shape icloudpd's retired block had: `uv tool install` on a working
# CPython, no nixpkgs entry (this one has no libffi problem; it is just a
# thin CLI with no compiled deps, kept outside Nix anyway so it is not held
# back by a nixpkgs release) and no
# time-based cache of its own -- this script's own caller decides how often
# it runs, and a present install costs one `uv tool upgrade`, a no-op when
# already current. `caliper --version` is not a thing (0.12.1: "No such
# option", exit 2 -- it is a typer app with no version flag wired up), so the
# presence/version check is `uv tool list`, the same source `uv` itself uses.
# Before any uv tool is installed or upgraded: an entry a `sudo` run of a uv
# tool left owned by root makes every later reinstall of that tool fail
# (scripts/lib/uv-tools.sh says how pymobiledevice3 hit it).
# The switch's root step (scripts/uv-tools-reclaim-root.sh) has normally
# removed them already; this one covers a tools-update run by hand.
#
# UV_COMPILE_BYTECODE stops the files being written in the first place: with
# every module compiled at install, a later `sudo <tool>` finds its .pyc and
# writes none as root. It covers environments that already exist too
# (measured 2026-12-01, uv 0.13.9: `uv tool upgrade caliper-eval` with nothing
# to upgrade compiled all 770 files in 252 ms; 1.0 s for the whole call).
if command -v uv >/dev/null 2>&1; then
  uv_tools_reclaim "$(uv tool dir 2>/dev/null)" || tu_fail "uv tools reclaim"
  export UV_COMPILE_BYTECODE=1
fi

echo "==> caliper"
# skillPacks owns it: the skill A/B tool is a companion of the skill packs, and
# nothing else calls it (2026-12-13).
if ! tu_feature_on skillPacks; then
  echo "  $(tu_why_off caliper skillPacks) -- skipping"
elif command -v uv >/dev/null 2>&1; then
  CALIPER_CUR="$(uv tool list 2>/dev/null | sed -nE 's/^caliper-eval v?(.*)$/\1/p')"
  if [ -x "$HOME/.local/bin/caliper" ] && [ -n "$CALIPER_CUR" ]; then
    echo "  caliper-eval $CALIPER_CUR present"
    # uv's own reason on the one line the summary keeps; the run is not failed.
    _cal_out="$(uv tool upgrade caliper-eval 2>&1)" \
      || tu_behind caliper "caliper: upgrade failed, still $CALIPER_CUR: $(printf '%s\n' "$_cal_out" | grep -v '^[[:space:]]*$' | tail -n 1)"
    unset _cal_out
  else
    uv tool install caliper-eval >/dev/null 2>&1 \
      && echo "  installed caliper-eval $(uv tool list 2>/dev/null | sed -nE 's/^caliper-eval v?(.*)$/\1/p')" \
      || { echo "  WARNING: caliper install failed"; tu_fail "caliper"; }
  fi
else
  echo "  WARNING: uv not found — caliper cannot be installed"; tu_fail "caliper"
fi

# ── pymobiledevice3 (PyPI wheels, latest release) ───────────────────────────
# Until 2026-10-07 this was a Nix build from the `pmd3` input through an
# overlay of the whole python313 set (pymobiledevice3, a qh3 1.9.4 Rust/pyo3
# build, pyimg4, ipsw-parser), compiled on every Mac because no override of
# those is ever in cache.nixos.org. And it could not move: the input was held
# at v9.13.2 because every later release needs runtime deps nixpkgs cannot
# satisfy (flake.nix records six, three of them in no nixpkgs at all), so the
# fleet ran 9.13.2 while PyPI had 11.20.2, and paid for the compile anyway.
# Nothing in the repo needed unreleased commits; the pin was a packaging
# ceiling, not a preference. PyPI ships macOS arm64 wheels for every compiled
# dependency (qh3, cryptography, pytun-pmd3, ...); measured 2026-10-07 a
# clean install resolved 101 packages in 9 s and built exactly one sdist,
# hexdump, which is pure Python. Upstream's own `qh3<2` bound is honoured by
# the resolver, which is the bound the overlay used to pin by hand.
#
# `--managed-python --python 3.15`: a uv-managed CPython, never a Nix one --
# nixpkgs' darwin Python has the libffi trampoline abort recorded for gcloud
# above. The executable lands on ~/.local/bin/pymobiledevice3,
# the same command name the system profile carried. An installed tool costs
# one `uv tool upgrade`, 3.7 s with nothing to do; a failed upgrade (a broken
# tool environment, a Python uv no longer has) falls back to a clean
# `uv tool install --force`.
# --python on the upgrade too: without it an environment keeps the interpreter
# it was built on. uv 0.13.13 moves it, and answers "Nothing to upgrade" in 1 s
# once it is there; offline the move fails and leaves the old environment
# working (all measured 2026-12-29).
# Behaviour note for the iPhone path: 10.x+ made a macOS-native RSD tunnel
# the default (no root), the swap flake.nix's pmd3 comment warns about.
echo "==> pymobiledevice3"
# packages.nix carried it inside the devToolchains list (an iOS device tool,
# beside libimobiledevice and ifuse) until it moved here, so that toggle is
# the one that covers it. sc.nix's own description does not name it.
# ios-setup drives a device through it, so that toggle keeps it as well. It is
# read from its own paths.env line, present only where it is on: a name
# missing from SC_FEATURES_OFF reads as "on" under a paths.env written before
# the toggle existed, and would install this on every such Mac (2026-12-26).
if sc_feature_off devToolchains && [ -z "${SC_IOS_SETUP_DIR:-}" ]; then
  echo "  off (sc.features.devToolchains) — skipping"
elif command -v uv >/dev/null 2>&1; then
  _pmd3_ver() { uv tool list 2>/dev/null | sed -nE 's/^pymobiledevice3 v?(.*)$/\1/p'; }
  PMD3_CUR="$(_pmd3_ver)"
  if [ -x "$HOME/.local/bin/pymobiledevice3" ] && [ -n "$PMD3_CUR" ]; then
    if uv tool upgrade --managed-python --python 3.15 pymobiledevice3 >/dev/null 2>&1; then
      PMD3_NEW="$(_pmd3_ver)"
      if [ "$PMD3_NEW" != "$PMD3_CUR" ]; then
        echo "  upgraded pymobiledevice3 $PMD3_CUR -> $PMD3_NEW"
      else
        echo "  pymobiledevice3 $PMD3_CUR current"
      fi
    elif _pmd3_out="$(uv tool install --force --managed-python --python 3.15 pymobiledevice3 2>&1)"; then
      echo "  pymobiledevice3 upgrade failed; reinstalled $(_pmd3_ver)"
    else
      echo "  WARNING: pymobiledevice3 upgrade and reinstall both failed (still $PMD3_CUR):"
      uv_last_error "$_pmd3_out"; tu_fail "pymobiledevice3"
    fi
  else
    # uv's own reason is printed on failure: until 2026-11-04 this line was
    # all a switch said while a root-owned file blocked every reinstall.
    if _pmd3_out="$(uv tool install --force --managed-python --python 3.15 pymobiledevice3 2>&1)"; then
      echo "  installed pymobiledevice3 $(_pmd3_ver)"
    else
      echo "  WARNING: pymobiledevice3 install failed:"; uv_last_error "$_pmd3_out"; tu_fail "pymobiledevice3"
    fi
  fi
  unset -f _pmd3_ver; unset PMD3_CUR PMD3_NEW _pmd3_out
else
  echo "  WARNING: uv not found — pymobiledevice3 cannot be installed"; tu_fail "pymobiledevice3"
fi

# ── No `uv tool upgrade --all` (review, 2026-12-12) ──────────────────────────
# From 2026-10-26 one `uv tool upgrade --all` moved every uv tool, so a leftover
# icloudpd got upgraded too. It also upgraded every tool the owner installed
# and pinned by hand, which nothing here has any right to touch. The uv tools
# this script installs are exactly caliper-eval and pymobiledevice3, each
# upgraded by name in its own block above; any other uv tool is the owner's
# and is left where they put it.
# Only the uv tool commands above: the side-project builds further down run
# their own toolchains and must not inherit it.
unset UV_COMPILE_BYTECODE

# ── mcp-remote (npm, the newest release; 2026-12-02) ─────────────────────────
# The OAuth proxy the generated MCP configs start through npx. Its version was
# a line in generate-mcp-config.sh that sat at 0.1.37 while upstream reached
# 0.17.2; the script resolves the newest release and regenerates the configs
# when it moved. One bounded `npm view` when current, never a failure.
echo "==> mcp-remote"
if sc_feature_off mcpConfigs; then
  echo "  off (sc.features.mcpConfigs) — skipping"
else
  bash "$_SCRIPTDIR/mcp-remote-latest.sh" "${1:-}" || true
fi

# ── The npx/uvx-started MCP servers' packages (round-3 review H5) ────────────
# apple-mcp, mcp-server-apple-events, context7 and prometheus-mcp-server were
# `<package>@latest` in every generated config, fetched and run at every server
# start. They now name an exact version, resolved here at the switch and
# recorded (mcp-package-floors.json holds the floors); same rule as mcp-remote
# above, one bounded registry call per package, never a failure.
echo "==> MCP server packages"
if sc_feature_off mcpConfigs; then
  echo "  off (sc.features.mcpConfigs) — skipping"
else
  bash "$_SCRIPTDIR/mcp-pins-latest.sh" "${1:-}" || true
fi

# ── Google Photos MCP server (the host the registry names, 2026-12-01) ───────
# Third-party code at one reviewed commit, installed from its own lockfile
# without the login extras; its own script decides whether this host gets it
# and is silent when it is already installed. Not a `uv tool` (so the upgrade
# step above never moves it past the pin).
if sc_feature_off mcpConfigs; then
  echo "==> Google Photos MCP server"
  echo "  off (sc.features.mcpConfigs) — skipping"
else
  bash "$_SCRIPTDIR/google-photos-mcp-install.sh" || tu_fail "google-photos-mcp"
fi

# ── HashiCorp Vault CLI (official release binary, latest) ────────────────────
# Until 2026-10-07 `vault` came from nixpkgs (hosts/common/home.nix), and it
# was the single heaviest thing a switch compiled: Vault is BSL, so Hydra
# never builds it, every Mac built it from Go source, and its build directory
# reached 12 GB in /nix/var/nix/builds (the fresh-Mac guest ran out of disk on
# it, scripts/fresh-mac-vm.sh). nixpkgs' `vault-bin` would have removed the
# compile but not the lag: on the day this moved, both `vault` and `vault-bin`
# were 2.0.3 in the locked nixpkgs AND in nixpkgs-unstable HEAD, while
# HashiCorp had shipped 2.1.1 on 2026-09-16. So it sits on the tools-update
# row, with the official release binary.
#
# Trust: SHA256SUMS comes from the same host as the zip, so it proves the
# download is intact, not who made it; the binary's own code signature is the
# authenticity check: `codesign --verify --strict` against the requirement
# `anchor apple generic and certificate leaf[subject.OU] = "D38WU7D763"`,
# i.e. a certificate Apple issued to HashiCorp's team (read off the 2.1.1
# release). Anchoring at Apple matters: a self-signed certificate can claim
# any OU, so the team id alone proves nothing. Anything that fails either
# check is never installed. Cheap when current: one HTTPS request for the
# version and one `vault version`. The download is a 187 MB zip holding a
# 537 MB binary, paid only when HashiCorp ships. Consumers find it on PATH
# (mcp-grafana-launcher.sh seeds ~/.local/bin through sc_seed_path, and the
# interactive PATH puts ~/.local/bin ahead of the stray root-owned 2.0.0 in
# /usr/local/bin that a corp install left on the work Mac).
echo "==> vault"
if sc_feature_off cloudClis; then
  echo "  off (sc.features.cloudClis) — skipping"
else
_vault_bin="$HOME/.local/bin/vault"
_vault_cur=""
[ -x "$_vault_bin" ] && _vault_cur="$("$_vault_bin" version 2>/dev/null | sed -nE 's/^Vault v([0-9][0-9.]*).*/\1/p')"
_vault_new="$(curl_retry 30 https://api.releases.hashicorp.com/v1/releases/vault/latest 2>/dev/null \
  | jq -r 'select(.is_prerelease == false) | .version' 2>/dev/null)"
# A strict regex, not a glob: `[0-9]*.[0-9]*.[0-9]*` also admits "1.2.3x"
# or "1a.b.c", and the value goes into a URL and a file name.
[[ "$_vault_new" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || _vault_new=""
case "$(uname -m)" in arm64) _vault_arch=arm64 ;; *) _vault_arch=amd64 ;; esac
if [ -z "$_vault_new" ]; then
  if [ -n "$_vault_cur" ]; then
    tu_behind vault "vault: could not read the latest release from releases.hashicorp.com — keeping vault $_vault_cur"
  else
    echo "  WARNING: could not read the latest vault release, and none is installed"; tu_fail "vault"
  fi
elif [ "$_vault_new" = "$_vault_cur" ]; then
  echo "  vault $_vault_cur current"
else
  _vault_tmp="$(mktemp -d)"
  _vault_zip="vault_${_vault_new}_darwin_${_vault_arch}.zip"
  _vault_url="https://releases.hashicorp.com/vault/$_vault_new"
  if ! curl_retry 900 "$_vault_url/$_vault_zip" -o "$_vault_tmp/$_vault_zip" \
     || ! curl_retry 60 "$_vault_url/vault_${_vault_new}_SHA256SUMS" -o "$_vault_tmp/SHA256SUMS"; then
    echo "  WARNING: vault $_vault_new download failed"; tu_fail "vault"
  elif ! (cd "$_vault_tmp" && grep " $_vault_zip\$" SHA256SUMS | shasum -a 256 -c - >/dev/null 2>&1); then
    echo "  WARNING: vault $_vault_new failed its SHA256SUMS check — not installed"; tu_fail "vault"
  elif ! unzip -o -q "$_vault_tmp/$_vault_zip" vault -d "$_vault_tmp/x"; then
    echo "  WARNING: vault $_vault_new did not unpack — not installed"; tu_fail "vault"
  else
    if ! /usr/bin/codesign --verify --strict \
         -R='anchor apple generic and certificate leaf[subject.OU] = "D38WU7D763"' \
         "$_vault_tmp/x/vault" 2>/dev/null; then
      echo "  WARNING: vault $_vault_new is not signed by an Apple-issued HashiCorp (D38WU7D763) certificate — not installed"; tu_fail "vault"
    elif ! "$_vault_tmp/x/vault" version 2>/dev/null | grep -q "^Vault v$_vault_new "; then
      echo "  WARNING: the downloaded vault does not report v$_vault_new — not installed"; tu_fail "vault"
    else
      # Same-directory rename, so `vault` is never absent or half-written
      # for a consumer that starts mid-update.
      mkdir -p "$HOME/.local/bin"
      if cp "$_vault_tmp/x/vault" "$_vault_bin.new.$$" && chmod 0755 "$_vault_bin.new.$$" \
         && mv -f "$_vault_bin.new.$$" "$_vault_bin"; then
        echo "  installed vault $_vault_new${_vault_cur:+ (was $_vault_cur)}"
      else
        rm -f "$_vault_bin.new.$$"
        echo "  WARNING: could not install vault $_vault_new into ~/.local/bin"; tu_fail "vault"
      fi
    fi
  fi
  rm -rf "$_vault_tmp"
fi
fi
unset _vault_bin _vault_cur _vault_new _vault_arch _vault_tmp _vault_zip _vault_url

# ── GitHub release binaries: imessage-exporter, kubectl-argo-rollouts, xcodes ─
# All three were overlays pinned by version and hash (overlays/default.nix), so
# `nix flake update` could never move them: on 2026-10-26 kubectl-argo-rollouts
# sat at 1.9.0 against upstream's 1.10.1, and xcodes at this fleet's own
# 2.0.3-pr492 fork build against upstream's 2.1.0 (which carries PR 492). The
# owner's rule that day: every run installs every tool's latest. A flake input
# on `releases/latest/download/<asset>` was considered and rejected: the lock
# would pin a hash for a URL whose bytes change, so the first `--no-update`
# rebuild on a Mac without that store path after a release would fail the
# input's NAR hash. So they sit on this row, like vault and codex.
#
# Cost when current: one HTTPS request each (the /releases/latest redirect
# names the tag, no API quota spent) and one `<tool> <version-arg>`. On a new
# release: the asset, plus one API call for the sha256 digest GitHub publishes
# per asset, which the download must match; no digest (the API rate-limited,
# or an asset older than GitHub's digests) keeps the installed copy and says
# so. The new binary must also run and report the tag's version, and an
# entry naming a team must be signed by an Apple-issued certificate for it.
#
# xcodes is ALSO a Nix package (hosts/common/packages.nix and home.nix): a
# fresh Mac's first switch runs fetch-installers and xcode-signin before this
# script exists on PATH, so the Nix copy is the day-one sign-in, and both
# scripts prefer this ~/.local/bin copy once it is there.
gh_bin_version() {   # <binary> <version-arg>: "1.2.3" from its first dotted token
  [ -x "$1" ] || return 0
  "$1" "$2" 2>/dev/null | awk '{
    for (i = 1; i <= NF; i++) if ($i ~ /^v?[0-9]+\.[0-9]+/) {
      v = $i; sub(/^v/, "", v); sub(/[+-].*$/, "", v); print v; exit } }'
}
gh_release_bin() {   # <name> <owner/repo> <asset> <version-arg> [team-id]
  local name=$1 repo=$2 asset=$3 varg=$4 team=${5:-}
  local bin="$HOME/.local/bin/$name" tag want have tmp src dig got
  have=$(gh_bin_version "$bin" "$varg")
  tag=$(curl_retry 120 "https://github.com/$repo/releases/latest" \
    -o /dev/null -w '%{url_effective}' 2>/dev/null | sed 's|.*/tag/||')
  want=${tag#v}
  if ! [[ "$want" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)*$ ]]; then
    tu_behind "$name" "could not resolve the latest $name release (offline?) — keeping ${have:-none installed}"
    [ -n "$have" ] || return 1
    return 0
  fi
  if [ "$have" = "$want" ]; then
    echo "  $name $have current"; return 0
  fi
  tmp=$(mktemp -d)
  dig=$(curl_retry 60 "https://api.github.com/repos/$repo/releases/tags/$tag" 2>/dev/null \
    | jq -r --arg a "$asset" '.assets[]? | select(.name == $a) | .digest // empty' 2>/dev/null \
    | sed -n 's/^sha256:\([0-9a-f]\{64\}\)$/\1/p')
  if [ -z "$dig" ]; then
    tu_behind "$name" "no sha256 digest from GitHub for $name $want (rate-limited?) — keeping ${have:-none installed}"
    rm -rf "$tmp"; return 1
  fi
  if ! download_parallel 900 "https://github.com/$repo/releases/download/$tag/$asset" "$tmp/$asset"; then
    echo "  WARNING: $name $want download failed"; rm -rf "$tmp"; return 1
  fi
  got=$(shasum -a 256 "$tmp/$asset" | awk '{print $1}')
  if [ "$got" != "$dig" ]; then
    echo "  WARNING: $name $want sha256 mismatch (GitHub says $dig, got $got) — not installed"
    rm -rf "$tmp"; return 1
  fi
  src="$tmp/$asset"
  case "$asset" in
    *.zip) src="$tmp/x/$name"
           ditto -xk "$tmp/$asset" "$tmp/x" 2>/dev/null || src="" ;;
  esac
  if [ -z "$src" ] || [ ! -f "$src" ] || ! /usr/bin/file -b "$src" 2>/dev/null | grep -q 'Mach-O'; then
    echo "  WARNING: $name $want is not a Mach-O binary — not installed"; rm -rf "$tmp"; return 1
  fi
  chmod 0755 "$src"
  if [ -n "$team" ] && ! /usr/bin/codesign --verify --strict \
       -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$src" 2>/dev/null; then
    echo "  WARNING: $name $want is not signed by an Apple-issued $team certificate — not installed"
    rm -rf "$tmp"; return 1
  fi
  if [ "$(gh_bin_version "$src" "$varg")" != "$want" ]; then
    echo "  WARNING: the downloaded $name does not report $want — not installed"; rm -rf "$tmp"; return 1
  fi
  mkdir -p "$HOME/.local/bin"
  if cp "$src" "$bin.new.$$" && mv -f "$bin.new.$$" "$bin"; then
    echo "  installed $name $want${have:+ (was $have)}"
  else
    rm -f "$bin.new.$$"
    echo "  WARNING: could not install $name $want into ~/.local/bin"; rm -rf "$tmp"; return 1
  fi
  rm -rf "$tmp"
}
echo "==> GitHub release binaries"
# The exporter's only caller is the Messages backup (personal role).
if [ "${SC_MESSAGES_BACKUP:-0}" = 1 ]; then
  gh_release_bin imessage-exporter ReagentX/imessage-exporter \
    imessage-exporter-aarch64-apple-darwin --version || tu_fail "imessage-exporter"
fi
if sc_feature_off cloudClis; then
  echo "  kubectl-argo-rollouts: off (sc.features.cloudClis) — skipping"
else
  gh_release_bin kubectl-argo-rollouts argoproj/argo-rollouts \
    kubectl-argo-rollouts-darwin-arm64 version || tu_fail "kubectl-argo-rollouts"
fi
# ZU6GR6B2FY: the Developer ID team that signs the 2.1.0 release (read off it).
# appInstallers owns it: the Xcode download and sign-in are that toggle's
# (install-apps.sh, fetch-installers.sh); no other step calls xcodes (2026-12-13).
if tu_feature_on appInstallers; then
  gh_release_bin xcodes XcodesOrg/xcodes xcodes.zip version ZU6GR6B2FY || tu_fail "xcodes"
else
  echo "  $(tu_why_off xcodes appInstallers) -- skipping xcodes"
fi

# ── The two menubar apps, built from their own PUBLIC repos ──────────────────
# usage-meter and stay-awake left this repo on 2026-09-12 and come back as
# pinned `flake = false` inputs; paths-env.nix renders their store paths as
# SC_SRC_USAGE_METER / SC_SRC_STAY_AWAKE. (The first was SC_SRC_CLAUDE_METER
# until 2026-09-21, when the app upstream became "Usage Meter" -- see the
# retirement step below.) They still build HERE rather than in
# Nix for the original reason: each is one swiftc over one Swift file and needs
# the Xcode Command Line Tools, not the Nix toolchain.
#
# A store path cannot be the build directory -- read-only, and every file in
# it carries mtime 1 -- and both ways that fails are silent; scripts/lib/src.sh
# has the two traps. Hence a writable copy keyed by the store hash, with
# `--force` passed exactly when that copy was just made, which is the only
# honest "the input moved" signal there is.
build_menubar_app() {
  local name=$1 label=$2 src=$3
  echo "==> $label (menubar)"
  if sc_feature_off menubarApps; then
    echo "  off (sc.features.menubarApps) — skipping"
    return 0
  fi
  if [ -z "$src" ] || [ ! -d "$src" ]; then
    echo "  WARNING: $label: source not found (SC_SRC_* absent from /etc/system-config/paths.env) — skipping"
    skipped=1
    return 0
  fi
  # A plain call, never `work=$(sc_src_workdir ...)`: the helper returns BOTH
  # the path and "was it just made" in globals, and a command substitution
  # would run it in a subshell and drop the second one -- i.e. never force a
  # rebuild after a bump, which is the whole point. See scripts/lib/src.sh.
  if ! sc_src_workdir "$name" "$src"; then
    echo "  could not materialise a writable copy of $src — skipping"
    tu_fail "$name"
    return 1
  fi
  if [ "${SC_SRC_FRESH:-0}" = 1 ]; then
    echo "  new source rev — rebuilding from $SC_SRC_DIR"
    src_build "$label" build.sh --force
  else
    src_build "$label" build.sh
  fi
}

build_menubar_app usage-meter "Usage Meter" "${SC_SRC_USAGE_METER:-}"
build_menubar_app stay-awake  "Stay Awake"  "${SC_SRC_STAY_AWAKE:-}"

# ── Retire the pre-rename "Claude Meter" (2026-09-21) ───────────────────────
# Right after the build, and never before it: that script's own two guards are
# "the new app is built" and "its agent is loaded", so a build that failed
# above leaves the old meter exactly where it is and no run can leave this Mac
# with neither meter in the menu bar.
#
# It is its OWN script rather than a function here because the ORDER is the
# part worth proving, and a separate entry point is what lets
# test/usage-meter/retire.sh drive every ordering against a scratch
# /Applications and a stubbed launchctl. Its header records why that matters:
# the input's own `install.sh --uninstall-legacy` sandboxes its file removals
# but not its `launchctl bootout`, and run against a scratch directory that
# night it stopped the meter that was running.
#
# On a switch the new agent is already loaded by the time this runs (this is
# nix-switch's last step, long after home-manager bootstrapped it); from the
# 24h-gated home.activation call it may not be yet, and then the retirement
# waits for the next run rather than guessing.
#
# No `==>` header, unlike every step above it: this one is silent whenever it
# has nothing to do, which after the first successful retirement is for ever.
bash "$_SCRIPTDIR/usage-meter-retire.sh" || true

# Record which side-project inputs this run built from, but ONLY when every app
# was actually built: the two 24h gates (home-manager's toolsUpdate entry,
# nix-switch's tools step) ask src-inputs-stamp.sh whether an input moved, and
# both a FAILED and a SKIPPED build must stay "moved" so the next switch retries
# instead of believing the new rev is installed. Same discipline as the 24h
# stamp itself, and the skip half matters just as much: a Mac without the full
# Xcode skips the Safari app on every run, and stamping there would pin it a rev
# behind the hub for good.
if [ "$fail" -eq 0 ] && [ "$skipped" -eq 0 ]; then
  bash "$_SCRIPTDIR/src-inputs-stamp.sh" update \
    || echo "  WARNING: could not record the side-project input stamp"
fi

# Propagate partial failures so activation.nix only stamps a clean run (the
# offline/rate-limited toolbox case above is deliberately NOT a failure — see
# the comment there; treating it as one would defeat the 24h stamp entirely).
tu_behind_line
rm -f "${TU_BEHIND_FILE:-}"
tu_failed_line
exit "$fail"
