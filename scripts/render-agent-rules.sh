#!/usr/bin/env bash
# Renders the standing instructions that must read the same in every agent CLI
# from ONE source, so Claude Code, Codex and agy cannot drift apart
# (2026-09-26: the owner asked for "use Safari without interrupting my flow"
# in all three; 2026-09-27: "keep a plan, tick it as you go", because every
# progress bar is drawn from the agent's own plan; 2026-11-30: sessions of all
# three tools share what is running, found and remembered through `fleet`,
# fleet-ledger.md). Run at build time by
# agent-rules/default.nix and, against a scratch directory, by
# test/agent-rules/same-safari-block.sh.
#
#   render-agent-rules.sh <shared.md> <codex-base.md> <out-dir> [<shared.md>...]
#
# For each shared file <name>.md, writes it verbatim into:
#   <out>/claude/<name>.md              copied into ~/.claude/rules (a user
#                                       rule: no frontmatter, always loaded)
#   <out>/codex/AGENTS.md               ~/.codex/AGENTS.md: codex reads ONE
#                                       global instructions file, so every
#                                       block is appended to
#                                       codex-instructions.md, in order
#   <out>/agy/<name>.md                 ~/.gemini/config/rules/: agy's global
#                                       customization root, whose rules/ files
#                                       take a `trigger` frontmatter (strings
#                                       of the 1.2.7 binary: "rules/ (relative
#                                       to the customization root)",
#                                       `always_on`)
set -euo pipefail
usage='usage: render-agent-rules.sh <shared.md> <codex-base.md> <out-dir> [<shared.md>...]'
shared="${1:?$usage}"
codex_base="${2:?$usage}"
out="${3:?$usage}"
shift 3
set -- "$shared" "$@"

# The rule's name is its file's, less the store hash a Nix path carries
# (/nix/store/<32 chars>-agent-progress.md is agent-progress).
rule_name() {
  local n
  n=$(basename "$1" .md)
  [[ "$n" =~ ^[0-9a-z]{32}-(.+)$ ]] && n="${BASH_REMATCH[1]}"
  printf '%s' "$n"
}

# Every source carries BEGIN/END markers named after its file; one without
# them would render files the drift test could not compare, so refuse it here
# rather than ship it.
for f in "$@"; do
  name=$(rule_name "$f")
  grep -q "^<!-- BEGIN $name" "$f" && grep -q "^<!-- END $name -->\$" "$f" || {
    echo "render-agent-rules: $f lacks the BEGIN/END $name markers" >&2
    exit 1
  }
done

mkdir -p "$out/claude" "$out/codex" "$out/agy"
# cat, not cp: a store source is 0444 and cp keeps that, so the appends
# below were refused (measured building agent-rules/default.nix, 2026-09-27).
cat "$codex_base" > "$out/codex/AGENTS.md"
for f in "$@"; do
  name=$(rule_name "$f")
  cat "$f" > "$out/claude/$name.md"
  { printf '\n'; cat "$f"; } >> "$out/codex/AGENTS.md"
  { printf -- '---\ntrigger: always_on\n---\n\n'; cat "$f"; } > "$out/agy/$name.md"
  chmod 0644 "$out/claude/$name.md" "$out/agy/$name.md"
done
chmod 0644 "$out/codex/AGENTS.md"
