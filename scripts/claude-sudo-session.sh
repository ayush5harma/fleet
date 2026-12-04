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
# `secrets.env.age is data, never code`. The script's text is built here, from
# `id -un` alone -- the model's command never reaches it -- so there is no
# path from a tool call into a root shell. macOS shows its own authentication
# panel; the password is typed into that panel and is never seen, passed or
# stored by any part of this. The prompt says who is asking and for what,
# because an unexplained administrator dialog is one a person clicks through.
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
[ -d "$_LIBDIR" ] || _LIBDIR="$HOME/Github/system-config/scripts/lib"
# shellcheck source-path=SCRIPTDIR source=lib/log.sh
. "$_LIBDIR/log.sh"
# shellcheck source=lib/proc.sh
. "$_LIBDIR/proc.sh"

LOG="${CLAUDE_SUDO_LOG:-$HOME/.cache/system-config/claude-sudo-session.log}"
GRANT="${CLAUDE_SUDO_GRANT:-/etc/sudoers.d/zz-claude-session}"
STATE="${CLAUDE_SUDO_STATE:-$HOME/.cache/system-config/claude-sudo-session}"
TTL="${CLAUDE_SUDO_TTL:-43200}"           # 12 h, the cap on the grant
# The TTL is spelled into the script root runs, so it must be a plain number,
# and it is never more than the 12 h the dialog promises (claude-sudo-expire
# enforces the same cap on the file whatever this wrote).
case "$TTL" in ''|*[!0-9]*) TTL=43200 ;; esac
[ "$TTL" -le 43200 ] 2>/dev/null || TTL=43200   # an overflowing digit string fails the test: capped too
DIALOG_BOUND="${CLAUDE_SUDO_DIALOG_BOUND:-120}"
# Overridable so the offline suite can drive the paths that would otherwise
# need a real dialog and real root; both default to the system binaries.
SUDO="${CLAUDE_SUDO_SUDO:-/usr/bin/sudo}"
OSASCRIPT="${CLAUDE_SUDO_OSASCRIPT:-/usr/bin/osascript}"
PROMPT="Claude Code: passwordless sudo on this Mac for 12 hours (removed at session end)"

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

# The script root runs. Built here, from this user and the numeric TTL alone;
# nothing from the tool call reaches it. `command -v` is not used: root's PATH
# is not ours. The deadline is taken when root runs it, so the dialog's wait
# does not shorten the grant -- see THE CAP above.
grant_script() {
  local u; u="$(id -un)"
  cat <<SCRIPT
set -e
d=\$(/bin/date -u -v+${TTL}S +%Y%m%d%H%M%SZ)
t=\$(/usr/bin/mktemp "$(dirname "$GRANT")/.$(basename "$GRANT").XXXXXX")
printf '%s ALL=(ALL) NOTAFTER=%s NOPASSWD: ALL\n' '$u' "\$d" > "\$t"
/bin/chmod 0440 "\$t"
/usr/sbin/chown root:wheel "\$t"
if /usr/sbin/visudo -c -f "\$t" >/dev/null 2>&1; then
  /bin/mv "\$t" "$GRANT"
else
  /bin/rm -f "\$t"
  exit 1
fi
exit 0
SCRIPT
}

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

log_quiet "raising the administrator dialog (session $session)"
run_bounded "$DIALOG_BOUND" "$OSASCRIPT" \
  -e 'on run argv' \
  -e 'do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges' \
  -e 'end run' "$(grant_script)" "$PROMPT" || true

# The FILE is the verdict, never run_bounded's status: the bound kills the
# process group, so a dialog answered in its last moments installs the grant
# and is killed anyway.
if "$SUDO" -n true 2>/dev/null; then
  log_quiet "grant installed at $GRANT (sudo honours it for ${TTL}s, to its NOTAFTER; removed at session end)"
  exit 0
fi

: > "$declined"
log_quiet "no grant (dialog cancelled, timed out, or the rule did not parse) -- not asking again this session"
printf 'claude-sudo-session: no administrator grant was made, so this sudo will prompt or fail on its own. Not asking again in this session.\n' >&2
exit 0
