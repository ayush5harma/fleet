#!/usr/bin/env bash
# Default-off MCP servers for Claude Code: listed in /mcp, disabled per project.
# Sourced by generate-mcp-config.sh (every switch) and claude-launch.sh (every
# interactive launch), which is why both halves live here.
#
# Claude Code has no default-off flag for a user-scope server. What it has is
# `projects.<path>.disabledMcpServers` in the identity's .claude.json: a server
# named there is listed in /mcp as "Disabled for this project" and is neither
# connected nor spawned, and toggling it in /mcp edits that list. Measured
# 2026-09-27 on 2.1.283 in a scratch CLAUDE_CONFIG_DIR, with an HTTP server
# pointed at a local listener and a stdio server that records its own spawn:
# `claude mcp list` and an unauthenticated `claude -p` each reached the
# enabled pair (3 requests, 1 spawn) and never the disabled pair (0 and 0).
#
# The project key is Claude Code's own (read off the 2.1.283 bundle): the
# CANONICAL git root -- a worktree maps to its main checkout -- else the
# physical working directory. A project entry Claude has not written yet is
# created with the same default keys Claude gives one, because Claude reads an
# existing entry as is and does not merge defaults into it.
#
# The list of OFF names is written once, by the switch, next to the catalog:
# $SC_CLAUDE_MCP_OFF_FILE, one Claude server name per line.

SC_CLAUDE_MCP_OFF_FILE="${HOME}/.config/system-config/mcp/claude/off.txt"

# jq: add every name in $off to one project entry's disabledMcpServers,
# keeping the owner's own names and their order. A non-array value (never
# written by Claude) is treated as empty, as Claude itself treats it.
# shellcheck disable=SC2016  # jq program, not shell
SC_CLAUDE_MCP_OFF_JQ='
  def sc_off($off):
    (if (.disabledMcpServers | type) == "array" then .disabledMcpServers else [] end) as $d
    | .disabledMcpServers = ($d + ($off - $d));
  def sc_new_project:
    {allowedTools: [], mcpContextUris: [], mcpServers: {}, enabledMcpjsonServers: [],
     disabledMcpjsonServers: [], hasTrustDialogAccepted: false,
     hasClaudeMdExternalIncludesApproved: false, hasClaudeMdExternalIncludesWarningShown: false};
'

# sc_claude_json_lock <file> [tries]: take Claude's own lock on <file>
# (`<file>.lock`, a directory, proper-lockfile) so a read-modify-write of the
# whole file cannot drop a write a live session lands in between; Claude
# retries on a held lock, so holding it for one jq is safe. Polls every
# 100 ms, 50 tries by default; 1 when it could not be taken.
#
# An ABANDONED lock is taken over (2026-12-01: a switch printed "NOTE:
# ~/.claude.json.lock held for 5 s; writing without it", and the lock was gone
# minutes later with no Claude restarted). proper-lockfile's holder keeps the
# directory's mtime fresh while it holds it, and a write of this file takes
# milliseconds, so a lock untouched for SC_CLAUDE_LOCK_STALE seconds (30;
# proper-lockfile's own default is 10) belongs to a process that died holding
# it. Claude removes such a lock itself; doing the same here keeps the write
# under a lock instead of going around one. rmdir, never rm -r: only the
# empty directory proper-lockfile makes is removed.
sc_claude_json_lock() {
  local lock="$1.lock" n=0 tries="${2:-50}" m now took
  until mkdir "$lock" 2>/dev/null; do
    m="$(/usr/bin/stat -f %m "$lock" 2>/dev/null || true)"
    case "$m" in
      ''|*[!0-9]*) ;;
      *) now="$(/bin/date +%s)"
         # Two of this flake's own writers must not both decide "abandoned"
         # and have the second rmdir the lock the first just took (review,
         # 2026-12-01): the takeover is single-file, and the age is read
         # again inside it.
         if [ $((now - m)) -ge "${SC_CLAUDE_LOCK_STALE:-30}" ] && mkdir "$lock.takeover" 2>/dev/null; then
           took=0
           m="$(/usr/bin/stat -f %m "$lock" 2>/dev/null || true)"
           case "$m" in
             ''|*[!0-9]*) ;;
             *) if [ $(($(/bin/date +%s) - m)) -ge "${SC_CLAUDE_LOCK_STALE:-30}" ] && rmdir "$lock" 2>/dev/null; then took=1; fi ;;
           esac
           rmdir "$lock.takeover" 2>/dev/null
           # A removed lock is retried at once and not counted as a try (the
           # launcher allows one); one that could not be removed is counted,
           # so a lock directory with something in it cannot spin this loop.
           [ "$took" -eq 1 ] && continue
         fi ;;
    esac
    n=$((n + 1)); [ "$n" -ge "$tries" ] && return 1
    sleep 0.1
  done
}
sc_claude_json_unlock() { rmdir "$1.lock" 2>/dev/null; return 0; }

# sc_claude_project_key <dir>: the key Claude Code files <dir>'s project under.
sc_claude_project_key() {
  local dir="$1" common
  # Claude walks the filesystem for .git itself; an exported GIT_DIR or
  # GIT_WORK_TREE, or a dubious-ownership refusal, would make git answer
  # differently, and a key Claude never reads leaves that launch with every
  # listed server enabled.
  local g=(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR git -c 'safe.directory=*' -C "$dir")
  if common=$("${g[@]}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
    case "$common" in
      */.git) printf '%s\n' "${common%/.git}"; return 0 ;;
    esac
    # A bare repository or a submodule: no main checkout to map to.
    "${g[@]}" rev-parse --show-toplevel 2>/dev/null && return 0
  fi
  (cd "$dir" 2>/dev/null && pwd -P)
}

