#!/usr/bin/env bash
# claude-tcc — keep Claude Code's macOS privacy grants attached to an identity
# that SURVIVES Claude Code updates.
#
# THE PROBLEM: TCC keys a bare (non-bundled) executable by its resolved path
# (access.client_type = 1), and the native installer repoints
# ~/.local/bin/claude at a new ~/.local/share/claude/versions/<x.y.z> on every
# update, so a grant made to one version is dead the moment the next lands.
#
# THE FIX: Anthropic already ships ~/.local/share/claude/ClaudeCode.app, whose
# Contents/MacOS/claude is a hardlink to the current version and whose bundle
# id (com.anthropic.claude-code, Team Q6L2SF6YDW, no cdhash in the stored
# requirement) is honoured by every version Anthropic signs.
#
# WHY THE FLAKE HAS TO DO THIS. Claude Code re-execs itself through the bundle
# (macDisclaimResponsibility:true, so it stops inheriting the terminal's
# identity) but ONLY on the `--bg-pty-host` code path. Recovered from the
# 2.1.263 binary:
#
#   async function ne(){ …only under versions/…; hardlink(process.execPath,
#                        ClaudeCode.app/Contents/MacOS/claude); return that }
#   async function z(){ let r = await ne() ?? process.execPath;      // fallback!
#                       process.execve(r, …, {macDisclaimResponsibility:true}) }
#   async function He(r){ … if (!hasBgSpare) await z(); … }          // --bg-pty-host
#
# Three consequences (measured evidence is in the rule above):
#   - `claude --bg` (what claude-task dispatches) already re-execs through the
#     bundle.
#   - An INTERACTIVE session never calls z() — it runs under a terminal and
#     inherits the TERMINAL's grants (Terminal.app, com.apple.Terminal), so it was left alone until 2026-09-20. It is
#     not any more: inheriting a grant is not the same as never being recorded,
#     and every interactive launch still ran a binary whose path carries a
#     version number. That is what put rows literally named "2.1.261" and
#     "2.1.273" in the Full Disk Access pane. claude-launch execs
#     `claude-tcc path --refresh` on every path it takes, and so does every
#     other script here that starts a Claude Code process -- claude-team,
#     claude-resume-compact, archive-conversation and mcp-auth-warm, plus
#     claude-task's `-l` listing, all
#     through `sc_claude_bin` in scripts/lib/claude-bin.sh. No process this
#     fleet starts has a version number in its path. The one call that does
#     not name the bundle is claude-task's own `--bg` dispatch, and it does
#     not need to: Claude Code re-execs THAT path through the bundle itself,
#     which is the `ne()`/`z()` pair at the top of this header.
#   - A HEADLESS session (launchd, no terminal ancestor) is its own responsible
#     process and, being a bare executable, gets recorded BY PATH on every
#     update — that is what `claude-tcc path` fixes.
#   - A session INSIDE TMUX inherits nothing from the terminal (2026-12-10).
#     A tmux server is its own responsible process whoever started it, so in
#     a pane the privacy daemon attributed every access to the tmux binary in
#     the Nix store: not the terminal's grants, not this bundle's, and a row
#     keyed to a path the next rebuild replaces. Inside tmux the launchers
#     therefore start the bundle through `disclaim-exec`
#     (helpers/disclaim-exec.c; `sc_claude_disclaim` in
#     scripts/lib/claude-bin.sh has the measurement), which makes it its own
#     responsible process, so this bundle id is the identity of every session
#     in a pane as well as of every headless one. A session in a plain window
#     still inherits the terminal's grants. `status` and `grant` say whether
#     this Mac's launchers do that.
#
# The same disease reaches the MCP servers: /nix/store/…/node and …/bash also
# carry (denied) path-keyed FDA rows, keyed on a store hash that changes on
# every nixpkgs bump. They inherit the session's responsible process, so
# fixing the parent fixes them.
#
# A row already written this way CANNOT be removed from here. Measured
# 2026-09-20 as the user, against a row the pane was showing:
#   $ tccutil reset SystemPolicyAllFiles ~/.local/share/claude/versions/2.1.261
#   tccutil: No such bundle identifier "…/2.1.261": The operation couldn't be
#   completed. (OSStatus error -10814.)
# `tccutil reset SERVICE [BUNDLE_ID]` resolves its argument through
# LaunchServices, and a path-keyed row has no bundle id; the row was still
# there afterwards. SIP blocks writing TCC.db even as root. So `prune` reports
# and opens the pane, and the "-" button is the only removal.
#
# Subcommands:
#   refresh   re-hardlink the bundle to the current version (idempotent, offline)
#   path      print the executable a launch should exec (--refresh: relink first)
#   status    report the grants, read from the world-readable system TCC.db
#   prune     list the path-keyed rows and say how a human removes them
#   grant     open the macOS 27 panes that still need a human click
#   auth      one client's auth_value for one service (read-only)
#
# NOTE: no supported way exists to grant TCC without a click on a non-MDM Mac.
# SIP blocks writes to TCC.db even as root, and a PPPC profile needs a
# user-approved MDM enrolment. This script removes the REPEAT clicks, not the
# first one.

set -uo pipefail

