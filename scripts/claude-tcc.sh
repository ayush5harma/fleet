#!/usr/bin/env bash
# claude-tcc — keep Claude Code's macOS privacy grants attached to an identity
# that SURVIVES Claude Code updates, for every session started after one. A
# session already running can still lose them (THE LIMIT, below).
#
# THE PROBLEM: TCC keys a bare (non-bundled) executable by its resolved path
# (access.client_type = 1), and the native installer repoints
# ~/.local/bin/claude at a new ~/.local/share/claude/versions/<x.y.z> on every
# update, so a grant made to one version is dead the moment the next lands.
#
# THE IDENTITY: Anthropic ships ~/.local/share/claude/ClaudeCode.app, whose
# bundle id (com.anthropic.claude-code, Team Q6L2SF6YDW, no cdhash in the
# stored requirement) is honoured by every version Anthropic signs. The grant
# follows the bundle id and the signature, not where the bundle lives (measured
# 2026-12-22: a second bundle elsewhere was allowed the same read).
#
# THE LIMIT: Anthropic's bundle executable is a HARDLINK to versions/<x.y.z>,
# and macOS identifies a hardlinked program by whichever of its names the
# kernel happens to hold. The privacy daemon's log showed a session with Full
# Disk Access at 21:06 refused at 21:07, when the next launch had moved the
# hardlink to a new version and left its file named by the bare version alone;
# and with no update at all, one `stat` of the bare name changed what a running
# process was called. A session started before a Claude Code update can lose
# its grants and has to be restarted.
#
# THE EXPERIMENT, OFF BY DEFAULT: a PER-VERSION bundle,
# bundles/<x.y.z>/ClaudeCode.app, built here once, whose Contents/MacOS/claude
# is a file with exactly ONE name. That holds the identity across an update,
# but macOS does not reliably go on running it. Measured 2026-12-22 to 23 on
# macOS 27.4: built for 2.1.355 at 23:47 (3.75 s, no dialog); used until 23:52
# with the right privacy identity, protected reads allowed and a `--bg`
# dispatch working; Claude Code updated itself to 2.1.356 at 00:20; at
# 01:01:39 the next exec of that bundle was killed (syspolicyd "Terminating
# process due to Gatekeeper rejection", kernel "ASP: Security policy would not
# allow process") and the owner got the "damaged, move to Trash" dialog,
# through which its ClaudeCode.app went to the Trash. Bundles built minutes
# before use ran fine five times that day, the older version's after the
# update among them. NOT ESTABLISHED: whether the acceptance from the
# plain-path run expires, or the update ended it. A launcher cannot ask first:
# running `--version` from the bundle IS the exec that raises the dialog.
#
# OPT IN: a bundle is built and used only while
# ~/.config/system-config/claude-bundles exists (under XDG_CONFIG_HOME where
# that is set), and no-claude-bundles beside it wins. Turning it on risks a
# launch killed by macOS, with that dialog, about an hour after a build. With
# it off nothing is built, bundles already built are not handed to a launch,
# and they are pruned like any other old one.
#
# HOW ONE IS BUILT, and the order matters: an APFS clone (`/bin/cp -c`: its own
# inode, no extra disk until the updater deletes the version file, then about
# 340 MB, growing with the binary) is made at a PLAIN path, checked for
# Anthropic's signature, RUN once there, and only then moved into the bundle. A
# clone put into a bundle without having run at a plain path first is killed by
# macOS (exit 137) and the owner is shown "ClaudeCode is damaged and can't be
# opened". Never build it in the other order. A bundle is run once from inside
# before its first use after each boot.
#
# NOT MEASURED: whether a bundle built before a reboot is still accepted after
# it. If it is not, the check after the boot fails and the bundle is built
# again (clone, plain run, move); if that fails too, launches fall back until
# the next boot.
#
# WHAT A LAUNCH GETS, each step leaving a working one: the per-version bundle,
# where opted in; else Anthropic's bundle, relinked to the current version (all
# this script did before 2026-12-22, and what a Mac that has not opted in
# gets); else the binary `claude` resolves to. A volume that cannot clone has
# no per-version bundle: `cp -c` there silently makes a full copy (exit 0,
# measured on HFS+), so it is checked, not tried. While per-version bundles
# work Anthropic's hardlink is not moved: moving it is what broke the sessions
# started from it.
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
#   - `claude --bg` re-execs itself through Anthropic's bundle when it was
#     started from versions/<x.y.z>, relinking that bundle as it goes. So
#     claude-task dispatches through `sc_claude_bin` instead, whose answer is
#     not under versions/ and is what it then re-execs (a `--bg` dispatch from
#     a per-version bundle worked, 2026-12-22).
#   - An INTERACTIVE session never calls z() — it runs under a terminal and
#     inherits the TERMINAL's grants (Terminal.app, com.apple.Terminal), so it was left alone until 2026-09-20. It is
#     not any more: inheriting a grant is not the same as never being recorded,
#     and every interactive launch still ran a binary whose path carries a
#     version number. That is what put rows literally named "2.1.261" and
#     "2.1.273" in the Full Disk Access pane. claude-launch execs
#     `claude-tcc path --refresh` on every path it takes, and so does every
#     other script here that starts a Claude Code process -- claude-team,
#     claude-task, claude-resume-compact, archive-conversation,
#     claude-session-title and mcp-auth-warm, all through `sc_claude_bin` in
#     scripts/lib/claude-bin.sh. None of them execs versions/<x.y.z>.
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
#   refresh   relink Anthropic's bundle, or where opted in make the current
#             version's bundle ready (idempotent, offline); prunes old bundles
#   path      print the executable a launch should exec (--refresh: as refresh
#             does, in the same process)
#   status    report the grants, read from the world-readable system TCC.db,
#             and the per-version bundles
#   fallback  version, since when and why launches that opted in last did not
#             use their per-version bundle; nothing otherwise (`pending` reads
#             it)
#   prune     remove old per-version bundles; list the path-keyed rows and say
#             how a human removes them
#   grant     open the macOS 27 panes that still need a human click
#   pane-client  who answers for a session inside tmux now, and the app such
#             sessions move into where that is still ahead (tab-separated)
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
# The per-version bundles, beside versions/ and Anthropic's bundle, and the
# executable's place inside each.
BUNDLES="$CLAUDE_ROOT/bundles"
EXE_IN="ClaudeCode.app/Contents/MacOS/claude"
# The per-version bundles are off unless the first file exists, and the second
# wins over it (the header says why).
BUNDLES_ON="${XDG_CONFIG_HOME:-$HOME/.config}/system-config/claude-bundles"
BUNDLES_OFF="${XDG_CONFIG_HOME:-$HOME/.config}/system-config/no-claude-bundles"
# The system database is -rw-r--r-- root:wheel, so `status` needs NO Full Disk
# Access. Since macOS 27 ("Golden Gate") the per-user database has moved out of
# ~/Library/Application Support/com.apple.TCC into a SIP-protected container
# (/private/var/containers/Data/ProtectedSystem/…, "Operation not permitted"
# even WITH FDA), so only these six services can be read back at all.
# CLAUDE_TCC_DB is a read-only test seam, the counterpart of CLAUDE_TCC_ROOT:
# test/claude-tcc points it at a fixture database so the suite can prove what
# `status` and `prune` say without reading this Mac's real privacy state.
SYS_TCC="${CLAUDE_TCC_DB:-/Library/Application Support/com.apple.TCC/TCC.db}"
# lib/identity.sh reads the same database, here and in what this starts.
export SC_IDENTITY_TCC_DB="${SC_IDENTITY_TCC_DB:-$SYS_TCC}"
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

