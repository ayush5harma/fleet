#!/usr/bin/env bash
# Builds the latest stable wBlock tag from its source archive, then installs
# the signed app. Verified 2026-09-22: Safari will not persist a local extension
# without a real Apple code-signing identity, so no unsigned fallback is installed.
#
# Usage: wblock-source-install.sh [--foreground]
# (--background-child is the detached build's own entry point.)
#
# A due build runs in the background (#207): a new tag's compile took 240 s
# inside the 16 Oct switch (162-199 s before), and upstream tagged five times
# from 22 Sep to 15 Oct. The cheap checks (tag, identity, failure memo) stay
# in the caller's time (~1 s); the detached child takes the lock first, then
# builds and installs as --foreground does. Its outcome is reported by the next
# run (a failure exits 1 and is retried) and by `pending` as soon as it fails.
# --foreground builds and installs now (a manual "build it now").

set -uo pipefail

MODE=background
BG_CHILD=0
case "${1:-}" in
  --foreground) MODE=foreground; shift ;;
  --background-child) MODE=foreground; BG_CHILD=1; shift ;;   # internal
  --background) shift ;;
  "") ;;
  *) echo "usage: wblock-source-install.sh [--foreground]" >&2; exit 2 ;;
esac

_SCRIPTDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
_LIBDIR="$_SCRIPTDIR/lib"
[ -f "$_LIBDIR/installers.sh" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -f "$_LIBDIR/installers.sh" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/installers.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
unset _LIBDIR

APP_ROOT="${WBLOCK_APP_ROOT:-/Applications}"
APP="$APP_ROOT/wBlock.app"
STATE_DIR="${WBLOCK_STATE_DIR:-$HOME/.local/state/system-config/wblock-source}"
STATE="$STATE_DIR/installed"
# A build that FAILED, keyed by everything that could make the next attempt
# turn out differently (2026-10-07; see "Do not rebuild a known failure").
FAILED="$STATE_DIR/failed"
# Builds: one at a time, the background one's output, and the outcome
# ("<epoch> <rc> <tag> <commit> <background|foreground>", by the build that
# held the lock; scripts/pending-setup.sh reads it too).
LOCK="$STATE_DIR/build.lock"
BG_LOG="$STATE_DIR/background.log"
RESULT="$STATE_DIR/last-result"
# Seams for test/wblock-source: the absolute paths are the real tools.
SECURITY="${WBLOCK_SECURITY:-/usr/bin/security}"
XCODEBUILD="${WBLOCK_XCODEBUILD:-/usr/bin/xcodebuild}"
TAGS_URL="https://api.github.com/repos/0xCUB3/wBlock/tags?per_page=100"

work=""
LOCK_HELD=0
cleanup() {
  [ -z "$work" ] || rm -rf "$work"
  [ "$LOCK_HELD" = 0 ] || single_flight_release "$LOCK"
}
trap cleanup EXIT
# The background child takes the lock before anything else, and only then
# moves its output to the log: a child that lost a race exits without
# touching the log of the build that won it.
if [ "$BG_CHILD" = 1 ]; then
  mkdir -p "$STATE_DIR" || exit 1
  single_flight_lock "$LOCK" || exit 0
  LOCK_HELD=1
  exec >"$BG_LOG" 2>&1
fi

for cmd in curl jq tar security codesign ditto; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "wBlock source build: missing $cmd" >&2; exit 1; }
done
if [ ! -x "$XCODEBUILD" ] || ! "$XCODEBUILD" -version >/dev/null 2>&1; then
  echo "wBlock source build: full Xcode must be selected with xcode-select" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/wblock-source.XXXXXX") || exit 1

tags_json="$work/tags.json"
if [ -n "${WBLOCK_TAGS_JSON:-}" ]; then
  cp "$WBLOCK_TAGS_JSON" "$tags_json" || exit 1
elif ! curl_retry 120 "$TAGS_URL" -o "$tags_json"; then
  echo "wBlock source build: could not resolve upstream tags" >&2
  exit 1
