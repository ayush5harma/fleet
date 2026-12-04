#!/usr/bin/env bash
# The morning brief's launchd wrapper: run the /morning-brief skill headless
# on a weekday morning, once, then make sure it was published.
# See "The morning brief runs on both Macs..." in .claude/rules/claude-code.md
# for how this fits the flake. Deployed as `morning-brief` on both hosts by
# services.nix (RunAtLoad, Mon-Fri 10:05 + a 10:35 retry); the guards below
# make those ticks safe: weekday only; the 10:00 hour only (a tick missed
# during sleep fires at wake, and a brief at 15:00 is noise); once per day
# (the last-run stamp is written only after a brief for today exists, so the
# 10:35 tick does real work only when 10:05 did not finish); a bounded
# network wait (2 min), since the agent can fire before Wi-Fi. --force skips
# the guards; --dry-run prints the decision and the command without running
# Claude (how a switch can be checked without a brief).
# Identity: the PERSONAL Claude profile (CLAUDE_CONFIG_DIR=~/.claude-personal),
# shared by both Claude identities. Model: Opus, the fleet's unattended
# default (model-routing.md). Tools: a read-only allowlist -- the calendar,
# reminders, Jira, GitHub, Gmail and Slack READ tools, the skill's own
# scripts, and local file writes; nothing that sends anything anywhere.
# After Claude returns, publish.sh --open runs as an idempotent (stamped per
# day) safety net for when the skill did not publish. Logs:
# ~/.local/state/morning-brief/run.log (rotated at 5 MB) and last-run.out;
# launchd's stderr in ~/.cache/system-config/morning-brief.launchd.log.

set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:$PATH"

STATE="$HOME/.local/state/morning-brief"; mkdir -p "$STATE/briefs"
LOG="$STATE/run.log"
SKILL="${MORNING_BRIEF_SKILL_DIR:-$HOME/.claude/skills/morning-brief}"
FORCE=0; DRY=0
for a in "$@"; do case "$a" in --force) FORCE=1 ;; --dry-run) DRY=1 ;; -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;; esac; done

# Resolve scripts/lib/log.sh — same probe order as scripts/lib/secrets.sh.
# (kept below the --help line on purpose: that line reads this file's own
# header by fixed line range, and inserting lines above it would shift it)
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || _LIBDIR="$HOME/Github/system-config/scripts/lib"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
unset _LIBDIR

log_init "$LOG"
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; [ "$DRY" -eq 1 ] && printf '%s\n' "$*"; return 0; }

today="$(date +%Y-%m-%d)"; dow="$(date +%u)"; hour="$(date +%H)"
if [ "$FORCE" -eq 0 ]; then
  [ "$dow" -le 5 ] || { log "skip: weekend"; exit 0; }
  [ "$hour" = "10" ] || { log "skip: outside the 10:00 hour (now $hour)"; exit 0; }
  [ "$(cat "$STATE/last-run" 2>/dev/null)" != "$today" ] || { log "skip: already ran today"; exit 0; }
fi
[ -f "$SKILL/SKILL.md" ] || { log "abort: $SKILL/SKILL.md missing (nix-switch deploys it)"; exit 0; }
command -v claude >/dev/null 2>&1 || { log "abort: claude not on PATH (tools-update installs it)"; exit 0; }
# launchd is our parent, so this session has no terminal's TCC grants to
# inherit; run it through claude-tcc (see "Permissions that survive Claude
# Code updates" in .claude/rules/claude-code.md) so grants survive the next
# update. Refresh first: the updater may have landed a new version since the
# last switch.
# THE FOURTH COPY OF THIS, UNTIL 2026-09-20 (PR #64 review). It was a
# `claude-tcc refresh` and a separate `claude-tcc path`, which is the shape
# `claude-headless` and `claude-launch` both left behind: two processes rather
# than one, no bound on either -- a wedged `codesign` hung this 10:05 agent --
# and, because the `path` carried no `--refresh` of its own, an ordering that
# could exec the bundle as it stood before the last update. `sc_claude_bin`
# (scripts/lib/claude-bin.sh) is the one definition now: relink and answer in
# one bounded call, falling back to a bare `claude` on any failure.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || _LIBDIR="$HOME/Github/system-config/scripts/lib"
sc_claude_bin() { printf 'claude\n'; }   # replaced by the library below
# shellcheck source=lib/claude-bin.sh
[ -r "$_LIBDIR/claude-bin.sh" ] && . "$_LIBDIR/claude-bin.sh"
unset _LIBDIR
CLAUDE_BIN="$(sc_claude_bin)"
[ -x "$CLAUDE_BIN" ] || CLAUDE_BIN="$(command -v claude)"

