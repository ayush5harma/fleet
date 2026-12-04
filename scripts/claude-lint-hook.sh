#!/usr/bin/env bash
# Claude Code PostToolUse hook (Edit|Write) for THIS repo — registered in
# .claude/settings.json, which is committed, so it runs for anyone working
# here. Runs the same checks `nix-check` runs, but on the one file just
# written, so the finding lands while the edit is still in context instead
# of at the next `nix flake check`. Exit 2 puts stderr in front of Claude;
# exit 0 is silent. It can never block anything: the file is already saved.
#
# Tools come from packages.nix (shellcheck, statix, deadnix); each check is
# skipped, not failed, when its tool is missing, so a fresh machine that has
# not switched yet still gets the parser-level checks.
set -u
input=$(cat)
f=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
[ -n "$f" ] && [ -f "$f" ] || exit 0
out=""
add() { out="${out}${1}"$'\n'; }
case "$f" in
  *.sh)
    o=$(bash -n "$f" 2>&1) || add "$o"
    if command -v shellcheck >/dev/null 2>&1; then
      o=$(shellcheck -S warning "$f" 2>&1) || add "$o"
    fi ;;
  *.nix)
    o=$(nix-instantiate --parse "$f" 2>&1 >/dev/null) || add "$o"
    if command -v statix >/dev/null 2>&1; then o=$(statix check "$f" 2>&1) || add "$o"; fi
    if command -v deadnix >/dev/null 2>&1; then o=$(deadnix --fail "$f" 2>&1) || add "$o"; fi ;;
  *.json)
    o=$(jq empty "$f" 2>&1) || add "$o" ;;
  *.js)
    if command -v node >/dev/null 2>&1; then o=$(node --check "$f" 2>&1) || add "$o"; fi ;;
  */agents/*.md|*/skills/*)
    # Agent and skill frontmatter, checked by the validator Claude Code itself
    # runs at session start (claude plugin validate, 2.1.233+; --strict turns
    # its warnings into findings), so a bad model:, a duplicate name or an
    # unknown field is caught while the edit is in context rather than at the
    # next launch. It validates the whole component directory, because names
    # must be unique across it. Measured 2026-09-07: about a second, and it
    # needs no login (an empty CLAUDE_CONFIG_DIR passes), so CI could run it.
    if command -v claude >/dev/null 2>&1; then
      case "$f" in
        */agents/*) dir="${f%/agents/*}/agents" ;;
        *)          dir="${f%/skills/*}/skills" ;;
      esac
      o=$(claude plugin validate --strict "$dir" 2>&1) || add "$o"
    fi ;;
esac
if [ -n "$out" ]; then
  printf 'lint findings for %s:\n%s' "${f#"${CLAUDE_PROJECT_DIR:-}"/}" "$out" >&2
  exit 2
fi
exit 0