# A program is Anthropic's when its DESIGNATED REQUIREMENT names Claude Code's
# identifier and Anthropic's team. Deliberately not `codesign -v`: Anthropic
# signs the bare Mach-O and only then places it in a bundle, so bundle
# verification reports "code has no resources but signature indicates they
# must be present" on a perfectly good copy (measured 2026-09-07). The
# requirement is the thing TCC actually evaluates, and reading it costs 0.03 s.
names_anthropic() {   # names_anthropic <designated requirement>
  case "$1" in *"identifier \"$BUNDLE_ID\""*) ;; *) return 1 ;; esac
  case "$1" in *"$TEAM_ID"*) return 0 ;; esac
  return 1
}
signed_by_anthropic() {   # signed_by_anthropic <bundle or executable>
  names_anthropic "$(codesign -d -r- "$1" 2>/dev/null)"
}
bundle_is_anthropic() { [ -x "$APP_EXE" ] && signed_by_anthropic "$APP"; }

# Per-launch verdicts, keyed so that an update (a new inode), a rewritten
# Info.plist (a new digest) or a macOS update (a new build) makes them stale by
# name. md5 detects change, it vouches for nothing: 3.5 ms against shasum's
# 14 ms (a Perl script), measured 2026-11-05. Writes are rename-into-place, so
# a launcher reading at the same moment (`dash` opens three panes at once)
# sees the old verdict or the new one, never an empty file.
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/system-config/claude-tcc"
plist_sig() { /sbin/md5 -q "$APP/Contents/Info.plist" 2>/dev/null; }
put_line() {   # put_line <file> <line>
  (umask 077 && mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" >"$1.tmp.$$" \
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

# run_probe <limit ms> <stdout file> <command...>: runs it for at most that
# long, killing it past the bound. PROBE_RC is its exit status, or "timeout".
# The bound is wall-clock time, not a count of polls: each poll is a fork on
# top of its sleep, and a nominal 5 s of counted polls took 8.5 s. SECONDS
# counts whole ones, so the kill comes within a second after the bound. Fd 9
# (the build's lock) is not handed down.
PROBE_RC=""
run_probe() {
  local limit_s=$(( ($1 + 999) / 1000 )) out="$2" pid start=$SECONDS; shift 2
  "$@" </dev/null >"$out" 2>/dev/null 9>&- &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [ $(( SECONDS - start )) -le "$limit_s" ]; do
    sleep 0.01
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    PROBE_RC=timeout
  else
    # 2>/dev/null: a child killed by a signal makes bash report "Killed: 9"
    # on stderr at this wait, and a direct caller would see it.
    wait "$pid" 2>/dev/null
    PROBE_RC=$?
  fi
}

# The bound sc_claude_bin puts around this whole script, in seconds.
outer_bound_s() {
  local s="${SC_CLAUDE_BIN_TIMEOUT:-60}"
  case "$s" in ''|*[!0-9]*) s=60 ;; esac
  printf '%s\n' "$s"
}

# probe_limit_ms <default ms> <outer divisor>: how long one probe may take, at
# most that fraction of the outer bound.
probe_limit_ms() {
  local limit_ms outer_s
  # Numbers only reach $(( )): under `set -u` a word there is an unset name.
  limit_ms="${CLAUDE_TCC_PROBE_TIMEOUT_MS:-$1}"
  case "$limit_ms" in ''|*[!0-9]*) limit_ms="$1" ;; esac
  outer_s="$(outer_bound_s)"
  [ "$limit_ms" -gt $(( outer_s * 1000 / $2 )) ] && limit_ms=$(( outer_s * 1000 / $2 ))
  printf '%s\n' "$limit_ms"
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
  local inode sig os cache verdict="" stamp="" rc="" now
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

  run_probe "$(probe_limit_ms 2000 2)" /dev/null "$APP_EXE" --version
  rc="$PROBE_RC"
  if [ "$rc" = 0 ]; then verdict=yes; else verdict=no; fi
  LAUNCH_RC="$rc"
  # Another launcher's sync, or Claude Code's own `claude --bg`, may have
  # replaced Info.plist while the probe ran; a verdict filed under the old
  # digest would describe a plist that is no longer there.
  if [ "$(plist_sig)" = "$sig" ]; then
    cache_prune bundle-launchable "$inode"
    put_line "$cache" "$verdict $now $rc"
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
# extract_info_plist <binary> <plist>: 0 when the answer is settled (the
# plist is the binary's section, or the binary has none).
extract_info_plist() {
  local bin="$1" plist="$2" tmp="$2.tmp.$$" offset="" size="" rc=1 load
  load="$(otool -l "$bin" 2>/dev/null)" || return 1
  read -r offset size < <(printf '%s\n' "$load" | awk '
    /sectname __info_plist/ { in_sec=1 }
    in_sec && /size/ && !s { s=$2 }
    in_sec && /offset/ && !o { o=$2 }
    in_sec && s && o { print o, s; exit }
  ')
  # Numbers only reach $(( )): under `set -u` a word there is an unset name.
  if [ -z "$offset$size" ]; then
    rc=0
  elif [[ "$offset" =~ ^[0-9]+$ && "$size" =~ ^0x[0-9a-fA-F]+$ ]] && [ "$(( size ))" -gt 0 ] \
    && dd if="$bin" bs=1 skip="$offset" count="$(( size ))" of="$tmp" 2>/dev/null \
    && plutil -lint -s "$tmp" >/dev/null 2>&1; then
    if [ -f "$plist" ] && cmp -s "$tmp" "$plist"; then
      rc=0
    elif mv -f "$tmp" "$plist"; then
      rc=0
      say "claude-tcc: extracted Info.plist from $(basename "$bin")"
    fi
  fi
  rm -f "$tmp"
  return "$rc"
}

sync_info_plist() {   # sync_info_plist <binary>
  local bin="$1" plist="$APP/Contents/Info.plist" sig inode
  inode="$(ino "$bin")"
  [ -n "$inode" ] || return 0
  sig="$(plist_sig)"
  [ -n "$sig" ] && [ -e "$CACHE_DIR/plist-synced.$inode.$sig" ] && return 0
  have_otool || return 0
  extract_info_plist "$bin" "$plist" || return 0
  sig="$(plist_sig)"
  [ -n "$sig" ] || return 0
  cache_prune plist-synced "$inode"
  put_line "$CACHE_DIR/plist-synced.$inode.$sig" settled
}

# The frozen Info.plist, for a binary with no section of its own and a Mac
# with no copy of Anthropic's.
write_frozen_plist() {   # write_frozen_plist <file>
  cat >"$1" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.anthropic.claude-code</string><key>CFBundleName</key><string>Claude Code</string><key>CFBundleDisplayName</key><string>Claude Code</string><key>CFBundleExecutable</key><string>claude</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/><key>NSMicrophoneUsageDescription</key><string>Claude Code uses the microphone for voice dictation.</string><key>NSAppleEventsUsageDescription</key><string>Claude Code needs to send Apple Events to open URLs and control applications you authorize.</string><key>NSLocalNetworkUsageDescription</key><string>Claude Code connects to servers and devices on your local network when commands you run need to reach them.</string></dict></plist>
PLIST
}

# ── the per-version bundles ─────────────────────────────────────────────────
# The header says why they exist and why they are built in this order.
#
# Two files beside a version's bundle say how its launches went:
#   bundles/<v>.refused   obeyed: this version's bundle is not to be tried.
#                         Written only for an answer from macOS or the binary,
#                         or a timeout. Line 1 is how long it holds
#                         ("os <build>", "boot <session>", "hour"), line 2 why.
#                         Whatever kept us from asking (no temporary file, a
#                         full disk, a codesign that prints nothing, a tool
#                         that is missing) writes none, so the next launch
#                         tries again.
#   bundles/<v>.fallback  never obeyed: why launches last fell back, and since
#                         when (its mtime). The launchers drop stderr, so
#                         without it nothing would say.

# VERSION of a resolved `claude` that is the native installer's own file.
VERSION=""
native_version() {   # native_version <resolved claude>
  case "$1" in "$CLAUDE_ROOT"/versions/*) ;; *) return 1 ;; esac
  VERSION="${1#"$CLAUDE_ROOT"/versions/}"
  # It names a directory that is later removed: one plain path component.
  case "$VERSION" in ''|.*|*[!0-9A-Za-z._+-]*) return 1 ;; esac
}

boot_id() { /usr/sbin/sysctl -n kern.bootsessionuuid 2>/dev/null; }

# Whether `cp -c` would CLONE <file> into CLAUDE_ROOT: APFS, and one volume.
# Asked beforehand because `cp -c` elsewhere falls back to a full copy and
# exits 0 (measured 2026-12-22 on HFS+). /bin/df and /usr/bin/stat by path:
# an activation PATH puts GNU tools first.
can_clone() {   # can_clone <file>
  /bin/df -T apfs "$1" >/dev/null 2>&1 \
    && [ "$(/usr/bin/stat -f %d "$1" 2>/dev/null)" = "$(/usr/bin/stat -f %d "$CLAUDE_ROOT" 2>/dev/null)" ]
}

# runs_as <executable> <version> <limit ms>: it starts, exits 0 and says it is
# that version (`--version` prints "<x.y.z> (Claude Code)"). PROBE_RC otherwise
# says what happened. The limits, measured 2026-12-22 on macOS 27.4 with a
# 340 MB binary at load 4.8: the first run of a fresh clone took 3.4 s at a
# plain path and 2.2 s once moved into the bundle, later runs 0.04 s. Hence
# 20 s for each first run of a build and 10 s for the check after a boot.
runs_as() {
  local out text
  out="$(mktemp "${TMPDIR:-/tmp}/claude-tcc-probe.XXXXXX" 2>/dev/null)" || { PROBE_RC="no temporary file"; return 1; }
  run_probe "$(probe_limit_ms "$3" 3)" "$out" "$1" --version
  text="$(cat "$out" 2>/dev/null)"
  rm -f "$out"
  [ "$PROBE_RC" = 0 ] || return 1
  case "$text" in *"$2"*) return 0 ;; esac
  PROBE_RC="wrong output"
  return 1
}

# Every running program's executable path: the kernel's (lsof's txt entries,
# this user's processes) and argv[0] (ps, everyone's). argv[0] alone is not
# enough, a program that sets its title rewrites it. Fails when lsof did not
# answer, and the caller then treats everything as in use.
running_executables() {
  local out
  out="$(mktemp "${TMPDIR:-/tmp}/claude-tcc-lsof.XXXXXX" 2>/dev/null)" || return 1
  run_probe 3000 "$out" "${CLAUDE_TCC_LSOF:-/usr/sbin/lsof}" -b -w -n -P -a -u "$(id -u)" -d txt -Fn
  if [ "$PROBE_RC" = timeout ] || [ ! -s "$out" ]; then rm -f "$out"; return 1; fi
  cat "$out"
  rm -f "$out"
  /bin/ps -axo comm= 2>/dev/null
  return 0
}

# version_in_use <version> <running_executables output>. Matched from bundles/
# on, so a $HOME reached through a symlink, or escaped by lsof, still matches.
version_in_use() { case "$2" in *"/bundles/$1/$EXE_IN"*) return 0 ;; esac; return 1; }

bundles_off() { [ -e "$BUNDLES_OFF" ] || [ ! -e "$BUNDLES_ON" ]; }

os_build() { /usr/sbin/sysctl -n kern.osversion 2>/dev/null; }

mark_holds() {   # mark_holds <version>
  local f="$BUNDLES/$1.refused" kind="" key=""
  [ -r "$f" ] || return 1
  read -r kind key <"$f" || true
  case "$kind" in
    os) [ "$key" = "$(os_build)" ] ;;
    boot) [ "$key" = "$(boot_id)" ] ;;
    hour) [ -n "$(/usr/bin/find "$f" -mmin -60 2>/dev/null)" ] ;;
    *) return 1 ;;
  esac
}

# The same reason again keeps the date it was first noted.
note_fallback() {   # note_fallback <version> <why>
  local f="$BUNDLES/$1.fallback" was=""
  [ -r "$f" ] && { read -r was <"$f" || true; }
  [ "$was" = "$2" ] || put_line "$f" "$2"
}

# give_up <version> <why>: this launch falls back and the next one tries again.
give_up() {
  note_fallback "$1" "$2"
  warn "no per-version bundle for $1 this time ($2); launches use Anthropic's bundle. Details: claude-tcc status"
}

# Set while a bundle that was good before is built again: nothing about it is
# then remembered past this boot.
HOLD=""
BUILT=0   # set once a bundle is put in place: the launch that did prunes
refuse() {   # refuse <version> <how long> <why>
  put_line "$BUNDLES/$1.refused" "${HOLD:-$2}"$'\n'"$3"
  note_fallback "$1" "$3"
  warn "the per-version bundle for $1 did not pass ($3); launches use Anthropic's bundle. Details: claude-tcc status"
}

# A probe on a full disk fails as a bad program does.
can_write() {
  local f ok=1
  f="$(mktemp "${TMPDIR:-/tmp}/claude-tcc-disk.XXXXXX" 2>/dev/null)" || return 1
  { printf '%4096s' x >"$f"; } 2>/dev/null || ok=0
  [ -s "$f" ] || ok=0
  rm -f "$f"
  [ "$ok" = 1 ]
}

# The last probe did not get as far as an answer or a timeout.
could_not_ask() {
  case "$PROBE_RC" in "no temporary file"|126|127) return 0 ;; esac
  ! can_write
}

probe_failed() {   # probe_failed <version> <where>
  if [ "$PROBE_RC" = timeout ]; then refuse "$1" hour "$2: timeout"
  elif could_not_ask; then
    case "$PROBE_RC" in
      "no temporary file"|126|127) give_up "$1" "$2: it could not be run ($PROBE_RC)" ;;
      *) give_up "$1" "$2: $PROBE_RC, and nothing can be written (a full disk?)" ;;
    esac
  else refuse "$1" "os $(os_build)" "$2: $PROBE_RC"; fi
}

# signer_of <executable>: 0 Anthropic's; 1 codesign named a requirement that is
# not; 2 codesign gave no answer (hung, or printed nothing: Nix's sigtool
# installs a `codesign` that exits 106 on -d -r- with no output), and 3 it could
# not be asked at all. The last two say nothing about the file.
signer_of() {
  local out req
  out="$(mktemp "${TMPDIR:-/tmp}/claude-tcc-sign.XXXXXX" 2>/dev/null)" || return 3
  run_probe "$(probe_limit_ms 10000 3)" "$out" codesign -d -r- "$1"
  req="$(cat "$out" 2>/dev/null)"
  rm -f "$out"
  [ "$PROBE_RC" != timeout ] && [ -n "$req" ] || return 2
  names_anthropic "$req"
}

# One launch at a time builds or checks a version, so its directory is never
# replaced under a launch that is about to be handed it. flock on fd 9: the
# kernel drops it when this process goes, however it goes. A wait longer than
# three quarters of the outer bound gives up. 0: held; 1: another launch kept
# it that long; 2: it could not be taken at all (the file cannot be opened, or
# perl or flock failed).
lock_bundle() {   # lock_bundle <version>
  local wait_s=$(( $(outer_bound_s) * 3 / 4 )) rc=0
  [ "$wait_s" -ge 1 ] || wait_s=1
  { exec 9>"$BUNDLES/.lock.$1"; } 2>/dev/null || return 2
  { /usr/bin/perl -e 'alarm shift; open(my $l, ">&=", 9) or exit 2; exit(flock($l, 2) ? 0 : 2)' "$wait_s"; } 2>/dev/null || rc=$?
  case "$rc" in
    0) return 0 ;;
    142) return 1 ;;   # 128 + SIGALRM
    *) return 2 ;;
  esac
}
unlock_bundle() { exec 9>&-; }

# build_bundle <resolved claude> <version> <work dir>: a finished bundle in
# <work dir>. Fails having said why.
build_bundle() {
  local bin="$1" v="$2" work="$3" rc=0
  command -v codesign >/dev/null 2>&1 || { give_up "$v" "codesign is not on PATH"; return 1; }
  # Noted and not warned: nothing a launch can do about its volume.
  can_clone "$bin" || { note_fallback "$v" "$CLAUDE_ROOT is on a volume that cannot clone (APFS can)"; return 1; }
  rm -rf "$work"
  mkdir -p "$work" 2>/dev/null && /bin/cp -c "$bin" "$work/claude" 2>/dev/null \
    || { give_up "$v" "could not clone it into $BUNDLES"; return 1; }
  # THE ORDER MATTERS: run at the plain path BEFORE it enters a bundle, or
  # macOS kills it and tells the owner ClaudeCode is damaged.
  signer_of "$work/claude" || rc=$?
  if [ "$rc" -eq 1 ]; then
    refuse "$v" "os $(os_build)" "its signature does not name $BUNDLE_ID, Team $TEAM_ID"; return 1
  fi
  if [ "$rc" -eq 3 ]; then give_up "$v" "no temporary file could be made"; return 1; fi
  [ "$rc" -eq 0 ] || { give_up "$v" "codesign gave no answer"; return 1; }
  runs_as "$work/claude" "$v" 20000 || { probe_failed "$v" "at a plain path"; return 1; }
  mkdir -p "$work/ClaudeCode.app/Contents/MacOS" \
    && version_plist "$work/claude" "$work/ClaudeCode.app/Contents/Info.plist" \
    && mv "$work/claude" "$work/$EXE_IN" \
    || { give_up "$v" "could not assemble the bundle"; return 1; }
}

rename_dir() { /usr/bin/perl -e 'exit(rename($ARGV[0], $ARGV[1]) ? 0 : 1)' "$1" "$2"; }

# A bundle's directory is replaced here and nowhere else: under the version's
# lock, with no `verified` mark for this boot. A path is only handed out after
# that mark is written, so no launch since boot holds this one.
install_bundle() {   # install_bundle <work dir> <version>
  local d="$BUNDLES/$2"
  rm -rf "$BUNDLES/.replaced.$$"
  [ ! -e "$d" ] || rename_dir "$d" "$BUNDLES/.replaced.$$" || return 1
  rename_dir "$1" "$d"
}

mark_verified() {   # mark_verified <version> <boot id>
  put_line "$BUNDLES/$1/verified" "$2"
  verified_this_boot "$BUNDLES/$1" "$2" || { give_up "$1" "could not record the check"; return 1; }
}

# check_bundle <resolved claude> <version> <boot id>: under the lock. 0 with
# the bundle marked verified for this boot.
check_bundle() {
  local bin="$1" v="$2" boot="$3" d="$BUNDLES/$2" work="$BUNDLES/.building.$$" exe="$BUNDLES/$2/$EXE_IN"
  HOLD=""
  mark_holds "$v" && return 1
  [ -x "$exe" ] && verified_this_boot "$d" "$boot" && return 0
  if [ -x "$exe" ] && [ -e "$d/verified" ]; then
    # Good on an earlier boot. Whether acceptance survives a reboot is not
    # measured, so a failure here never refuses the version for good: it is
    # built again, and if that fails too it is held for this boot only.
    runs_as "$exe" "$v" 10000 && { mark_verified "$v" "$boot"; return; }
    could_not_ask && { give_up "$v" "the check after a boot could not run ($PROBE_RC)"; return 1; }
    HOLD="boot $boot"
  fi
  build_bundle "$bin" "$v" "$work" || { rm -rf "$work"; return 1; }
  # The old mark keeps it "good before" through a reboot.
  [ -z "$HOLD" ] || cp "$d/verified" "$work/verified" 2>/dev/null
  install_bundle "$work" "$v" || { rm -rf "$work"; give_up "$v" "could not move the bundle into place"; return 1; }
  BUILT=1
  runs_as "$exe" "$v" 20000 || { probe_failed "$v" "from inside the bundle"; return 1; }
  mark_verified "$v" "$boot"
}

# Anthropic's Info.plist, with the binary's own sealed section over it when it
# has one: Anthropic's copy describes whatever version that bundle holds.
version_plist() {   # version_plist <binary> <plist>
  if [ -f "$APP/Contents/Info.plist" ]; then cp "$APP/Contents/Info.plist" "$2" || return 1
  else write_frozen_plist "$2" || return 1; fi
  have_otool && extract_info_plist "$1" "$2"
  return 0
}

# version_bundle <resolved claude>: 0, with VERSION_EXE set, when launches of
# that binary use a per-version bundle; builds it and checks it as needed.
VERSION_EXE=""
version_bundle() {
  local bin="$1" v d boot rc=0
  VERSION_EXE=""
  bundles_off && return 1
  native_version "$bin" || return 1
  v="$VERSION"; d="$BUNDLES/$v"
  mark_holds "$v" && return 1
  boot="$(boot_id)"
  if ! { [ -x "$d/$EXE_IN" ] && verified_this_boot "$d" "$boot"; }; then
    mkdir -p "$BUNDLES" 2>/dev/null || return 1
    lock_bundle "$v" || rc=$?
    case "$rc" in
      0) check_bundle "$bin" "$v" "$boot" || rc=1 ;;
      1) give_up "$v" "another launch was still building it" ;;
      *) give_up "$v" "its lock could not be taken ($BUNDLES/.lock.$v)" ;;
    esac
    unlock_bundle
    [ "$rc" -eq 0 ] || return 1
  fi
  # Pruning counts a bundle's age from the last launch it was handed to.
  /usr/bin/touch "$d/verified" 2>/dev/null
  [ ! -e "$d.fallback" ] || rm -f "$d.fallback" "$d.refused"
  VERSION_EXE="$d/$EXE_IN"
}

verified_this_boot() {   # verified_this_boot <bundle dir> <boot id>
  local seen=""
  [ -n "$2" ] && [ -r "$1/verified" ] || return 1
  read -r seen <"$1/verified" || true
  [ "$seen" = "$2" ]
}

# older_than_a_day <path>
older_than_a_day() { [ -n "$(/usr/bin/find "$1" -maxdepth 0 -mmin +1440 2>/dev/null)" ]; }

# A bundle goes when its version is not the current one, no process runs from
# it and no launch was handed it for a day. It shares its blocks with
# versions/<v> only until the updater deletes that file, so without this each
# update leaves about 340 MB behind. Never on a launch that built nothing: lsof
# costs about 0.3 s, and a launch must not wait for it.
prune_bundles() {
  local bin d f v pid cur="" old="" running
  [ -d "$BUNDLES" ] || return 0
  # A build, or the copy it replaced, left by a process that is gone or by
  # this one.
  for d in "$BUNDLES"/.building.* "$BUNDLES"/.replaced.*; do
    [ -d "$d" ] || continue
    pid="${d##*.}"
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    if [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then continue; fi
    rm -rf "$d"
  done
  # With no `claude` to ask, nothing can be called old. With one that is not a
  # native install, or with the bundles switched off, none of them is current.
  bin="$(resolve_claude)" || return 0
  bundles_off || { native_version "$bin" && cur="$VERSION"; }
  for f in "$BUNDLES"/*.refused "$BUNDLES"/*.fallback; do
    [ -e "$f" ] || continue
    v="${f##*/}"
    [ "${v%.*}" != "$cur" ] && older_than_a_day "$f" && rm -f "$f"
  done
  for d in "$BUNDLES"/*; do
    [ -d "$d" ] || continue
    v="${d##*/}"
    [ "$v" = "$cur" ] && continue
    if [ -e "$d/verified" ]; then older_than_a_day "$d/verified" || continue
    else older_than_a_day "$d" || continue; fi
    old="$old $v"
  done
  [ -n "$old" ] || return 0
  running="$(running_executables)" || return 0
  for v in $old; do
    version_in_use "$v" "$running" && continue
    rm -rf "${BUNDLES:?}/$v"
    rm -f "$BUNDLES/.lock.$v"
    say "claude-tcc: removed the unused bundle for $v"
  done
  return 0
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
  # an inode of about 340 MB (2.1.355, 2026-12-22; it grows with the binary),
  # so every refresh sweeps them first.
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

  # Anthropic's bundle is left exactly as it is while this works: the header.
  if version_bundle "$bin"; then
    say "claude-tcc: launches use $BUNDLES/$VERSION/ClaudeCode.app"
    return 0
  fi

  mkdir -p "$APP/Contents/MacOS" || { warn "cannot create $APP"; return 1; }

  sync_info_plist "$bin"
  # No embedded section (or an unreadable one): the frozen copy, only when
  # there is no plist at all, since without one the bundle is just a directory.
  if [ ! -f "$APP/Contents/Info.plist" ]; then
    write_frozen_plist "$APP/Contents/Info.plist"
    say "claude-tcc: wrote $APP/Contents/Info.plist"
  fi

  # Hardlink, not copy: the binary is that large and a hardlink keeps exactly one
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
    say "claude-tcc: $BUNDLE_ID verified (Team $TEAM_ID); grants carry to new versions"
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
  # --refresh is what a launcher asks: both halves in THIS process, so that a
  # launch never runs an older build than the one `claude` resolves to. It
  # also saves a `codesign -d -r-` on the fallback path: 50 ms against 91 ms,
  # measured 2026-09-20 over ten runs each.
  local bin unlaunchable=0
  if [ "${1:-}" = "--refresh" ]; then
    QUIET=1
    cmd_refresh || true
    QUIET=0
    [ -n "$VERSION_EXE" ] && { printf '%s\n' "$VERSION_EXE"; return 0; }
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
  elif bin="$(resolve_claude)" && version_bundle "$bin"; then
    printf '%s\n' "$VERSION_EXE"
    return 0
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

# A database that is there and does not answer: macOS refuses the read to a
# process without Full Disk Access even though the file is world-readable. A
# terminal allowed only some folders is such a process, and its grants are
# unknown, never "never asked".
tcc_unreadable() {
  [ -e "$SYS_TCC" ] && ! "$SQLITE" -readonly "$SYS_TCC" "SELECT 1 FROM access LIMIT 1;" >/dev/null 2>&1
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
sessions_disclaim() {   # sessions_disclaim <the executable launches exec>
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
  SC_CLAUDE_DISCLAIM=""; SC_CLAUDE_IDENTITY=""
  TMUX="${TMUX:-as-if-in-a-pane}" sc_claude_disclaim "$1"
  [ -n "${SC_CLAUDE_DISCLAIM:-}" ] && return 0
  DISCLAIM_WHY="disclaim-exec is not installed; the next switch installs it"
  return 1
}

# The app the launchers start a session inside tmux in, where this Mac asks
# for that (sc.identities.claude.claudeSessions) and the app is installed:
# PANE_NAME and PANE_APP. From then on a grant for those sessions belongs to
# the app, whether or not they have moved yet. They move once the app holds
# what Anthropic's entry holds (sc_identity_claude_ready), so a grant made to
# Anthropic's entry in the meantime is one more for the app to match, and a
# person who removed that entry after the move must not be asked to put it
# back (the work Mac, 2027-01-01: `pending` did, for two permissions).
PANE_NAME=""; PANE_APP=""
pane_app() {
  local lib row exe cur v_keep
  PANE_NAME=""; PANE_APP=""
  [ "${CLAUDE_TCC_INHERIT:-}" = 1 ] && return 1
  # What is asked for and installed comes first: two reads of files. A Mac
  # without the option goes no further, so nothing of a bundle is looked at
  # or run for it (pending bounds this command, and `--status` writes nothing).
  lib="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/identity.sh"
  if ! declare -F sc_identity_auth >/dev/null; then
    [ -r "$lib" ] || return 1
    # shellcheck source=lib/identity.sh
    . "$lib"
  fi
  sc_identity_flag claude sessions || return 1
  sc_identity_exe claude >/dev/null || return 1
  # The launchers start a pane session in the app in the cases they start it
  # in a bundle (lib/claude-bin.sh, sc_claude_disclaim; `path` here): a
  # per-version bundle where launches use one (read-only: nothing is built),
  # else Anthropic's, for a native install, where it starts. Otherwise a
  # session runs the raw binary, and no app is in play.
  cur="$(resolve_claude || true)"
  [ -n "$VERSION_EXE" ] || [ -n "$PV_LINE" ] || version_bundle_report "$cur"
  exe="${VERSION_EXE:-$PV_EXE}"
  if [ -z "$exe" ]; then
    v_keep="${VERSION:-}"
    if ! native_version "$cur"; then VERSION="$v_keep"; return 1; fi
    VERSION="$v_keep"
    bundle_is_launchable || return 1
    exe="$APP_EXE"
  fi
  case "$exe" in */ClaudeCode.app/Contents/MacOS/claude) ;; *) return 1 ;; esac
  row="$(sc_identity_row claude)" || return 1
  PANE_NAME="${row#*"$(printf '\t')"}"
  PANE_APP="$(sc_identity_app claude)"
}

