#!/usr/bin/env bash
# Close only worktrees that an agent explicitly enrolled (reviewed 2026-09-23). A native session
# hook is not evidence that its current directory belongs to that agent: an
# interactive user may be working there, and an interrupted agent may still
# be running elsewhere.  The per-worktree marker is therefore bound to the
# native session id at SessionStart and must match again at SessionEnd.
set -u
umask 077
LIFECYCLE_STATUS_FILE=""
LIFECYCLE_LOCK=""
LIFECYCLE_REGISTER_LOCK=""
SCRIPT_DIR="$(cd "$(dirname "$(/usr/bin/perl -MCwd=abs_path -e 'print abs_path($ARGV[0])' "$0")")" && pwd)"
. "$SCRIPT_DIR/lib/proc.sh"

usage() {
  cat >&2 <<'EOF'
usage: agent-worktree-lifecycle begin [worktree]
       agent-worktree-lifecycle register
       agent-worktree-lifecycle close

begin opts the current non-primary worktree into lifecycle handling.  Native
SessionStart and SessionEnd hooks then bind and close it.  A close that cannot
prove every safety condition leaves the worktree unchanged.
EOF
  exit 2
}

say() { printf 'agent-worktree: %s\n' "$*" >&2; }

network_git() {
  local output rc
  output="$(mktemp)" || return 1
  # A close runs after the interactive session has gone away (2026-09-23), so
  # Git must neither prompt nor keep a worker alive through a hung transport.
  GIT_TERMINAL_PROMPT=0 \
    GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh} -o BatchMode=yes -o ConnectTimeout=15" \
    bounded_capture 120 1 "$output" git "$@"
  rc=$?
  NETWORK_REPLY="$(cat "$output")"
  rm -f "$output"
  return "$rc"
}

read_event() {
  event="$(cat 2>/dev/null || true)"
  command -v jq >/dev/null 2>&1 || { say 'jq unavailable; left worktree unchanged'; return 1; }
  event_cwd="$(printf '%s' "$event" | jq -r '.cwd // .workspace.current_dir // .workspace.currentDir // .project_dir // empty' 2>/dev/null)"
  event_session="$(printf '%s' "$event" | jq -r '.session_id // .sessionId // .session.id // empty' 2>/dev/null)"
  event_reason="$(printf '%s' "$event" | jq -r '.reason // .session_end_reason // .sessionEndReason // empty' 2>/dev/null)"
  event_generation="$(printf '%s' "$event" | jq -r '._agent_worktree_generation // empty' 2>/dev/null)"
  [ -n "$event_cwd" ] && [ -n "$event_session" ]
}

in_worktree() { git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1; }

primary_worktree() {
  git -C "$1" worktree list --porcelain 2>/dev/null | awk '/^worktree / { sub(/^worktree /, ""); print; exit }'
}

branch_name() { git -C "$1" symbolic-ref --quiet --short HEAD 2>/dev/null; }

marker_path() { git -C "$1" rev-parse --git-path system-config-agent-worktree-session 2>/dev/null; }
conflict_path() { git -C "$1" rev-parse --git-path system-config-agent-worktree-conflicted 2>/dev/null; }
enrolled() { [ -f "$(marker_path "$1")" ]; }
marker_read() { sed -n '1p' "$(marker_path "$1")" 2>/dev/null || true; }
marker_generation() { sed -n 's/^generation=//p' "$(marker_path "$1")" 2>/dev/null | head -n 1; }
marker_write() {
  local marker tmp existing
  marker="$(marker_path "$1")" || return 1
  mkdir -p "$(dirname "$marker")" || return 1
  tmp="$(mktemp "${marker}.XXXXXX")" || return 1
  existing="$(tail -n +2 "$marker" 2>/dev/null | sed '/^generation=/d' || true)"
  { printf '%s\n' "$2"; printf 'generation=%s\n' "${tmp##*.}"; if [ -n "$existing" ]; then printf '%s\n' "$existing"; fi; } > "$tmp" && mv "$tmp" "$marker"
}

