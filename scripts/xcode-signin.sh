#!/usr/bin/env bash
# Sign in to Apple with xcodes, then fetch the latest Xcode into the local
# installer cache (and expand it, when asked, on the spot).
#
# Why this exists as a separate, interactive-only helper:
#
#   `xcodes` is the ONLY way through Apple's sign-in gate. Its own "Apple ID:"
#   / "Apple ID Password:" prompt (plus the two-factor code) is the way in,
#   and xcodes itself writes those credentials to the LOGIN KEYCHAIN
#   (generic-password service com.robotsandpencils.xcodes; `xcodes signout`
#   clears them). xcodes 2.0.x (the overlay pins 2.0.3 since 2026-09-13,
#   because nixpkgs' 1.6.2 can no longer pass Apple's sign-in: the answer is
#   an HTML page its decoder rejects) does read XCODES_USERNAME and
#   XCODES_PASSWORD, and this fleet deliberately does not use them: nothing
#   here ever handles or stores the password, and a second copy in another
#   keychain item would park a credential xcodes could not even read.
#
#   fetch-installers.sh deliberately runs the download with stdin from
#   /dev/null, so a missing session fails fast instead of hanging a rebuild or
#   the weekly launchd agent on an invisible prompt. That is correct, but it
#   also means `nix-switch` can never reach the prompt. This helper is that
#   missing path: the same fetch, on a real terminal, with XCODES_INTERACTIVE=1.
#
# Two-factor: Apple sends a code to your trusted devices and xcodes prompts for
# it here. After that the session is reused unattended (weekly installer-refresh
# and activation) until Apple expires it — then run this again.
#
# Usage:
#   xcode-signin [--reset|--check|--activation] <manifest.json> <installers-root>
#
#   --reset      run `xcodes signout` first, forcing a fresh Apple ID + password
#                prompt even when a session is already stored. Use this when the
#                stored account is wrong, or a download keeps failing to
#                authorise.
#   --check      report readiness and change nothing; no network. Exit 0 when
#                Xcode is installed and nothing is waiting on a sign-in; 1 when
#                a sign-in is the fix -- the last unattended fetch left the
#                "no Apple session" marker (fetch-installers.sh writes it
#                when xcodes cannot pass the gate, clears it on success), or
#                the "two-factor code wanted" marker (a stored password
#                whose session Apple expired; xcode-session.2fa), or
#                Xcode is absent and no session is stored; 2 when Xcode is
#                absent but a session is stored (`update-apps` fetches it,
#                nix-switch installs it -- not a sign-in).
#   --activation run from activation (hosts/common/activation.nix). Deliberately
#                incapable of hanging or failing a rebuild: it asks ONLY in
#                the --check=1 state. With a controlling terminal it asks
#                there and waits 60 s for an EXPLICIT answer. With none (a
#                switch started by an agent session or an automation) and
#                this user at the console, it asks in a dialog and, on "Sign
#                in", opens a Terminal window running this script, then
#                waits for that window, bounded. With nobody at the console
#                (the boot-time activation daemon) it stays silent. A
#                timeout asks again next rebuild; only an explicit "no" is
#                throttled, for 7 days. It always exits 0.
#
# The manifest and cache root are passed by the `xcode-signin` alias, which
# takes them from the same Nix `paths` every other consumer uses — never
# re-derive them here.

# `mapfile` needs bash 4+, and the alias invokes us as bare `bash`, which can
# resolve to macOS's /bin/bash 3.2. Re-exec under a Nix bash first — same guard
# as install-apps.sh, and the reason $BASH is then safe to hand to
# fetch-installers.sh below (which has no guard of its own).
if [ -z "${XCODE_SIGNIN_BASH_REEXEC:-}" ] && [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
  export XCODE_SIGNIN_BASH_REEXEC=1
  for _b in /run/current-system/sw/bin/bash \
            /etc/profiles/per-user/"$USER"/bin/bash \
            /nix/var/nix/profiles/default/bin/bash; do
    [ -x "$_b" ] && exec "$_b" "$0" "$@"
  done
  echo "ERROR: xcode-signin requires bash 4+ (current: ${BASH_VERSION:-unknown})" >&2
  exit 1
fi

set -uo pipefail

RESET=0
MODE=signin
ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --reset)      RESET=1; shift ;;
    --check)      MODE=check; shift ;;
    --activation) MODE=activation; shift ;;
    --help|-h) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --*)       echo "Unknown flag: $1" >&2; exit 2 ;;
    *)         ARGS+=("$1"); shift ;;
  esac
