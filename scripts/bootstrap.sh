#!/bin/bash
# Fresh-Mac bootstrapper: from "iCloud signed in" to a fully configured system.
#
# Day one on a new MacBook is exactly two steps:
#   1. Sign into iCloud (System Settings) and let iCloud Drive start syncing.
#   2. bash "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Documents/[03] Reference Docs/bootstrap.sh"
#      (every switch republishes it there; <iCloud>/Configuration/ until
#      2026-09-19, when that folder was retired). The age key and the SSH
#      folder are in Documents/[90] System since the same day; `ic_pick` below
#      still finds them at the iCloud root on a Mac whose iCloud has not taken
#      a migrating switch yet.
# Activation publishes a current copy of this file there on every switch
# (sc.features.bootstrapCopy), for a configuration kept in a PRIVATE
# repository: a fresh machine cannot curl it from there, but iCloud is signed
# in before anything else exists and already carries the age key and SSH
# keys, so it is the trusted channel for the bootstrapper too. A public
# repository's copy can simply be downloaded (README, "A fresh Mac in one
# command").
#
# ONE RUN (2026-09-13). The hand-over comes first: every GUI sign-in a switch
# consumes is listed once and waited for -- the Apple Account with iCloud
# Drive, Full Disk Access (asked first since 2027-01-01, and "no" carries on
# without it), Google Drive for this host's accounts (the work one
# on both Macs, the personal one too on the personal Mac; installed here when absent),
# the Apple ID for Xcode (xcodes' own prompt, after the clone) -- so
# the first switch wires the hive, the artifacts trees, the Downloads sweep,
# the Finder tree and Xcode instead of noting them for a second switch. Then the machine's part (Command Line Tools, Nix, ~/.ssh, the clone,
# the switch), then the remaining one-time sign-ins in the same sitting, and
# a second switch only if Drive was mounted too late for the first.
#
# TWO SHAPES OF CLONE (2026-12-26). The clone is either fleet itself (a fork),
# which carries scripts/nix-switch.sh, or a flake of the owner's own that
# takes fleet as an input (template/starter/): then every fleet-owned file
# (scripts, the shared app-sources.json) is read from that input's copy in the
# Nix store, the owner's files from the clone, and the switch is fleet's
# nix-switch with SC_SYSTEM_REPO naming the clone (find_fleet). A private
# flake needs no git host: flake-publish keeps a git bundle in the machine's
# area of iCloud ([90] System/Flake), and the clone step takes it when no
# remote is declared or the remote fails.
#
# IDEMPOTENT and resumable: every step detects "already done" and skips, so
# re-running after an interruption just continues. That matters at the Full
# Disk Access step in particular — macOS force-quits the terminal when FDA is
# granted, killing this script; re-running resumes past it.
#
# --auths:  the one-time sign-in chain alone (each skippable, done-detected
#           where a cheap probe exists).
# --status: print the whole checklist, change nothing.
# --switch: one more switch, building exactly what the checkout pins.
# --init:   a Mac of your own instead (any Mac the registry does not declare
#           gets the same offer at the host prompt): fleet-init chooses what
#           it gets and writes your flake, then one switch builds it. Unattended
#           with BOOTSTRAP_PRESET / _ENABLE / _DISABLE / _SKIP_APPS; see
#           run_new_mac below.
#
# Exit 75 (EX_TEMPFAIL) means "restart this Mac, then run me again": the /nix
# mount point could not be created on this boot (see step_nix). Every other
# failure is 1.
#
# Runs on the stock /bin/bash 3.2 with no Nix present — keep it POSIX-ish
# (no associative arrays, no ${var^^}); it must never depend on repo libs.

set -u

# OVERRIDES, all for the fresh-Mac VM test and the offline suites and nothing else; unset, this
# script behaves exactly as it always has.
#   ICLOUD              a plain directory in place of the iCloud mount — every
#                       check below is satisfied by an ordinary local folder.
#   BOOTSTRAP_UNATTENDED=1
#                       every question is answered "no" and every "press
#                       return" is skipped, without reading the terminal. The
#                       harness used to pipe an `n` into the pty instead;
#                       measured 2026-09-13, a program earlier in the run
#                       flushed it (nix and softwareupdate both reset the
#                       terminal) and the closing question then blocked on a
#                       pty that never sees the pipe's EOF, with the switch
#                       already done behind it.
#   BOOTSTRAP_REPO_URL  clone from somewhere other than the private GitHub
#                       remote (a local bare repo the VM can reach, say, or a
#                       git bundle file).
#   BOOTSTRAP_HOST_STEPS the hand-over steps this Mac declares, for tests: a
#                       comma list of mdm and chrome-apps (empty for none).
#                       Set, it is host_has()'s whole answer.
#   BOOTSTRAP_REF       a branch, tag or sha to check out after the clone, so
#                       the first switch builds THAT ref rather than the
#                       clone's default branch — which is how a change is
#                       proved on a fresh Mac before it is merged. Empty (the
#                       default) fast-forwards an existing clone's main from
#                       origin/main when that is safe (sync_clone), so a
#                       re-run builds the latest fix. On a clone that already
#                       exists it fetches and checks out ONLY when the working
#                       tree is clean, so it can never discard work in
#                       progress.
: "${ICLOUD:=$HOME/Library/Mobile Documents/com~apple~CloudDocs}"
# The age key and the SSH folder moved off the iCloud ROOT into the numbered
# tree's machine-owned area on 2026-09-19 (flake.nix `icloudSystem`), so that
# iCloud Drive's root -- what an iPhone's Files app shows -- leads with the
# numbered tree. This script runs BEFORE the flake exists and cannot read
# paths.env, so it carries both spellings: the new path first, the retired
# root one as the transition fallback for a Mac whose iCloud has not taken a
# migrating switch on any of its machines yet. `ic_pick` returns whichever
# exists, and the NEW path when neither does, so a message names where the
# file belongs.
# The area itself is the owner's to place (owner.nix `cloud.system`,
# 2026-12-26): the published copy carries it in the host registry block below,
# and ICLOUD_SYSTEM is set from it after that block.
ic_pick() {   # ic_pick <name>: the new path, the retired root one, else the new
  if   [ -e "$ICLOUD_SYSTEM/$1" ]; then printf '%s' "$ICLOUD_SYSTEM/$1"
  elif [ -e "$ICLOUD/$1" ];        then printf '%s' "$ICLOUD/$1"
  else printf '%s' "$ICLOUD_SYSTEM/$1"; fi
}
REF="${BOOTSTRAP_REF:-}"
# The declared hosts, from hosts/registry.nix. This script runs before the
# flake exists, so it cannot read the registry: flake.nix REWRITES the lines
# between the two markers below from it when it builds the copy every switch
# publishes to iCloud (packages.<system>.bootstrap), so the bootstrapper a
# fresh Mac runs always knows exactly the declared hosts. A run straight
# from the checkout (README's --auths / --status, `pending`, the hints below,
# the offline tests) reads the lines written here, so `nix flake check`
# (checks.bootstrap-block) fails until they are the render, naming the lines.
#   KNOWN_HOSTS          every registry key: the names pick_host accepts.
#   HOST_DRIVE_ACCOUNTS  per host, `<host>=<account>[,<account>]`: the Google
#                        accounts it mounts, its own claudeAccount plus the
#                        work account (so the personal Drive on the personal Mac only,
#                        the owner's decision of 2026-10-07: "personal only
#                        should be mounted on the personal Mac"). Every Drive-gated
#                        step of a switch (the hive, the artifacts trees, the
#                        Downloads sweep target, the work host's Finder tree)
#                        is skipped with a note while a declared mount is
#                        absent. Signing in BEFORE the first switch is what
#                        makes one switch enough (2026-09-13; a second switch
#                        was the documented path).
#   DRIVE_WORK_ACCOUNT   the work account, which every host mounts: all a
#                        Mac the registry does not name is told to expect.
#   HOST_EXTRA_STEPS     host=step,step for each host whose configuration
#                        declares a hand-over step beyond every Mac's (mdm:
#                        it enrols in device management; chrome-apps: it
#                        renders a table of Chrome web apps): host_has()'s
#                        answer until the first switch renders the same facts.
#   EXPECTED_USER        the hosts' primary user (`user`): every path the
#                        flake computes is built from that short name, and
#                        nix-darwin only discovers a mismatch AFTER the whole
#                        closure has been built -- an hour of downloads
#                        before the error. Checked first, so a wrongly-named
#                        account costs nothing.
#   REPO_DIR             where the clone lives under the home directory, and
#   REPO_URL_DEFAULT     the remote it is cloned from (hosts/owner.nix): the
#                        same two values paths.env carries after the switch,
#                        so the clone and SC_SYSTEM_REPO cannot name two places.
#                        With owner.nix cloud.config, REPO_DIR is a folder in
#                        iCloud Drive and nothing is cloned (settings_folder).
# BEGIN host registry
KNOWN_HOSTS="example"
HOST_DRIVE_ACCOUNTS="example=you@example.com"
DRIVE_WORK_ACCOUNT=""
HOST_EXTRA_STEPS=""
EXPECTED_USER="you"
REPO_DIR="Github/fleet"
REPO_URL_DEFAULT="https://github.com/ayush5harma/fleet.git"
ICLOUD_SYSTEM_REL="Documents/[90] System"
ICLOUD_BOOTSTRAP_REL="Documents/[03] Reference Docs"
# END host registry
ICLOUD_SYSTEM="$ICLOUD/$ICLOUD_SYSTEM_REL"
REPO="$HOME/$REPO_DIR"
REPO_URL="${BOOTSTRAP_REPO_URL:-$REPO_URL_DEFAULT}"
# The copy that is running: the flake's bundle sits beside the published one.
SCRIPT_PATH="$0"
# Fleet's tree, set by find_fleet: the clone itself, or the clone's flake input.
FLEET=""
# What a hint says to run the sign-in chain again (name_hints, below).
AUTHS_CMD="bootstrap --auths"
# A Mac the registry does not declare is refused with this one line: its
# entry has to exist before a switch can build anything for it.
UNDECLARED_HINT="This Mac is not declared in hosts/registry.nix; add it first: README.md, 'Adding a machine' (https://github.com/ayush5harma/fleet#adding-a-machine)."
# This host's accounts: HOST once pick_host has set it (the main flow does,
# before step_drive), else the LocalHostName, which is all --auths and
# --status have.
drive_accounts() {
  local h="${HOST:-}" e
  [ -n "$h" ] || h="$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
  for e in $HOST_DRIVE_ACCOUNTS; do
    [ "${e%%=*}" = "$h" ] || continue
    e="${e#*=}"; printf '%s' "${e//,/ }"; return 0
  done
  printf '%s' "$DRIVE_WORK_ACCOUNT"
}
drive_who() {   # the same answer, as words for a prompt
  case "$(drive_accounts)" in *' '*) printf 'the personal and the work account' ;; *) printf 'the work account' ;; esac
}
# Google's own image, the one the manifest names (common/GoogleDrive.dmg).
DRIVE_DMG_URL="https://dl.google.com/drive-file-stream/GoogleDrive.dmg"
# What a download must prove before it runs, fail closed (#202, review F13).
# Google's image is a moving "latest" target, so its .pkg must instead be a
# notarised Developer ID Installer package of Google's Team ID (the one Google
# Drive.app carries, read with codesign on 2026-10-21). The Nix installer is
# signed only ad hoc (codesign -dv, same day), so the pinned SHA-256 of the
# immutable, version-tagged arm64 binary is the whole proof. To move the pin:
# download the new tag's binary, hash it on a machine you trust, and change
# both lines in one commit. v3.25.0 (2026-12-22): the download's hash equals
# the digest GitHub lists for that release's asset.
DRIVE_PKG_TEAM_ID="EQHXZ8M8AV"
NIX_INSTALLER_VERSION="v3.25.0"
NIX_INSTALLER_URL="https://install.determinate.systems/nix/tag/$NIX_INSTALLER_VERSION/nix-installer-aarch64-darwin"
NIX_INSTALLER_SHA256="275c0a23ecad306d7a27628c6668b9470d6db1d22220180d1b39cbfb0d8231ab"
# Beside bootstrap.sh in iCloud (flake.nix paths.mdmProfile; a test pins the
# two names together). Only a person can approve a profile.
MDM_PROFILE_NAME="MDM Profile - enrollmentProfile.mobileconfig"
# How long the hand-over waits for a person to finish a GUI sign-in: iCloud
# delivering the key, this host's Drive accounts mounting. Generous, because
# a first iCloud sync on a fresh Mac can take a while; the VM harness raises it.
HANDOVER_WAIT="${BOOTSTRAP_HANDOVER_WAIT:-1800}"
# The Drive step alone: a run that knows nobody will sign into Drive (the
# seeded VM proof) passes 0 and step_drive is skipped entirely, install and
# wait, leaving Drive to the switch's own manifest entry.
DRIVE_WAIT="${BOOTSTRAP_DRIVE_WAIT:-$HANDOVER_WAIT}"
# Both come from the environment, so a non-number would turn the `[ -lt ]`
# tests below into "integer expression expected" and an arbitrary branch.
case "$HANDOVER_WAIT" in ''|*[!0-9]*) HANDOVER_WAIT=1800 ;; esac
# How long iCloud is given to LIST the age key or the SSH folder before this
# Mac is taken to keep no secrets (step_icloud). The real-iCloud proof had
# both delivered within a minute of the sign-in (2026-09-13).
SECRETS_GRACE="${BOOTSTRAP_SECRETS_GRACE:-180}"
case "$SECRETS_GRACE" in ''|*[!0-9]*) SECRETS_GRACE=180 ;; esac
case "$DRIVE_WAIT" in ''|*[!0-9]*) DRIVE_WAIT=$HANDOVER_WAIT ;; esac
# Written by the LAST activation step (hosts/common/activation.nix, mkOrder
# 1600, as the user); `managed` reads it. See the comment there.
ACTIVATION_STAMP="$HOME/.cache/system-config/activation.complete"

export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

say()  { printf '%s\n' "$*"; }
hdr()  { printf '\n== %s ==\n' "$*"; }
ok()   { printf '  [done] %s\n' "$*"; }
todo() { printf '  [    ] %s\n' "$*"; }
ask()  {  # default YES; BOOTSTRAP_UNATTENDED answers no without reading
  if [ -n "${BOOTSTRAP_UNATTENDED:-}" ]; then printf '%s [Y/n] n (unattended)\n' "$1"; return 1; fi
  local a; printf '%s [Y/n] ' "$1"; read -r a || return 1
  case "$a" in n|N|no|NO) return 1 ;; *) return 0 ;; esac
}
pause_enter() {
  [ -z "${BOOTSTRAP_UNATTENDED:-}" ] || return 0
  printf '  ...press return here when done '; read -r _
}