begin() {
  local dir="${1:-$PWD}" primary branch
  in_worktree "$dir" || { say "$dir is not a Git worktree"; return 1; }
  dir="$(git -C "$dir" rev-parse --show-toplevel)"
  primary="$(primary_worktree "$dir")"
  branch="$(branch_name "$dir")" || { say 'detached HEAD is not eligible'; return 1; }
  [ "$dir" != "$primary" ] || { say 'the primary checkout is never eligible'; return 1; }
  case "$branch" in main|master) say "$branch is not eligible"; return 1 ;; esac
  if enrolled "$dir"; then
    say "$dir is already enrolled; preserved its session binding"
    return 0
  fi
  if [ -n "$(git -C "$dir" status --porcelain=v1 --ignored=matching)" ]; then
    say 'the worktree is not clean; it was not enrolled'
    return 1
  fi
  marker_write "$dir" pending || { say 'could not create per-worktree marker'; return 1; }
  # A tracked manifest and lockfile prove the dependency tree is reproducible
  # (reviewed 2026-09-23); otherwise it stays an unknown ignored path.
  if git -C "$dir" ls-files --error-unmatch package.json >/dev/null 2>&1; then
    local lockfile
    for lockfile in package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb; do
      if git -C "$dir" ls-files --error-unmatch "$lockfile" >/dev/null 2>&1; then
        printf 'node_modules/\n' >> "$(marker_path "$dir")"
        break
      fi
    done
  fi
  say "enrolled $dir; start one agent session here so its SessionStart hook can bind ownership"
}

register_locked() {
  local dir="$1" existing
  # Native sessions launched directly in a clean linked worktree do not pass
  # through a shell wrapper.  Enrol that narrow shape here (reviewed 2026-09-23);
  # begin rejects primary, detached and non-clean directories.
  enrolled "$dir" || begin "$dir" >/dev/null 2>&1 || return 0
  existing="$(marker_read "$dir")"
  if [ "$existing" != pending ] && [ "$existing" != "$event_session" ]; then
    # A second SessionStart proves the first session is not the sole owner
    # (2026-09-23). Preserve both sessions by poisoning the binding.
    if [ "$existing" != conflicted ]; then marker_write "$dir" conflicted || say 'could not record overlapping sessions'; fi
    say "$dir has overlapping sessions; automatic close disabled"
    return 0
  fi
  marker_write "$dir" "$event_session" || say 'could not bind the worktree marker'
}

register() {
  local dir lock close_lock attempt=0
  read_event || { say 'SessionStart lacked a worktree and session id; skipped'; return 0; }
  in_worktree "$event_cwd" || return 0
  dir="$(git -C "$event_cwd" rev-parse --show-toplevel)"
  close_lock="$(git -C "$dir" rev-parse --git-path agent-worktree-close.lock)"
  if [ -d "$close_lock" ]; then
    touch "$(conflict_path "$dir")"
    say 'a new session started during close; automatic removal disabled'
    return 0
  fi
  lock="$(git -C "$dir" rev-parse --git-path agent-worktree-register.lock)"
  until mkdir "$lock" 2>/dev/null; do
    if [ "$attempt" -ge 40 ]; then
      touch "$(conflict_path "$dir")"
      say 'session registration was contended; automatic removal disabled'
      return 0
    fi
    sleep 0.05
    attempt=$((attempt + 1))
  done
  if [ -d "$close_lock" ]; then
    touch "$(conflict_path "$dir")"
    rmdir "$lock"
    say 'a new session started during close; automatic removal disabled'
    return 0
  fi
  register_locked "$dir"
  rmdir "$lock"
}

