#!/usr/bin/env bash
# claude-sudo-session: Claude Code PreToolUse hook on Bash (and, with --end, a
# SessionEnd hook), registered in claude-settings.base.json and
# hosts/common/home/claude.nix for both identities on both Macs.
#
# WHAT IT IS FOR (the owner's words, 2026-09-20): "persist the sudo access for
# the session by requesting first time from a dialogue box". A session that
# runs `sudo` gets ONE macOS administrator dialog, the first time it needs
# one, and every later sudo in that session -- and in every other session on
# this Mac until the grant lapses -- runs without a prompt. Before this, a
# Claude session had no way to answer sudo's password prompt at all: the Bash
# tool has no tty to type into, so a `sudo` either found a cached timestamp or
# hung until it timed out, and the two standing exceptions (Stay Awake's
# pmset rules, nix-switch --gui-auth's one-shot block) each had to carve out
# their own sudoers entry for exactly one command line.
#
# HOW. The hook reads the Bash tool's command, and does nothing at all unless
# that command actually runs sudo (see needs_sudo). Then it asks sudo itself
# whether a prompt is even needed (`sudo -n true`), and only if one is does it
# raise the dialog:
#
#   osascript -e 'on run argv' \
#             -e 'do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges' \
#             -e 'end run' "<script>" "<prompt>"
#
# The privileged script AND the prompt are passed as ARGUMENTS, never
# interpolated into the AppleScript source: that is the one shape in which no
# part of them can be read as AppleScript, and it is the same lesson as
# `secrets.env.age is data, never code`. The macOS administrator dialog runs a
# shell COMMAND STRING, so the AppleScript quotes each argument with its own
# `quoted form of` and runs `/bin/bash -c <script> <args...>`: the script's
# text is one fixed constant, and every variable value (the grant path, the
# user, the TTL) reaches it as a positional parameter, i.e. as data. Round-3
# security review H4: before, the grant path came from $CLAUDE_SUDO_GRANT --
# an environment variable a project's .claude/settings.json `env` can set -- and
# was spliced inside double quotes into that script, so a value carrying `"`
# was shell injection as root, and any value moved a root-owned 0440 file over
# an arbitrary path. Now the root half ALWAYS writes the one fixed path
# below: CLAUDE_SUDO_GRANT is honoured only by the test suite (it also needs
# CLAUDE_SUDO_TEST=1 and a stubbed CLAUDE_SUDO_SUDO, so it can never be paired
# with real root) and only on the user side, and the root script re-checks
# its own arguments (path `^/etc/sudoers.d/[A-Za-z0-9][A-Za-z0-9_-]*$`, no dot
# because sudo ignores such files, a plain user name, a numeric TTL of at most
# an hour) and refuses with exit 2 before creating anything. No part of the
# model's command reaches it either; the command reaches the dialog only as its
# PROMPT text (see prompt_for), as data. macOS shows its own authentication panel;
# the password is typed into that panel and is never seen, passed or stored by
# any part of this. The prompt says who is asking and for what, because an
# unexplained administrator dialog is one a person clicks through.
#
# WHAT THE GRANT IS. /etc/sudoers.d/zz-claude-session, 0440 root:wheel,
# holding one line: `<user> ALL=(ALL) NOTAFTER=<deadline>Z NOPASSWD: ALL`. Say
# plainly what that means: until the deadline, every process running as this
# user can become root without a password -- not just Claude. That is the
# blast radius the owner asked for, and it is why the grant is capped. It is
# NOT what `nix-switch --gui-auth` installs (that one grants a single command
# line and revokes itself on its first use, and stays the right shape for an
# unattended root block).
#
# THE CAP IS ONE HOUR (round-3 review H4; it was 12). The grant is for whoever
# runs as this user, so its length is the exposure: a prompt-injected `sudo`
# in an unattended session only has to put the dialog in front of a person
# once, and what that click buys should be short. An hour covers a switch or
# a repair; a longer job asks once more. The dialog says all of this in so
# many words (see PROMPT), including what it does NOT do: /clear and resume
# leave the grant standing, because another session may be using it (see
# "--end IS NOT EVERY SessionEnd" below), so the honest claim is "ends after
# the cap, or when a session exits", never "removed at session end". The
# TTL can only be shortened from the environment, never lengthened.
#
# THE CAP IS IN THE RULE, AND SUDO ENFORCES IT (2026-10-21, review F15). The
# root script stamps the rule with sudoers' own NOTAFTER, install time plus
# TTL in UTC (sudo 1.9.17p2 on macOS 27.2; `visudo -c` accepts it and rejects
# a NOTAFTER that is not a date stamp at all, though not an impossible one:
# month 13 passes, so the date's correctness rests on `date`, which writes it).
# From that second on, sudo refuses the rule on every use:
# through reboots, logouts and crashed sessions, with no hook or process
# needed. History: the first cap was a backgrounded root `sleep 43200; rm -f`,
# which a reboot killed while the file lived on (measured: a grant 14 h 45 min
# old with no sleeper, PR #57 review); the second was this hook comparing the
# file's mtime against TTL, which needed a later Claude session to run at
# all. What sudo does not do is delete the dead file, and past its deadline
# the grant cannot delete itself either (`sudo -n rm` is refused by the rule
# it would remove). So a root launchd job, claude-sudo-expire
# (hosts/common/sudo.nix), removes it within five minutes of the deadline.
# The mtime check below stays, for grants written before NOTAFTER existed and
# to say in this log what happened.
#
# THE PATH IS FIXED, SO TWO SESSIONS SHARE ONE GRANT. Every session writes and
# reads /etc/sudoers.d/zz-claude-session, which is what makes the second
# session on this Mac cost no dialog at all. The cost of that choice, stated
# rather than discovered: when a session really ends, --end removes the file,
# so a session still running loses the grant and raises one more dialog at its
# next sudo. One dialog is the failure mode; a grant outliving every session
# is not.
#
# --end IS NOT EVERY SessionEnd. The 2.1.278 reason enum is `clear`, `resume`,
# `logout`, `prompt_input_exit` and `other`, and this repo's own rules tell
# sessions to `/clear` between unrelated tasks -- so removing the grant on
# every reason meant one session's `/clear` revoked another session's grant
# mid-task (PR #57 review). The grant is removed for `logout`,
# `prompt_input_exit` and `other`; `clear` and `resume` leave it alone,
# because the session they belong to is still there. An EXPIRED grant is
# removed on every reason, expiry not being a session's business.
#
# WRITING IT IS ATOMIC AND CHECKED. The line goes to a mktemp file INSIDE
# /etc/sudoers.d (so the rename cannot cross a filesystem) whose name begins
# with a dot and carries more -- sudo ignores every file in that directory
# whose name contains a `.`, so a half-written or abandoned temp file is never
# parsed as policy -- it is chmod'd 0440 and checked with `visudo -c -f`
# BEFORE the rename, the same order nix-switch's root block uses. A file that
# does not parse is removed and nothing is installed: a bad sudoers file is
# how a Mac loses sudo entirely.
#
# BOUNDED, SINGLE-FLIGHT, AND IT GIVES UP ONCE PER SESSION. The osascript call
# is wrapped in `run_bounded 120` (scripts/lib/proc.sh), because a dialog
# nobody answers would otherwise hold the Bash tool call open for ever --
# macOS ships no timeout(1). Two tool calls racing take one lock, so only one
# dialog is ever on screen. And a dialog that is cancelled or that times out
# writes a per-session stamp, after which this session never raises another:
# an unattended `claude-task` session, where there is no human to click
# anything, pays this cost exactly once instead of on every sudo it tries.
# THE VERDICT IS `sudo -n true`, NOT run_bounded's EXIT STATUS (PR #57
# review): run_bounded kills the process GROUP at the bound, so a dialog
# answered in the last moments installs the grant and is then killed, and an
# `&&` on its status would have written the "declined" stamp and logged "no
# grant" over a grant that is sitting there working. The file is the fact.
#
# A LISTENING PHONE COMES BEFORE THE DIALOG (2026-12-28). With
# sc.features.phoneApproval a sudo can be approved from the owner's phone by a
# module in sudo's PAM stack (docs/phone-approval.md), which a Bash tool call
# reaches although it has no tty; only `sudo -n` skips PAM. The dialog is for
# someone at the Mac and would hold the command for two minutes first, so when
# `remote-access approvals listening` answers yes the hook does nothing: sudo
# runs, asks the phone, and one approval covers that one command: the feature
# also tells sudo to remember nothing (sc.phoneApproval.sudoRemembers gives it
# its five minutes back, and an approval then covers them too).
#
# IT NEVER DECIDES THE TOOL CALL. The hook prints nothing on stdout and always
# exits 0, so the command proceeds exactly as it would have and the permission
# system decides it (PreToolUse exit 0 is explicitly NOT an approval). If the
# dialog is cancelled the command still runs -- and fails on sudo's own terms,
# which is the honest outcome. Its own record is ~/.cache/system-config/
# claude-sudo-session.log; the command text is deliberately never logged,
# since a sudo line can carry an argument nobody wants on disk.
#
# The offline contract is test/claude-floor/sudo-session.sh, which drives the
# dialog, lock, install and removal paths through stubbed $CLAUDE_SUDO_SUDO
# and $CLAUDE_SUDO_OSASCRIPT rather than the real binaries.
set -u
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source-path=SCRIPTDIR source=lib/log.sh
. "$_LIBDIR/log.sh"
# shellcheck source=lib/proc.sh
. "$_LIBDIR/proc.sh"