# ── Detections (shared by the chain and --status) ────────────────────────────
user_ok()     { [ "$(id -un)" = "$EXPECTED_USER" ]; }
# A copy of the block in scripts/lib/disk-access.sh, because this script runs
# before there is a checkout; test/disk-access holds the two equal.
# BEGIN disk-access whole grant
# The SYSTEM TCC database, deliberately: `~/Library/Application Support/
# com.apple.TCC/` DOES NOT EXIST on macOS 27 (measured 2026-09-12, 27.0
# 26A428). The system file is there on every Mac as `-rw-r--r-- root wheel`:
# its permissions let anyone read it, so TCC is the only thing that can refuse,
# which is what makes it a probe. Measured the same day: a launchd-spawned
# /bin/sh got `head: ... Operation not permitted` (rc 1) on it while a terminal
# holding Full Disk Access read it (rc 0).
DA_TCC_DB="${SC_DA_ROOT:-}/Library/Application Support/com.apple.TCC/TCC.db"
da_full_grant() { /usr/bin/head -c 1 "$DA_TCC_DB" >/dev/null 2>&1; }
# END disk-access whole grant
have_fda()    { da_full_grant; }
# Which folders are enough is known once a switch has rendered paths.env and
# the checkout carries the table. Before that nothing says what this Mac will
# enable, so only the whole grant passes.
disk_access_ready() {
  # FLEET is local so the lookup below stays in here: this runs before the
  # clone step, and a fork whose clone is made later in the run must not find
  # FLEET already set to the last switch's tree (find_fleet keeps a tree that
  # still has the scripts, and the run would switch with that old script).
  local lib="$REPO/scripts/lib/disk-access.sh" FLEET="${FLEET:-}"
  have_fda && return 0
  # A flake of the owner's own has no scripts: the library is in fleet's tree,
  # the one the last switch declared (offline, since --status asks this too).
  # Until 2027-01-01 only the clone was looked in, so on such a Mac the
  # folders never counted and nothing short of the whole grant was "ready".
  if [ ! -r "$lib" ] && find_fleet offline; then lib="$FLEET/scripts/lib/disk-access.sh"; fi
  [ -r "$STATUS_PATHS_ENV" ] && [ -r "$lib" ] || return 1
  # Unattended, folders macOS may raise a dialog for are not opened, and an
  # unopened folder is not ready.
  ( [ -z "${BOOTSTRAP_UNATTENDED:-}" ] || export DA_ATTENDED=0
    SC_PATHS_ENV="$STATUS_PATHS_ENV" /bin/bash "$lib" ready )
}
# Where the installer puts nix, which is all a fresh Mac has until a new shell
# (or the first switch) puts it on PATH. One name, so have_nix and nix_bin
# cannot disagree about it and a test can say the file is absent.
NIX_DEFAULT_BIN=/nix/var/nix/profiles/default/bin/nix
have_nix()    { command -v nix >/dev/null 2>&1 || [ -x "$NIX_DEFAULT_BIN" ]; }
# "The first switch RAN TO THE END", which is what step_switch may skip — not
# "nix-darwin exists". /run/current-system was the wrong test for that:
# the activate script links it itself as its last line, but the path is ALSO
# published by nix-darwin's `org.nixos.activate-system` daemon —
# asynchronously, during a first switch's own `launchctl load -w` of that
# plist (RunAtLoad), and again at every boot — so it can exist on a machine
# whose activation never finished. The stamp is unambiguous either way:
# activation's last step is the only thing that writes it. Before this, an
# interrupted first switch could report "already managed" on the re-run and be
# SKIPPED instead of resumed, leaving the machine half configured with nothing
# saying so. The stamp's first line is the generation it completed, and it
# must be the CURRENT one: a stamp an older generation left under a newer
# /run/current-system whose activation never finished does not count.
managed() {
  local stamped
  stamped=$(head -n 1 "$ACTIVATION_STAMP" 2>/dev/null) || return 1
  [ -n "$stamped" ] && [ "$stamped" = "$(readlink /run/current-system 2>/dev/null)" ]
}
# This host's declared accounts by name, never a GoogleDrive-* glob (a glob
# passes with either one and is the exact thing this fleet forbids): from
# paths.env once a switch has rendered it, from drive_accounts before that.
drive_mounts_ok() {
  local a
  for a in $(drive_accounts); do [ -d "$HOME/Library/CloudStorage/GoogleDrive-$a" ] || return 1; done
  return 0
}
drive_ok()    {
  if [ -r "$STATUS_PATHS_ENV" ]; then
    # shellcheck disable=SC1090,SC1091
    . "$STATUS_PATHS_ENV"
    # The work drive only where the owner declared a work account
    # (owner.nix's workAccount is optional since 2026-12-13).
    [ -d "${SC_MY_DRIVE:-/nonexistent}" ] \
      && { [ -z "${SC_WORK_ACCOUNT:-}" ] || [ -d "${SC_WORK_MY_DRIVE:-/nonexistent}" ]; }
  else
    drive_mounts_ok
  fi
}
gh_ok()       { command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; }
claude_p_ok() { command -v jq >/dev/null 2>&1 && jq -e '.oauthAccount' "$HOME/.claude-personal/.claude.json" >/dev/null 2>&1; }
claude_w_ok() { command -v jq >/dev/null 2>&1 && jq -e '.oauthAccount' "$HOME/.claude.json" >/dev/null 2>&1; }
gcloud_ok()   { command -v gcloud >/dev/null 2>&1 && [ -n "$(gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null)" ]; }
netbird_ok()  { command -v netbird >/dev/null 2>&1 && netbird status 2>/dev/null | grep -qi 'Management: Connected'; }
# What this Mac's last switch declared, for --status: a line for a tool the Mac
# never turned on is noise (a review of the public tree, 2026-12-12: gcloud,
# two Claude logins, NetBird and an Xcode sign-in were listed on every Mac).
# paths.env names the toggles that are off (SC_FEATURES_OFF) and the manifest
# entries the Mac skips (SC_APPS_SKIP). Before a first switch there is no
# file, nothing is known and everything is listed, as it always was. Read with
# sed, never sourced here: each value is a list of names. BOOTSTRAP_PATHS_ENV
# and BOOTSTRAP_NETBIRD_APP exist for test/bootstrap/status-gates.sh and
# nothing sets them.
STATUS_PATHS_ENV="${BOOTSTRAP_PATHS_ENV:-/etc/system-config/paths.env}"
NETBIRD_APP="${BOOTSTRAP_NETBIRD_APP:-/Applications/NetBird.app}"
declared()    { sed -n "s/^$1='\(.*\)'\$/\1/p" "$STATUS_PATHS_ENV" 2>/dev/null; }
feat_off()    { case " $(declared SC_FEATURES_OFF) " in *" $1 "*) return 0 ;; esac; return 1; }
# app_skipped <stem> <file>: sc.apps.skip takes a stem, a file or a full key.
app_skipped() { case " $(declared SC_APPS_SKIP) " in *" $1 "*|*" $2 "*|*" common/$2 "*) return 0 ;; esac; return 1; }
# NetBird is a manifest entry, not a toggle: wanted where its client is
# installed, or where the Mac installs vendor apps and does not skip it. The
# App Store copy is an iPhone app (a Wrapper folder inside the bundle) with no
# `netbird` command and its own sign-in, so it does not count as the client.
netbird_wanted() {
  if [ -d "$NETBIRD_APP" ] && [ ! -d "$NETBIRD_APP/Wrapper" ]; then return 0; fi
  ! feat_off appInstallers && ! app_skipped NetBird NetBird.pkg
}
# The Drive mount is asked for only where something this Mac turned on writes
# to it; the registry names an account on every Mac, so that alone says nothing.
drive_wanted() {
  [ -r "$STATUS_PATHS_ENV" ] || return 0
  ! feat_off claudeHive || ! feat_off filing || ! feat_off downloadsSweep \
    || [ "$(declared SC_MESSAGES_BACKUP)" = 1 ] || [ "$(declared SC_ICLOUD_MIRROR)" = 1 ] \
    || [ "$(declared SC_RESILIENCE_DEST)" = drive ] \
    || [ -n "$(declared SC_DOCUMENTS_TARGET)$(declared SC_DESKTOP_TARGET)" ]
}
# Agent screens: agent-screen gives each agent run a Safari window on a
# virtual display of its own (the owner's agentic-screens, built into
# /Applications/AgenticScreens.app by tools-update), and a fresh Mac has to
# grant it Screen Recording and Accessibility before a run works end to end.
# The host test is the app itself, so a Mac whose build was skipped shows no
# step; the check is `agent-screen selftest`, which runs the whole path on a
# stand-in display and says in one line what is missing. It opens displays and
# Safari windows, so --status never runs it. TCC keys the grants on the app's
# CFBundleIdentifier, so that is read from the app, as pending does, and when
# the row is printed: the app can appear during this run. Until 2026-12-27 it
# was typed in here under one user's prefix.
# BOOTSTRAP_AS_APP and BOOTSTRAP_TAILSCALED_PLIST exist for the offline suite
# (test/bootstrap/agent-screens-tailscale.sh) and nothing sets them.
AS_APP="${BOOTSTRAP_AS_APP:-/Applications/AgenticScreens.app}"
agent_screen_host() { [ -d "$AS_APP" ]; }
as_bundle_id() { /usr/bin/plutil -extract CFBundleIdentifier raw -o - "$AS_APP/Contents/Info.plist" 2>/dev/null; }
agent_screen_ok()   { command -v agent-screen >/dev/null 2>&1 && agent-screen selftest >/dev/null 2>&1; }
# The personal tailnet (hosts/common/tailscale.nix, sc.features.tailscale on
# the personal role). The host test is what the switch installs when the
# feature is on -- tailscaled's LaunchDaemon (measured on the personal Mac
# 2026-09-26: /Library/LaunchDaemons/com.tailscale.tailscaled.plist, CLI at
# /run/current-system/sw/bin/tailscale 1.102.4) -- so this never guesses the
# feature from a hostname, and a Mac that has not switched yet is not asked.
TAILSCALED_PLIST="${BOOTSTRAP_TAILSCALED_PLIST:-/Library/LaunchDaemons/com.tailscale.tailscaled.plist}"
tailscale_host() { [ -f "$TAILSCALED_PLIST" ] && command -v tailscale >/dev/null 2>&1; }
tailscale_ok()   {
  command -v jq >/dev/null 2>&1 || return 1
  [ "$(tailscale status --json 2>/dev/null | jq -r '.BackendState // empty' 2>/dev/null)" = Running ]
}
# The service xcodes stores the Apple session under is com.robotsandpencils.xcodes,
# NOT "xcodes" (xcode-signin.sh measured it 2026-08-25; the wrong name fails
# silently, and this probe carried it until 2026-09-13).
xcodes_ok()  { security find-generic-password -s com.robotsandpencils.xcodes >/dev/null 2>&1; }
# The Command Line Tools: /usr/bin/swiftc is a shim on every Mac, so test the
# real thing. Xcode.app satisfies it too.
clt_ok()      { [ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ] \
                || [ -x /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc ]; }

# A file is usable only when it has real local bytes — an iCloud-evicted stub
# reports dataless / zero blocks, and READING one can block forever (see the
# dataless convention in CLAUDE.md). brctl download requests the fault-in.
materialise() {  # materialise <file> [timeout-sec]
  local p=$1 t=${2:-240} i=0 flags size blocks
  while [ "$i" -lt "$t" ]; do
    # Re-requested once a minute, not once up front: at the hand-over the
    # file may not exist yet (the Apple Account sign-in is still happening),
    # and a request made before it appears asks for nothing, so a stub that
    # arrives later would sit dataless for the whole wait.
    if [ $((i % 60)) -eq 0 ]; then /usr/bin/brctl download "$p" >/dev/null 2>&1 || true; fi
    flags=$(/usr/bin/stat -f %Sf "$p" 2>/dev/null || echo missing)
    size=$(/usr/bin/stat -f %z "$p" 2>/dev/null || echo 0)
    blocks=$(/usr/bin/stat -f %b "$p" 2>/dev/null || echo 0)
    case "$flags" in
      missing|*dataless*) : ;;
      *) [ "$size" -gt 0 ] && [ "$blocks" -gt 0 ] && return 0 ;;
    esac
    [ "$i" -eq 0 ] && printf '  waiting for iCloud to deliver %s ' "$(basename "$p")"
    printf '.'; sleep 2; i=$((i + 2))
  done
  printf '\n'; return 1
}

# ── Phase 1: system ──────────────────────────────────────────────────────────
# FIRST, before anything is downloaded: the account this runs from must be the
# one the flake declares. There is no repair for getting this wrong later —
# home-manager owns /Users/<username> and every `paths.*` value is built from
# that name — and nix-darwin's own check fires only after the full build.
step_user() {
  hdr "macOS account short name"
  if user_ok; then ok "$EXPECTED_USER"; return 0; fi
  say "  This account's short name is '$(id -un)', but the flake declares"
  say "  '$EXPECTED_USER' (hosts/registry.nix \`user\`, \`system.primaryUser\`), and"
  say "  every path it computes is built from that name. nix-darwin would not"
  say "  notice until the whole closure had been built, so this stops here."
  say "  Fix: create an admin account with the short name '$EXPECTED_USER' and"
  say "  run this from it — or change \`user\` in hosts/registry.nix, commit, push."
  exit 1
}

# The hand-over, printed once before anything is downloaded: every GUI sign-in
# a person has to make, in the order the steps below wait for them. Doing them
# now, before the first switch, is what makes one switch enough -- a switch
# wires whatever it finds signed in and only notes what it does not, and until
# 2026-09-13 the documented path was a second switch after the Drive sign-in.
step_handover() {
  hdr "One hand-over: sign in now, the rest is automatic"
  say "  Everything below is a GUI sign-in or consent no script can perform. This"
  say "  script waits for each (up to $((HANDOVER_WAIT / 60)) min), in this order:"
  say "    1. Apple Account: System Settings > sign in, with iCloud Drive ON and"
  say "       Desktop & Documents Folders OFF. iCloud carries the secrets key,"
  say "       the SSH keys and this very script."
  say "    2. Full Disk Access for this terminal: asked first, and no carries on"
  say "       without it (on yes the pane opens by itself)."
  say "    3. Google Drive for Desktop, $(drive_who), Stream files (installed"
  say "       now when absent): $(drive_accounts)"
  say "    4. Apple ID for Xcode: after the clone, xcodes asks on this terminal"
  say "       (Apple ID, password, a two-factor code) and downloads Xcode, so"
  say "       the first switch installs it and builds what needs it."
  say "    5. App Store: sign in (Apple Configurator installs through it). Not"
  say "       waited for: nothing can probe that sign-in before the switch."
  # Step 6 names only what this Mac declares: each profile is its own step.
  local mdm=0 apps=0
  host_has mdm && mdm=1
  host_has chrome-apps && apps=1
  if [ "$mdm" = 1 ] && [ "$apps" = 1 ]; then
    say "    6. MDM enrollment and the Chrome web apps profile: after the first switch"
    say "       this run opens each and waits while you approve it in System Settings >"
    say "       General > Device Management."
  elif [ "$mdm" = 1 ]; then
    say "    6. MDM enrollment: after the first switch this run opens the profile and"
    say "       waits while you approve it in System Settings > General > Device Management."
  elif [ "$apps" = 1 ]; then
    say "    6. The Chrome web apps profile: after the first switch this run opens it and"
    say "       waits while you approve it in System Settings > General > Device Management."
  fi
  # The switch's own AppleScript, verified 2026-10-07: set-image-wallpaper.sh
  # (System Events, both hosts), mail-mailboxes.sh (Mail, only while Mail is
  # running) and chrome-web-apps.sh (Google Chrome, where the host declares
  # Chrome web apps: as host_has answers it, never by a host's name).
  local chrome=""
  [ "$apps" = 1 ] && chrome=", Google Chrome (its web apps)"
  say "  The first switch raises Automation prompts for this terminal:"
  say "  System Events (the wallpaper), Mail (its mailboxes, if Mail is open)$chrome."
  say "  Allow each."
  say "  After the switch the same run walks the remaining one-time sign-ins"
  say "  (gh, gcloud, both Claude identities, NetBird, Microsoft 365,"
  say "  Adobe, MCP OAuth, privacy grants): each opens its own window, each"
  say "  is skippable, --auths offers them again any time."
}

# Either the age key or the SSH folder, at either spelling, listed at all:
# metadata only, so an evicted stub counts as there.
icloud_has_secrets() {
  [ -e "$ICLOUD_SYSTEM/age-key.txt" ] || [ -e "$ICLOUD/age-key.txt" ] \
    || [ -d "$ICLOUD_SYSTEM/SSH" ] || [ -d "$ICLOUD/SSH" ]
}

step_icloud() {
  hdr "iCloud essentials"
  # Not fatal until HANDOVER_WAIT has passed: on a fresh Mac the Apple Account
  # sign-in happens in the GUI while this waits. Metadata only, never a read
  # (an evicted iCloud file is a dataless stub and a read of one blocks).
  if [ ! -d "$ICLOUD" ]; then
    say "  iCloud Drive is not on yet. Sign in with the Apple Account in System"
    say "  Settings and turn iCloud Drive ON; waiting up to $((HANDOVER_WAIT / 60)) min for:"
    say "    $ICLOUD"
    local i=0
    while [ ! -d "$ICLOUD" ] && [ "$i" -lt "$HANDOVER_WAIT" ]; do sleep 5; i=$((i + 5)); done
    [ -d "$ICLOUD" ] || { say "  still no iCloud Drive after $((HANDOVER_WAIT / 60)) min -- sign in, then re-run."; exit 1; }
  fi
  local agekey sshdir g=0 bundle=""
  # A Mac whose fleet keeps no secrets (a fork's or a starter flake's first
  # Mac) has neither the key nor the SSH folder, and the switch needs neither.
  # iCloud lists a folder's entries well before it delivers their bytes, so a
  # short grace tells "nothing there" from "not listed yet"; once either one
  # is there, both are waited for below, as before.
  while ! icloud_has_secrets && [ "$g" -lt "$SECRETS_GRACE" ]; do sleep 2; g=$((g + 2)); done
  if ! icloud_has_secrets; then
    say "  No age key and no SSH folder in $ICLOUD_SYSTEM: this Mac has no secrets"
    say "  yet, and the switch needs none. Your settings must then be reachable without"
    say "  an SSH key (an https repoUrl, the flake's bundle in $ICLOUD_SYSTEM/Flake, or"
    say "  a settings folder in iCloud Drive)."
    say "  To keep secrets later, run secrets-init on"
    say "  this first Mac: it makes the key and secrets.env.age. A later Mac takes"
    say "  the key from iCloud, never a second secrets-init, which would make a new"
    say "  key that cannot read the file."
    ok "no secrets to fetch"
    return 0
  fi
  agekey="$(ic_pick age-key.txt)"
  # Both spellings are requested: on a fresh Mac neither exists yet, and the
  # one iCloud will deliver depends on whether the other Macs have taken the
  # migrating switch. Requesting a path that never appears costs nothing.
  /usr/bin/brctl download "$ICLOUD_SYSTEM/SSH" >/dev/null 2>&1 || true
  /usr/bin/brctl download "$ICLOUD/SSH" >/dev/null 2>&1 || true
  # The credentials the first switch restores, asked for now so they are local
  # by then: activation restores without waiting on iCloud.
  /usr/bin/brctl download "$ICLOUD_SYSTEM/Credentials" >/dev/null 2>&1 || true
  # The flake's bundle too (flake-publish writes it in Flake/): the clone step
  # reads it, and a folder asked for now is listed and local by then.
  /usr/bin/brctl download "$ICLOUD_SYSTEM/Flake" >/dev/null 2>&1 || true
  materialise "$agekey" "$HANDOVER_WAIT" || {
    # A key that arrived under the OTHER spelling while we waited still counts.
    agekey="$(ic_pick age-key.txt)"
    materialise "$agekey" 10 || { say "age-key.txt never materialised at $agekey — check iCloud sync, then re-run."; exit 1; }
  }
  # Either key type does (step_ssh seeds both); the folder itself may still be
  # syncing on a fresh Mac, so its absence is waited out like the key's.
  # A clone from a bundle needs no SSH key, so a missing one is a note there
  # and never stops the run; the key still serves every other repository, so it
  # is waited for and seeded as before. Only when no remote is declared at all
  # is the wait cut to the listing grace.
  # Asked only now: the age key has arrived, so iCloud has listed the folder
  # the bundle is in, which it may not have when this step began.
  if have_bundle; then bundle=1; fi
  local sshkey="" i=0 bound=$HANDOVER_WAIT
  if [ -n "$bundle" ] && { [ -z "${REPO_URL:-}" ] || [ -f "${REPO_URL:-}" ]; }; then bound=${SECRETS_GRACE:-180}; fi
  while [ -z "$sshkey" ] && [ "$i" -lt "$bound" ]; do
    sshdir="$(ic_pick SSH)"
    for k in id_ed25519 id_rsa; do [ -e "$sshdir/$k" ] && { sshkey=$k; break; }; done
    if [ -z "$sshkey" ]; then
      [ "$i" -eq 0 ] && printf '  waiting for iCloud to deliver SSH/ '
      printf '.'; sleep 5; i=$((i + 5))
    fi
  done
  [ "$i" -gt 0 ] && printf '\n'
  if [ -n "$sshkey" ] && materialise "$sshdir/$sshkey" "$bound"; then
    ok "age key + SSH key present with real bytes"
    return 0
  fi
  if [ -n "$bundle" ]; then
    todo "no usable SSH key in $(ic_pick SSH): your settings do not need one; other repositories do -- copy one there from an existing Mac"
    ok "age key present"
    return 0
  fi
  [ -n "$sshkey" ] || { say "no SSH key in $(ic_pick SSH) (id_ed25519 or id_rsa) — copy one there from an existing Mac, then re-run."; exit 1; }
  say "SSH/$sshkey never materialised — check iCloud sync, then re-run."; exit 1
}