# One line of the report for one permission and one client:
# grant_row <auth_value> <permission> <who> <anchor> <pane> <unasked> <porcelain>.
# A granted row is in the porcelain too, for bootstrap --status's [done] rows
# (2026-10-07); pending reads only the states it acts on.
grant_row() {
  case "$1" in
    2) if [ "$7" -eq 1 ]; then printf 'granted\t%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5"
       else say "  granted    $2 — $3"; fi ;;
    0) if [ "$7" -eq 1 ]; then printf 'denied\t%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5"
       else say "  DENIED     $2 — $3"; fi ;;
    *) if [ "$7" -eq 1 ]; then printf '%s\t%s\t%s\t%s\t%s\n' "${6:-missing}" "$2" "$3" "$4" "$5"
       elif [ "$1" = old ]; then
         say "  OLD ROW    $2 — $3 (switched on for an older signature of the app: remove the row and add the app again)"
       elif [ "$6" = unasked ]; then
         say "  never asked $2 — $3 (prompt-only: the first computer-use run asks)"
       else say "  never asked $2 — $3"; fi ;;
  esac
}

# Read-only: builds nothing and runs nothing of a version. PV_EXE is the
# current version's bundle executable when launches use one, PV_LINE the
# report's answer to "do launches here use per-version bundles".
PV_EXE=""; PV_LINE=""
version_bundle_report() {   # version_bundle_report <resolved claude>
  local v d why=""
  PV_EXE=""
  if [ -e "$BUNDLES_OFF" ]; then PV_LINE="off (switched off by $BUNDLES_OFF)"; return 0; fi
  if [ ! -e "$BUNDLES_ON" ]; then PV_LINE="off (opt in with: touch '$BUNDLES_ON')"; return 0; fi
  if ! native_version "$1"; then
    PV_LINE="no (claude is not a native versions/ install)"; return 0
  fi
  v="$VERSION"; d="$BUNDLES/$v"
  if mark_holds "$v"; then
    why="$(sed -n 2p "$d.refused" 2>/dev/null)"
    PV_LINE="no: $v was refused ($why); rm '$d.refused' to try it now"
  elif [ -x "$d/$EXE_IN" ] && verified_this_boot "$d" "$(boot_id)"; then
    PV_EXE="$d/$EXE_IN"
    PV_LINE="yes: launches run $d/ClaudeCode.app"
  elif [ -r "$d.fallback" ] && can_clone "$1"; then
    read -r why <"$d.fallback" || true
    PV_LINE="no: the last launch of $v fell back ($why); the next one tries again"
  elif [ -x "$d/$EXE_IN" ]; then
    PV_EXE="$d/$EXE_IN"
    PV_LINE="yes: launches run $d/ClaudeCode.app (checked again at the next launch)"
  elif ! can_clone "$1"; then
    PV_LINE="no: $CLAUDE_ROOT is on a volume that cannot clone (APFS does); launches use Anthropic's bundle"
  else
    PV_LINE="not yet: the next launch builds the bundle for $v"
  fi
}