done

if [ "${#ARGS[@]}" -ne 2 ]; then
  echo "Usage: xcode-signin [--reset|--check|--activation] <manifest.json> <cache-root>" >&2
  exit 2
fi
MANIFEST="${ARGS[0]}"
ROOT="${ARGS[1]}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Resolve scripts/lib/*.sh from any deploy location: symlinked to ~/.local/bin
# (dirname of the resolved target is the store's scripts/ dir, lib/ its
# sibling) or run straight from a repo checkout. Same probe order as
# scripts/lib/secrets.sh.
_LIBDIR="$SCRIPT_DIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/installers.sh"
unset _LIBDIR

# Activation's PATH is sparse; seed the Nix profile locations the same way the
# other scripts do, so xcodes/jq resolve when this is run from a bare shell.
# The xcodes already on PATH wins over the seeded one: sc_seed_path PREPENDS
# the system profile, so a caller that supplies a newer xcodes (bootstrap.sh's
# pre-switch step, through `nix shell`) was silently answered by the switched
# generation's older binary until 2026-09-13 -- three sign-ins in the fresh-Mac
# guest ran 1.6.2 while every log line said otherwise. XCODES_BIN is honoured
# by fetch-installers.sh too. tools-update's ~/.local/bin copy, the latest
# release, comes first once it exists; the Nix one is for a fresh Mac's first
# switch, before tools-update has run (2026-10-26).
if [ -z "${XCODES_BIN:-}" ] && [ -x "$HOME/.local/bin/xcodes" ]; then XCODES_BIN="$HOME/.local/bin/xcodes"; fi
XCODES_BIN="${XCODES_BIN:-$(command -v xcodes 2>/dev/null || true)}"
sc_seed_path
[ -n "$XCODES_BIN" ] && export XCODES_BIN

# The whole point of the default mode is reaching an interactive prompt. Refuse
# early and clearly rather than inheriting fetch-installers.sh's fail-fast path
# and looking like a mysterious download failure. --check is pure status, and
# --activation decides for itself (and must never fail a rebuild).
if [ "$MODE" = signin ] && [ ! -t 0 ]; then
  echo "ERROR: xcode-signin needs a terminal — Apple's sign-in is interactive." >&2
  echo "  Run it directly in a shell (not from a script, hook, or launchd job)." >&2
  exit 2
fi

# In --activation nothing may abort the rebuild, so a missing tool or manifest
# is a silent skip rather than an error.
missing=""
for tool in "${XCODES_BIN:-xcodes}" jq; do
  command -v "$tool" >/dev/null 2>&1 || missing="$(basename "$tool")"
done
[ -f "$MANIFEST" ] || missing="${missing:-manifest}"
if [ -n "$missing" ]; then
  [ "$MODE" = activation ] && exit 0
  [ "$missing" = manifest ] && { echo "ERROR: manifest not found: $MANIFEST" >&2; exit 1; }
  echo "ERROR: $missing not on PATH (nix-switch installs it)" >&2
  exit 1
fi