# Bounded network wait: the RunAtLoad tick can fire before Wi-Fi is up.
i=0
until curl -sS --max-time 5 -o /dev/null https://www.apple.com/library/test/success.html 2>/dev/null; do
  [ "$i" -ge 24 ] && { log "abort: no network after 2 min"; exit 0; }
  [ "$DRY" -eq 1 ] && break
  sleep 5; i=$((i + 1))
done

PROMPT="Scheduled weekday run: invoke /morning-brief now and execute it fully. If the slash skill does not resolve, read $SKILL/SKILL.md and follow it end-to-end. Work autonomously; never ask questions."
ALLOWED="Skill,Read,Write,Edit,Glob,Grep,Bash(date:*),Bash(mkdir:*),Bash(cp:*),Bash(cat:*),Bash(ls:*),Bash(gh search:*),Bash(gh pr list:*),Bash(gh auth status:*),Bash(osascript:*),Bash(artifact-url:*),Bash($SKILL/*),Bash(bash $SKILL/*),Bash(. /etc/system-config/paths.env:*),mcp__apple-events__calendar_events,mcp__apple-events__calendar_calendars,mcp__apple-events__reminders_tasks,mcp__apple-events__reminders_lists,mcp__atlassian-mcp-server__searchJiraIssuesUsingJql,mcp__atlassian-mcp-server__getJiraIssue,mcp__GitHub__get_me,mcp__GitHub__search_pull_requests,mcp__GitHub__list_pull_requests,mcp__claude_ai_Gmail__search_threads,mcp__claude_ai_Gmail__read_thread,mcp__claude_ai_Slack__slack_search_public_and_private,mcp__claude_ai_Slack__slack_read_channel,mcp__claude_ai_Slack__slack_read_thread,mcp__claude_ai_Google_Calendar__list_events"

log "run: identity=personal model=opus host=$(hostname -s)"
if [ "$DRY" -eq 1 ]; then
  printf 'would run: CLAUDE_CONFIG_DIR=%s %s -p "<prompt>" --model opus --max-turns 80 --allowedTools "<%d tools>"\n' "$HOME/.claude-personal" "$CLAUDE_BIN" "$(printf '%s' "$ALLOWED" | tr ',' '\n' | wc -l | tr -d ' ')"
  exit 0
fi
# DELIBERATELY NOT --strict-mcp-config (measured 2026-09-20). Every other
# headless `claude -p` in this tree is scoped to the servers it needs, and this
# one cannot be: more than half the brief's sources are claude.ai ACCOUNT
# CONNECTORS (mcp__claude_ai_Gmail, _Slack, _Google_Calendar in $ALLOWED), which
# live in the account rather than in any generated config file -- and
# --strict-mcp-config drops them along with everything else. Proved by asking a
# scoped headless run what it could see: "no tools with names starting with
# mcp__claude_ai_ are available in this session", while the one server named in
# its --mcp-config was there. Scoping this call would silently cost the brief
# its mail, Slack and calendar sections.
#
# That is safe now for the reason this file no longer has to care: the three
# OAuth servers are NATIVE remote entries since 2026-09-20, so an unauthorised
# one is reported as needing /mcp instead of opening a browser page at 10:05
# behind a launchd run. See .claude/rules/mcp.md.
( cd "$HOME" && CLAUDE_CONFIG_DIR="$HOME/.claude-personal" "$CLAUDE_BIN" -p "$PROMPT" --model opus --max-turns 80 \
    --allowedTools "$ALLOWED" ) > "$STATE/last-run.out" 2>&1
rc=$?
log "claude exited $rc ($(wc -c < "$STATE/last-run.out" | tr -d ' ') bytes of output)"

# Safety net: publish is idempotent per day, so this is a no-op when the skill
# already did it, and the rescue when the session died after rendering.
if [ -s "$STATE/latest.html" ] && [ "$(/usr/bin/stat -f %Sm -t %Y-%m-%d "$STATE/latest.html")" = "$today" ]; then
  url="$(bash "$SKILL/publish.sh" --open --quiet 2>>"$LOG")"
  log "published: $url"
  printf '%s\n' "$today" > "$STATE/last-run"
else
  log "no brief for today was written (latest.html stale or missing) -- the 10:35 tick retries"
fi
exit 0
