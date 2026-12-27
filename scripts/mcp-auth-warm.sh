#!/usr/bin/env bash
# Report whether this host's OAuth-gated MCP servers are authenticated.
# It NEVER opens a browser, and it never can.
#
# WHAT THIS USED TO BE, AND WHY IT IS NOT THAT ANY MORE (2026-09-20).
#
# Until today the three OAuth servers -- Atlassian on every host, INDmoney and
# Groww on the personal Mac -- reached Claude Code through `mcp-remote`, a stdio proxy
# that holds its own token cache under ~/.mcp-auth. This script existed to keep
# that cache warm by connecting to each server in turn, so a lapsed grant
# re-authed once at login instead of ambushing a session later.
#
# The design could not work, because the thing it was defending against was not
# a cold cache. EVERY Claude Code process on this Mac starts its own mcp-remote
# child -- interactive sessions, every `claude -p` a script or a subagent runs,
# every `claude --bg` task -- and mcp-remote calls open() on the authorization
# URL ITSELF, unattended, whenever its cached token cannot be refreshed. There
# is no flag to stop it: 0.1.37 and 0.1.18 have no headless, no-browser or
# device-code option (the --device-code and --client-credentials flows in the
# current README arrived in 0.14.x, far newer than either pin). A page opened
# behind a headless run is a page nobody completes, so the grant stays cold and
# the next process opens another one.
#
# Measured on the personal Mac on 2026-09-20: this session's agents ran dozens of
# headless `claude -p` invocations, which left 86 MCP connection logs for these
# three servers and 9 tabs on mcp.atlassian.com plus 1 on indmoney.com in
# Safari. A single `claude mcp list` -- one health check -- reproduced it on
# demand, taking Safari from 5 tabs to 7 while atlassian and indmoney both
# reported "connection timed out after 30000ms", which is mcp-remote sitting on
# a login nobody was there to finish. Groww made it worse again: its FIXED
# callback port (52155) is used with no availability check and no error handler
# on the listen, so a port already held by an orphaned instance CRASHES
# mcp-remote with an unhandled EADDRINUSE -- the "port: 3736" / "port: 32130"
# stack traces this log carried on 2026-09-19 and 2026-09-20.
#
# So the servers moved to Claude Code's NATIVE remote client
# (generate-mcp-config.sh), which behaves the opposite way: it holds and
# refreshes the tokens itself, shares them across every process including
# headless ones, and starts an authorization ONLY when a human asks for it in
# /mcp. An unauthenticated native server is reported, not acted on.
#
# That leaves nothing to warm -- there is no token file this script could
# refresh, and no browser it should ever open. What is still worth having at
# login and once a day is the REPORT: which servers are usable, and which are
# waiting for the one-off /mcp the human has to do. So this is a check.
#
# HOW IT CHECKS. `claude -p` with --strict-mcp-config and a --mcp-config naming
# ONLY the OAuth servers: strict means those are the only servers loaded, so
# nothing else on this Mac is started, no stdio child is spawned, and no
# mcp-remote exists to open anything. Claude Code cannot run an OAuth flow in
# non-interactive mode by design -- it reports the server's tools as
# unavailable instead -- which is exactly the answer this script wants.
# Verified the same day: the identical command against all three
# unauthenticated servers left Safari's tab count at 5 before and 5 after.
#
# Manual run: mcp-auth-warm
set -uo pipefail

# --help first (2026-12-27): it used to be taken for a hostname and
# the command simply ran. Every argument is read, because the shell alias
# passes this Mac's name first.
for _a in "$@"; do
  case "$_a" in
    -h|--help) cat <<'EOF'
Usage: mcp-auth-warm [<hostname>]

Reports whether the MCP servers that need a sign-in have one, for `pending` to
list. It never opens a browser.
EOF
      exit 0 ;;
    -*) echo "mcp-auth-warm: unknown flag: $_a (try --help)" >&2; exit 2 ;;
  esac
done
unset _a

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# sc_claude_bin: the ClaudeCode.app executable rather than the version-named
# binary. This agent's check is a HEADLESS `claude -p` under launchd, the
# context rule (3) of "Permissions that survive Claude Code updates" says MUST
# exec what claude-tcc prints -- it is its own responsible process, so a
# prompt answered here is recorded against whatever path it ran, and until
# 2026-09-20 that was `versions/<x.y.z>`. The library does not assume PATH,
# which matters exactly here: launchd hands this job a store-only PATH with no
# ~/.local/bin on it.
# shellcheck disable=SC1091
. "$_LIBDIR/claude-bin.sh"
unset _LIBDIR