fi

resolved=$(jq -er '
  [.[] | select(.name | test("^[0-9]+(\\.[0-9]+)*$"))]
  | sort_by(.name | split(".") | map(tonumber))
  | last
  | [.name, .commit.sha]
  | @tsv
' "$tags_json" 2>/dev/null) || {
  echo "wBlock source build: no stable source tag found" >&2
  exit 1
}
IFS=$'\t' read -r tag commit <<<"$resolved"
if [[ ! "$tag" =~ ^[0-9]+(\.[0-9]+)*$ ]] || [[ ! "$commit" =~ ^[0-9a-f]{40}$ ]]; then
  echo "wBlock source build: invalid upstream tag metadata" >&2
  exit 1
fi

r_epoch="" r_rc="" r_tag="" r_commit="" r_how=""
[ -f "$RESULT" ] && read -r r_epoch r_rc r_tag r_commit r_how <"$RESULT"
if [ -d "$APP" ] && [ "$(cat "$STATE" 2>/dev/null)" = "$tag $commit" ] \
   && codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
  # The background build that installed it reported to nobody: say so once.
  if [ "$MODE" = background ] && [ "$r_how" = background ] && [ "$r_rc" = 0 ] && [ "$r_tag $r_commit" = "$tag $commit" ]; then
    echo "wBlock $tag: installed by the background build at $(/bin/date -r "${r_epoch:-0}" '+%Y-%m-%d %H:%M' 2>/dev/null)"
    mv -f "$RESULT" "$RESULT.reported"
  else
    echo "  wBlock $tag already current (source build)"
  fi
  exit 0
fi

# One build at a time, whichever mode started it. A background run holds the
# lock only while it decides, and hands over to its child just before it goes.
mkdir -p "$STATE_DIR" || exit 1
if [ "$LOCK_HELD" = 0 ]; then
  if ! single_flight_lock "$LOCK"; then
    echo "  wBlock $tag is already building (pid ${SFL_PID:-?}; log: $BG_LOG) -- leaving it to finish"
    exit 0
  fi
  LOCK_HELD=1
fi
# A build killed mid-install leaves its staging copies; an app it had moved
# aside goes back first. Safe under the lock: no other build is installing.
for d in "$APP_ROOT"/.wBlock.previous.*; do [ -d "$d" ] && [ ! -e "$APP" ] && mv "$d" "$APP"; done
rm -rf "$APP_ROOT"/.wBlock.app.* "$APP_ROOT"/.wBlock.previous.*
finish() {
  local rc=$? how=foreground
  [ "$BG_CHILD" = 1 ] && how=background
  if [ "$MODE" = foreground ]; then
    printf '%s %s %s %s %s\n' "$(date +%s)" "$rc" "$tag" "$commit" "$how" >"$RESULT.tmp" \
      && mv "$RESULT.tmp" "$RESULT"
  fi
  cleanup
}
trap finish EXIT