# Google Drive for Desktop, installed HERE when absent -- from Google's own
# image, before Nix exists -- so this host's accounts can be signed in before
# the first switch. The manifest entry for it is present_is_current (Drive updates
# itself), so the switch only ensures the bundle exists and never redoes this.
# A missing mount is not fatal: the switch skips its Drive-gated steps with a
# note, and step_final switches once more if the mounts appear by the end.
# ── Verifying what is downloaded, and Rosetta ────────────────────────────────
# verify_sha256 <file> <expected-hex> <label>: 0 only on an exact match.
verify_sha256() {
  local f=$1 want=$2 label=$3 got
  got=$(/usr/bin/shasum -a 256 "$f" 2>/dev/null | /usr/bin/awk '{print $1}')
  if [ -n "$got" ] && [ "$got" = "$want" ]; then return 0; fi
  say "  REFUSING to run $label: its SHA-256 is not the pinned one."
  say "    pinned: $want"
  say "    got:    ${got:-<could not be computed>}"
  return 1
}
# verify_pkg_signature <pkg> <team-id> <label>: one Gatekeeper assessment gives
# the verdict, the notarisation and the identity together. Real output for a
# notarised package (macOS 27, NetBird.pkg, 2026-10-21):
#   <pkg>: accepted
#   source=Notarized Developer ID
#   origin=Developer ID Installer: NetBird GmbH (TA739QLA7A)
# The pkgutil check this replaced refused every genuine package: macOS 27
# says "signed by a developer certificate issued by Apple for distribution".
verify_pkg_signature() {
  local pkg=$1 team=$2 label=$3 out
  if out=$(spctl -a -vv -t install "$pkg" 2>&1) \
     && printf '%s\n' "$out" | grep -qx 'source=Notarized Developer ID' \
     && printf '%s\n' "$out" | grep -q "^origin=Developer ID Installer: .*($team)\$"; then
    return 0
  fi
  say "  REFUSING to install $label: not a notarised Developer ID Installer package of Team $team."
  return 1
}
# Apple Silicon, asked of the hardware: `uname -m` says x86_64 in a
# Rosetta-translated terminal on the same Mac.
apple_silicon() { [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; }
# install_nix: download the version-tagged Determinate installer to a private
# directory, check its pinned SHA-256, and only then run it. This replaces
# `curl ... | sh`, which ran whatever the site served that minute; the shell
# script it piped only picked this same binary and exec'd it with `install`.
install_nix() {
  local tmp bin rc
  apple_silicon || { say "  This flake manages Apple Silicon Macs; the pinned Nix installer is arm64 only."; return 1; }
  tmp=$(mktemp -d) || { say "  mktemp failed"; return 1; }
  bin="$tmp/nix-installer"
  if ! curl -fsSL --connect-timeout 15 --max-time 600 -o "$bin" "$NIX_INSTALLER_URL"; then
    say "  Could not download the Nix installer ($NIX_INSTALLER_URL)."; rm -rf "$tmp"; return 1
  fi
  if ! verify_sha256 "$bin" "$NIX_INSTALLER_SHA256" "the Nix installer $NIX_INSTALLER_VERSION"; then
    rm -rf "$tmp"; return 1
  fi
  chmod 700 "$bin"
  "$bin" install --no-confirm; rc=$?
  rm -rf "$tmp"
  return "$rc"
}
# Rosetta 2: an Apple Silicon Mac does not have it until something installs it,
# and an x86_64-only command then fails with "Bad CPU type" (macOS offers to
# install it for an app). Asked for with BOOTSTRAP_ROSETTA=1 or --rosetta. `oahd` is the translation daemon, running once Rosetta is in;
# an x86_64 `true` is the direct test for the case the daemon is idle.
rosetta_ok() {
  apple_silicon || return 0
  pgrep -q oahd 2>/dev/null && return 0
  arch -x86_64 /usr/bin/true >/dev/null 2>&1
}
step_rosetta() {
  hdr "Rosetta 2"
  if ! apple_silicon; then ok "not needed (Intel)"; return 0; fi
  if rosetta_ok; then ok "installed"; return 0; fi
  say "  Installing (x86_64-only apps need it; the installer prompts for sudo)..."
  if sudo softwareupdate --install-rosetta --agree-to-license && rosetta_ok; then
    ok "installed"
  else
    todo "Rosetta did not install -- x86_64-only apps will not open. Retry: $(self_cmd) --rosetta"
  fi
  return 0
}
# The enrollment profile is a work-Mac step only a person can finish: a
# configuration profile needs the user's approval in System Settings.
# host_has <step>: whether this Mac's configuration declares a hand-over step
# beyond every Mac's. `mdm`: it enrols in device management
# (sc.features.mdmEnrollment). `chrome-apps`: it renders the table of Chrome
# web apps. The question is what the configuration declares, never what the
# role is called: a role is a label of the user's own, and a Mac labelled
# "work" need declare neither.
host_has() {
  local step=$1 e v host="${HOST:-}"
  # SC_PATHS_ENV names another rendering of the same file, as in lib/paths.sh.
  local pe="${SC_PATHS_ENV:-/etc/system-config/paths.env}"
  if [ -n "${BOOTSTRAP_HOST_STEPS+set}" ]; then
    case ",$BOOTSTRAP_HOST_STEPS," in *",$step,"*) return 0 ;; esac
    return 1
  fi
  if [ -r "$pe" ]; then
    # After a switch: what that switch rendered. The profile's path is in
    # paths.env only where the enrolment is declared; the table is in /etc
    # only where the host renders one.
    case "$step" in
      mdm)
        # SC_MDM_PROFILE is a declaration only in a paths.env that also
        # carries SC_ICLOUD_MIRROR: both arrived together (2026-12-03). A
        # file from before names the profile on EVERY Mac, and this script
        # in the checkout can meet one until that Mac's next switch, so an
        # older file is not believed: the block's line answers, for the
        # host that file names. Believing it offered the personal Mac the
        # employer's profile (review of this change, on the live file).
        # shellcheck disable=SC1090
        v="$( { . "$pe"; } >/dev/null 2>&1
              if [ -n "${SC_ICLOUD_MIRROR+set}" ]; then printf 'declared:%s' "${SC_MDM_PROFILE:-}"
              else printf 'older:%s' "${SC_HOST:-}"; fi )"
        case "$v" in
          declared:) return 1 ;;
          declared:*) return 0 ;;
        esac
        host="${host:-${v#older:}}" ;;
      chrome-apps) [ -r "$CHROME_APPS_TSV" ]; return ;;
    esac
  fi
  # Before paths.env exists (or for an older one): the host block's line for
  # the host pick_host chose.
  for e in $HOST_EXTRA_STEPS; do
    [ "${e%%=*}" = "$host" ] || continue
    case ",${e#*=}," in *",$step,"*) return 0 ;; esac
  done
  return 1
}
mdm_profile_path() { printf '%s/%s/%s' "$ICLOUD" "$ICLOUD_BOOTSTRAP_REL" "$MDM_PROFILE_NAME"; }
mdm_ok() { profiles status -type enrollment 2>/dev/null | grep -q 'MDM enrollment: Yes'; }