# Host gating: the launchd agent passes the nix-darwin hostname as $1 (see
# hosts/common/home/services.nix). Manual runs fall back exactly the way
# generate-mcp-config.sh does — HostName FIRST, because nix-darwin pins it from
# networking.hostName while macOS renames LocalHostName on a Bonjour collision
# ("<name>-2"), which would silently turn a run on one host into a run for no host at all.
HOSTNAME_ARG="${1:-$(sc_host)}"

sc_seed_path
sc_load_paths

LOG="$HOME/.cache/system-config/mcp-auth-warm.log"
log_init "$LOG"
log() { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }

# The servers needing a human's /mcp, for pending-setup. One record per line,
# TAB-separated: "<launcher>\t<server>". DATA, read field by field and never
# sourced (the filing counts convention). The launcher is there because the
# answer differs per identity -- see IDENTITIES below.
STATE_DIR="$HOME/.local/state/system-config"
NEEDS_AUTH="$STATE_DIR/mcp-needs-auth"

# TOKENS ARE PER IDENTITY, NOT PER MACHINE (2026-09-20, PR #58 review).
# Claude Code stores a native remote server's OAuth grant against its
# CLAUDE_CONFIG_DIR -- the login keychain carries "Claude Code-credentials"
# plus one hashed item per additional config dir ("Claude Code-credentials-
# 19f7dc62", "-ad5bb2ac" on this Mac) -- and this fleet runs TWO identities.
# So authenticating in one leaves the other
# untouched, and a check that only ever looked at one would call a server
# authenticated while every session on the other identity still could not use
# it. The launchd agent runs bare `claude`, i.e. ~/.claude; the daily-driver
# alias and morning-brief both run ~/.claude-personal.
#
# "<launcher>|<CLAUDE_CONFIG_DIR>|<config file>", and BOTH of the last two are
# traps this repo has already paid for once.
#
# The config dir is EMPTY for the default identity, meaning "unset the
# variable". Pointing it at ~/.claude instead -- the obvious thing to write --
# selects a HASH-SUFFIXED Keychain item rather than the plain
# "Claude Code-credentials" one, and the session reports logged out; that is
# why the `claude-extended` alias is `env -u CLAUDE_CONFIG_DIR claude` and not
# an assignment.
#
# The config FILE is not "<config dir>/.claude.json" for that identity either:
# the default profile keeps its config at $HOME/.claude.json, beside the
# directory rather than inside it, which is exactly how generate-mcp-config.sh
# and pending-setup.sh already spell the two. Deriving it from the dir made
# this check look for ~/.claude/.claude.json, find nothing, and skip the work
# identity as "not signed in" on every run.
IDENTITIES=(
  "claude|$HOME/.claude-personal|$HOME/.claude-personal/.claude.json"
  "claude-extended||$HOME/.claude.json"
)

command -v claude >/dev/null 2>&1 || { log "mcp-auth-warm: claude not on PATH — skipping"; exit 0; }

# Atlassian, Groww and INDmoney are deliberately disabled in the fleet
# registry. A background check must not start a client for an integration the
# owner has not enabled in this session.
NAMES=()
URLS=()

# Build the scoped config: only these servers, all native remote, no child
# process of any kind.
#
# ONE FIXED DIRECTORY, not a fresh mktemp -d per run (2026-09-20, PR #58
# review). Claude Code keys its per-project state off the cwd, so a new
# temp dir each time left a new ~/.claude/projects/-private-var-folders-...
# directory holding a ~223 KB transcript behind on every run -- unbounded
# growth from a twice-daily check, and three of them had already accumulated
# while this change was being written. A stable path reuses one project entry.
# It still has to be EMPTY and outside any repo: see the `cd` note below.
WORK="$HOME/.cache/system-config/mcp-auth-check"
mkdir -p "$WORK" 2>/dev/null || { log "mcp-auth-warm: cannot create $WORK — skipping"; exit 0; }
CFG="$WORK/servers.json"
OUT="$WORK/verdict.txt"
# Both files are rewritten every run; nothing here is state worth keeping, and
# leaving them makes the last run's answer readable when the log is not enough.
trap 'rm -f "$CFG"' EXIT
{
  printf '{"mcpServers":{'
  for i in "${!NAMES[@]}"; do
    [ "$i" -gt 0 ] && printf ','
    printf '"%s":{"type":"http","url":"%s"}' "${NAMES[$i]}" "${URLS[$i]}"
  done
  printf '}}'
} > "$CFG"
jq -e . "$CFG" >/dev/null 2>&1 || { log "mcp-auth-warm: built an invalid scoped config — skipping"; exit 0; }

