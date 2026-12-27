#!/usr/bin/env bash
# Builds AgenticScreens.app from the newest commit of the owner's agentic-screens
# (scripts/agentic-screens.pin only where that cannot be asked; see below) and
# installs it, signed with this Mac's local identity. The repository is public
# (since 2026-12-03), so everything it asks of GitHub is plain git over https:
# no gh, no login, no token.
#
#   /Applications/AgenticScreens.app                     the app (and the per-session helper)
#   ~/.local/bin/agentic-screens                         symlink to the binary inside it
#   ~/.local/share/system-config/agentic-screens/agent-screen
#                                                        the repo's agent-screen shim at that commit;
#                                                        the `agent-screen` wrapper
#                                                        (scripts/agent-screen.sh) execs it
#
# WHY A CLONE-AND-BUILD AT tools-update TIME AND NOT A FLAKE INPUT. A flake
# input would be a source tree built inside Nix's sandbox, and this app cannot
# be: it needs the Xcode / Swift 6 toolchain, which lives outside Nix, and a
# signature made with this Mac's local identity (below), which the sandbox
# cannot reach. A flake input also freezes at the locked commit until the next
# relock, where the rule here is that the newest commit is what gets built on
# every switch. So the repository (REPO below, <owner>/agentic-screens; public since 2026-12-03) is
# fetched here with plain git, and a failed fetch costs this tool only. The pin
# file's single line is the commit a Mac builds before it has ever had an
# answer about the newest one.
#
# WHY THE BUILD IS NOT build-app.sh'S OWN SIGNING. build-app.sh signs with
# `codesign --sign $AGENTIC_SCREENS_CODESIGN_IDENTITY`, unannounced and
# unbounded. The local identity is a login-keychain key, and a signature with
# one can raise a "codesign wants to sign using key" dialog nobody sees
# (scripts/lib/local-codesign.sh: a work-Mac switch sat 30+ minutes on one).
# So the build runs ad hoc into a temporary directory and lcs_sign (announced,
# bounded, deferred during a fresh Mac's first switch) signs the result. The
# signature then has the same designated requirement on every build, which is
# what keeps the Screen Recording and Accessibility grants made to
# AgenticScreens.app (AGENTIC_SCREENS_RESPONSIBLE=self, set by the wrapper)
# alive across rebuilds. Without a usable identity nothing is installed: an
# ad-hoc app would lose its grants at every pin move.
#
# Never fatal to a switch. Exit 0: installed or already current. 75: skipped
# for a reason this script printed (no Swift 6 toolchain, no git, signing
# deferred or refused, a session is running, the same build failed before).
# 1: a build or install step failed. Every outcome is also written to
# <state>/last-result as "<epoch><TAB>ok|skipped|failed<TAB><reason>", which
# `pending` reads.
#
# Seams for test/agentic-screens/install.sh (HOME is the other; the LCS_* ones of
# scripts/lib/local-codesign.sh apply): AS_APP_ROOT, AS_BIN_DIR, AS_SHARE_DIR,
# AS_STATE_DIR, AS_PIN_FILE, AS_REPO, SC_AGENTIC_SCREENS_REPO, SC_PATHS_ENV, AS_REMOTE (the URL base the repository is
# fetched from, https://github.com; a test points it at a local bare repository
# with file://), AS_GIT, AS_XCRUN, AS_PGREP, AS_BUILD_TIMEOUT (900 s),
# AS_LATEST_TIMEOUT (15 s, the newest-commit question).
set -uo pipefail

_SCRIPTDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
_LIBDIR="$_SCRIPTDIR/lib"
[ -f "$_LIBDIR/proc.sh" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -f "$_LIBDIR/proc.sh" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/local-codesign.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/checkout-layout.sh"
unset _LIBDIR

APP_ROOT="${AS_APP_ROOT:-/Applications}"
APP="$APP_ROOT/AgenticScreens.app"
BIN_DIR="${AS_BIN_DIR:-$HOME/.local/bin}"
SHARE_DIR="${AS_SHARE_DIR:-$HOME/.local/share/system-config/agentic-screens}"
STATE_DIR="${AS_STATE_DIR:-$HOME/.local/state/system-config/agentic-screens}"
PIN_FILE="${AS_PIN_FILE:-$_SCRIPTDIR/agentic-screens.pin}"
REPO="${AS_REPO:-}"   # resolved below, once skip() exists
REMOTE="${AS_REMOTE:-https://github.com}"
GIT="${AS_GIT:-git}"
XCRUN="${AS_XCRUN:-/usr/bin/xcrun}"
PGREP="${AS_PGREP:-/usr/bin/pgrep}"
STATE="$STATE_DIR/installed"
FAILED="$STATE_DIR/failed"
LOG="$STATE_DIR/last-build.log"
RESULT="$STATE_DIR/last-result"

say() { printf '  %s\n' "$*"; }
result() {
  mkdir -p "$STATE_DIR" 2>/dev/null || return 0
  printf '%s\t%s\t%s\n' "$(/bin/date +%s)" "$1" "$2" >"$RESULT.tmp" && mv -f "$RESULT.tmp" "$RESULT"
}
# skip: the app is left as it is and somebody should know (WARNING puts the
# line in nix-switch's summary, 2026-12-22). skip_by_design: a wait or a
# configuration this script or the flake chose, which must not nag every switch.
skip_by_design() { say "Agentic Screens: $1 -- skipped"; result skipped "$1"; exit 75; }
skip() { say "WARNING: Agentic Screens: $1 -- skipped"; result skipped "$1"; exit 75; }
die()  { say "Agentic Screens: $1"; result failed "$1"; exit 1; }

# The repository (2026-12-13): AS_REPO, else <owner>/agentic-screens, where
# <owner> is the owner part of the repoUrl the checkout's own owner file
# (hosts/owner.nix, beside this script's tree, else SC_SYSTEM_REPO's) declares:
# the tool lives with the repository that declares it. No account is written
# here; with no owner file to read, the build is skipped (75), not guessed.
# Declared wins over derived (2026-12-28): sc.agenticScreens.repo, which Nix
# renders into paths.env. Settings kept as plain files have no repoUrl to
# derive an owner from, so without this such a Mac skipped the build for good.
if [ -z "$REPO" ]; then
  REPO="${SC_AGENTIC_SCREENS_REPO:-}"
  [ -n "$REPO" ] || REPO="$(sed -n "s/^SC_AGENTIC_SCREENS_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
fi
if [ -z "$REPO" ]; then
  _as_root="${SC_SYSTEM_REPO:-}"
  [ -n "$_as_root" ] || _as_root="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _as_url=""
  # A flake of your own declares its owner in its own owner.nix; the one
  # beside this script's tree is then fleet's, not this Mac's (2026-12-26).
  if sc_own_flake "$_as_root"; then
    _as_files=("$_as_root/owner.nix") _as_where=owner.nix
  else
    _as_files=("$_SCRIPTDIR/../hosts/owner.nix" "${_as_root:+$_as_root/hosts/owner.nix}") _as_where=hosts/owner.nix
  fi
  for _as_f in "${_as_files[@]}"; do
    [ -n "$_as_f" ] && [ -f "$_as_f" ] || continue
    _as_url="$(sed -nE 's/^[[:space:]]*repoUrl[[:space:]]*=[[:space:]]*"([^"]*)".*/\1/p' "$_as_f" 2>/dev/null | head -n 1)"
    [ -z "$_as_url" ] || break
  done
  _as_owner="$(printf '%s' "$_as_url" | sed -E 's#/+$##; s#\.git$##' | awk -F'[:/]+' 'NF >= 3 { print $(NF - 1) }')"
  [ -n "$_as_owner" ] || skip_by_design "no repository to build from (set sc.agenticScreens.repo in your settings, or set AS_REPO, or declare repoUrl in $_as_where)"
  REPO="$_as_owner/agentic-screens"
  # Derived, not declared: whoever adopts this configuration has a repoUrl of
  # their own and usually no repository of that name under it (2026-12-20).
  REPO_GUESSED=1
  unset _as_root _as_url _as_f _as_owner _as_files _as_where
fi

work=""
trap '[ -z "$work" ] || rm -rf "$work"' EXIT

# A public fetch must never prompt and never depend on the caller's git
# configuration: a credential helper (the system one is osxkeychain) can raise
# a keychain dialog nobody sees during a switch, and a global url.<base>.insteadOf
# (https rewritten to ssh is common) would send the fetch through a login that
# may not exist on this Mac. So no terminal prompt, no global, XDG or system
# config (GIT_CONFIG_GLOBAL needs git 2.32, 2021), and an empty
# credential.helper as the last word, whatever the environment injects.
# The environment is cleared of the rest that can steer a fetch (review of
# #342, measured with git 2.56): an askpass program, which git runs even with
# terminal prompting off once a server answers 401 (a renamed or private
# repository does), so GIT_ASKPASS is set empty, which also silences
# SSH_ASKPASS and core.askPass; configuration injected through
# GIT_CONFIG_COUNT or GIT_CONFIG_PARAMETERS (an insteadOf there redirected the
# newest-commit question); and a GIT_DIR left by a caller that runs inside a
# repository (the checkout then read that repository). A transfer slower than
# 1000 bytes/s for 60 s is given up on: the clone runs unbounded otherwise.
# With all of that gone nothing known still supplies a credential helper; the
# empty one stays as the last word against a route not thought of here.
# An array, not a function, because bounded_capture execs its command.
export GIT_TERMINAL_PROMPT=0
PGIT=(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS -u SSH_ASKPASS
      GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ASKPASS=
      GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=60
      "$GIT" -c credential.helper=)

pin="$(grep -E '^[0-9a-f]{40}$' "$PIN_FILE" 2>/dev/null | head -n 1)"
[ -n "$pin" ] || die "no 40-hex commit in $PIN_FILE"

# The newest commit of the default branch is what gets built (2026-12-02, the
# owner's rule that everything installed here follows its latest): one bounded
# `git ls-remote` per run. The answer is remembered, so a run that cannot ask
# (offline, git absent, an answer that is not a commit) stays on the newest
# commit it ever saw instead of rebuilding the older pin; the pin file decides
# only on a Mac that has never had an answer. Polled at 0.2 s so a prompt
# answer costs its own time, not a whole second of every switch. The answer is
# the line for HEAD ("<40-hex><TAB>HEAD"); the capture holds stderr too, so
# anything else on it (a warning, another ref) is not read as one. Asked from
# /: inside a repository (nix-switch stays in the caller's directory, often
# this checkout) ls-remote reads that repository's own configuration.
LATEST="$STATE_DIR/latest"
head_sha=""
if command -v "$GIT" >/dev/null 2>&1 && mkdir -p "$STATE_DIR" 2>/dev/null; then
  if bounded_capture "${AS_LATEST_TIMEOUT:-15}" 0.2 "$LATEST.tmp" "${PGIT[@]}" -C / ls-remote "$REMOTE/$REPO" HEAD; then
    head_sha="$(sed -nE 's/^([0-9a-f]{40})[[:space:]]+HEAD$/\1/p' "$LATEST.tmp" 2>/dev/null | head -n 1)"
  fi
  rm -f "$LATEST.tmp"
fi
if [ -n "$head_sha" ]; then
  printf '%s\n' "$head_sha" >"$LATEST"
else
  # Only for an app that is installed: without one the steps below build or
  # skip, and say so themselves.
  if [ -d "$APP" ]; then
    # Under tools-update this joins its one "not updated" line.
    if [ -n "${TU_BEHIND_FILE:-}" ]; then
      echo agentic-screens >>"$TU_BEHIND_FILE"
      say "Agentic Screens: newest commit not asked for (offline?) -- $REPO not checked"
    else
      say "WARNING: Agentic Screens: newest commit not asked for (offline?) -- $REPO not checked"
    fi
  fi
  head_sha="$(grep -E '^[0-9a-f]{40}$' "$LATEST" 2>/dev/null | head -n 1)"
fi
[ -z "$head_sha" ] || pin="$head_sha"

link_bin() {
  mkdir -p "$BIN_DIR" && ln -sfn "$APP/Contents/MacOS/agentic-screens" "$BIN_DIR/agentic-screens"
}

# Already current: the pin is what was installed, the bundle carries exactly
# this identity's requirement, and the shim is in place. An identity that is
# not in the keychain yet is not looked up here (lcs_identity_sha1 never
# creates one); that case falls through to the full path.
ident=""
[ -d "$APP" ] && ident="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [ -n "$ident" ] && [ "$(cat "$STATE" 2>/dev/null)" = "$pin" ] && [ -x "$SHARE_DIR/agent-screen" ] \
   && lcs_sandbox_ok >/dev/null 2>&1; then
  cur_sha1="$(lcs_identity_sha1)"
  if [ -n "$cur_sha1" ] && lcs_signed_with "$APP" "$ident" "$cur_sha1"; then
    link_bin
    say "Agentic Screens ${pin:0:7} already current"
    result ok "installed ${pin:0:7}"
    exit 0
  fi
fi

# A fresh Mac's first switch: bootstrap's second switch builds it once the
# signing keys are usable, so no keychain dialog can hold this one.
lcs_deferred && skip_by_design "signing is deferred to bootstrap's second switch"

# `xcrun --find` answers without the install dialog that running /usr/bin/swift
# on a Mac with no developer tools raises.
swift_bin="$("$XCRUN" --find swift 2>/dev/null)" || skip "no Swift toolchain (install Xcode or the Command Line Tools)"
swift_line="$("$swift_bin" --version 2>&1 | head -n 1)"
swift_major="$(printf '%s' "$swift_line" | sed -nE 's/.*[Ss]wift version ([0-9]+).*/\1/p')"
if [ -z "$swift_major" ] || [ "$swift_major" -lt 6 ]; then
  skip "needs the Swift 6 toolchain (Xcode 16 or later), found: ${swift_line:-none}"
fi

# Replacing the bundle under a running session would leave its helper on the
# old inode with the new one beside it.
if [ -d "$APP" ] && "$PGREP" -f "$APP/Contents/MacOS/agentic-screens _helper" >/dev/null 2>&1; then
  skip_by_design "an agent screen session is running; the next switch after it ends takes the update"
fi

command -v "$GIT" >/dev/null 2>&1 || skip "git is not installed, so the repository cannot be fetched"

# A build that already failed for this commit and toolchain is not repeated on
# every switch: a clone plus a release build is minutes, and the failure is
# deterministic until the pin or the toolchain moves.
fkey="$pin|$swift_line"
if [ "$(cat "$FAILED" 2>/dev/null)" = "$fkey" ]; then
  skip "this commit failed to build under this toolchain before (log: $LOG; delete $FAILED to retry)"
fi

mkdir -p "$STATE_DIR" || die "cannot create $STATE_DIR"
work="$(mktemp -d "${TMPDIR:-/tmp}/agentic-screens.XXXXXX")" || die "no temporary directory"

say "Agentic Screens: building ${pin:0:7} from $REPO"
{ "${PGIT[@]}" clone --quiet "$REMOTE/$REPO" "$work/src" \
    && "${PGIT[@]}" -C "$work/src" checkout --quiet --detach "$pin"; } >"$LOG" 2>&1 \
  || fetch_failed=1
if [ "${fetch_failed:-0}" = 1 ]; then
  # With an app in place a failed fetch (offline, with a newer commit already
  # remembered) is a skip: the installed build keeps working and the next run
  # tries again. Only a Mac with nothing installed reports a failure.
  [ ! -d "$APP" ] || skip "could not fetch $REPO at ${pin:0:7}; the installed app stays (log: $LOG)"
  # A repository nobody named: a failure here would mark every switch of a Mac
  # whose owner has no such repository, for a step they cannot fix by retrying.
  # It is a skip that says what to set; a repository named in AS_REPO still
  # fails, because that one was asked for.
  [ "${REPO_GUESSED:-0}" != 1 ] \
    || skip_by_design "could not fetch $REPO at ${pin:0:7}, a repository derived from this checkout's repoUrl; set AS_REPO to the one that holds Agentic Screens (log: $LOG)"
  die "could not fetch $REPO at ${pin:0:7} (log: $LOG)"
fi
[ "$("${PGIT[@]}" -C "$work/src" rev-parse HEAD 2>/dev/null)" = "$pin" ] || die "the checkout is not at ${pin:0:7}"

# Ad hoc on purpose (see the header): AGENTIC_SCREENS_CODESIGN_IDENTITY is
# unset so lcs_sign below is the only keychain signature.
build_rc=0
(
  cd "$work/src" || exit 1
  unset AGENTIC_SCREENS_CODESIGN_IDENTITY AGENTIC_SCREENS_UNIVERSAL
  swift_dir="$(dirname "$swift_bin")"
  export AGENTIC_SCREENS_DIST="$work/dist" PATH="$swift_dir:$PATH"
  bounded_capture "${AS_BUILD_TIMEOUT:-900}" 2 "$work/build.log" bash scripts/build-app.sh
) || build_rc=$?
cat "$work/build.log" >>"$LOG" 2>/dev/null
if [ "$build_rc" != 0 ] || [ ! -x "$work/dist/AgenticScreens.app/Contents/MacOS/agentic-screens" ]; then
  printf '%s\n' "$fkey" >"$FAILED"
  die "the build failed (rc $build_rc; log: $LOG)"
fi
new="$work/dist/AgenticScreens.app"

ident="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$new/Contents/Info.plist" 2>/dev/null || true)"
[ -n "$ident" ] || die "the built app has no CFBundleIdentifier"
sha1="$(lcs_ensure_identity)"
[ -n "$sha1" ] || skip "no local signing identity (locked keychain?); an ad-hoc app would lose its grants at every pin move, so nothing is installed"
# --options runtime as build-app.sh signs it, so the signature differs from
# the ad-hoc build only in who made it.
lcs_sign "$new" "$ident" "$sha1" --options runtime
sign_rc=$?
case "$sign_rc" in
  0) ;;
  75) skip_by_design "signing is deferred to bootstrap's second switch" ;;
  124) skip "signing waited on a keychain dialog nobody answered; the next switch tries again" ;;
  *) skip "signing with the local identity failed; nothing was installed" ;;