# One line per bundle on disk: its version, whether it is the current one and
# whether a process runs from it.
list_version_bundles() {   # list_version_bundles <current version or empty>
  local d v age use running="" known=1
  for d in "$BUNDLES"/*; do
    [ -x "$d/$EXE_IN" ] || continue
    if [ -z "$running" ] && [ "$known" -eq 1 ]; then
      running="$(running_executables)" || known=0
    fi
    v="${d##*/}"
    age="old"; [ "$v" = "$1" ] && age="current"
    if [ "$known" -ne 1 ]; then use="use unknown (lsof did not answer)"
    elif version_in_use "$v" "$running"; then use="a process runs from it"
    else use="no process runs from it"; fi
    say "      $v  $age, $use"
  done
}

cmd_status() {
  local porcelain=0
  [ "${1:-}" = "--porcelain" ] && porcelain=1

  local cur
  cur="$(resolve_claude || true)"

  if [ "$porcelain" -eq 0 ]; then
    say "Claude Code TCC identities"
    local bundle_state bundle_runs=0 launch="$APP_EXE" curv=""
    version_bundle_report "$cur"
    native_version "$cur" && curv="$VERSION"
    if [ -n "$PV_EXE" ]; then
      bundle_state="(per-version bundle, Team $TEAM_ID)"
      bundle_runs=1
      launch="$PV_EXE"
    elif ! bundle_is_anthropic; then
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
    elif sessions_disclaim "$launch" && [ -n "${SC_CLAUDE_IDENTITY:-}" ]; then
      # sc.features.identities: the launchers start a session in a pane inside
      # the identity app, which then is what the session answers to.
      say "                    headless and --bg sessions"
      say "  inside tmux     : every session the launchers start answers to the app \"$SC_CLAUDE_IDENTITY\" (see: privacy status)"
      say "  interactive     : $TERMINAL_ID for a session in a plain window"
    elif [ -n "${SC_CLAUDE_DISCLAIM:-}" ]; then
      say "                    headless and --bg sessions, and every session the launchers start inside tmux"
      if pane_app; then
        say "                    (those start inside the app \"$PANE_NAME\" once it is ready: privacy status)"
      fi
      say "  interactive     : $TERMINAL_ID for a session in a plain window; a command typed in a tmux pane answers to the tmux binary"
    else
      say "                    headless and --bg sessions only ($DISCLAIM_WHY)"
      if pane_app; then
        say "                    (sessions inside tmux start inside the app \"$PANE_NAME\" once it is ready: privacy status)"
      fi
      say "  interactive     : $TERMINAL_ID in a plain window; inside tmux a session answers to the tmux binary"
    fi
    say "  running binary  : ${cur:-not found}"
    say "  per-version bundles: $PV_LINE"
    list_version_bundles "$curv"
    say ""
  fi

  # Whose rows: Terminal's always. For sessions inside tmux, the app where
  # this Mac starts them in one (pane_app), Anthropic's entry everywhere else.
  # With the app, what Anthropic's entry holds is still reported, since
  # headless sessions use it, and what it lacks is not asked for. A permission
  # only Anthropic's entry holds is one sessions have today: the app matching
  # it is `privacy pending`'s item, not a second one here.
  local svc label anchor pane unasked a b in_app=0 services
  services="$(tcc_services)"
  if tcc_unreadable; then
    services=""
    [ "$porcelain" -eq 1 ] || say "  grants: cannot tell without the full grant (the privacy database did not answer)"
  fi
  pane_app && in_app=1
  while IFS='|' read -r svc label anchor pane unasked; do
    [ -n "$svc" ] || continue
    b="$(tcc_auth "$svc" "$BUNDLE_ID")"
    if [ "$in_app" -eq 1 ]; then
      a="$(sc_identity_auth claude "$svc" 2>/dev/null || true)"
      [ "$b" != 2 ] || grant_row 2 "$label" "Claude Code" "$anchor" "$pane" "$unasked" "$porcelain"
      if [ "$a" = 2 ] || [ "$b" != 2 ]; then
        grant_row "$a" "$label" "$PANE_NAME" "$anchor" "$pane" "$unasked" "$porcelain"
      fi
    else
      grant_row "$b" "$label" "Claude Code" "$anchor" "$pane" "$unasked" "$porcelain"
    fi
    grant_row "$(tcc_auth "$svc" "$TERMINAL_ID")" "$label" "Terminal" "$anchor" "$pane" "$unasked" "$porcelain"
  done <<EOF
$services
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

# For `pending`: the launchers drop stderr, so a Mac whose launches fall back
# would say nothing. One line, "<version>\t<since>\t<why>", and nothing when
# the bundle works or the feature is switched off. Reads only.
cmd_fallback() {
  local bin v why="" since
  bundles_off && return 0
  bin="$(resolve_claude)" || return 0
  native_version "$bin" || return 0
  v="$VERSION"
  [ -r "$BUNDLES/$v.fallback" ] || return 0
  read -r why <"$BUNDLES/$v.fallback" || true
  since="$(/usr/bin/stat -f %Sm -t '%Y-%m-%d %H:%M' "$BUNDLES/$v.fallback" 2>/dev/null)"
  printf '%s\t%s\t%s\n' "$v" "$since" "$why"
}

# prune removes old per-version bundles. Privacy rows it CANNOT change (see the
# tccutil measurement in the header): for those it is the report plus the exact
# click, and it opens the pane so the click is one keystroke away.
cmd_prune() {
  local state row _auth dead=0 doomed=0 rows=""
  prune_bundles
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
  say "Nothing new will be added: launches run out of a ClaudeCode.app bundle."
  open_pane Privacy_AllFiles
  return 0
}

# pane-client: who answers for a session the launchers start inside tmux, as
# `<the name now><TAB><the app they move into, where that is still ahead>`.
# For text that has to name the client a consent is given to (bootstrap
# --auths): a consent macOS cannot be asked about is given again after a move.
cmd_pane_client() {
  local now="Claude Code" next=""
  if pane_app; then
    if sessions_disclaim "$APP_EXE" && [ -n "${SC_CLAUDE_IDENTITY:-}" ]; then now="$SC_CLAUDE_IDENTITY"
    else next="$PANE_NAME"; fi
  fi
  printf '%s\t%s\n' "$now" "$next"
}

cmd_grant() {
  cmd_refresh >/dev/null 2>&1 || true
  # Either bundle carries the same identity to a grant; name the one launches
  # use, since Anthropic's may not exist on a Mac that never needed it.
  local app="$APP" exe="$APP_EXE" runs=0
  if [ -n "$VERSION_EXE" ]; then
    exe="$VERSION_EXE"; app="${exe%/Contents/MacOS/claude}"; runs=1
  elif bundle_is_launchable; then
    runs=1
  fi
  # The app a pane session is started in is asked for in place of Anthropic's
  # entry (pane_app has why), before sessions have moved into it as after.
  local who="Claude Code" in_app=0
  if pane_app; then in_app=1; who="$PANE_NAME"; fi
  if [ "$in_app" -eq 1 ]; then
    say "Three identities answer for Claude Code here, and none can be granted without a click:"
    say "  Terminal                      — a session in a plain Terminal window inherits its grants"
    say "  $PANE_APP  — every session the launchers start inside tmux"
    say "  $app  — headless and --bg sessions"
  elif [ "$runs" -eq 1 ] && sessions_disclaim "$exe"; then
    say "Two identities need grants, and neither can be granted without a click:"
    say "  Terminal                      — a session in a plain Terminal window inherits its grants"
    say "  $app  — every headless session, and every session the launchers start inside tmux"
  else
    say "Two identities need grants, and neither can be granted without a click:"
    say "  Terminal                      — every interactive session inherits its grants"
    say "  $app  — every headless session"
  fi
  if [ -n "$VERSION_EXE" ]; then
    say "  (a per-version bundle: the grant is kept under its bundle id, not this path)"
  fi
  say ""
  if [ "$in_app" -eq 1 ]; then
    say "In each '+' picker use Shift-Cmd-G and paste the path of $who above."
    say "A list that shows $who switched on while 'claude-tcc status' calls it an"
    say "OLD ROW holds a row for an older signature of the app: remove it with '-'"
    say "and add the app again."
  else
    say "In each '+' picker use Shift-Cmd-G and paste the bundle path above."
  fi
  say ""

  say "1. Full Disk Access — add Terminal and $who"
  open_pane Privacy_AllFiles; pause_enter

  if [ "$in_app" -eq 1 ]; then say "2. $(override_pane) — add Terminal and $who"
  else say "2. $(override_pane) — add both"; fi
  say "   (the pane Accessibility grants live in on this macOS; macOS 27 renamed it)"
  open_pane Privacy_Accessibility; pause_enter

  say "3. Input Monitoring — only if a tool needs raw key events"
  open_pane Privacy_ListenEvent; pause_enter

  if [ "$in_app" -eq 1 ]; then
    # An app under /Applications is taken by this pane's '+' (the work Mac's
    # owner added three on macOS 27.4, 2027-01-01, and the system database
    # showed each row afterwards). Anthropic's bundle below is not: it sits
    # in a hidden folder and is not running when the pane is open.
    say "4. Screen & System Audio Recording — add Terminal and $who with the '+' button."
    say "   Sending keystrokes and clicks is PROMPT ONLY: it is raised by the first"
    say "   computer-use run of a session inside tmux (nothing in this flake posts"
    say "   events). Approve the entry named '$who' then."
  else
    say "4. Screen & System Audio Recording and Sending keystrokes and clicks — PROMPT ONLY."
    say "   Neither can be pre-added: the Screen Recording pane has no usable '+'"
    say "   for a non-running app, and Sending keystrokes is raised only by the"
    say "   first computer-use run (nothing in this flake posts events). Trigger"
    say "   the prompt instead and approve the entry named 'Claude Code':"
    say "     claude-task \"take a screenshot and describe it\""
  fi
  open_pane Privacy_ScreenCapture; pause_enter

  say "5. Automation — one row per target app (System Events, Safari, Mail,"
  say "   Finder, Reminders, Calendar). These appear only as each target is"
  say "   first driven; there is nothing to pre-add."
  open_pane Privacy_Automation; pause_enter

  say ""
  if [ "$in_app" -eq 1 ]; then
    say "Anthropic's own \"Claude Code\" entry is left with the headless and --bg"
    say "sessions: add it to a list only for what headless sessions should hold."
    say "Whatever it holds, $who has to hold too before sessions inside tmux"
    say "move into the app; privacy status says where that stands."
    say ""
    say "After this, a Claude Code update never costs a click again: the app's"
    say "grants are kept under its bundle id and this Mac's signing certificate,"
    say "and Anthropic's under a requirement that names a Team ID, not a cdhash."
  else
    say "After this, a Claude Code update never costs a click again: the grants"
    say "are keyed to bundle ids whose requirement names a Team ID, not a cdhash."
  fi
}

# THE LAST LOOKUP IS THE BUNDLE'S, on every subcommand and every early return
# (2026-09-27, a mitigation). It is for processes running from ANTHROPIC'S
# bundle: every launch unless per-version bundles are opted in, and any Claude
# Code puts there itself. A per-version executable has one name and needs none
# of this. Anthropic's bundle executable and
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
# back; the status line re-asserts it on every refresh for that reason. What
# would end it is an executable with one name, which is the off-by-default
# experiment (the header). A builtin test, not a fork: the lookup is all that
# matters, and a missing bundle costs nothing.
trap '[ -e "$APP_EXE" ] || :' EXIT

case "${1:-}" in
  # Pruning comes after the answer is printed: a caller whose bound runs out
  # during it still has the path. `refresh` is activation's and a person's, so
  # it always prunes; `path` only when it has just built a bundle.
  refresh) cmd_refresh; rc=$?; prune_bundles; exit "$rc" ;;
  path)    shift; cmd_path "$@"; rc=$?
           [ "$BUILT" = 1 ] && { QUIET=1; prune_bundles; }
           exit "$rc" ;;
  status)  shift; cmd_status "$@" ;;
  prune)   cmd_prune ;;
  fallback) cmd_fallback ;;
  grant)   cmd_grant ;;
  pane-client) cmd_pane_client ;;
  auth)    shift; cmd_auth "$@" ;;
  *)
    say "usage: claude-tcc <refresh|path [--refresh]|status [--porcelain]|fallback|prune|grant|pane-client|auth <service> <client>>"
    say ""
    say "  refresh  make the current version's bundle ready (or relink Anthropic's)"
    say "  path     print the executable a launch should exec; --refresh"
    say "           does what refresh does first, in the same process"
    say "  status   report the grants and the per-version bundles"
  say "  fallback why launches do not use a per-version bundle, if they do not"
    say "  prune    remove old bundles; list the path-keyed rows and their one click"
    say "  grant    open the panes that still need a human click"
    say "  pane-client  who answers for a session inside tmux, and the app it moves into"
    say "  auth     print one client's auth_value for one service (read-only)"
    [ -z "${1:-}" ] && exit 0 || exit 2
    ;;
esac