# A REVOKED certificate is still listed by `find-identity -v`, annotated
# "(CSSMERR_TP_CERT_REVOKED)", and on the work Mac it sorts first: switch
# after switch picked it, compiled wBlock for 199 s (2026-10-07) and failed
# at the final codesign with CSSMERR_TP_CERT_REVOKED, while a valid
# "iPhone Developer" identity sat on the next line. Claude for Safari's block
# in tools-update.sh already drops CSSMERR_ lines; so does this now.
identities=$("$SECURITY" find-identity -v -p codesigning 2>/dev/null | grep -v 'CSSMERR_' || true)
identity_line=$(printf '%s\n' "$identities" | grep '"Developer ID Application:' | head -1)
[ -n "$identity_line" ] || identity_line=$(printf '%s\n' "$identities" | grep '"Apple Development:' | head -1)
# "iPhone Developer" is the pre-2019 name of the same development certificate
# and signs macOS code (Claude for Safari's build-app.sh proves it on this
# Mac); the personal Mac's only identity has that name, which skipped wBlock (2026-09-26).
[ -n "$identity_line" ] || identity_line=$(printf '%s\n' "$identities" | grep '"iPhone Developer:' | head -1)
identity=$(printf '%s\n' "$identity_line" | sed -nE 's/^[[:space:]]*[0-9]+\) ([0-9A-Fa-f]{40}) .*/\1/p')
# The team is the certificate's OU. The parenthesised suffix of the name is
# only the team for Developer ID certificates; for development certificates it
# is the user id (measured on the personal Mac: the CN suffix and the OU differ).
team=""
if [ -n "$identity" ]; then
  team=$("$SECURITY" find-certificate -a -Z -p 2>/dev/null \
    | awk -v want="$identity" '/^SHA-1 hash:/ {on = ($3 == want)} on' \
    | /usr/bin/openssl x509 -noout -subject 2>/dev/null \
    | sed -nE 's/.*OU *= *([A-Z0-9]{10}).*/\1/p' | head -1)
fi
[ -n "$team" ] || team=$(printf '%s\n' "$identity_line" | sed -nE 's/.*\(([A-Z0-9]{10})\)".*/\1/p')
unset identities identity_line
if [ -z "$identity" ] || [ -z "$team" ]; then
  echo "  WARNING: wBlock source build: no Developer ID Application or Apple Development identity" >&2
  echo "  add the Apple account in Xcode > Settings > Accounts, then run tools-update" >&2
  # 75 (EX_TEMPFAIL): a prerequisite only the owner can supply, not a failed
  # build; tools-update counts it as skipped so a fresh Mac's switch is not
  # reported as failing on every run until the account is added (2026-10-26).
  exit 75
fi

# -- Do not rebuild a known failure (2026-10-07) --------------------------------
# A failed build used to be retried on every switch -- 199 s of xcodebuild to
# reach the same error -- because only success was recorded. The key is the
# source (tag and commit), the toolchain (`xcodebuild -version`), the signing
# identity chosen above and this script itself: a failure is retried as soon
# as ANY of them moves (a new tag, an Xcode update, a new certificate in the
# keychain, a fix to this script), and never while all four are what failed.
# It still exits 1, so tools-update keeps reporting the failure every run;
# only the compile is skipped. Remove the file to force a retry.
#
# TWICE IN A ROW, AND FOR A WEEK AT MOST (review of this branch). Some
# failures are transient under an identical key -- a keychain dialog
# answered "Deny", a Swift package fetch that hit a network blip, a full
# disk -- so one failure only counts; the memo holds after the SAME key has
# failed on two consecutive runs, and lapses 7 days after that second
# failure, so a cause outside the key (an Apple service, a cert renewed in
# place) is retried weekly. File: date, key, consecutive count, epoch.
fail_key="$tag $commit|$("$XCODEBUILD" -version 2>/dev/null | tr '\n' ' ')|$identity|$(shasum -a 256 "${BASH_SOURCE[0]}" 2>/dev/null | cut -c1-16)"
MEMO_TTL="${WBLOCK_FAIL_TTL:-604800}"
fail_count=0
if [ -f "$FAILED" ] && [ "$(sed -n 2p "$FAILED" 2>/dev/null)" = "$fail_key" ]; then
  fail_count="$(sed -n 3p "$FAILED" 2>/dev/null)"
  case "$fail_count" in ''|*[!0-9]*) fail_count=1 ;; esac
  fail_epoch="$(sed -n 4p "$FAILED" 2>/dev/null)"
  case "$fail_epoch" in ''|*[!0-9]*) fail_epoch=0 ;; esac
  if [ "$fail_count" -ge 2 ] && [ $(( $(date +%s) - fail_epoch )) -lt "$MEMO_TTL" ]; then
    # Starts with WARNING: because nix-switch's closing "Warnings" list keeps
    # only lines carrying that word; on 2026-12-11 this line began with
    # spaces and "wBlock", so the run that hit the memo named nothing.
    echo "WARNING: wBlock $tag failed to build twice in a row (last $(sed -n 1p "$FAILED")) with this same Xcode, signing identity and script -- not rebuilding until one of them changes or a week passes; to retry now: rm \"$FAILED\" && tools-update (the last build's log is $STATE_DIR/last-build.log)" >&2
    exit 1
  fi
  [ "$fail_count" -ge 2 ] && fail_count=0   # an expired memo starts counting again
