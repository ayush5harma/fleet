# shellcheck shell=bash
# Sourced by every suite here before anything runs claude-tcc.
#
# WHY (2026-12-22): a probe meant for a sandbox ran with the real HOME, because
# a scratch file it sourced had been overwritten, and built a bundle in the
# real Claude Code directory. A suite that is about to treat a directory as
# Claude Code's own ends here when that directory is inside the real user's
# home, whatever HOME says by now.
#
# guard_claude_root <directory>...
guard_claude_root() {
  local real dir root
  real="$(/usr/bin/id -P 2>/dev/null | /usr/bin/cut -d: -f9)"
  real="$(cd "$real" 2>/dev/null && /bin/pwd -P)"
  [ -n "$real" ] || { echo "ABORT: cannot tell where the real home is" >&2; exit 1; }
  for root in "$@"; do
    [ -n "$root" ] || { echo "ABORT: an empty Claude Code root" >&2; exit 1; }
    # The nearest part that exists, with its links followed.
    dir="$root"; while [ ! -d "$dir" ]; do dir="$(dirname "$dir")"; done
    dir="$(cd "$dir" 2>/dev/null && /bin/pwd -P)"
    case "${dir:-$root}/" in
      "${real%/}"/*)
        echo "ABORT: $root is inside the real home; a suite must not touch it" >&2
        exit 1 ;;
    esac
  done
}

# No suite here reads this Mac's own identity apps (2027-01-01). What
# claude-tcc reports depends on them, and on a Mac that starts pane sessions
# inside one, the cases written for Anthropic's entry failed. Set, even empty,
# this wins over paths.env (scripts/lib/identity.sh); a suite that is about
# the apps points it at its own table.
export SC_IDENTITIES_SRC=""