# Which manifest entries actually go through Apple's gate. Read from the
# manifest rather than hardcoding "common/Xcode_27_beta.xip", so a version bump
# (or a rename to Xcode 28) needs no change here.
# A Mac that skips Xcode (sc.apps.skip, apps_skip_names in
# scripts/lib/installers.sh) is offered no sign-in for it.
mapfile -t DESTS < <(jq -r --argjson skip "$(apps_skip_names | jq -R . | jq -s -c .)" '
  def stem: split("/") | last | sub("\\.[^.]*$"; "");
  (.apps // .) | to_entries[] | select(.value|type=="object") | select(.value.resolver=="xcodes") | .key
  | select(. as $k | $skip | any(. == $k or . == ($k | split("/") | last) or . == ($k | stem)) | not)' \
  "$MANIFEST")

if [ "${#DESTS[@]}" -eq 0 ]; then
  [ "$MODE" = activation ] && exit 0
  echo "No manifest entry uses the 'xcodes' resolver — nothing to sign in for." >&2
  exit 0
fi

# xcodes stores the Apple ID under the KeychainAccess service
# "com.robotsandpencils.xcodes" — NOT "xcodes", which is what the CLI name and
# `xcodes signout` suggest, and what this script originally probed. Getting it
# wrong is SILENT: `security` simply reports not-found, so the status line
# claimed "no session stored" while a perfectly good credential sat in the
# keychain. Confirmed 2026-08-25 with `security dump-keychain` (there is also a
# class "inet" item holding the Apple session cookie).
XCODES_KEYCHAIN_SERVICE="com.robotsandpencils.xcodes"

has_apple_session() {
  security find-generic-password -s "$XCODES_KEYCHAIN_SERVICE" >/dev/null 2>&1
}

stored_apple_id() {
  security find-generic-password -s "$XCODES_KEYCHAIN_SERVICE" 2>&1 \
    | sed -n 's/.*"acct"<blob>="\(.*\)"/\1/p' | head -1
}

# State, network-free. The installer is temporary now (fetched into the
# cache, expanded, deleted), so readiness is about the INSTALLED Xcode and
# the session: fetch-installers.sh leaves this marker when an unattended
# xcodes download could not pass Apple's gate for want of a session, and
# clears it on the next successful download.
SESSION_MARKER="$HOME/.cache/system-config/xcode-session.missing"
# The stored Apple ID's session expired and Apple wants a two-factor code: an
# unattended fetch saw the prompt and could not answer it (fetch-installers.sh,
# XCODE_2FA_MARKER, says why). A stored credential does NOT make this one go
# away, so it is tested before has_apple_session.
TWOFA_MARKER="$HOME/.cache/system-config/xcode-session.2fa"
xcode_installed() { [ -d /Applications/Xcode.app ]; }
installed_build() { /usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' /Applications/Xcode.app/Contents/version.plist 2>/dev/null || echo "none"; }
# The cached file keeps its .xip name but may hold an Apple Encrypted Archive
# (archive_is_aea in lib/installers.sh); install-apps expands either.
cached_xip() {   # a downloaded, not-yet-installed xip in the cache
  local dest; for dest in "${DESTS[@]}"; do [ -s "$ROOT/$dest" ] && { echo "$ROOT/$dest"; return 0; }; done; return 1
}
# 0 = nothing needs a person; 1 = a sign-in is the fix; 2 = a fetch is the fix
readiness() {
  [ -f "$TWOFA_MARKER" ] && return 1
  if [ -f "$SESSION_MARKER" ] && ! has_apple_session; then return 1; fi
  if ! xcode_installed && ! cached_xip >/dev/null; then
    has_apple_session && return 2 || return 1
  fi
  return 0
}

# ── --check: status only, no side effects ───────────────────────────────────
if [ "$MODE" = check ]; then
  if xcode_installed; then echo "  Xcode.app                        installed (build $(installed_build))"
  else echo "  Xcode.app                        NOT installed"; fi
  if c=$(cached_xip); then echo "  cached download                  $(( $(/usr/bin/stat -f %z "$c") / 1024 / 1024 )) MB awaiting install (nix-switch / install-apps)"; fi
  if has_apple_session; then
    echo "  apple session                    stored ($(stored_apple_id))"
  else
    echo "  apple session                    NOT stored — xcode-signin needed to fetch"
  fi
  [ -f "$SESSION_MARKER" ] && echo "  last unattended fetch            could not pass Apple's gate (no session)"
  [ -f "$TWOFA_MARKER" ] && echo "  last unattended fetch            Apple wanted a two-factor code (session expired)"
  readiness; exit $?
fi

# ── --activation: never hang, never fail the rebuild ────────────────────────
# Narrow, deliberate exception to "activation never downloads" (CLAUDE.md): it
# offers the fetch only when the installer is genuinely unusable, so a healthy
# tree is silent. Everything else — no terminal, no answer, declined — falls
# through to a one-line nudge and exit 0.
# ── A switch with no terminal still has a person to ask ─────────────────────
# A switch started from an agent session or an automation has no controlling
# terminal, and until 2026-12-11 that meant "skip": the switch printed the
# two-factor ERROR, moved on, and nobody was asked (measured that day: two
# switches in a row, the owner at the Mac both times). No terminal is not
# nobody there. When this user owns the console, a dialog asks; on "Sign in" a
# Terminal window runs this same script interactively, so the Apple ID, the
# password and the code are typed into xcodes on a real terminal and nothing
# here sees them (a dialog of ours that collected the code would put a
# credential through this script; xcodes reading a piped code is unproven).
# The switch waits for that window, bounded, and never fails or hangs on it.
#
# Seams, each with a production default that nothing sets:
#   XCODE_SIGNIN_CONSOLE_USER  who owns the console (empty: nobody)
#   XCODE_SIGNIN_ASK           asker: <secs> <message>, prints "Sign in",
#                              "Not now" or "gave-up"; non-zero = no dialog
#   XCODE_SIGNIN_OPEN          opener: <file.command>
#   XCODE_SIGNIN_ASK_SECS      how long the dialog stays up (120)
#   XCODE_SIGNIN_START_SECS    how long the window has to start (90)
#   XCODE_SIGNIN_AWAY_SECS     inside tmux: how long the window's session may have
#                              nobody attached before the switch stops waiting (10)
#   XCODE_SIGNIN_WAIT_SECS     how long the switch waits for the window (900:
#                              a sign-in and, on a fast line, the ~2 GB
#                              download; a slower one finishes in the window
#                              and the next switch installs it). A switch an
#                              agent session started is itself bounded, so
#                              this is not the place for a long wait.
SIGNIN_DIR="$HOME/.cache/system-config/xcode-signin"

console_user_is_me() {
  local cu
  cu="${XCODE_SIGNIN_CONSOLE_USER-$(/usr/bin/stat -f %Su /dev/console 2>/dev/null)}"
  [ -n "$cu" ] && [ "$cu" = "$(/usr/bin/id -un)" ]
}

# Prints the answer. The message and the seconds travel as arguments of the
# script, never spliced into its text.
gui_ask() {
  local secs="$1" msg="$2" out rc
  if [ -n "${XCODE_SIGNIN_ASK:-}" ]; then "$XCODE_SIGNIN_ASK" "$secs" "$msg"; return; fi
  out="$(mktemp "${TMPDIR:-/tmp}/xcode-signin-ask.XXXXXX")" || return 1
  # Bounded past the dialog's own give-up: osascript with no window server to
  # talk to normally fails at once, but "normally" is not a bound.
  bounded_capture "$((secs + 20))" 1 "$out" /usr/bin/osascript \
    -e 'on run argv' \
    -e 'set r to display dialog (item 2 of argv) with title "Xcode needs your Apple sign-in" buttons {"Not now", "Sign in"} default button "Sign in" giving up after ((item 1 of argv) as integer)' \
    -e 'if gave up of r then return "gave-up"' \
    -e 'return button returned of r' \
    -e 'end run' "$secs" "$msg"
  rc=$?
  # bounded_capture puts stderr in the same file, so the answer is matched and
  # never taken as "the first line": an osascript warning ahead of it would
  # otherwise turn a real "Sign in" into "could not show the dialog".
  [ "$rc" -eq 0 ] && /usr/bin/grep -xE 'Sign in|Not now|gave-up' "$out" | /usr/bin/tail -1
  rm -f "$out"
  return "$rc"
}

open_signin_window() {
  if [ -n "${XCODE_SIGNIN_OPEN:-}" ]; then "$XCODE_SIGNIN_OPEN" "$1"; return; fi
  /usr/bin/open -a Terminal "$1"
}

sweep_signin_files() {
  local f p
  for f in "$SIGNIN_DIR"/sign-in.*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    p="${f##*/sign-in.}"; p="${p%%.*}"
    case "$p" in ''|*[!0-9]*) ;; *) kill -0 "$p" 2>/dev/null && continue ;; esac
    rm -f "$f"
  done
  return 0
}

activation_without_terminal() {
  local ask_secs="${XCODE_SIGNIN_ASK_SECS:-120}" wait_secs="${XCODE_SIGNIN_WAIT_SECS:-900}"
  local start_secs="${XCODE_SIGNIN_START_SECS:-90}"
  local away_secs="${XCODE_SIGNIN_AWAY_SECS:-10}"
  case "$away_secs" in ''|*[!0-9]*) away_secs=10 ;; esac
  local answer cmd done_file pid_file wpid n=0 started=0 gone=0 rc msg
  if ! console_user_is_me; then
    echo "  No terminal and nobody at this Mac's screen — skipping sign-in. Run this when convenient:  xcode-signin"
    exit 0
  fi
  msg="The switch cannot download Xcode until you sign in to your Apple ID."
  [ -f "$TWOFA_MARKER" ] && msg="$msg Apple wants a new two-factor code."
  msg="$msg Open a Terminal window to sign in now? You type there; this configuration never sees the password or the code."
  echo "  No terminal: asking in a dialog (waits up to ${ask_secs}s for an answer)..."
  answer="$(gui_ask "$ask_secs" "$msg")" || answer=""
  case "$answer" in
    "Sign in") ;;
    "Not now")
      mkdir -p "$(dirname "$STAMP")" 2>/dev/null || true
      : > "$STAMP" 2>/dev/null || true
      echo "  Skipped — not asking again for 7 days. Run it yourself with:  xcode-signin"
      exit 0 ;;
    gave-up)
      echo "  No answer in ${ask_secs}s — will ask again next rebuild. Or run:  xcode-signin"
      exit 0 ;;
    *)
      echo "  Could not show the sign-in dialog — will ask again next rebuild. Or run:  xcode-signin"
      exit 0 ;;
  esac

  # One set of files per switch ($$): a window left open by a switch that gave
  # up on it must not report into this one. Whatever an earlier switch left is
  # swept (never the set of a switch still waiting: its pid is in the name);
  # a window still running from a dead one keeps its open file and only writes
  # a done-file nobody reads.
  cmd="$SIGNIN_DIR/sign-in.$$.command"; done_file="$SIGNIN_DIR/sign-in.$$.done"; pid_file="$SIGNIN_DIR/sign-in.$$.pid"
  if ! ( umask 077 && mkdir -p "$SIGNIN_DIR" && sweep_signin_files && {
           printf '#!/bin/bash\n'
           printf '# Written by xcode-signin --activation for the switch that is waiting on it.\n'
           printf 'done_file=%q; pid_file=%q\n' "$done_file" "$pid_file"
           # The status is written from an EXIT trap, so a Ctrl-C, a closed
           # window (HUP) or a kill ends the switch's wait at once instead of
           # costing it the whole bound. The trap ignores those signals while
           # it writes: a hangup that lands a moment after the sign-in itself
           # died of one cut the write short in 6 of 12 trial runs (2026-12-11).
           # Ignoring them is itself a command, and a hangup that lands after
           # the EXIT trap has begun and before that command ran made the
           # signal trap `exit` out of it with nothing written (18 of 720
           # isolated runs). So the body raises a flag, in one command with
           # reading the sign-in's status, BEFORE it exits, and a signal trap
           # exits only while the flag is down: then the EXIT trap has not
           # begun and runs whole (0 of 720).
           printf '%s\n' 'finish() { rc=$? fin=1; trap "" HUP INT TERM; trap - EXIT; printf "%s\n" "$rc" > "$done_file.tmp" && mv -f "$done_file.tmp" "$done_file"; rm -f "$pid_file"; }'
           printf '%s\n' "fin=; trap finish EXIT; trap '[ -n \"\$fin\" ] || { fin=1; exit 129; }' HUP; trap '[ -n \"\$fin\" ] || { fin=1; exit 130; }' INT; trap '[ -n \"\$fin\" ] || { fin=1; exit 143; }' TERM"
           printf '%s\n' 'printf "%s\n" "$$" > "$pid_file"'
           # Inside tmux a closed window is not a hangup: where the Terminal
           # start hook put this window in the session `main` (the first
           # window), closing it only detaches, the sign-in stays at its
           # prompt and the switch would wait out its whole bound. So the
           # window watches its own session, and nobody attached for
           # away_secs in a row releases the switch: the status `away`, and
           # the watch ends. The sign-in itself is left alone, because the
           # same reading comes from a client that detached on purpose,
           # switched to another session or was suspended, and whoever comes
           # back can finish there (a download started there runs to its end
           # and the next switch installs it). One tmux query that fails is
           # not an answer; thirty in a row means the server has gone.
           printf 'away_secs=%q\n' "$away_secs"
           printf '%s\n' 'if [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] && command -v tmux > /dev/null 2>&1; then'
           printf '%s\n' '  ( away=0; miss=0'
           printf '%s\n' '    while kill -0 "$$" 2>/dev/null; do'
           printf '%s\n' '      sleep 1'
           printf '%s\n' '      if ! att="$(tmux display-message -p -t "$TMUX_PANE" "#{session_attached}" 2>/dev/null)"; then'
           printf '%s\n' '        miss=$((miss + 1)); [ "$miss" -lt 30 ] || exit 0; continue'
           printf '%s\n' '      fi'
           printf '%s\n' '      miss=0'
           printf '%s\n' '      if [ "$att" = 0 ]; then away=$((away + 1)); else away=0; fi'
           printf '%s\n' '      [ "$away" -ge "$away_secs" ] || continue'
           printf '%s\n' '      kill -0 "$$" 2>/dev/null || exit 0'
           printf '%s\n' '      printf "%s\n" away > "$done_file.away" && mv -f "$done_file.away" "$done_file"'
           printf '%s\n' '      exit 0'
           printf '%s\n' '    done ) > /dev/null 2>&1 &'
           printf '%s\n' 'fi'
           printf 'XCODE_SIGNIN_FROM_SWITCH=1 %q %q %q %q\n' "$BASH" "$SCRIPT_DIR/xcode-signin.sh" "$MANIFEST" "$ROOT"
           printf '%s\n' 'rc=$? fin=1'
           printf '%s\n' 'echo; echo "Done here. A switch still waiting carries on now; otherwise the next one installs Xcode. You can close this window."'
           printf '%s\n' 'exit "$rc"'
         } > "$cmd.tmp" && chmod 700 "$cmd.tmp" && mv -f "$cmd.tmp" "$cmd" ); then
    echo "  Could not prepare the sign-in window — run:  xcode-signin"
    exit 0
  fi
  if ! open_signin_window "$cmd"; then
    rm -f "$cmd"
    echo "  Could not open a Terminal window — run:  xcode-signin"
    exit 0
  fi
  echo "  A Terminal window is asking for the sign-in; waiting for it (up to $((wait_secs / 60))m)..."
  # Three ways out besides the done-file, because the person the switch waits
  # on can walk away: the window never started, the window's process is gone
  # without a status, or the bound. (A window inside tmux that nobody is
  # attached to reports that itself, above, as the status `away`.)
  while [ ! -f "$done_file" ]; do
    if [ "$n" -ge "$wait_secs" ]; then
      echo "  Still waiting on the sign-in window after $((wait_secs / 60))m — carrying on. Finish there; the next switch installs Xcode."
      exit 0
    fi
    if [ -f "$pid_file" ]; then
      started=1
      wpid="$(/usr/bin/head -1 "$pid_file" 2>/dev/null)"
      case "$wpid" in ''|*[!0-9]*) wpid="" ;; esac
      if [ -n "$wpid" ] && ! kill -0 "$wpid" 2>/dev/null; then gone=$((gone + 1)); else gone=0; fi
    elif [ "$started" -eq 1 ]; then
      gone=$((gone + 1))
    elif [ "$n" -ge "$start_secs" ]; then
      rm -f "$cmd"
      echo "  The sign-in window did not start within ${start_secs}s — carrying on. Run:  xcode-signin"
      exit 0
    fi
    # Two looks a second apart: the window removes its pid file a moment after
    # it writes the status.
    if [ "$gone" -ge 2 ]; then
      rm -f "$cmd" "$pid_file"
      echo "  The sign-in window closed without a result — carrying on. Run it again with:  xcode-signin"
      exit 0
    fi
    /bin/sleep 1; n=$((n + 1))
    [ $((n % 60)) -ne 0 ] || echo "  ...waiting on the sign-in window ($((n / 60))m)"
  done
  rc="$(/usr/bin/head -1 "$done_file" 2>/dev/null)"
  if [ "$rc" = away ]; then
    # The window is still there: its files stay for it (a later switch sweeps
    # them), and only the status it wrote for this switch is taken.
    rm -f "$done_file"
    echo "  Nobody is at the sign-in window (its tmux session has no client) — carrying on. It is still open: finish there and the next switch installs Xcode, or run:  xcode-signin"
    exit 0
  fi
  rm -f "$done_file" "$cmd" "$pid_file"
  if [ "$rc" = 0 ]; then
    rm -f "$STAMP" 2>/dev/null
    echo "  Signed in and fetched; this switch installs it next."
  else
    echo "  The sign-in window ended without a download (status ${rc:-unknown}). Run it again with:  xcode-signin"
  fi
  exit 0
}