step_drive() {
  local phase=${1:-full}
  hdr "Google Drive for Desktop ($(drive_who))"
  if drive_mounts_ok; then ok "$(drive_who) mounted"; return 0; fi
  if [ "$DRIVE_WAIT" -le 0 ]; then
    todo "Drive step skipped (BOOTSTRAP_DRIVE_WAIT=0): the switch installs Drive and skips its Drive-gated steps"; return 0
  fi
  if [ "$phase" != wait ] && [ ! -d "/Applications/Google Drive.app" ]; then
    local tmp mnt pkg
    tmp=$(mktemp -d) || { say "  mktemp failed"; return 0; }
    mnt="$tmp/mnt"; mkdir -p "$mnt"
    say "  Installing Google Drive from $DRIVE_DMG_URL (sudo will prompt)..."
    if curl -fsSL --connect-timeout 15 --max-time 900 -o "$tmp/GoogleDrive.dmg" "$DRIVE_DMG_URL" \
       && hdiutil attach -nobrowse -readonly -quiet -mountpoint "$mnt" "$tmp/GoogleDrive.dmg"; then
      pkg=$(ls "$mnt"/*.pkg 2>/dev/null | head -1)
      if [ -n "$pkg" ]; then
        if verify_pkg_signature "$pkg" "$DRIVE_PKG_TEAM_ID" "Google Drive"; then
          sudo installer -pkg "$pkg" -target / >/dev/null || say "  (installer returned non-zero)"
        else
          say "  Install Google Drive by hand from google.com/drive/download, then re-run."
        fi
      else
        say "  no .pkg at the image root; install Google Drive by hand, then re-run."
      fi
      hdiutil detach "$mnt" -quiet 2>/dev/null || true
    else
      say "  download or attach failed; install Google Drive by hand, then re-run."
    fi
    rm -rf "$tmp"
  fi
  if [ ! -d "/Applications/Google Drive.app" ]; then
    todo "Google Drive is not installed -- the switch skips its Drive-gated steps"; return 0
  fi
  [ "$phase" = wait ] || open -a "Google Drive" 2>/dev/null || true
  say "  Sign into $(drive_who) in the Drive window (keep Stream files). Waiting"
  if [ "$phase" = start ]; then
    say "  The Command Line Tools, Nix and repo setup continue while you sign in."
    return 0
  fi
  say "  up to $((DRIVE_WAIT / 60)) min for:"
  local a i=0
  for a in $(drive_accounts); do say "    $HOME/Library/CloudStorage/GoogleDrive-$a"; done
  while ! drive_mounts_ok && [ "$i" -lt "$DRIVE_WAIT" ]; do printf '.'; sleep 5; i=$((i + 5)); done
  [ "$i" -gt 0 ] && printf '\n'
  if drive_mounts_ok; then ok "$(drive_who) mounted"
  else todo "$(drive_who) not mounted after $((DRIVE_WAIT / 60)) min -- the switch skips the Drive-gated steps; this run switches again at the end if the mounts appear by then"; fi
  return 0
}

step_fda() {   # step_fda [ask]: with "ask" the question comes before the wait
  hdr "Full Disk Access for this terminal"
  if have_fda; then ok "granted"; return 0; fi
  if disk_access_ready; then ok "the folders this Mac's features need are readable"; return 0; fi
  # The owner's route asks since 2027-01-01. Until then this step was the bare
  # gate: on 2026-12-30 an owner who wanted folder grants on a fresh Mac could
  # not decline it, and the run stopped after the wait. Return still means
  # yes, so a run that grants is what it was. Unattended it stays a wait and
  # is never a question answered no: the VM proof (fresh-mac-vm.sh) runs this
  # route that way while a person grants at the guest's window. Asked here,
  # after the one survey above, so the folders are not read a second time.
  if [ "${1:-}" = ask ] && [ -z "${BOOTSTRAP_UNATTENDED:-}" ]; then
    fda_question || { fda_todo; return 0; }
  fi
  say "  The first switch writes TCC-gated defaults, which is why this comes first."
  say "  Toggle THIS terminal app on in the pane that opens. macOS will"
  say "  FORCE-QUIT the terminal when you toggle it — that kills this script;"
  say "  just reopen the terminal and re-run the same command (it resumes)."
  say "  Once a switch has run, \`grant-fda\` lists the folders that are enough."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles" 2>/dev/null || true
  # The hand-over's bound, not a budget of its own: the person may still be
  # in the Apple Account sign-in when this pane opens.
  local i=0
  while [ "$i" -lt "$HANDOVER_WAIT" ]; do
    # Only the whole grant: asking the folders every 3 s could raise a prompt
    # each time, and a slow one would stretch the bound.
    have_fda && { ok "granted"; return 0; }
    sleep 3; i=$((i + 3))
  done
  say "  Still no FDA after $((HANDOVER_WAIT / 60)) minutes — grant it and re-run."; exit 1
}
# What both routes leave behind when the grant is not given.
fda_todo() {
  todo "not granted: the switch leaves the defaults macOS protects for later (pending lists them); with macosDefaults on the switch also writes Reduce Motion, and a Mac that refuses that write stops there"
}
fda_left() { hdr "Full Disk Access for this terminal"; fda_todo; }
# fda_question: the answer to "Grant it now?", 0 = yes.
# Asked, never assumed (a newcomer's review, 2026-12-12: the step could only
# be waited out or killed). Granting it makes macOS quit this terminal, and
# the switch runs without it, so "no" is a real answer. Return keeps what the
# step always did.
fda_question() {
  say ""
  say "  Full Disk Access lets the first switch write the settings macOS protects."
  say "  Granting it makes macOS quit this terminal; run the same command again and"
  say "  it resumes. Without it the switch still runs and leaves those settings for"
  say "  later (pending lists them); with macosDefaults on it also writes Reduce"
  say "  Motion, and a Mac that refuses that write stops there. To give this"
  say "  terminal only the folders it needs (macOS 27.3 or later), answer no: after"
  say "  the switch, \`grant-fda\` lists them."
  ask "  Grant it now?"
}

step_clt() {
  hdr "Xcode Command Line Tools"
  if clt_ok; then ok "installed"; return 0; fi
  say "  The two menubar apps (Usage Meter, Stay Awake) are compiled from Swift"
  say "  on every Mac by tools-update, so without the tools the first switch leaves them missing."
  # HEADLESS FIRST. `xcode-select --install` opens a GUI dialog, and over SSH
  # -- which is how the fresh-Mac VM proof drives this (scripts/fresh-mac-vm.sh)
  # -- there is nobody at the console to click it, so the wait below would time
  # out after fifteen minutes having installed nothing. On a real Mac it just
  # removes one click. The marker file is load-bearing: softwareupdate hides
  # the Command Line Tools labels until something claims an on-demand install
  # is in progress, which is the trick Apple's own softwareupdate_download_all
  # and every provisioning tool uses; without it `softwareupdate -l` lists no
  # Command Line Tools entry at all. Best effort throughout -- any failure
  # falls through to the dialog, which is what this always did.
  local marker="/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"
  local labels="" label=""
  say "  Looking for a Command Line Tools update label (softwareupdate -l)..."
  touch "$marker" 2>/dev/null || true
  labels=$(softwareupdate -l 2>/dev/null \
    | sed -n 's/^ *\* *\(Label: \)\{0,1\}\(.*Command Line Tools.*\)$/\2/p' \
    | sed 's/[[:space:]]*$//')
  # The marker stays until AFTER the install: removed between -l and -i, the
  # -i found no such update, returned non-zero, and the dialog fallback took
  # over -- behind the lock screen of the VM proof, where nobody clicks
  # (measured 2026-09-13 on a macOS 26.6.2 guest; the labels listed were 26.5,
  # 26.6 and 27.0). The label for the RUNNING major is preferred over the
  # newest: a 27.0 toolchain is offered to a 26.x Mac and may not install there.
  if [ -n "$labels" ]; then
    local major; major=$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)
    label=$(printf '%s\n' "$labels" | grep " $major\.[0-9]" | tail -1)
    if [ -z "$label" ]; then
      if printf 'a\n' | sort -V >/dev/null 2>&1; then
        label=$(printf '%s\n' "$labels" | sort -V | tail -1)
      else
        label=$(printf '%s\n' "$labels" | tail -1)
      fi
    fi
  fi
  if [ -n "$label" ]; then
    say "  Installing headlessly: $label (sudo will prompt)"
    sudo softwareupdate -i "$label" || say "  (headless install returned non-zero)"
    rm -f "$marker" 2>/dev/null || true
    if clt_ok; then ok "installed"; return 0; fi
    say "  Headless install did not produce swiftc; falling back to the dialog."
  else
    rm -f "$marker" 2>/dev/null || true
    say "  No Command Line Tools label offered; falling back to the dialog."
  fi
  say "  Apple's installer dialog opens now; accept it and wait (a few minutes)."
  xcode-select --install >/dev/null 2>&1 || true
  local i=0
  while [ "$i" -lt 900 ]; do
    clt_ok && { ok "installed"; return 0; }
    sleep 5; i=$((i + 5))
  done
  say "  Still installing after 15 minutes — let it finish; re-running resumes here."; exit 1
}

# The /nix mount point is a synthetic object: `nix` in /etc/synthetic.conf,
# which macOS turns into a firmlink directory on the sealed root at boot and
# which `apfs.util -t` can usually create live. The Determinate installer
# writes that line and runs apfs.util itself, but IGNORES its result (`.ok();
# // Deliberate` in its create_synthetic_objects action), so when the live
# creation fails it goes on to mount the new "Nix Store" volume on a /nix
# that does not exist, fails there ("Volume on diskNsM failed to mount"), and
# leaves the volume, the fstab line and no receipt behind -- a state its next
# run refuses ("The keychain lacks a password for the already existing Nix
# Store volume"). Measured 2026-09-13 on a factory macOS 26.6.2 guest whose
# FileVault had been turned on in Setup Assistant that same boot: apfs.util
# -t returned 252, "failed to stitch firmlinks and/or create synthetics for
# root volume (c002)", the log naming get_volume_group_mountedon "Failed to
# find mountpoint" -- a lookup Finder had already logged as failing at login,
# fifty minutes before, and one that worked again later in the same boot;
# a guest of the same image with FileVault left off had installed Nix
# without any of this the day before. What decides is the check, not the
# cause: the mount point is made HERE first, and a Mac that cannot make it
# live is restarted (macOS creates every synthetic object at boot) and this
# script run again -- it resumes here.
nix_mount_point() {
  [ -d /nix ] && return 0
  local conf=/etc/synthetic.conf
  if [ -f "$conf" ]; then
    if ! grep -qx nix "$conf"; then
      # A last line without its newline would swallow the appended one.
      [ -z "$(tail -c1 "$conf")" ] || printf '\n' | sudo tee -a "$conf" >/dev/null
      printf 'nix\n' | sudo tee -a "$conf" >/dev/null
    fi
  else
    printf 'nix\n' | sudo tee "$conf" >/dev/null
    sudo chmod 644 "$conf"
  fi
  sudo /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util -t >/dev/null 2>&1 || true
  [ -d /nix ]
}

step_nix() {
  hdr "Determinate Nix"
  if have_nix; then
    ok "installed"
  else
    if ! nix_mount_point; then
      say "  /nix cannot be created on this boot (apfs.util could not make the"
      say "  synthetic mount point; macOS makes it at the next start). Restart,"
      say "  then run this same command again -- it resumes here."
      if ask "  Restart now?"; then
        # fdesetup's authenticated restart skips the FileVault unlock screen
        # once; it asks for the account password. A plain restart otherwise.
        if sudo fdesetup isactive >/dev/null 2>&1; then sudo fdesetup authrestart
        else sudo shutdown -r now; fi
      fi
      exit 75
    fi
    say "  Installing (the installer prompts for sudo)..."
    install_nix || {
      say "  Nix install failed — see output above, then re-run."; exit 1; }
  fi
  # Make nix usable in THIS shell (a fresh install only patched future shells).
  # shellcheck disable=SC1091
  [ -f /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ] \
    && . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
}

step_ssh() {
  hdr "SSH keys from iCloud"
  mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
  # Same rule as scripts/sync-ssh-keys.sh, which every switch runs after
  # this: every regular file in the folder except `config` (the flake writes
  # that one) and dotfiles; private material 600, .pub/known_hosts 644.
  # Only files with real bytes are read -- an evicted one is left for the
  # switch, which requests and waits for it. Copied when absent or different
  # (iCloud is the source, as in sync-ssh-keys), through one atomic install:
  # copy-then-chmod could leave a 644 or truncated private key on a Ctrl-C,
  # and a skip-if-exists re-run then kept it for good.
  local f n copied=0 mode sshdir dst
  sshdir="$(ic_pick SSH)"
  [ -d "$sshdir" ] || { ok "no SSH folder in iCloud: nothing to seed (step_icloud said why)"; return 0; }
  for f in "$sshdir"/*; do
    [ -f "$f" ] || continue
    n=$(basename "$f"); dst="$HOME/.ssh/$n"
    # rc and environment are what sshd runs and reads at login, not keys
    # (review r3, M6); sync-ssh-keys skips them too.
    case "$n" in .*|config|rc|environment) continue ;; esac
    [ -L "$dst" ] && continue   # managed elsewhere
    case "$(/usr/bin/stat -f %Sf "$f" 2>/dev/null)" in
      *dataless*) [ -f "$dst" ] || todo "$n is still evicted — the first switch restores it"; continue ;;
    esac
    cmp -s "$f" "$dst" && continue
    # This Mac's own different file is backed up before iCloud's replaces it
    # (review r3, M6: a Mac with its own id_ed25519 lost it to iCloud's).
    # cp -p keeps its 600; when the backup fails the file is not replaced.
    if [ -f "$dst" ] && ! cp -p "$dst" "$dst.pre-fleet.$(date +%s)"; then
      todo "could not back up ~/.ssh/$n before replacing it; left as it is"; continue
    fi
    [ -f "$dst" ] && say "  kept this Mac's own ~/.ssh/$n as $n.pre-fleet.<time> before seeding iCloud's"
    case "$n" in *.pub|known_hosts|known_hosts.old) mode=644 ;; *) mode=600 ;; esac
    if install -m "$mode" "$f" "$HOME/.ssh/.$n.tmp" && mv -f "$HOME/.ssh/.$n.tmp" "$dst"; then copied=1
    else rm -f "$HOME/.ssh/.$n.tmp"; todo "could not copy $n into ~/.ssh"; fi
  done
  [ "$copied" -eq 1 ] && ok "seeded from $sshdir (activation re-syncs the whole folder on every switch)" || ok "already present and identical"
}

# git is not on a fresh Mac's PATH until the first switch, so fall back to the
# flake registry's copy; once one exists, use it (a `nix shell` per call would
# cost seconds each on a machine that already has git).
git_c() {
  if command -v git >/dev/null 2>&1; then git "$@"
  else nix shell nixpkgs#git -c git "$@"; fi
}

# BOOTSTRAP_REF, when set: make the checkout that ref, so the first switch
# builds it. Refuses to touch a dirty tree — on a VM the tree is always clean,
# and on a real Mac this must never be able to discard work.
checkout_ref() {
  [ -n "$REF" ] || return 0
  if [ -n "$(git_c -C "$REPO" status --porcelain 2>/dev/null)" ]; then
    say "  BOOTSTRAP_REF=$REF NOT applied: $REPO has uncommitted changes."
    return 0
  fi
  GIT_SSH_COMMAND='ssh -o StrictHostKeyChecking=accept-new' \
    git_c -C "$REPO" fetch --all --tags >/dev/null 2>&1 || true
  # A branch name must land on the FETCHED tip: a plain `git checkout <branch>`
  # selects the local branch the clone created and never moves it, so a re-run
  # against a branch that had moved kept building the old revision (measured
  # 2026-09-13: e4bf2cd reported as "checked out" with origin at 8ee915d). The
  # tree is clean here (checked above), so resetting the local branch onto
  # origin's loses nothing. A tag or a commit checks out as before.
  if git_c -C "$REPO" show-ref --verify --quiet "refs/remotes/origin/$REF"; then
    git_c -C "$REPO" checkout -q -B "$REF" "origin/$REF" >/dev/null 2>&1 || {
      say "  BOOTSTRAP_REF=$REF: could not check out origin/$REF in $REPO."; exit 1; }
  else
    git_c -C "$REPO" checkout -q "$REF" >/dev/null 2>&1 || {
      say "  BOOTSTRAP_REF=$REF: no such branch, tag or commit in $REPO."; exit 1; }
  fi
  ok "checked out $REF ($(git_c -C "$REPO" rev-parse --short HEAD 2>/dev/null))"
}

# ── Fleet's tree, and the user's files ───────────────────────────────────────
# jq: /usr/bin/jq on the macOS this flake builds; nixpkgs' otherwise (these
# callers run after step_nix).
jq_c() {
  if command -v jq >/dev/null 2>&1; then jq "$@"
  else "$(nix_bin)" shell nixpkgs#jq -c jq "$@"; fi
}
# A clone that is a flake of the owner's own: fleet's scripts are not in it.
own_flake() { [ -f "$REPO/flake.nix" ] && [ ! -f "$REPO/scripts/nix-switch.sh" ]; }
fleet_has() { [ -n "$1" ] && [ -f "$1/scripts/nix-switch.sh" ]; }
# find_fleet [offline]: set FLEET. The clone when it carries the scripts; else
# what the last switch declared (SC_SCRIPTS_DIR in paths.env, so --status and
# --auths evaluate nothing); else, before a first switch, the clone's flake
# input that carries them -- whatever that input is called. `nix flake archive`
# fetches every input and prints its store path (measured with Determinate Nix
# 3.25.0, lazy trees on, 2026-12-26: the printed paths exist on disk). The lock
# is not written: the switch writes its own. `offline` stops before nix.
# Asked again whenever the remembered tree has gone: an archived input is no
# GC root until a switch builds against it.
find_fleet() {
  local d out p
  fleet_has "$FLEET" && return 0
  FLEET=""
  if fleet_has "$REPO"; then FLEET="$REPO"; return 0; fi
  # Only when that switch built this flake: a Mac another flake built names
  # that one's fleet, which may be older than what these settings need.
  d="$(declared SC_SCRIPTS_DIR)"
  if [ "$(declared SC_SYSTEM_REPO)" = "$REPO" ] && fleet_has "${d%/scripts}"; then FLEET="${d%/scripts}"; return 0; fi
  [ "${1:-}" != offline ] && [ -f "$REPO/flake.nix" ] || return 1
  # No nix, no inputs to read: the caller says so (need_fleet). Running the
  # path anyway printed bash's "No such file or directory" (2026-12-30).
  have_nix || return 1
  out="$("$(nix_bin)" --extra-experimental-features 'nix-command flakes' \
    flake archive --json --no-write-lock-file "$REPO")" || return 1
  # The input named fleet first, then any direct input, then theirs.
  for p in $(printf '%s' "$out" | jq_c -r '(.inputs // {}) | (.fleet.path?, (.[] | .path?), (.[] | .. | objects | .path?)) | strings'); do
    fleet_has "$p" && { FLEET="$p"; return 0; }
  done
  return 1
}
need_fleet() {
  find_fleet && return 0
  if ! have_nix; then no_nix "fleet cannot be read from the inputs of $REPO"; return 1; fi
  say "Cannot find fleet: neither $REPO nor any of its flake inputs has scripts/nix-switch.sh (fix what nix reported above, if anything), then re-run."
  return 1
}

# The path a hint names for this script. A fork's own checkout when it is
# there; a flake of the owner's own has no copy of it, so the one every switch
# publishes to iCloud, else the file that is running.
self_path() {
  local p="$ICLOUD/$ICLOUD_BOOTSTRAP_REL/bootstrap.sh" d
  if ! own_flake && [ -f "$REPO/scripts/bootstrap.sh" ]; then printf '%s' "$REPO/scripts/bootstrap.sh"
  elif [ -f "$p" ]; then printf '%s' "$p"
  elif [ -f "$SCRIPT_PATH" ] && d="$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd)"; then
    printf '%s/%s' "$d" "$(basename "$SCRIPT_PATH")"
  else printf '%s' "$REPO/scripts/bootstrap.sh"; fi
}
self_cmd() {   # `bash <that path>`, quoted only where a shell needs it
  local p; p="$(self_path)"
  case "$p" in *[!A-Za-z0-9/._-]*) printf 'bash "%s"' "$p" ;; *) printf 'bash %s' "$p" ;; esac
}
name_hints() { if own_flake; then AUTHS_CMD="$(self_cmd) --auths"; fi; }
# no_nix <what cannot be done>: the one line for a flag typed on a Mac that
# has not had its first run. On 2026-12-30 `--switch` on such a Mac asked for
# the host name, waited for iCloud, and then blamed the flake's inputs.
no_nix() {
  say "Nix is not installed on this Mac yet, so $1. Run the script with no flag, which installs Nix and then switches: $(self_cmd)"
}

# The flake's bundle, <name of the checkout>.bundle: in the machine's area of
# iCloud, where flake-publish writes it (flake.nix paths.flakeBundle), else
# beside this script, which is how one is carried by hand on a disk. The
# published one comes first, because every switch keeps it current. Prints
# nothing when there is none.
#
# It was beside the published bootstrap.sh until 2026-12-26. That folder is a
# filing area: the readable snapshot's nested files were counted as filing
# violations, and icloud-drive-mirror copies the area to Drive every night,
# which [90] System never is.
flake_bundle() {
  local n="${REPO_DIR##*/}.bundle" d
  if [ -f "$ICLOUD_SYSTEM/Flake/$n" ]; then printf '%s' "$ICLOUD_SYSTEM/Flake/$n"; return 0; fi
  [ -f "${SCRIPT_PATH:-}" ] || return 0
  d="$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd)" || return 0
  if [ -f "$d/$n" ]; then printf '%s' "$d/$n"; fi
}
# Whether the settings can be had without any SSH key: from a bundle, or
# because they are a folder in iCloud Drive that nothing clones.
have_bundle() { settings_folder || [ -n "$(flake_bundle)" ] || [ -f "${REPO_URL:-}" ]; }

# The settings are a folder in iCloud Drive (owner.nix cloud.config): plain
# files, built where they are. BOOTSTRAP_REPO_URL still clones, elsewhere.
settings_folder() {
  case "${REPO:-}" in "$HOME/Library/Mobile Documents/"*) return 0 ;; esac
  return 1
}
# Wait for iCloud to list the folder, then for every file in it: nix reads the
# folder whole, and a read of an evicted file blocks or fails.
fetch_settings() {
  local g=0 f
  while [ ! -f "$REPO/flake.nix" ] && [ "$g" -lt "$SECRETS_GRACE" ]; do
    [ "$g" -ne 0 ] || printf '  waiting for iCloud to list %s ' "${REPO##*/}"
    /usr/bin/brctl download "$REPO" >/dev/null 2>&1 || true
    printf '.'; sleep 2; g=$((g + 2))
  done
  [ "$g" -eq 0 ] || printf '\n'
  [ -f "$REPO/flake.nix" ] || {
    say "  No settings at $REPO (no flake.nix there): let iCloud Drive finish"
    say "  syncing, then re-run."; return 1; }
  # Every file is asked for before the first is waited on. Measured 2026-12-28
  # on a Mac whose folder was still in iCloud: asked for one by one, each took
  # up to two minutes in turn.
  /usr/bin/find "$REPO" -type f ! -name .DS_Store -flags +dataless \
    -exec /usr/bin/brctl download {} \; >/dev/null 2>&1 || true
  while IFS= read -r -d '' f; do
    [ -s "$f" ] || continue
    materialise "$f" 240 </dev/null || { say "  $f never materialised — check iCloud sync, then re-run."; return 1; }
  done < <(/usr/bin/find "$REPO" -type f ! -name .DS_Store -print0 2>/dev/null)
}
# With no remote declared the bundle is the only source, and on a fresh Mac
# iCloud may not have listed its folder yet: ask for it and give it the
# listing grace before saying there is none.
await_bundle() {
  local g=0
  while [ -z "$(flake_bundle)" ] && [ "$g" -lt "$SECRETS_GRACE" ]; do
    [ "$g" -ne 0 ] || printf '  waiting for iCloud to list %s ' "${REPO_DIR##*/}.bundle"
    /usr/bin/brctl download "$ICLOUD_SYSTEM/Flake" >/dev/null 2>&1 || true
    printf '.'; sleep 2; g=$((g + 2))
  done
  [ "$g" -eq 0 ] || printf '\n'
}

# No BOOTSTRAP_REF and a clone that already exists: a re-run, usually after a
# failed switch. Fast-forward it with the switch's own sync (self-sync.sh: a
# clean main tracking origin/main, fast-forward only; anything else is one
# warning and the tree is built as it is). `nix-switch --no-update` never
# syncs the checkout, so a re-run used to rebuild the same stale tree and fail
# on the same error after main had the fix (2026-10-26: a vendor archive
# the vendor had deleted from its CDN).
sync_clone() {
  [ -z "$REF" ] || return 0
  local tree="$REPO"
  if [ ! -r "$tree/scripts/self-sync.sh" ]; then
    find_fleet || return 0
    tree="$FLEET"
  fi
  [ -r "$tree/scripts/self-sync.sh" ] || return 0
  if command -v git >/dev/null 2>&1; then
    bash "$tree/scripts/self-sync.sh" --repo "$REPO"
  else
    nix shell nixpkgs#git -c bash "$tree/scripts/self-sync.sh" --repo "$REPO"
  fi 2>&1 | sed 's/^/  /'
  # The pull may have moved flake.lock: forget the tree, so a Mac that has never
  # switched archives the new lock. A switched one keeps what it declared, the
  # same older nix-switch a day-to-day update runs.
  [ "$tree" = "$REPO" ] || FLEET=""
}

# clone_from <remote or bundle file>. A bundle in iCloud is waited for first
# (git's read of an evicted file blocks), and stays `origin`, which is what a
# later `git fetch origin` reads.
clone_from() {
  if [ -f "$1" ]; then
    materialise "$1" 240 || { say "  $1 never materialised — check iCloud sync."; return 1; }
  fi
  GIT_SSH_COMMAND='ssh -o StrictHostKeyChecking=accept-new' git_c clone "$1" "$REPO"
}
step_clone() {
  if settings_folder; then
    hdr "Your settings"
    fetch_settings || exit 1
    ok "$REPO"
    return 0
  fi
  hdr "Repo clone"
  if [ -d "$REPO/.git" ]; then ok "$REPO"; checkout_ref; sync_clone; return 0; fi
  mkdir -p "$HOME/Github"
  local bundle
  [ -n "$REPO_URL" ] || await_bundle
  bundle="$(flake_bundle)"
  if [ -n "$REPO_URL" ] && clone_from "$REPO_URL"; then
    ok "cloned to $REPO"
  elif [ -n "$bundle" ] && [ "$bundle" != "$REPO_URL" ]; then
    if [ -n "$REPO_URL" ]; then say "  Clone from $REPO_URL failed; using the bundle instead."
    else say "  No remote is declared (owner.repoUrl): using the bundle."; fi
    clone_from "$bundle" || { say "  Clone from $bundle failed — fix and re-run."; exit 1; }
    ok "cloned to $REPO from the bundle $bundle"
    [ -z "$REPO_URL" ] || say "  origin is the bundle; to go back to the remote: git -C $REPO remote set-url origin $REPO_URL"
  elif [ -f "$REPO_URL" ]; then
    say "  Clone from $REPO_URL failed — fix and re-run."; exit 1
  elif [ -n "$REPO_URL" ]; then
    say "  Clone failed (SSH key not yet accepted on GitHub?) — fix and re-run."; exit 1
  else
    say "  No remote is declared (owner.repoUrl) and there is no ${REPO_DIR##*/}.bundle in"
    say "  $ICLOUD_SYSTEM/Flake or beside this script: let iCloud Drive finish"
    say "  syncing and re-run, or set BOOTSTRAP_REPO_URL."; exit 1
  fi
  checkout_ref
}