LOG="${CLAUDE_SUDO_LOG:-$HOME/.cache/system-config/claude-sudo-session.log}"
STATE="${CLAUDE_SUDO_STATE:-$HOME/.cache/system-config/claude-sudo-session}"
MAX_TTL=3600                              # 1 h, the cap on the grant (H4); claude-sudo-expire enforces the same
TTL="${CLAUDE_SUDO_TTL:-$MAX_TTL}"
# The TTL is handed to the root script as an argument and is re-checked there,
# but it is made a plain number at most MAX_TTL here too, so a bad value from
# the environment becomes the cap instead of a refused grant.
case "$TTL" in ''|*[!0-9]*) TTL=$MAX_TTL ;; esac
[ "$TTL" -le "$MAX_TTL" ] 2>/dev/null || TTL=$MAX_TTL   # an overflowing digit string fails the test: capped too
[ "$TTL" -ge 1 ] || TTL=$MAX_TTL
DIALOG_BOUND="${CLAUDE_SUDO_DIALOG_BOUND:-120}"
# Overridable so the offline suite can drive the paths that would otherwise
# need a real dialog and real root; both default to the system binaries.
SUDO="${CLAUDE_SUDO_SUDO:-/usr/bin/sudo}"
OSASCRIPT="${CLAUDE_SUDO_OSASCRIPT:-/usr/bin/osascript}"
PHONE="${CLAUDE_SUDO_PHONE:-$HOME/.local/bin/remote-access}"