esac

stage="$APP_ROOT/.AgenticScreens.app.new.$$"
old="$APP_ROOT/.AgenticScreens.app.previous.$$"
rm -rf "$stage" "$old"
/usr/bin/ditto "$new" "$stage" || { rm -rf "$stage"; die "could not copy the app into $APP_ROOT"; }
[ ! -d "$APP" ] || mv "$APP" "$old" || { rm -rf "$stage"; die "could not move the old app aside"; }
if ! mv "$stage" "$APP"; then
  [ ! -d "$old" ] || mv "$old" "$APP"
  rm -rf "$stage"
  die "could not move the new app into place"
fi
rm -rf "$old"

mkdir -p "$SHARE_DIR" && cp "$work/src/scripts/agent-screen" "$SHARE_DIR/agent-screen.new" \
  && chmod 755 "$SHARE_DIR/agent-screen.new" && mv -f "$SHARE_DIR/agent-screen.new" "$SHARE_DIR/agent-screen" \
  || die "could not install the agent-screen shim into $SHARE_DIR"
link_bin || die "could not link $BIN_DIR/agentic-screens"
printf '%s\n' "$pin" >"$STATE"
rm -f "$FAILED"
say "Agentic Screens ${pin:0:7} installed in $APP_ROOT; once after the first install: run \`agent-screen selftest\`, and grant AgenticScreens Screen Recording and Accessibility if \`pending\` asks"
result ok "installed ${pin:0:7}"
exit 0