# A fork's clone is fleet and nothing is said; a flake of one's own names the
# input it was found in, before anything needs it.
step_fleet() {
  if own_flake; then hdr "fleet, this flake's input"; fi
  need_fleet || exit 1
  [ "$FLEET" = "$REPO" ] || ok "$FLEET"
  name_hints
}

pick_host() {
  local c cn h n
  [ -z "${HOST:-}" ] || return 0
  # macOS keeps THREE name records and a rename through System Settings can
  # leave them disagreeing (LocalHostName in particular is derived and sticky),
  # so ask all three rather than only the friendly one: matching any of them is
  # enough, since the flake resolves `.#<host>` from the host DIRECTORY name.
  for c in ComputerName LocalHostName HostName; do
    n=$(scutil --get "$c" 2>/dev/null || true)
    [ -n "$n" ] || continue
    for h in $KNOWN_HOSTS; do [ "$h" = "$n" ] && { HOST=$h; return 0; }; done
  done
  # No match and no terminal: the menu below would read EOF and pick nothing,
  # so say what is wrong instead of failing at the `read`.
  if [ ! -t 0 ]; then
    cn=$(scutil --get ComputerName 2>/dev/null || echo "unknown")
    say "This Mac is named '$cn', which is none of the declared hosts ($KNOWN_HOSTS),"
    say "and there is no terminal here to read a choice from."
    say "Rename it (System Settings > General > About > Name) to the host it"
    say "replaces, or run this from an interactive terminal."
    say "$UNDECLARED_HINT"
    exit 1
  fi
  # A fresh Mac carries Setup Assistant's name, so a declared host being
  # rebuilt lands here too. Taking an identity is the whole machine's role,
  # accounts and agents, and a host still in use would then share one name
  # with this Mac, both writing the same Drive hive and archive (review F12,
  # PR #214 M2). So the name is typed in full, never a menu digit one key away
  # from the other host, and the answer is repeated back with that warning;
  # nothing is renamed or written until the first switch, minutes later.
  say "Which machine is this? Type its host name in full (the first switch renames this Mac to it):"
  for h in $KNOWN_HOSTS; do say "  $h"; done
  # `offer-new` (the main run only): 'new' becomes a Mac of the person's own,
  # set up by the chooser, instead of a refusal.
  if [ "${1:-}" = offer-new ]; then
    say "or type 'new' to make this a Mac of your own: fleet-init asks what it gets and writes your flake."
  else
    say "or type 'new' for a Mac that is none of these."
  fi
  printf 'Host name: '; read -r n
  for h in $KNOWN_HOSTS; do
    [ "$h" = "$n" ] || continue
    say "This Mac will become $h. If $h is still in use, stop now (Ctrl-C): two Macs with one name write the same Drive folders."
    # Held here, so the warning cannot scroll away under the hand-over
    # (PR #214 review 2, L8); only this typed-in-full path reaches it.
    printf 'Return to continue as %s, Ctrl-C to stop: ' "$h"; read -r _ || true
    HOST=$h; return 0
  done
  [ "$n" = new ] && [ "${1:-}" = offer-new ] && { ROUTE=new; return 0; }
  [ "$n" = new ] && { say "$UNDECLARED_HINT"; exit 1; }
  say "'$n' is not a declared host name ($KNOWN_HOSTS): re-run and type one exactly, or 'new'."
  exit 1
}

# Xcode goes through Apple's sign-in gate (fetch-installers.sh, the `xcodes`
# resolver), which an unattended switch cannot pass: without a stored session
# the first switch installed everything except Xcode and what needs it (the
# Claude for Safari build), the sign-in came afterwards as a chain step, and a
# second switch was needed -- measured 2026-09-13 on the real-iCloud guest
# ("ERROR: no Apple ID session in the keychain" inside the first switch). So
# the sign-in moves ahead of the switch: the flake's OWN xcodes (the overlay's
# 2.0.3, reached through the host's darwin configuration since nothing is
# installed yet; nixpkgs' 1.6.2 can no longer pass Apple's sign-in, measured
# the same day), jq and a bash new enough for xcode-signin.sh, against the
# manifest and cache path the switch itself uses, so the xip downloaded here
# is the one install-apps expands. Unattended (the VM harness), the person
# runs the same command in a Terminal and this waits for the session, then
# for that download to finish.
XCODE_CACHE="$HOME/.cache/system-config/installers"
# BOOTSTRAP_XCODE_APP exists for the offline suite and nothing sets it.
XCODE_APP="${BOOTSTRAP_XCODE_APP:-/Applications/Xcode.app}"
# Where the merged manifest is written, alone in its folder so the installer
# pipeline finds no further layer beside it to fold in twice.
BOOT_MANIFEST="$HOME/.cache/system-config/bootstrap-manifest/app-sources.json"