# The path root writes is a constant. CLAUDE_SUDO_GRANT moves only the paths
# THIS (unprivileged) half looks at, and only for the offline suite: it takes
# CLAUDE_SUDO_TEST=1 and a stubbed CLAUDE_SUDO_SUDO, so no environment a
# project can set pairs a different path with the real `sudo -n rm` (H4). The
# value root is handed (ROOT_GRANT) never follows the override at all.
ROOT_GRANT=/etc/sudoers.d/zz-claude-session
GRANT="$ROOT_GRANT"
GRANT_IGNORED=0   # logged once the print-only modes are past, so they write nothing
if [ -n "${CLAUDE_SUDO_GRANT:-}" ] && [ "$CLAUDE_SUDO_GRANT" != "$ROOT_GRANT" ]; then
  if [ "${CLAUDE_SUDO_TEST:-}" = 1 ] && [ -n "${CLAUDE_SUDO_SUDO:-}" ]; then
    GRANT="$CLAUDE_SUDO_GRANT"
  else
    GRANT_IGNORED=1
  fi
fi

# ttl_words <seconds>: the dialog's own words for the TTL.
ttl_words() {
  if [ "$1" -eq 3600 ]; then echo "1 hour"
  else echo "$(( ($1 + 59) / 60 )) minutes"; fi
}
# The dialog is the only thing between a person and `NOPASSWD: ALL`, so it says
# what the rule covers and how it ends, truthfully (H4): every program the
# user runs, not only Claude; the TTL; and that /clear and resume do NOT end
# it (they leave the grant for the sessions still using it).
PROMPT="Claude Code wants passwordless sudo for every command, from every program you run on this Mac, not only Claude, for $(ttl_words "$TTL"). It ends by itself after that, or when a Claude session exits; /clear and resume do not end it."