# One line per server, in a shape this script can parse rather than read.
# --strict-mcp-config is what makes the run safe AND cheap: nothing but these
# servers is loaded, so the answer cannot be diluted by the rest of the set.
PROMPT="For each MCP server configured in this session, output exactly one line: the server name, a single space, then OK if its tools are available to you, or NEEDS_AUTH if it requires authorization/authentication, or FAILED if it could not be reached. Output nothing else: no preamble, no bullets, no explanation. Do not call any tool."

mkdir -p "$STATE_DIR" 2>/dev/null
: > "$NEEDS_AUTH.tmp"
fail=0

# check_identity <launcher> <config dir>: run the check as that identity and
# log one verdict per server. Appends "<launcher>\t<server>" to the state file
# for anything a human has to finish.
check_identity() {
  local launcher="$1" cfgdir="$2" cfgjson="$3" name line verdict unparsed=0 i

  # An identity that has never been logged in has no tokens to ask about, and
  # its `claude -p` would fail on /login rather than on MCP. Skip it quietly:
  # pending-setup already nags separately about an identity that is not signed
  # in, and duplicating that here would be noise on a one-identity Mac.
  if ! jq -e '.oauthAccount' "$cfgjson" >/dev/null 2>&1; then
    log "  ($launcher: not signed in — skipped)"
    return 0
  fi

  # run_bounded, because a wedged network must not leave a launchd agent
  # running for ever; it kills the process GROUP, so no child outlives the
  # bound. It sends the child's own stdout and stderr to /dev/null, so the
  # redirection has to happen INSIDE the bounded command -- hence the bash -c
  # wrapper, with every value passed as a positional argument rather than
  # interpolated into the script text.
  #
  # The `cd "$4"` is load-bearing: run from a directory inside a repo, the
  # check session loads that repo's CLAUDE.md and answers in prose instead of
  # the bare lines the prompt asks for, and every server parses as "no
  # verdict" (measured 2026-09-20, running this from the checkout). $WORK is
  # under ~/.cache, which carries no CLAUDE.md and no project settings, so the
  # answer depends only on the prompt. Do not "tidy" this to the repo or $HOME.
  #
  # CLAUDE_ARCHIVE_SKIP=1 is not optional (2026-09-20, PR #58 review). Without
  # it this check's own throwaway session is a closed conversation like any
  # other, so archive-conversation.sh's SessionEnd hook archived its transcript
  # into "[02] Work/[03] Claude Conversations" in Drive AND ran the LLM titler
  # over it, twice a day, for a session whose entire content is one short line
  # per server. Proven by a 220 KB transcript written there at 19:28 by a run
  # of this script. The hook exits early on the variable
  # (archive-conversation.sh:763), the same guard claude-resume-compact.sh and
  # the titler itself use.
  #
  # --model haiku --max-turns 1: the job is to read a connection status and
  # copy it out, which is the cheapest classification there is, and one turn is
  # all it can legitimately need -- the prompt forbids tool calls. Pinning both
  # keeps a twice-daily check off the session model's rate window and stops a
  # confused run burning turns (PR #58 review).
  # An EMPTY $5 means the default identity, where the variable must be unset
  # rather than set to ~/.claude (see IDENTITIES above).
  if ! run_bounded 180 /bin/bash -c \
        'cd "$4" || exit 1
         if [ -n "$5" ]; then export CLAUDE_CONFIG_DIR="$5"; else unset CLAUDE_CONFIG_DIR; fi
         CLAUDE_ARCHIVE_SKIP=1 "$6" -p "$1" --model haiku --max-turns 1 --strict-mcp-config --mcp-config "$2" --output-format text > "$3" 2>&1' \
        _ "$PROMPT" "$CFG" "$OUT" "$WORK" "$cfgdir" "$(sc_claude_bin)"; then
    log "  WARNING: $launcher: the check itself did not finish (timed out or exited non-zero); last lines:"
    tail -4 "$OUT" 2>/dev/null | sed 's/^/    /' >> "$LOG"
    # Say nothing about this identity's servers: an unfinished check is not
    # evidence that a grant is missing, and recording one would make `pending`
    # nag about servers that are probably fine.
    fail=1
    return 0
  fi

  for i in "${!NAMES[@]}"; do
    name="${NAMES[$i]}"
    # The model answers with the server name and a verdict; match the name at
    # the start of a line and take the first verdict word found on it.
    line="$(grep -iE "^[^a-z0-9]*${name}[[:space:]:-]" "$OUT" 2>/dev/null | head -1)"
    # The verdict is read with the SPECIFIC words first and as whole words.
    # Substring matching in the other order silently mis-reports: NEEDS_AUTH
    # lines routinely carry the word "token", which contains "ok", so an
    # `*ok*` branch placed first calls an unauthenticated server connected --
    # the one mistake this script must not make, since `pending` and the
    # owner's one-off /mcp both hang off the answer.
    verdict="$(printf '%s' "$line" | tr '[:lower:]' '[:upper:]')"
    case "$verdict" in
      *NEEDS_AUTH*)
        log "  $launcher / $name: needs authentication — run /mcp in a \`$launcher\` session and authenticate $name"
        printf '%s\t%s\n' "$launcher" "$name" >> "$NEEDS_AUTH.tmp"; fail=1 ;;
      *FAILED*)
        log "  WARNING: $launcher / $name: failed to connect"; fail=1 ;;
      *[!A-Z]OK|*[!A-Z]OK[!A-Z]*|OK|OK[!A-Z]*)
        log "  $launcher / $name: connected" ;;
      *)
        # NEEDS ATTENTION, not silence (PR #58 review). An unparsed answer is
        # the one outcome that says nothing about the server, and staying quiet
        # about it is how a check rots into a green light: record it so
        # `pending` asks a human to look, and treat it as work to do.
        log "  WARNING: $launcher / $name: no verdict in the check's output — treating as needs attention"
        printf '%s\t%s\n' "$launcher" "$name" >> "$NEEDS_AUTH.tmp"; fail=1; unparsed=1 ;;
    esac
  done

  # A server with no verdict means the ANSWER did not parse, not that the
  # server is in any particular state -- so record what was actually said.
  # Without this the failure is indistinguishable from a real outage in the
  # log, which is exactly how long the cwd bug above took to spot.
  if [ "$unparsed" -eq 1 ]; then
    log "  $launcher: the check's raw output was:"
    sed 's/^/    /' "$OUT" >> "$LOG" 2>/dev/null
  fi
}