# This Mac's apps as the switch will read them: the shared manifest (fleet's),
# the host's own file and the owner's layer (app-sources.custom.json in a fork,
# app-sources.json in a flake of one's own). The rules are
# merge_manifest_layers' (scripts/lib/installers.sh), restated because this
# must work from a clone before any switch; test/bootstrap/own-flake.sh holds
# the two equal. A file that does not parse drops out alone.
manifest_host() {
  local h="${HOST:-}"
  [ -n "$h" ] || h="$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
  printf '%s' "$h"
}
shared_manifest() {
  if own_flake; then [ -z "$FLEET" ] || printf '%s' "$FLEET/app-sources.json"
  else printf '%s' "$REPO/app-sources.json"; fi
}
user_layer() {
  if ! own_flake; then printf '%s' "$REPO/app-sources.custom.json"
  # flake.nix (customLayer): without one of the caller's, fleet's own.
  elif [ -f "$REPO/app-sources.json" ] || [ -z "$FLEET" ]; then printf '%s' "$REPO/app-sources.json"
  else printf '%s' "$FLEET/app-sources.custom.json"; fi
}
manifest_part() {   # manifest_part <file>: its .apps object, or nothing
  [ -f "$1" ] || return 0
  jq_c -c 'if (.apps | type) == "object" then .apps else {} end' "$1" 2>/dev/null
}
manifest_merged() {   # manifest_merged <host>: {"apps": {...}} on stdout
  local shared host_apps layer
  shared="$(manifest_part "$(shared_manifest)")"
  host_apps="$(manifest_part "$REPO/hosts/$1/app-sources.json")"
  layer="$(manifest_part "$(user_layer)")"
  jq_c -n --arg h "$1" --argjson s "${shared:-null}" --argjson o "${host_apps:-null}" --argjson c "${layer:-null}" '
    (($s // {}) + (($o // {}) | with_entries(.key = $h + "/" + .key))) as $base
    | (($c // {}) | if all(.[]; type == "object") then . else {} end
       | with_entries(.value |=
           (reduce ("url", "path", "sha256") as $k (.; if .[$k] == "" then del(.[$k]) else . end)
            | if (.resolver // "") != "" then .
              elif (.url // "") != "" then . + {resolver: "direct"}
              elif (.path // "") != "" then . + {resolver: "file"}
              else . end))) as $custom
    | {apps: (($base * $custom) | with_entries(select((.key | startswith("common/")) or (.key | startswith($h + "/")))))}'
}

xcode_wanted() {  # this Mac's apps have an xcodes entry, and no Xcode yet
  [ -d "$XCODE_APP" ] && return 1
  manifest_merged "$(manifest_host)" | jq_c -e 'any(.apps[]; .resolver == "xcodes")' >/dev/null 2>&1
}
# The manifest xcode-signin is given. It reads that one file's entries, so a
# fork's shared list stays the answer while it has Xcode in it; anywhere else
# (a host's own file, the owner's layer, a flake of one's own) the merged one.
xcode_manifest() {
  if ! own_flake && grep -q '"resolver": "xcodes"' "$REPO/app-sources.json" 2>/dev/null; then
    printf '%s' "$REPO/app-sources.json"; return 0
  fi
  mkdir -p "${BOOT_MANIFEST%/*}" && manifest_merged "$(manifest_host)" >"$BOOT_MANIFEST" || return 1
  printf '%s' "$BOOT_MANIFEST"
}
# Printed for a Terminal the person opens themselves, which on a fresh Mac
# may predate the Nix install and have no `nix` on PATH (measured 2026-09-13:
# "nix: command not found" from a Terminal opened before the switch), so the
# profile is sourced first -- and `nix` is still named by its absolute path,
# because sourcing the profile is not enough: nix-daemon.sh returns at once
# when it finds __ETC_PROFILE_NIX_SOURCED in the environment, and a shell that
# inherited that variable without the PATH it stood for gets nothing (measured
# 2026-09-20 in the VM proof: the printed command answered "nix: command not
# found" in the guest's Terminal, and `env -i __ETC_PROFILE_NIX_SOURCED=1
# bash -c '. nix-daemon.sh; command -v nix'` reproduces it). The sourcing
# stays for the tools the script itself calls once inside the shell.
xcode_signin_cmd() {
  local m host_env=""
  m="$(xcode_manifest)"
  # The merged list keys this Mac's apps by its declared name, which it does
  # not carry until the first switch renames it.
  [ "$m" = "$REPO/app-sources.json" ] || host_env="SC_HOST=$HOST "
  # --inputs-from fleet: its lock pins nixpkgs, where a flake of one's own has
  # fleet as its only input.
  printf '. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh; %s/nix/var/nix/profiles/default/bin/nix shell --inputs-from "%s" "%s#darwinConfigurations.%s.pkgs.xcodes" nixpkgs#jq nixpkgs#bash -c bash "%s/scripts/xcode-signin.sh" "%s" "%s"' \
    "$host_env" "${FLEET:-$REPO}" "$REPO" "$HOST" "${FLEET:-$REPO}" "$m" "$XCODE_CACHE"
}
# When xcodes itself cannot pass Apple's gate -- Apple retired the endpoint
# every xcodes release fetched its service key from on 2026-09-10 (a 404 whose
# HTML page surfaces as "not valid JSON ... Unexpected character '<'") and the
# fix waited on a release -- the manifest's `path` route is the way through:
# the xip downloaded by hand in a browser, named beside the manifest, installed
# by the switch like any other installer.
xcode_manual_hint() {
  say "  If xcodes cannot sign in (Apple's sign-in service changes; a fresh"
  say "  xcodes release usually follows), download the xip yourself from"
  say "    https://developer.apple.com/download/all/?q=Xcode"
  local layer="$REPO/app-sources.custom.json"
  if own_flake; then layer="$REPO/app-sources.json"; fi
  say "  and name it in $layer:"
  say '    {"apps": {"common/Xcode_27_beta.xip": {"path": "~/Downloads/<the file>.xip"}}}'
  if own_flake; then say "  (then git add that file: the flake reads only what git tracks)."; fi
  say "  The switch installs it from there (install-apps, the file resolver)."
}
step_xcode() {
  hdr "Apple ID for Xcode"
  need_fleet || return 0
  if ! xcode_wanted; then ok "nothing to sign in for (Xcode installed, or no xcodes entry for this host)"; return 0; fi
  if xcodes_ok; then ok "Apple session stored -- the switch fetches and installs Xcode"; return 0; fi
  if [ -n "${BOOTSTRAP_UNATTENDED:-}" ]; then
    say "  Sign in from a Terminal on this Mac (Apple ID, password, a two-factor"
    say "  code; xcodes keeps the session in the login keychain, then downloads"
    say "  Xcode into the cache the switch installs from):"
    say "    $(xcode_signin_cmd)"
    say "  Waiting up to $((HANDOVER_WAIT / 60)) min for the session, then for that download:"
    local i=0
    while ! xcodes_ok && [ "$i" -lt "$HANDOVER_WAIT" ]; do printf '.'; sleep 5; i=$((i + 5)); done
    [ "$i" -gt 0 ] && printf '\n'
    if ! xcodes_ok; then
      todo "no Apple session after $((HANDOVER_WAIT / 60)) min -- the switch installs everything but Xcode; xcode-signin later, then nix-switch"
      xcode_manual_hint
      return 0
    fi
    # -f on the argument list, not -x on the process name: the overlay's
    # xcodes is a makeWrapper script whose real process is .xcodes-wrapped,
    # and either spelling starts its download as `.../bin/xcodes download`.
    i=0
    while pgrep -f 'bin/xcodes download' >/dev/null 2>&1 && [ "$i" -lt "$HANDOVER_WAIT" ]; do printf '.'; sleep 5; i=$((i + 5)); done
    [ "$i" -gt 0 ] && printf '\n'
    ok "Apple session stored -- the switch installs Xcode"
    return 0
  fi
  say "  Apple's gate is interactive: xcodes asks for the Apple ID, the password"
  say "  and a two-factor code, keeps the session in the login keychain, and"
  say "  downloads Xcode (about 3 GB) so the first switch installs it."
  if ask "  Sign in now?"; then
    SC_HOST="$HOST" nix shell --inputs-from "$FLEET" "$REPO#darwinConfigurations.$HOST.pkgs.xcodes" nixpkgs#jq nixpkgs#bash \
      -c bash "$FLEET/scripts/xcode-signin.sh" "$(xcode_manifest)" "$XCODE_CACHE" \
      || { say "  (the sign-in or download did not complete -- the switch installs everything but Xcode; xcode-signin retries any time)"; xcode_manual_hint; }
  else
    todo "Xcode sign-in skipped -- the switch installs everything but Xcode; xcode-signin later, then nix-switch"
  fi
}

# Every switch bootstrap runs is `nix-switch --no-update`, the program every
# later switch is: it builds as the user with a GC-rooted out-link, runs the
# /etc preflight and the activation in one root block, takes the maintenance
# lock, and never relocks or upgrades Determinate. SC_HOST hands it the host
# picked here, because a fresh Mac still carries Setup Assistant's name.
# In a flake of one's own it is fleet's nix-switch, told which flake to build:
# before a first switch no paths.env says so. On a Mac that another flake
# built (a fork it is leaving, say) paths.env names that one, and nix-switch
# reads the file after the environment, so SC_SYSTEM_REPO alone would build
# the old clone (measured 2026-12-26 with --dry-run on such a Mac): run from
# the clone, --this-checkout is what makes it the target there too.
do_switch() (
  # Before anything is asked: without nix no shape of clone can switch.
  if ! have_nix; then
    no_nix "there is nothing to switch with (--switch repeats a switch on a Mac that has had its first one)"
    exit 1
  fi
  pick_host
  if settings_folder; then fetch_settings || exit 1; fi
  need_fleet || exit 1
  cd "$REPO" || exit 1
  if [ "$FLEET" = "$REPO" ]; then
    SC_HOST="$HOST" bash "$FLEET/scripts/nix-switch.sh" --no-update
  else
    SC_SYSTEM_REPO="$REPO" SC_HOST="$HOST" bash "$FLEET/scripts/nix-switch.sh" --this-checkout --no-update
  fi
)

# Whether this host's Drive mounts were there when this run's switch ran (or was
# skipped as already done): step_final switches once more when they appear
# only afterwards, which is the one case that still needs a second switch.
DRIVE_AT_SWITCH=1
step_switch() {
  hdr "First switch (nix-switch --no-update)"
  if managed; then
    # A re-run: the switch that wrote the stamp may have run without Drive.
    # The mounts say nothing about that; a Drive-gated artefact does --
    # ~/.claude/agents is filled from the hive only by a switch that saw it.
    drive_mounts_ok && [ -d "$HOME/.claude/agents" ] || DRIVE_AT_SWITCH=0
    ok "a switch has already completed here (rebuild with nix-switch)"; return 0
  fi
  drive_mounts_ok || DRIVE_AT_SWITCH=0
  pick_host
  # No keychain signature in this switch (scripts/lib/local-codesign.sh,
  # LCS_DEFER_FILE): the signing-keys step below gives codesign the keys with
  # the login password once, and step_final's second switch signs Claude
  # for Safari and wBlock without a single keychain dialog.
  # Removed on ANY exit too (a failed switch exits 1 below, Ctrl-C anywhere):
  # left behind, it would make every later switch defer signing for good.
  mkdir -p "$(dirname "$SIGN_DEFER")" && : >"$SIGN_DEFER" && SIGNING_DEFERRED=1
  trap 'rm -f "$SIGN_DEFER"' EXIT
  trap 'rm -f "$SIGN_DEFER"; exit 130' INT TERM
  say "  Building + activating $HOST (sudo will prompt)..."
  do_switch || {
    say "  Switch failed — fix the error above and re-run (everything before this is done)."
    say "  If ~/.cache/system-config/nix-switch.log shows it stopped at 'setting up /run"
    say "  via /etc/synthetic.conf', reboot once and re-run: macOS makes that firmlink at boot."; exit 1; }
  ok "switched; activation handled secrets, MCP configs, tools, and apps"
}

# ── Phase 2: the one-time sign-in chain ──────────────────────────────────────
# Everything here is a browser/TTY authentication or a TCC consent that no
# root activation can perform. Each step: detect -> offer -> run -> continue.
auth_step() {  # auth_step <label> <check-fn|-> <action-fn>
  local label=$1 check=$2 action=$3
  if [ "$check" != "-" ] && "$check"; then ok "$label"; return 0; fi
  if ask "  $label — do it now?"; then
    "$action" || say "  (step returned non-zero — '$AUTHS_CMD' retries any time)"
  else
    todo "$label (skipped — '$AUTHS_CMD' offers it again)"
  fi
}

# The same install-and-wait the hand-over runs before the switch; from --auths
# it is the retry for a Mac that skipped or timed out there.
act_drive() { step_drive; drive_mounts_ok; }
act_gh()       { gh auth login; }
act_claude_p() { say "  Personal identity: complete the login, then exit Claude to continue."
                 CLAUDE_CONFIG_DIR="$HOME/.claude-personal" claude "/login"; }
act_claude_w() { say "  Work identity: complete the login, then exit Claude to continue."
                 env -u CLAUDE_CONFIG_DIR claude "/login"; }
act_gcloud()   { gcloud init && gcloud auth application-default login; }
act_netbird()  { netbird up; }
# Microsoft 365 (the personal Mac): the apps arrive with the first switch; activation
# is a Microsoft-account sign-in in Word (Excel and PowerPoint share it) and
# OneDrive wants its own. "Done" = a licence file in the Office group
# container; a host without Word has nothing to do here.
office_ok()    { [ ! -d "/Applications/Microsoft Word.app" ] || [ -n "$(ls -A "$HOME/Library/Group Containers/UBF8T346G9.Office/Licenses" 2>/dev/null)" ]; }
act_office()   {
  if [ ! -d "/Applications/Microsoft Word.app" ]; then
    say "  Microsoft Word.app is not installed yet: the first switch fetches and installs it."; return 1
  fi
  open -a "Microsoft Word"; say "  Sign in with the Microsoft account and let Word activate (Excel and PowerPoint follow)."
  pause_enter
  [ -d "/Applications/OneDrive.app" ] && { open -a OneDrive; say "  Sign in to OneDrive and choose its folder."; pause_enter; }
  return 0
}
# Adobe Creative Cloud (the personal Mac): the desktop app arrives with the first
# switch; the sign-in and the Adobe apps themselves come from it, by hand.
# "Done" = a per-account prefs file in OOBE (pending-setup uses the same).
acc_app="/Applications/Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app"
adobe_ok()     { [ ! -d "$acc_app" ] || ls "$HOME/Library/Application Support/Adobe/OOBE"/com.adobe.acc.[0-9A-F][0-9A-F][0-9A-F][0-9A-F]*.prefs >/dev/null 2>&1; }
act_adobe()    {
  if [ ! -d "$acc_app" ]; then
    say "  Creative Cloud is not installed yet: the first switch fetches and installs it."; return 1
  fi
  open "$acc_app"; say "  Sign in with the Adobe account, then install the apps you use from it."
  pause_enter
}
# App Store (mas): a manifest entry with resolver "mas" (Apple Configurator,
# both hosts) is installed by `mas get`, which needs the App
# Store signed in once. "Done" = no install-apps marker and every such
# entry's bundle present; a host with no mas entries has nothing to do here.
# An entry the Mac skips (sc.apps.skip) is not asked for: no switch installs it.
mas_apps_missing() {
  command -v jq >/dev/null 2>&1 || return 0   # pre-Nix: nothing installable yet either
  local k f a
  manifest_merged "$(manifest_host)" \
    | jq -r '.apps | to_entries[] | select(.value.resolver == "mas") | .key as $k | .value.produces[]? | "\($k)\t\(.)"' 2>/dev/null \
    | while IFS=$'\t' read -r k a; do
        f="${k##*/}"
        app_skipped "${f%.*}" "$f" && continue
        [ -n "$a" ] && [ ! -d "/Applications/$a" ] && echo "$a"
      done
}
# The marker install-apps leaves is stale once every bundle it names exists
# (installed by hand from the App Store, say): then only the bundles count.
appstore_ok()  { [ -z "$(mas_apps_missing)" ]; }
act_appstore() {
  open -a "App Store"; say "  Sign in (App Store > Sign In). The next nix-switch runs 'mas get' for: $(mas_apps_missing | tr '\n' ' ')"
  pause_enter
}
act_xcode()    {
  # After the first switch paths.env carries the cache path; the literal is
  # only the pre-switch fallback.
  # shellcheck disable=SC1091
  [ -r /etc/system-config/paths.env ] && . /etc/system-config/paths.env
  need_fleet || return 1
  bash "$FLEET/scripts/xcode-signin.sh" "$(xcode_manifest)" "${SC_INSTALLERS_CACHE:-$HOME/.cache/system-config/installers}"
}
act_warm()     { mcp-auth-warm; }
# Claude Code's privacy grants. Without this they attach to
# ~/.local/share/claude/versions/<x.y.z> -- a path the next update replaces, so
# every grant has to be made again. `claude-tcc refresh` readies a
# ClaudeCode.app bundle for the current version (bundle id
# com.anthropic.claude-code, whose code requirement names Team Q6L2SF6YDW and
# not a cdhash), and `grant` walks the panes, naming who to add: Terminal, and
# for sessions inside tmux Anthropic's entry or, on a Mac that starts them
# inside an identity app, that app (claude-tcc's pane_app). No check function:
# TCC cannot be fully read back on macOS 27 (the per-user database moved into
# a protected container), so this is always offered, like the TCC consents
# below.
act_claude_tcc() {
  if ! command -v claude-tcc >/dev/null 2>&1; then
    say "  claude-tcc arrives with the first switch -- re-run --auths after it."; return 1
  fi
  claude-tcc refresh || true
  claude-tcc grant
}
# The identity apps (sc.features.identities; the `privacy` command is there
# only with them). The step above walks the one Claude Code sessions start in;
# this lists what each app still needs, the scheduled jobs' and tmux's too,
# and opens the first list one is missing from. Nothing is granted: each is a
# click. Done when `privacy pending` has no item, which it can only say from a
# terminal that reads the privacy database.
identity_grants_ok() {
  local out
  have_fda || return 1
  out=$(bounded_out privacy pending) || return 1
  [ -z "$out" ]
}
act_identity_grants() {
  # Each item with the command that clears it; the walk through the panes only
  # where an item is a grant (an app that is not installed is not one).
  # Also where nothing can be listed: a terminal that cannot read the
  # database is told to look with `privacy status`, and the panes still help.
  local out title cmd walk=0
  out=$(bounded_out privacy pending) || out=""
  [ -n "$out" ] || walk=1
  while IFS="$(printf '\t')" read -r title cmd; do
    [ -n "$title" ] || continue
    say "  $title"
    case "$cmd" in "privacy grant"* | "privacy status"*) walk=1 ;; *) say "      \$ $cmd" ;; esac
  done <<EOF
$out
EOF
  [ "$walk" -eq 0 ] || privacy grant --open || true
  pause_enter
}
# The identity apps are signed, so on a new Mac they arrive with the second
# switch (identity-install leaves them out while signing is deferred). The
# steps that name them wait for it: offered before, the walk names Anthropic's
# entry, and the same lists are asked for again once the app is there.
apps_after_switch() { [ "$SIGNING_DEFERRED" -eq 1 ] && command -v privacy >/dev/null 2>&1; }
privacy_grant_steps() {
  # That flag is this run's alone. A run started again after an interruption,
  # or one whose second switch could not sign, has no apps either: they are
  # installed here, as a switch would, before the steps that name them.
  if command -v identity-install >/dev/null 2>&1 && ! bounded_out identity-install --check >/dev/null; then
    say "  Installing the identity apps the grant steps name (identity-install)..."
    identity-install || say "  They could not be installed: where one is missing the steps below name Anthropic's entry; '$AUTHS_CMD' offers them again."
  fi
  auth_step "Claude Code privacy grants (carry to new versions)" - act_claude_tcc
  # What claude-tcc does not ask for: the scheduled jobs' app, the tmux app,
  # and whatever the sessions' app must hold to match Anthropic's entry.
  if command -v privacy >/dev/null 2>&1; then
    auth_step "The other identity grants: scheduled jobs, tmux panes (privacy pending)" identity_grants_ok act_identity_grants
  fi
}
mcp_consent_step() {
  auth_step "MCP consents (Reminders, Calendars, Contacts; Automation for Mail, Notes, Messages)" - act_mcp_consents
}
# In the order a first agent run meets them; each is idempotent, so a re-run
# costs only the clicks still missing, and the selftest at the end says
# whether anything is.
act_agent_screens() {
  if ! command -v agent-screen >/dev/null 2>&1; then
    say "  agent-screen arrives with the first switch -- re-run --auths after it."; return 1
  fi
  say "  1. Screen Recording for AgenticScreens (the recording and the picture-in-picture"
  say "     mirror; without it the picture is black). macOS never prompts for it:"
  say "     add AgenticScreens with the + button in the pane that opens, turn it on."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture" 2>/dev/null || true
  pause_enter
  say "  2. Accessibility for AgenticScreens (typing and clicking into the"
  say "     picture-in-picture, and closing the agent window cleanly). Same way."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" 2>/dev/null || true
  pause_enter
  say "  3. Automation: allow this terminal to control Safari and System Events when"
  say "     macOS asks (two harmless AppleScript calls follow)."
  /usr/bin/osascript -e 'tell application "Safari" to get name' >/dev/null 2>&1 || true
  /usr/bin/osascript -e 'tell application "System Events" to get name' >/dev/null 2>&1 || true
  pause_enter
  say "  4. Safari > Settings > Advanced: 'Show features for web developers'; then"
  say "     Develop > 'Allow JavaScript from Apple Events' (the selftest and the"
  say "     AppleScript fallback agents use read pages through it; without it they"
  say "     fall back to the tab title)."
  open -a Safari 2>/dev/null || true
  pause_enter
  say "  5. Notifications: 'agent-screen need' tells you when an agent is blocked on you."
  say "     A test notification follows; allow notifications if macOS asks."
  /usr/bin/osascript -e 'display notification "Agents can reach you when they need you" with title "Agent needs you" subtitle "test from bootstrap"' >/dev/null 2>&1 || true
  pause_enter
  say "  6. agent-screen selftest:"
  agent-screen selftest
}
# Prints a login URL: sign in with the SAME account as the Pixel and the
# iPhone, so all three are one tailnet. --accept-dns=false keeps NetBird's
# resolver in charge (hosts/common/tailscale.nix has why).
act_tailscale() {
  say "  Running: sudo tailscale up --accept-dns=false"
  say "  Open the login URL it prints and sign in with the same account as the Pixel and iPhone."
  sudo tailscale up --accept-dns=false && tailscale_ok
}
act_consents() {
  say "  Opening the panes that need a manual toggle (no API exists for these):"
  say "   - Screen Recording: enable your terminal (screencapture tooling)."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture" 2>/dev/null || true
  pause_enter
  say "   - Apple ID > iCloud > Optimize Mac Storage: turn ON (the disk lever)."
  open "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings" 2>/dev/null || true
  pause_enter
  say "   - Safari > Settings > Extensions: enable 'Claude for Safari' + Always Allow."
  say "     (Needs the wrapper app, which tools-update builds once Xcode + a"
  say "      signing cert exist — see the consent table in docs/quickstart.md.)"
}
# The apple and apple-events MCP servers (generate-mcp-config.sh) reach
# Reminders, Calendars and Contacts through EventKit and Mail, Notes and
# Messages through Apple events. macOS asks on first use, once per client, and
# none of it can be pre-granted or read back on macOS 27, so this names the
# step and how to raise it; the click stays the person's.
act_mcp_consents() {
  # Who answers for a session inside tmux is claude-tcc's to say: Anthropic's
  # entry, or the identity app such sessions start in, with the app they move
  # into where that is still ahead. A claude-tcc from before this question
  # answers with its usage and a non-zero status: then it is Anthropic's entry.
  local pc now="" next="" ask="count my reminder lists, calendars and contacts, and count my Mail mailboxes, Notes folders and Messages chats. Counts only, open no item"
  pc="$(tcc_q pane-client)" || pc=""
  IFS="$(printf '\t')" read -r now next <<EOF
$pc
EOF
  [ -n "$now" ] || now="Claude Code"
  say "  The apple and apple-events MCP servers need Reminders, Calendars, Contacts and"
  say "  Automation for Mail, Notes and Messages. macOS asks on first use, once per"
  if [ "$now" = "Claude Code" ]; then
    say "  client: Terminal for a session in a plain Terminal window, the Claude Code"
    say "  bundle for a session inside tmux and for headless ones. Raise them by asking"
  else
    say "  client: Terminal for a session in a plain Terminal window, the app \"$now\""
    say "  for a session inside tmux, the Claude Code bundle for headless ones. Raise them by asking"
  fi
  say "  a session to touch each where you run them, then Allow every prompt:"
  say "    in Terminal: claude \"$ask\""
  [ "$now" = "Claude Code" ] || say "    inside tmux: the same command, typed in a tmux pane"
  say "    headless:    claude-task \"$ask\""
  if [ -n "$next" ]; then
    say "  Sessions inside tmux start inside the app \"$next\" once it is ready"
    say "  (privacy status), and macOS then asks these again under its name: grant the app first."
  fi
  pause_enter
}

# ── Code signing without keychain dialogs (2026-10-26) ───────────────────────
# codesign may use a login-keychain key silently only once codesign is on the
# key's partition list, and setting that list needs the login password: the
# `-T /usr/bin/codesign` given at import is not enough on modern macOS (the
# 2026-10-07 measurement in scripts/lib/local-codesign.sh). Without it every
# signing step raises "codesign wants to sign using key", which on the
# bootstrapped work Mac sat unanswered behind other windows for 300 s and left
# an app ad hoc. The password goes to `security -i` on stdin, never on a
# command line, and is not kept; measured on a scratch keychain: a wrong one
# returns 1, the right one lets codesign sign with no dialog. It covers every
# private key in the login keychain, which on a fresh Mac are the signing
# identities the first switch made and imported. The stamp records it.
SIGN_DEFER="$HOME/.local/state/system-config/signing-deferred"
SIGN_GRANTED="$HOME/.local/state/system-config/signing-keys-granted"
SIGNING_DEFERRED=0
signing_keys_ok() { [ -f "$SIGN_GRANTED" ]; }
act_signing_keys() {
  local kc="$HOME/Library/Keychains/login.keychain-db" pw esc tries=0
  say "  Claude for Safari and wBlock are signed with keys in the login"
  say "  keychain. Your login password, once, lets codesign use them without a dialog"
  say "  per app. It is passed to the security tool on stdin and not stored."
  while [ "$tries" -lt 3 ]; do
    tries=$((tries + 1))
    printf '  login password: '
    IFS= read -rs pw; printf '\n'
    esc=$(printf '%s' "$pw" | sed 's/[\\"]/\\&/g')
    # Checked first: set-key-partition-list with a label nothing carries
    # would not prove the password. Then ONLY the two signing keys, by the
    # labels their importers give them (LCS_CN in lib/local-codesign.sh,
    # SIGNING_KEY_LABEL in signing-import.sh): an unfiltered call would
    # replace every key's list and strip other apps' (Drive, Microsoft) own
    # partitions, so they would start asking instead.
    if printf 'unlock-keychain -p "%s" "%s"\n' "$esc" "$kc" | security -i >/dev/null 2>&1; then
      local label
      for label in "system-config local code signing" "system-config Apple signing"; do
        printf 'set-key-partition-list -S apple-tool:,apple:,codesign: -s -l "%s" -k "%s" "%s"\n' \
          "$label" "$esc" "$kc" | security -i >/dev/null 2>&1 || true
      done
      unset pw esc
      rm -f "$SIGN_DEFER"   # a locally signed app built later in this walk may sign now
      mkdir -p "$(dirname "$SIGN_GRANTED")" && date +%s >"$SIGN_GRANTED"
      ok "codesign may use the signing keys"
      return 0
    fi
    say "  that password did not open the login keychain"
  done
  unset pw esc
  return 1
}

# The work Mac's MDM enrollment: only the person can approve the profile, so
# this opens it and the pane, and waits for `profiles` to say enrolled.
act_mdm() {
  local f i=0
  f="$(mdm_profile_path)"
  [ -f "$f" ] || { say "  no enrollment profile at $f"; return 1; }
  open "$f" 2>/dev/null || true
  open "x-apple.systempreferences:com.apple.Profiles-Settings.extension" 2>/dev/null || true
  say "  Install \"$MDM_PROFILE_NAME\" in System Settings > General > Device Management."
  say "  Waiting up to $((HANDOVER_WAIT / 60)) min"
  while ! mdm_ok && [ "$i" -lt "$HANDOVER_WAIT" ]; do printf '.'; sleep 5; i=$((i + 5)); done
  printf '\n'; mdm_ok
}

# The Chrome web apps' configuration profile (the work host's folder
# default.nix): Chrome honours the force-install list only from a profile, and
# only the person can install one. Approved before the second switch, so that
# switch's chrome-web-apps.sh builds the apps and their Dock tiles.
CHROME_APPS_TSV=/etc/system-config/chrome-web-apps.tsv
CHROME_APPS_PROFILE=/etc/system-config/chrome-web-apps.mobileconfig
chrome_profile_ok() {
  /usr/bin/plutil -extract WebAppInstallForceList.0.url raw -o - \
    "/Library/Managed Preferences/com.google.Chrome.plist" >/dev/null 2>&1
}
act_chrome_profile() {
  local i=0
  [ -r "$CHROME_APPS_PROFILE" ] || { say "  the first switch writes $CHROME_APPS_PROFILE -- re-run --auths after it"; return 1; }
  open "$CHROME_APPS_PROFILE" 2>/dev/null || true
  open "x-apple.systempreferences:com.apple.Profiles-Settings.extension" 2>/dev/null || true
  say "  Install \"Chrome web apps (system-config)\" in System Settings > General > Device"
  say "  Management. Waiting up to $((HANDOVER_WAIT / 60)) min"
  while ! chrome_profile_ok && [ "$i" -lt "$HANDOVER_WAIT" ]; do printf '.'; sleep 5; i=$((i + 5)); done
  printf '\n'; chrome_profile_ok
}
# After the second switch: every declared app built. Chrome builds them only
# at a start with the profile in place, so a Chrome left running from before
# the approval is quit (asked first) and the script launches it windowless.
chrome_apps_ok() {
  find_fleet || return 1
  bash "$FLEET/scripts/chrome-web-apps.sh" --check "$CHROME_APPS_TSV" >/dev/null 2>&1
}
act_chrome_apps() {
  if pgrep -xq "Google Chrome"; then
    ask "  Chrome must restart once to build the web apps. Quit Chrome now?" || return 1
    osascript -e 'quit app "Google Chrome"' >/dev/null 2>&1 || true
    local i=0; while pgrep -xq "Google Chrome" && [ "$i" -lt 30 ]; do sleep 1; i=$((i + 1)); done
  fi
  need_fleet || return 1
  bash "$FLEET/scripts/chrome-web-apps.sh" "$CHROME_APPS_TSV" "$CHROME_APPS_PROFILE"
  local -a names=(); local n
  while IFS=$'\t' read -r n _; do [ -n "$n" ] && names+=("$n"); done <"$CHROME_APPS_TSV"
  bash "$FLEET/scripts/chrome-web-app-icons.sh" "${names[@]}" >/dev/null 2>&1 || true
  chrome_apps_ok
}

# Apple's Foundation Models CLI: its licence is agreed interactively and as a
# privileged user, and fm-task (the on-device delegate) answers nothing until
# then. Absent on a macOS without /usr/bin/fm.
fm_ok() { /usr/bin/fm license --status 2>/dev/null | grep -qi 'agreed to license'; }
act_fm() { sudo /usr/bin/fm license; fm_ok; }

# The Drive HTML Viewer (scripts/drive-html-viewer.gs) for this host's
# account: done when the last verified deploy served this host's artifacts
# folder, the stamp `pending` reads too. The Apps Script API switch is a
# per-account web setting no script can flip; the rest is drive-viewer-deploy.
# Which of the two viewers is this Mac's own is whose account its Drive is:
# the rule drive-viewer-deploy uses for its default target and `pending` for
# the stamp it reads (sc_account_kind: the address compared without regard to
# case). Not the role's name.
viewer_kind() {
  local pe="${SC_PATHS_ENV:-/etc/system-config/paths.env}"
  (
    # shellcheck disable=SC1090
    [ -r "$pe" ] && { . "$pe"; } >/dev/null 2>&1
    a="$(printf '%s' "${SC_DRIVE_ACCOUNT:-}" | tr '[:upper:]' '[:lower:]')"
    w="$(printf '%s' "${SC_WORK_ACCOUNT:-}" | tr '[:upper:]' '[:lower:]')"
    if [ -n "$a" ] && [ "$a" = "$w" ]; then echo work; else echo personal; fi
  )
}
viewer_ok() {
  local pe="${SC_PATHS_ENV:-/etc/system-config/paths.env}" want have
  [ -r "$pe" ] || return 1
  # shellcheck disable=SC1090
  want="$( { . "$pe"; } >/dev/null 2>&1; printf '%s' "${SC_ARTIFACTS_DIR#"$SC_MY_DRIVE"/}")"
  have="$(head -1 "$HOME/.cache/system-config/drive-viewer/$(viewer_kind).root" 2>/dev/null || true)"
  [ -n "$want" ] && [ "$have" = "$want" ]
}
act_viewer() {
  command -v drive-viewer-deploy >/dev/null 2>&1 || { say "  drive-viewer-deploy arrives with the first switch"; return 1; }
  say "  1. Turn ON 'Google Apps Script API' for $(drive_who) in the page that opens."
  open "https://script.google.com/home/usersettings" 2>/dev/null || true
  pause_enter
  say "  2. Approve clasp in the browser, as that account."
  drive-viewer-deploy "--$(viewer_kind)" --login || return 1
  drive-viewer-deploy "--$(viewer_kind)" --redeploy && viewer_ok
}

# Safari runs an extension bundle from the moment it starts, so after the
# second switch rebuilt Claude for Safari it is quit and reopened (asked
# first) -- the step `pending` otherwise names after every rebuild.
SAFARI_APPEX_MF="/Applications/Claude for Safari.app/Contents/PlugIns/Claude for Safari Extension.appex/Contents/Resources/manifest.json"
safari_current_ok() {
  local pid start mf
  pid=$(pgrep -x Safari | head -1)
  [ -n "$pid" ] && [ -f "$SAFARI_APPEX_MF" ] || return 0
  start=$(LC_ALL=C /bin/date -j -f '%a %b %d %T %Y' "$(LC_ALL=C ps -p "$pid" -o lstart= | awk '{$1=$1};1')" +%s 2>/dev/null) || return 0
  mf=$(/usr/bin/stat -f %m "$SAFARI_APPEX_MF" 2>/dev/null) || return 0
  [ "$start" -ge "$mf" ]
}
act_safari_restart() {
  osascript -e 'quit app "Safari"' >/dev/null 2>&1 || true
  local i=0; while pgrep -xq Safari && [ "$i" -lt 30 ]; do sleep 1; i=$((i + 1)); done
  open -a Safari 2>/dev/null || true
  say "  If Safari > Settings > Extensions shows 'Claude for Safari' off, turn it on."
  pause_enter
  safari_current_ok
}

run_auths() {
  hdr "One-time sign-ins (each skippable; re-run with --auths any time)"
  # First: everything after it may sign or build, and this ends the dialogs.
  # Only in the run whose first switch deferred signing: the keys it grants are
  # the ones the importers label (fresh Mac). An existing Mac's keys carry the
  # old random labels, and its keychain dialogs were answered with Always Allow.
  if [ "$SIGNING_DEFERRED" -eq 1 ]; then
    auth_step "Code signing without keychain dialogs (login password once)" signing_keys_ok act_signing_keys
  fi
  host_has mdm && auth_step "MDM enrollment (approve the profile)" mdm_ok act_mdm
  host_has chrome-apps && [ -r "$CHROME_APPS_TSV" ] && auth_step "Chrome web apps profile (approve it)" chrome_profile_ok act_chrome_profile
  [ -x /usr/bin/fm ] && auth_step "Foundation Models licence (sudo fm license)" fm_ok act_fm
  auth_step "Google Drive signed in ($(drive_who))" drive_ok    act_drive
  auth_step "GitHub CLI (gh auth login)"             gh_ok       act_gh
  # Each identity's Keychain login may come back from this Mac's snapshot in
  # secrets.env.age (claude-auth, 2026-10-26; the first switch wrote the
  # files): try that before offering an interactive /login. It never
  # overwrites an item or an .oauthAccount, and a stale snapshot only means
  # the /login below is still needed.
  if command -v claude-auth >/dev/null 2>&1; then claude-auth --restore || true
  elif [ -x "$HOME/.local/bin/claude-auth" ]; then "$HOME/.local/bin/claude-auth" --restore || true; fi
  auth_step "Claude Code — personal identity"        claude_p_ok act_claude_p
  auth_step "Claude Code — work identity"            claude_w_ok act_claude_w
  auth_step "Google Cloud SDK (gcloud init + ADC)"   gcloud_ok   act_gcloud
  if netbird_wanted; then
    auth_step "NetBird VPN (netbird up)"             netbird_ok  act_netbird
  fi
  auth_step "Microsoft 365 (sign in to Word; OneDrive)" office_ok act_office
  auth_step "Adobe Creative Cloud (sign in; install the apps from it)" adobe_ok act_adobe
  auth_step "Apple ID session for Xcode fetches"     xcodes_ok   act_xcode
  auth_step "App Store signed in (mas entries: Apple Configurator)" appstore_ok act_appstore
  auth_step "MCP OAuth warm (pops each auth page once)" -        act_warm
  if apps_after_switch; then
    say "  Privacy grants and MCP consents: after the second switch, which installs the identity apps."
  else
    privacy_grant_steps
  fi
  auth_step "TCC consents + Optimize Mac Storage + Safari extension" - act_consents
  apps_after_switch || mcp_consent_step
  if tailscale_host; then
    auth_step "Tailscale personal tailnet (sudo tailscale up --accept-dns=false)" tailscale_ok act_tailscale
  fi
  auth_step "Drive HTML Viewer for $(drive_who) (Apps Script API + clasp)" viewer_ok act_viewer
  say ""
  say "Reference: the consent table in docs/quickstart.md lists what each unlock gains."
}

# The steps that need what the SECOND switch builds: the rebuilt Claude for
# Safari, the Chrome apps the approved profile lets Chrome build.
run_after_switch() {
  hdr "After the switch: grants on the signed builds"
  if apps_after_switch; then privacy_grant_steps; mcp_consent_step; fi
  auth_step "Safari on the current Claude for Safari (quit and reopen)" safari_current_ok act_safari_restart
  if host_has chrome-apps && [ -r "$CHROME_APPS_TSV" ] && chrome_profile_ok; then
    auth_step "Chrome web apps built (Chrome restarts once)" chrome_apps_ok act_chrome_apps
  fi
  if agent_screen_host; then
    auth_step "Agent screens (AgenticScreens grants + Safari automation)" agent_screen_ok act_agent_screens
  fi
  if command -v pending >/dev/null 2>&1; then
    hdr "What is still open"
    pending || true
  fi
}

# The closing summary's list of what stays manual. The vault line is about a
# RESTORED token (sync-credentials put one back), so it is shown where one is.
say_still_manual() {
  say "Still manual, because no script can do them (\`pending\` names each while it is open):"
  say "  - Xcode provisioning profiles: Xcode > Settings > Accounts > Download Manual Profiles"
  say "  - Claude Code sessions older than the cleanup period. With sc.claude.archiveMode = \"full\""
  say "    (off by default) a switch brings the recent ones back from Drive by itself; an older"
  say "    one needs claude-sessions --restore <words>"
  if [ -f "$HOME/.vault-token" ]; then
    say "  - vault login, if the restored vault token has expired"
  fi
  say "Verify with: secrets-doctor, claude doctor; \`pending\` lists what is still open."
}

# The end of a run. With Drive signed in at the hand-over, one switch wired
# everything Drive-shaped (the hive links, the artifacts trees, the Downloads
# sweep target and its sidebar pin, the work host's Finder tree); secrets were
# never on that list (`age` lives in the per-user profile, which the /etc step
# links before postActivation, so even the first switch decrypts
# secrets.env.age). If the mounts appeared only AFTER the switch, the switch
# runs once more here -- `nix-switch --no-update` again, never a bare
# `nix-switch`, which would also run `nix flake update` and a Determinate
# self-upgrade on a machine that has not yet proved itself on the lock.
step_final() {
  say ""
  # The deferral ends here in every case: with the signing-keys step done the
  # second switch signs silently; skipped, later switches sign as before and
  # Always Allow answers each dialog.
  rm -f "$SIGN_DEFER"
  if [ "$SIGNING_DEFERRED" -eq 1 ] || { [ "$DRIVE_AT_SWITCH" -eq 0 ] && drive_mounts_ok; }; then
    hdr "Second switch: signing, and whatever the first switch could not reach yet"
    if [ "$SIGNING_DEFERRED" -eq 1 ] && ! signing_keys_ok; then
      say "  The signing-keys step was skipped: macOS may ask \"codesign wants to sign"
      say "  using key\" up to three times now; enter the login password, Always Allow."
    fi
    say "  Builds Claude for Safari and wBlock, picks up Drive-gated"
    say "  steps and the Chrome web apps..."
    if do_switch; then ok "switched again"
    else say "  Switch failed — fix the error above, then: nix-switch --no-update"; fi
  elif [ "$DRIVE_AT_SWITCH" -eq 0 ]; then
    say "Google Drive is still not mounted for $(drive_who), so the Drive-gated"
    say "steps were skipped. Sign in, then run ONE more switch:"
    # This copy, not the checkout's: the published one is rendered from the
    # registry, the checkout's carries the fallback host list.
    say "    bash \"$0\" --switch        (or: nix-switch --no-update)"
  fi
  # Every repository repos.json declares for this Mac's role and host, once,
  # now that the SSH keys are seeded and GitHub is signed in (the chain above);
  # every plain nix-switch keeps them current from here on (issue #200). The
  # script tolerates being offline and stays on bash 3.2; jq comes from the
  # generation the switch just installed.
  find_fleet || true
  if [ -r "${FLEET:-$REPO}/scripts/clone-repos.sh" ]; then
    # clone-repos reads the repos.json beside its own scripts folder; in a
    # flake of one's own that is fleet's, so the owner's is named.
    local -a repos_args=()
    if own_flake && [ -f "$REPO/repos.json" ]; then repos_args=(--manifest "$REPO/repos.json"); fi
    hdr "Repositories: cloning what repos.json declares for this Mac into ~/Github"
    if PATH="/run/current-system/sw/bin:$PATH" bash "${FLEET:-$REPO}/scripts/clone-repos.sh" ${repos_args[@]+"${repos_args[@]}"}; then
      ok "repositories in place under ~/Github"
    else
      say "  some repositories could not be cloned — see above; re-run: clone-repos"
    fi
  fi
  # Xcode arrives in the ROOT half of the switch (install-apps), after the
  # user half already ran tools-update, so on a fresh Mac the first switch
  # installs Xcode but cannot yet build Claude for Safari with it (measured
  # 2026-09-13: `pending` named `tools-update` right after the union switch).
  # One more tools-update here, through the switched shell's alias, keeps
  # the whole thing one run. Skipped when Xcode is absent or the app exists.
  if [ -d /Applications/Xcode.app ] && [ ! -d "/Applications/Claude for Safari.app" ]; then
    hdr "Claude for Safari: Xcode arrived in this switch, building the extension now"
    if zsh -ic 'tools-update' </dev/null; then ok "tools-update ran (enable the extension in Safari > Settings > Extensions)"
    else say "  tools-update returned non-zero -- see above; re-run: tools-update"; fi
  fi
  say ""
  say_still_manual
}

# ── Permissions --status can read (2026-10-07) ───────────────────────────────
# The SYSTEM TCC database holds the Full Disk Access, Accessibility, Screen
# Recording, Input Monitoring and Sending keystrokes rows, and a terminal with
# Full Disk Access can read it (have_fda above), so those are [done] and
# [    ] facts here rather than a "[ ? ]". They are read through claude-tcc --
# its porcelain for Claude Code's own two clients, `auth` for the rest --
# never through a copy of its query; before the first switch that is the
# clone's copy. Without Full Disk Access TCC refuses the read, which is
# unknown and never a todo. What macOS 27 keeps in the per-user database
# (Automation, Reminders, Calendars, Contacts, Bluetooth, Notifications)
# cannot be read even then.
# The tool writes its selftest verdict beside its state directory, not under it.
AGENT_SCREEN_VERDICT="$HOME/.local/state/agentic-screens-selftest.tsv"
# bounded_out <command...>: its stdout, bounded at 10 s (124 past that),
# because claude-tcc once held `pending` for 35 minutes in the fresh-Mac
# guest. No temp file: --status writes nothing.
bounded_out() {
  local pid i
  # Its own process group (perl setpgrp, as lib/proc.sh's bounded_capture), so
  # the bound kills a hung grandchild too: killing only the parent left the
  # child holding the $(...) pipe open, and --status hung past the bound.
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -e 'setpgrp; exec {$ARGV[0]} @ARGV or exit 127' "$@" 2>/dev/null </dev/null &
  else
    "$@" 2>/dev/null </dev/null &
  fi
  pid=$!
  for ((i = 0; i < 100; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 -- "-$pid" 2>/dev/null; kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; return 124
  fi
  wait "$pid"
}
# tcc_q <claude-tcc args...>: claude-tcc's stdout, bounded; 127 when there is
# no claude-tcc at all.
tcc_q() {
  if command -v claude-tcc >/dev/null 2>&1; then bounded_out claude-tcc "$@"
  elif [ -r "${FLEET:-$REPO}/scripts/claude-tcc.sh" ]; then bounded_out bash "${FLEET:-$REPO}/scripts/claude-tcc.sh" "$@"
  else return 127; fi
}
# perm_row <label> <client> <service:name>...: one row for one client; done
# only when every service reads 2 (allowed).
perm_row() {
  local label=$1 client=$2 pair v missing=""; shift 2
  if ! have_fda; then say "  [ ?  ] $label: cannot tell without the full grant"; return 0; fi
  for pair in "$@"; do
    v=$(tcc_q auth "${pair%%:*}" "$client") || { say "  [ ?  ] $label: the privacy database did not answer"; return 0; }
    case "$v" in
      2) ;;
      0) missing="${missing:+$missing, }${pair#*:} (denied)" ;;
      *) missing="${missing:+$missing, }${pair#*:} (never asked)" ;;
    esac
  done
  if [ -z "$missing" ]; then ok "$label"; else todo "$label -- $missing: ${AUTHS_CMD:-bootstrap --auths}"; fi
}
# Claude Code's grants, one row per client, from claude-tcc's porcelain:
# granted rows make the [done] line, missing and denied ones the todo. An
# `unasked` Sending keystrokes is prompt-only (claude-tcc's tcc_services) and
# so not a step.
claude_grant_rows() {
  local out kind who what
  if ! have_fda; then say "  [ ?  ] Claude Code grants (Terminal, and what answers for sessions inside tmux): cannot tell without the full grant"; return 0; fi
  out=$(tcc_q status --porcelain) || { say "  [ ?  ] Claude Code grants: claude-tcc did not answer"; return 0; }
  printf '%s\n' "$out" | awk -F'\t' '
    $1 == "granted" || $1 == "missing" || $1 == "denied" { if (!($3 in seen)) { seen[$3] = 1; order[++n] = $3 } }
    $1 == "granted" { good[$3] = good[$3] (good[$3] == "" ? "" : ", ") $2 }
    $1 == "missing" || $1 == "denied" {
      bad[$3] = bad[$3] (bad[$3] == "" ? "" : ", ") $2 " (" ($1 == "denied" ? "denied" : "never asked") ")" }
    END { for (i = 1; i <= n; i++) { w = order[i]
            if (bad[w] != "") print "todo\t" w "\t" bad[w]; else print "done\t" w "\t" good[w] } }' \
  | while IFS="$(printf '\t')" read -r kind who what; do
      if [ "$kind" = "done" ]; then ok "Claude Code grants, $who: $what"
      else todo "Claude Code grants, $who: $what -- claude-tcc grant"; fi
    done
}
# The identity apps' grants (sc.features.identities; the `privacy` command is
# there only with them), as `privacy pending` decides them: a todo per item, a
# [done] row when there is none, and no row on a Mac without the apps.
identity_grant_rows() {
  local out title cmd
  command -v privacy >/dev/null 2>&1 || return 0
  if ! have_fda; then say "  [ ?  ] the other identity grants (privacy pending): cannot tell without the full grant"; return 0; fi
  out=$(bounded_out privacy pending) || { say "  [ ?  ] the other identity grants: privacy did not answer"; return 0; }
  if [ -z "$out" ]; then ok "the other identity grants: nothing open (privacy pending)"; return 0; fi
  while IFS="$(printf '\t')" read -r title cmd; do
    [ -z "$title" ] || todo "$title -- $cmd"
  done <<EOF
$out
EOF
}
print_permissions() {
  local at code reason id
  claude_grant_rows
  identity_grant_rows
  if agent_screen_host; then
    if id=$(as_bundle_id) && [ -n "$id" ]; then
      perm_row "AgenticScreens: Screen Recording and Accessibility (agent-screen)" "$id" \
        "kTCCServiceScreenCapture:Screen Recording" "kTCCServiceAccessibility:Accessibility"
    else
      say "  [ ?  ] AgenticScreens: $AS_APP names no bundle id, so its grants cannot be looked up"
    fi
    # The selftest opens displays and windows, so it never runs from here;
    # its last verdict ("epoch<TAB>code<TAB>reason") is what pending reads too.
    if [ -r "$AGENT_SCREEN_VERDICT" ]; then
      IFS="$(printf '\t')" read -r at code reason < "$AGENT_SCREEN_VERDICT" || true
      if [ "${code:-}" = 0 ]; then ok "agent screens (the last agent-screen selftest passed, $(/bin/date -r "${at:-0}" '+%Y-%m-%d' 2>/dev/null))"
      else todo "agent screens: the last selftest failed (code ${code:-?}: ${reason:-no reason}) -- ${AUTHS_CMD:-bootstrap --auths}"; fi
    else
      say "  [ ?  ] agent screens: 'agent-screen selftest' checks them (it opens a screen, so not from here)"
    fi
  fi
  say "  [ ?  ] the Safari extension, and the per-user consents macOS 27 hides (Automation, Reminders, Calendars, Contacts, Bluetooth, Notifications): no probe -- see --auths"
}

# ── A Mac the registry does not declare: the chooser (2026-12-05) ────────────
# Everything above is the owner's path for a Mac hosts/registry.nix declares,
# and it stays exactly that. A Mac it does not declare -- a stranger's first
# Mac on the public fleet, or the owner's own 'new' at the host prompt -- gets
# its own flake instead: the machine's part (Command Line Tools, Rosetta,
# Determinate Nix), then fleet-init (`nix run <fleet>#init`) to choose what
# it gets and write a starter flake with this Mac in it, then the first
# switch of that flake with the nix-darwin fleet's lock pins. No iCloud, no
# Drive, no secrets: those are the owner's flow, and a fleet feature that
# needs one waits for it (`pending` says what is open).
#
#   bash bootstrap.sh --init        go straight here, on any Mac
#   BOOTSTRAP_PRESET=minimal|recommended|everything
#   BOOTSTRAP_ENABLE=a,b  BOOTSTRAP_DISABLE=c,d  BOOTSTRAP_SKIP_APPS=x,y
#                         unattended: fleet-init --yes with these, no terminal
#                         needed; any of them on an undeclared Mac picks
#                         this path without --init
#   BOOTSTRAP_FLEET       the fleet flake (default github:ayush5harma/fleet;
#                         the end-to-end job passes the commit under test)
#   BOOTSTRAP_FLAKE_DIR   where the flake goes (default ~/Github/my-macs)
#   BOOTSTRAP_HOSTNAME    the registry key (default this Mac's LocalHostName,
#                         as a hostname); the first switch renames the Mac to it
ROUTE=""
FLEET_REF="${BOOTSTRAP_FLEET:-github:ayush5harma/fleet}"
INIT_DIR="${BOOTSTRAP_FLAKE_DIR:-$HOME/Github/my-macs}"
choices_given() {
  [ -n "${BOOTSTRAP_PRESET:-}${BOOTSTRAP_ENABLE:-}${BOOTSTRAP_DISABLE:-}${BOOTSTRAP_SKIP_APPS:-}" ]
}
# The same three name records pick_host asks, without its menu.
host_declared() {
  local c n h
  for c in ComputerName LocalHostName HostName; do
    n=$(scutil --get "$c" 2>/dev/null || true)
    [ -n "$n" ] || continue
    for h in $KNOWN_HOSTS; do [ "$h" = "$n" ] && return 0; done
  done
  return 1
}
# fleet-init's own default, computed here too because the switch names it.
new_host_name() {
  local n="${BOOTSTRAP_HOSTNAME:-}"
  [ -n "$n" ] || n=$(scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null)
  n=$(printf '%s' "$n" | tr -c 'A-Za-z0-9-' '-' | sed -e 's/--*/-/g' -e 's/^-//' -e 's/-$//')
  printf '%s' "${n:-my-mac}"
}
nix_bin() {
  if command -v nix >/dev/null 2>&1; then command -v nix
  else printf '%s' "$NIX_DEFAULT_BIN"; fi
}
step_new_fda() {
  if disk_access_ready; then hdr "Full Disk Access for this terminal"; ok "granted"; return 0; fi
  if choices_given || [ -n "${BOOTSTRAP_UNATTENDED:-}" ]; then fda_left; return 0; fi
  # With no terminal there is nobody to ask, and the gate says so by waiting.
  if [ -t 0 ]; then fda_question || { fda_left; return 0; }; fi
  step_fda
}
# Installing Rosetta accepts Apple's licence on the person's behalf, so on
# their Mac it is asked, never assumed: unattended only with
# BOOTSTRAP_ROSETTA=1.
step_new_rosetta() {
  if ! apple_silicon || rosetta_ok || [ -n "${BOOTSTRAP_ROSETTA:-}" ]; then step_rosetta; return 0; fi
  hdr "Rosetta 2"
  if [ -t 0 ] && ! choices_given && ask "  Install it (x86_64-only apps need it; this accepts Apple's software licence)?"; then
    step_rosetta
  else
    todo "not installed: x86_64-only apps will not open until: softwareupdate --install-rosetta"
  fi
}
step_new_init() {
  hdr "Choose what this Mac gets (fleet-init)"
  local -a args
  args=(--dir "$INIT_DIR" --host "$NEW_HOST" --fleet "$FLEET_REF")
  if choices_given; then
    args+=(--yes)
    [ -z "${BOOTSTRAP_PRESET:-}" ]    || args+=(--preset "$BOOTSTRAP_PRESET")
    [ -z "${BOOTSTRAP_ENABLE:-}" ]    || args+=(--enable "$BOOTSTRAP_ENABLE")
    [ -z "${BOOTSTRAP_DISABLE:-}" ]   || args+=(--disable "$BOOTSTRAP_DISABLE")
    [ -z "${BOOTSTRAP_SKIP_APPS:-}" ] || args+=(--skip-apps "$BOOTSTRAP_SKIP_APPS")
  fi
  say "  $FLEET_REF#init, into $INIT_DIR (host $NEW_HOST)"
  "$(nix_bin)" --extra-experimental-features 'nix-command flakes' run "$FLEET_REF#init" -- "${args[@]}" || {
    say "  fleet-init did not write a choice -- nothing has been switched; re-run to choose again."; exit 1; }
}
step_new_switch() {
  hdr "First switch ($INIT_DIR#$NEW_HOST)"
  # fleet-init lists what it filled in and says to correct it before the
  # switch, and the switch then began at once (2026-12-27): labelPrefix names
  # every launchd job from the first one on, so this is the moment to read it.
  # An unattended run (choices_given) is not asked, as nowhere else.
  if [ -t 0 ] && ! choices_given; then
    say "  Read the values listed above first. They are in owner.nix and registry.nix, in"
    say "    $INIT_DIR"
    say "  and labelPrefix is meant to be kept for good. Edit them from another window, or"
    say "  stop here and run the same command again later: your choices are kept."
    printf '  Return to make the first switch, Ctrl-C to stop: '; read -r _ || { printf '\n'; exit 1; }
  fi
  say "  Building and activating what you chose, with the nix-darwin that YOUR"
  say "  flake.lock's fleet pins (sudo will prompt). The first one downloads most"
  say "  of the closure."
  local t0 t1 nx
  nx=$(nix_bin)
  # The lock is written as the user before sudo, so root never owns it.
  # fleet-init has usually written it already; this is a no-op then.
  "$nx" --extra-experimental-features 'nix-command flakes' flake lock "$INIT_DIR" || {
    say "  Could not lock $INIT_DIR (the network?) -- re-run; nothing has been switched."; exit 1; }
  t0=$(date +%s)
  # sudo resets PATH, so nix is named by its path. `<flake>#darwin-rebuild`
  # is fleet's app as the user's flake re-exports it, so the revision is the
  # one that flake.lock pins, not fleet's main on the day (r3 review H10).
  sudo "$nx" --extra-experimental-features 'nix-command flakes' run "$INIT_DIR#darwin-rebuild" -- \
    switch --flake "$INIT_DIR#$NEW_HOST" || {
    say "  Switch failed -- fix the error above and re-run (fleet-init keeps your choices)."
    say "  If it stopped at 'setting up /run via /etc/synthetic.conf', restart once and re-run."; exit 1; }
  t1=$(date +%s)
  ok "switched in $((t1 - t0)) s"
  say "BOOTSTRAP_FIRST_SWITCH_SECONDS=$((t1 - t0))"
}
run_new_mac() {
  NEW_HOST=$(new_host_name)
  hdr "A Mac of your own: $NEW_HOST, from $FLEET_REF"
  apple_silicon || { say "  fleet manages Apple Silicon Macs; this one is not."; exit 1; }
  say "  This Mac is none of the hosts this bootstrapper knows, so it gets a flake of"
  say "  its own in $INIT_DIR: fleet-init asks what it gets, then one switch builds it."
  step_new_fda
  step_clt
  step_new_rosetta
  step_nix
  step_new_init
  step_new_switch
  say ""
  say "Done. Open a new terminal: \`pending\` lists what only you can do (sign-ins,"
  say "privacy grants). To choose again: fleet-init --dir $INIT_DIR, then"
  say "  sudo nix run $INIT_DIR#darwin-rebuild -- switch --flake $INIT_DIR#$NEW_HOST"
}

print_status() {
  find_fleet offline || true   # never an evaluation: --status changes nothing
  name_hints
  hdr "Bootstrap status"
  user_ok     && ok "account short name ($EXPECTED_USER)" || todo "account short name is '$(id -un)', the flake declares '$EXPECTED_USER'"
  disk_access_ready && ok "Full Disk Access, or the folders this Mac's features need" \
              || todo "Full Disk Access, or the folders this Mac's features need (grant-fda lists them; with macosDefaults on, Reduce Motion needs the whole grant)"
  have_nix    && ok "Determinate Nix"             || todo "Determinate Nix"
  if settings_folder; then
    [ -f "$REPO/flake.nix" ] && ok "settings at $REPO" || todo "settings folder: no flake.nix at $REPO"
  else
    [ -d "$REPO/.git" ] && ok "repo at $REPO"     || todo "repo clone"
  fi
  managed     && ok "a switch completed (activation stamp)" \
              || todo "first switch (no activation stamp for the current generation yet: $(self_cmd) --switch)"
  # From here a line appears only for what this Mac's last switch declared
  # (feat_off, app_skipped and drive_wanted above); before a first switch
  # nothing is known and every line is printed.
  if drive_wanted; then
    drive_ok  && ok "Google Drive mounted"        || todo "Google Drive sign-in"
  fi
  gh_ok       && ok "GitHub CLI auth"             || todo "gh auth login"
  # Two Claude identities exist only where claude-launch fronts `claude`.
  if ! feat_off claudeCode && ! feat_off claudeRouter; then
    claude_p_ok && ok "Claude personal identity"  || todo "claude login (personal)"
    claude_w_ok && ok "Claude work identity"      || todo "claude-extended login (work)"
  fi
  if ! feat_off cloudClis; then
    gcloud_ok && ok "gcloud account"              || todo "gcloud-setup"
  fi
  if netbird_wanted; then
    netbird_ok && ok "NetBird connected"          || todo "netbird up"
  fi
  if [ -d "/Applications/Microsoft Word.app" ]; then
    office_ok && ok "Microsoft 365 activated"        || todo "open -a 'Microsoft Word' and sign in"
  fi
  if [ -d "$acc_app" ]; then
    adobe_ok  && ok "Adobe Creative Cloud signed in" || todo "open Creative Cloud and sign in"
  fi
  clt_ok      && ok "Xcode Command Line Tools"    || todo "xcode-select --install"
  if rosetta_ok; then ok "Rosetta 2"
  else say "  Rosetta 2 is not installed; only Intel-only programs need it ($(self_cmd) --rosetta)"; fi
  if host_has mdm; then
    if mdm_ok; then ok "MDM enrollment profile"
    elif [ -f "$(mdm_profile_path)" ]; then todo "MDM enrollment profile: open \"$(mdm_profile_path)\", then System Settings > General > Device Management"
    else todo "MDM enrollment profile not found beside bootstrap.sh in iCloud ($MDM_PROFILE_NAME)"; fi
  fi
  if ! feat_off appInstallers; then
    if ! app_skipped Xcode_27_beta Xcode_27_beta.xip; then
      xcodes_ok && ok "xcodes Apple ID session"   || todo "xcode-signin"
    fi
    appstore_ok && ok "App Store entries installed" || todo "open -a 'App Store' and sign in (mas)"
  fi
  if tailscale_host; then
    tailscale_ok && ok "Tailscale personal tailnet running" || todo "sudo tailscale up --accept-dns=false"
  fi
  print_permissions
}

# One flag a run. Only the first was ever read, so `--init --dry-run`, or
# `--init` with a second flag meant for another program, started the real
# thing (2026-12-27).
if [ "$#" -gt 1 ]; then
  say "one flag at a time, and nothing was done: got $* (try --help)"; exit 2
fi
case "${1:-}" in
  --status) print_status; exit 0 ;;
  --auths)  rm -f "$SIGN_DEFER"; find_fleet || true; name_hints; run_auths; run_after_switch; exit 0 ;;
  # One more switch (do_switch), from here so a fresh Mac needs no shell
  # restart before `nix-switch` is on its PATH.
  --switch) HOST=""; do_switch; exit $? ;;
  # Rosetta alone, for a Mac where the step in the run failed or was skipped.
  --rosetta) step_rosetta; rosetta_ok; exit $? ;;
  # The whole header comment, however long it grows (a fixed line range cut
  # the one-run paragraph in half on 2026-09-13).
  -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
  # A Mac of your own, whatever its name: the chooser (run_new_mac).
  --init) ROUTE=new ;;
  "") ;;
  *) say "unknown flag: $1 (try --status, --auths, --rosetta, --init, --help)"; exit 2 ;;