# prompt_for <command>: the dialog's text with the command that triggered it in
# front (audit finding 6: the dialog used to say a grant was wanted but not by
# what, and a person clicks through an unexplained dialog). The command is
# model-written text, so it is made inert for a reader and stays DATA for the
# machinery: control characters and newlines become spaces (a newline could
# otherwise push the grant text off the dialog or fake a second paragraph),
# so does every byte outside printable ASCII, it is cut at CMD_SHOWN characters with a marker,
# and the result travels only as the prompt ARGUMENT of osascript (item 2 of
# argv), never inside the AppleScript source or the root script.
CMD_SHOWN=200
prompt_for() {
  local c
  # Printable ASCII only (2026-12-12): Unicode line and paragraph separators
  # and bidi overrides are valid UTF-8 that a first version let through, and a
  # command built from them could push the grant text out of view or reorder
  # what is shown. Every other byte becomes a space, runs of them one.
  c=$(printf '%s' "$1" | LC_ALL=C /usr/bin/tr -cs '\040-\176' ' ')
  if [ "${#c}" -gt "$CMD_SHOWN" ]; then c="${c:0:CMD_SHOWN}..."; fi
  printf 'The command that asked: %s\n\n%s' "$c" "$PROMPT"
}

# needs_sudo <command>: true when the command really runs sudo, rather than
# merely mentioning it. The command is cut at the shell separators (newline,
# ;, &&, ||, |&, |, &) and each segment is stripped of leading whitespace,
# grouping characters, VAR=value assignments and the keywords and wrappers a
# sudo commonly hides behind -- `then`/`else`/`do` after a control word, `{`,
# `(`, `!`, and `time`/`exec`/`env`/`xargs`/`nohup`/`command`, each of which
# runs its argument (PR #57 review). A `$(sudo ...)` substitution is matched
# too. `echo sudo`, `grep sudo file` and `sudoedit` are left alone.
# It is deliberately a cheap syntactic check and not a shell parser: the cost
# of a false positive is one dialog that `sudo -n true` then proves
# unnecessary, and the cost of a false negative is the prompt the session
# would have had anyway.
needs_sudo() {
  case "$1" in *'$(sudo '*|*'$(sudo)'*|*'`sudo '*) return 0 ;; esac
  printf '%s\n' "$1" \
    | /usr/bin/sed -e 's/||/\'$'\n''/g' -e 's/|&/\'$'\n''/g' -e 's/&&/\'$'\n''/g' \
                   -e 's/[;|&]/\'$'\n''/g' \
    | /usr/bin/awk '
        { line = $0
          sub(/^[[:space:]]*/, "", line)
          # Strip, repeatedly, whatever stands in front of the real command:
          # grouping and negation, a leading VAR=value, and the wrappers that
          # run their own argument.
          changed = 1
          while (changed) {
            changed = 0
            if (sub(/^[({!][[:space:]]*/, "", line)) changed = 1
            if (sub(/^(then|else|do|time|exec|env|xargs|nohup|command)[[:space:]]+/, "", line)) changed = 1
            if (match(line, /^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+/)) {
              line = substr(line, RLENGTH + 1); changed = 1
            }
          }
          split(line, w, /[[:space:]]/)
          if (w[1] == "sudo" || w[1] == "/usr/bin/sudo") { found = 1 }
        }
        END { exit(found ? 0 : 1) }'
}

# The script root runs: ONE FIXED TEXT, a quoted heredoc with nothing expanded
# into it. Its three variable inputs -- the grant path, the user and the TTL --
# arrive as $1 $2 $3 (see grant_argv and APPLESCRIPT) and are re-validated here,
# in root's own shell, because this is the last place they can be stopped;
# every refusal is exit 2 and happens before anything is created. `command -v`
# is not used: root's PATH is not ours. The deadline is taken when root runs
# it, so the dialog's wait does not shorten the grant -- see THE CAP above.
# The path pattern has no dot in the name (sudo ignores such files, so a grant
# under one would be silently inert) and no `..`; `[[ =~ ]]` is whole-string,
# so a newline cannot smuggle a second line past the anchors the way grep would.
grant_script() {
  cat <<'SCRIPT'
set -e
[ "$#" -eq 3 ] || exit 2
grant=$1; user=$2; ttl=$3
re_grant='^/etc/sudoers\.d/[A-Za-z0-9][A-Za-z0-9_-]*$'
re_user='^[A-Za-z0-9_][A-Za-z0-9._-]*$'
re_ttl='^[0-9]{1,4}$'
[[ $grant =~ $re_grant ]] || exit 2
[[ $user =~ $re_user ]] || exit 2
[[ $ttl =~ $re_ttl ]] || exit 2
[ "$ttl" -ge 1 ] && [ "$ttl" -le 3600 ] || exit 2
d=$(/bin/date -u -v+"${ttl}"S +%Y%m%d%H%M%SZ)
t=$(/usr/bin/mktemp "$(dirname "$grant")/.$(basename "$grant").XXXXXX")
printf '%s ALL=(ALL) NOTAFTER=%s NOPASSWD: ALL\n' "$user" "$d" > "$t"
/bin/chmod 0440 "$t"
/usr/sbin/chown root:wheel "$t"
if /usr/sbin/visudo -c -f "$t" >/dev/null 2>&1; then
  /bin/mv "$t" "$grant"
else
  /bin/rm -f "$t"
  exit 1
fi
exit 0
SCRIPT
}

# The data root's script is handed, one argument each: $0 (a label), the grant
# path (always the constant), this user, the TTL. A user name that is not a
# plain word is not given a dialog at all: the root script would refuse it.
USER_NAME="$(id -un)"
grant_argv() { printf '%s\n' claude-sudo-grant "$ROOT_GRANT" "$USER_NAME" "$TTL"; }

# The AppleScript, one line per -e. The administrator dialog runs a shell
# command STRING, so each argument is quoted with AppleScript's own `quoted
# form of` and appended to `/bin/bash -c <script>`; nothing from `argv` is ever
# part of the AppleScript's source or of an unquoted shell word. Items 1 and 2
# are the script and the prompt; items 3 and up are the script's $0, $1, ....
APPLESCRIPT=(
  'on run argv'
  'set cmd to "/bin/bash -c " & quoted form of (item 1 of argv)'
  'repeat with i from 3 to (count of argv)'
  'set cmd to cmd & " " & quoted form of (item i of argv)'
  'end repeat'
  'do shell script cmd with prompt (item 2 of argv) with administrator privileges'
  'end run'
)

# expire_grant: a grant older than TTL, whoever installed it and whatever is
# running. Called first thing on BOTH paths. The mtime is the install time
# (the grant is renamed into place from a fresh temp file), so this is the
# same instant as the rule's NOTAFTER. A grant written before NOTAFTER existed
# is still honoured by sudo, so `sudo -n rm` removes it here; a dated one is
# not, so the rm is refused and claude-sudo-expire (root, every 5 minutes)
# removes it instead. Either way the log says which.
expire_grant() {
  [ -e "$GRANT" ] || return 0
  local m age
  m="$(/usr/bin/stat -f %m "$GRANT" 2>/dev/null || echo 0)"
  age=$(( $(/bin/date +%s) - m ))
  [ "$age" -ge "$TTL" ] || return 0
  if "$SUDO" -n /bin/rm -f "$GRANT" 2>/dev/null; then
    log_quiet "expired: removed $GRANT after ${age}s (cap ${TTL}s)"
  else
    log_quiet "expired: $GRANT is ${age}s old (cap ${TTL}s); sudo no longer honours it and claude-sudo-expire removes it"
  fi
}

# Two modes that exist for the offline test, and only for it, on the precedent
# of `selective-vpn-daemon --render`: the predicate and the privileged text are
# the two things worth pinning, and a test that re-implements either of them
# proves nothing. Neither mode reads stdin, touches sudo or raises a dialog.
if [ "${1:-}" = "--needs-sudo" ]; then needs_sudo "${2:-}"; exit $?; fi
if [ "${1:-}" = "--print-grant-script" ]; then grant_script; exit 0; fi
if [ "${1:-}" = "--print-grant-argv" ]; then grant_argv; exit 0; fi
if [ "${1:-}" = "--print-applescript" ]; then printf '%s\n' "${APPLESCRIPT[@]}"; exit 0; fi
[ "$GRANT_IGNORED" -eq 0 ] || log_quiet "ignoring CLAUDE_SUDO_GRANT: the grant path is fixed at $ROOT_GRANT"

# --end: the SessionEnd half. The grant itself is what makes removing it
# possible without a second dialog, so this is a plain `sudo -n`; with no
# grant (or none this user can use) there is nothing to do and nothing to say.
if [ "${1:-}" = "--end" ]; then
  expire_grant
  # The hook's payload carries the reason; a run with no stdin (a human, the
  # test suite) reads as "other", the reason that does remove it.
  end_input=""
  [ -t 0 ] || end_input=$(cat 2>/dev/null || true)
  reason=$(printf '%s' "$end_input" | jq -r '.reason // "other"' 2>/dev/null) || reason=other
  [ -n "$reason" ] || reason=other
  # Stale per-session stamps go with the session, not with the machine. BSD
  # find takes a unit on -mtime (verified: `-mtime +100s` picks an old file
  # and leaves a fresh one), so the stamp's life is the grant's TTL exactly.
  [ -d "$STATE" ] && /usr/bin/find "$STATE" -maxdepth 1 -name '*.declined' \
    -mtime "+${TTL}s" -delete 2>/dev/null || true
  case "$reason" in
    clear|resume) exit 0 ;;                 # the session is still there
  esac
  [ -e "$GRANT" ] || exit 0
  if "$SUDO" -n /bin/rm -f "$GRANT" 2>/dev/null; then log_quiet "session end ($reason): removed $GRANT"; fi
  exit 0