if [ "$MODE" = activation ]; then
  readiness; r=$?
  [ "$r" -eq 1 ] || exit 0    # 0: fine; 2: the fetch handles it, no person needed

  STAMP="$HOME/.cache/system-config/xcode-signin.stamp"
  if [ -f "$STAMP" ]; then
    age=$(stamp_age "$STAMP")
    if [ "$age" -lt 604800 ]; then
      echo "  Xcode installer still needs fetching — run: xcode-signin  (asked <7d ago)"
      exit 0
    fi
  fi

  if [ -f "$TWOFA_MARKER" ]; then echo "  Xcode cannot be fetched unattended: Apple expired the stored Apple ID's session and wants a two-factor code"
  elif xcode_installed; then echo "  Xcode (build $(installed_build)) cannot be updated unattended: no Apple ID session"
  else echo "  Xcode is not installed and no Apple ID session is stored"; fi

  # A controlling terminal is what separates an interactive `nix-switch` from
  # the boot-time activate-system daemon. Test by actually opening /dev/tty —
  # it exists as a device node either way; only the open fails without one.
  if ! { exec 9<>/dev/tty; } 2>/dev/null; then
    activation_without_terminal   # always exits 0
  fi

  echo "" >&9
  echo "  Apple's sign-in is interactive and the download is ~2 GB." >&9
  [ -f "$TWOFA_MARKER" ] && echo "  Apple sends a NEW code to your devices for this sign-in; type that one." >&9
  printf '  Sign in and fetch it now? [y/N] ' >&9
  reply=""
  read -r -t 60 reply <&9; read_rc=$?
  exec 9>&-
  echo ""

  # Only an EXPLICIT answer is a decision. bash returns >128 on a -t timeout
  # and 1 on EOF; both mean the prompt was never actually answered — scrolled
  # past during a long activation, or nobody at the keyboard. Treating those as
  # "no" and writing the 7-day stamp is how a WANTED action silently vanishes
  # for a week, which is exactly what happened on 2026-08-25: the prompt timed
  # out, the stamp was written, and the next two rebuilds refused to re-ask.
  # Stamp only on a deliberate answer.
  if [ "$read_rc" -gt 128 ]; then
    echo "  No answer in 60s — will ask again next rebuild. Or run:  xcode-signin"
    exit 0
  elif [ "$read_rc" -ne 0 ]; then
    echo "  No input available — will ask again next rebuild. Or run:  xcode-signin"
    exit 0
  fi

  case "$reply" in
    y|Y|yes|YES)
      echo "  Continuing with the sign-in..."
      # From here on, straight to the terminal. Activation's output reaches
      # the owner through nix-switch's pipe, where xcodes' "Enter the 6 digit
      # code" prompt (no trailing newline) sits in a block buffer until
      # xcodes exits, so the owner would be asked for a code they cannot see.
      # The /dev/tty open above proved the terminal exists.
      exec >/dev/tty 2>&1 ;;
    *)
      mkdir -p "$(dirname "$STAMP")" 2>/dev/null || true
      : > "$STAMP" 2>/dev/null || true
      echo "  Skipped — not asking again for 7 days. Run it yourself with:  xcode-signin"
      exit 0
      ;;
  esac