close_now() {
  local dir primary branch recorded remote_oid local_oid entry changes=0 expected_generation
  read_event || { say 'SessionEnd lacked a worktree and session id; skipped'; return 0; }
  case "$event_reason" in logout|prompt_input_exit|other) ;; *) return 0 ;; esac
  in_worktree "$event_cwd" || return 0
  dir="$(git -C "$event_cwd" rev-parse --show-toplevel)"
  enrolled "$dir" || return 0
  [ ! -e "$(conflict_path "$dir")" ] || { say 'another session started during close; left unchanged'; return 0; }
  recorded="$(marker_read "$dir")"
  [ "$recorded" = "$event_session" ] || { say "$dir is not owned by this closing session; skipped"; return 0; }
  expected_generation="${event_generation:-$(marker_generation "$dir")}"
  [ -n "$expected_generation" ] && [ "$(marker_generation "$dir")" = "$expected_generation" ] || { say 'session binding changed after close was queued; left unchanged'; return 0; }
  primary="$(primary_worktree "$dir")"
  branch="$(branch_name "$dir")" || { say 'detached HEAD; left unchanged'; return 0; }
  [ "$dir" != "$primary" ] || { say 'primary checkout; left unchanged'; return 0; }
  case "$branch" in main|master) say "$branch branch; left unchanged"; return 0 ;; esac
  LIFECYCLE_LOCK="$(git -C "$dir" rev-parse --git-path agent-worktree-close.lock)"
  if ! mkdir "$LIFECYCLE_LOCK" 2>/dev/null; then say 'another lifecycle action is active; skipped'; return 0; fi
  LIFECYCLE_REGISTER_LOCK="$(git -C "$dir" rev-parse --git-path agent-worktree-register.lock)"
  if ! mkdir "$LIFECYCLE_REGISTER_LOCK" 2>/dev/null; then
    say 'session registration is active; left unchanged'
    rmdir "$LIFECYCLE_LOCK"
    return 0
  fi
  [ ! -e "$(conflict_path "$dir")" ] && [ "$(marker_read "$dir")" = "$event_session" ] && [ "$(marker_generation "$dir")" = "$expected_generation" ] || { say 'session binding changed during close; left unchanged'; rmdir "$LIFECYCLE_REGISTER_LOCK" "$LIFECYCLE_LOCK"; return 0; }
  LIFECYCLE_STATUS_FILE="$(mktemp)" || { rmdir "$LIFECYCLE_REGISTER_LOCK" "$LIFECYCLE_LOCK"; return 0; }
  trap 'rm -f "$LIFECYCLE_STATUS_FILE"; rmdir "$LIFECYCLE_REGISTER_LOCK" "$LIFECYCLE_LOCK" 2>/dev/null || true' EXIT
  git -C "$dir" status --porcelain=v1 -z --ignored=matching > "$LIFECYCLE_STATUS_FILE" || { say 'could not read worktree status'; return 0; }
  while IFS= read -r -d '' entry; do
    case "$entry" in
      '?? '*) say 'untracked files present; left unchanged'; return 0 ;;
      '!! node_modules/') grep -Fxq 'node_modules/' "$(marker_path "$dir")" || { say 'node_modules was not enrolled for removal; left unchanged'; return 0; } ;;
      '!! '*) say "ignored path ${entry#!! } is not enrolled for removal; left unchanged"; return 0 ;;
      *) changes=1 ;;
    esac
  done < "$LIFECYCLE_STATUS_FILE"
  git -C "$dir" remote get-url origin >/dev/null 2>&1 || { say 'origin is absent; left unchanged'; return 0; }
  network_git -C "$dir" ls-remote --exit-code origin HEAD || { say 'origin could not be verified; left unchanged'; return 0; }
  if [ "$changes" -eq 1 ]; then
    git -C "$dir" add -u >/dev/null 2>&1 || { say 'could not stage tracked changes; left unchanged'; return 0; }
    command -v gitleaks >/dev/null 2>&1 || { say 'gitleaks is unavailable; left unchanged'; return 0; }
    (cd "$dir" && gitleaks protect --staged --no-banner --redact >/dev/null 2>&1) || { say 'secret scan failed; left unchanged'; return 0; }
    git -C "$dir" commit -m 'chore(agent): save session worktree' >/dev/null 2>&1 || { say 'commit failed; left unchanged'; return 0; }
  fi
  # An agent may have committed before closing (2026-09-23), so scanning only
  # the staged checkpoint would miss secrets in unpublished history.
  command -v gitleaks >/dev/null 2>&1 || { say 'gitleaks is unavailable; left unchanged'; return 0; }
  (cd "$dir" && gitleaks git --log-opts='HEAD --not --remotes=origin' --no-banner --redact >/dev/null 2>&1) || { say 'outgoing history scan failed; left unchanged'; return 0; }
  network_git -C "$dir" push --set-upstream origin "$branch" || { say 'push failed; left unchanged'; return 0; }
  local_oid="$(git -C "$dir" rev-parse HEAD)"
  network_git -C "$dir" ls-remote --heads origin "refs/heads/$branch" || { say 'remote branch could not be verified; left unchanged'; return 0; }
  remote_oid="$(printf '%s\n' "$NETWORK_REPLY" | awk 'NR == 1 { print $1 }')"
  [ "$local_oid" = "$remote_oid" ] || { say 'remote branch does not contain local HEAD; left unchanged'; return 0; }
  # Deletion happens only after the remote has the exact local commit (reviewed 2026-09-23). This
  # single recorded dependency tree is recreated from the tracked lockfile.
  [ ! -e "$(conflict_path "$dir")" ] && [ "$(marker_read "$dir")" = "$event_session" ] && [ "$(marker_generation "$dir")" = "$expected_generation" ] || { say 'session binding changed before cleanup; left unchanged'; return 0; }
  if grep -Fxq 'node_modules/' "$(marker_path "$dir")" && [ -d "$dir/node_modules" ]; then
    /bin/rm -rf -- "$dir/node_modules"
  fi
  [ ! -e "$(conflict_path "$dir")" ] && [ "$(marker_read "$dir")" = "$event_session" ] && [ "$(marker_generation "$dir")" = "$expected_generation" ] || { say 'session binding changed before removal; left unchanged'; return 0; }
  git -C "$dir" status --porcelain=v1 -z --ignored=matching > "$LIFECYCLE_STATUS_FILE"
  if [ -s "$LIFECYCLE_STATUS_FILE" ]; then say 'files remain after remote verification; left unchanged'; return 0; fi
  [ ! -e "$(conflict_path "$dir")" ] && [ "$(marker_read "$dir")" = "$event_session" ] && [ "$(marker_generation "$dir")" = "$expected_generation" ] || { say 'session binding changed before removal; left unchanged'; return 0; }
  git -C "$primary" worktree remove "$dir" >/dev/null 2>&1 || { say 'remote is safe but removal failed; left unchanged'; return 0; }
  git -C "$primary" worktree prune >/dev/null 2>&1
  say "pushed $branch and removed $dir"
}

