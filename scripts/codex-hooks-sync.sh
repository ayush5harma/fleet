#!/usr/bin/env bash
# Home Manager and another tool both wrote hooks.json before 2026-09-23; this
# merge gives the file one writer while retaining hooks installed by others.
set -euo pipefail

target="$HOME/.codex/hooks.json"
mkdir -p "$(dirname "$target")"
if [ -e "$target" ] && ! jq -e . "$target" >/dev/null 2>&1; then
  printf 'codex-hooks: %s is invalid JSON; left unchanged\n' "$target" >&2
  exit 1
fi
[ -e "$target" ] || printf '{}\n' > "$target"

tmp="$(mktemp "$target.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
if ! jq -S \
  --arg lifecycle "$HOME/.local/bin/agent-worktree-lifecycle" \
  '
    def owned: any(.hooks[]?.command?; contains("agent-worktree-lifecycle"));
    def clean($name): .hooks[$name] = ((.hooks[$name] // []) | map(select(owned | not)));
    def add($name; $command; $timeout):
      .hooks[$name] += [{hooks:[{type:"command",command:$command,timeout:$timeout}]}];
    .hooks = (.hooks // {}) |
    clean("SessionStart") | clean("SessionEnd") |
    add("SessionStart"; (($lifecycle|@sh) + " register"); 3) |
    add("SessionEnd"; (($lifecycle|@sh) + " close"); 3)
  ' "$target" > "$tmp"; then
  printf 'codex-hooks: could not merge %s; left unchanged\n' "$target" >&2
  exit 1
fi
chmod 600 "$tmp"
if cmp -s "$tmp" "$target"; then
  chmod 600 "$target"
else
  mv "$tmp" "$target"
fi