fi

# Report the credential state before touching anything, so a re-run that turns
# out to be a no-op is obvious rather than silent.
if has_apple_session; then
  echo "Stored Apple ID in the login keychain: $(stored_apple_id)"
else
  echo "No Apple ID stored yet — xcodes will prompt and save it to the login keychain."
fi

if [ "$RESET" -eq 1 ]; then
  echo "Clearing the stored credentials (xcodes signout)..."
  "${XCODES_BIN:-xcodes}" signout || true
fi

cat <<'EOF'

xcodes will now ask for:
  Apple ID:
  Apple ID Password:
  (and a two-factor code sent to your trusted devices whenever Apple asks)

Those go straight into xcodes and the login keychain — this script never sees,
logs, or stores them. Afterwards the session is reused unattended.

EOF

rc_all=0
if xcode_installed; then echo "Installed: Xcode.app build $(installed_build) — fetched only if upstream is newer"
else echo "Installed: no Xcode.app"; fi
echo "Cache: $ROOT (the download is deleted once installed)"

echo
# Do NOT try to fix xcodes' stdin from out here. It was tempting (and wrong):
# xcodes runs inside fetch-installers.sh's `while read ... done < <(jq ...)`
# manifest loop, so its stdin is that jq pipe regardless of what this script's
# stdin is. The redirect that actually matters lives at the `xcodes download`
# call site in fetch-installers.sh, reading /dev/tty directly.
#
# --only takes one dest at a time; loop so a multi-entry manifest still works.
for dest in "${DESTS[@]}"; do
  # "$BASH" is guaranteed 4+ by the re-exec guard above; fetch-installers.sh
  # has no guard of its own, so handing it a bare `bash` could land it on 3.2.
  XCODES_INTERACTIVE=1 "$BASH" "$SCRIPT_DIR/fetch-installers.sh" \
    --only "$dest" "$MANIFEST" "$ROOT" || rc_all=1
