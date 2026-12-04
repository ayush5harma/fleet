#!/usr/bin/env bash
#
# The offline suites for the 2026-09-20 "two more agentic CLIs on the personal
# Mac" change: OpenAI's Codex CLI from nixpkgs, Google's Antigravity CLI (agy)
# from its release manifest, both wired to the same MCP servers Claude Code
# uses and both gated on a role-defaulted feature toggle.
#
#   bash test/agentic-clis/run-all.sh
#
# Both suites are OFFLINE and side-effect-free. Every network call is a stub;
# the generator runs against a scratch HOME with the age key deliberately
# unreachable, so nothing real is decrypted and no real config is touched.
#
#   generated-configs.sh   each tool's MCP config is written in ITS OWN native
#                          shape (codex `url` in TOML, agy `serverUrl` -- the
#                          two are not interchangeable), at 0600, only on a
#                          host that declares the tool; the work host gets
#                          neither; turning a host off removes what the
#                          generator wrote and never a hand-written config;
#                          and a config.toml holding credential-shaped keys is
#                          refused rather than clobbered; since 2026-11-30 a
#                          readable secrets file full of credential-shaped
#                          values is planted and none may reach any generated
#                          file, and a `single_sign_in` server gets the shared
#                          mcp-remote entry in Claude and Codex with every
#                          mcp-remote entry naming the absolute ~/.mcp-auth
#   install-and-gates.sh  the agy install block LIFTED OUT of tools-update.sh
#                          installs a checksum-matching build, refuses a
#                          mismatch, skips cleanly when offline, removes the
#                          binary on an undeclared host, and never pipes a
#                          script into a shell or runs `agy install`;
#                          codex-session refuses by DECLARATION rather than by
#                          finding a binary; `pending` names each sign-in only
#                          while its local probe says it is missing
#
# What is NOT here, because it needs the owner's own accounts:
#   - that `codex login` and the agy browser sign-in complete at all
#   - that `codex mcp login atlassian` (and growwmcp, indmoney) completes, and
#     WHERE it stores the grant -- an interrupted login wrote nothing anywhere
#     observable, which is why `pending` cannot yet report a missing one
#   - that agy's automatic OAuth reaches these three servers at all; its docs
#     describe DCR handling and a token file, and nothing here has been
#     through that flow
#   - that either tool's MCP client actually sends the GitHub bearer header
# Each of those is a line in the PR's hand-over rather than a silent gap.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call jq, perl, stat, security and tar; seed a PATH with both the
# Nix profile and /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="generated-configs.sh install-and-gates.sh agent-arm.sh"
LOGDIR="$(mktemp -d)"
rc=0

for s in $ASSERTING; do
  printf '=== %-24s ' "$s"
  if bash "$s" > "$LOGDIR/$s.out" 2>&1; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

printf '\nfull output: %s\n' "$LOGDIR"
exit "$rc"
