#!/usr/bin/env bash
#
# The offline suites for the Claude Code settings floor and its hooks.
#
#   bash test/claude-floor/run-all.sh
#
# Same shape as test/one-scheme and test/resilience: every suite builds its
# own world under `mktemp -d`, nothing here needs the network, a Claude
# account, root or a running session, and no real settings file, sudoers file
# or Drive path is read or written. They run from any clone or worktree, each
# resolving the checkout from its own path.
#
# All of them ASSERT (there are no evidence-only scripts here), so this
# runner's exit status is theirs, and a SKIP inside one fails it too:
#   resume-account-switch.sh  the resume-from-summary pass when the session
#                     began on the other login: Claude Code's refusal is its
#                     own status, never overridden unless the owner said so,
#                     and the launcher on a terminal does not call it a failure
#   bypass-allow.sh   the PermissionRequest hook's whole contract as nine
#                     inputs: the one mode that gets the allow object byte for
#                     byte, the five that get silence, the three malformed
#                     inputs, and that the mode is matched exactly
#   sudo-session.sh   the PreToolUse sudo hook's two checkable halves: which
#                     commands really run sudo (and the one false positive
#                     that is accepted on purpose), and the script root would
#                     be asked to run -- 0440, root:wheel, `visudo -c` before
#                     the rename, a dot-prefixed temp name sudo ignores, and
#                     the 12 h cap stamped into the rule as sudo's own
#                     NOTAFTER -- plus that the hook itself decides nothing
#   sudo-session-prompt.sh  the administrator dialog shows the command that
#                     asked, cut and flattened, and a command full of quotes,
#                     `"; do shell script` and newlines arrives as inert text
#                     (the AppleScript and the root script do not change)
#   claude-guard-bash.sh  claude-guard refuses a Bash command that names a
#                     credential store (after quotes, ~ and $HOME are
#                     normalised) without echoing the command; and the cases
#                     that get past it on purpose, so it is not read as a sandbox
#                     and writes nothing on the paths that return early
#   sudo-expire.sh    the root job that removes that grant once it is past
#                     its NOTAFTER (or, undated, 12 h past its mtime), never
#                     before, and only at its one path (review F15)
#   delegation-guard.sh  the PostToolUse accountant and the PreToolUse gate:
#                     the row's three columns and that the CONTENT is never
#                     one of them, an Agent row counting only its report, a
#                     SUBAGENT's own call being neither accounted nor gated,
#                     the gate applying only on the flagship (env var, else
#                     the live model the status line records), every refused
#                     shape with its message and every allowed one, the
#                     budget, and the status line's `direct` field
#   floor-merge.sh    what ~/.claude/settings.json ends up holding, by running
#                     claude.nix's own jq expression: the three hooks, BOTH
#                     SessionEnd commands (the merge replaces that array, so
#                     a base-file entry would vanish), the deny floor with the
#                     rm shapes, the empty ask list and the 2026-09-20 keys,
#                     and (2026-11-30) the effort and compaction starting
#                     values and which hooks are async: the accountant only
#   footer-links.sh   sc.claude.footerLinks: its default, its type, and that a
#                     link a host declares reaches the settings merge as declared
#   plugins-declared.sh  pending's out-of-flake plugin check against the built
#                     generation's claude-plugins-ensure call, including that
#                     its --absent list is not read as a declaration
#   ecc-rules.sh      ECC's common rule pack is not deployed, the language
#                     packs are, and a Mac that has the old folder loses it
#   statusline-fleet.sh the status line's fleet word and detached feed to
#                     `fleet quota ingest-statusline`, with every way it can
#                     be absent leaving the line as it was
#   hold-notice.sh    the UserPromptSubmit hook that blocks a prompt while
#                     this session's login is on hold: one jq on the cached
#                     quota file, the commands to continue on the other login
#                     or to stay (--over), let through for SC_FLEET_OVER=1,
#                     silent in headless runs, under `fleet pause`, on a
#                     stale reading or a login that is not on hold
#   fleet-session-end.sh the SessionEnd hook that exports the fleet's state:
#                     it returns before a slow command finishes, runs fleet
#                     export then claude-hive --sessions-only from a detached
#                     worker, kills a hung one at its bound and still runs
#                     the next, never fails the hook, and skips a nested
#                     session. floor-merge.sh also holds the fleet hooks on
#                     and off (sc.fleet.enable) and that the hook command
#                     reaches fleet with a PATH that lacks ~/.local/bin
#   plugins-ensure.sh claude-plugins-ensure.sh against a stub claude: the
#                     install path, and --absent (uninstall at user scope,
#                     remove a marketplace nothing else uses, bounded, never
#                     fatal, silent when already gone)
#   compaction-spec.sh the PreCompact hook run against a scratch HOME (prints
#                     the spec byte for byte, exits 0 with or without it) and
#                     the spec's contract: the twelve headings in order and
#                     one phrase per must-have, so none is edited out unseen
#
# What is NOT here, because it cannot be: the administrator dialog itself and
# the sudoers file it writes (a human clicks it, and it needs root), and the
# by-effect runs against the real binary -- `claude -p --settings <file>` for
# the hook and the deny rules -- which are in the PR body as commands to
# re-run rather than as assertions, since they cost a session each.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call BSD tools by absolute path where it matters, but they also
# run plain jq, sed and awk: seed a PATH that has both the Nix profile and
# /usr/bin, the way a login shell here does. `nix` itself lives in the
# default profile on these Macs (Determinate Nix; /run/current-system/sw/bin
# has none), and without it sudo-expire's four flake checks skipped while
# this runner printed GREEN (review round 3, L2).
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="resume-account-switch.sh bypass-allow.sh sudo-session.sh sudo-session-prompt.sh claude-guard-bash.sh sudo-expire.sh delegation-guard.sh floor-merge.sh footer-links.sh plugins-declared.sh plugins-ensure.sh ecc-rules.sh statusline-fleet.sh fleet-session-end.sh hold-notice.sh compaction-spec.sh"
LOGDIR="$(mktemp -d)"
rc=0 skipped=0

# A suite that passes with a SKIP line in it did not run everything it
# asserts, so it is not GREEN: SKIPPED fails the runner, with the lines. A
# suite that could not run at all exits 77 (a tool is missing): SKIPPED too,
# and the runner exits 77 unless something failed.
for s in $ASSERTING; do
  printf '=== %-20s ' "$s"
  bash "$s" > "$LOGDIR/$s.out" 2>&1; st=$?
  if [ "$st" -eq 77 ]; then
    skipped=1
    printf 'SKIPPED  (%s)\n' "$(grep -m1 SKIP "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  elif [ "$st" -eq 0 ]; then
    skips=$(grep -c '^[[:space:]]*SKIP' "$LOGDIR/$s.out")
    if [ "$skips" -gt 0 ]; then
      rc=1
      printf 'SKIPPED  (%s; %s check group(s) did not run)\n' "$(tail -1 "$LOGDIR/$s.out")" "$skips"
      grep '^[[:space:]]*SKIP' "$LOGDIR/$s.out" | sed 's/^/    /'
    else
      printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out")"
    fi
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