BUNDLE_ID="com.anthropic.claude-code"
TEAM_ID="Q6L2SF6YDW"
# The terminal: what a session in a plain window inherits, and everything
# typed by hand there.
TERMINAL_ID="com.apple.Terminal"
CLAUDE_ROOT="${CLAUDE_TCC_ROOT:-$HOME/.local/share/claude}"
APP="$CLAUDE_ROOT/ClaudeCode.app"
APP_EXE="$APP/Contents/MacOS/claude"
# The system database is -rw-r--r-- root:wheel, so `status` needs NO Full Disk
# Access. Since macOS 27 ("Golden Gate") the per-user database has moved out of
# ~/Library/Application Support/com.apple.TCC into a SIP-protected container
# (/private/var/containers/Data/ProtectedSystem/…, "Operation not permitted"
# even WITH FDA), so only these six services can be read back at all.
# CLAUDE_TCC_DB is a read-only test seam, the counterpart of CLAUDE_TCC_ROOT:
# test/claude-tcc points it at a fixture database so the suite can prove what
# `status` and `prune` say without reading this Mac's real privacy state.
SYS_TCC="${CLAUDE_TCC_DB:-/Library/Application Support/com.apple.TCC/TCC.db}"
SQLITE="$(command -v sqlite3 2>/dev/null || echo /usr/bin/sqlite3)"

# QUIET silences the progress lines, never a warning: `path --refresh` runs
# the refresh inside a command substitution, where stdout must carry the path
# and nothing else, and it runs at every interactive launch, where "bundle
# already links 2.1.278" is noise. Anything actionable still goes to stderr.
QUIET=0
say()  { [ "$QUIET" -eq 1 ] || printf '%s\n' "$*"; }
warn() { printf 'claude-tcc: %s\n' "$*" >&2; }

# Follow a symlink chain by hand. BSD readlink only grew -f in macOS 12.3 and
# this runs with an activation PATH that may or may not put Nix coreutils in
# front, so neither implementation can be assumed.
resolve_claude() {
  local p n=0 t
  p="$(command -v claude 2>/dev/null)" || return 1
  [ -n "$p" ] || return 1
  while [ -L "$p" ] && [ "$n" -lt 16 ]; do
    t="$(readlink "$p")"
    case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
    n=$((n + 1))
  done
  printf '%s\n' "$p"
}

# The bundle is genuine when its DESIGNATED REQUIREMENT names Anthropic's team.
# Deliberately not `codesign -v`: Anthropic signs the bare Mach-O and only then
# places it in a bundle, so bundle verification reports "code has no resources
# but signature indicates they must be present" on a perfectly good copy
# (measured 2026-09-07). The requirement is the thing TCC actually evaluates,
# and reading it costs 0.03 s.
bundle_is_anthropic() {
  [ -x "$APP_EXE" ] || return 1
  codesign -d -r- "$APP" 2>/dev/null | grep -q "$TEAM_ID"
}

# Per-launch verdicts, keyed so that an update (a new inode), a rewritten
# Info.plist (a new digest) or a macOS update (a new build) makes them stale by
# name. md5 detects change, it vouches for nothing: 3.5 ms against shasum's
# 14 ms (a Perl script), measured 2026-11-05. Writes are rename-into-place, so
# a launcher reading at the same moment (`dash` opens three panes at once)
# sees the old verdict or the new one, never an empty file.
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/system-config/claude-tcc"
plist_sig() { /sbin/md5 -q "$APP/Contents/Info.plist" 2>/dev/null; }
cache_put() {   # cache_put <file> <line>
  (umask 077 && mkdir -p "$CACHE_DIR" && printf '%s\n' "$2" >"$1.tmp.$$" \
    && mv -f "$1.tmp.$$" "$1") 2>/dev/null || rm -f "$1.tmp.$$" 2>/dev/null || true
}
# One build is current at a time and Claude Code ships about daily, so entries
# for any other inode are dead weight.
cache_prune() {   # cache_prune <kind> <inode>
  local f
  for f in "$CACHE_DIR/$1".*; do
    [ -e "$f" ] || continue
    case "$f" in "$CACHE_DIR/$1.$2."*) ;; *) rm -f "$f" 2>/dev/null ;; esac
  done
}