esac

# A Mac the registry does not declare, with its choices in the environment,
# needs no terminal: fleet-init takes them with --yes.
if [ -z "$ROUTE" ] && choices_given && ! host_declared; then ROUTE=new; fi
if [ "$ROUTE" = new ]; then
  if [ ! -t 0 ] && ! choices_given; then
    say "fleet-init needs a terminal to ask what this Mac gets, or the choice in"
    say "the environment: BOOTSTRAP_PRESET=minimal|recommended|everything (and"
    say "BOOTSTRAP_ENABLE / BOOTSTRAP_DISABLE / BOOTSTRAP_SKIP_APPS)."
    exit 1
  fi
  run_new_mac; exit $?
fi

[ -t 0 ] || { say "bootstrap needs an interactive terminal"; exit 1; }

# One run: the hand-over first (every GUI sign-in a switch consumes, waited
# for), then the machine's part, then the remaining one-time sign-ins, then a
# second switch only if Drive was mounted too late for the first.
HOST=""
# Silent for a Mac the registry declares. For one it does not, the host
# prompt comes before the account check, because 'new' there leaves the
# owner's path for the chooser, whose account is whoever runs it.
pick_host offer-new
if [ "$ROUTE" = new ]; then run_new_mac; exit $?; fi
step_user
pick_host
step_handover
step_icloud
step_fda ask
step_drive start
step_clt
# Only when asked for: every app and installer of the shipped list is native
# (each pkg's hostArchitectures and each app's binary, read 2026-12-29).
if [ -n "${BOOTSTRAP_ROSETTA:-}" ]; then step_rosetta; fi
step_nix
step_ssh
step_clone
step_fleet
step_xcode
step_drive wait
step_switch
run_auths
step_final
# A fresh Mac has no snapshot yet, which erase-readiness reports as a risk;
# the first one is taken here, before the closing `pending`.
if command -v resilience-backup >/dev/null 2>&1; then
  hdr "Resilience backup (the first snapshot of this Mac)"
  if resilience-backup; then ok "resilience-backup ran"; else say "  resilience-backup failed -- re-run: resilience-backup"; fi
fi
run_after_switch
