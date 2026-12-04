#!/usr/bin/env bash
#
# The offline suites for the host registry (issue #205).
#
#   bash test/host-registry/run-all.sh
#
# Each suite evaluates this checkout's Nix -- in scratch copies where it edits
# anything -- so it needs `nix` and the flake's inputs (fetched once, from the
# lock), and no root, no cloud, no switch. Each ASSERTS and exits non-zero on
# a failure, so this runner's exit status is theirs.
#
#   hosts-helper.sh   test/lib/hosts.sh itself: the hosts of any label, for
#                     a scratch registry and for the declared one
#   overlay-bundle-id.sh  the audio helper's bundle identifier is the
#                     declared label prefix's, like its agent's label
#   mcp-registry.sh   checks/mcp-registry.nix against the committed registry
#                     and against one fixture per defect it names
#   mcp-registry-layers.sh  the fold of a host's own MCP servers into the
#                     shared registry: placement, refusals, the real hosts,
#                     and the schema check reaching a layer's server
#   registry.sh       a third Mac as one entry with no host directory, a
#                     malformed entry, and the MCP gate on host evaluation
#   credential-table.sh  sc.credentials: no row built in, a role's or a host's
#                     declaration rendered in order, the rows a script could
#                     not read safely refused, and the two declared Macs' table
#   codex-agents.sh   both Macs evaluate, and the Codex agent-file activation
#                     step runs to its end when a mkdir, mktemp, mv or chmod
#                     in it fails (home-manager runs it under `set -e`)
#   bootstrap.sh      the published bootstrap: its rendered host block, the
#                     rest byte for byte, the checkout's copy identical (and
#                     checks.bootstrap-block failing when it is not), a third
#                     Mac from its entry alone, host_has by declaration, and
#                     pick_host refusing a new Mac with the README pointer
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0
for s in hosts-helper.sh overlay-bundle-id.sh mcp-registry.sh mcp-registry-layers.sh registry.sh credential-table.sh bootstrap.sh codex-agents.sh; do
  echo "===== $s ====="
  bash "$s" || rc=1
done
exit "$rc"