close() {
  local queue event_file dir generation
  read_event || { say 'SessionEnd lacked a worktree and session id; skipped'; return 0; }
  case "$event_reason" in logout|prompt_input_exit|other) ;; *) return 0 ;; esac
  in_worktree "$event_cwd" || return 0
  dir="$(git -C "$event_cwd" rev-parse --show-toplevel)"
  [ "$(marker_read "$dir")" = "$event_session" ] || return 0
  generation="$(marker_generation "$dir")"
  [ -n "$generation" ] || { say 'session binding has no generation; left unchanged'; return 0; }
  event="$(printf '%s' "$event" | jq -c --arg generation "$generation" '. + {_agent_worktree_generation:$generation}')"
  if [ "${AGENT_WORKTREE_LIFECYCLE_SYNC:-0}" = 1 ]; then
    close_now <<<"$event"
    return
  fi
  queue="${XDG_CACHE_HOME:-$HOME/.cache}/system-config/agent-worktree-close"
  mkdir -p "$queue" || { say 'could not create close queue; skipped'; return 0; }
  chmod 700 "$queue" || { say 'could not make close queue private; skipped'; return 0; }
  event_file="$(mktemp "$queue/event.XXXXXX")" || { say 'could not queue close; skipped'; return 0; }
  chmod 600 "$event_file"
  printf '%s' "$event" > "$event_file"
  local log="$queue/close.log"
  if [ -f "$log" ] && [ "$(stat -f %z "$log" 2>/dev/null || echo 0)" -ge 1048576 ]; then
    mv -f "$log" "$log.1"
  fi
  touch "$log" && chmod 600 "$log" || { say 'could not open private close log; skipped'; rm -f "$event_file"; return 0; }
  # Codex documents a three-second maximum for SessionEnd hooks (reviewed 2026-09-23). The hook
  # therefore queues the expensive Git/remote work and returns immediately.
  nohup "$0" close-worker "$event_file" </dev/null >>"$log" 2>&1 &
}

close_worker() {
  local event_file="$1" queue
  queue="${XDG_CACHE_HOME:-$HOME/.cache}/system-config/agent-worktree-close"
  case "$event_file" in "$queue"/event.*) ;; *) say 'refused close event outside lifecycle queue'; return 1 ;; esac
  [ -f "$event_file" ] || return 0
  close_now < "$event_file"
  rm -f "$event_file"
}

case "${1:-}" in
  begin) shift; [ "$#" -le 1 ] || usage; begin "${1:-$PWD}" ;;
  register) [ "$#" -eq 1 ] || usage; register ;;
  close) [ "$#" -eq 1 ] || usage; close ;;
  close-worker) [ "$#" -eq 2 ] || usage; close_worker "$2" ;;
  *) usage ;;
esac