done

echo
if [ "$rc_all" -eq 0 ]; then
  if c=$(cached_xip); then
    echo "Done. $(basename "$c") is in the cache, not installed yet."
    ans=""
    if [ "${XCODE_SIGNIN_FROM_SWITCH:-}" = 1 ]; then
      # The switch that opened this window is waiting on it and runs
      # install-apps itself, as root, as its very next step; expanding here
      # as well would be two installers on one xip.
      ans="n"
    else
      printf 'Expand it into /Applications now (several minutes)? [Y/n] '
      read -r ans </dev/tty || ans="n"
    fi
    case "$ans" in
      n|N|no|NO) echo "Later: nix-switch installs it (or: install-apps)" ;;
      # --no-uninstall (2026-09-12): this call exists to expand ONE xip that
      # was just fetched, and it is typically the fresh-Mac path (bootstrap
      # --auths runs it). Letting it drive the reconcile would give a Mac set
      # up minutes ago a second strike against every app the user had carried
      # over by hand, and an Xcode install is no evidence about any of them.
      # The next switch does the reconcile, with the day's grace behind it.
      # install-apps runs the whole manifest and exits 1 when ANY entry
      # fails, so its status says nothing about Xcode alone (PR #213 review
      # L10): this step succeeded when the xip was consumed and Xcode is there.
      *) HOSTN="$(sc_host)"
         if ! "$BASH" "$SCRIPT_DIR/install-apps.sh" --no-uninstall \
              --manifest "$MANIFEST" --host "$HOSTN" "$ROOT"; then
           if xcode_installed && ! cached_xip >/dev/null; then
             echo "Xcode is installed; another app in the manifest failed (see above) — the next nix-switch retries it."
           else
             rc_all=1
           fi
         fi ;;
    esac
  else
    echo "Done. Xcode is already current — nothing to install."
  fi
else
  cat <<'EOF'
The fetch did not complete. If Apple rejected the sign-in, re-run with:
  xcode-signin --reset
EOF
fi
exit "$rc_all"
