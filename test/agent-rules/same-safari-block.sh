#!/usr/bin/env bash
# The three agent CLIs carry the SAME Safari block (2026-09-26). Renders the
# instruction files with the script the flake runs (scripts/render-agent-rules.sh,
# via agent-rules/default.nix) into a scratch directory, then checks:
#   - Claude's rule, Codex's AGENTS.md and agy's rule each hold exactly one
#     BEGIN/END safari-background block, byte-identical to the source's;
#   - Codex's file still starts with codex-instructions.md, whole;
#   - agy's rule opens with its always_on frontmatter;
#   - each module deploys the rendered file, not a hand copy that could drift;
#   - a source without the markers is refused rather than rendered.
# Offline and side-effect-free: nothing outside the scratch directory is read
# or written except the repo's own files.
#
#   bash test/agent-rules/same-safari-block.sh
set -euo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }

# The second rule goes in under a store-style name, the way agent-rules/
# default.nix passes it (/nix/store/<32 chars>-agent-progress.md): the
# rendered file must still be agent-progress.md.
cp "$W/agent-rules/agent-progress.md" "$T/0123456789abcdfghijklmnpqrsvwxyz-agent-progress.md"
bash "$W/scripts/render-agent-rules.sh" "$W/agent-rules/safari-background.md" "$W/codex-instructions.md" "$T/out" \
  "$T/0123456789abcdfghijklmnpqrsvwxyz-agent-progress.md" \
  "$W/agent-rules/artifact-publication.md" \
  "$W/agent-rules/fleet-ledger.md"

# block <rule> <file>, count <rule> <file>
block() { sed -n "/^<!-- BEGIN $1/,/^<!-- END $1 -->\$/p" "$2"; }
count() { grep -c "^<!-- BEGIN $1" "$2" || true; }

for rule in safari-background agent-progress artifact-publication fleet-ledger; do
  block "$rule" "$W/agent-rules/$rule.md" > "$T/source.block"
  [ -s "$T/source.block" ] && ok "the source has a $rule block" || bad "the source has no $rule block"
  for f in "claude/$rule.md" codex/AGENTS.md "agy/$rule.md"; do
    [ "$(count "$rule" "$T/out/$f")" = 1 ] && ok "$f holds one $rule block" || bad "$f holds $(count "$rule" "$T/out/$f") $rule blocks"
    block "$rule" "$T/out/$f" > "$T/got.block"
    if cmp -s "$T/source.block" "$T/got.block"; then ok "$f $rule block matches the source"; else bad "$f $rule block differs from the source"; diff "$T/source.block" "$T/got.block" | head -5; fi
  done
done
[ "$(head -n 3 "$T/out/agy/agent-progress.md" | tr '\n' '|')" = "---|trigger: always_on|---|" ] \
  && ok "agy progress rule carries always_on frontmatter" || bad "agy progress rule frontmatter is not always_on"
# The rule names the plan mechanism each CLI's bar is drawn from.
for mech in TodoWrite TaskUpdate update_plan task.md; do
  grep -q "$mech" "$W/agent-rules/agent-progress.md" && ok "the progress rule names $mech" || bad "the progress rule does not name $mech"
done
grep -q '".gemini/config/rules/agent-progress.md" = { source = "${agentRules}/agy/agent-progress.md"' "$W/hosts/common/home/agy.nix" \
  && ok "agy.nix links the rendered progress rule" || bad "agy.nix does not link agentRules/agy/agent-progress.md"
grep -q '".gemini/config/rules/fleet-ledger.md" = { source = "${agentRules}/agy/fleet-ledger.md"' "$W/hosts/common/home/agy.nix" \
  && ok "agy.nix links the rendered fleet ledger rule (while sc.fleet.enable is on)" || bad "agy.nix does not link agentRules/agy/fleet-ledger.md"
grep -q './agent-progress.md' "$W/agent-rules/default.nix" \
  && ok "default.nix renders the progress rule" || bad "default.nix does not pass agent-progress.md"
grep -q './artifact-publication.md' "$W/agent-rules/default.nix" \
  && ok "default.nix renders the artifact publication rule" || bad "default.nix does not pass artifact-publication.md"

base_lines=$(wc -l < "$W/codex-instructions.md")
if head -n "$base_lines" "$T/out/codex/AGENTS.md" | cmp -s - "$W/codex-instructions.md"; then
  ok "codex AGENTS.md starts with codex-instructions.md, whole"
else
  bad "codex AGENTS.md lost or changed codex-instructions.md"
fi
[ "$(head -n 3 "$T/out/agy/safari-background.md" | tr '\n' '|')" = "---|trigger: always_on|---|" ] \
  && ok "agy rule carries always_on frontmatter" || bad "agy rule frontmatter is not always_on"

# Wiring: each CLI's module deploys the rendered output.
grep -q '"${agentRules}/claude:${userHome}/.claude/rules"' "$W/hosts/common/home/claude-dev.nix" \
  && ok "claude-dev.nix copies the rendered Claude rule" || bad "claude-dev.nix does not copy agentRules/claude"
grep -q '".codex/AGENTS.md" = { source = "${agentRules}/codex/AGENTS.md"' "$W/hosts/common/home/codex.nix" \
  && ok "codex.nix links the rendered AGENTS.md" || bad "codex.nix does not link agentRules/codex/AGENTS.md"
grep -q '".gemini/config/rules/safari-background.md" = { source = "${agentRules}/agy/safari-background.md"' "$W/hosts/common/home/agy.nix" \
  && ok "agy.nix links the rendered rule" || bad "agy.nix does not link agentRules/agy"
grep -q '".gemini/config/rules/artifact-publication.md" = { source = "${agentRules}/agy/artifact-publication.md"' "$W/hosts/common/home/agy.nix" \
  && ok "agy.nix links the artifact publication rule" || bad "agy.nix does not link artifact-publication.md"
grep -q './home/agy.nix' "$W/hosts/common/home.nix" && ok "home.nix imports agy.nix" || bad "home.nix does not import agy.nix"

# A source that lost its markers is refused, so the check above can never be
# skipped by a file that renders nothing comparable.
printf '# no markers\n' > "$T/nomarkers.md"
if bash "$W/scripts/render-agent-rules.sh" "$T/nomarkers.md" "$W/codex-instructions.md" "$T/out2" 2>/dev/null; then
  bad "a source without markers was rendered"
else
  ok "a source without markers is refused"
fi

exit "$fail"