fi
record_failure() {
  mkdir -p "$STATE_DIR" && printf '%s\n%s\n%s\n%s\n' "$(date '+%Y-%m-%d %H:%M')" "$fail_key" \
    "$((fail_count + 1))" "$(date +%s)" >"$FAILED"
}

if [ "$MODE" = background ]; then
  # The previous background build of THIS tag failed or timed out: say so
  # (and exit 1 below, so tools-update reports it) and try again.
  prev_failed=0
  if [ "$r_tag $r_commit" = "$tag $commit" ] && [ "${r_rc:-0}" != 0 ]; then
    echo "  WARNING: the last background build of wBlock $tag failed (exit $r_rc, $(/bin/date -r "${r_epoch:-0}" '+%Y-%m-%d %H:%M' 2>/dev/null); log: $BG_LOG) -- retrying" >&2
    tail -n 5 "$BG_LOG" 2>/dev/null | sed 's/^/    /' >&2
    prev_failed=1
  fi
  echo "  wBlock $tag: building from source in the background (3-4 min; log: $BG_LOG); it installs itself when done and the next run reports the outcome. It signs with a keychain identity: if macOS asks for keychain access (\"codesign wants to sign using key\"), enter the login password and choose Always Allow"
  single_flight_release "$LOCK"; LOCK_HELD=0
  # A session of its own, stdio off the caller's pipe, niced: it competes with
  # the rest of the switch for CPU and must outlive it, and it runs upstream's
  # Xcode build phases, which must not inherit the switch's terminal and with
  # it sudo's tty ticket from the root block (review round 2, L3). setpgrp
  # only when setsid cannot (the caller made it a group leader already).
  /usr/bin/perl -e 'use POSIX (); POSIX::setsid() // setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127' \
    nice -n 10 bash "${BASH_SOURCE[0]}" --background-child </dev/null >/dev/null 2>&1 &
  child=$!
  # The hand-off: wait (10 s at most) until the lock names the child, which
  # takes it first thing, or the child is gone.
  n=0
  while [ "$n" -lt 100 ] && kill -0 "$child" 2>/dev/null \
        && [ "$(readlink "$LOCK" 2>/dev/null)" != "$child" ]; do
    sleep 0.1; n=$((n + 1))
  done
  exit "$prev_failed"
fi

archive="$work/source.tar.gz"
archive_url="https://github.com/0xCUB3/wBlock/archive/$commit.tar.gz"
if ! curl_retry 900 "$archive_url" -o "$archive"; then
  echo "wBlock source build: source download failed for $tag" >&2
  exit 1
fi
mkdir "$work/src" || exit 1
if ! tar -xzf "$archive" -C "$work/src"; then
  echo "wBlock source build: source archive did not extract" >&2
  exit 1