# A designated requirement proves the binary belongs to Anthropic, but not that
# macOS will execute it through this reconstructed bundle. Measured on the personal Mac,
# macOS 27.2, 2026-11-05: Claude Code 2.1.318 exited SIGKILL (137) from the
# bundle path within ~50 ms, while the same inode ran from versions/, and both
# `claude` and `claude-extended` failed to start. So `--version` is run from the
# bundle (15 ms) and the caller falls back to the raw binary on a "no".
#
# The trigger is not known, so no verdict is trusted for long: "yes" for a
# day, "no" (a kill, any failure, a hang) for an hour, and a macOS update
# re-probes at once. The probe has its own bound, well inside the
# SC_CLAUDE_BIN_TIMEOUT that sc_claude_bin puts around this whole script: with
# equal bounds the outer one always fires first, and a hanging probe would
# cost every launch the full outer bound. It stays in its parent's process
# group (no setpgrp) so that the outer bound's group kill still reaches it.
# LAUNCH_RC carries the last verdict's exit code for the warnings below.
LAUNCH_RC=""
bundle_launch_ok() {
  local inode sig os cache verdict="" stamp="" rc="" now pid n=0 limit_ms outer_ms
  inode="$(ino "$APP_EXE")"
  sig="$(plist_sig)"
  [ -n "$inode" ] && [ -n "$sig" ] || return 1
  os="$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null)"
  cache="$CACHE_DIR/bundle-launchable.$inode.$sig.${os:-unknown}"
  now="${EPOCHSECONDS:-$(/bin/date +%s)}"
  if [ -r "$cache" ]; then
    read -r verdict stamp rc <"$cache" || true
    case "$stamp" in ''|*[!0-9]*) stamp=0 ;; esac
    LAUNCH_RC="$rc"
    [ "$verdict" = yes ] && [ $(( now - stamp )) -lt 86400 ] && return 0
    [ "$verdict" = no ] && [ $(( now - stamp )) -lt 3600 ] && return 1
  fi

  # Numbers only reach $(( )): under `set -u` a word there is an unset name.
  limit_ms="${CLAUDE_TCC_PROBE_TIMEOUT_MS:-2000}"
  case "$limit_ms" in ''|*[!0-9]*) limit_ms=2000 ;; esac
  outer_ms="${SC_CLAUDE_BIN_TIMEOUT:-10}"
  case "$outer_ms" in ''|*[!0-9]*) outer_ms=10 ;; esac
  outer_ms=$(( outer_ms * 500 ))
  [ "$limit_ms" -gt "$outer_ms" ] && limit_ms="$outer_ms"
  "$APP_EXE" --version </dev/null >/dev/null 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [ "$n" -lt $(( limit_ms / 10 )) ]; do
    sleep 0.01
    n=$((n + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    rc=timeout
  else
    # 2>/dev/null: a child killed by a signal makes bash report "Killed: 9"
    # on stderr at this wait, and a direct caller would see it.
    wait "$pid" 2>/dev/null
    rc=$?
  fi
  if [ "$rc" = 0 ]; then verdict=yes; else verdict=no; fi
  LAUNCH_RC="$rc"
  # Another launcher's sync, or Claude Code's own `claude --bg`, may have
  # replaced Info.plist while the probe ran; a verdict filed under the old
  # digest would describe a plist that is no longer there.
  if [ "$(plist_sig)" = "$sig" ]; then
    cache_prune bundle-launchable "$inode"
    cache_put "$cache" "$verdict $now $rc"
  fi
  [ "$verdict" = yes ]
}

bundle_is_launchable() { bundle_is_anthropic && bundle_launch_ok; }

# The launcher drops stderr, so this reaches a human only through a direct
# call (`claude-tcc path`, the claude-headless alias); `status` shows the same
# verdict.
warn_unlaunchable() {   # warn_unlaunchable <binary used instead>
  warn "the bundle did not start (probe: ${LAUNCH_RC:-unknown}); running $1 by path."
  warn "TCC records this run by path until the bundle starts again; details: claude-tcc status"
}

# /usr/bin/otool is an xcrun shim: on a Mac with no developer directory it
# offers to install the Command Line Tools instead of running, and refresh runs
# at every launch. xcode-select -p answers without prompting.
have_otool() {
  local p
  p="$(command -v otool 2>/dev/null)" || return 1
  [ "$p" != /usr/bin/otool ] && return 0
  xcode-select -p >/dev/null 2>&1
}

# /usr/bin/stat explicitly: Nix coreutils shadow BSD stat on this PATH and take
# different flags.
ino() { /usr/bin/stat -f %i "$1" 2>/dev/null; }

# Info.plist is the binary's own sealed __info_plist section, byte for byte,
# whenever the binary carries one. That is what Claude Code itself writes: in
# 2.1.318 the `ne()` quoted in the header walks the Mach-O load commands for
# __info_plist and writes that section as Info.plist, so the two writers agree
# and cannot flip-flop. The signature binds the section's hash, so any other
# plist makes `codesign --verify` report "invalid Info.plist (plist or signature
# have been modified)". That was the bundle's state on 2026-11-05 when 2.1.318
# was SIGKILLed from it (see bundle_launch_ok). A scratch bundle with the same
# mismatch ran normally afterwards, so this is the correlate rather than a
# proven trigger, and the launch probe remains the guard. The embedded plist
# supersedes the copy cmd_refresh froze on 2026-09-07 either way.
#
# The section is validated before it replaces anything, so an otool format
# change cannot install garbage. A full check costs ~30 ms (otool 12.5, dd 5,
# plutil 5, cmp 3, xcode-select 4.5; measured 2026-11-05), so a settled answer
# is remembered per binary inode and plist digest, and the steady state is one
# md5. Only a definitive answer is remembered: no otool, an otool that failed,
# or a section that could not be read retries at the next launch.
sync_info_plist() {   # sync_info_plist <binary>
  local bin="$1" plist="$APP/Contents/Info.plist" tmp="$APP/Contents/Info.plist.tmp.$$"
  local offset="" size="" settled=0 sig inode load
  inode="$(ino "$bin")"
  [ -n "$inode" ] || return 0
  sig="$(plist_sig)"
  [ -n "$sig" ] && [ -e "$CACHE_DIR/plist-synced.$inode.$sig" ] && return 0
  have_otool || return 0
  load="$(otool -l "$bin" 2>/dev/null)" || return 0
  read -r offset size < <(printf '%s\n' "$load" | awk '
    /sectname __info_plist/ { in_sec=1 }
    in_sec && /size/ && !s { s=$2 }
    in_sec && /offset/ && !o { o=$2 }
    in_sec && s && o { print o, s; exit }
  ')
  # Numbers only reach $(( )): under `set -u` a word there is an unset name.
  if [ -z "$offset$size" ]; then
    settled=1
  elif [[ "$offset" =~ ^[0-9]+$ && "$size" =~ ^0x[0-9a-fA-F]+$ ]] && [ "$(( size ))" -gt 0 ] \
    && dd if="$bin" bs=1 skip="$offset" count="$(( size ))" of="$tmp" 2>/dev/null \
    && plutil -lint -s "$tmp" >/dev/null 2>&1; then
    if [ -f "$plist" ] && cmp -s "$tmp" "$plist"; then
      settled=1
    elif mv -f "$tmp" "$plist"; then
      settled=1
      say "claude-tcc: extracted Info.plist from $(basename "$bin")"
    fi
  fi
  rm -f "$tmp"
  sig="$(plist_sig)"
  [ "$settled" -eq 1 ] && [ -n "$sig" ] || return 0
  cache_prune plist-synced "$inode"
  cache_put "$CACHE_DIR/plist-synced.$inode.$sig" settled
}

# Set by cmd_refresh when it leaves behind a bundle it has just verified, so
# `path --refresh` can print that bundle without paying `codesign -d -r-` a
# second time (28 ms of the 52 ms a refresh costs, measured 2026-09-20). It is
# never assumed: an early return, a link failure or a requirement that does not
# name the team all leave it 0, and the path then falls through to the checks
# below. That matters for the one case where the bundle exists but is WRONG --
# an install that moved from the native tree to npm or Nix leaves a bundle
# hardlinked to a version that is no longer the one `claude` resolves to.
REFRESH_VERIFIED=0

# sweep_stale_tmp <path>...: remove <path>.tmp.<pid> for every given path whose
# pid is not a live process other than this one. A suffix that is not all
# digits is not ours and is left alone.
sweep_stale_tmp() {
  local base f pid
  for base in "$@"; do
    for f in "$base".tmp.*; do
      [ -e "$f" ] || [ -L "$f" ] || continue
      pid="${f##*.tmp.}"
      case "$pid" in ''|*[!0-9]*) continue ;; esac
      if [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then continue; fi
      rm -f "$f" 2>/dev/null || true
    done
  done
}

cmd_refresh() {
  local bin
  # A SIGTERM landing between the `ln` and the `mv -f` below leaves a
  # `Contents/MacOS/claude.tmp.<pid>` hardlink inside the bundle, and the
  # bound in scripts/lib/claude-bin.sh can deliver exactly that (PR #64
  # review). Nothing else would ever remove one, and each is a second name for
  # a ~199 MB inode, so every refresh sweeps them first.
  #
  # ONLY THE DEAD ONES (2026-12-13, review). Two refreshes race routinely (see
  # the link-then-rename comment below), and a sweep of every `claude.tmp.*`
  # let process B delete the link process A had just made, between A's `ln` and
  # `mv`: A then returned 1, the very race the rename was meant to close. A
  # name is swept when its pid suffix is not a live process; this process's
  # own is always swept, it is a stale leftover of an earlier run that got the
  # same pid.
  sweep_stale_tmp "$APP_EXE" "$APP/Contents/Info.plist"

  bin="$(resolve_claude)" || { warn "claude is not on PATH — nothing to link"; return 0; }

  # Only the native installer lays out versions/<x.y.z>. An npm or Nix install
  # has no such tree and no bundle to maintain; that is not an error.
  case "$bin" in
    "$CLAUDE_ROOT"/versions/*) ;;
    *) say "claude-tcc: $bin is not a native versions/ install — no bundle to refresh"; return 0 ;;
  esac

  mkdir -p "$APP/Contents/MacOS" || { warn "cannot create $APP"; return 1; }

  sync_info_plist "$bin"
  # No embedded section (or an unreadable one): the frozen copy, only when
  # there is no plist at all, since without one the bundle is just a directory.
  if [ ! -f "$APP/Contents/Info.plist" ]; then
    cat >"$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.anthropic.claude-code</string><key>CFBundleName</key><string>Claude Code</string><key>CFBundleDisplayName</key><string>Claude Code</string><key>CFBundleExecutable</key><string>claude</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/><key>NSMicrophoneUsageDescription</key><string>Claude Code uses the microphone for voice dictation.</string><key>NSAppleEventsUsageDescription</key><string>Claude Code needs to send Apple Events to open URLs and control applications you authorize.</string><key>NSLocalNetworkUsageDescription</key><string>Claude Code connects to servers and devices on your local network when commands you run need to reach them.</string></dict></plist>
PLIST
    say "claude-tcc: wrote $APP/Contents/Info.plist"
  fi

  # Hardlink, not copy: the binary is ~199 MB and a hardlink keeps exactly one
  # copy on disk while giving TCC a path inside a bundle. Same volume by
  # construction (both live under $CLAUDE_ROOT). Unlinking a file another
  # process has open is safe on macOS, so this never disturbs a running session.
  #
  # LINK-THEN-RENAME, never `rm` then `ln` (2026-09-20, PR review). Since
  # claude-launch runs this at EVERY launch, two of them race routinely --
  # `dash` opens three panes at once and `claude-task` fans out -- and the
  # unlink-first shape has two failure windows, both of which land on the
  # thing this script exists to protect. Between the `rm` and the `ln` the
  # bundle executable does not exist, so another launcher's `exec` of it dies
  # ENOENT; and the loser of a race to create it fails with EEXIST, returns 1,
  # and `path --refresh` then hands back the VERSION-NAMED binary -- silently,
  # because the launcher drops stderr, which is exactly the row this whole
  # change removes. A same-directory rename is atomic: the path is never
  # absent, and the loser replaces the winner's link with an identical inode.
  local want have tmp
  want="$(ino "$bin")"
  have="$(ino "$APP_EXE")"
  if [ -n "$want" ] && [ "$want" = "${have:-}" ]; then
    say "claude-tcc: bundle already links $(basename "$bin")"
  else
    tmp="$APP_EXE.tmp.$$"
    rm -f "$tmp"
    if ln "$bin" "$tmp" 2>/dev/null && mv -f "$tmp" "$APP_EXE" 2>/dev/null; then
      say "claude-tcc: bundle relinked to $(basename "$bin")"
    else
      rm -f "$tmp"
      warn "could not hardlink $bin -> $APP_EXE"
      return 1
    fi
  fi

  if bundle_is_anthropic; then
    REFRESH_VERIFIED=1
    say "claude-tcc: $BUNDLE_ID verified (Team $TEAM_ID) — grants survive updates"
    return 0
  fi
  warn "the bundle's designated requirement does NOT name Team $TEAM_ID."
  warn "TCC grants made to it would not be honoured; refusing to vouch for it."
  warn "inspect with: codesign -d -r- '$APP'"
  return 1
}

cmd_path() {
  # Every diagnostic goes to stderr: callers use this in a command
  # substitution, so stdout must carry the path and nothing else.
  #
  # --refresh relinks the bundle first, in THIS process. Every launcher needs
  # both halves -- a bundle that still points at the version the updater
  # replaced would silently keep the session on an older build -- and doing
  # them in one process rather than two costs one `codesign -d -r-` instead of
  # two: 50 ms against 91 ms, measured 2026-09-20 over ten runs each
  # (refresh 52 ms, path 39 ms, the codesign inside each 28 ms).
  local bin unlaunchable=0
  if [ "${1:-}" = "--refresh" ]; then
    QUIET=1
    cmd_refresh || true
    QUIET=0
    if [ "$REFRESH_VERIFIED" -eq 1 ]; then
      bundle_launch_ok && { printf '%s\n' "$APP_EXE"; return 0; }
      unlaunchable=1
    fi
    # The refresh did NOT leave a verified bundle linked to the binary `claude`
    # resolves to right now -- an npm or Nix install with no versions/ tree, a
    # `claude` shadowed earlier on PATH, a signature that does not name the
    # team. Printing the bundle here would run a DIFFERENT Claude Code than
    # the one on PATH, silently, which is worse than a path-keyed TCC row. So
    # --refresh answers with what PATH resolves to, and only with the bundle
    # when the refresh itself proved the two are the same file.
    #
    # The ONE deliberate exception is no `claude` on PATH at all, which is
    # what a failed resolve here means: there is then no other Claude Code for
    # the bundle to disagree with, and falling through to the bundle check
    # below rescues a launch that would otherwise have nothing to exec.
    if bin="$(resolve_claude)"; then
      [ "$unlaunchable" -eq 1 ] && warn_unlaunchable "$bin"
      printf '%s\n' "$bin"
      return 0
    fi
  fi
  if bundle_is_anthropic; then
    bundle_launch_ok && { printf '%s\n' "$APP_EXE"; return 0; }
    # A bundle that macOS will not start is no rescue, even with nothing on
    # PATH: the exec would die exactly as it did on 2026-11-05.
    bin="$(resolve_claude)" || { warn "claude not found on PATH, and the bundle did not start"; return 1; }
    warn_unlaunchable "$bin"
    printf '%s\n' "$bin"
    return 0
  fi
  bin="$(resolve_claude)" || { warn "claude not found on PATH"; return 1; }
  warn "no verified $BUNDLE_ID bundle — falling back to $bin."
  warn "TCC will record this run by PATH, and the grant dies on the next update."
  warn "fix with: claude-tcc refresh"
  printf '%s\n' "$bin"
}

# The pane name for the running macOS comes from scripts/lib/privacy-pane.sh,
# beside this script; without it the hint names both panes rather than guess.
_pp="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/privacy-pane.sh"
if [ -r "$_pp" ]; then
  # shellcheck source=lib/privacy-pane.sh
  . "$_pp"
  override_pane() { sc_override_pane; }
  override_pane_path() { sc_override_pane_path; }
else
  override_pane() { printf 'Accessibility (System & App Protection Override on macOS 27.3 and later)\n'; }
  override_pane_path() { printf 'Privacy & Security > %s\n' "$(override_pane)"; }
fi
unset _pp

# Services that still live in the readable system database, as
# <tcc service>|<human label>|<System Settings anchor>|<pane title>|<never asked>.
# The last field is the state a never-asked row reports: `missing`, a step a
# human takes, or `unasked`, listed but not a step. Sending keystrokes is the
# one `unasked` (2026-10-07): nothing in this flake posts events, the prompt
# comes from Claude Code's own computer use, and `grant` cannot pre-add it, so
# a `missing` item for it could never be cleared by its own remedy. Denied is
# reported either way.
tcc_services() {
  local ap; ap="$(override_pane_path)"
  cat <<SERVICES
kTCCServiceSystemPolicyAllFiles|Full Disk Access|Privacy_AllFiles|Privacy & Security > Full Disk Access|missing
kTCCServiceAccessibility|Accessibility|Privacy_Accessibility|$ap|missing
kTCCServiceScreenCapture|Screen & System Audio Recording|Privacy_ScreenCapture|Privacy & Security > Screen & System Audio Recording|missing
kTCCServicePostEvent|Sending keystrokes and clicks|Privacy_Accessibility|$ap|unasked
SERVICES
}

# auth_value: 0 = denied, 2 = allowed. An absent row means "never asked".
tcc_auth() {  # tcc_auth <service> <client>
  [ -r "$SYS_TCC" ] || return 0
  "$SQLITE" -readonly "$SYS_TCC" \
    "SELECT auth_value FROM access WHERE service='$1' AND client='$2' LIMIT 1;" 2>/dev/null
}

# auth <service> <client>: one client's auth_value for one service, for the
# callers that need a grant this script does not own (bootstrap --status)
# instead of yet another copy of the query.
# Prints the stored value (2 allowed, 0 denied) or nothing for "never asked",
# and exits 1 when the database cannot be read: the file is world-readable,
# but TCC itself refuses the read to a process without Full Disk Access, and
# that must read as unknown, never as "never asked". Both arguments go into
# the SQL, so anything outside a bundle id's alphabet is refused.
cmd_auth() {
  [ $# -eq 2 ] || { warn "usage: claude-tcc auth <service> <client>"; return 2; }
  case "$1" in kTCCService?*) ;; *) warn "not a TCC service: $1"; return 2 ;; esac
  case "$1$2" in *[!A-Za-z0-9._-]*) warn "refusing a service or client outside [A-Za-z0-9._-]"; return 2 ;; esac
  [ -r "$SYS_TCC" ] || return 1
  tcc_auth "$1" "$2" || return 1
}

# Every path-keyed row, as <state><TAB><client><TAB><auth_value>. ONE
# definition, because `status` reports them, `prune` explains them and
# `pending` counts them, and three copies of "is this one already dead" would
# drift.
#   dead   the binary is GONE: the grant is unreachable, the row is litter in
#          the pane and only the "-" button removes it
#   stale  the binary is still there: the grant works today and dies at the
#          next update or nixpkgs bump -- when it is ALLOWED. A denied one
#          grants nothing, so the update that retires it costs nothing: on the
#          work Mac (2026-10-07) both stale rows, a store bash (Accessibility
#          0) and a store node (Full Disk Access 0), were denied, and `pending`
#          counting them only nagged. So the auth_value travels with the row.
# auth_value is the most permissive of the client's rows: the pane lists an
# app once, and one allowed service is enough for the row to matter.
# The row naming the binary running RIGHT NOW is the live one, not a leftover.
path_keyed_rows() {
  local cur row auth
  cur="$(resolve_claude || true)"
  while IFS="$(printf '\t')" read -r row auth; do
    [ -n "$row" ] || continue
    [ "$row" = "${cur:-}" ] && continue
    if [ -e "$row" ]; then printf 'stale\t%s\t%s\n' "$row" "$auth"; else printf 'dead\t%s\t%s\n' "$row" "$auth"; fi
  done <<EOF
$(tcc_stale_rows)
EOF
}

tcc_stale_rows() {
  [ -r "$SYS_TCC" ] || return 0
  "$SQLITE" -readonly -separator "$(printf '\t')" "$SYS_TCC" \
    "SELECT client, MAX(auth_value) FROM access
      WHERE client LIKE '%/.local/share/claude/versions/%'
         OR client LIKE '/nix/store/%'
      GROUP BY client;" 2>/dev/null
}

# The per-user services macOS 27 moved into the protected container. They
# cannot be read back at all, so they are reported as unverifiable rather than
# guessed at.
UNVERIFIABLE="Automation (System Events, Safari, Mail, Finder, Reminders, Calendar), Input Monitoring, Photos, Contacts, Calendars, Reminders, Camera, Microphone, Files and Folders, Local Network, Bluetooth"

# Whether the launchers start a session inside tmux as the bundle's own
# responsible process. The decision is sc_claude_disclaim's, asked of the
# library beside this script, as if from a pane, so the report cannot drift
# from what claude-launch does; the caller adds what only it knows, that the
# bundle is there and starts. On a "no" DISCLAIM_WHY says which half is
# missing.
DISCLAIM_WHY=""
sessions_disclaim() {
  local lib
  lib="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/claude-bin.sh"
  if [ "${CLAUDE_TCC_INHERIT:-}" = 1 ]; then
    DISCLAIM_WHY="CLAUDE_TCC_INHERIT=1 is set here"; return 1
  fi
  if [ ! -r "$lib" ]; then
    DISCLAIM_WHY="scripts/lib/claude-bin.sh is not beside this script"; return 1
  fi
  # shellcheck source=lib/claude-bin.sh
  . "$lib"
  TMUX="${TMUX:-as-if-in-a-pane}" sc_claude_disclaim "$APP_EXE"
  [ -n "${SC_CLAUDE_DISCLAIM:-}" ] && return 0
  DISCLAIM_WHY="disclaim-exec is not installed; the next switch installs it"
  return 1
}

cmd_status() {
  local porcelain=0
  [ "${1:-}" = "--porcelain" ] && porcelain=1

  local cur
  cur="$(resolve_claude || true)"

  if [ "$porcelain" -eq 0 ]; then
    say "Claude Code TCC identities"
    local bundle_state bundle_runs=0
    if ! bundle_is_anthropic; then
      bundle_state="(BUNDLE MISSING — run: claude-tcc refresh)"
    elif bundle_launch_ok; then
      bundle_state="(bundle verified, Team $TEAM_ID)"
      bundle_runs=1
    else
      bundle_state="(bundle verified, Team $TEAM_ID, but it DID NOT START: probe ${LAUNCH_RC:-unknown}; launches run the raw binary)"
    fi
    say "  Claude Code     : $BUNDLE_ID $bundle_state"
    if [ "$bundle_runs" -ne 1 ]; then
      say "                    no session answers to it until the bundle is there and starts"
      say "  interactive     : $TERMINAL_ID in a plain window; inside tmux a session answers to the tmux binary"
    elif sessions_disclaim; then
      say "                    headless and --bg sessions, and every session the launchers start inside tmux"
      say "  interactive     : $TERMINAL_ID for a session in a plain window; a command typed in a tmux pane answers to the tmux binary"
    else
      say "                    headless and --bg sessions only ($DISCLAIM_WHY)"
      say "  interactive     : $TERMINAL_ID in a plain window; inside tmux a session answers to the tmux binary"
    fi
    say "  running binary  : ${cur:-not found}"
    say ""
  fi

  local svc label anchor pane unasked who wholabel v
  while IFS='|' read -r svc label anchor pane unasked; do
    [ -n "$svc" ] || continue
    for who in "$BUNDLE_ID" "$TERMINAL_ID"; do
      case "$who" in
        "$BUNDLE_ID") wholabel="Claude Code" ;;
        *)            wholabel="Terminal" ;;
      esac
      v="$(tcc_auth "$svc" "$who")"
      # A granted row is in the porcelain too, for bootstrap --status's [done]
      # rows (2026-10-07); pending reads only the states it acts on.
      case "$v" in
        2) if [ "$porcelain" -eq 1 ]; then
             printf 'granted\t%s\t%s\t%s\t%s\n' "$label" "$wholabel" "$anchor" "$pane"
           else say "  granted    $label — $wholabel"; fi ;;
        0) if [ "$porcelain" -eq 1 ]; then
             printf 'denied\t%s\t%s\t%s\t%s\n' "$label" "$wholabel" "$anchor" "$pane"
           else say "  DENIED     $label — $wholabel"; fi ;;
        *) if [ "$porcelain" -eq 1 ]; then
             printf '%s\t%s\t%s\t%s\t%s\n' "${unasked:-missing}" "$label" "$wholabel" "$anchor" "$pane"
           elif [ "$unasked" = unasked ]; then
             say "  never asked $label — $wholabel (prompt-only: the first computer-use run asks)"
           else say "  never asked $label — $wholabel"; fi ;;
      esac
    done
  done <<EOF
$(tcc_services)
EOF

  # Path-keyed rows: a Claude version or a Nix store hash. Both are replaced by
  # the next update or nixpkgs bump, taking the grant with them. The two states
  # are reported apart (2026-09-20) because they need different answers: a
  # `stale` row still works and is fixed by never creating another, a `dead`
  # one is litter a human has to remove with the pane's "-" button.
  # The porcelain carries the row's auth_value in the third column, where a
  # grant row carries its client.
  local state row auth
  while IFS="$(printf '\t')" read -r state row auth; do
    [ -n "$state" ] || continue
    if [ "$porcelain" -eq 1 ]; then
      printf '%s\t%s\t%s\t\t\n' "$state" "$row" "$auth"
    elif [ "$state" = dead ]; then
      say "  PATH-KEYED $row (gone)"
    elif [ "$auth" != 2 ]; then
      say "  PATH-KEYED $row (denied: grants nothing)"
    else
      say "  PATH-KEYED $row"
    fi
  done <<EOF
$(path_keyed_rows)
EOF

  if [ "$porcelain" -eq 1 ]; then
    printf 'unverifiable\t%s\t\t\t\n' "$UNVERIFIABLE"
  else
    say ""
    say "Cannot be read on macOS 27 (moved to the protected container) — check by eye:"
    say "  $UNVERIFIABLE"
  fi
  return 0
}

open_pane() {  # open_pane <anchor>
  [ -n "${CLAUDE_TCC_NO_OPEN:-}" ] && return 0
  open "x-apple.systempreferences:com.apple.preference.security?$1" 2>/dev/null || true
}

pause_enter() {
  [ -t 0 ] || return 0
  printf '      press Enter when done… '
  read -r _ || true
}

# prune CHANGES NOTHING. It cannot: see the tccutil measurement in the header.
# It is the report plus the exact click, and it opens the pane so the click is
# one keystroke away.
cmd_prune() {
  local state row _auth dead=0 doomed=0 rows=""
  while IFS="$(printf '\t')" read -r state row _auth; do
    [ -n "$state" ] || continue
    if [ "$state" = dead ]; then
      dead=$((dead + 1));   rows="$rows  gone     $row"$'\n'
    else
      doomed=$((doomed + 1)); rows="$rows  present  $row"$'\n'
    fi
  done <<EOF
$(path_keyed_rows)
EOF

  if [ "$((dead + doomed))" -eq 0 ]; then
    say "claude-tcc: no path-keyed privacy rows — nothing to prune"
    return 0
  fi

  say "Privacy rows keyed to a PATH instead of a bundle id ($dead gone, $doomed present):"
  printf '%s' "$rows"
  say ""
  say "A 'gone' row names a binary that no longer exists — a Claude Code version"
  say "the updater replaced, or a Nix store path a nixpkgs bump retired. It grants"
  say "nothing and can never be reached again; it is only litter in the pane."
  say ""
  say "NOTHING HERE CAN REMOVE ONE. tccutil takes a BUNDLE ID, resolved through"
  say "LaunchServices, and a path-keyed row has none (measured 2026-09-20:"
  say "  tccutil: No such bundle identifier \"…/versions/2.1.261\": The operation"
  say "  couldn't be completed. (OSStatus error -10814.)"
  say "and the row was still there afterwards). SIP blocks writing TCC.db even as"
  say "root, so the only removal is by hand:"
  say ""
  say "  System Settings > Privacy & Security > Full Disk Access"
  say "    > select the row > the '-' button below the list"
  say ""
  say "Check Accessibility and Screen & System Audio Recording the same way."
  say "Nothing new will be added: every launch now runs Anthropic's bundle."
  open_pane Privacy_AllFiles
  return 0
}

cmd_grant() {
  cmd_refresh >/dev/null 2>&1 || true
  say "Two identities need grants, and neither can be granted without a click:"
  if bundle_is_launchable && sessions_disclaim; then
    say "  Terminal                      — a session in a plain Terminal window inherits its grants"
    say "  $APP  — every headless session, and every session the launchers start inside tmux"
  else
    say "  Terminal                      — every interactive session inherits its grants"
    say "  $APP  — every headless session"
  fi
  say ""
  say "In each '+' picker use Shift-Cmd-G and paste the bundle path above."
  say ""

  say "1. Full Disk Access — add Terminal and Claude Code"
  open_pane Privacy_AllFiles; pause_enter

  say "2. $(override_pane) — add both"
  say "   (the pane Accessibility grants live in on this macOS; macOS 27 renamed it)"
  open_pane Privacy_Accessibility; pause_enter

  say "3. Input Monitoring — only if a tool needs raw key events"
  open_pane Privacy_ListenEvent; pause_enter

  say "4. Screen & System Audio Recording and Sending keystrokes and clicks — PROMPT ONLY."
  say "   Neither can be pre-added: the Screen Recording pane has no usable '+'"
  say "   for a non-running app, and Sending keystrokes is raised only by the"
  say "   first computer-use run (nothing in this flake posts events). Trigger"
  say "   the prompt instead and approve the entry named 'Claude Code':"
  say "     claude-task \"take a screenshot and describe it\""
  open_pane Privacy_ScreenCapture; pause_enter

  say "5. Automation — one row per target app (System Events, Safari, Mail,"
  say "   Finder, Reminders, Calendar). These appear only as each target is"
  say "   first driven; there is nothing to pre-add."
  open_pane Privacy_Automation; pause_enter

  say ""
  say "After this, a Claude Code update never costs a click again: the grants"
  say "are keyed to bundle ids whose requirement names a Team ID, not a cdhash."
}

# THE LAST LOOKUP IS THE BUNDLE'S, on every subcommand and every early return
# (2026-09-27, a mitigation, not a fix). The bundle executable and
# versions/<x.y.z> are ONE inode, and macOS answers "what is this process's
# executable" (proc_pidpath, and TCC when a prompt arrives) with one of the
# two names. Measured on the personal Mac against a running bundle-launched session,
# with a long-lived python asker reading proc_pidpath while child processes
# did the lookups:
#   - a thread that has itself looked up one of the names keeps seeing that
#     name, whatever other processes look up afterwards (40 of 40 reads);
#   - about twelve such per-thread entries are kept; 13 or more concurrent
#     lookups by other threads evict the oldest (12 did not, 13 did, 3 of 3
#     each), and a thread with no entry sees the name of the MOST RECENT
#     lookup by anyone (4 of 4, either direction);
#   - with the version name made the most recent by 25 concurrent lookups,
#     an unpinned asker then saw the bundle after one `/usr/bin/stat` or
#     bash `[ -e ]` of the bundle (5 of 5 each) and after `refresh` or
#     `path --refresh` (5 of 5 each, codesign reads the bundle last), but
#     the VERSION after `status --porcelain`, which `pending` runs (5 of 5):
#     resolve_claude's `[ -L ]` walk ends on versions/<x.y.z>.
# So every run leaves the bundle as the most recent name, which is what a TCC
# thread with no entry of its own is told. It cannot change what a thread
# that already holds the version name is told, and a `claude` run through the
# ~/.local/bin symlink or the updater flips the most recent name straight
# back; the status line re-asserts it on every refresh for that reason. The
# real fix, a bundle executable that is not a second name for the version
# file, is Anthropic's: a copy made here would need a complete bundle
# signature, which only they can give it. A builtin test, not a fork: the
# lookup is all that matters, and a missing bundle costs nothing.
trap '[ -e "$APP_EXE" ] || :' EXIT

case "${1:-}" in
  refresh) cmd_refresh ;;
  path)    shift; cmd_path "$@" ;;
  status)  shift; cmd_status "$@" ;;
  prune)   cmd_prune ;;
  grant)   cmd_grant ;;
  auth)    shift; cmd_auth "$@" ;;
  *)
    say "usage: claude-tcc <refresh|path [--refresh]|status [--porcelain]|prune|grant|auth <service> <client>>"
    say ""
    say "  refresh  re-hardlink ClaudeCode.app to the current versions/<x.y.z>"
    say "  path     print the executable a launch should exec; --refresh"
    say "           relinks the bundle first, in the same process"
    say "  status   report the grants (reads the world-readable system TCC.db)"
    say "  prune    list the path-keyed rows and the one click that removes them"
    say "  grant    open the panes that still need a human click"
    say "  auth     print one client's auth_value for one service (read-only)"
    [ -z "${1:-}" ] && exit 0 || exit 2
    ;;
esac