# sc_claude_live_session_in <key>: 0 when a live Claude session of THIS
# identity runs at or under <key>. Claude's session registry is
# <config dir>/sessions/<pid>.json with `pid` and `cwd` (per identity: the
# runtime dirs are not shared). A prefix match rather than a key per session
# keeps it to one jq: a worktree under the main checkout is caught, one
# outside it is not.
sc_claude_live_session_in() {
  local key="$1" sdir pid
  sdir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sessions"
  compgen -G "$sdir/*.json" >/dev/null || return 1
  while IFS= read -r pid; do
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && return 0
  done < <(jq -r --arg k "$key" \
    'select((.cwd // "") == $k or ((.cwd // "") | startswith($k + "/"))) | .pid // empty' \
    "$sdir"/*.json 2>/dev/null)
  return 1
}

# sc_claude_mcp_off_reset <dir> [missing-only]: before a launch in <dir>, put
# every OFF server back into that project's disabledMcpServers in THIS
# identity's .claude.json (CLAUDE_CONFIG_DIR, else HOME). A server the owner
# enabled in /mcp during an earlier session is off again in the next one;
# enabling it lasts a session. `missing-only` (headless, background and
# resumed launches) only creates an entry Claude has not recorded yet: such a
# launch must not undo a choice, but a directory with no entry would start
# every listed server, OAuth ones already signed in included.
#
# Never blocks a launch: a missing list, a missing or unreadable .claude.json,
# or a lock held by a running Claude is one line on stderr and a return 0.
# The lock is Claude's own (`<file>.lock`, a directory, proper-lockfile):
# taking it with mkdir means a live session's config write waits for this one
# instead of racing it, and a held lock means someone is writing right now.
sc_claude_mcp_off_reset() {
  local dir="${1:-$PWD}" mode="${2:-full}" cfg file key state tmp="" lock rc=0
  [ -s "$SC_CLAUDE_MCP_OFF_FILE" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  cfg="${CLAUDE_CONFIG_DIR:-$HOME}"
  file="$cfg/.claude.json"
  if [ ! -f "$file" ]; then
    printf 'claude-launch: %s not found; default-off MCP servers not re-disabled for this launch\n' "$file" >&2
    return 0
  fi
  key="$(sc_claude_project_key "$dir")"
  [ -n "$key" ] || return 0
  # The common case is already right; answer it with one read and no lock,
  # so a launch in a project that is already off costs a jq and nothing else.
  state=$(jq -r --arg k "$key" --rawfile off "$SC_CLAUDE_MCP_OFF_FILE" '
       ($off | split("\n") | map(select(length > 0))) as $o
       | (.projects[$k] // null) as $p
       | if ($p | type) != "object" then "missing"
         elif ($p.disabledMcpServers | type) == "array" and ($o - $p.disabledMcpServers | length) == 0 then "ok"
         else "partial" end
     ' "$file" 2>/dev/null) || state=""
  [ "$state" = ok ] && return 0
  [ "$mode" = missing-only ] && [ "$state" != missing ] && return 0
  # The list is per PROJECT, not per session, and every worktree of a
  # repository shares its main checkout's entry. A session still running in
  # this project may be the one the owner enabled a server in, and Claude
  # skips reconnecting a server the list names (the 2.1.283 bundle: "Server
  # is disabled, skipping automatic reconnection"), so re-disabling under it
  # would take the server away mid-task. Leave the list to that session. A
  # MISSING entry is created regardless: no /mcp choice can have been made
  # in a project Claude has not recorded.
  if [ "$state" = partial ] && sc_claude_live_session_in "$key"; then
    printf 'claude-launch: another live session is in %s; its MCP choices are left as they are\n' "$key" >&2
    return 0
  fi
  lock="$file.lock"
  if ! sc_claude_json_lock "$file" 1; then
    printf 'claude-launch: %s is locked by another Claude; default-off MCP servers not re-disabled for this launch\n' "$file" >&2
    return 0
  fi
  # A Ctrl-C inside the ~30 ms window must not leave Claude's lock held (every
  # live session's config write would wait on it) or a temp file behind.
  # Exit, as the interrupted launcher would have without the trap.
  trap 'rm -f "$tmp"; rmdir "$lock" 2>/dev/null; exit 130' INT TERM
  if tmp=$(mktemp "$cfg/.claude.json.sc-XXXXXX" 2>/dev/null); then
    chmod 600 "$tmp"
    if jq --arg k "$key" --rawfile off "$SC_CLAUDE_MCP_OFF_FILE" "$SC_CLAUDE_MCP_OFF_JQ"'
         ($off | split("\n") | map(select(length > 0))) as $o
         | .projects = ((.projects // {}) | .[$k] = ((.[$k] // sc_new_project) | sc_off($o)))
       ' "$file" > "$tmp" 2>/dev/null; then
      if cmp -s "$tmp" "$file"; then rm -f "$tmp"; else mv "$tmp" "$file" || rc=1; fi
    else
      rm -f "$tmp"; rc=1
    fi
  else
    rc=1
  fi
  rmdir "$lock" 2>/dev/null
  trap - INT TERM
  [ "$rc" -eq 0 ] || printf 'claude-launch: could not update %s; default-off MCP servers not re-disabled for this launch\n' "$file" >&2
  return 0
}