fi
src=""
for candidate in "$work"/src/*; do
  if [ -d "$candidate" ]; then
    src="$candidate"
    break
  fi
done
[ -n "$src" ] && [ -x "$src/scripts/build-dmg.sh" ] || {
  echo "wBlock source build: upstream build script is missing" >&2
  exit 1
}

# -- Upstream's Rust engine, built first (2026-12-11) ---------------------------
# wBlock 4.0.0 links a local binary Swift package, Packages/wblock-engine's
# build/WBE.xcframework, which is NOT in the source archive: upstream CI runs
# the wbe-xcframework composite action (Packages/wblock-engine/scripts/
# build-xcframework.sh) before scripts/build-dmg.sh, and build-dmg.sh does not
# call it. Without it xcodebuild stopped at "Could not resolve package
# dependencies: local binary target 'WBE' ... does not contain a binary
# artifact" after about a minute, twice, and the failure memo then held the
# build off for a week (the work Mac, 2026-12-10 and 11). A tree without that
# script (wBlock 3.x) skips all of this, exactly as before.
#
# build-dmg.sh builds only the macOS scheme, so the macOS slice is enough
# (WBE_SLICES, read from upstream's script on 2026-12-11; the default is all
# three slices, two of them iOS-only). WBLOCK_ENGINE_SLICES overrides it.
#
# The script reaches rustup, and if rustup is missing it pipes
# https://sh.rustup.rs into a shell. This repo never runs downloaded code
# unchecked (tools-update.sh, Claude Code block), so rustup is found first:
# the owner's own, else the one the flake declares (SC_RUSTUP, a nixpkgs
# build). With neither, one WARNING line names it and no xcodebuild is
# started on a tree that cannot build; the line points at the toggle and at
# rustup's own site, never at a command that pipes an installer into a shell.
# Not memoised: installing rustup is the fix, and the next run must try
# again. WBLOCK_RUSTUP, when set (even empty = none), is the only rustup
# considered: a test seam. Measured 2026-12-11 with the nixpkgs rustup 1.29.3
# and WBE_SLICES=macos: wBlock 4.0.0 built and installed, and rustup fetched
# toolchain 1.98 into ~/.rustup on that first run.
engine_dir="$src/Packages/wblock-engine"
engine_script="$engine_dir/scripts/build-xcframework.sh"
if [ -f "$engine_script" ] && [ ! -f "$engine_dir/build/WBE.xcframework/Info.plist" ]; then
  if [ -n "${WBLOCK_RUSTUP+set}" ]; then
    rustup_bin="$WBLOCK_RUSTUP"
  else
    rustup_bin="$(command -v rustup 2>/dev/null || true)"
    [ -n "$rustup_bin" ] || { [ -x "$HOME/.cargo/bin/rustup" ] && rustup_bin="$HOME/.cargo/bin/rustup"; }
    # Last, the one the flake renders for this build (SC_RUSTUP, paths.env,
    # when sc.features.wblock is on). Read in a subshell: nothing else here
    # wants paths.env's other names.
    # shellcheck disable=SC1090
    [ -n "$rustup_bin" ] || rustup_bin="$( . "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null; printf '%s' "${SC_RUSTUP:-}")"
  fi
  if [ -z "$rustup_bin" ] || [ ! -x "$rustup_bin" ]; then
    echo "WARNING: wBlock $tag needs rustup to build its Rust engine and none is on PATH, in ~/.cargo/bin or declared by the flake -- turn on sc.features.wblock and switch (the switch renders SC_RUSTUP, a nixpkgs rustup, into paths.env), or install rustup yourself (https://rustup.rs), then run tools-update again" >&2
    exit 1
  fi
  engine_log="$STATE_DIR/last-engine-build.log"
  echo "  building wBlock's Rust engine with $rustup_bin (macOS slice; the first run downloads a Rust toolchain into ~/.rustup, later runs reuse it; log: $engine_log)"
  engine_rc=0
  bounded_capture "${WBLOCK_ENGINE_TIMEOUT:-1800}" 2 "$engine_log" \
    env PATH="$(dirname "$rustup_bin"):$PATH" WBE_SLICES="${WBLOCK_ENGINE_SLICES:-macos}" \
    bash "$engine_script" || engine_rc=$?
  if [ "$engine_rc" -eq 124 ]; then
    echo "WARNING: wBlock's Rust engine build ran past ${WBLOCK_ENGINE_TIMEOUT:-1800} s (a slow download?) -- stopped; the next run tries again (log: $engine_log)" >&2
    exit 1
  elif [ "$engine_rc" -ne 0 ] || [ ! -f "$engine_dir/build/WBE.xcframework/Info.plist" ]; then
    tail -n 40 "$engine_log" >&2
    echo "wBlock source build: the Rust engine build failed (exit $engine_rc; full log: $engine_log)" >&2
    record_failure
    exit 1
  fi
fi

# ANNOUNCED AND BOUNDED (2026-10-07). The build signs with a login-keychain
# identity, which can raise macOS's "codesign wants to sign using key ... in
# your keychain" dialog -- possibly behind other windows, and a switch on the
# work Mac waited 30+ minutes on exactly that dialog in a local re-sign of an
# app bundle the same day. So the line below says what to do before the build starts, and
# the build is bounded (WBLOCK_BUILD_TIMEOUT, 1800 s; a real build took
# 162-199 s): a dialog nobody answers stops wBlock for this run, not the
# switch. A timeout is NOT memoised as a failure -- answering the dialog
# next time is the fix. The build's own output (thousands of xcodebuild
# lines that used to flood the switch's log) goes to
# $STATE_DIR/last-build.log; its last 40 lines are printed on a failure.
echo "  building wBlock $tag from source -- it signs with a keychain identity: if macOS asks for keychain access (\"codesign wants to sign using key\"), enter the login password and choose Always Allow"
mkdir -p "$STATE_DIR" || exit 1
build_log="$STATE_DIR/last-build.log"
build_rc=0
bounded_capture "${WBLOCK_BUILD_TIMEOUT:-1800}" 2 "$build_log" \
  env TEAM_ID="$team" SIGNING_IDENTITY="$identity" VERSION="$tag" \
  bash "$src/scripts/build-dmg.sh" || build_rc=$?
if [ "$build_rc" -eq 124 ]; then
  echo "  WARNING: the wBlock build ran past ${WBLOCK_BUILD_TIMEOUT:-1800} s, most likely waiting on an unanswered keychain dialog (it may be behind other windows) -- stopped; the next run tries again (log: $build_log)" >&2
  exit 1
elif [ "$build_rc" -ne 0 ]; then
  tail -n 40 "$build_log" >&2
  echo "wBlock source build: upstream build failed (full log: $build_log)" >&2
  record_failure
  exit 1
fi
built="$src/build/homebrew/DerivedData/Build/Products/Release/wBlock.app"
if [ ! -d "$built" ] || ! codesign --verify --deep --strict "$built" >/dev/null 2>&1; then
  echo "wBlock source build: signed app verification failed" >&2
  record_failure
  exit 1
fi
built_team=$(codesign -dvv "$built" 2>&1 | sed -n 's/^TeamIdentifier=//p' | head -1)
if [ "$built_team" != "$team" ]; then
  echo "wBlock source build: signed app has the wrong team" >&2
  record_failure
  exit 1
fi

stage="$APP_ROOT/.wBlock.app.$$"
previous="$APP_ROOT/.wBlock.previous.$$"
rm -rf "$stage" "$previous"
if ! ditto "$built" "$stage" || ! codesign --verify --deep --strict "$stage" >/dev/null 2>&1; then
  rm -rf "$stage"
  echo "wBlock source build: could not stage the verified app" >&2
  exit 1
fi
if [ -e "$APP" ] && ! mv "$APP" "$previous"; then
  rm -rf "$stage"
  echo "wBlock source build: could not move the previous app aside" >&2
  exit 1
fi
if ! mv "$stage" "$APP"; then
  [ -e "$previous" ] && mv "$previous" "$APP"
  echo "wBlock source build: could not install the app" >&2
  exit 1
fi
rm -rf "$previous"
mkdir -p "$STATE_DIR" || exit 1
printf '%s %s\n' "$tag" "$commit" >"$STATE.tmp" && mv "$STATE.tmp" "$STATE"
rm -f "$FAILED"
echo "  installed wBlock $tag from source -> $APP"
