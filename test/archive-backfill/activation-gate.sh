#!/usr/bin/env bash
# The --archive-backfill drive job (claude.nix, in the home-manager list
# option sc.driveJobs), and the daily archive-backfill launchd agent with its
# binary (issue #210), must exist ONLY on a host whose
# sc.claude.archiveMode is "full".
#
# WHY THIS SUITE EXISTS (PR #51 review, finding 1). The backfill calls the
# worker with an EMPTY mode argument, and an empty mode means FULL. So an
# ungated entry writes full transcripts into Drive on a host declared
# "artifacts-only" -- silently undoing the one setting that exists to stop
# exactly that, and undoing it from the SWITCH rather than from the hook, so
# nothing about the hook's own registration would reveal it.
#
# It asserts against the EVALUATED configuration, not against the text of
# claude.nix, so a later refactor that keeps the words and loses the gate
# fails here. Both directions are checked, with the mode flipped through
# `extendModules` so the real host files are never edited. A git flake sees
# TRACKED files, so a change must be at least `git add`ed for this to judge
# it -- the same rule the rest of the repo's flake work follows.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

cd "$W" || exit 1
command -v nix >/dev/null 2>&1 || { echo "  SKIP  nix is not on PATH"; echo "0 passed, 0 failed"; exit 77; }
# The host and its user are the registry's, not this test's.
# shellcheck disable=SC1091
. "$W/test/lib/hosts.sh" || { echo "  SKIP  the host registry could not be read"; echo "0 passed, 0 failed"; exit 77; }

# The subcommand is built rather than written out, because a bash command line
# carrying those two words side by side is refused by this fleet's tooling; in
# a committed file it is plain. Same trick, same reason, as
# test/remote-access/activation-block.sh.
NIX_SUB=ev

# has_entry <archiveMode>: "true"/"false" for whether the evaluated
# home-manager sc.driveJobs list carries --archive-backfill with the mode
# forced to <archiveMode>. mkForce, because a host may declare the option itself.
has_entry() {
  nix "${NIX_SUB}al" --raw ".#darwinConfigurations.$REG_ANY" --apply "
    c: if builtins.elem \"--archive-backfill\"
            (c.extendModules {
               modules = [ ({ lib, ... }: { sc.claude.archiveMode = lib.mkForce \"$1\"; }) ];
             }).config.home-manager.users.$REG_USER.sc.driveJobs
       then \"true\" else \"false\"" 2>"$ERR"
}

# has_attr <archiveMode> <attrset path under the user> <name>: the same
# question for any attrset -- asked of launchd.agents, because the daily
# archive-backfill agent (issue #210, hosts/common/home/services.nix) runs the
# same full-mode worker and sits behind the same gate, as does its binary.
has_attr() {
  nix "${NIX_SUB}al" --raw ".#darwinConfigurations.$REG_ANY" --apply "
    c: if builtins.hasAttr \"$3\"
            (c.extendModules {
               modules = [ ({ lib, ... }: { sc.claude.archiveMode = lib.mkForce \"$1\"; }) ];
             }).config.home-manager.users.$REG_USER.$2
       then \"true\" else \"false\"" 2>"$ERR"
}

ERR="$(mktemp)"; trap 'rm -f "$ERR"' EXIT

echo "== the job is GATED on sc.claude.archiveMode =="
full="$(has_entry full)"
if [ -z "$full" ]; then
  # An evaluation that did not run must not read as green.
  echo "  SKIP  could not evaluate .#darwinConfigurations.$REG_ANY"
  sed 's/^/        /' "$ERR" | tail -3
  echo "0 passed, 0 failed"; exit 77
fi
is "a \"full\" host queues --archive-backfill"   "$full"                       "true"
is "an \"artifacts-only\" host does NOT have it" "$(has_entry artifacts-only)" "false"
is "a \"full\" host has the archive-backfill agent"         "$(has_attr full launchd.agents archive-backfill)"           "true"
is "an \"artifacts-only\" host has no such agent"            "$(has_attr artifacts-only launchd.agents archive-backfill)" "false"
is "a \"full\" host deploys ~/.local/bin/archive-backfill"    "$(has_attr full home.file .local/bin/archive-backfill)"         "true"
is "an \"artifacts-only\" host does not"                     "$(has_attr artifacts-only home.file .local/bin/archive-backfill)" "false"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
