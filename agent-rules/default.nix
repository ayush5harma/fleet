# The instructions every agent CLI shares, rendered once from the files here
# by scripts/render-agent-rules.sh (which says what goes where): the Safari
# block (safari-background.md) and the keep-a-plan block the progress bars
# are drawn from (agent-progress.md), the delegate-by-tier block
# (agent-delegation.md), the artifact-publication block and the fleet ledger
# block (fleet-ledger.md: `fleet up`, `fleet find`, `fleet memory`).
# claude-dev.nix copies claude/ into ~/.claude/rules, codex.nix links
# codex/AGENTS.md, agy.nix links each agy/<name>.md;
# test/agent-rules/same-safari-block.sh proves the three carry the same blocks.
{ pkgs, scriptsDir }:
pkgs.runCommand "agent-rules" { } ''
  ${pkgs.bash}/bin/bash ${scriptsDir}/render-agent-rules.sh \
    ${./safari-background.md} ${../codex-instructions.md} "$out" \
    ${./agent-progress.md} \
    ${./agent-delegation.md} \
    ${./artifact-publication.md} \
    ${./fleet-ledger.md}
''