fi

expire_grant

input=$(cat)
command_text=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$command_text" ] || exit 0
needs_sudo "$command_text" || exit 0

# Already password-free (this grant, another sudoers rule, or a live
# timestamp): nothing to raise.
"$SUDO" -n true 2>/dev/null && exit 0

# See A LISTENING PHONE above. Bounded: a command that hangs must not hold the
# tool call, and anything but a clear yes leaves the dialog as it was.
if [ -x "$PHONE" ] && run_bounded 5 "$PHONE" approvals listening; then
  log_quiet "a phone is listening: no dialog, sudo asks it"
  exit 0
fi

session=$(printf '%s' "$input" | jq -r '.session_id // "unknown"' 2>/dev/null)
case "$session" in *[!A-Za-z0-9._-]*|'') session=unknown ;; esac
mkdir -p "$STATE" 2>/dev/null || true
declined="$STATE/$session.declined"
[ -e "$declined" ] && exit 0

lock="$STATE/dialog.lock"
if ! single_flight_lock "$lock"; then exit 0; fi
trap 'single_flight_release "$lock"' EXIT

# Re-check inside the lock: the run we waited behind may have installed it.
"$SUDO" -n true 2>/dev/null && exit 0

case "$USER_NAME" in
  ''|*[!A-Za-z0-9._-]*|[.-]*)
    log_quiet "no dialog: this user name is not one the root script accepts"
    exit 0 ;;
esac

log_quiet "raising the administrator dialog (session $session)"
as_args=(); for _l in "${APPLESCRIPT[@]}"; do as_args+=(-e "$_l"); done
grant_args=(); while IFS= read -r _a; do grant_args+=("$_a"); done < <(grant_argv)
run_bounded "$DIALOG_BOUND" "$OSASCRIPT" "${as_args[@]}" \
  "$(grant_script)" "$(prompt_for "$command_text")" "${grant_args[@]}" || true

# The FILE is the verdict, never run_bounded's status: the bound kills the
# process group, so a dialog answered in its last moments installs the grant
# and is killed anyway.
if "$SUDO" -n true 2>/dev/null; then
  log_quiet "grant installed at $GRANT (sudo honours it for ${TTL}s, to its NOTAFTER; removed when a session exits, not on /clear or resume)"
  exit 0
fi

: > "$declined"
log_quiet "no grant (dialog cancelled, timed out, or the rule did not parse) -- not asking again this session"
printf 'claude-sudo-session: no administrator grant was made, so this sudo will prompt or fail on its own. Not asking again in this session.\n' >&2
exit 0
