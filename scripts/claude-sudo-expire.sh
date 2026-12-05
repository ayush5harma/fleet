#!/bin/bash
# claude-sudo-expire: the ROOT launchd daemon (hosts/common/sudo.nix) that
# removes Claude's session sudo grant, /etc/sudoers.d/zz-claude-session, once
# it is past its deadline. Review finding F15: before this, the grant was
# removed only by a later Claude hook, so a Mac where no session ran again
# kept `<user> ALL=(ALL) NOPASSWD: ALL` for as long as nothing looked.
#
# The deadline is in the rule itself (scripts/claude-sudo-session.sh writes
# `NOTAFTER=<yyyymmddHHMMSS>Z`), and sudo enforces it on every use, so this job
# is not what ends the grant's power: it removes a file that is already
# inert. That matters because past its deadline the grant can no longer
# remove itself (`sudo -n rm` is refused by the very rule it would delete).
# A rule with no NOTAFTER (written by the hook before 2026-10-21) has only its
# mtime to go by, and goes once that is older than the cap (1 h since round-3
# review H4; the hook's cap was 12 h before, so a 12 h grant already on a Mac
# is cut to 1 h from its install time). A rule this job cannot read a date
# from is treated the same.
# And a NOTAFTER later than mtime + 1 h is cut back to that: the hook picked
# the date (its TTL can come from its environment), and this job is the one
# enforcer that does not take the hook's word for it (PR #215 review, L3).
#
# Root, so it touches exactly one fixed path and nothing else; `rm -f` on a
# symlink removes the link. Silent when there is nothing to do; one line on
# stdout per removal, and stderr for a removal that failed, both of which
# launchd appends to /var/log/claude-sudo-expire.log. Always exits 0: a
# failure is logged and the next run, five minutes later, tries again.
#
# One race is left on purpose (review L5): if the hook renames a fresh grant
# into place between this job reading the old one's dates and its `rm -f`,
# the fresh one goes too. That fails closed (the next sudo asks for the
# dialog again), the window is milliseconds, and closing it would need a lock
# the unprivileged hook and this root job both honour.
#
# The overrides exist for test/claude-floor/sudo-expire.sh only. launchd
# passes none of them, and a user cannot set a root daemon's environment.
set -u

GRANT="${CLAUDE_SUDO_GRANT:-/etc/sudoers.d/zz-claude-session}"
TTL=3600
NOW="${CLAUDE_SUDO_EXPIRE_NOW:-$(/bin/date -u +%s)}"

say() { printf '%s claude-sudo-expire: %s\n' "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" "$1"; }

[ -e "$GRANT" ] || [ -L "$GRANT" ] || exit 0

# deadline: the rule's NOTAFTER in epoch seconds, capped at the mtime plus
# TTL; the capped time alone when there is no readable NOTAFTER.
m=$(/usr/bin/stat -f %m "$GRANT" 2>/dev/null || echo 0)
deadline=$(( m + TTL ))
how="its mtime plus ${TTL}s (no NOTAFTER)"
stamp=$(/usr/bin/sed -n 's/.*NOTAFTER=\([0-9]\{14\}\)Z.*/\1/p' "$GRANT" 2>/dev/null | /usr/bin/head -n 1)
notafter=""
if [ -n "$stamp" ]; then
  notafter=$(/bin/date -j -u -f '%Y%m%d%H%M%S' "$stamp" +%s 2>/dev/null) || notafter=""
fi
if [ -n "$notafter" ]; then
  if [ "$notafter" -le "$deadline" ]; then
    deadline=$notafter; how="its NOTAFTER"
  else
    how="its mtime plus ${TTL}s (its NOTAFTER is later than that cap)"
  fi
fi

[ "$NOW" -ge "$deadline" ] || exit 0

if /bin/rm -f "$GRANT"; then
  say "removed $GRANT, $(( NOW - deadline ))s past $how"
else
  say "could not remove $GRANT ($(( NOW - deadline ))s past $how)" >&2
fi
exit 0