if [ "${#NAMES[@]}" -eq 0 ]; then
  log "mcp-auth-warm: OAuth MCP checks skipped; all registered OAuth integrations are disabled by default"
else
  log "mcp-auth-warm: checking ${#NAMES[@]} OAuth server(s) on $HOSTNAME_ARG across ${#IDENTITIES[@]} identities (native remote; no browser is ever opened)"
  for _ident in "${IDENTITIES[@]}"; do
    _rest="${_ident#*|}"
    check_identity "${_ident%%|*}" "${_rest%%|*}" "${_rest#*|}"
  done
  unset _ident _rest
fi

# THE CHECK CLEANS UP ITS OWN TRANSCRIPTS (2026-09-20, found while proving the
# CLAUDE_ARCHIVE_SKIP fix by effect). Claude Code writes a session file per
# `claude -p` into ~/.claude/projects/<slug of cwd>/, and each of these runs --
# three bare lines of output -- costs about 265 KB of it. Two runs a day on two
# identities is roughly a megabyte a day that nothing else ever removes.
#
# Worse than the size: `archive-conversation --backfill` walks
# ~/.claude/projects/*/*.jsonl on EVERY switch and skips only the titler's own
# directory, so it would ship every one of these to Drive -- re-creating,
# through a second route, exactly the archive noise CLAUDE_ARCHIVE_SKIP was
# added above to stop. Removing them here closes both, and needs no change to
# a script this one does not own.
#
# Only this directory, only *.jsonl at its top level: the `memory/` subdirectory
# beside them is a hive symlink and is never touched.
#
# The slug maps BOTH "/" and "." to "-", which is why ~/.cache lands as
# "...-<user>--cache-..." with two dashes; deriving it with "/" alone
# produced a path that matched nothing and silently deleted none of them.
# Both identities share the one cwd, so this covers both projects roots --
# ~/.claude-personal/projects is a symlink to ~/.claude/projects (claude.nix).
_proj="$HOME/.claude/projects/$(printf '%s' "$WORK" | sed 's|[/.]|-|g')"
if [ -d "$_proj" ]; then
  find "$_proj" -maxdepth 1 -type f -name '*.jsonl' -delete 2>/dev/null
fi
unset _proj

mv "$NEEDS_AUTH.tmp" "$NEEDS_AUTH" 2>/dev/null || rm -f "$NEEDS_AUTH.tmp"

log "mcp-auth-warm: done"
exit "$fail"
